# Droidian bronco and sm8450-mainline: mainline or not, reusable or not

Checked 2026-12-14 against the live trees (shallow clones in scratch space,
GitHub/GitLab/kernel.org), not from READMEs alone. Companion to
[r8q-reference.md](r8q-reference.md) and [README.md](README.md).

## Verdict

- **The Droidian bronco kernel is not mainline.** It is a downstream
  Android 5.10 kernel with Debian packaging. By its own metadata it calls
  itself `VARIANT = android`, as opposed to `mainline`.
- **It is a working product today** — an official Droidian port with most
  phone features working — but on Halium/Debian userspace, not AOSP.
- **A working mainline bronco is not a download-and-flash step.** M0
  (compile + repack) is already done on this branch, and an M1 bronco DTS
  now exists locally (not upstream). The remaining blockers: no panel
  driver, the untested ABL/DTBO question, and no upstream IPA/CAMSS. What
  changed is that the nearest
  cape-family mainline board (Nothing Phone 2) now gives us a concrete
  `sm8475.dtsi` + board skeleton to port from, instead of starting the
  SoC layer from `sm8450.dtsi` alone.

## Droidian evidence

`github.com/droidian-devices/linux-android-lenovo-bronco`, branch
`droidian`, HEAD `aff9c14` (2026-12-02):

| Check | Result |
|---|---|
| Fork parent | `MotorolaMobilityLLC/kernel-msm` |
| `Makefile` | `VERSION = 5, PATCHLEVEL = 10, SUBLEVEL = 257` |
| `debian/kernel-info.mk` | `VARIANT = android` — "Use 'android' for Android kernels (\"downstream\") or 'mainline' for upstream kernels" |
| `debian/kernel-info.mk` | `KERNEL_BASE_VERSION = 5.10.257`, `KERNEL_DEFCONFIG = bronco_defconfig`, header v4 bootimage |
| Recent history | merges of `android12-5.10-keystone-qcom-release.257` and `msm-5.10/kernel.lnx.5.10.r1-rel`, "gpu: msm: import stock driver from Motorola kernel" |
| Tree shape | `techpack/` (vendor camera/display/audio), `build.config.msm.waipio`, `modules.list.msm.waipio`, `Android.bp` — none of which exist in upstream |
| Bronco files in-tree | only `arch/arm64/configs/bronco_defconfig` and `techpack/camera/config/bronco{,_factory}.mk`; **no bronco DTS** — the DTBs come from the separate downstream `kernel-devicetrees` tree, which this repository already has locally |

So the Droidian kernel is our existing vendor product's cousin (same
5.10 waipio/cape base), adapted to run a Debian rootfs via Halium. It
cannot be dropped onto a mainline AOSP userspace, and its `techpack`
drivers cannot be ported to 7.x wholesale.

`devices.droidian.org/#/devices/bronco` (data embedded in the site JS):
category `official`; working — camera (photo/video), speaker/mic,
sensors (not fingerprint), WiFi/BT/hotspot, cellular calls/data/SMS/VoLTE
(not MMS), GPS, Waydroid, encryption, DP-out; install is manual
(`flash_all.sh`: boot/dtbo/vbmeta/userdata), tested against official
Motorola Android 14 firmware. That is the feature state of the
*downstream* stack; it says nothing about mainline readiness beyond
"the hardware can all be driven by *some* kernel".

What Droidian does give this branch:

1. Confirmation that header-v4 + dtbo delivery works through Motorola's
   ABL for a non-stock kernel image (their bootimage package ships
   `dtbo.img` separately) — relevant to M2, though not proof for a
   *mainline* DT (ABL merge behaviour is still the open question).
2. Nothing new for M1: its DTS source is the same
   `kernel-devicetrees/qcom/cape-bronco-*` overlays already in this
   checkout (see the panel notes below).

## r8q re-checked (still the right AOSP template, still not our boot path)

- `android_device_samsung_r8q` branch `lineage-24.0` is alive
  (`d50ed86`); its `BoardConfig.mk` still builds a header-v4 image from
  `kernel/mainline/sm8250` with the shared `device/mainline/qcom-common`
  includes. The M4 userspace plan in README.md stands.
- Its kernel fork has moved since r8q-reference.md was written: branch
  `vanadium/mainline` is now **7.4-rc7** (was 7.4-rc5), matching torvalds
  master. rc7 is also current upstream (checked kernel.org Makefile).

## sm8450-mainline: the actually useful new reference

`github.com/sm8450-mainline/linux`, branch `next-new` (default), base
**6.13-rc3** (stale base, head is a fixup train for Nothing Phone 2).
It contains what upstream still lacks:

- `arch/arm64/boot/dts/qcom/sm8475.dtsi` — 138 lines: includes
  `sm8450.dtsi`, deletes/redefines the USB HS PHY (`qcom,sm8475-snps-eusb2-phy`)
  and UFS PHY (`qcom,sm8475-qmp-ufs-phy`), overrides camcc/dispcc/gcc/gpu
  compatibles to `qcom,sm8475-*`, adds the GPU OPP table.
- `sm8475-nothing-pong.dts` — 1019 lines, a complete cape phone board:
  `simple-framebuffer` at `0xb8000000` (43 MB — the same splash region
  bronco's downstream DTS reserves), PMICs (pm8350/b/c, pm8450, pmk8350,
  pmr735a), `qcom,sm8475-pmic-glink`, Goodix touch, WCN6855 BT/WiFi.
- `sm8475-xiaomi-diting.dts`, plus `waipio-uefi` (2024, old) and a
  postmarketOS `pmaports` fork.
- Drivers that exist **only in this fork**: `panel-visionox-nt37705`,
  `panel-tianma-nt37705` (Nothing Phone 2's panel).

Upstream torvalds master (7.4-rc7) still has **no** `sm8475.dtsi`
(kernel.org plain-file check returns 404), and neither does our pinned
7.3.8. But the 7.3.8 *drivers* are already sm8475-aware where it matters
(clock controllers carry `qcom,sm8475-camcc` etc. inside the sm8450
drivers), so porting the 138-line `sm8475.dtsi` forward is a
compatibility check per node, not new driver work.

## Bronco hardware specifics found in the downstream DTS

From `kernel-devicetrees/qcom/` (already local):

- Boards: `cape-moto-bronco-base.dts` (+`cape-v2-`), overlays for
  charger, touchscreen, fingerprint, haptics, sensors, thermal;
  display in `qcom/display/display/cape-sde-display-bronco-*.dtsi`.
- Touch: `goodix,gt9916P` on **SPI4** at 1 MHz (reset tlmm 20 active low,
  IRQ tlmm 21 edge-falling; avdd/vddio = L11C 3.0 V / L2C 1.8 V). Upstream
  7.3.8 already has the Goodix Berlin driver with `gt9916` data — bronco
  needs the `P` compatible accepted in both the SPI and I2C match tables
  (patch `0001` in `mainline/patches/`) and
  `CONFIG_TOUCHSCREEN_GOODIX_BERLIN_SPI=y` (now in `mainline/bronco.config`;
  the I2C variant is not used on this board). Small, not zero.
- Panel: two 1080x2400 DSC 144 Hz parts across SKUs —
  **Tianma NT37703** and **CSOT VTDR6115** (plus NT37701), presented
  downstream as generic `qcom,dsi-display` with init sequences in
  `dsi-panel-mot-*.dtsi`. No upstream driver for either part; the
  fork's `nt37705` driver is a different chip. M3 needs a new panel
  driver built from those downstream sequences.
- Charger: downstream `qti_glink_charger`/`mmi_charger` nodes. Upstream
  `qcom,pmic-glink` (in our fragment) covers USB-C/PD; the battery
  charger/fuel-gauge path on cape still has to be mapped in M1/M3.
- Boot contract unchanged from README.md: header v4, base DTB inside
  `vendor_boot.img` (stock overlays live in the 24 MB `dtbo` partition; M2
  clears `dtbo` so they are not applied to the mainline tree), splash
  framebuffer at `0xb8000000`.

## So: can we build a working one easily now?

Three different meanings of "build", three different answers:

1. **Compile it** — already done (M0): `mainline/build.sh` produces a
   7.3.8 Image + header-v4 repack. Re-running it is the easy part.
2. **Boot it on bronco (M1+M2)** — the next real step, now smaller, and
   the DTS/config/packaging half is written: `mainline/dts/sm8475.dtsi`
   ported from sm8450-mainline (each compatible verified against 7.3.8
   drivers), `mainline/dts/sm8475-motorola-bronco.dts` modelled on
   `sm8475-nothing-pong.dts` + downstream `cape-moto-bronco-base.dts`
   (reserved memory, splash simplefb, UFS, USB-C), the SPI touch config,
   and DTB delivery via `vendor_boot` with an emptied `dtbo`. What remains
   is the first build of that DTB/kernel and answering the ABL question
   on hardware — with a real silent-hang risk that only hardware resolves.
3. **Daily-usable phone (M3–M5)** — no shortcut found in either
   reference: new panel driver(s), charger mapping, then the AOSP
   mainline userspace (r8q template + `soc/sm8475`), with mobile data
   (no upstream IPA) and camera (no upstream CAMSS VFE) still out of
   scope. Droidian's working calls/camera do not transfer: they ride
   downstream drivers + Halium.

## Concrete next steps (in order)

1. M1 (written, pending build): `mainline/dts/sm8475.dtsi` (ported) +
   `mainline/dts/sm8475-motorola-bronco.dts` skeleton (copied into the
   pinned tree by `build.sh`), `qcom,msm-id`/`board-id` from the
   downstream base DTS, simplefb console;
   `CONFIG_TOUCHSCREEN_GOODIX_BERLIN_SPI=y` in `mainline/bronco.config`,
   plus patches 0001 (gt9916P) and 0002 (SM8475 pinctrl).
2. M2: build the bronco DTB/kernel, package the DTB into `vendor_boot.img`
   and write the empty 24 MB `dtbo.img`, flash boot+vendor_boot+dtbo,
   capture pstore/console. Silent hang ⇒ uniLoader fallback decision.
3. M3 only after M2 boots: panel driver from downstream
   `dsi-panel-mot-tianma-nt37703-*/csot-vtdr6115-*` sequences;
   charger/fuel-gauge mapping; suspend investigation.
