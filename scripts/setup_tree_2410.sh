#!/bin/bash
# 把恩山帖 thread-8477139 的 mtk-openwrt-feeds 补丁集 + PA317M 设备支持合入 OpenWrt v24.10.x 树。
# 24.10 = kernel 6.6，HNAT 走 KernelPackage/kmod-mediatek_hnat（由 OpenWrt 自动合成内核 config）。
# 用法：在 OpenWrt 源码根目录执行： setup_tree_2410.sh <mtkfeeds-clean 路径> <本仓库根目录>
set -euo pipefail

MTK="$(cd "$1" && pwd)"
REPO="$(cd "$2" && pwd)"
OWRT="$PWD"
BR="24.10"

echo "== OpenWrt: $OWRT"
echo "== mtk feed: $MTK (branch $BR)"
echo "== repo: $REPO"

# ---------- 1. patches-base ----------
shopt -s nullglob

apply_set() {
	local dir="$1" tag="$2" n=0
	echo "===== apply $tag ====="
	if [ ! -d "$dir" ]; then
		echo "ERROR: $dir not found"
		return 1
	fi
	for p in "$dir"/*.patch; do
		if patch -p1 -N --batch --no-backup-if-mismatch < "$p" >/dev/null 2>&1; then
			echo "ok   $(basename "$p")"
			n=$((n + 1))
		else
			echo "WARN $(basename "$p") failed"
			find . -name '*.rej' -delete
		fi
	done
	echo "applied $n patches ($tag)"
}

# 1a. 关键：unified filogic 24.10 集
#     0010 去掉 builtin 2p5ge、0012/0015 Airoha PHY 包、0014 KernelPackage/kmod-mediatek_hnat
#     这一集是 HNAT 能进 .config（CONFIG_PACKAGE_kmod-mediatek_hnat=m）的唯一来源；
#     顶层的 24.10/patches-base 只有 MTK RFB 的 DTS/镜像定义，没有 hnat。
apply_set "$MTK/autobuild/unified/filogic/$BR/patches-base" "autobuild/unified/filogic/$BR/patches-base"

# 3200 dnsmasq 2.92.2 升级补丁基于 RELEASE=5 的 2.90，而 OpenWrt v24.10.3 主干是
# RELEASE=4：Makefile 版本 hunk（PKG_RELEASE 5->2、PKG_HASH）上下文不匹配 FAILED，
# 但同补丁里 200-ubus_dns.patch 的旧 2.90 上下文能匹配主干，被成功覆盖成 2.92 上下文新版，
# 最终形成"dnsmasq-2.90 源码 + 2.92 版 200 补丁"错配，prepare 阶段 200-ubus_dns.patch
# Hunk FAILED（package/network/services/dnsmasq/compile Error 1）。dnsmasq 走主干官方
# 2.90（0001/0002/0003/100/200 全为 2.90 上下文，官方构建本就匹配），剥离该升级补丁。
rm -f "$MTK/$BR/patches-base/3200-package-dnsmasq-v2_92-upgrade.patch"

# 1b. MTK RFB 专用（mt7988/mt7987 的 DTS、镜像定义；与 PA317M 无关，失败不影响）
apply_set "$MTK/$BR/patches-base" "$BR/patches-base" || true

# ---------- 2. 24.10 files + filogic 24.10 files ----------
echo "===== [2/7] copy $BR/files ====="
cp -avfL "$MTK"/$BR/files/. "$OWRT"/
echo "===== copy autobuild/unified/filogic/$BR/files ====="
cp -avfL "$MTK"/autobuild/unified/filogic/$BR/files/. "$OWRT"/

# feed 根目录 tools/ 提供 patches-base 里 0980/0981 声明的 host 工具源码
# （fdt-patch-dm-verify、ar-tool）。只拷 $BR/files 不带这里的 tools/，
# tools/Makefile 里的 tools-y += 就指向不存在的目录，编译时报
# `tools/fdt-patch-dm-verify: No such file or directory`。
echo "===== copy mtk feed root tools (host tools) ====="
for d in "$MTK"/tools/*/; do
	[ -d "$d" ] || continue
	name=$(basename "$d")
	if [ -d "$OWRT/tools/$name" ]; then
		echo "skip tools/$name (already present)"
	else
		cp -avfL "$d" "$OWRT/tools/$name"
	fi
done

# EN8811H 驱动更新补丁若含超大 hunk（>500 行新增），在 6.6 树上会 Hunk FAILED；
# 剥离这类与网口功能无关的 debugfs 大块，仅保留功能 hunk。
python3 - <<'STRIP_PATCH_PY'
import glob, os
for p in glob.glob('target/linux/mediatek/patches-6.6/*en8811h*.patch'):
    lines = open(p).read().splitlines(keepends=True)
    out, i, n, stripped = [], 0, len(lines), 0
    while i < n:
        if lines[i].startswith('@@ '):
            j = i + 1
            while j < n and not lines[j].startswith('@@ ') and not lines[j].startswith('diff --git'):
                j += 1
            added = sum(1 for x in lines[i:j] if x.startswith('+') and not x.startswith('+++'))
            if added > 500:
                print('strip oversized hunk in %s: %s (added %d)' % (os.path.basename(p), lines[i].strip(), added))
                stripped += 1
            else:
                out.extend(lines[i:j])
            i = j
        else:
            out.append(lines[i])
            i += 1
    if stripped:
        open(p, 'w').write(''.join(out))
STRIP_PATCH_PY

# ---------- 3. mac80211 patches-base ----------
echo "===== [3/7] apply mac80211 patches-base ====="
MAC="$MTK"/autobuild/unified/filogic/mac80211/$BR

# 剥离 feed 0003 hostapd Makefile 升级补丁：它把上游 hostapd 从主干 2024-09-15
# 5ace39b 升到 2025-05-23 4b8ac10c，配套 245 个 feed 私有补丁（0001 上游 06-19 bundle
# + MTK 私有 MLD/PP/EPCS 扩展）与该源码基线在结构定义上整体错配——编译期报
# bss_config 无 mld_ap、hostapd_data 无 mld/mld_link_id/eht_mld_bss_param_change、
# hapd_interfaces 无 mld_count/mld、struct hostapd_mld 未定义、punct_bitmap 缺成员。
# 本地核对 245 补丁：这些成员声明 hunk 不在补丁集（仅使用侧引用），源码又无可达镜像
# 不能 dry-run 修补。回退主干官方 hostapd（5ace39b + 主干官方补丁），mt76 标准栈
# （kmod-mt7915e + kmod-mt7981-firmware）不依赖 feed hostapd 私有扩展。
rm -f "$MAC/patches-base/0003-hostapd-package-makefile-ucode-files.patch"

# 剥离 0004 mac80211 Makefile 补丁：它按 feed 自己的 backports 6.16 基线编写，hunk1
# （PKG_VERSION 6.12.61->6.16、PKG_HASH、SOURCE_PATH:=./src）与 v24.10.3 主干 6.12.44
# 版本号上下文不符而 FAILED，但 hunk4 却成功注入孤立的 `$(CP) $(SOURCE_PATH)/*` 拷贝行。
# SOURCE_PATH 未定义后 `$(CP) /*` 展开成 `cp -fpR /* <build_dir>`，把根目录整树递归复制
# 进 build_dir，几分钟内把 /builder(132G) 与根盘吃光（build_dir 130G、inode 100%），
# 后续打 mac80211 补丁时 patch 写临时文件 No space left on device。feed 拷入的 118 个
# subsys 补丁（0001 为 65078 行 backports 整体 bump）同样配套 6.16 基线，与主干 6.12.44
# 错配；包目录下也无补丁假设的 src/ 源码目录。无线栈回退主干官方标准 mt76 栈，不依赖
# feed MTK 私有 backports/src，与 hostapd 回退同思路。
rm -f "$MAC/patches-base/0004-mac80211-package-makefile.patch"

for p in "$MAC"/patches-base/*.patch; do
	if patch -p1 -N --batch --no-backup-if-mismatch < "$p" >/dev/null 2>&1; then
		echo "ok   $(basename "$p")"
	else
		echo "WARN: $(basename "$p") failed"
		find . -name "*.rej" -delete
	fi
done
# 默认 wpad 改为 openssl 完整版
sed -i 's/wpad-basic-mbedtls/wpad-openssl/g' target/linux/mediatek/filogic/target.mk

# ---------- 4. remove_list 删除旧补丁/源码 ----------
echo "===== [4/7] remove_list ====="
if [ -f "$MAC/remove_list.txt" ]; then
	while IFS= read -r rel; do
		[ -n "$rel" ] || continue
		case "$rel" in \#*) continue ;; esac
		if [ -e "$rel" ]; then
			echo "rm -rf $rel"
			rm -rf "$rel"
		fi
	done < "$MAC/remove_list.txt"
fi

# ---------- 5. mac80211 files ----------
echo "===== [5/7] copy mac80211 $BR/files ====="
cp -avfL "$MAC"/files/. "$OWRT"/

# 回退主干官方 hostapd：上面 cp 带入的 245 个 feed 私有补丁（hostapd/patches/）与上游
# 4b8ac10c 源码结构定义整体错配，编译期缺 MLD/PP 成员（见 0003 剥离注释）。remove_list
# 已先删掉主干 patches，这里从 clone 的 git HEAD 恢复主干 hostapd 包（Makefile/patches/
# files），清掉 feed 覆盖的补丁与 .uc。git checkout 失败则退化为只删 feed 补丁目录，
# 保留已剥离 0003 后的主干 Makefile。
rm -rf package/network/services/hostapd
if git -C "$OWRT" checkout HEAD -- package/network/services/hostapd 2>/dev/null; then
	echo "restored trunk hostapd package from git HEAD"
else
	echo "WARN: git checkout hostapd failed, feed patches removed"
fi

# 回退主干官方无线包：上面 cp files 带入的 feed MTK 私有改造（mac80211 118 个 subsys
# 补丁 + mt76 150 个补丁与 src/firmware/mt7996）配套 feed backports 6.16/MTK src，与
# 主干 6.12.44 错配；0004 可能残留的 Makefile 改造一并清掉。从 clone 的 git HEAD 恢复
# 主干 Makefile/patches（mt76 上游源码来自 dl tarball，树内无 src/），无线栈走标准 mt76。
rm -rf package/kernel/mac80211
if git -C "$OWRT" checkout HEAD -- package/kernel/mac80211 2>/dev/null; then
	echo "restored trunk mac80211 package from git HEAD"
else
	echo "WARN: git checkout mac80211 failed, feed subsys patches kept"
fi
rm -rf package/kernel/mt76
if git -C "$OWRT" checkout HEAD -- package/kernel/mt76 2>/dev/null; then
	echo "restored trunk mt76 package from git HEAD"
else
	echo "WARN: git checkout mt76 failed, feed mt76 patches/src kept"
fi

# 上游 mt76 6467af3b 的 mt7915/mmio.c 按标量写 wed->wlan.wpdma_tx；feed 内核补丁
# 999-3060（mt7987 hwpath）把内核头 include/linux/soc/mediatek/mtk_wed.h 的该字段
# 升级为 u32 wpdma_tx[MTK_WED_TX_QUEUES] 数组，标量赋值在编译期报
# "assignment to expression with array type"（mt7915/mmio.c:661,687）。MT7981 单 TX
# 队列，取下标 0 适配数组，写法与 feed 私有 mt76 0060 补丁的 wpdma_tx[0] 一致。
mkdir -p package/kernel/mt76/patches
cp -f "$REPO"/device/patches/200-mt76-mt7915-wed-wpdma-tx-index0.patch package/kernel/mt76/patches/

# 若存在改动 mt7988d-rfb.dts 的补丁（6.6 树没有该 DTS 时会 No file to patch），移除
rm -f target/linux/mediatek/patches-6.6/999-wed-06-dts-88d-option-type-2-support.patch

# MT7988/MT7987 RFB 参考板专用的 DTS/dtsi 补丁，与 PA317M(MT7981) 无关。
# 其中 999-2003 在 6.6.104 上对 mt7988a-rfb-eth*-aqr.dtso Hunk FAILED，
# 其余几个同组补丁改动的 dts/dtsi 6.6.104 上下文也对不上，直接整体剔除，
# 避免 target/linux/prepare 阶段被无关参考板 DTS 卡住。
for dts_p in \
	999-2001-arm64-dts-mt7988-aqr-10gphy-disable-eee.patch \
	999-2002-arm64-dts-mt7988-increase-mdc-for-aqr-10gphy.patch \
	999-2003-arm64-dts-mt7988-use-software-reset-for-aqr-10gphy.patch \
	999-2004-arm64-dts-mt7988-fix-typo-for-the-LAN-and-WAN-MAC-address.patch \
	999-2005-arm64-dts-mt7988-add-cpufreq-cooling-device.patch \
	999-2006-arm64-dts-mt7988-add-pcie-wifi-reset-support.patch \
	999-2138-dts-add-zts8232.patch \
	999-3056-dts-88d-option-type-2-support.patch \
; do
	rm -f "target/linux/mediatek/patches-6.6/$dts_p"
done

# 2773 动态 RX buffer 调整 / 按 MTU 同步 PPE MTU：补丁按 MTK vendor 内核上下文编写，
# 6.6.104 主线 mtk_change_mtu 结构不同，Hunk #7/#8 FAILED；且其引用的
# mtk_max_gmac_mtu / mtk_ppe_update_mtu 在主线 6.6.104 与其余 feed 补丁里均无定义，
# 即使硬贴上下文也会在链接期缺符号。属以太网增强特性（非 HNAT/PHY/WED 必需），剔除。
rm -f target/linux/mediatek/patches-6.6/999-2773-net-ethernet-mtk_eth_soc-add-dynamic-rx-buffer-adjustment-support.patch

# 2779 Aeonsemi AS21xxx PHY：独立 2.5G PHY，PA317M 用 EN8811H(Airoha)+EN8801SC，
# 不接该 PHY。补丁按 vendor 内核 phy/Makefile 行序编写，6.6.104 主线 Makefile 顺序对不上，
# Hunk #1 FAILED；仅给该 PHY 加 Kconfig source 与 Makefile obj，与 HNAT/WED/EN8811H 无关，
# 剔除。其驱动源码目录随 files-6.6 拷入但 Makefile 不引 obj，不会被编译。
rm -f target/linux/mediatek/patches-6.6/999-2779-net-phy-add-aeonsemi-as21xxx-support.patch

# 3007 PPE roaming handler：按 MAC 卸载/重建流表项的漫游增强（roaming_start/stop、
# foe_mac_match、teardown_by_roaming），属以太网流表附加特性，非 HNAT/WED/PHY 必需。
# 补丁按 vendor 内核 mtk_ppe.h 349 行上下文编写，6.6.104 主线顺序对不上，Hunk #1 FAILED。
# 已核对：roaming_* 符号仅被本补丁自身引用，HNAT 核心 2745 不依赖；剔除安全。
rm -f target/linux/mediatek/patches-6.6/999-3007-net-ethernet-mtk_ppe-add-roaming-handler.patch

# 3014/3016/3018 nft_flow_offload 桥接/DSCP/内存泄漏组：3014 把 nft_dev_fill_forward_path
# 签名改成 net_device_path_ctx 新 API，并把路由/桥接两条路径拆成 nft_flow_route_routing /
# nft_flow_route_bridging，按较新内核（vendor/6.12 风格）结构编写。6.6.104 主线
# nft_flow_offload.c 仍是旧 API（dev_fill_forward_path、nft_flow_route 旧名），
# DEV_PATH_BR_VLAN_UNTAG 也在 BRIDGE 的 vlan_mode 内层 switch，Hunk #6 结构不符 FAILED，
# 非偏移可修。3016 调用 3014 新增的 nft_flow_offload_is_bridging / nft_flow_route_bridging；
# 3018 基于 3014 拆分后的 nft_flow_route_routing 与新签名 nft_dev_forward_path(pkt,...)，
# 不剔必 FAILED。三者全为 nft 侧 static 内部函数，HNAT 核心 2745 与 xt 侧(3000/3004/3017)
# 均不引用；剔除后路由流量 nft offload 仍走主线，桥接流量不做 nft 软件卸载，MTK 硬件 HNAT
# 走 mtk_eth_soc 层不受影响。
rm -f target/linux/mediatek/patches-6.6/999-3014-netfilter-add-bridging-support-to-the-nft_flow_offload.patch
rm -f target/linux/mediatek/patches-6.6/999-3016-netfilter-add-DSCP-learning-flow-to-nft_flow_offload.patch
rm -f target/linux/mediatek/patches-6.6/999-3018-netfilter-fix-memory-leak-issue-for-the-nft_flow_offload.patch

# 3022 PPE keep-DSCP toggle：给 foe entry 加保留 DSCP/ECN 位（MTK_FOE_UDF_KEEP_DSCP/ECN）
# 并加 debugfs 开关，属 PPE/流表附加增强，非 HNAT/WED/PHY 必需。补丁在 mtk_eth_soc.h 的
# struct mtk_eth 里假设 u8 qos_toggle; 紧邻 debug_level（qos_toggle 由 3003/3019 等补丁
# 加入），6.6.104 主线顺序不同，Hunk #1 at 1708 FAILED。已全 feed 核对：dscp_toggle /
# KEEP_DSCP / KEEP_ECN 仅被本补丁自身引用，HNAT 核心 2745 与其余保留补丁均不依赖；剔除安全。
rm -f target/linux/mediatek/patches-6.6/999-3022-net-ethernet-mtk_ppe-add-keep-dscp-toggle.patch

# 3026 nft_flow_offload macvlan 支持：在 nft_dev_path_info 的 switch 里加
# case DEV_PATH_MACVLAN 分支，属 nft 侧流卸载附加增强，非 HNAT/WED/PHY 必需。
# 补丁基于 vendor 内核 nft_flow_offload.c 结构编写，6.6.104 主线 switch 顺序/上下文
# 不同，Hunk #1 at 212 FAILED。DEV_PATH_MACVLAN 枚举由 3020 在 netdevice.h 定义，
# xt 侧 macvlan 卸载也由 3020 保留；剔除 3026 后 nft 遇 MACVLAN 走 default，无缺符号，
# HNAT 核心 2745 不依赖。
rm -f target/linux/mediatek/patches-6.6/999-3026-nft_flow_offload-add-macvlan-support.patch

# ---------- 6. PA317M device integration ----------
echo "===== [6/7] integrate PA317M ====="
# dtc 1.7.1 host/target 包在新版 GCC 下被 -Werror 升级为 error（hostpkg/dtc-1.7.1/
# .built Error 1）：(1) fdt_overlay.c 的 sep 声明为非 const，memchr 来自 const 路径
# 被判 discarded-qualifiers，补丁把 sep 置 const（endptr 保持 char*，strtoul 第二参要
# char**）；(2) fdtput.c create_node 形参误标 const char* 但函数体要改写该串，去 const
# 的 cast 又触发 -Wcast-qual，故把形参直接改成 char*。package/utils/dtc/patches 对
# host 与 target 同时生效。
mkdir -p package/utils/dtc/patches
cp -f "$REPO"/device/patches/000-dtc-fdt-overlay-const-qualifier.patch package/utils/dtc/patches/

cp -f "$REPO"/device/dts/mt7981b-jcg-pa317m.dts target/linux/mediatek/dts/

if ! grep -q "Device/jcg_pa317m" target/linux/mediatek/image/filogic.mk; then
	if [ -f "$REPO"/device/filogic.mk.fragment.2410 ]; then
		cat "$REPO"/device/filogic.mk.fragment.2410 >> target/linux/mediatek/image/filogic.mk
	else
		cat "$REPO"/device/filogic.mk.fragment >> target/linux/mediatek/image/filogic.mk
	fi
fi

python3 "$REPO"/scripts/insert_pa317m_network.py

# EN8801SC (LAN 1G PHY)：led_cfg 表内 LED_ENABLE -> LED_DISABLE
if [ -f target/linux/mediatek/files/drivers/net/phy/en8801sc.c ]; then
	sed -i -E 's/^[[:space:]]*\{LED_ENABLE, /\t{LED_DISABLE, /' target/linux/mediatek/files/drivers/net/phy/en8801sc.c
	echo "en8801sc led_cfg:"; grep -n "{LED_" target/linux/mediatek/files/drivers/net/phy/en8801sc.c || true
else
	echo "WARN: en8801sc.c not present, skip LED patch"
fi

# EN8811H (WAN 2.5G PHY) 的 LED 关闭不在这里打补丁：24.10 树里驱动是 v2.0.4，
# 基于 v2.0.7 写的 LED 补丁上下文不匹配会把 kernel prepare 搞挂。
# LED 全关由 files/etc/uci-defaults/99-pa317m 在首启时统一处理。

# 首次启动默认配置（LED 关闭 / flow offload / Wi-Fi）
mkdir -p files/etc/uci-defaults
cp -f "$REPO"/device/files/etc/uci-defaults/99-pa317m files/etc/uci-defaults/99-pa317m
chmod +x files/etc/uci-defaults/99-pa317m

# mtk feed 补丁新增、基线 config-6.6 未记录的内核符号，显式给值避免 syncconfig 交互提问。
# 无论无 default 还是带 default ARCH_MEDIATEK 的其他 SoC（MT7987/88）专用符号，只要基线
# config-6.6 没列，olddefconfig 后到 Build 步 syncconfig 仍会冒 (NEW)，必须在这里预置。
KCFG=$(ls target/linux/mediatek/filogic/config-6.* | head -1)
echo "kernel config file: $KCFG"
while IFS= read -r kv; do
	[ -n "$kv" ] || continue
	sym=$(echo "$kv" | sed -E 's/^#? ?CONFIG_([A-Z0-9_]+).*/\1/')
	grep -q "CONFIG_${sym}[ =]" "$KCFG" || echo "$kv" >> "$KCFG"
done <<'KCFG_LIST'
# 内置 netfilter/conntrack/flow_table（复刻官方 autobuild filogic/rules）：
# mtk_eth 主体（mtk_ppe_offload.o）是内置进 vmlinux 的，feed 补丁在其中引用了
# conntrack 扩展符号 __nf_ct_ext_find（3010 nf_conn_acct_find）。若 NF_CONNTRACK=m，
# 该符号只存在于 nf_conntrack.ko 模块，内置对象链接 vmlinux 时 undefined reference。
# 官方把 NETFILTER/INGRESS/NF_CONNTRACK/NF_FLOW_TABLE 编成内置 =y，内置主体即可直接链接。
CONFIG_NETFILTER=y
CONFIG_NETFILTER_INGRESS=y
CONFIG_NF_CONNTRACK=y
CONFIG_NF_FLOW_TABLE=y
# NF_FLOW_TABLE_NETLINK 不预置内置：它是 feed 模块包 kmod-nf-flow-netlink（FILES nf_flow_table_netlink.ko，
# DEPENDS +kmod-nf-flow +kmod-nfnetlink）。若强制 =y 内置，nf_flow_table_netlink.o 会调用
# nfnetlink_subsys_register/unregister，而 NETFILTER_NETLINK 留在 =m，内置对象链接 vmlinux 时
# undefined reference（类似 __nf_ct_ext_find 的内置/模块边界问题）。官方 rules 未 enable 该符号，
# 交由包选择编成 =m；模块间引用 nfnetlink.ko 导出符号正常。
CONFIG_MEDIATEK_NETSYS_V2=y
# CONFIG_MEDIATEK_NETSYS_V3 is not set
# CONFIG_NET_DSA_TAG_MXL862 is not set
# CONFIG_NET_DSA_TAG_MXL862_8021Q is not set
# CONFIG_NET_DSA_MXL862 is not set
# CONFIG_AIROHA_AN8801_PHY is not set
# CONFIG_AIR_AN8811HB_PHY is not set
# CONFIG_AIR_AN8811HB_PHY_DEBUGFS is not set
# CONFIG_AIR_EN8811H_PHY_DEBUGFS is not set
# CONFIG_MEDIATEK_2P5GE_PHY is not set
# CONFIG_COMMON_CLK_MT7987 is not set
# CONFIG_PINCTRL_MT7987 is not set
# CONFIG_MT753X_GSW is not set
# CONFIG_AN8855_GSW is not set
# CONFIG_ZTS8032 is not set
# CONFIG_ZTS8232 is not set
# CONFIG_USB_XHCI_MTK_DEBUGFS is not set
KCFG_LIST
echo "kernel config additions:"
grep -E "NETSYS|NETFILTER|NF_CONNTRACK|NF_FLOW_TABLE|MXL862|AN8801|AN8811HB|2P5GE_PHY|MT7987|MT753X_GSW|AN8855_GSW|ZTS80|ZTS82|XHCI_MTK_DEBUGFS" "$KCFG" || true

# ---------- 7. feeds ----------
echo "===== [7/7] feeds update/install ====="
./scripts/feeds update -a
./scripts/feeds install -a

echo "===== setup done ====="
