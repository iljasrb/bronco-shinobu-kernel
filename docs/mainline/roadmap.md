# bronco mainline roadmap

Scope: upstream Linux (pinned `v7.3.8`, dev line `v7.4-rcN`) running on the
Motorola ThinkPhone, with an AOSP-mainline userspace of its own. Not the vendor
5.10 product this repository ships — see [README.md](README.md) for why that
distinction is structural and not a packaging detail.

Checked 2026-12-17 against the pinned tree in `linux-mainline/` (clean at
`5c9866169`), `out-mainline/` build artifacts, `mainline/` (build script,
config, DTS, patches) and the downstream DTS in `kernel-devicetrees/qcom/`.

## Headline

| | |
|---|---|
| Overall progress toward a daily-usable mainline bronco | **~30 %** |
| Hardware-verified (a feature proven on the phone) | **0 %** — nothing has been flashed yet |
| Kernel builds with the bronco DTB | **yes** (2026-12-17): `mainline/build.sh` completes, `Image` 43,796,992 B, bronco DTB 146,310 B with `__symbols__` |
| Flashed on hardware | **yes, and it does not reach userspace** — four flashes, three fast fallbacks and one clean disappearance from USB; our DTB was ruled out by a control test |
| Offline triage | payload, header, initramfs support, the whole USB gadget path and reserved-memory coverage all ruled out; one real defect found (`/memory` path) and fixed — [m2-triage.md](m2-triage.md) |
| Decisive unknown | whether Motorola ABL hands our DT to the kernel untouched |
| Hardest missing drivers | IPA (mobile data), CAMSS for waipio (camera), panel, audio card |

The single most misleading number here is 30 %. Every area's remaining work is
gated on the same untested step (M2: does the kernel even start with our DT),
so treat the score as "how much of the work is already written", not "how much
of a phone works". The honest reading is 30 % written, 0 % proven.

## How the percentages are scored

Each area is scored on three gates, weighted **40 / 30 / 30**:

- **Driver** — an upstream (or our own, patch-tracked) driver exists that
  claims to support the block on this SoC class. 40 %.
- **Wiring** — board description, config fragment and packaging exist in
  `mainline/`, and are consistent with what the drivers actually match.
  30 %.
- **Hardware** — a feature was observed working on a real bronco. 30 %.

Nothing scores on the third gate yet, so 70 % is the current ceiling. The
per-area weights in the overall figure are effort-shares toward a daily driver
(display, camera, mobile data and audio dominate).

## What we have now

Verified in the working tree, not from memory:

| Artifact | State |
|---|---|
| `mainline/build.sh` (329 lines) | fetch pinned tag → verify sha → reset tree → `git apply --check` + apply `mainline/patches/*` → install `mainline/dts/*` → defconfig + fragment merge → `Image` + bronco DTB → repack boot (`cmp` verifies ramdisk and kernel) → repack `vendor_boot` swapping only `--dtb` (`cmp` verifies DTB, bootconfig, vendor_ramdisk) → write self-verifying empty 24 MiB `dtbo.img` |
| `mainline/sources.env` | Linux `v7.3.8` = `5c9866169944…`, clang `r596125` (LLVM 22.0.2), stock `boot.img` and `vendor_boot.img` pinned by sha256, `DTBO_IMAGE_SIZE=25165824` |
| `mainline/bronco.config` (131 lines) | subsystem-grouped fragment: SM8450/8475 clocks, pinctrl, icb, rpmh, remoteprocs, UFS+ICE, PCIe, dwc3/eUSB2, QUP I2C/SPI, goodix SPI touch, pmic-glink/ucsi, DRM+simpledrm, MHI/QRTR, ath11k, BT, Android fs, pstore, binder |
| `mainline/dts/sm8475.dtsi` (157 lines) | cape deltas: eUSB2 PHY (`qcom,sm8550-snps-eusb2-phy`), `qcom,sm8475-qmp-ufs-phy`, sm8475 gcc/dispcc/camcc/gpucc/videocc/tlmm compatibles, GPU OPP table — each compatible re-checked against 7.3.8 drivers |
| `mainline/dts/sm8475-motorola-bronco.dts` (433 lines) | 11 regulators, `qcom,msm-id`/empty `qcom,board-id`, splash `simple-framebuffer`, reserved-memory (adsp/video/splash/ramoops), gpio-keys + PON keys, pmic-glink USB-C + fsa4480 + ptn3222, gt9916P on SPI4, UFS, USB 2.0 gadget |
| `mainline/patches/0001` (38 lines) | `goodix,gt9916P` in the Goodix Berlin SPI/I2C tables — upstreamable to `linux-input` as is |
| `mainline/patches/0002` (1767 lines) | SM8475 TLMM pinctrl — upstreamable to `linux-pinctrl` |
| `out-mainline/` (M0 run, pre-DTS) | `Image` 43,653,632 B, `boot-mainline.img` 46,510,080 B header v4 with stock ramdisk byte-identical, 409 DTBs, 326,608 B `.config` |
| bronco DTS compiles (checked 2026-12-17) | `cpp` + `dtc` on `sm8475-motorola-bronco.dts` → 108,324 B DTB, exit 0; its 26 warnings are all the inherited `sm8450.dtsi` kind (i2c/spi unit-address duplication, DSI `#address-cells`) |
| board identity in that DTB | `qcom,msm-id = <0x212 0x10000>`, the same value the stock base DTB in `vendor_boot.img` carries |

The stock `vendor_boot.img` was unpacked for comparison: its `dtb` field is
959,198 B, i.e. two FDTs of 479,599 B that differ only in the root
`qcom,msm-id`, and its root properties are `compatible = "qcom,cape"`,
`qcom,msm-id = <0x212 0x10000>`, `qcom,board-id = <0x00 0x00>`. Our DTS
carries an **empty** `qcom,board-id;` rather than `<0 0>` — a real mismatch to
fix before flashing, since ABL matches board-id while choosing a DT.

Verified upstream coverage in the pinned tree (`linux-mainline/`):

| Block | Upstream state |
|---|---|
| `sm8475.dtsi`, any bronco/cape board DTS | absent |
| `sm8450.dtsi` core | mdss + mdp + dsi0(+phy), gpu, gcc/dispcc/camcc/gpucc/videocc, tlmm, interconnect, rpmh, icc, ufs(+phy), usb_1 + eUSB2 HS PHY, pcie0/1, swr1/swr4 + wsa/rx/tx macros, lpass, adsp/cdsp/mpss/slpi remoteprocs, cpuidle |
| Adreno | a730 in the a7xx gpulist |
| Touch | `goodix_berlin_spi` with `gt9916` data |
| WiFi / BT | ath11k `wcn6855`, btqca; no board node |
| Camera | `camss-vfe-680` / `camss-csid-680` exist but only for sa8775p/qcs8300 resources; **no camss node in `sm8450.dtsi`** |
| Mobile data | no IPA node for SM8450 (nodes exist for sm8350/sm8550/sm8650) |
| Audio | `wcd938x`, `wsa883x`, `cs35l45`, soundwire v1.7.0 present; **no sm8450 machine driver** (`sound/soc/qcom` has sm8250 only) |
| Video | venus has no SM8450 support |
| Panel | no NT37703/VTDR6115 driver; generic `motorola,mot-panel` exists as a lead |
| Haptics / NFC | no pm8350b LRA driver; no SN100 driver |

## Progress by area

| Area | Driver | Wiring | Hardware | % | Why it is not higher |
|---|---|---|---|---|---|
| Build and packaging tooling | 100 | 100 | 0 | 70 | M0 proved the boot-image path; the `vendor_boot` + dtbo path has never run |
| DT delivery through Motorola ABL | 95 | 95 | 0 | 67 | packaging verified and the DTB builds with the right ids and symbols; hardware testing shows ABL still does not reach userspace, and a control run proved our DTB is not the cause |
| Core SoC platform | 90 | 60 | 0 | 54 | cape deltas and regulators wired; OPP/icc/cpufreq board policy missing |
| Storage (UFS + inline crypto) | 100 | 90 | 0 | 67 | `sm8475-qmp-ufs-phy` node written, unbuilt |
| USB gadget / adb | 95 | 90 | 0 | 65 | HS-only `dwc3` + eUSB2 node written, unbuilt |
| USB-C, PD and role switch | 90 | 85 | 0 | 62 | pmic-glink + fsa4480 + ptn3222 nodes written, unbuilt |
| Display controller (DPU/DSI) | 85 | 0 | 0 | 34 | M1 deliberately boots `simplefb`; mdss not wired for bronco |
| Panel driver and backlight | 10 | 0 | 0 | 4 | no driver for Tianma NT37703 / CSOT VTDR6115 |
| GPU (Adreno 730) | 85 | 35 | 0 | 45 | OPP table ported; zap shader, GMU, tz and cooling unwired |
| Touch (Goodix gt9916P) | 95 | 90 | 0 | 65 | patch + node + config done; one SPI write away from proven |
| Charging and fuel gauge | 50 | 10 | 0 | 23 | `qcom_battmgr` gives status/limits only; charger IC path unmapped |
| WiFi (WCN6855 / QCA6490) | 90 | 0 | 0 | 36 | no pcie1 node, no firmware path, no MAC provisioning |
| Bluetooth (WCN6855) | 90 | 0 | 0 | 36 | no `uart` node, no NVM file |
| Audio (wcd938x, wsa883x, card) | 55 | 0 | 0 | 22 | codecs/macros/SoundWire upstream; no sm8450 machine driver, no wiring |
| Sensors (SLPI SSC) | 0 | 0 | 0 | 0 | no SSC/QMI sensor client upstream; chip inventory not done |
| Haptics (pm8350b LRA) | 0 | 10 | 0 | 3 | downstream node known, no upstream driver |
| NFC (SN100) | 0 | 0 | 0 | 0 | upstream has NXP NCI I2C only, different part |
| Fingerprint (Egistec) | 0 | 0 | 0 | 0 | TEE-bound; mostly outside kernel scope |
| Modem control, voice, SMS | 70 | 15 | 0 | 33 | mpss remoteproc + QRTR/MHI upstream; board unwired, no voice path |
| Mobile data (IPA) | 0 | 0 | 0 | 0 | no SM8450 IPA data or node upstream |
| Camera (CAMSS VFE/IFE) | 15 | 0 | 0 | 6 | waipio VFE/IFE resources do not exist upstream at all |
| Video encode/decode (venus) | 10 | 0 | 0 | 4 | venus has no SM8450 support |
| Suspend and power management | 40 | 5 | 0 | 18 | cpuidle scaffolding only; unproven on waipio-class boards |
| Root (KernelSU on mainline) | 10 | 0 | 0 | 4 | plan only; SUSFS/NoMount do not apply here |
| AOSP mainline userspace product | 0 | 0 | 0 | 0 | nothing exists yet |

Milestone view: **M0 done**, **M1 written (~85 % of the work, 0 % verified)**,
**M2 packaging written (~60 %, unbuilt, untested)**, M3–M5 not started.

## What we need

### A. Boot chain and platform

Have: build/repack tooling that verifies its own output, a header-v4 image
built from the stock one, cape SoC deltas, regulators, reserved memory.

Need:
- **Fix `qcom,board-id` and run M1/M2 end to end.** The DTS itself compiles
  (verified), so the unknowns are the packaging path that has never executed
  (`mkbootimg --vendor_boot`, the inline empty-dtbo writer) and the kernel
  build with patches applied. Change `qcom,board-id;` to `<0 0>` to match the
  stock base DTB first. Size S.
- **Answer the ABL question.** Flash our `boot.img` + `vendor_boot.img` (base
  DTB) + empty `dtbo.img`, watch for console output on the splash framebuffer
  and USB/adb enumeration; pull pstore/ramoops afterwards. Size S, but it can
  invalidate the packaging design.
- **Fallback if ABL clobbers the DT:** port `uniLoader`'s SM8450 target so the
  DT never leaves our control. Size M–L, opposes nothing, only needed on
  failure.
- **Core platform polish:** CPU OPP tables for kryo on cape, interconnect
  paths, `cpufreq` (cpufreq-hw) node, thermal zones from
  `cape-bronco-thermal-overlay.dtsi`, `qcom,smem`/`qcom,cmd-db` checks.
  Size M.

### B. Storage and USB

Have: UFS host + SM8475 PHY nodes, ICE enabled, dwc3 + eUSB2, fsa4480 and
ptn3222 on I2C5, pmic-glink connectors.

Need: boot test; then settle the USB 3 question — M1 assumes a USB 2.0-only
board (`maximum-speed = "high-speed"`, `ptn3222` as the eUSB2 redriver, no SS
lane), which has to be checked against the downstream DTS and hardware before
wiring a SuperSpeed path; USB role-switch behaviour on cable plug; and
`androidboot.usbcontroller=a600000.dwc3` sanity from the stock bootconfig.
Size S–M after M2.

### C. Display and GPU

Have: DPU/DSI for SM8450 upstream, Adreno a7xx in mesa/msm, splash
framebuffer that already works at boot.

Need, in order:
1. **Panel driver.** Two parts: Tianma NT37703 and CSOT VTDR6115, 1080×2400
   DSC, 144 Hz, both `dsi_video_mode` (not command mode, so no TE pin). Each
   part appears in three DT variants and the tree does not say which SKU got
   which — see [panel-bring-up.md](panel-bring-up.md), which also transcribes
   the init sequences and costs the driver work out against the upstream
   panel API. Upstream pattern is a small `panel-novatek-nt37703.c` /
   `panel-visionox-vtdr6115.c` with DSC setup and
   `mipi_dsi_dcs_set_display_brightness` for backlight. The generic
   `motorola,mot-panel` driver is worth reading first — if it can express our
   panel from DT alone it saves a driver, but these sequences are real. Size L.
2. Wire mdss/mdp/dsi0 + panel + `dispcc` GDSC + backlight to the board, then
   retire `simplefb`. Size M.
3. GPU: zap shader firmware, GMU, cooling maps, GPU OPP validation. Size M.

Risk: panel bring-up is usually where a mainline port stalls, and it needs
both SKUs to be truly "done".

### D. Input and peripherals

Have: gt9916P patch, SPI4 node, gpio-keys and PON keys.

Need: prove touch on hardware (S). Then haptics (pm8350b LRA driver, S–M),
NFC (SN100 client, M), fingerprint (Egistec over SPI + TEE — treat as
out of scope until TEE exists, L).

### E. Network

Have: ath11k `wcn6855`, btqca, `wcn6855` firmware in linux-firmware.

Need: `pcie1` + `pcie1_phy` node with WLAN rails and `qcom,ath11k-calibration-variant`,
a BT `bluetooth` node using the existing `qcom,wcn6855-bt` binding (which
wants `vddaon`/`vdddig`/`vddrfa` supplies and `enable-gpios`) plus an NVM file,
MAC address provisioning (the vendor stack gets it from the modem/persist
partition; on mainline this is a real topic), regulatory domain. Size M for
WiFi, S for BT — but both are pure board work, no driver authoring.

Modem: enable mpss remoteproc, MHI + QRTR for control, `rmnet` for data once
IPA exists, voice via the modem's QMI voice service. Size M for control/QMI,
blocked beyond that by IPA.

### F. Audio

Have: wcd938x codec, wsa883x amps, lpass macros and SoundWire
controllers upstream.

Need: an `sm8450`-class machine driver (`sound/soc/qcom/sm8450.c`) modelled on
`sm8250.c`: DAI links for WCD938x (SoundWire), WSA883x speaker amps, VA
macro, mic biases. Then board wiring, `q6prm` clock IDs for cape, and
UCM/ALSA config in userspace. Size L. Nothing here is blocked, it is simply
absent.

### G. Sensors

Have: nothing.

Need: first an inventory (accelerometer/gyro/magnetometer/ALS/proximity part
numbers from the downstream `cape-bronco-sensor-overlay.dtsi` and the SLPI
config), then decide between (a) writing a SLPI SSC/QMI client — large,
nobody has done it upstream, or (b) driving the same chips directly over I2C
from the AP, which is what every other mainline port does. Option (b) needs
the sensors to be on AP-visible buses; that has to be checked. Size M–L and
genuinely uncertain.

### H. Camera and video

Have: camss framework, but its VFE680/CSID680 support is wired for
sa8775p/qcs8300 only, and `sm8450.dtsi` has no camss node.

Need: CAMSS resources for waipio (VFE 6.8 generation, CSID 6.8, 4-phase CSI
PHY for the combo PHYs), then the sensor drivers for bronco's parts, then the
Android camera HAL. Size XL; this is driver authoring from scratch and the
second-largest single item after IPA. Treat as out of scope for the first
usable build.

Video: venus has no SM8450 support either. Size L, low priority (software
decode covers most userspace).

### I. Power and suspend

Have: cpuidle scaffolding in `sm8450.dtsi`.

Need: validate `PSCI` deepest states on cape, RPMh sleep sets, wakeup
sources (touch, keys, modem), and then decide whether suspend is claimed at
all. r8q ships `TARGET_SUPPORTS_SUSPEND := false`; assume the same until
proven, and make userspace agree instead of fighting it. Size M–L, high
uncertainty.

### J. Root and userspace

Have: nothing on this branch.

Need: KernelSU with inline call-site hooks against 7.3.x (the r8q fork is the
closest reference); no SUSFS, no NoMount — they target vendor trees. Then the
userspace product: `device/mainline/{common,qcom-common}` fork with
`soc/sm8475`, `hardware/mainline/qcom`, Mesa + `drm_hwcomposer-upstream`,
`linux-firmware` packaging, `mm-radio`/ModemManager, module load lists as
data. Size L–XL and the reason this is a second product rather than a
`./build.sh` mode.

### K. Upstreaming and CI

Have: two patches that are upstream-shaped, DTS files that are not yet.

Need: add `sm8475.dtsi` and the board file to
`arch/arm64/boot/dts/qcom/Makefile`, drop the `qcom,msm-id`/`qcom,board-id`
ABL hacks from the submission version (they are not acceptable upstream —
keep them in a local overlay), send 0001 and 0002 to their lists, get review
on the missing machine driver and camss resources. Also: a CI target that
builds the mainline Image + DTB on every push, since nothing currently guards
these files. Size M.

## Critical path

```
M1/M2 build ──> flash + ABL go/no-go
                  ├── ABL accepts our DT ──> platform + UFS + USB ───┐
                  └── ABL rewrites the DT ─> uniLoader port ─────────┤
                                                                     ├─> display
   board work: WiFi/BT, audio card, charging, sensors ───────────────┤   (mdss +
   userspace: device/mainline/sm8475 ────────────────────────────────┘    panel)
                                                                     = "phone that works"

   IPA (mobile data)        ┐
   CAMSS for waipio (camera)┘── driver authoring from scratch, the research tail
```

Everything above the last two lines is reachable with work that has a known
shape. The last two lines are research projects: no SM8450-class mainline
board in public has mobile data or camera today.

## Gates

| Gate | Pass criteria |
|---|---|
| G1 — builds | `./mainline/build.sh` completes; `sm8475-motorola-bronco.dtb` compiles; each repacked image unpacks back to a byte-identical ramdisk, bootconfig and DTB |
| G2 — boots | Kernel messages on the splash framebuffer, USB/adb up, `dmesg` reachable; pstore survives a crash |
| G3 — platform | UFS rootfs mounts read-write, keys and touch work, thermal and battery readings sane |
| G4 — display | DPU/DSI + panel driver at 1080×2400, brightness control, `simplefb` retired |
| G5 — connectivity | WiFi associates, BT pairs, USB-C role switch and charging status correct |
| G6 — audio | Speaker, earpiece, mic and headset through the new machine driver |
| G7 — product | AOSP mainline userspace boots to launcher; OTA/KMI expectations disabled (`PRODUCT_OTA_ENFORCE_VINTF_KERNEL_REQUIREMENTS := false`) |

## Open risks

1. **ABL DT handling.** Still unknown, and no longer cheap: three flashes on
   2026-12-17 all fell back to the bootloader before userspace, and a control
   run with the stock LineageOS DTB failed identically, so the DTB is not the
   variable being tested. Before this can be answered the image needs a
   matched baseline (stock Motorola `boot`/`vendor_boot` for the installed
   build, or a real LineageOS install) *and* a way to see output — the
   `simplefb` console produced nothing on screen. Details in
   [README.md](README.md) under M2.
2. **Panel.** Two parts × three variants, no upstream driver, DSC 144 Hz video
   mode. The most likely place a working-but-headless port stays headless.
3. **Sensors.** No upstream precedent for SSC; may force AP-side drivers or
   may be impossible for some chips.
4. **Suspend.** Never proven on waipio-class boards; plan for no suspend.
5. **Version drift.** The pin is `v7.3.8` while the development line is
   `v7.4-rcN`; 409 DTBs and the whole `qcom` tree move every release. Rebase
   `mainline/dts/` and re-run the compatible checks each bump, and keep the
   fragment honest (a symbol that no longer exists is silently dropped by
   `olddefconfig`).
6. **Two products, one repo.** The vendor 5.10 kernel and this tree share a
   repository but not a userspace, a config or a release process. Any wording
   that suggests the mainline image can be flashed over LineageOS is wrong.

## Not in scope (yet)

Mobile data, camera, fingerprint, NFC, and 5G are excluded from the first
"usable" milestone on purpose. A mainline bronco that boots, displays, takes
touch input, has WiFi/BT, audio and correct charging is a genuinely new result
for this SoC family; the rest is a driver research programme.

## Next five actions

1. Change `qcom,board-id` to `<0 0>` (matching the stock DTB), then run
   `./mainline/build.sh` end to end for the first time with the bronco DTS.
2. Flash the three images; capture console and pstore; answer the ABL
   question and record the answer in README.md either way.
3. On boot success: prove touch, then wire mdss + start the panel driver for
   the primary SKU.
4. Add a CI target that builds the mainline Image + DTB so these files stop
   rotting.
5. Write the `sm8450` audio machine driver, since it unblocks speaker, mic and
   voice at once and nothing external blocks it.
