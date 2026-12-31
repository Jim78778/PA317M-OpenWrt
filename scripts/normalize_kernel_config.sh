#!/usr/bin/env bash
# 归一化内核 Kconfig：把所有 (NEW) 符号取默认值后，回写到 target config 源头
#   target/linux/mediatek/filogic/config-6.6 / config-6.12
# 原因：OpenWrt 每次 build 都会用 kconfig.pl 重新合成 $LINUX_DIR/.config.set，
#       直接改 $LINUX_DIR/.config 会被覆盖；只有 target config 文件是权威来源。
# HNAT_MODE=builtin（默认，25.12 patch 方案）：强制 NET_MEDIATEK_HNAT=y
# HNAT_MODE=kmod（24.10）：HNAT 由 KernelPackage/mediatek_hnat 自动写 =m，不覆盖
set -euo pipefail

OWRT="${1:?usage: $0 <openwrt-dir>}"
cd "$OWRT"

# 内核版本自动探测（24.10=config-6.6 / 25.12=config-6.12）
# 注意：set -e + pipefail 下，命令替换里的 `ls` 失败会直接静默退出，必须 `|| true`
KCFG="$(ls target/linux/mediatek/filogic/config-6.* 2>/dev/null | head -1 || true)"
HNAT_MODE="${HNAT_MODE:-builtin}"
echo "KCFG=$KCFG HNAT_MODE=$HNAT_MODE"
echo "== disk =="; df -h . | tail -2
echo "== build_dir =="; ls -d build_dir/target-* 2>/dev/null || echo "(no build_dir)"
[ -n "$KCFG" ] && [ -f "$KCFG" ] || { echo "FATAL: config-6.x not found in target/linux/mediatek/filogic" >&2; exit 1; }

# 1) 解包 + 打补丁，让内核源码与 Kconfig 落到 build_dir
if ! ls -d build_dir/target-*/linux-mediatek_filogic/linux-* >/dev/null 2>&1; then
  echo "== prepare kernel source =="
  set +e
  make target/linux/prepare V=s > prep.log 2>&1
  prc=$?
  set -e
  echo "prepare rc=$prc"
  [ "$prc" -eq 0 ] || { echo "FATAL: kernel prepare failed (see prep.log tail)" >&2; tail -80 prep.log; exit 1; }
fi

LINUX_DIR="$(ls -d build_dir/target-*/linux-mediatek_filogic/linux-* 2>/dev/null | head -1 || true)"
[ -n "$LINUX_DIR" ] || { echo "FATAL: LINUX_DIR not found" >&2; tail -80 prep.log 2>/dev/null; exit 1; }
echo "LINUX_DIR=$LINUX_DIR"

# 2) 生成 .config.set（此步 syncconfig 会因 (NEW) 符号失败，忽略）
echo "== generate .config.set =="
set +e
make target/linux/configure V=s > conf.log 2>&1
crc=$?
set -e
echo "configure rc=$crc"
[ -f "$LINUX_DIR/.config.set" ] || { echo "FATAL: .config.set missing" >&2; tail -60 conf.log; exit 1; }

# 3) olddefconfig：所有 (NEW) 符号按默认值落盘
cp -f "$LINUX_DIR/.config.set" "$LINUX_DIR/.config"
if [ ! -x "$LINUX_DIR/scripts/kconfig/conf" ]; then
  ( cd "$LINUX_DIR" && make ARCH=arm64 SRCARCH=arm64 scripts/kconfig/conf ) >/dev/null 2>&1 || true
fi
if [ -x "$LINUX_DIR/scripts/kconfig/conf" ]; then
  echo "== olddefconfig =="
  ( cd "$LINUX_DIR" && ARCH=arm64 SRCARCH=arm64 ./scripts/kconfig/conf --olddefconfig Kconfig ) \
    || echo "WARN: conf --olddefconfig rc=$?"
else
  echo "WARN: scripts/kconfig/conf missing, fallback to make olddefconfig"
  ( cd "$LINUX_DIR" && make ARCH=arm64 olddefconfig ) || echo "WARN: make olddefconfig rc=$?"
fi

# 4) 把「归一化后新增的符号」按 kconfig 格式追加到 target config 源头
python3 - "$LINUX_DIR/.config.set" "$LINUX_DIR/.config" "$KCFG" <<'PY'
import os, re, sys
old_p, new_p, kcfg_p = sys.argv[1:4]

def parse(path):
    d = {}
    for line in open(path, encoding='utf-8', errors='ignore'):
        line = line.rstrip('\n')
        m = re.match(r'^(?:# )?CONFIG_([A-Za-z0-9_]+)(?: is not set|=.+)$', line)
        if m:
            d[m.group(1)] = line
    return d

old = parse(old_p)
new = parse(new_p)
existing = parse(kcfg_p)

# 无 default 的 tristate，olddefconfig 会给 n
_NETSYS = {
    'MEDIATEK_NETSYS_V2': 'CONFIG_MEDIATEK_NETSYS_V2=y',
    'MEDIATEK_NETSYS_V3': '# CONFIG_MEDIATEK_NETSYS_V3 is not set',
}
FORCE = dict(_NETSYS)
if os.environ.get('HNAT_MODE', 'builtin') == 'builtin':
    FORCE['NET_MEDIATEK_HNAT'] = 'CONFIG_NET_MEDIATEK_HNAT=y'

added = []
for sym, line in new.items():
    if sym in old or sym in existing:
        continue
    added.append((sym, line))
for sym, line in FORCE.items():
    if sym in existing:
        continue
    if any(s == sym for s, _ in added):
        added = [(s, line if s == sym else l) for s, l in added]
        continue
    added.append((sym, line))

added.sort()
with open(kcfg_p, 'a', encoding='utf-8') as f:
    f.write('\n# --- injected by normalize_kernel_config.sh (CI, auto-resolved NEW symbols) ---\n')
    for sym, line in added:
        f.write(line + '\n')

print('injected %d symbols into %s' % (len(added), kcfg_p))
for sym, line in added[:200]:
    print('  + ' + line)
PY

# 5) 删掉派生文件，让 OpenWrt 从（已补齐的）target config 全新合成
rm -f "$LINUX_DIR/.config" "$LINUX_DIR/.config.set" "$LINUX_DIR/.config.prev" \
      "$LINUX_DIR/.configured" "$LINUX_DIR/.vermagic"

echo "== key symbols in $KCFG =="
grep -E "CONFIG_(MEDIATEK_NETSYS_V[23]|NET_MEDIATEK_HNAT|MEDIATEK_2P5GE_PHY|AIR_EN8811H_PHY|AIROHA_EN8801SC_PHY)\b" "$KCFG" || true
