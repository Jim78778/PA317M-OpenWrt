# PA317M-OpenWrt

JCG PA317M（MT7981B / 256MB DDR3 / 128MiB SPI-NAND NMBM / 2.5G EN8811H WAN / 1G EN8801SC LAN）的 OpenWrt 25.12.4 GitHub Actions 自动构建。

## 方法
采用恩山帖 [thread-8477139](https://www.right.com.cn/forum/thread-8477139-1-1.html) 的思路：
- OpenWrt `v25.12.4`
- `mediatek/mtk-openwrt-feeds` commit `db891987bb75c9b396d9d00730aa007230c92561`
- 清理脚本 + `25.12/patches-base`（PPE/flowtable/nft-offload/WED）+ `25.12/files`（含 `patches-6.12/999-ppe-*`、`999-wed-*`、`999-eth-*`）
- `mac80211/25.12` patches-base + files（mt76/mac80211/hostapd/wifi-scripts、WED `wed_enable=1`）
- PA317M 设备支持：`device/dts/mt7981b-jcg-pa317m.dts`、`device/filogic.mk.fragment`、`02_network` 的 `jcg,pa317m` 分支

## 固件默认行为（首次启动 `files/etc/uci-defaults/99-pa317m`）
- 网络：正常 DHCP（WAN=eth1 2.5G，LAN=eth0 1G，无交换机/DSA），LAN 192.168.1.1
- Wi-Fi：2.4G `CHINANET_CMCC`（HE20 ch4），5G `CHINANET_CMCC_5G`（HE160 ch36），密码 `1234567890`，国家 CN
- 硬件加速：`firewall.@defaults[0].flow_offloading=1`、`flow_offloading_hw=1`（PPE + WED）
- LED：GPIO LED DTS `default-state = "off"` + 首启全关 trigger/亮度；EN8801SC `led_cfg` 全 `LED_DISABLE`；EN8811H v2.0.7 驱动 rules=0 + `AIR_LED_MODE_DISABLE`
- LuCI 中文、bootstrap 主题（猫饭主题不在上游 feed，未包含）

## 构建与下载
仓库 Actions → `Build PA317M OpenWrt 25.12 (mtk feed HNAT)` → Run workflow（或 push main 自动触发）。
成功后产物在 release `pa317m-v25.12.4-build<N>`：
- `pa317m-openwrt-25.12.4-sysupgrade.bin`（后处理版：FIT `/rootfs` 节点 + fwtool metadata；后处理失败时自动回退原始包）
- `sha256sums.txt`、`build.log`

## 刷机
1. 断电重启，长按复位键 3 秒进入 U-Boot Web failsafe（192.168.1.1）
2. 上传 `pa317m-openwrt-25.12.4-sysupgrade.bin`（sysupgrade tar，U-Boot 单槽写入 UBI 卷 `kernel`/`rootfs`）
3. 重启后在 OpenWrt 里可继续用 LuCI 刷后续 `sysupgrade.bin`

注意：
- 新版 U-Boot（`Jim78778/PA317M-U-Boot`，Yuzhii 2025 树）未开 `CONFIG_MTK_DUAL_BOOT`，是单槽 `kernel`/`rootfs`，内核 rootfs 由 OpenWrt 内核补丁 491/493 自动挂载 `ubiblock` rootfs（DTS 不要写 `chosen/rootdisk`）。
- 如果板子还在旧双槽 U-Boot（slot 1 = kernel2/rootfs2），从旧固件 LuCI 直接 sysupgrade 会写到 kernel/rootfs 槽；建议直接走 U-Boot Web failsafe 刷入。
