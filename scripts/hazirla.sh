#!/usr/bin/env bash
# TP-Link VC220-G3u v2 (EcoNet EN751221) — OpenWrt 6.18.39 Temiz Kaynak Hazırlama Betiği
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OWRT_DIR="${1:-$ROOT_DIR/openwrt}"
UPSTREAM_URL="${OPENWRT_REPO:-https://github.com/openwrt/openwrt.git}"
UPSTREAM_COMMIT="ba9f212b567ee1cda360ba1fdb98629862ec974b"
PROFILE=CONFIG_TARGET_econet_en751221_DEVICE_tplink_vc220-g3u-v2

die() {
    echo "[HATA] $*" >&2
    exit 1
}

DSL_FILE=package/kernel/ecnt-dmt-612/files/tc3162_dmt.ko
DSL_SHA=da9bf18f6088a0905b20037f01d2cbd8f67169225966bbb9a4358a201d8584d9
printf '%s  %s\n' "$DSL_SHA" "$ROOT_DIR/overlay/$DSL_FILE" | sha256sum -c - ||
    die "DSL modülü eksik veya doğrulanmış sürümle eşleşmiyor."

echo "============================================================"
echo " VC220-G3u v2 OpenWrt Kaynak Ağacı Hazırlanıyor"
echo " Hedef Dizin : $OWRT_DIR"
echo " Baz Commit  : $UPSTREAM_COMMIT"
echo "============================================================"

# WSL/NTFS dosya sisteminde derleme performans ve permission uyarılarını önlemek için uyarı
case "$OWRT_DIR" in
    /mnt/[a-z]/*)
        echo "[UYARI] Çalışma dizini Windows NTFS (/mnt/c/...) altında görünüyor."
        echo "        WSL2 içinde en hızlı ve sorunsuz derleme için Linux ev dizinine"
        echo "        kopyalayıp çalıştırmanız önerilir: $0 \$HOME/openwrt-vc220"
        ;;
esac

# 1. Upstream OpenWrt kaynağını sabit commit'e getir
if [ ! -e "$OWRT_DIR/.git" ]; then
    mkdir -p "$OWRT_DIR"
    [ -z "$(find "$OWRT_DIR" -mindepth 1 -maxdepth 1 -print -quit)" ] ||
        die "Boş bir derleme dizini kullanın."
    echo "[1/5] OpenWrt kaynak kodu indiriliyor ($UPSTREAM_COMMIT)..."
    git -C "$OWRT_DIR" init -b vc220-build
    git -C "$OWRT_DIR" remote add origin "$UPSTREAM_URL"
    if git -C "$OWRT_DIR" fetch --depth 1 origin "$UPSTREAM_COMMIT"; then
        git -C "$OWRT_DIR" checkout -q FETCH_HEAD
    else
        echo "[*] Sığ indirme desteklenmedi; tam geçmiş çekiliyor..."
        git -C "$OWRT_DIR" fetch origin
        git -C "$OWRT_DIR" checkout -q "$UPSTREAM_COMMIT"
    fi
fi
OWRT_DIR="$(cd "$OWRT_DIR" && pwd -P)"
[ "$(git -C "$OWRT_DIR" rev-parse --verify HEAD)" = "$UPSTREAM_COMMIT" ] ||
    die "Mevcut dizinin OpenWrt commit'i yanlış. Boş bir dizin seçin."
keep_config=0
if [ -s "$OWRT_DIR/.config" ]; then
    grep -qxF "$PROFILE=y" "$OWRT_DIR/.config" ||
        die "Mevcut .config başka bir hedefe ait. Boş bir dizin seçin."
    keep_config=1
fi

# 2. Sabitlenmiş feeds.conf yerleştir ve feed'leri kur
echo "[2/5] Sabitlenmiş feeds (packages + luci) güncelleniyor..."
tr -d '\r' < "$ROOT_DIR/feeds.conf.pinned" > "$OWRT_DIR/feeds.conf"
(
    cd "$OWRT_DIR"
    ./scripts/feeds update packages luci
    while read -r kind feed spec; do
        [ "$kind" = src-git ] || continue
        [ "$(git -C "feeds/$feed" rev-parse --verify HEAD)" = "${spec##*^}" ] ||
            die "$feed kaynağının sürümü eşleşmiyor."
    done < feeds.conf
    ./scripts/feeds install -a -p packages
    ./scripts/feeds install -a -p luci
)

# 3. Upstream dosyalar için yamayı uygula (idempotent)
PATCH_FILE="$ROOT_DIR/patches/00-upstream-vc220-g3u-v2.patch"
echo "[3/5] Çekirdek hedef yamaları uygulanıyor..."
if git -C "$OWRT_DIR" apply --check --whitespace=nowarn "$PATCH_FILE" 2>/dev/null; then
    git -C "$OWRT_DIR" apply --whitespace=nowarn "$PATCH_FILE"
elif git -C "$OWRT_DIR" apply --reverse --check --whitespace=nowarn "$PATCH_FILE" 2>/dev/null; then
    echo "      Yama zaten uygulanmış, atlanıyor."
else
    echo "[HATA] Yama temiz uygulanamadı: $PATCH_FILE" >&2
    exit 1
fi

# 4. VC220-G3u v2 overlay dosyalarını (sürücüler, DTS, yamalar, base-files) kopyala
echo "[4/5] VC220-G3u v2 sürücü ve hedef dosyaları kopyalanıyor..."
cp -af "$ROOT_DIR/overlay/." "$OWRT_DIR/"

# DrvFS can report every copied directory and file as 0777. These modes
# otherwise propagate to /sbin and the boot scripts in both root filesystems.
base="$OWRT_DIR/target/linux/econet/base-files"
find "$base" -type d -exec chmod 0755 {} +
chmod 0644 "$base/etc/sysctl.d/99-vc220.conf" "$base/etc/vc220-release"

# Windows üzerinden kopyalanmış olabilecek metin betiklerinde çalıştırma ve LF izinlerini garantiye al
for f in \
    "$base/etc/init.d/vc220-whnat" \
    "$base/usr/libexec/vc220-whnat-watch" \
    "$OWRT_DIR/package/kernel/ecnt-dmt-612/prepare_dmt_obj.sh" \
    "$OWRT_DIR/package/kernel/econet-ptm/files/ecnt_dsl.init" \
    "$OWRT_DIR/package/kernel/econet-ptm/files/99-vc220-wan-led" \
    "$OWRT_DIR/target/linux/econet/base-files/etc/board.d/01_leds" \
    "$OWRT_DIR/target/linux/econet/base-files/etc/board.d/02_network" \
    "$OWRT_DIR/target/linux/econet/base-files/etc/hotplug.d/ieee80211/10_fix_wifi_mac" \
    "$OWRT_DIR/target/linux/econet/base-files/etc/hotplug.d/net/98-vc220-whnat" \
    "$OWRT_DIR/target/linux/econet/base-files/etc/hotplug.d/net/99-vc220-tuning" \
    "$OWRT_DIR/target/linux/econet/base-files/etc/rc.local" \
    "$OWRT_DIR/target/linux/econet/base-files/etc/uci-defaults/97-vc220-dsl-board" \
    "$OWRT_DIR/target/linux/econet/base-files/etc/uci-defaults/98-vc220-dsa-migrate" \
    "$OWRT_DIR/target/linux/econet/base-files/etc/uci-defaults/99-vc220-defaults" \
    "$OWRT_DIR/target/linux/econet/base-files/etc/uci-defaults/99-vc220-ppe-fw4" \
    "$OWRT_DIR/target/linux/econet/base-files/lib/upgrade/platform.sh" \
    "$OWRT_DIR/target/linux/econet/base-files/sbin/vc220-wan" \
    "$OWRT_DIR/target/linux/econet/base-files/sbin/en75_chboot"
do
    [ -f "$f" ] || die "Gerekli dosya bulunamadı: $f"
    sed -i 's/\r$//' "$f"
    chmod 0755 "$f"
done

# rpcd ucode eklentisi world-writable (0777) olursa yuklenmez; 0644 + LF garantiye al
for f in \
    "$base/etc/config/vc220" \
    "$base/usr/share/luci/menu.d/luci-app-vc220.json" \
    "$base/usr/share/rpcd/acl.d/luci-app-vc220.json" \
    "$base/usr/share/rpcd/ucode/vc220.uc" \
    "$base/www/luci-static/resources/view/network/vc220.js" \
    "$OWRT_DIR/target/linux/econet/base-files/usr/share/rpcd/ucode/dsl.uc"
do
    [ -f "$f" ] || die "Gerekli dosya bulunamadı: $f"
    sed -i 's/\r$//' "$f"
    chmod 644 "$f"
done

# 5. Temiz yapılandırmayı uygula ve bağımlılıkları çöz
echo "[5/5] Hedef yapılandırması (defconfig) uygulanıyor..."
if [ "$keep_config" -eq 0 ]; then
    tr -d '\r' < "$ROOT_DIR/config/vc220-g3u-v2.diffconfig" > "$OWRT_DIR/.config"
fi
make -C "$OWRT_DIR" defconfig

for symbol in "$PROFILE" CONFIG_PACKAGE_vc220-check CONFIG_PACKAGE_nand-utils \
    CONFIG_PACKAGE_kmod-econet-eth CONFIG_PACKAGE_kmod-ecnt-dmt-612 \
    CONFIG_PACKAGE_kmod-econet-ptm CONFIG_PACKAGE_ppp-mod-pppoe; do
    grep -qxF "$symbol=y" "$OWRT_DIR/.config" || die "Gerekli seçim eksik: $symbol"
done

echo
echo "============================================================"
echo " Hazırlık Tamamlandı!"
echo " Derlemek için: cd \"$OWRT_DIR\" && make download -j\$(nproc) && make -j\$(nproc)"
echo " Veya        : ./scripts/derle.sh \"$OWRT_DIR\""
echo "============================================================"
