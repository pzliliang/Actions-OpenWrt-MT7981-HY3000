#!/bin/bash
#
# RAX3000M / 360T7 / CT3003 定制版 diy-part2.sh
# 作用：在 feeds 安装完成之后，修改源码默认值（主题、时区、IPv4 单栈）
#       以及 CT3003 的 ubootmod/FIT 设备定义与升级路径
# 执行目录：OpenWrt 源码根目录
#
# 0. 统一 .config 换行符（Windows 上传的 CRLF 会让 ^CONFIG_...$ 校验失败，Kconfig 也会跳过整行）
sed -i 's/\r$//' .config
# 1. 默认主题改为 Vantage（LuCI 集合包默认依赖 bootstrap，替换成 vantage）
find feeds/luci/collections -name Makefile -exec sed -i 's/luci-theme-bootstrap/luci-theme-vantage/g' {} \;
# 2. 时区改为中国标准时间（默认 GMT0，不装 zonename 会显示 UTC）
sed -i "s/timezone='GMT0'/timezone='CST-8'/" package/base-files/files/bin/config_generate
# 3. 默认局域网地址改为 192.168.10.1（与用户现有内网 / failsafe 地址一致）
sed -i 's/192\.168\.1\.1/192.168.10.1/g' package/base-files/files/bin/config_generate
grep -q '192.168.10.1' package/base-files/files/bin/config_generate \
  || { echo "ERROR: config_generate 默认网关替换失败" >&2; exit 1; }
#    同步改 Kconfig 默认值，确保多次 make defconfig 后 failsafe 地址不会被重置
sed -i 's/default "192\.168\.1\.1"/default "192.168.10.1"/; s/default "192\.168\.1\.255"/default "192.168.10.255"/' \
  package/base-files/image-config.in
grep -q 'default "192.168.10.1"' package/base-files/image-config.in \
  || { echo "ERROR: image-config.in failsafe 地址替换失败" >&2; exit 1; }
#    failsafe 预启动地址在 .config 的 CONFIG_TARGET_PREINIT_IP 中同步设为 192.168.10.1（需 CONFIG_PREINITOPT=y）
# 4. IPv4 单栈：让首次生成配置时完全不创建 IPv6 地址段与 wan6
#    （config_generate 里所有 IPv6 初始化都用 /proc/sys/net/ipv6 做判断，屏蔽掉即可）
sed -i 's|\[ -e /proc/sys/net/ipv6 \]|[ -e /proc/sys/net/ipv6-disabled ]|g' package/base-files/files/bin/config_generate

# 5. CT3003 改成 ubootmod（FIT / .itb）布局
#    目的：用户机器已刷只认 itb 的新 uboot，产物要与 rax3000m / 360t7 一样是 sysupgrade.itb
#    做法照 ImmortalWrt 的 cetron_ct3003-ubootmod：新增 ubootmod 专用 DTS（ubi 铺满 flash、内核放 fit 卷），
#    并在 filogic.mk 里加一个独立的设备定义（原 stock 定义保持不动，互不影响）
#    注意：这里刻意不生成 factory.bin。上游 cetron_ct3003 的 factory.bin 带 cetron-header(rd30) 头，
#    是给「原厂 U-Boot + stock 布局」刷入用的；本设备的 FIT + 128M ubi("fit") 布局与之不兼容，
#    把 sysupgrade.itb 包上 cetron 头虽然能通过 OEM 的头校验，但刷进去起不来，属危险产物。
BASE="$(cd "$(dirname "$0")" && pwd)"
DTS_DIR=target/linux/mediatek/dts
MK=target/linux/mediatek/image/filogic.mk

# 这两个 dts 是仓库自带的（上游只有 stock 的 mt7981b-cetron-ct3003.dts，没有同名 .dtsi），
# 属于新增文件而不是覆盖上游，所以不依赖上游是否存在；但若上游哪天也提供了同名 dtsi，
# 下面会留快照并把差异打进日志，避免"上游改了被静默盖掉"。
CT_DTSI="$DTS_DIR/mt7981b-cetron-ct3003.dtsi"
CT_MOD="$DTS_DIR/mt7981b-cetron-ct3003-ubootmod.dts"

for f in "$BASE/dts/mt7981b-cetron-ct3003.dtsi" "$BASE/dts/mt7981b-cetron-ct3003-ubootmod.dts"; do
  [ -f "$f" ] || { echo "ERROR: 仓库缺少 $f，中止" >&2; exit 1; }
done

UPSTREAM_SNAP=""
if [ -f "$CT_DTSI" ]; then
  cp "$CT_DTSI" /tmp/upstream-ct3003.dtsi
  UPSTREAM_SNAP=/tmp/upstream-ct3003.dtsi
fi

cp "$BASE/dts/mt7981b-cetron-ct3003.dtsi" "$CT_DTSI"
cp "$BASE/dts/mt7981b-cetron-ct3003-ubootmod.dts" "$CT_MOD"

if [ -n "$UPSTREAM_SNAP" ] && ! diff -q "$UPSTREAM_SNAP" "$CT_DTSI" >/dev/null 2>&1; then
  echo "NOTICE: 上游已有同名 $CT_DTSI，已被仓库版本覆盖，diff 如下："
  diff -u "$UPSTREAM_SNAP" "$CT_DTSI" | head -80 || true
fi

# 落盘后必须仍具备依赖的分区结构；BL2 刷写脚本靠它定位只读的 BL2 分区
for pat in 'label = "BL2"' 'label = "art"' 'label = "Factory"' 'label = "FIP"'; do
  grep -q "$pat" "$CT_DTSI" || { echo "ERROR: dtsi 缺少 $pat，BL2 分区结构不对" >&2; exit 1; }
done
grep -q 'label = "ubi"' "$CT_MOD" \
  || { echo "ERROR: ubootmod dts 缺少 ubi 分区" >&2; exit 1; }
grep -q 'rootdisk = <&ubi_rootdisk>' "$CT_MOD" \
  || { echo "ERROR: ubootmod dts 缺少 chosen/rootdisk 指向" >&2; exit 1; }
echo "CT3003 DTS 结构校验通过（BL2/art/Factory/FIP + ubootmod ubi/fit）"

if ! grep -q 'mt7981b-cetron-ct3003-ubootmod' "$MK"; then
  awk -v body="$BASE/dts/ct3003-ubootmod-body.mk" '
    /^define Device\/cetron_ct3003$/ {
      inblk = 1
      print "define Device/cetron_ct3003"
      while ((getline l < body) > 0) print l
      close(body)
      next
    }
    inblk && $0 == "endef" { inblk = 0; print "endef"; next }
    inblk { next }
    { print }
    END { if (inblk) exit 4 }
  ' "$MK" > "$MK.new" && mv "$MK.new" "$MK"
fi

grep -q 'mt7981b-cetron-ct3003-ubootmod' "$MK" || { echo "ERROR: filogic.mk 未切换到 ubootmod 定义"; exit 1; }
grep -q 'IMAGES := sysupgrade.itb' "$MK" || { echo "ERROR: ITB 规则未写入"; exit 1; }
echo "CT3003 已切换为 ubootmod/FIT(itb) 定义（设备名保持 cetron_ct3003）"

# 6. CT3003 升级路径修正
#    现象：在运行系统里 sysupgrade，新镜像写进去了，重启后版本却没变。
#    原因：本布局的 U-Boot（ubi_read_production=ubi read $loadaddr fit）和内核
#          （root=/dev/fit0）都只按卷名 "fit" 取镜像；而 nand.sh 第 7 行是
#          CI_KERNPART="${CI_KERNPART:-kernel}"，只有走 fit_do_upgrade 的设备才会
#          把真实卷名交上去。上游 platform.sh 的设备列表里没有
#          cetron,ct3003-ubootmod（这是我们自己加的），于是掉进末尾默认分支，
#          整个 FIT 被写进名为 kernel 的卷，引导根本不读它。
#          （上游的 cmcc,rax3000m、qihoo,360t7、qihoo,360t7-ubi 本来就在
#            fit_do_upgrade 那组里，所以它们从来没有这个毛病。）
#    做法：不复制任何升级逻辑，只把本设备并入上游那组 FIT 设备：
#          在 platform_do_upgrade 的 case 里加一条
#              cetron,ct3003-ubootmod)  fit_do_upgrade "$1"  ;;
#          上游 fit_do_upgrade（fitblk 包的 /lib/upgrade/fit.sh）自己会：
#            ① 读设备树 chosen/rootdisk 指向的 UBI 卷，把 volname（本设备为 fit）
#               导出成 CI_KERNPART —— 这两项在我们自己那份 DTS 里已经写好；
#            ② 先 fitblk /dev/fit0 释放块设备，再删卷（解决 Resource busy）；
#            ③ 删 fit 与 rootfs_data，按镜像实际长度重建 fit，剩余空间全给
#              rootfs_data，写入 FIT，恢复配置并重启。
#          镜像里已装 fitblk 包（/usr/sbin/fitblk + /lib/upgrade/fit.sh），
#          platform.sh 的 RAMFS_COPY_BIN 也带了 fitblk，无需额外改动。
UPG=target/linux/mediatek/filogic/base-files/lib/upgrade/platform.sh
# 上游一旦改路径（例如 25.12.7 / 26.x 调整 filogic 的 base-files 布局），补丁会被
# 静默跳过 —— 构建照样成功，固件却没有补丁，又回到"刷完版本不变"。这里改成硬失败。
[ -f "$UPG" ] || { echo "ERROR: 找不到 $UPG，platform.sh 路径可能已变动，升级补丁未应用" >&2; exit 1; }
if ! grep -q 'cetron,ct3003-ubootmod)' "$UPG"; then
  awk '
    /^platform_do_upgrade\(\) \{/ { in_func = 1 }
    in_func && !done && /^[[:blank:]]*case "\$board" in/ {
      print
      print "\tcetron,ct3003-ubootmod)"
      print "\t\tfit_do_upgrade \"$1\""
      print "\t\t;;"
      done = 1
      next
    }
    { print }
    END { if (!done) { print "ERROR: platform.sh 结构不符，未找到 case \"$board\" in" > "/dev/stderr"; exit 4 } }
  ' "$UPG" > "$UPG.new" && mv "$UPG.new" "$UPG" || exit 1
fi

grep -q 'cetron,ct3003-ubootmod)' "$UPG" || { echo "ERROR: platform.sh 改造失败（缺少 cetron 分支）"; exit 1; }
grep -A1 'cetron,ct3003-ubootmod)' "$UPG" | grep -q 'fit_do_upgrade' || { echo "ERROR: cetron 分支未指向 fit_do_upgrade"; exit 1; }
bash -n "$UPG" || { echo "ERROR: platform.sh 语法检查失败"; exit 1; }
echo "CT3003 升级路径已修正：并入上游 fit_do_upgrade 分支（自动取 fit 卷名并释放 fitblk）"

# 7. CPU 超频（可选）：给 arm-trusted-firmware-mediatek（BL2/preloader）打补丁
#    MT7981 的 CPU 频率在 BL2 里由 ARMPLL 决定，内核没有 cpufreq 会改它，
#    所以只能改 BL2；CPU_OC_MHZ 由工作流 env 传入，未设置/为 0 时保持原厂 1.3GHz。
#    产物是 *preloader.bin，必须单独刷到 BL2 分区（sysupgrade 不会更新它），
#    风险与刷写步骤见 README「CPU 超频到 1.6 GHz」一节。
bash "$BASE/tools/apply-cpu-oc.sh" "$PWD"

# 8. PassWall2：关键符号校验
#    PassWall2 走 nftables 透明代理（nft 规则由插件在运行期自己生成），核心只用 sing-box。
#    这里只确认面板与 sing-box 内核真的进了 .config —— 包名写错时 make defconfig 会静默丢弃符号。
for opt in CONFIG_PACKAGE_luci-app-passwall2 CONFIG_PACKAGE_sing-box; do
  grep -q "^${opt}=y" .config || { echo "ERROR: ${opt} 未进入 .config，检查 passwall2 / passwall_packages feed" >&2; exit 1; }
done
if grep -q '^CONFIG_PACKAGE_xray-core=y' .config; then
  echo "ERROR: 已声明只用 sing-box 内核，xray-core 不应被选中（+10 MB）" >&2
  exit 1
fi
echo "passwall2: 选包校验通过（luci-app-passwall2 + sing-box）"

# 9. Philips HY3000（eMMC / MT7981B + MT7976CN）设备适配
#    上游 OpenWrt v25.12.7 主线尚未收录 philips,hy3000，这里补齐：
#    - DTS：基于主线 mt7981b.dtsi，沿用社区已验证的 HY3000 引脚及 eMMC factory 分区布局
#    - filogic.mk：eMMC sysupgrade-tar 设备定义（兼容 HY3000 常见 bl-mt798x U-Boot + GPT）
#    - 02_network：WAN=port0，LAN=port1/2/3；MAC 取自 eMMC factory 分区 0x74
#    - platform.sh：走 emmc_do_upgrade，升级 kernel/rootfs 分区并保留配置
HY_DTS="$DTS_DIR/mt7981b-philips-hy3000.dts"
cp "$BASE/dts/mt7981b-philips-hy3000.dts" "$HY_DTS"
grep -q 'compatible = "philips,hy3000"' "$HY_DTS" || { echo "ERROR: HY3000 DTS 落盘失败" >&2; exit 1; }

if ! grep -q '^define Device/philips_hy3000$' "$MK"; then
  cat "$BASE/dts/philips-hy3000-body.mk" >> "$MK"
fi
grep -q '^TARGET_DEVICES += philips_hy3000$' "$MK" \
  || { echo "ERROR: filogic.mk 未写入 HY3000 设备定义" >&2; exit 1; }

NET=target/linux/mediatek/filogic/base-files/etc/board.d/02_network
[ -f "$NET" ] || { echo "ERROR: 找不到 $NET，HY3000 网络适配未应用" >&2; exit 1; }
if ! grep -q 'philips,hy3000)' "$NET"; then
  awk '
    /^mediatek_setup_interfaces\(\)/ { in_if = 1 }
    in_if && !if_done && /^[[:blank:]]*case \$board in/ {
      print
      print "\tphilips,hy3000)"
      print "\t\tucidef_set_interfaces_lan_wan \"lan1 lan2 lan3\" wan"
      print "\t\t;;"
      if_done = 1
      next
    }
    /^mediatek_setup_macs\(\)/ { in_mac = 1 }
    in_mac && !mac_done && /^[[:blank:]]*case \$board in/ {
      print
      print "\tphilips,hy3000)"
      print "\t\tlabel_mac=$(mmc_get_mac_binary factory 0x74)"
      print "\t\tlan_mac=$label_mac"
      print "\t\twan_mac=$(macaddr_add \"$lan_mac\" 1)"
      print "\t\t;;"
      mac_done = 1
      next
    }
    { print }
    END {
      if (!if_done || !mac_done) {
        print "ERROR: 02_network 结构不符，HY3000 注入失败" > "/dev/stderr"
        exit 4
      }
    }
  ' "$NET" > "$NET.new" && mv "$NET.new" "$NET" || exit 1
fi
grep -q 'philips,hy3000)' "$NET" || { echo "ERROR: 02_network 缺少 HY3000 分支" >&2; exit 1; }
bash -n "$NET" || { echo "ERROR: 02_network 语法检查失败" >&2; exit 1; }

UPG=target/linux/mediatek/filogic/base-files/lib/upgrade/platform.sh
if ! grep -q 'philips,hy3000)' "$UPG"; then
  awk '
    /^platform_do_upgrade\(\) \{/ { in_upg = 1 }
    in_upg && !upg_done && /^[[:blank:]]*case "\$board" in/ {
      print
      print "\tphilips,hy3000)"
      print "\t\tCI_KERNPART=\"kernel\""
      print "\t\tCI_ROOTPART=\"rootfs\""
      print "\t\tCI_DATAPART=\"rootfs_data\""
      print "\t\temmc_do_upgrade \"$1\""
      print "\t\t;;"
      upg_done = 1
      next
    }
    /^platform_copy_config\(\) \{/ { in_copy = 1 }
    in_copy && !copy_done && /^[[:blank:]]*case "\$\(board_name\)" in/ {
      print
      print "\tphilips,hy3000)"
      print "\t\temmc_copy_config"
      print "\t\t;;"
      copy_done = 1
      next
    }
    { print }
    END {
      if (!upg_done || !copy_done) {
        print "ERROR: platform.sh 结构不符，HY3000 注入失败" > "/dev/stderr"
        exit 4
      }
    }
  ' "$UPG" > "$UPG.new" && mv "$UPG.new" "$UPG" || exit 1
fi
grep -q 'emmc_do_upgrade "\$1"' "$UPG" || { echo "ERROR: platform.sh 缺少 HY3000 emmc_do_upgrade" >&2; exit 1; }
bash -n "$UPG" || { echo "ERROR: platform.sh 语法检查失败" >&2; exit 1; }
echo "HY3000 设备定义、网络与 eMMC 升级路径已注入"

# 10. Full Cone NAT（SONiC fullcone，适配 OpenWrt 25.12 / 内核 6.12 / firewall4）
#     补丁来源：https://github.com/mufeng05/openwrt-sonic-fullcone
#     已随本仓库附带在 patches/fullcone/，无需编译期联网 clone。
#     实现在 nf_nat_core / nft_masq.ko / xt_MASQUERADE.ko 内，无需额外内核模块。
#     启用需两级开关：defaults.fullcone=1/fullcone6=1（IPv4/IPv6 独立全局门）
#     + wan zone fullcone=1/fullcone6=1 且 masq6=1（IPv6 NAT6 前提）。
FC="$BASE/patches/fullcone"
for f in "$FC"/kernel/*.patch; do
  cp "$f" target/linux/generic/hack-6.12/
done
mkdir -p package/network/utils/iptables/patches \
         package/libs/libnftnl/patches \
         package/network/utils/nftables/patches \
         package/network/config/firewall4/patches \
         feeds/luci/applications/luci-app-firewall/patches
cp "$FC"/iptables/*.patch package/network/utils/iptables/patches/
cp "$FC"/libnftnl/*.patch package/libs/libnftnl/patches/
cp "$FC"/nftables/*.patch package/network/utils/nftables/patches/
cp "$FC"/firewall4/*.patch package/network/config/firewall4/patches/
cp "$FC"/luci/001-add-fullcone-options.patch feeds/luci/applications/luci-app-firewall/patches/
# libnftnl 补丁改了 src/Makefile.am，必须加 autoreconf（libnftnl 1.3.1 依赖 automake-1.17，构建机没有）
if ! grep -q '^PKG_FIXUP:=.*autoreconf' package/libs/libnftnl/Makefile; then
  awk '!ins && /^include \$\(INCLUDE_DIR\)\/package\.mk/ { print "PKG_FIXUP:=autoreconf"; print ""; ins=1 } { print }' \
    package/libs/libnftnl/Makefile > package/libs/libnftnl/Makefile.tmp \
    && mv package/libs/libnftnl/Makefile.tmp package/libs/libnftnl/Makefile
fi
if [ -f feeds/luci/applications/luci-app-firewall/po/zh_Hans/firewall.po ]; then
  sed '/^# BEGIN openwrt-sonic-fullcone$/,/^# END openwrt-sonic-fullcone$/d' \
    feeds/luci/applications/luci-app-firewall/po/zh_Hans/firewall.po \
    > feeds/luci/applications/luci-app-firewall/po/zh_Hans/firewall.po.tmp \
    && mv feeds/luci/applications/luci-app-firewall/po/zh_Hans/firewall.po.tmp \
          feeds/luci/applications/luci-app-firewall/po/zh_Hans/firewall.po
  cat "$FC/luci/zh_Hans.po" >> feeds/luci/applications/luci-app-firewall/po/zh_Hans/firewall.po
fi
grep -q 'fullcone6' package/network/config/firewall4/patches/001-sonic-fullcone.patch \
  || { echo "ERROR: fullcone firewall4 IPv6 独立开关补丁缺失" >&2; exit 1; }
# 首次刷机（不保留配置）自动打开 fullcone；保留配置升级时不覆盖用户现有配置
mkdir -p files/etc/uci-defaults
cat > files/etc/uci-defaults/99-fullcone <<'EOF'
#!/bin/sh
. /lib/functions.sh
enable_wan_fullcone() {
	local cfg="$1"
	[ "$(config_get "$cfg" name)" = "wan" ] || return 0
	uci set "firewall.$cfg.fullcone=1"
	uci set "firewall.$cfg.masq6=0"
	uci set "firewall.$cfg.fullcone6=0"
}
uci set firewall.@defaults[0].fullcone='1'
uci set firewall.@defaults[0].fullcone6='0'
config_load firewall
config_foreach enable_wan_fullcone zone
uci commit firewall
exit 0
EOF
chmod 755 files/etc/uci-defaults/99-fullcone
echo "Full Cone NAT（SONiC）内核 / nftables / firewall4 / LuCI 补丁已应用"

# 10b. 时间管控与 PPE 硬件卸载兼容：受控 MAC 打 ct mark 排除 flow offload，
#      并在 chain forward 的 established accept 之前阻断到期/时段外客户端，
#      避免已卸载旧流绕过时段规则。须在 001-sonic-fullcone.patch 之后应用。
cp "$BASE/patches/firewall4/002-hy3000-access-control.patch" package/network/config/firewall4/patches/
grep -q 'ac_managed_macs' package/network/config/firewall4/patches/002-hy3000-access-control.patch \
  || { echo "ERROR: 时间管控 PPE 兼容补丁缺失" >&2; exit 1; }
echo "时间管控 PPE 兼容补丁已应用"

# 11. EasyTier 最新版（v2.7.2）：核心二进制 + LuCI 管理面板
#     EasyTier/luci-app-easytier 的 easytier/Makefile 从官方 Release 下载预编译核心
#     （easytier-linux-aarch64-v2.7.2.zip），无需在 Actions 里交叉编译 Rust。
EASYTIER_VER=2.7.2
if [ -f feeds/easytier/version.mk ]; then
  sed -i "s/^EASYTIER_VERSION=.*/EASYTIER_VERSION=${EASYTIER_VER}/" feeds/easytier/version.mk
fi
if [ -f feeds/easytier/easytier/Makefile ]; then
  sed -i "s/PKG_VERSION:=\$(or \$(EASYTIER_VERSION),[0-9.]*)/PKG_VERSION:=\$(or \$(EASYTIER_VERSION),${EASYTIER_VER})/" \
    feeds/easytier/easytier/Makefile
fi
grep -q "${EASYTIER_VER}" feeds/easytier/version.mk \
  || { echo "ERROR: EasyTier 版本未锁定到 ${EASYTIER_VER}，检查 diy-part1.sh 的 feed" >&2; exit 1; }
echo "EasyTier 已锁定到 ${EASYTIER_VER}"

# 12. LuCI「状态 → 系统」增加 CPU 温度 / 频率显示，并在「架构」行后追加 MT7981 + 双核 CoreMark 分数
#     rpcd 新版对 sysfs 符号链接做 realpath 二次 ACL 校验，直接读 thermal_zone0/temp
#     会被拒绝；改由 ppe-traffic 采集器把温度/频率写入普通文件 /tmp/hy3000_status.json，
#     CoreMark 分数由开机自启脚本写入 /tmp/hy3000_coremark.json，ACL 均只授权普通文件。
STATUS_JS=feeds/luci/modules/luci-mod-status/htdocs/luci-static/resources/view/status/include/10_system.js
if [ -f "$STATUS_JS" ] && ! grep -q 'hy3000_status.json' "$STATUS_JS"; then
  python3 - "$STATUS_JS" <<'PY'
import re, sys
p = sys.argv[1]
s = open(p, encoding='utf-8').read()
if "'require fs'" not in s:
    s = "'require fs';\n" + s
s1, n1 = re.subn(r"uci\.load\('system'\)(?=\s*\]\);)",
                 "uci.load('system'), L.resolveDefault(fs.read('/tmp/hy3000_status.json'), null), L.resolveDefault(fs.read('/tmp/hy3000_coremark.json'), null)",
                 s, count=1)
pre = ("var _hs = data[5];\n"
       "\t\tvar _st = null;\n"
       "\t\ttry { _st = _hs && typeof _hs === 'object' ? _hs : JSON.parse(String(_hs || '')); } catch (e) {}\n"
       "\t\tvar _bm = null;\n"
       "\t\ttry { _bm = data[6] && typeof data[6] === 'object' ? data[6] : JSON.parse(String(data[6] || '')); } catch (e) {}\n")
s1b, n0 = re.subn(r"(\s*)var\s+fields\s*=\s*\[",
                  lambda m: m.group(1) + pre + m.group(1) + m.group(0).lstrip(),
                  s1, count=1)
inject = ("if (_st && _st.temp_c != null) {\n"
          "\t\tvar _wt = '';\n"
          "\t\tif (_st.wifi0_temp_c != null) _wt += ' \\u00b7 Wi-Fi 2.4G ' + _st.wifi0_temp_c + ' \\u00b0C';\n"
          "\t\tif (_st.wifi1_temp_c != null) _wt += ' \\u00b7 Wi-Fi 5G ' + _st.wifi1_temp_c + ' \\u00b0C';\n"
          "\t\tfields.push('CPU \\u6e29\\u5ea6', _st.temp_c + ' \\u00b0C' + _wt);\n"
          "\t\t}\n"
          "\t\tif (_st && _st.freq_label) fields.push('CPU \\u9891\\u7387', _st.freq_label);\n")
s2, n2 = re.subn(r"(\s*)var\s+table\s*=\s*E\('table',\s*\{\s*'class':\s*'table'\s*\}\);",
                 lambda m: m.group(1) + inject + m.group(1) + m.group(0).lstrip(),
                 s1b, count=1)
arch = ("_('Architecture'), (boardinfo.system||'') + "
        "(boardinfo.board_name==='philips,hy3000'?' (MT7981)':'') + "
        "(_st && _st.freq_mhz ? ' \\u00b7 ' + _st.freq_mhz + ' MHz' : '') + "
        "(_bm && _bm.ok ? ' \\u00b7 CoreMark ' + Math.round(_bm.score) + ' (' + (_bm.threads||2) + '\\u6838)' : '')")
s3, n3 = re.subn(r"_\('Architecture'\),\s*boardinfo\.system", lambda m: arch, s2, count=1)
if n1 != 1 or n0 != 1 or n2 != 1 or n3 != 1:
    sys.stderr.write('ERROR: 10_system.js 结构不符，无法注入温度/频率/跑分显示\n')
    sys.exit(4)
open(p, 'w', encoding='utf-8').write(s3)
PY
  grep -q 'CoreMark' "$STATUS_JS" || { echo "ERROR: 架构跑分显示补丁注入失败" >&2; exit 1; }
  echo "LuCI 架构行追加 MT7981 + 双核 CoreMark 分数，温度/频率显示已注入"
else
  echo "WARNING: 未找到 $STATUS_JS，状态页补丁未注入" >&2
fi

# 12b. Wi-Fi 芯片温度显示：CONFIG_HWMON=y 让 mt7915e 经 hwmon 导出 2.4G/5G 温度，
#      再给 Vantage 后端 thermal()、Vantage 无线卡片、LuCI 无线页 radio 行打显示补丁；
#      Vantage CPU 卡片仅显示中文「CPU 温度」，不再混入 Wi-Fi 温度
if [ -f "$BASE/tools/wifi_temp_patch.py" ]; then
  python3 "$BASE/tools/wifi_temp_patch.py" \
    package/luci-app-vantage/root/usr/share/rpcd/ucode/luci.vantage \
    package/luci-app-vantage/htdocs/luci-static/resources/view/vantage/overview.js \
    feeds/luci/modules/luci-mod-network/htdocs/luci-static/resources/view/network/wireless.js \
    || { echo "ERROR: Wi-Fi 温度显示补丁注入失败" >&2; exit 1; }
  grep -q '^CONFIG_HWMON=y' .config \
    || { echo "ERROR: CONFIG_HWMON 未开启，无法读取 Wi-Fi 温度" >&2; exit 1; }
  echo "Wi-Fi 芯片温度显示（hwmon + Vantage + 无线页）已注入"
else
  echo "WARNING: 未找到 tools/wifi_temp_patch.py，Wi-Fi 温度显示未注入" >&2
fi

# 12c. Mini Disk Manager 菜单从「服务」归入「系统」，与 partexp 一致
MD_MENU="package/feeds/mini_diskmanager/luci-app-mini-diskmanager/root/usr/share/luci/menu.d/luci-app-mini-diskmanager.json"
[ -f "$MD_MENU" ] || { echo "ERROR: 缺少 mini-diskmanager 菜单文件" >&2; exit 1; }
sed -i 's|admin/services/mini-diskmanager|admin/system/mini-diskmanager|g' "$MD_MENU"
grep -q '"admin/system/mini-diskmanager"' "$MD_MENU" \
  || { echo "ERROR: mini-diskmanager 菜单迁移失败" >&2; exit 1; }
echo "磁盘管理（Mini Disk Manager / Partexp）菜单已归入「系统」"

# 13. 新增功能关键符号校验
for opt in CONFIG_PACKAGE_easytier CONFIG_PACKAGE_luci-app-easytier \
           CONFIG_PACKAGE_kmod-tun CONFIG_PACKAGE_rpcd-mod-file; do
  grep -q "^${opt}=y" .config \
    || { echo "ERROR: ${opt} 未进入 .config，检查 .config 与 feeds" >&2; exit 1; }
done
echo "EasyTier / LuCI / kmod-tun / rpcd-mod-file 选包校验通过"

# 14. PPE 硬件加速 IP 流量统计 / 实时流量监控 / 应用分类审计
#     数据来自 /sys/kernel/debug/ppe0/entries 的硬件 MIB 计数与 conntrack 计数互补
#     （覆盖 PPE debugfs 未导出的 Wi-Fi 流），与 HW Offload / Full Cone 共存；
#     LuCI「状态 → IP 流量监控」展示 per-IP 主机名、实时速率、日/累计流量和应用分布。
for f in usr/bin/ppe-traffic \
         usr/share/ppe-traffic/collect.awk \
         usr/share/ppe-traffic/apps.map \
         etc/init.d/ppe-traffic \
         etc/config/ppe_traffic \
         etc/uci-defaults/99-ppe-traffic \
         etc/uci-defaults/99-hy3000-txpower \
         usr/share/luci/menu.d/luci-app-ppe-traffic.json \
         usr/share/rpcd/acl.d/luci-app-ppe-traffic.json \
         usr/share/luci/menu.d/luci-app-sing-box.json \
         usr/share/rpcd/acl.d/luci-app-sing-box.json \
         www/luci-static/resources/view/ppe-traffic/status.js \
         www/luci-static/resources/view/sing-box/general.js; do
  [ -f "files/$f" ] || { echo "ERROR: PPE 流量监控缺少 files/$f" >&2; exit 1; }
done
for f in usr/bin/ppe-traffic etc/init.d/ppe-traffic etc/uci-defaults/99-ppe-traffic \
         usr/bin/hy3000-coremark etc/init.d/hy3000-coremark \
         etc/uci-defaults/99-hy3000-share etc/uci-defaults/99-hy3000-txpower \
         usr/sbin/hy3000-access-control etc/init.d/hy3000-access-control \
         etc/uci-defaults/99-hy3000-access-control \
         etc/hotplug.d/net/99-hy3000-rps etc/init.d/hy3000-rps \
         etc/uci-defaults/99-hy3000-rps; do
  [ -f "files/$f" ] || { echo "ERROR: 缺少 files/$f" >&2; exit 1; }
  chmod 755 "files/$f"
done
# 保留配置刷机必须保住本地 root 密码：禁止注入清空 /etc/shadow 的 uci-defaults，
# 并显式声明 /etc/shadow 为 sysupgrade 保留文件（不依赖上游 keep.d 列表）
if ls files/etc/uci-defaults/*no-password* >/dev/null 2>&1; then
  echo "ERROR: 禁止注入清空 root 密码的 uci-defaults" >&2; exit 1
fi
grep -qx '/etc/shadow' files/lib/upgrade/keep.d/hy3000-root-password \
  || { echo "ERROR: 缺少 /etc/shadow 的 sysupgrade 保留声明" >&2; exit 1; }
for f in usr/share/luci/menu.d/luci-app-ppe-traffic.json \
         usr/share/rpcd/acl.d/luci-app-ppe-traffic.json \
         usr/share/luci/menu.d/luci-app-hy3000-commands-alias.json \
         www/luci-static/resources/view/ppe-traffic/status.js; do
  python3 -c "import json,sys; json.load(open(sys.argv[1],encoding='utf-8'))" "files/$f" 2>/dev/null \
    || python3 -c "import sys; s=open(sys.argv[1],encoding='utf-8').read(); assert \"'use strict'\" in s" "files/$f" \
    || { echo "ERROR: $f 语法校验失败" >&2; exit 1; }
done
grep -q '^CONFIG_PACKAGE_rpcd-mod-file=y' .config \
  || { echo "ERROR: rpcd-mod-file 未选中，LuCI 无法读取 PPE 统计 JSON" >&2; exit 1; }
echo "PPE 硬件加速 IP 流量统计 / 监控 / 应用分类审计已注入"

# 14b. sing-box 网页开关（luci-app-sing-box）
#     官方 OpenWrt 25.12 源仅有 sing-box 内核包，无独立 LuCI 面板；
#     这里内置轻量 LuCI 应用「服务 → sing-box 服务开关」，通过 UCI
#     sing-box.main.enabled 与 rc init start/stop 控制独立 sing-box 服务。
echo "sing-box 网页开关（luci-app-sing-box）已注入"

# 15. HY3000 CPU 固定频率基准（MT7981 无 cpufreq，频率由 BL2/ARMPLL 设定）
#     写入普通文件供采集器与 LuCI 展示；不改 DTS clock-frequency，避免影响 timer/NTP。
OC_MHZ="${CPU_OC_MHZ:-1300}"
case "$OC_MHZ" in ''|*[!0-9]*) OC_MHZ=1300 ;; esac
if [ "$OC_MHZ" -lt 1300 ] || [ "$OC_MHZ" -gt 2000 ]; then OC_MHZ=1300; fi
echo "$OC_MHZ" > files/etc/hy3000-cpu-oc
echo "HY3000 BL2 频率基准已写入: ${OC_MHZ} MHz（运行时优先读 cpufreq，缺失时显示该值）"

# 16. 双频功率解限：给 package/firmware/wireless-regdb 打 db.txt 补丁
#     wireless-regdb 的 db.txt 在 PKG_BUILD_DIR 中（源码包解压后），不在 feeds/package 目录，
#     因此必须以 patches/ 形式注入，由 Build/Prepare 自动应用后再用 db2fw.py 生成 regulatory.db。
#     v25.12.7 使用 wireless-regdb 2026.09.03，CN 规则为：
#       (2400 - 2483.5 @ 40), (20) / (5150 - 5250 @ 80), (23), NO-OUTDOOR, AUTO-BW
#       (5250 - 5350 @ 80), (20), NO-OUTDOOR, DFS, AUTO-BW / (5725 - 5850 @ 80), (33)
#     本补丁把 2.4G 20→25、5.2G 23→27、5.25-5.35G 20→27，保留 5.8G 的 33 dBm 与 DFS/NO-OUTDOOR。
#     EEPROM 0x441/0x445 目标功率与 99-hy3000-txpower 配合，由实机按备份流程单独上调。
REGDB_PKG=package/firmware/wireless-regdb
[ -f "$REGDB_PKG/Makefile" ] \
  || { echo "ERROR: 找不到 $REGDB_PKG，双频功率解限未应用" >&2; exit 1; }
mkdir -p "$REGDB_PKG/patches"
cp "$BASE/patches/regdb/001-hy3000-cn-txpower-unlock.patch" "$REGDB_PKG/patches/"
grep -q '(2400 - 2483.5 @ 40), (25)' "$REGDB_PKG/patches/001-hy3000-cn-txpower-unlock.patch" \
  || { echo "ERROR: regdb 补丁缺失" >&2; exit 1; }
echo "双频功率解限补丁已写入 wireless-regdb/patches（须实机 iw reg get 核对加载生效）"

# 16b. MT7981 安全动态调频驱动：主线 6.12 无 MT7981 cpufreq 驱动；注入的驱动
#      通过 stop_machine 先将 CPU 切到备用时钟，再安全改写 ARMPLL PCW，
#      提供 650/975/1300 MHz 按负载调频（默认 ondemand，上限 1300 MHz 不超频）。
#      寄存器基线只读校验不通过时不注册 cpufreq，安全退回 BL2 固定 1300 MHz。
#     注意：diy-part2.sh 在 make defconfig 前执行，此时内核源码尚未解压，
#      因此必须以 target/linux/mediatek/patches-6.12/ 补丁形式注入，由构建系统在
#      内核解压后自动应用（补丁已在 Linux 6.12 原文件上干跑校验通过）。
KPATCH_DIR=target/linux/mediatek/patches-6.12
KPATCH="$KPATCH_DIR/999-mt7981-cpufreq.patch"
[ -f "$BASE/patches/kernel/999-mt7981-cpufreq.patch" ] \
  || { echo "ERROR: 仓库缺少 $BASE/patches/kernel/999-mt7981-cpufreq.patch" >&2; exit 1; }
mkdir -p "$KPATCH_DIR"
cp "$BASE/patches/kernel/999-mt7981-cpufreq.patch" "$KPATCH"
# OpenWrt 的 make defconfig 只解析顶层 Kconfig，内核符号来自
# target/linux/mediatek/filogic/config-6.12：驱动与默认 governor 必须写进该文件，
# .config 中的内核符号会在 defconfig 时被清掉，不能作为校验依据。
KCFG="target/linux/mediatek/filogic/config-6.12"
grep -q '^CONFIG_MT7981_CPUFREQ=y' "$KCFG" || echo 'CONFIG_MT7981_CPUFREQ=y' >> "$KCFG"
sed -i 's/^# CONFIG_CPU_FREQ_DEFAULT_GOV_ONDEMAND is not set$/CONFIG_CPU_FREQ_DEFAULT_GOV_ONDEMAND=y/' "$KCFG"
sed -i 's/^CONFIG_CPU_FREQ_DEFAULT_GOV_USERSPACE=y$/# CONFIG_CPU_FREQ_DEFAULT_GOV_USERSPACE is not set/' "$KCFG"
grep -q '^CONFIG_CPU_FREQ_DEFAULT_GOV_ONDEMAND=y' "$KCFG" \
  || echo 'CONFIG_CPU_FREQ_DEFAULT_GOV_ONDEMAND=y' >> "$KCFG"
grep -q '^CONFIG_MT7981_CPUFREQ=y' "$KCFG" \
  || { echo "ERROR: CONFIG_MT7981_CPUFREQ 未写入 $KCFG" >&2; exit 1; }
echo "MT7981 安全动态调频内核补丁已注入（650/975/1300 MHz，默认 ondemand，上限 1300 MHz）"

# 16.5 MT7981 双频 WED 硬件卸载：
#     OpenWrt 25.12 官方 0107 补丁已用 band_idx 区分 2.4G/5G 的 WDMA 队列，
#     但 MT7981 wmac 的 WED 转发 WCID 仍为 0x3ff，导致无 BND 绑定；
#     追加 0108 补丁改用真实 station WCID，与官方 0107 顺序兼容。
MT76P="package/kernel/mt76/patches/0108-mt7981-wed-wcid.patch"
mkdir -p "$(dirname "$MT76P")"
cp "$BASE/patches/mt76/0108-mt7981-wed-wcid.patch" "$MT76P"
grep -q 'is_mt7915(&dev->mt76) || is_mt798x(&dev->mt76))' "$MT76P" \
  || { echo "ERROR: mt76 WED WCID 补丁缺失" >&2; exit 1; }
mkdir -p files/etc
grep -q '^options mt7915e wed_enable=Y$' files/etc/modules.conf 2>/dev/null \
  || echo 'options mt7915e wed_enable=Y' >> files/etc/modules.conf
echo "MT7981 双频 WED 硬件卸载补丁与默认开启配置已注入"

# 17. 本轮新增功能关键符号校验（缺失则硬失败，避免编出缺插件的固件）
for opt in CONFIG_PACKAGE_luci-app-vantage CONFIG_PACKAGE_luci-theme-vantage \
           CONFIG_PACKAGE_luci-app-mini-diskmanager CONFIG_PACKAGE_luci-app-partexp \
           CONFIG_PACKAGE_luci-compat \
           CONFIG_PACKAGE_luci-app-route-tool \
           CONFIG_PACKAGE_luci-app-samba4 CONFIG_PACKAGE_samba4-server \
           CONFIG_PACKAGE_luci-app-access-control CONFIG_PACKAGE_coremark \
           CONFIG_COREMARK_ENABLE_MULTITHREADING \
           CONFIG_PACKAGE_wireless-regdb \
           CONFIG_CPU_FREQ CONFIG_CPU_FREQ_GOV_ONDEMAND \
           CONFIG_CPU_FREQ_GOV_SCHEDUTIL CONFIG_MT7981_CPUFREQ; do
  grep -q "^${opt}=y" .config \
    || { echo "ERROR: ${opt} 未进入 .config，检查 .config 与 feeds" >&2; exit 1; }
done
grep -q '^CONFIG_COREMARK_NUMBER_OF_THREADS=2$' .config \
  || { echo "ERROR: CoreMark 线程数不为 2，无法双核全速跑分" >&2; exit 1; }
grep -q '^CONFIG_TARGET_DEVICE_mediatek_filogic_DEVICE_philips_hy3000=y' .config \
  || { echo "ERROR: HY3000 设备未选中" >&2; exit 1; }
for dev in cmcc_rax3000m qihoo_360t7 cetron_ct3003; do
  if grep -q "^CONFIG_TARGET_DEVICE_mediatek_filogic_DEVICE_${dev}=y" .config; then
    echo "ERROR: 本 fork 仅保留 HY3000，不应选中 ${dev}" >&2; exit 1
  fi
done
echo "Vantage 1.5.3 / 磁盘管理 / eMMC 工具 / Samba / 时间管控 / CoreMark / 单设备选包校验通过"

# 17. 刷新注入的 LuCI 静态资源 mtime：OpenWrt 构建的 SOURCE_DATE_EPOCH 会让不同版本固件的
#     JS 文件 Last-Modified/ETag 完全一致，导致浏览器缓存旧版 zones.js / status.js，
#     表现为「Full Cone 选项不显示」「PPE 页面仍报旧错误」。每次构建刷新时间戳以强制缓存失效。
find files/www/luci-static/resources/view -type f -exec touch {} +

# 18. 安全默认提示（开放 Wi-Fi + root 空密码 + 局域网共享）
echo "NOTE: 默认 Wi-Fi SSID 'Openwrt' 无密码、root 空密码、Samba 仅 LAN 且 guest 只读；请首次登录后尽快加固。"
echo "diy-part2 done."
