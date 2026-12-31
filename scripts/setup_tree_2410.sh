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

# ---------- 6. PA317M device integration ----------
echo "===== [6/7] integrate PA317M ====="
cp -f "$REPO"/device/dts/mt7981b-jcg-pa317m.dts target/linux/mediatek/dts/

if ! grep -q "Device/jcg_pa317m" target/linux/mediatek/image/filogic.mk; then
	if [ -f "$REPO"/device/filogic.mk.fragment.2410 ]; then
		cat "$REPO"/device/filogic.mk.fragment.2410 >> target/linux/mediatek/image/filogic.mk
	else
		cat "$REPO"/device/filogic.mk.fragment >> target/linux/mediatek/image/filogic.mk
	fi
fi

python3 - "$REPO" <<'PY'
	p = 'target/linux/mediatek/filogic/base-files/etc/board.d/02_network'
	s = open(p).read()
	if 'jcg,pa317m' not in s:
		old = '\tedgecore,eap111|\\\n'
		assert old in s, 'anchor edgecore,eap111 not found in 02_network'
		s = s.replace(old, old + '\tjcg,pa317m|\\\n', 1)
		open(p, 'w').write(s)
		print('02_network: jcg,pa317m added to lan/wan group')
	else:
		print('02_network: jcg,pa317m already present')
PY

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

# mtk feed 补丁新增的无 default 内核符号，显式给值避免 syncconfig 交互提问
KCFG=$(ls target/linux/mediatek/filogic/config-6.* | head -1)
echo "kernel config file: $KCFG"
while IFS= read -r kv; do
	[ -n "$kv" ] || continue
	sym=$(echo "$kv" | sed -E 's/^#? ?CONFIG_([A-Z0-9_]+).*/\1/')
	grep -q "CONFIG_${sym}[ =]" "$KCFG" || echo "$kv" >> "$KCFG"
done <<'KCFG_LIST'
CONFIG_NF_FLOW_TABLE_NETLINK=y
CONFIG_MEDIATEK_NETSYS_V2=y
# CONFIG_MEDIATEK_NETSYS_V3 is not set
# CONFIG_NET_DSA_TAG_MXL862 is not set
# CONFIG_NET_DSA_TAG_MXL862_8021Q is not set
# CONFIG_NET_DSA_MXL862 is not set
# CONFIG_AIROHA_AN8801_PHY is not set
# CONFIG_AIR_AN8811HB_PHY is not set
# CONFIG_AIR_AN8811HB_PHY_DEBUGFS is not set
# CONFIG_MT753X_GSW is not set
# CONFIG_AN8855_GSW is not set
# CONFIG_ZTS8032 is not set
# CONFIG_ZTS8232 is not set
# CONFIG_USB_XHCI_MTK_DEBUGFS is not set
KCFG_LIST
echo "kernel config additions:"
grep -E "NETSYS|NF_FLOW_TABLE_NETLINK|MXL862|AN8801|AN8811HB|MT753X_GSW|AN8855_GSW|ZTS80|ZTS82|XHCI_MTK_DEBUGFS" "$KCFG" || true

# ---------- 7. feeds ----------
echo "===== [7/7] feeds update/install ====="
./scripts/feeds update -a
./scripts/feeds install -a

echo "===== setup done ====="
