# Actions-OpenWrt-MT7981-HY3000

面向 **Philips HY3000**（MT7981B / eMMC / MT7976CN）的 OpenWrt 固件自动编译仓库，仅产出该机型的 sysupgrade 固件，不混入其他设备镜像。

## 基本信息

| 项目 | 内容 |
| --- | --- |
| 上游 | OpenWrt `v25.12.7`（Linux 6.12 LTS） |
| 目标设备 | `philips_hy3000`（`mediatek/filogic`），eMMC 分区布局 |
| 固件产物 | `openwrt-25.12.6-mediatek-filogic-philips_hy3000-squashfs-sysupgrade.bin` + `sha256sums` |
| 默认地址 | LAN `192.168.10.1`（failsafe 同网段） |
| 默认登录 | `root`，空密码；Wi-Fi SSID `Openwrt`，2.4G / 5G 均无密码 |
| 界面 | 简体中文，Vantage 主题，时区 `CST-8` |
| 网络 | IPv4 单栈，默认开启 BBR 与硬件流卸载（Flow Offload / PPE） |
| CPU | `mt7981-cpufreq` 动态调频 650 / 975 / 1300 MHz，上限原厂 1300 MHz，不超频 |

## 主要功能

- **网络与代理**：PassWall2（sing-box + nftables 透明代理）、Full Cone NAT、WireGuard、ZeroTier、EasyTier、SQM、DDNS、UPnP、WOL、802.11k/v/r 漫游
- **管理与监控**：PPE 硬件流量统计（含设备名与应用分类）、客户端时间管控、按设备流量统计、Wi-Fi 定时开关、磁盘管理、eMMC 分区助手、网页终端 ttyd、自定义命令
- **共享与服务**：Samba 局域网共享、CoreMark 跑分与硬件状态页
- **状态显示**：网络状态 LED（有网蓝亮 / 断网红亮）、系统页 CPU 温度与频率实时显示

## 构建与下载

在 **Actions → OpenWrt Builder → Run workflow** 手动触发；构建完成后到 **Releases** 下载最新的 `sysupgrade.bin` 与 `sha256sums`。

## 刷机提示

- 固件仅替换 kernel / rootfs，**不含 BL2 / U-Boot / GPT**；需已刷好适配 HY3000 的 U-Boot 与分区表。可在 U-Boot WebUI 刷入，或已在 OpenWrt 下用 `sysupgrade` 保留配置升级。
- 默认无密码且开放 Wi-Fi，仅限可信环境；首次登录后请立即设置 root 密码与 Wi-Fi 密码。
- 刷机与改分区有风险，请提前备份 `factory` 分区并准备 USB-TTL 救砖手段。
