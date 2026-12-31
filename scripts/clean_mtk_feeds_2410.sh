#!/bin/bash
# PA317M 的 24.10（kernel 6.6）专用 feed 清理（trigger: keep 24.10 alive）：只保留 24.10 分支，删掉其他版本目录。
# 注意：不能复用老版 clean_mtk_feeds.sh 的 `rm -rf 21.02/ 24.10/ master/` 那行，
#       它会把 24.10 整个删掉，导致 setup_tree_2410.sh 拿到空目录。
set -euo pipefail

MTK="$1"
cd "$MTK"

echo "== keep 24.10 only =="
rm -rf 21.02 25.12 master 2>/dev/null || true
rm -rf autobuild/unified/filogic/25.12 \
       autobuild/unified/filogic/master \
       autobuild/unified/filogic/mac80211/25.12 \
       autobuild/unified/filogic/mac80211/master 2>/dev/null || true
rm -rf autobuild/unified/filogic/mac80211/mt* \
       autobuild/unified/filogic/mac80211/mozart \
       autobuild/autobuild_5.4_mac80211_release \
       autobuild/autobuild_6.6_mac80211_release 2>/dev/null || true

# 24.10: 去掉 PA317M 用不到的 MTK 私有包 / 安全启动相关，缩短编译时间
rm -rf 24.10/files/package/mtk 24.10/files/package/system 24.10/files/scripts 2>/dev/null || true
find 24.10 -type f \( -iname "*optee*" -o -iname "*rfb*" -o -iname "*banana*" \
     -o -iname "*dual-boot*" -o -iname "*dual_boot*" \) -delete 2>/dev/null || true
# 不在 24.10 上覆盖上游 image 定义（我们只追加自己的 device 片段）
rm -rf 24.10/files/target/linux/mediatek/image 2>/dev/null || true

echo "2410 cleanup done"
echo "  patches-base: $(ls 24.10/patches-base/*.patch 2>/dev/null | wc -l) patches"
echo "  24.10/files exists: $([ -d 24.10/files ] && echo yes || echo no)"
echo "  filogic 24.10/files exists: $([ -d autobuild/unified/filogic/24.10/files ] && echo yes || echo no)"
echo "  mac80211 24.10 exists: $([ -d autobuild/unified/filogic/mac80211/24.10 ] && echo yes || echo no)"
