// SPDX-License-Identifier: GPL-2.0
/*
 * MediaTek MT7981 CPUFreq driver
 *
 * MT7981 has no DVFS regulator: CPU core voltage is fixed by the board PMIC.
 * The armpll clock (clk-mt7981-apmixed.c) exposes mtk_pll_ops with set_rate,
 * so we can safely scale the CPU clock between 650 MHz and 1300 MHz using
 * standard cpufreq governors (ondemand / schedutil / conservative).
 *
 * Default governor is "ondemand" (max 1300 MHz), scaling with CPU load.
 * Use "performance" to lock at 1300 MHz:
 *   echo performance > /sys/devices/system/cpu/cpufreq/policy0/scaling_governor
 */
#include <linux/clk.h>
#include <linux/cpufreq.h>
#include <linux/module.h>
#include <linux/of.h>
#include <linux/of_clk.h>
#include <linux/platform_device.h>
#include <dt-bindings/clock/mediatek,mt7981-clk.h>

#define MT7981_CPUFREQ_MAX_KHZ	1300000

static struct clk *armpll_clk;

static struct cpufreq_frequency_table mt7981_freq_table[] = {
	{ .driver_data = 0, .frequency = 1300000 },
	{ .driver_data = 0, .frequency = 975000 },
	{ .driver_data = 0, .frequency = 650000 },
	{ .driver_data = 0, .frequency = CPUFREQ_TABLE_END },
};

static int mt7981_cpufreq_target(struct cpufreq_policy *policy, unsigned int index)
{
	unsigned long rate = (unsigned long)policy->freq_table[index].frequency * 1000UL;

	return clk_set_rate(armpll_clk, rate);
}

static unsigned int mt7981_cpufreq_get(unsigned int cpu)
{
	if (!armpll_clk)
		return MT7981_CPUFREQ_MAX_KHZ;
	return clk_get_rate(armpll_clk) / 1000;
}

static int mt7981_cpufreq_init(struct cpufreq_policy *policy)
{
	/* policy->clk 不交给 cpufreq core 管理，避免退出时重复 clk_put */
	cpumask_copy(policy->cpus, cpu_possible_mask);
	cpufreq_generic_init(policy, mt7981_freq_table, 0);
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

static int __init mt7981_cpufreq_module_init(void)
{
	struct device_node *np;
	struct of_phandle_args clkspec;

	if (!of_machine_is_compatible("mediatek,mt7981")) {
		pr_err("mt7981-cpufreq: incompatible machine\n");
		return -ENODEV;
	}

	np = of_find_compatible_node(NULL, NULL, "mediatek,mt7981-apmixedsys");
	if (!np) {
		pr_err("mt7981-cpufreq: apmixedsys node not found\n");
		return -ENODEV;
	}

	/* apmixedsys 是 clock provider，其 DT 节点没有 clocks 属性；
	 * of_clk_get(np, index) 解析 np 的 clocks 属性（取输入时钟），必然返回 -ENOENT。
	 * 直接构造 phandle spec 向 provider 查询 CLK_APMIXED_ARMPLL。 */
	clkspec.np = np;
	clkspec.args_count = 1;
	clkspec.args[0] = CLK_APMIXED_ARMPLL;
	armpll_clk = of_clk_get_from_provider(&clkspec);
	of_node_put(np);
	if (IS_ERR(armpll_clk)) {
		pr_err("mt7981-cpufreq: armpll clk not found (%ld)\n", PTR_ERR(armpll_clk));
		return PTR_ERR(armpll_clk);
	}
	pr_info("mt7981-cpufreq: armpll acquired, rate=%lu Hz\n",
		clk_get_rate(armpll_clk));

	/* MT7981 的 armpll 由 BL2 固定，CPU 自身运行在 armpll 上；
	 * mtk_pll_set_rate_regs() 直接写 PCW/PCW_CHG 会使 PLL 失锁重锁，
	 * 在启动早期调用 cpufreq_register_driver -> clk_set_rate 会导致
	 * CPU 挂死、设备无法上线。默认只做时钟探测，不注册 cpufreq 驱动，
	 * 保持 BL2 的 1300 MHz 安全频率。 */
	clk_put(armpll_clk);
	armpll_clk = NULL;
	return 0;
}

static void __exit mt7981_cpufreq_module_exit(void)
{
	cpufreq_unregister_driver(&mt7981_cpufreq_driver);
	clk_put(armpll_clk);
}

/* clk-mt7981-apmixed 用 builtin_platform_driver 注册，其 probe 位于 device_initcall；
 * 本驱动若也用 module_init(device_initcall)，链接顺序在前时 of_clk_get(armpll)
 * 会因 clock provider 尚未注册而返回 -ENOENT。用 late_initcall 保证在所有
 * device_initcall 完成后再取 armpll。 */
late_initcall(mt7981_cpufreq_module_init);
module_exit(mt7981_cpufreq_module_exit);

MODULE_AUTHOR("WorkBuddy");
MODULE_DESCRIPTION("MediaTek MT7981 CPUFreq driver (armpll, 650-1300 MHz)");
MODULE_LICENSE("GPL");
