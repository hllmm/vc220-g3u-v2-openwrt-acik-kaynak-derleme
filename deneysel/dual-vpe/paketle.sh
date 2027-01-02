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
kernel_dir="$tree/build_dir/target-mips_24kc_musl/linux-econet_en751221/linux-6.18.39"
hpt_patch=931-clocksource-timer-econet-guard-event-handler.patch
pse_patch=914-mt7603-remap-pse-client-reset.patch
cursor_patch=915-mt7663-validate-tx-dma-cursor.patch
pending_patch=916-mt76-requeue-pending-stations.patch
worker_patch=917-mt7663-bound-tx-worker.patch
rx_patch=918-mt7663-account-rx-descriptors.patch
pending=0
if [[ -f "$tree/package/kernel/mt76/patches/$pending_patch" ]]; then
    pending=1
fi
stability=0
if [[ -f "$tree/target/linux/econet/patches-6.18/$hpt_patch" ]]; then
    stability=1
fi
bounded=0
if [[ -f "$tree/package/kernel/mt76/patches/$worker_patch" ||
      -f "$tree/package/kernel/mt76/patches/$rx_patch" ]]; then
    if [[ $pending != 1 || $stability != 1 ||
          ! -f "$tree/package/kernel/mt76/patches/$worker_patch" ||
          ! -f "$tree/package/kernel/mt76/patches/$rx_patch" ]]; then
        echo "Incomplete VC220 MT7663 worker/RX patch set" >&2
        exit 1
    fi
    bounded=1
fi
for patch in "$pse_patch" "$cursor_patch"; do
    if [[ -f "$tree/package/kernel/mt76/patches/$patch" ]]; then
        [[ $stability == 1 ]] || { echo "Incomplete stability patch set: $patch without $hpt_patch" >&2; exit 1; }
    elif [[ $stability == 1 ]]; then
        echo "Incomplete stability patch set: missing $patch" >&2
        exit 1
    fi
done
if [[ -f "$tree/package/kernel/econet-eth/patches/10-econet-eth-bql.patch" ]]; then
    out="$root/cikti/rc3-local/$variant"
    name="vc220-g3u-v2-rc3-local-$variant"
    for patch in "$root"/overlay/package/kernel/econet-eth/patches/*.patch; do
        cmp "$patch" "$tree/package/kernel/econet-eth/patches/${patch##*/}"
    done
    KERNEL_DIR="$kernel_dir" sh "$root/tests/test_whnat.sh"
    sh "$root/tests/test_qdma.sh" "$(dirname "$kernel_dir")/econet-eth-2026.01.27~1db74f83"
    python3 -B "$root/tests/test_country.py" "$tree"
fi
if [[ -f "$tree/target/linux/econet/base-files/etc/config/vc220" ]]; then
    out="$root/cikti/rc4-local/$variant"
    name="vc220-g3u-v2-rc4-local-$variant"
    python3 -B "$root/tests/test_performance.py" "$tree"
fi
if [[ -f "$tree/package/kernel/econet-eth/patches/11-econet-eth-ppe-cache-and-telemetry.patch" ]]; then
    out="$root/cikti/rc5-local/$variant"
    name="vc220-g3u-v2-rc5-local-$variant"
    sh "$root/tests/test_ppe_rc5.sh"
fi
if [[ -f "$tree/package/kernel/econet-eth/patches/12-econet-eth-rc6-rcu-whnat-and-napi-defer.patch" ]]; then
    out="$root/cikti/rc6-local/$variant"
    name="vc220-g3u-v2-rc6-local-$variant"
fi
if [[ -f "$tree/package/kernel/econet-eth/patches/14-econet-eth-recheck-bridge-on-whnat-attach.patch" && \
      -f "$tree/package/kernel/mt76/patches/907-mt76-publish-initialized-wcid-and-serialize-mt7615-poll.patch" && \
      -f "$tree/package/kernel/mt76/patches/908-mt7663-keep-confirmed-control-channel-on-late-update.patch" ]]; then
    out="$root/cikti/rc6-reload/$variant"
    name="vc220-g3u-v2-rc6-reload-$variant"
    for patch in "$root"/overlay/package/kernel/mt76/patches/*.patch; do
        if [[ $stability == 0 && ( ${patch##*/} == "$pse_patch" || ${patch##*/} == "$cursor_patch" ) ]]; then continue; fi
        if [[ $pending == 0 && ${patch##*/} == "$pending_patch" ]]; then continue; fi
        if [[ $bounded == 0 && ( ${patch##*/} == "$worker_patch" || ${patch##*/} == "$rx_patch" ) ]]; then continue; fi
        cmp "$patch" "$tree/package/kernel/mt76/patches/${patch##*/}"
    done
    for patch in "$root"/overlay/target/linux/econet/patches-6.18/*.patch; do
        if [[ ${patch##*/} == "$hpt_patch" && $stability == 0 ]]; then continue; fi
        cmp "$patch" "$tree/target/linux/econet/patches-6.18/${patch##*/}"
    done
    mt76_dirs=("$(dirname "$kernel_dir")"/mt76-*)
    [[ ${#mt76_dirs[@]} -eq 1 && -d "${mt76_dirs[0]}" ]]
    python3 -B "$root/tests/test_mt76_reload.py" "${mt76_dirs[0]}"
    if [[ -f "$tree/package/kernel/mt76/patches/911-mt76-bound-mt7603-poll-and-release-failed-wcid.patch" ]]; then
        VC220_MT76_LEGACY=$((1 - pending)) sh "$root/tests/test_mt76_stations.sh" "${mt76_dirs[0]}"
    fi
    if [[ $stability == 1 ]]; then
        sh "$root/tests/test_mt7603_pse_reset.sh" "${mt76_dirs[0]}"
        if [[ $bounded == 1 ]]; then
            sh "$root/tests/test_mt7663_worker.sh" "${mt76_dirs[0]}"
        fi
        env -u VC220_MT76_LEGACY VC220_RX_BOUNDED="$bounded" sh "$root/tests/test_mt76_dma_opt.sh" "${mt76_dirs[0]}"
    elif [[ -f "$tree/package/kernel/mt76/patches/909-mt76-mips-dma-fastpath-and-tx-cleanup-batch.patch" ]]; then
        VC220_MT76_LEGACY=1 sh "$root/tests/test_mt76_dma_opt.sh" "${mt76_dirs[0]}"
    fi
fi
if [[ -f "$tree/package/kernel/econet-eth/patches/15-econet-eth-qdma-rx-refill.patch" ]]; then
    out="$root/cikti/rc6-qdma/$variant"
    name="vc220-g3u-v2-rc6-qdma-$variant"
    sh "$root/tests/test_qdma_refill.sh" "$(dirname "$kernel_dir")/econet-eth-2026.01.27~1db74f83"
fi
if [[ -f "$tree/package/kernel/econet-eth/patches/16-econet-eth-whnat-direct-tx.patch" ]]; then
    out="$root/cikti/rc6-direct/$variant"
    name="vc220-g3u-v2-rc6-direct-$variant"
fi
if [[ -f "$tree/package/kernel/econet-eth/patches/17-econet-eth-whnat-hotpath-opt.patch" ]]; then
    out="$root/cikti/rc6-fastpath/$variant"
    name="vc220-g3u-v2-rc6-fastpath-$variant"
fi
if [[ -f "$tree/package/kernel/econet-eth/patches/20-econet-eth-whnat-ipv6-guard.patch" ]]; then
    out="$root/cikti/rc7-stability/$variant"
    name="vc220-g3u-v2-v0.1.0-rc.7-dual-vpe-$variant"
    for f in etc/vc220-release etc/sysctl.d/99-vc220.conf; do
        cmp "$root/overlay/target/linux/econet/base-files/$f" "$tree/target/linux/econet/base-files/$f"
    done
    python3 -B "$root/tests/test_monitor.py"
    if [[ $variant == dsl ]]; then
        for f in Makefile econet_ptm.c; do
            cmp "$root/overlay/package/kernel/econet-ptm/$f" "$tree/package/kernel/econet-ptm/$f"
        done
        python3 -B "$root/tests/test_ptm_reset.py"
    fi
fi
if [[ -f "$tree/package/kernel/mt76/patches/910-mt7663-bound-tx-cleanup-and-rx-work.patch" ]]; then
    out="$root/cikti/rc8-queues/$variant"
    name="vc220-g3u-v2-v0.1.0-rc.8-dual-vpe-$variant"
fi
if [[ -f "$tree/package/kernel/mt76/patches/911-mt76-bound-mt7603-poll-and-release-failed-wcid.patch" ]]; then
    out="$root/cikti/rc9-dev/$variant"
    name="vc220-g3u-v2-v0.1.0-rc.9-dev-dual-vpe-$variant"
fi
if [[ $stability == 1 ]]; then
    sh "$root/tests/test_hpt_handler.sh" "$kernel_dir"
    out="$root/cikti/vpe-stability-test/$variant"
    name="vc220-g3u-v2-vpe-stability-test-$variant"
    if [[ $bounded == 1 ]]; then
        out="$root/cikti/vpe-worker-918/$variant"
        name="vc220-g3u-v2-vpe-worker-918-$variant"
    elif [[ $pending == 1 ]]; then
        out="$root/cikti/vpe-pending-916/$variant"
        name="vc220-g3u-v2-vpe-pending-916-$variant"
    fi
fi
if [[ -f "$tree/target/linux/econet/patches-6.18/933-irqchip-mips-cpu-serialize-dvpe.patch" ]]; then
    sh "$root/tests/test_mt_ipi_lock.sh" "$kernel_dir"
    out="$root/cikti/vpe-ipi-lock-933/$variant"
    name="vc220-g3u-v2-vpe-ipi-lock-933-$variant"
fi
if [[ $variant == dsl ]]; then
    cmp "$root/overlay/package/kernel/ecnt-dmt-612/ecnt_dmt_wrapper.c" \
        "$tree/package/kernel/ecnt-dmt-612/ecnt_dmt_wrapper.c"
    cmp "$root/overlay/package/kernel/econet-ptm/files/ecnt_dsl.init" \
        "$tree/package/kernel/econet-ptm/files/ecnt_dsl.init"
    python3 -B "$here/test_lock.py" "$tree"
    bash "$root/tests/test_dsl_boot.sh" \
        "$tree/package/kernel/econet-ptm/files/ecnt_dsl.init" \
        "$tree/package/base-files/files/lib/functions.sh"
fi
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
cp "$kernel_dir/.config" "$out/kernel.config"
(
    cd "$out"
    sha256sum "$name-sysupgrade.bin" "$name-initramfs-kernel.bin" "$name.manifest" \
        config.buildinfo feeds.buildinfo version.buildinfo kernel.config > SHA256SUMS
    sha256sum -c SHA256SUMS
)
