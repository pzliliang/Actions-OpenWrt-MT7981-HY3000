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

# 1c. 磁盘管理 / eMMC 分区助手 / 客户端上网时间管控（固定已核实版本）
echo 'src-git mini_diskmanager https://github.com/4IceG/luci-app-mini-diskmanager.git;main' >>feeds.conf.default
# rothdren-lion/luci-app-route-tool v0.3.33-1
echo 'src-git route_tool https://github.com/rothdren-lion/luci-app-route-tool.git;80b5bb63071d74e8cefb33d5e8b911c088151cc3' >>feeds.conf.default
# securecrt/luci-access-control v0.4.5
echo 'src-git access_control https://github.com/securecrt/luci-access-control.git;01975d9e1c7f85218809f85627bac5e89f3d9201' >>feeds.conf.default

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
