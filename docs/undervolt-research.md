# CPU/GPU undervolt research (bronco, SM8475/cape)

Status: research only, no code written. Sources pinned in `sources.env`
(LineageOS `lineage-24.0` kernel `184ff4a`, devicetrees `4d2ea0e`), plus
read-only live probes on a ThinkPhone running this kernel (2026-12-11).

## TL;DR

| Rail | Feasible? | Route |
|---|---|---|
| GPU (Adreno 730) | Yes — proven pattern (KonaBess) | Edit one RPMH corner (`qcom,level`) per pwrlevel in DT, ship a DTB that actually boots |
| CPU (EPSS) | Unknown — research problem | Only plausible hook is writing the EPSS `VOLT_LUT`; writability/firmware-lock unknown, no public prior art on EPSS SoCs |
| CPU/GPU freq caps | Yes, today | `scaling_max_freq` / KGSL `max_pwrlevel`, but vendor init + power HAL overwrite at boot; needs apply-at-boot after HAL starts |

The blocker for every route is packaging, not kernel source: Shinobu ships
only the GKI `Image` (`scripts/anykernel3.sh.in:8` `do.modules=0`;
`scripts/make-boot-image.sh:69-71,112-115` keeps stock ramdisk/cmdline/DTB).
`qcom-cpufreq-hw`, `msm_kgsl` and `sched-walt` are all `=m` vendor modules
(`kernel/arch/arm64/configs/vendor/waipio_GKI.config:4,199,326`) loaded from
the ROM's `vendor_dlkm`. Edits to those drivers or to `cape*.dtsi` build
cleanly here but never reach the device until packaging changes (ship the
`.ko`s, ship/replace the DTB, or build the driver in — each with KMI/ABI
consequences).

## Live device inventory (read-only probe)

- Governor is `walt` on policies 0/4/7 — vendor userspace overwrote the
  kernel default (`schedutil` built-in, `cpufreq.default_governor=performance`
  in DT bootargs is also a placeholder). `reflex`/`schedutil` exist but are inactive.
- CPU cpuinfo ranges: 300000–2016000 (L), 633600–2745600 (G), 787200–3187200 (P) kHz.
  Policy7's *available* list currently tops at 2995200.
- No voltage sysfs anywhere under cpufreq (no `vdd_levels`, `UV_mV_table`, …) —
  SmartPack's CPU Voltage page is gated on those files, hence absent.
- GPU: 13 levels, 220–900 MHz (`gpu_available_frequencies`), governor
  `msm-adreno-tz`, `max_pwrlevel: 0` means level 0 = 900 MHz allowed.
  No `pwrlevels/` sysfs in this driver generation.
- `/sys/kernel/debug` is empty (debugfs not mounted), no `/dev/mem`,
  no `/proc/device-tree`. `/sys/kernel/qcom-cpufreq-hw/print_cpufreq_debug_regs`
  works (freq-LUT only, no volt-LUT dump).
- loaded: `qcom_cpufreq_hw`, `qcom_cpufreq_hw_debug`, `msm_kgsl`,
  `sched_walt`, `rpmh_regulator`, `qcom_cpufreq_hw` (480+ modules total).

## GPU: solved problem, DT-level (KonaBess-class)

Voltage per level is an RPMH ARC corner, not µV. `adreno_of_parse_pwrlevels()`
(`kernel/drivers/gpu/msm/adreno.c:629-712`) reads `qcom,level`/`qcom,cx-level`
per pwrlevel; `adreno_build_opp_table()` registers dummy OPPs with voltage 0.
At probe, `gen7_build_rpmh_tables()` (`adreno_gen7_rpmh.c:387-416`) folds the
levels into a DCVS table sent to GMU firmware (`adreno_gen7_hfi.c:608-614`),
rounding each requested level **up** to the next corner present in cmd-db
(`setup_volt_dependency_tbl()`, `adreno_gen7_rpmh.c:72-118`). The µV each
corner maps to lives in RPMH firmware/cmd-db, not in-tree.

Stock table (`kernel-devicetrees/qcom/cape-gpu.dtsi:71-248`, Adreno730v3,
initial pwrlevel 11 = 285 MHz):

| lvl | MHz | GX level | CX level |
|---|---|---|---|
| 0 | 900 | TURBO_L1 (416) | TURBO_L1 (416) |
| 1 | 862 | TURBO (384) | TURBO (384) |
| 2 | 815 | NOM_L1 (320) | NOM_L1 (320) |
| 3 | 765 | NOM (256) | NOM (256) |
| 4 | 710 | SVS_L2 (224) | NOM (256) |
| 5 | 645 | SVS_L1 (192) | SVS_L1 (192) |
| 6 | 580 | SVS_L0 (144) | SVS_L1 (192) |
| 7 | 515 | SVS (128) | SVS (128) |
| 8 | 439 | LOW_SVS_L2 (96) | SVS (128) |
| 9 | 364 | LOW_SVS_L1 (80) | SVS (128) |
| 10 | 324 | LOW_SVS (64) | LOW_SVS (64) |
| 11 | 285 | LOW_SVS_D1 (56) | LOW_SVS (64) |
| 12 | 220 | MIN_SVS (48) | LOW_SVS (64) |

- KonaBess (original) explicitly supports `cape_singleBin` (8+ Gen 1):
  since cape has no separate GPU opp-table, "undervolt" = step `qcom,level`
  down one corner in the freq-table editor. E.g. 900 MHz TURBO_L1→TURBO.
  https://github.com/libxzr/KonaBess (ChipInfo.java)
- KonaBess-Next lists 8+ Gen 1 but warns older-chip support may be broken
  mid-rewrite; prefer original KonaBess for the first experiment.
  https://github.com/KonaBess-Next/KonaBess-Next
- "Granulated" arbitrary 1–480 values collapse upward to the next valid
  cmd-db corner on cape — no voltage continuum.
- Caps: `KGSL_MAX_PWRLEVELS=16` (cape uses 13); freqs round via GPUCC
  `clk_round_rate` (`kgsl_pwrctrl.c:1620-1628`).
- Existing userspace control is freq-only: `max_pwrlevel`, `min_pwrlevel`,
  `max_gpuclk` (thermal PM-QoS path, `kgsl_pwrctrl.c:482-518`),
  `gpuclk` (transient, governor retakes), devfreq `max_freq`.
  SmartPack's GPU page already works against these nodes.

Resolved on-device (2026-12-11, XT2309-2, soc_id 530):

1. **The booted DTB lives in `vendor_boot`** (v4 header, dtb size 959222 =
   two concatenated 479611-byte cape bases differing only in `msm-id`
   0x212/0x21c; soc_id 530 → the 0x212 base boots). `boot.img` carries no
   DTB. The 5 `dtbo` overlays (board-ids b100/b200/a100/a300/a400) contain
   **no** gpu-pwrlevel fragment — only thermal `cooling-device = <&msm_gpu>`
   references — so a base-DTB edit is not overwritten by overlays.
   Runtime `/sys/firmware/devicetree/base/.../qcom,gpu-pwrlevel@0` matches
   stock `cape-gpu.dtsi` exactly (900 MHz/416 … 220 MHz/48).
2. **cmd-db `gfx.lvl` corners actually present** (debugfs dump, µ16 LE):
   48, 56, 64, 80, 96, 128, 144, 192, 224, 256, 320, 384, 416 — i.e. every
   corner is already used by some stock pwrlevel. There are **no spare
   intermediate steps** (no 52/60/72/288/336/400/432 on GX; `cx.lvl` has
   432/448 above stock max, `mx.lvl` tops at 448). Undervolting = move a
   frequency to the next existing corner down, colliding with the level
   below (KonaBess's TURBO_L1→TURBO at 900 MHz is exactly this).
   The µV behind each corner is RPMh-firmware-resident; not in cmd-db.

## CPU: EPSS hardware owns voltage; classic paths are dead

`qcom-cpufreq-hw` (`kernel/drivers/cpufreq/qcom-cpufreq-hw.c`, EPSS variant):

- Voltages/frequencies are **not in DTS** — CPU nodes in
  `kernel-devicetrees/qcom/cape.dtsi:59-212` have only `qcom,freq-domain`.
  At probe, `qcom_cpufreq_hw_read_lut()` (:494-574) reads the hardware LUTs
  from MMIO: freq at base+`0x100`, **volt at base+`0x200`** (:92-102), field
  in mV (1 LSB = 1 mV, :535-537). Values are programmed by bootloader/EPSS
  firmware per speed-bin fuse before Linux boots.
- Runtime: driver writes only a perf-state **index**
  (`REG_PERF_STATE` 0x320, :267). EPSS sequences PLL+voltage itself.
  No `regulator_set_voltage()` anywhere. There is no CPU regulator in DTS
  (`cape-regulators.dtsi` has SoC rails only); no Linux CPR on this path
  (`CONFIG_QCOM_CPR` unset, cpr.c matches only qcs404).
- So: DT `opp-microvolt` edits = ignored; patching
  `dev_pm_opp_add(volt)` = Energy-Model-only, false confidence;
  CPR corner offset = not applicable. No public runtime CPU voltage-offset
  implementation exists for EPSS SoCs (SM8350/8450/8475/8550) — searched
  Sultan/arter97/Meteoric/Franco trees: governors and freq caps only.
- **Live LUT dump (2026-12-11, XT2309-2, read-only):** the dynamic OPPs
  created from the LUT are readable at
  `/sys/kernel/debug/opp/cpuN/opp:<Hz>/supply-0/u_volt_target`
  (mount debugfs first; no energy-model sysfs on this build). Ranges:
  silver 300 MHz/592 mV … 2016 MHz/832 mV (16 OPPs); gold 633/600 …
  2745/924 (20); prime 787/580 … 2995/908, then a **+68 mV jump to
  976 mV at the 3187 MHz top bin** (21). These are the LUT mV fields;
  the actual rail is whatever EPSS/CPRh applies around them.
  `dcvsh_freq_limit` read no-limit on all domains at idle.
- Misnomers to avoid: `CONFIG_QTI_CPU_VOLTAGE_COOLING_DEVICE`
  (`cpu_voltage_cooling.c`) only *reads* OPP voltages to pair freq caps;
  it sets no voltage.

**Discriminator experiment (2026-12-11, XT2309-2) — outcome (c):**
a small out-of-tree probe module (built with the tree's Android clang,
loaded via KSU root insmod; no module-signature enforcement) read the
EPSS LUTs by MMIO and matched the OPP dump exactly. It then wrote a
modified mV field (832→807 mV, corner bits preserved) to the
*inactive terminator row* (row 16) of the silver domain's volt LUT.
**The device reset immediately during the write** (boot reason
`reboot`, no pstore capture) and booted cleanly afterwards with stock
LUTs reprogrammed by XBL. Read access is fine; the write faults —
consistent with EL2 write-protection of TZ-programmed LUTs on
SDM845-onward parts. The direct-MMIO volt-LUT path is closed; the
only remaining theoretical avenue is an undocumented SCM/TZ offset
call, for which no public evidence exists. CPU "undervolting" on
bronco remains frequency caps only. Follow-up caveat test (same
session): writing only the virtual-corner bits [21:16] of the same
inactive row (15→14, mV field untouched) also reset the device
immediately — both halves of the volt-LUT word are write-protected.

For completeness, the hook tested above was: write `REG_VOLT_LUT`
(base+`0x200`+4·index per domain 0x17d91000/2000/3000) with an offset
subtracted, mirror into the dynamic OPPs, expose writable sysfs.
Unknowns that were open before the test:

1. Are LUT registers writable from Linux (locked by TZ/AOP, or rewritten
   by EPSS firmware on resume/thermal events)?
2. Does EPSS firmware closed-loop AVS trim on top of the LUT (would
   partially negate an offset)? Nothing in-tree answers this.
3. LUT dump: the in-tree debug module dumps only the freq-LUT; volt-LUT
   values must be read on-device (needs a reader: debugfs mount + a small
   probe, or extend `qcom-cpufreq-hw-debug.c`).

Cross-chipset follow-up research (second round) sharpened this:

- **No public runtime CPU voltage-offset exists for any EPSS SoC**
  (SM8250→SM8650), upstream, downstream or custom kernels. All verified
  "CPU undervolt" features live on regulator-owning-DVFS parts: pre-OSM
  Qualcomm CPR (DT adjustment tools, e.g. msm8998), Exynos ACME/CAL
  (FloppyKernel `/sys/kernel/exynos_uv/*_uv_percent`, percent of the
  per-device calibrated ASV table — a good safety pattern), MediaTek
  regulator cpufreq. None transfer: EPSS has no Linux voltage consumer.
- **The only EPSS volt-LUT write attempt on record is gated off:**
  Del Regno's unmerged CPRh-aware OSM programming series writes
  `REG_VOLT_LUT` only for pre-SDM845 parts (`uses_tz=false`) and warns
  SDM845-onward OSM is bootloader-programmed and hypervisor
  write-protected — calling it there "will result in a hypervisor fault
  with system reboot in most cases".
- **Counter-evidence (SM8250, Singularity/Anomaly kernel):** a shipping
  custom kernel writes cloned stock voltage words into a spare LUT row
  at probe without faulting, but documents that EPSS *sanitizes*
  inactive rows (written freq read back as stock), requiring
  write-through immediately before the `PERF_STATE` write. Writes are
  thus accepted-then-possibly-sanitized, not proven effective: it
  never writes a *changed* voltage.
- **Who owns the LUT:** XBL composes rows from a freq plan + CPRh corner
  voltages derived from fuse "float voltages" (`/cpr.bin`); CPUCP
  firmware never touches the LUT window at runtime; each `VOLT_LUT`
  word packs open-loop mV [11:0] + virtual corner [21:16], and on
  CPRh parts the corner selects the closed-loop band — editing only
  the mV field may be nullified by CPR. No CPU/APC ARC resource exists
  in cmd-db (max-vote aggregation would defeat a lower Linux vote
  anyway). MediaTek's Headwolf KPM is the cautionary analogue: its
  CSRAM voltage writes are overwritten by MCUPM firmware on every DVFS
  transition, forcing kprobe resync before each transition.
- **Discriminating experiment** (if ever attempted): write a changed
  voltage to an *inactive/spare* row, read back immediately and after a
  `PERF_STATE` round-trip, check rail telemetry. Readback-sticks + no
  rail change ⇒ CPR-corner dominance (no-op); readback-reverts ⇒
  sanitization; fault ⇒ locked. Treat the virtual-corner bits as a
  separate, much riskier experiment. Safety gold standard from
  Unisoc's firmware-offset design: default 0, clamped, try-once with
  10-minute survival mark and auto-revert on crash.

If (1)–(2) pass, shipping needs either `CONFIG_ARM_QCOM_CPUFREQ_HW=y`
(built-in; vendor `.ko` duplicate-registration must be tested) or
AnyKernel `do.modules=1` with a replaced `qcom-cpufreq-hw.ko`. A built-in
shim that ioremaps the EPSS bases and rewrites the volt-LUT after probe is
a third, race-prone option. Default must be offset 0, applied from
userspace at boot (SmartPack Custom Controls / late boot service), so a
bad value resets on reboot instead of bootlooping.

## Boot-time overwrite & apply-at-boot ordering

Vendor init + libperfmgr power HAL write governor and min/max freqs at boot
and per hint (`ResetOnInit`), thermal-engine clamps via DT thermal zones
independent of kernel patches. This is why `walt` is live despite
`schedutil` being the built-in default. Consequences:

- Freq caps must be (re)applied **after** vendor init/power-HAL start
  (SmartPack "apply at boot" does this ordering) — as @Abdul Basit noted.
- A kernel-resident voltage offset is immune to these rewrites; a DT GPU
  edit survives everything except OTA/vendor_boot restore.
- Recovery paths differ: bad GPU DT → GMU hang/black screen (keep tested
  stock `boot`/`vendor_boot` fastboot restore); bad CPU offset applied
  in-kernel unconditionally → bootloop-class. Prefer userspace-applied.

## GPU single-step experiment (2026-12-11, XT2309-2)

Method: in-place FDT cell patch of the *stock* `vendor_boot_a` DTBs
(repo-built DTBs diverge from stock by ~4200 lines in unrelated nodes,
so they were not substituted). Exactly 4 bytes changed in the 96 MB
image: `qcom,gpu-pwrlevel@0` `qcom,level` and `qcom,cx-level`
416→384 (TURBO_L1→TURBO) in both base DTBs. Decompile-diff verified
only those properties changed. Flashed to active slot `_a` only
(stock image pulled beforehand as rollback; slot `_b` untouched).
Runtime DT confirmed 384/384 at lvl0, frequencies unchanged.

Steel Nomad Light, identical flow (900 MHz @ 99% busy both runs):

| | Score | FPS | Load samples (temp °C / current mA) |
|---|---|---|---|
| Stock | 880 | 6.52 | 60.1/−933, 64.8/−817, 64.4/−1085 |
| Patched (lvl0 only) | 883 | 6.54 | 58.1/−828, 62.4/−849, 64.8/−787 |
| Patched round 2 (lvl0–6) | 883 | 6.55 | 59.7/−817, 60.5/−866, 63.6/−943 |
| Patched round 3 (full table) | 884 | 6.55 | 58.9/−809, 60.9/−809, 64.0/−951 |

Round 3 extends round 2 to levels 7–11 (GX; CX at 7–9). Level 12 GX
stays at the 48 MIN_SVS floor; CX at levels 10–12 stays 64 because
cmd-db has no cx corner between 16 and 64 (16 is a cliff-edge drop,
deferred). The GMU-init level (11, 285 MHz) now runs at GX 48/CX 64;
boot, idle and resume worked normally. All scores within ±0.5% —
no measurable performance change, stability held on this unit.
Current means at 900 MHz: stock ≈−945 mA, r1 ≈−821, r2 ≈−875,
r3 ≈−856 (n=3 each, noisy gauge — indicative only).

Round 4 (top half two corners down: 900 MHz GX 320/CX 256, 862 GX
256/CX 192, …; levels 7–11 keep round 3): **883 (6.55 FPS)**, stable,
no faults. This die tolerates ≥2 corners of reduction at the top bin
under Steel Nomad load. That is a single-unit result — shipping
defaults for other dies should stay at one corner (round 3).

Round 5 (round 3 + CX 64→16 at levels 10–12, the only remaining cx
step): **883 (6.54 FPS)**, stable — GMU probe accepted CX 16 at the
init level (11), display/idle/load all normal, no faults. The cliff
is tolerated on this die; long-idle/suspend behaviour at retention
CX is the residual unknown.

Score summary (Steel Nomad Light): stock 880, r1 883, r2 883,
r3 884, r4 883, r5 883 — all within noise; no performance cost at
any tested step. Load current trended lower in all patched runs
(means ≈−820…−875 mA vs stock ≈−945 mA, noisy gauge, indicative).

Round 2 (fresh patch from stock): GX one gfx-corner down and CX one
effective cx-corner down at levels 0–6 (900…580 MHz); levels 7–12
stock. Same result: stable, no faults, score unchanged. Caveat:
Steel Nomad Light mostly pins 900 MHz, so mid-level corners are
validated at GMU probe (table build would `-EINVAL` on an unsupported
corner) rather than under sustained shader load at those bins.

No KGSL/GMU faults in dmesg. Score identical within noise; battery
current trended ~13% lower under load on the patched run (n=3 per
run, noisy fuel gauge, patched run started warmer — directionally
positive, not conclusive). Conclusion: one-corner GPU undervolt at
900 MHz is stable on this unit; per-device variance still applies.

## GPU runtime voltage-table sysfs: feasibility (second-round research)

- **No public runtime KGSL voltage-offset patch exists** for a6xx/a7xx
  (Sourcegraph/web searches: zero). All A730 undervolting in the wild is
  KonaBess-class DTB editing + reboot.
- **Why Exynos Mali runtime UV doesn't transfer:** A2N's writable
  `gpu_volt` (`<kHz> <µV>`, updates CAL fvmap + ASV table) works because
  the Mali governor re-reads `platform->table[].voltage` on *every* DVFS
  step and calls the regulator directly. KGSL+GMU is the opposite: the
  DCVS table is built once at probe from cmd-db aux tables and sent to
  GMU firmware at GMU start (`gen7_hfi_start`).
- **Critical resend caveat:** `gen7_hfi_send_gpu_perf_table()` caches its
  command buffer (`static u32 cmd_buf[200]`, early-return if `hdr` set).
  Even a GMU power-cycle resends the *original* table unless the cache
  is invalidated **and** tables are rebuilt from mutated
  `pwrlevels[]`. Feasible design: sysfs store mutates
  `voltage_level`/`cx_level`, re-runs `gen7_build_rpmh_tables()` while
  idle, clears the static cache, applies at next natural GMU start
  (idle collapse) instead of forcing a power-cycle under load.
- **ACD caveat:** per-level `acd-level` (droop mitigation) is sent in a
  separate HFI table and is tuned per corner. Our DTB stepping leaves
  ACD stock; rounds 1–3 below passed regardless, but a runtime feature
  should treat ACD explicitly.
- **Managers:** neither SmartPack nor Kernel Adiutor parses *any* GPU
  voltage table (KGSL freq-only); no open manager would discover a new
  node. SmartPack Custom Controls or new manager code would be required.
- Offsets must be expressed in **corner steps**, not mV: no public
  µV-per-corner table exists for SM8475 gfx/cx (the circulating
  `V≈250+2.5·vlvl` formula is A650-derived and internally inconsistent).

## Delivery: round 3 is an optional `vendor_boot` companion

The round-3 GPU edits are **optional and independent** of the Shinobu
kernel. `boot.img` (kernel) and `vendor_boot` (GPU table) flash and roll
back separately; any combination boots:

- stock kernel + stock vendor_boot, Shinobu kernel + stock vendor_boot
  (today's behaviour), or Shinobu kernel + round-3 vendor_boot.

Two delivery shapes:

1. **Separate file:** release ships the usual `boot` image plus a patched
   `vendor_boot` built from the pinned stock image for the same
   LineageOS build (same pinning/verification pattern as `boot.img`);
   user flashes both slots explicitly, e.g.
   `fastboot flash boot_a …` / `fastboot flash vendor_boot_a …`.
2. **AnyKernel3:** extend `scripts/anykernel3.sh.in` (currently
   `BLOCK=boot` only) to also flash the current slot's `vendor_boot`
   after `boot`. One install updates both partitions.

Condition: the patched `vendor_boot` must be derived from the stock
image of the **same ROM build** as the target device's vendor modules.
Our tested image was patched in place from the test device's own stock
`vendor_boot_a` (50 bytes differ from stock across both DTBs; see the
experiment section). OTA replaces both partitions; users reflash both,
same habit as the kernel today.

### KonaBess equivalence

KonaBess (legacy) / KonaBess-Next edit the same `qcom,level` /
`qcom,cx-level` cells in the DTB inside `vendor_boot` and reflash —
the same end state as our manual patch, reached by decompile → edit
text → recompile → repack instead of in-place byte patching.
Unverified on bronco specifically:

- the DTB section holds **two concatenated base DTBs** (msm-id
  0x212/0x21c); whether KonaBess's dtc round-trip preserves both is
  untested — our test device boots the first, a v2-variant phone
  needs the second;
- its preset dropdown includes corners absent from cape cmd-db
  (52, 60, 72, 288, 336, 400…), which the driver silently rounds
  **up** to the next real corner;
- reboot required per change; root + unlocked bootloader required
  (both satisfied on the test device despite spoofed
  `ro.boot.flash.locked=1` / `verifiedbootstate=green` props).

A no-flash validation is possible: import a stock `vendor_boot` copy
in the app, make the round-3 edits, export, and diff the resulting
DTBs against our hand-patched image.

### Safe CPU tests (2026-12-11, no LUT writes)

- **Raw LUT dumps (probe module, read-only)** for all three domains
  match the OPP debugfs dump (prime rows 0/2 read 584/616 mV raw vs
  580/612 mV in OPPs — minor per-boot compose variance). Prime's top
  row (20) is a boost row: 976 mV, core-count field=2 (vs 4 for the
  rest), `CPUFREQ_BOOST_FREQ` flagged.
- **Perf-state under load:** with cpu7 pinned at 100% (busyloop),
  `REG_PERF_STATE` read 20 — the 976 mV boost row is what a single
  saturated prime core actually runs at.
- **Freq-cap A/B (the viable CPU lever), prime pinned, 60 s phases,
  steady-state means:** walt @3187200 MHz: 428 mA, zone33 80.5 °C;
  walt capped @2995200: **278 mA (−35%), 72.2 °C (−8 °C)** — avoiding
  the 976 mV bin (908 mV at 2995 MHz) is a large, clean saving.
  Governors at saturated load are indistinguishable (walt 428 mA,
  schedutil 439 mA, reflex 433 mA — all pin max freq; thermal-start
  order effects at the few-% level). Governor differences need
  bursty/interactive load to measure. Whole-device battery current,
  not prime-rail power; single-core load only.
- **LUT stability:** raw prime LUT identical before/after a
  suspend/resume cycle — EPSS firmware does not rewrite rows on
  suspend. BCL debugfs nodes exist but expose no readable rail data.

## Risks

- Silicon variance: fuse-calibrated corners exist because dies differ.
  A fixed −25 mV stable here may corrupt another XT2309, worst at prime
  top bin / temperature extremes. Start ≤10 mV, stress per domain.
- Measure, don't trust sysfs: an offset that EPSS firmware ignores/trims
  reads back fine. Validate with rail/power observation (BCL/hwmon where
  available; otherwise package power + thermal delta under fixed load).
- KMI gate (`scripts/build-kernel.sh:270-282`): internal/static driver
  changes keep CRCs; signature/export changes break vendor module loading.

## Recommended investigation order

1. ~~Locate the booted DTB + dump cmd-db~~ — done (see GPU section):
   DTB is in `vendor_boot`, all 13 `gfx.lvl` corners already used.
2. **GPU single-step experiment** (needs packaging decision): 900 MHz
   TURBO_L1→TURBO only, everything else stock; validate clocks/power/temp
   with `max_pwrlevel` clamping under load; keep verified restore path.
   Packaging options: (a) repack stock `vendor_boot` with edited base DTBs
   and ship/flash it (AnyKernel `vendor_boot` support, slot-aware) —
   mirrors the existing stock-boot-template build; (b) direct fastboot
   flash of an edited `vendor_boot_a` for a one-off test (needs AVB
   behaviour verified on the unlocked bootloader + stock backup handy).
3. **CPU LUT recon**: dump per-domain freq+volt LUTs on-device; then one
   contained writability probe (−10 mV, one domain/index, readback +
   suspend/resume + thermal persistence + power measurement). If firmware
   rewrites or locks → stop; fall back to freq-cap + governor tuning only.
4. **Only if 3 passes**: implement offset in `qcom-cpufreq-hw.c`
   (default 0, clamped, sysfs under the cpufreq-hw device; SmartPack
   Custom Controls for the UI — a legacy `vdd_levels` shim fits 3 EPSS
   domains poorly) and settle the `=y` vs shipped-`.ko` question.
