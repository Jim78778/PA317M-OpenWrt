#!/bin/bash
# 把恩山帖 thread-8477139 的 mtk-openwrt-feeds 补丁集 + PA317M 设备支持合入 OpenWrt v25.12.4 树。
# 用法：在 OpenWrt 源码根目录执行： setup_tree.sh <mtkfeeds-clean 路径> <本仓库根目录>
set -euo pipefail

MTK="$(cd "$1" && pwd)"
REPO="$(cd "$2" && pwd)"
OWRT="$PWD"

echo "== OpenWrt: $OWRT"
echo "== mtk feed: $MTK"
echo "== repo: $REPO"

# ---------- 1. 25.12 patches-base (18 个) ----------
echo "===== [1/7] apply 25.12/patches-base ====="
shopt -s nullglob
n=0
for p in "$MTK"/25.12/patches-base/*.patch; do
	echo "-- $(basename "$p")"
	patch -p1 -N --no-backup-if-mismatch < "$p" || {
		echo "FATAL: failed to apply $p"
		exit 1
	}
	n=$((n + 1))
done
echo "applied $n patches-base patches"

# ---------- 2. 25.12/files + filogic 25.12/files ----------
echo "===== [2/7] copy 25.12/files ====="
cp -avfL "$MTK"/25.12/files/. "$OWRT"/
echo "===== copy autobuild/unified/filogic/25.12/files ====="
cp -avfL "$MTK"/autobuild/unified/filogic/25.12/files/. "$OWRT"/

# v2.0.7 驱动补丁的最后一个 hunk（1614 行 debugfs 代码）基于旧内核上下文，
# 在 v25.12.4 的 6.12.87 上会 Hunk FAILED 导致 kernel prepare 失败；该 hunk 仅
# 新增 CONFIG_AIR_EN8811H_PHY_DEBUGFS 调试节点与 suspend/resume，与网口功能无关。
# 这里自动剥离该超大 hunk，其余 21 个功能 hunk 正常应用。
python3 - <<'STRIP_PATCH_PY'
p = 'target/linux/mediatek/patches-6.12/999-ephy-en8811h-01-update-driver-to-v2.0.7.patch'
lines = open(p).read().splitlines(keepends=True)
out, i, n = [], 0, len(lines)
while i < n:
    if lines[i].startswith('@@ '):
        j = i + 1
        while j < n and not lines[j].startswith('@@ ') and not lines[j].startswith('diff --git'):
            j += 1
        added = sum(1 for x in lines[i:j] if x.startswith('+') and not x.startswith('+++'))
        if added > 500:
            print('strip oversized hunk:', lines[i].strip(), 'added', added)
        else:
            out.extend(lines[i:j])
        i = j
    else:
        out.append(lines[i])
        i += 1
open(p, 'w').write(''.join(out))
STRIP_PATCH_PY

# ---------- 3. mac80211 patches-base ----------
echo "===== [3/7] apply mac80211 patches-base ====="
MAC="$MTK"/autobuild/unified/filogic/mac80211/25.12
for p in "$MAC"/patches-base/*.patch; do
	echo "-- $(basename "$p")"
	if ! patch -p1 -N --no-backup-if-mismatch < "$p"; then
		if [[ "$(basename "$p")" == 0008-* ]]; then
			echo "WARN: $(basename "$p") failed (expected on v25.12.4); wpad-openssl handled via sed"
			find . -name "*.rej" -delete
		else
			echo "FATAL: failed to apply $p"
			exit 1
		fi
	fi
done
# 0008 的等价修改：默认 wpad 改为 openssl 完整版
sed -i 's/wpad-basic-mbedtls/wpad-openssl/g' target/linux/mediatek/filogic/target.mk

# ---------- 4. remove_list 删除旧补丁/源码 ----------
echo "===== [4/7] remove_list ====="
while IFS= read -r rel; do
	[ -n "$rel" ] || continue
	case "$rel" in \#*) continue ;; esac
	if [ -e "$rel" ]; then
		echo "rm -rf $rel"
		rm -rf "$rel"
	fi
done < "$MAC/remove_list.txt"

# ---------- 5. mac80211 files ----------
echo "===== [5/7] copy mac80211 25.12/files ====="
cp -avfL "$MAC"/files/. "$OWRT"/

# 999-wed-06 也会被步骤 5 的 mac80211 files 重新拷回来；必须在步骤 5 之后删。
# 它只给 mt7988d-rfb.dts 增加 WED option-type-2 节点，而 v25.12.4 的 6.12.87
# 树里没有该 DTS，patch 会 "No file to patch" 导致 kernel prepare 失败。
# 该补丁与 MT7981/PA317M 无关，直接移除。
rm -f target/linux/mediatek/patches-6.12/999-wed-06-dts-88d-option-type-2-support.patch

# ---------- 6. PA317M device integration ----------
echo "===== [6/7] integrate PA317M ====="
cp -f "$REPO"/device/dts/mt7981b-jcg-pa317m.dts target/linux/mediatek/dts/

if ! grep -q "Device/jcg_pa317m" target/linux/mediatek/image/filogic.mk; then
	cat "$REPO"/device/filogic.mk.fragment >> target/linux/mediatek/image/filogic.mk
fi

python3 - "$REPO" <<'PY'
import sys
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

# EN8801SC (LAN 1G PHY)：led_cfg 表内 LED_ENABLE 全改 LED_DISABLE
sed -i -E 's/^[[:space:]]*\{LED_ENABLE, /\t{LED_DISABLE, /' target/linux/mediatek/files/drivers/net/phy/en8801sc.c
echo "en8801sc led_cfg:"
grep -n "{LED_" target/linux/mediatek/files/drivers/net/phy/en8801sc.c || true

# EN8811H (WAN 2.5G PHY)：v2.0.7 驱动的 LED 关闭 follow-up 补丁
cp -f "$REPO"/device/patches/999-ephy-en8811h-02-pa317m-disable-leds.patch \
	target/linux/mediatek/patches-6.12/

# 首次启动默认配置（LED 关闭 / flow offload / Wi-Fi）
mkdir -p files/etc/uci-defaults
cp -f "$REPO"/device/files/etc/uci-defaults/99-pa317m files/etc/uci-defaults/99-pa317m
chmod +x files/etc/uci-defaults/99-pa317m

# mtk feed 的补丁新增了若干内核 Kconfig 符号（都没有 default），OpenWrt 的
# config-6.12 里没有它们 -> 内核 syncconfig 会 "Restart config..." 交互提问，
# 非交互的 CI 下直接 Error 1（表现为 target/linux 的 .modules 失败）。
# 这里在 prepare 之前显式给值。
KCFG=target/linux/mediatek/filogic/config-6.12
while IFS= read -r kv; do
	[ -n "$kv" ] || continue
	sym=$(echo "$kv" | sed -E 's/^#? ?CONFIG_([A-Z0-9_]+).*/\1/')
	grep -q "CONFIG_${sym}[ =]" "$KCFG" || echo "$kv" >> "$KCFG"
done <<'KCFG_LIST'
CONFIG_NF_FLOW_TABLE_NETLINK=y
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
grep -E "NF_FLOW_TABLE_NETLINK|MXL862|AN8801|AN8811HB|MT753X_GSW|AN8855_GSW|ZTS80|ZTS82|XHCI_MTK_DEBUGFS" "$KCFG" || true

# ---------- 7. feeds ----------
echo "===== [7/7] feeds update/install ====="
./scripts/feeds update -a
./scripts/feeds install -a

echo "===== setup done ====="
