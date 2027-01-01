# VC220-G3u v2 dual-VPE stability build

## Scope

Produce one experimental DSL-profile dual-VPE sysupgrade image on top of `4165bdf`. Keep the existing branch, published image, flash, WAN/radio settings, watchdog, VEIC/IPI transport, PPE, PCIe MSI and timer acknowledge behavior unchanged. The reset's root cause is unconfirmed: the build addresses independently identified code defects and improves the next device observation. There is no unattended flash step.

## Changes

1. **MT7603 remap ownership.** Keep register addresses in physical form in `mt7603_pse_client_reset()` and its startup/recovery callers. Use the existing locked bus operations added by patch 913 for the mapped register reads, updates and individual poll iterations. Do not hold `reg_map_lock` over a timed wait. Preserve the reset sequence and per-poll deadline.
2. **MT7663 normal TX cleanup.** Validate the device TX cursor against the ring size, software pending count and the device-visible producer cursor before using it as a completion boundary, including any refreshed cursor after reaching a prior boundary. Sample the DMA and producer cursors together under the producer lock. Treat equal cursor/tail as no progress. On invalid cursor, do not reclaim buffers based on the invalid value; retain any legitimate work already accounted for, release the cleanup lock, and emit rate-limited diagnostics. Preserve normal wrap and batching, and preserve forced flush semantics. Do not change unrelated chip families.
3. **HPT.** Preserve the `U32_MAX` acknowledge write and register-before-enable behavior, but skip an absent clockevent handler. No replay or interrupt routing changes.
4. **Observation.** Keep existing aggregate timer output for compatibility and record separate `timer`, `IPI call` and `IPI resched` counts for CPU0/CPU1 in the PC-side reader. A missing CPU column or line must not be reported as a genuine zero. These are processed interrupt counts, not IPI dispatch/completion instrumentation.

## Verification and output

- Use focused host regressions for remap/reset routing, normal DMA cleanup with a valid wrap or invalid cursor, the HPT handler guard, and interrupt sample parsing. Check that each relevant regression detects the old behavior, then rerun it against the change. Retain existing mt76 and image verification checks.
- Build in a separate Linux build tree; retain the previous artifacts. Run the DSL packaging checks for the VC220-G3u v2 target and verify the resulting local checksums. Give the artifact a distinct experimental directory, and report any limitations (a static check or host regression does not emulate hardware).
- A successful build does not demonstrate that the device reboots are fixed. ONT-connected runtime comparison remains a separate device test.
