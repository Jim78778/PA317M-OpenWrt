#!/usr/bin/env bash
# 校验并补齐内核 Kconfig 权威来源（target/linux/mediatek/filogic/config-6.6）。
# 背景：OpenWrt 每次 build 用 kconfig.pl 从 target config 重新合成 $LINUX_DIR/.config.set，
#       直接改 $LINUX_DIR/.config 会被覆盖；这里只回写 target config 源头。
# 注意：24.10/25.12 的 target/linux/Makefile 不暴露独立 configure 目标——
#       Kernel/Configure 由 compile 流程内的 .configured stamp 触发。CI 不提前
#       prepare/合成 .config.set；内核 config 由标准 build 用 target config 合成，
#       (NEW) 符号在标准流程内取默认值。本脚本只保证关键符号在 target config 中置位。
# HNAT_MODE=builtin（25.12 patch 方案）：强制 NET_MEDIATEK_HNAT=y
# HNAT_MODE=kmod（24.10）：HNAT 由 KernelPackage/mediatek_hnat 自动写 =m，不覆盖
set -euo pipefail

OWRT="${1:?usage: $0 <openwrt-dir>}"
cd "$OWRT"
HNAT_MODE="${HNAT_MODE:-builtin}"

KCFG="$(ls target/linux/mediatek/filogic/config-6.* 2>/dev/null | head -1 || true)"
[ -n "$KCFG" ] && [ -f "$KCFG" ] || { echo "FATAL: config-6.x not found in target/linux/mediatek/filogic" >&2; exit 1; }
echo "KCFG=$KCFG HNAT_MODE=$HNAT_MODE"

# 必须在 target config 里置位的符号（幂等补齐）
declare -A FORCE=(
  [MEDIATEK_NETSYS_V2]='CONFIG_MEDIATEK_NETSYS_V2=y'
  [MEDIATEK_NETSYS_V3]='# CONFIG_MEDIATEK_NETSYS_V3 is not set'
)
if [ "$HNAT_MODE" = "builtin" ]; then
  FORCE[NET_MEDIATEK_HNAT]='CONFIG_NET_MEDIATEK_HNAT=y'
fi

for sym in "${!FORCE[@]}"; do
  line="${FORCE[$sym]}"
  if grep -q "CONFIG_${sym}[ =]" "$KCFG"; then
    echo "keep $sym"
  else
    echo "$line" >> "$KCFG"
    echo "inject $line"
  fi
done

echo "== key symbols in $KCFG =="
grep -E 'CONFIG_(MEDIATEK_NETSYS_V[23]|NET_MEDIATEK_HNAT|MEDIATEK_2P5GE_PHY|AIR_EN8811H_PHY|AIROHA_EN8801SC_PHY)\b' "$KCFG" || true
echo "normalize done"
