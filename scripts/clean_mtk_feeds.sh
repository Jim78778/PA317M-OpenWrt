#!/bin/bash
# Replicates the cleanup part of https://www.right.com.cn/forum/thread-8477139-1-1.html
set -euo pipefail
MTK="$1"
cd "$MTK"

rm -rf autobuild/unified/filogic/25.12/files/package \
       autobuild/unified/filogic/25.12/files/scripts \
       autobuild/unified/filogic/25.12/files/tools \
       autobuild/unified/filogic/25.12/files/target/linux/mediatek/image/
# 注意：保留 24.10（PA317M 的 kernel 6.6 + KernelPackage HNAT 路线在使用它）
rm -rf 21.02/ master/ \
       autobuild/unified/filogic/master \
       autobuild/autobuild_5.4_mac80211_release/
rm -rf autobuild/unified/filogic/mac80211/mt*
rm -rf autobuild/unified/filogic/mac80211/mozart/
rm -rf autobuild/unified/filogic/mac80211/master/
rm -rf 25.12/files/package/mtk/optee
find 25.12/ -type f -name "*optee*" -delete
rm -rf 25.12/files/package/mtk/
rm -rf 25.12/files/package/system/
rm -rf 25.12/files/target/linux/mediatek/filogic/
rm -rf 25.12/files/scripts
find 25.12/ -type f -iname "*rfb*" -delete
find 25.12/patches-base/ -type f -regextype posix-extended -regex ".*(3600|1101|1120).*" -delete
find 25.12/ -type f -regextype posix-extended -regex ".*(devapc|emimpu).*" -delete
find 25.12/patches-base/ -type f -regextype posix-extended -regex ".*/098(0|1|2)-.*" -delete
find 25.12/patches-base/ -type f -regextype posix-extended -regex ".*(anti-rollback|-dm-|fit-sign|fit-cipher|fw-enc|-fdt-add-pubkey|3603-.*verification).*" -delete
find 25.12/patches-feeds -type f -regextype posix-extended -regex ".*(cryptsetup|lvm2)-.*" -delete
rm -f 25.12/patches-base/0940-package-makefile-add-dtc-host-build.patch \
      25.12/patches-base/1151-image-mediatek-filogic-dont-build-initramfs-for-sdcard-image.patch \
      25.12/patches-base/1146-image-mediatek-filogic-enable-kmod-mt798x-2p5g-phy.patch \
      25.12/patches-base/1133-image-mediatek-filogic-add-bananapi-bpi-r4-support.patch \
      25.12/patches-base/0900-mediatek-filogic-add-extra-image-definitions.patch \
      25.12/patches-base/1145-image-mediatek-filogic-add-mkf2fs-dependency-package.patch \
      25.12/patches-base/3704-crypto-remove-safexcel-from-default-package.patch
find 25.12/ -type f -iname "*banana*" -delete
rm -rf 25.12/files/target/linux/mediatek/image
find . -type f \( -iname "*dual-boot*" -o -iname "*dual_boot*" \) -delete
cp -av autobuild/unified/filogic/files/* autobuild/unified/filogic/25.12/files/
rm -f 25.12/files/target/linux/mediatek/patches-6.12/999-dts-13-arm64-dts-mediatek-add-mt7986-pinctrl.patch
echo "cleanup done; 25.12 patches-base count: $(ls 25.12/patches-base/*.patch 2>/dev/null | wc -l)"
echo "24.10 kept: $(ls 24.10/patches-base/*.patch 2>/dev/null | wc -l) patches, files=$([ -d 24.10/files ] && echo yes || echo no)"
