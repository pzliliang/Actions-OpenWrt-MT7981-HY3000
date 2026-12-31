// SPDX-License-Identifier: GPL-2.0-only
/*
 * MediaTek MT7981 CPUFreq driver (safe ARMPLL reprogramming)
 *
 * OPPs: 650 / 975 / 1300 MHz, max 1300 MHz (no overclock).
 * Default governor: ondemand; set "performance" to lock at 1300 MHz.
 *
 * MT7981 has no DVFS regulator and no CPU clock mux in Linux CCF, so calling
 * clk_set_rate(armpll) while both A53 cores run on armpll makes the PLL lose
 * lock and hangs the machine. The verified safe sequence is:
 *   1. stop_machine() on CPU0 (all cores parked, interrupts disabled)
 *   2. clear BUS_PLL_DIVIDER bit 9 to switch the CPU to its alternate clock
 *   3. with armpll disabled, program PCW, toggle CHG/EN, wait for lock
 *   4. verify every register readback, then switch the CPU back to armpll
 *   5. on failure restore the previous PCW; if that fails, emergency_restart()
 *
 * Register baseline is checked read-only at init. Any mismatch means no
 * cpufreq driver is registered and the device stays at BL2 stock 1300 MHz.
 */
#include <asm/barrier.h>
#include <linux/bits.h>
#include <linux/compiler.h>
#include <linux/cpufreq.h>
#include <linux/cpumask.h>
#include <linux/errno.h>
#include <linux/io.h>
#include <linux/module.h>
#include <linux/of.h>
#include <linux/printk.h>
#include <linux/reboot.h>
#include <linux/smp.h>
#include <linux/stop_machine.h>
#include <linux/types.h>

#define REG_BUS_DIV		0x104007c0U
#define REG_ACLKEN		0x10400640U
#define REG_ARMPLL_CON0		0x1001e200U
#define REG_ARMPLL_CON1		0x1001e204U

#define MUX_BIT			BIT(9)
#define PLL_EN			BIT(0)
#define PLL_CHG			BIT(2)
#define POSDIV_MASK		GENMASK(6, 4)

/* Verified stock MT7981B / HY3000 baseline */
#define STOCK_BUS		0x000e0201U
#define STOCK_ACLKEN		0x00000012U
#define STOCK_CON0		0x00670111U
#define STOCK_PCW		0x82000000U	/* 1300 MHz, POSDIV=1 */

#define XTAL_HZ			40000000ULL
#define PCW_FRAC_BITS		25U

#define TICKS_PLL_OFF		260ULL
#define TICKS_PLL_CHG		260ULL
#define TICKS_PLL_LOCK		1300ULL
#define TICKS_PLL_DONE		260ULL

static void __iomem *bus_reg;
static void __iomem *aclken_reg;
static void __iomem *con0_reg;
static void __iomem *con1_reg;

/* 650 / 975 / 1300 MHz at POSDIV=1: pcw = mhz * 2^(25+1) / 40 */
static struct cpufreq_frequency_table mt7981_freq_table[] = {
	{ .driver_data = 0x82000000U, .frequency = 1300000 },
	{ .driver_data = 0x61800000U, .frequency = 975000 },
	{ .driver_data = 0x41000000U, .frequency = 650000 },
	{ .driver_data = 0, .frequency = CPUFREQ_TABLE_END },
};

static inline bool valid_pcw(u32 pcw)
{
	return pcw == 0x41000000U || pcw == 0x61800000U || pcw == 0x82000000U;
}

static __always_inline u64 counter(void)
{
	u64 v;
	asm volatile("isb\n\tmrs %0, cntvct_el0" : "=r"(v) : : "memory");
	return v;
}

static noinline bool wait_ticks(u64 ticks)
{
	u64 start = counter();
	u32 limit = 65536;

	do {
		if (counter() - start >= ticks)
			return true;
	} while (--limit);
	return false;
}

static noinline u64 loop_ticks(void)
{
	u64 start, end;
	u32 n;

	asm volatile("isb\n\tmrs %0, cntvct_el0\n\tmov %w2, #65536\n"
		     "1: subs %w2, %w2, #1\n\tb.ne 1b\n\tisb\n\tmrs %1, cntvct_el0"
		     : "=&r"(start), "=&r"(end), "=&r"(n) : : "cc", "memory");
	return end - start;
}

static noinline u32 write_checked(void __iomem *reg, u32 v)
{
	u32 r;

	writel(v, reg);
	r = readl(reg);
	dsb(sy);
	isb();
	return r;
}

struct phase {
	u32 off, divider, pcw_written, pcw_trigger, pcw_enabled, con0_final, pcw_final;
	bool delays_ok, pcw_ok;
};

/* Must run on the alternate CPU parent; caller restores on any early failure.
 * No CCF, sleeping, allocation or printk inside stop_machine. */
static noinline bool program(u32 wanted_pcw, u32 desired_off,
			     u32 programming_off, struct phase *p)
{
	p->off = write_checked(con0_reg, readl(con0_reg) & ~(PLL_EN | PLL_CHG));
	p->divider = write_checked(con0_reg, programming_off);
	p->delays_ok = wait_ticks(TICKS_PLL_OFF);
	p->pcw_written = write_checked(con1_reg, wanted_pcw);
	if (p->pcw_written != wanted_pcw)
		return false;
	(void)write_checked(con0_reg, desired_off | PLL_CHG);
	p->pcw_trigger = readl(con1_reg);
	p->delays_ok &= wait_ticks(TICKS_PLL_CHG);
	(void)write_checked(con0_reg, desired_off | PLL_CHG | PLL_EN);
	p->pcw_enabled = readl(con1_reg);
	p->delays_ok &= wait_ticks(TICKS_PLL_LOCK);
	(void)write_checked(con0_reg, STOCK_CON0);
	p->delays_ok &= wait_ticks(TICKS_PLL_DONE);
	p->con0_final = readl(con0_reg);
	p->pcw_final = readl(con1_reg);
	p->pcw_ok = p->pcw_written == wanted_pcw && p->pcw_trigger == wanted_pcw &&
		    p->pcw_enabled == wanted_pcw && p->pcw_final == wanted_pcw;

	return !(p->off & PLL_EN) && p->divider == programming_off &&
	       p->delays_ok && p->pcw_ok && p->con0_final == STOCK_CON0;
}

struct switch_ctx {
	u32 wanted_pcw;
	u32 bus_before, aclken_before, con0_before, pcw_before;
	u32 bus_after, con0_after, pcw_after;
	u64 hz, core, ticks_before, ticks_after;
	bool wrote;
};

static int stopped(void *arg)
{
	struct switch_ctx *s = arg;
	u32 desired_off = STOCK_CON0 & ~(PLL_EN | PLL_CHG);
	u32 programming_off = (desired_off & ~POSDIV_MASK) | BIT(4);
	struct phase forward, rollback;
	bool good;

	asm volatile("mrs %0, cntfrq_el0" : "=r"(s->hz));
	asm volatile("mrs %0, mpidr_el1" : "=r"(s->core));
	if (s->hz != 13000000 || (s->core & 255) != 0)
		return -EINVAL;

	s->bus_before = readl(bus_reg);
	s->aclken_before = readl(aclken_reg);
	s->con0_before = readl(con0_reg);
	s->pcw_before = readl(con1_reg);
	if (s->bus_before != STOCK_BUS || s->aclken_before != STOCK_ACLKEN ||
	    s->con0_before != STOCK_CON0 || !valid_pcw(s->pcw_before))
		return -EINVAL;

	(void)loop_ticks();
	s->ticks_before = loop_ticks();

	if (write_checked(bus_reg, STOCK_BUS & ~MUX_BIT) != (STOCK_BUS & ~MUX_BIT))
		return -EIO;
	s->wrote = true;

	good = program(s->wanted_pcw, desired_off, programming_off, &forward);
	if (good && write_checked(bus_reg, STOCK_BUS) == STOCK_BUS &&
	    readl(con1_reg) == s->wanted_pcw && readl(con0_reg) == STOCK_CON0) {
		s->ticks_after = loop_ticks();
		s->bus_after = readl(bus_reg);
		s->con0_after = readl(con0_reg);
		s->pcw_after = readl(con1_reg);
		return 0;
	}

	/* Restore the original PCW before returning to armpll */
	if (write_checked(bus_reg, STOCK_BUS & ~MUX_BIT) != (STOCK_BUS & ~MUX_BIT))
		return -EIO;
	good = program(s->pcw_before, desired_off, programming_off, &rollback);
	(void)write_checked(bus_reg, STOCK_BUS);
	s->bus_after = readl(bus_reg);
	s->con0_after = readl(con0_reg);
	s->pcw_after = readl(con1_reg);
	if (!good || s->pcw_after != s->pcw_before || s->bus_after != STOCK_BUS)
		return -EIO;
	return -EIO;
}

static int set_pcw(u32 wanted_pcw)
{
	struct switch_ctx ctx = { .wanted_pcw = wanted_pcw };
	int ret;

	if (!valid_pcw(wanted_pcw))
		return -EINVAL;
	ret = stop_machine(stopped, &ctx, cpumask_of(0));
	if (ret) {
		pr_err("mt7981-cpufreq: switch %08x -> %08x failed (%d), regs=%08x/%08x/%08x\n",
		       ctx.pcw_before, wanted_pcw, ret,
		       ctx.bus_after, ctx.con0_after, ctx.pcw_after);
		if (readl(bus_reg) != STOCK_BUS || readl(aclken_reg) != STOCK_ACLKEN ||
		    readl(con0_reg) != STOCK_CON0 || !valid_pcw(readl(con1_reg)))
			emergency_restart();
		return -EIO;
	}
	pr_debug("mt7981-cpufreq: pcw %08x -> %08x, ticks %llu -> %llu\n",
		 ctx.pcw_before, ctx.pcw_after, ctx.ticks_before, ctx.ticks_after);
	return 0;
}

static int mt7981_cpufreq_target(struct cpufreq_policy *policy, unsigned int index)
{
	return set_pcw((u32)policy->freq_table[index].driver_data);
}

static unsigned int mt7981_cpufreq_get(unsigned int cpu)
{
	u32 pcw = readl(con1_reg);
	u32 con0 = readl(con0_reg);
	unsigned int shift = PCW_FRAC_BITS + ((con0 >> 4) & 7);
	u64 divisor = 1ULL << shift;
	u64 hz = ((u64)pcw * XTAL_HZ + divisor / 2) / divisor;

	return (unsigned int)(hz / 1000UL);
}

static int mt7981_cpufreq_init(struct cpufreq_policy *policy)
{
	cpumask_copy(policy->cpus, cpu_possible_mask);
	/* ARMPLL relock + stop_machine takes ~200 us; avoid excessive transitions */
	cpufreq_generic_init(policy, mt7981_freq_table, 500000);
	return 0;
}

static struct cpufreq_driver mt7981_cpufreq_driver = {
	.name		= "mt7981-cpufreq",
	.init		= mt7981_cpufreq_init,
	.target_index	= mt7981_cpufreq_target,
	.get		= mt7981_cpufreq_get,
	.verify		= cpufreq_generic_frequency_table_verify,
	.attr		= cpufreq_generic_attr,
};

static void __iomem *map_reg(unsigned long addr)
{
	return ioremap(addr, 4);
}

static int __init mt7981_cpufreq_module_init(void)
{
	if (!of_machine_is_compatible("mediatek,mt7981"))
		return -ENODEV;
	if (!cpu_online(0) || num_online_cpus() != 2)
		return -ENODEV;

	bus_reg = map_reg(REG_BUS_DIV);
	aclken_reg = map_reg(REG_ACLKEN);
	con0_reg = map_reg(REG_ARMPLL_CON0);
	con1_reg = map_reg(REG_ARMPLL_CON1);
	if (!bus_reg || !aclken_reg || !con0_reg || !con1_reg)
		goto err_unmap;

	/* Read-only baseline check: never write to an unknown clock path */
	if (readl(bus_reg) != STOCK_BUS || readl(aclken_reg) != STOCK_ACLKEN ||
	    readl(con0_reg) != STOCK_CON0 || readl(con1_reg) != STOCK_PCW) {
		pr_info("mt7981-cpufreq: baseline mismatch, keeping BL2 stock 1300 MHz\n");
		goto err_unmap;
	}

	pr_info("mt7981-cpufreq: verified ARMPLL baseline, registering 650/975/1300 MHz\n");
	return cpufreq_register_driver(&mt7981_cpufreq_driver);

err_unmap:
	iounmap(con1_reg);
	iounmap(con0_reg);
	iounmap(aclken_reg);
	iounmap(bus_reg);
	con1_reg = con0_reg = aclken_reg = bus_reg = NULL;
	return 0;
}

static void __exit mt7981_cpufreq_module_exit(void)
{
	cpufreq_unregister_driver(&mt7981_cpufreq_driver);
	iounmap(con1_reg);
	iounmap(con0_reg);
	iounmap(aclken_reg);
	iounmap(bus_reg);
}

late_initcall(mt7981_cpufreq_module_init);
module_exit(mt7981_cpufreq_module_exit);

MODULE_AUTHOR("WorkBuddy");
MODULE_DESCRIPTION("MediaTek MT7981 CPUFreq driver (safe ARMPLL, 650-1300 MHz)");
MODULE_LICENSE("GPL");
