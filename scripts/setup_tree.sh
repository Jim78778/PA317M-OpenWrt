#!/usr/bin/env bash
# 把 mtk-openwrt-feeds（恩山 thread-8477139 方案）叠到 OpenWrt v25.12.4 树上，并接入 JCG PA317M。
# 用法: bash setup_tree.sh <mtk-feed-dir> <repo-dir>   （必须在 openwrt/ 目录下执行）
set -e

MTK=${1:?mtk feed dir}
REPO=${2:?repo dir}

# ---------- 1. patches-base（target 无关的通用补丁）----------
echo "===== [1/7] mtk patches-base ====="
for p in "$MTK"/25.12/patches-base/*.patch; do
	[ -e "$p" ] || continue
	if patch -p1 --batch -N -r - < "$p" > /dev/null 2>&1; then
		echo "OK   $(basename "$p")"
	else
		echo "SKIP $(basename "$p")"
	fi
done

# ---------- 2. 25.12/files 覆盖层 ----------
echo "===== [2/7] mtk 25.12/files overlay ====="
cp -avfL "$MTK"/25.12/files/. ./ > /dev/null
cp -avfL "$MTK"/autobuild/unified/filogic/25.12/files/. ./ > /dev/null 2>&1 || true

# EN8811H v2.0.7 补丁里最后一个 hunk 新增 1600+ 行 debugfs 代码（与网口功能无关），
# 在 6.12.87 上 Hunk #22 FAILED。这里剥掉“新增行 > 500”的超大 hunk，保留其余功能 hunk。
python3 - <<'PY'
import re
p = 'target/linux/mediatek/patches-6.12/999-ephy-en8811h-01-update-driver-to-v2.0.7.patch'
lines = open(p).read().split('\n')
out, i, dropped = [], 0, 0
while i < len(lines):
    l = lines[i]
    if l.startswith('@@'):
        j = i + 1
        adds = 0
        while j < len(lines) and not lines[j].startswith(('@@', 'diff --git', '--- ')):
            if lines[j].startswith('+'):
                adds += 1
            j += 1
        if adds > 500:
            dropped += 1
            i = j
            continue
    out.append(l)
    i += 1
open(p, 'w').write('\n'.join(out))
print('stripped oversized hunks:', dropped)
PY

# ---------- 3. mac80211 patches-base ----------
echo "===== [3/7] mac80211 patches-base ====="
for p in "$MTK"/autobuild/unified/filogic/mac80211/25.12/patches-base/*.patch; do
	[ -e "$p" ] || continue
	if patch -p1 --batch -N -r - < "$p" > /dev/null 2>&1; then
		echo "OK   $(basename "$p")"
	else
		echo "SKIP $(basename "$p")"
	fi
done
# wpad 换成 openssl 版（Wi-Fi 6 需要）
sed -i 's/wpad-basic-mbedtls/wpad-openssl/g' target/linux/mediatek/filogic/target.mk || true

# ---------- 4. remove_list ----------
echo "===== [4/7] remove_list ====="
if [ -f "$MTK"/remove_list.txt ]; then
	while IFS= read -r f; do
		[ -n "$f" ] || continue
		rm -rf "./$f"
	done < "$MTK"/remove_list.txt
fi

# ---------- 5. mac80211 files 覆盖层 ----------
echo "===== [5/7] mac80211 files overlay ====="
cp -avfL "$MTK"/autobuild/unified/filogic/mac80211/25.12/files/. ./ > /dev/null 2>&1 || true

# 注意：上面这次 cp 会把 999-wed-06（改 mt7988d-rfb.dts，25.12.4 树里没这个文件）重新拷回来，
# 所以删除必须放在拷贝之后，否则 kernel prepare 阶段 "No file to patch"。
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

# mtk feed 的补丁新增了若干内核 Kconfig 符号（无 default），OpenWrt 的
# config-6.12 里没有它们 -> 内核 syncconfig 会 "Restart config..." 交互提问，
# 非交互 CI 下直接 Error 1（表现为 .modules 失败）。这里显式给值。
KCFG=target/linux/mediatek/filogic/config-6.12
for kv in \
	"CONFIG_NF_FLOW_TABLE_NETLINK=y" \
	"# CONFIG_NET_DSA_TAG_MXL862 is not set" \
	"# CONFIG_NET_DSA_TAG_MXL862_8021Q is not set" \
	"# CONFIG_NET_DSA_MXL862 is not set" \
	"# CONFIG_AIROHA_AN8801_PHY is not set" \
	"# CONFIG_AIR_AN8811HB_PHY is not set" \
	"# CONFIG_AIR_AN8811HB_PHY_DEBUGFS is not set" \
	"# CONFIG_MT753X_GSW is not set" \
	"# CONFIG_AN8855_GSW is not set" \
	"# CONFIG_ZTS8032 is not set" \
	"# CONFIG_ZTS8232 is not set" \
	"# CONFIG_USB_XHCI_MTK_DEBUGFS is not set" ; do
	sym=$(echo "$kv" | sed -E 's/^#? ?CONFIG_([A-Z0-9_]+).*/\1/')
	grep -q "CONFIG_${sym}[ =]" "$KCFG" || echo "$kv" >> "$KCFG"
done
echo "kernel config additions:"
grep -E "NF_FLOW_TABLE_NETLINK|MXL862|AN8801|AN8811HB|MT753X_GSW|AN8855_GSW|ZTS80|ZTS82|XHCI_MTK_DEBUGFS" "$KCFG" | tail -n 15 || true

# ---------- 7. feeds ----------
echo "===== [7/7] feeds update/install ====="
./scripts/feeds update -a
./scripts/feeds install -a

echo "===== setup done ====="
