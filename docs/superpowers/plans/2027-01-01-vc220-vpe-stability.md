# VC220 dual-VPE stability build implementation plan

> **For agentic workers:** Use superpowers:subagent-driven-development or superpowers:executing-plans. Steps use checkboxes for tracking.

**Goal:** Build an experimental DSL image with three targeted defensive fixes and separate per-VPE interrupt telemetry in the PC observer.

**Architecture:** Patch the pinned mt76 and Linux sources through the existing OpenWrt overlays. Keep the host observer additive. Use a separate build tree and a distinct output directory; do not flash the router.

**Tech stack:** OpenWrt, Linux 6.18.39, mt76, MIPS, Bash, Python 3, WSL.

## MT76

- [ ] Add two regression checks using the prepared mt76 source: submit the real cleaner to the existing host harness with an invalid vs valid completion cursor and assert no premature reclamation; check that `mt7603_pse_client_reset()` passes the physical register value to the locking wrappers. Run both against the baseline and confirm they detect the old behavior.
- [ ] Add two overlay patches after 913. In the reset function use `u32 addr = MT_CLIENT_BASE_PHYS_ADDR + MT_CLIENT_RESET_TX;` and preserve all subsequent operations. In the normal MT7663 TX cleaner, read the cursor as `u32`, reject values outside the ring, and compare wrap-aware distance from the current `tail` with both the published `Q_READ(q, cpu_idx)` and `q->queued - done`; take each snapshot under `q->lock` initially and when refreshing. Release `cleanup_lock` before a rate-limited warning and avoid another batch after an invalid read. Leave reset flush and MT7603 behavior unchanged. Make the existing historical comparison harness reverse the new DMA patch before reversing 912/910/909.
- [ ] Run the focused MT76 tests and the existing station/reload/DMA suite against the forward-patched source.

## HPT and observer

- [ ] Test the HPT callback with and without a handler using extracted C or a focused source contract. Add a new platform patch after 930 changing the unconditional call to `if (dev->event_handler) dev->event_handler(dev);`; preserve the acknowledge and IRQ setup. Rerun the focused test.
- [ ] In `tests/test_monitor.py` exercise sample construction with two CPU columns, one CPU column and unrelated IRQs. In `deneysel/dual-vpe/kararlilik-izle.py` match exact `IPI call`, `IPI resched` and `timer` suffixes; use interrupt header CPU IDs and emit per-CPU fields without synthesizing offline counts; retain aggregate timing and existing sample keys. Run `python3 -B tests/test_monitor.py`.

## Build and packaging

- [ ] Copy only approved overlay patches into the isolated WSL OpenWrt tree. Regenerate the affected kernel/package outputs; make the target with the existing DSL `.config`. Verify the staged driver/compiler output and all host tests.
- [ ] Preserve ordinary package naming rules. Add an experimental package output selection after RC9 selection in `deneysel/dual-vpe/paketle.sh`, then run `bash deneysel/dual-vpe/paketle.sh dsl "$HOME/vc220-vpe-stability"`. Inspect `tests/verify_build.py` results and run `sha256sum -c SHA256SUMS` in the emitted directory. Record checks and the image path; do not claim the reset is fixed on hardware.
