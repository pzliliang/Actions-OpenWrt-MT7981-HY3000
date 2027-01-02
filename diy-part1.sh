#!/bin/bash
#
# RAX3000M / 360T7 / CT3003 定制版 diy-part1.sh
# 作用：在更新 feeds 之前，引入 PassWall2 依赖与 Vantage 主题
# 执行目录：OpenWrt 源码根目录
#
set -e

# 1. PassWall2：Xray 内核 + nftables 透明代理
#    官方 OpenWrt 的 packages feed 里没有 xray-core / chinadns-ng 等依赖，也不带 passwall2 面板，
#    因此追加两个第三方源（PassWall 项目已迁移到 Openwrt-Passwall 组织，xiaorouji/* 旧地址已 404）
echo 'src-git passwall_packages https://github.com/Openwrt-Passwall/openwrt-passwall-packages.git;main' >>feeds.conf.default
echo 'src-git passwall2 https://github.com/Openwrt-Passwall/openwrt-passwall2.git;main' >>feeds.conf.default

# 1b. EasyTier 官方 LuCI 与核心包（版本在 diy-part2.sh 锁定到 v2.7.2）
echo 'src-git easytier https://github.com/EasyTier/luci-app-easytier.git;main' >>feeds.conf.default

# 1c. 磁盘管理：4IceG Mini Disk Manager（LS 版界面）+ sirpdboy Partexp 一键扩容/挂载
#     两者均为标准 feeds 子目录布局，25.12 原生 apk / ucode 兼容；
#     parted 直接使用官方 packages feed，不再由 diskman 自带 Makefile 覆盖。
echo 'src-git mini_diskmanager https://github.com/4IceG/luci-app-mini-diskmanager.git;main' >>feeds.conf.default
echo 'src-git partexp https://github.com/kiddin9/luci-app-partexp.git;main' >>feeds.conf.default
# eMMC 分区助手 / 客户端上网时间管控 securecrt/luci-access-control v0.4.5
echo 'src-git access_control https://github.com/securecrt/luci-access-control.git;v0.4.5' >>feeds.conf.default

# 1d. route-tool 是单包仓库（Makefile 在根目录），scripts/feeds 索引器无法解析根 Makefile，
#     因此直接检出 tag v0.3.33-1 并拷入 package/，由 make defconfig 正常识别。
rm -rf /tmp/route-tool-src package/luci-app-route-tool
git clone --depth 1 --branch v0.3.33-1 https://github.com/rothdren-lion/luci-app-route-tool.git /tmp/route-tool-src \
  || git clone --depth 1 https://github.com/rothdren-lion/luci-app-route-tool.git /tmp/route-tool-src
mkdir -p package/luci-app-route-tool
cp -rf /tmp/route-tool-src/. package/luci-app-route-tool/
rm -rf package/luci-app-route-tool/.git
[ -f package/luci-app-route-tool/Makefile ] || { echo "ERROR: route-tool Makefile 缺失" >&2; exit 1; }
echo "route-tool: $(grep -m1 '^PKG_VERSION:=' package/luci-app-route-tool/Makefile || echo unknown)"

# 2. 引入 Vantage 1.5.1 主题 + 仪表盘（LuCI 官方源没有这两个包，单独拉源码）
rm -rf /tmp/vantage-src
git clone --depth 1 --branch v1.5.1 https://github.com/anothaDev/luci-theme-vantage.git /tmp/vantage-src \
  || git clone --depth 1 https://github.com/anothaDev/luci-theme-vantage.git /tmp/vantage-src
rm -rf package/luci-theme-vantage package/luci-app-vantage
[ -d /tmp/vantage-src/luci-theme-vantage ] || { echo "ERROR: Vantage 主题目录缺失" >&2; exit 1; }
[ -d /tmp/vantage-src/luci-app-vantage ] || { echo "ERROR: Vantage 仪表盘目录缺失" >&2; exit 1; }
cp -rf /tmp/vantage-src/luci-theme-vantage package/
cp -rf /tmp/vantage-src/luci-app-vantage package/
echo "Vantage: $(git -C /tmp/vantage-src describe --tags --always 2>/dev/null || echo unknown)"

# 3. 打印 feeds 列表，方便日志核对
cat feeds.conf.default
