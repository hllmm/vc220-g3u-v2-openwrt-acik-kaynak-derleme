#!/usr/bin/env bash
# Dedicated experimental tree only. Never flash or connect to a router.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
case "${1:-}" in
    dsl|fiber) variant=$1 ;;
    *) echo "Kullanım: bash $0 dsl|fiber [boş-dizin]" >&2; exit 2 ;;
esac
tree=${2:-"$HOME/openwrt-vc220-vpe-$variant"}
jobs=${JOBS:-9}
mkdir -p "$tree"
tree=$(cd "$tree" && pwd -P)
if [[ -n $(find "$tree" -mindepth 1 -maxdepth 1 -print -quit) ]]; then
    echo "Deney için ayrı, boş bir Linux dizini seçin." >&2
    exit 1
fi
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
bash "$root/scripts/hazirla.sh" "$tree"
git -C "$tree" apply --check "$here/openwrt-vpe.patch"
git -C "$tree" apply "$here/openwrt-vpe.patch"
cp "$here"/92[345]-*.patch "$tree/target/linux/econet/patches-6.18/"
if [[ $variant == fiber ]]; then
    python3 "$here/fiber.py" "$tree"
elif git -C "$tree" apply --check "$here/dsl-lock.patch" 2>/dev/null; then
    git -C "$tree" apply "$here/dsl-lock.patch"
else
    git -C "$tree" apply --reverse --check "$here/dsl-lock.patch"
fi
make -C "$tree" defconfig
make -C "$tree" download -j"$jobs"
make -C "$tree" -j"$jobs"
bash "$here/paketle.sh" "$variant" "$tree"
