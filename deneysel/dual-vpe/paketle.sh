#!/usr/bin/env bash
# Check only this device's outputs. Never copy private build keys.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
variant=$1
tree=$(cd "$2" && pwd -P)
opts=(--dual-vpe)
case "$variant" in
    dsl) ;;
    fiber) opts+=(--fiber) ;;
    *) exit 2 ;;
esac
src="$tree/bin/targets/econet/en751221"
base=openwrt-econet-en751221-tplink_vc220-g3u-v2
out="$root/cikti/dual-vpe/$variant"
name="vc220-g3u-v2-deneysel-vpe-$variant"
temp=$(mktemp -d)
trap 'rm -f "$temp/check"; rmdir "$temp"' EXIT
cc -std=c99 -O2 -Wall -Wextra "$root/overlay/package/utils/vc220-check/src/vc220-check.c" -o "$temp/check"
(
    cd "$src"
    for f in "$base-squashfs-sysupgrade.bin" "$base-initramfs-kernel.bin" "$base.manifest"; do
        awk -v f="$f" '$2 == f || $2 == "*" f { print }' sha256sums | sha256sum -c -
    done
)
img="$src/$base-squashfs-sysupgrade.bin"
echo "UBI blokları"
"$temp/check" "$img"
python3 -B "$root/tests/verify_build.py" "${opts[@]}" \
    --initramfs "$src/$base-initramfs-kernel.bin" "$tree" "$img"
mkdir -p "$out"
cp "$img" "$out/$name-sysupgrade.bin"
cp "$src/$base-initramfs-kernel.bin" "$out/$name-initramfs-kernel.bin"
cp "$src/$base.manifest" "$out/$name.manifest"
cp "$src/"{config,feeds,version}.buildinfo "$out/"
cp "$tree/build_dir/target-mips_24kc_musl/linux-econet_en751221/linux-6.18.39/.config" "$out/kernel.config"
(
    cd "$out"
    sha256sum "$name-sysupgrade.bin" "$name-initramfs-kernel.bin" "$name.manifest" \
        config.buildinfo feeds.buildinfo version.buildinfo kernel.config > SHA256SUMS
    sha256sum -c SHA256SUMS
)
