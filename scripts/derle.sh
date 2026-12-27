#!/usr/bin/env bash
# TP-Link VC220-G3u v2 — Hazırla ve Tam İmajı Derle
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OWRT_DIR="${1:-$HOME/openwrt-vc220-build}"
JOBS="${JOBS:-$(nproc)}"

bash "$ROOT_DIR/scripts/hazirla.sh" "$OWRT_DIR"

echo
echo "[*] Kaynak arşivler indiriliyor (-j$JOBS)..."
make -C "$OWRT_DIR" download -j"$JOBS"

echo
echo "[*] OpenWrt 6.18.39 imajı derleniyor (-j$JOBS)..."
make -C "$OWRT_DIR" -j"$JOBS"

OUT_BIN="$OWRT_DIR/bin/targets/econet/en751221/openwrt-econet-en751221-tplink_vc220-g3u-v2-squashfs-sysupgrade.bin"
if [ ! -f "$OUT_BIN" ]; then
    echo "[HATA] Çıktı imajı oluşturulamadı: $OUT_BIN" >&2
    exit 1
fi

OUT_DIR="$ROOT_DIR/cikti"
NAME=openwrt-vc220-g3u-v2-sysupgrade.bin
mkdir -p "$OUT_DIR"
stage="$(mktemp -d "$OUT_DIR/.kontrol.XXXXXXXX")"
trap 'rm -f "$stage/check" "$stage/$NAME" "$stage/SHA256SUMS"; rmdir "$stage"' EXIT
cp "$OUT_BIN" "$stage/$NAME"
cc -std=c99 -O2 -Wall -Wextra \
    "$ROOT_DIR/overlay/package/utils/vc220-check/src/vc220-check.c" -o "$stage/check"
pebs="$("$stage/check" "$stage/$NAME")"
echo "[*] Doğrulanan UBI blok sayısı: $pebs"
(
    cd "$stage"
    sha256sum "$NAME" > SHA256SUMS
    sha256sum -c SHA256SUMS
)
mv -f "$stage/$NAME" "$OUT_DIR/$NAME"
mv -f "$stage/SHA256SUMS" "$OUT_DIR/SHA256SUMS"
(cd "$OUT_DIR" && sha256sum -c SHA256SUMS)

echo
echo "============================================================"
echo " DERLEME BAŞARILI!"
echo " İmaj   : $OUT_BIN"
echo " Kopyası: $ROOT_DIR/cikti/openwrt-vc220-g3u-v2-sysupgrade.bin"
echo "============================================================"
