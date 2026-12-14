# Mainline Linux on bronco (SM8475)

Status: research + plan. Nothing here is a working product yet.

"Mainline" in this document means the upstream kernel from
`git.kernel.org/pub/scm/linux/kernel/git/torvalds/linux.git` (stable line
**v7.3.x**, development line **v7.4-rc7** as of this writing) — not the
Android Common Kernel, and not the vendor 5.10 tree this repository ships
today.

## Why this cannot be a drop-in replacement

The kernel built by `./build.sh` today is dropped into the LineageOS
`boot.img` and runs the **stock vendor userspace**: `vendor_dlkm` modules,
Qualcomm HALs, the OEM display/audio/camera stacks. Those only speak the
5.10 vendor driver ABI.

A mainline kernel therefore needs its *own* userspace: a `device/mainline/*`
based AOSP build (Mesa/freedreno, `hardware/mainline/qcom`, upstream
`linux-firmware`, `drm_hwcomposer`, `mm-radio` through ModemManager). That is
a second product built from a second tree, which is why the mainline work
lives on the `mainline` branch of this repository and not in `./build.sh`.

## Verified upstream state (checked, not assumed)

| Thing | State |
|---|---|
| `arch/arm64/boot/dts/qcom/sm8475*` | does not exist upstream |
| Any `sm8450-*motorola*` / cape board DTS | does not exist upstream |
| `sm8450.dtsi`, `sm8450-qrd`, `sm8450-hdk`, `sm8450-samsung-r0q`, Sony `nagara` | exist |
| Core SM8450 support (clk, pinctrl, interconnect, rpmh, UFS+ICE, USB, DPU/DSI, DP, GPU a7xx, WLAN, remoteproc, SoundWire) | in since ~5.17–6.13 |
| SM8475 (`cape`) support | folded into the SM8450 drivers; no `sm8475.dtsi` |
| IPA (mobile data / rmnet) for SM8450 | not upstream |
| CAMSS VFE/IFE for SM8450 | not upstream (CCI only, no camera) |
| `sound/soc/qcom` machine driver for SM8450 | not upstream (sm8250 card exists) |

So: bronco has **no upstream device tree at all**, and two subsystems
(mobile data, camera) have no upstream driver. Everything else is a
board-description exercise against drivers that already exist.

## bronco's boot contract (from the LineageOS device tree)

`device/motorola/sm8475-common/BoardConfigCommon.mk` fixes what the
bootloader accepts:

- `BOARD_BOOT_HEADER_VERSION := 4` (bootconfig instead of plain cmdline)
- `BOARD_INCLUDE_DTB_IN_BOOTIMG := true` + `BOARD_USES_QCOM_MERGE_DTBS_SCRIPT := true`
- `TARGET_NEEDS_DTBOIMAGE := true`, dtbo partition 24 MB
- `BOARD_USES_GENERIC_KERNEL_IMAGE := true`, `BOARD_KERNEL_IMAGE_NAME := Image`
- bootconfig keys `androidboot.hardware=qcom`, `androidboot.usbcontroller=a600000.dwc3`
- vendor 5.10 modules are loaded from `vendor_dlkm` by `modules.load`

Consequences for a mainline image:

1. The image must stay header v4 and keep the stock ramdisk/cmdline/bootconfig
   (this repository already knows how to repack one, see `scripts/make-boot-image.sh`).
2. The DTB must be selectable by the bootloader: Motorola ABL picks a DTB by
   `qcom,msm-id` / `qcom,board-id`, so a mainline DTS built for bronco must
   carry those properties.
3. **Where the DTB can live.** A header-v3/v4 boot image has no `dtb` field —
   `mkbootimg.py` writes `--dtb` only for header v2. Checked the stock bronco
   `boot.img`: its kernel carries **no appended DTB** (no FDT magic anywhere in
   the decompressed image), and upstream arm64 has no appended-DTB support at
   all. So a mainline DTB has to be delivered through the **dtbo partition**
   (24 MB, `BOARD_USES_QCOM_MERGE_DTBS_SCRIPT`) or **vendor_boot**, which also
   means a `mkdtboimg` style tool is needed — it is not part of the pinned
   `system/tools/mkbootimg` checkout.
4. **Unknown and decisive**: whether Motorola's ABL merges its own DTBO
   fragments on top of the selected DTB (Samsung SM8450 does, which is why
   those ports need `uniLoader`). This is the first thing to test on hardware.

## Milestones

M0 — Tree builds. **Done.** `./mainline/build.sh` fetches pinned Linux 7.3.8,
merges `mainline/bronco.config` on top of arm64 `defconfig`, builds with the
pinned clang and repacks the stock boot image:

| | |
|---|---|
| kernel | `7.3.8-bronco-mainline-g5c9866169944` |
| `arch/arm64/boot/Image` | 43,653,632 B |
| DTBs built | 409 |
| boot image | 46,510,080 B, header v4, stock ramdisk preserved byte for byte |
| compiler | `clang-r596125` (LLVM 22.0.2) — LLVM 23 cannot build upstream 7.3, see `docs/toolchain.md` |

The DTB is a stand-in (`qcom/sm8450-qrd.dtb`): it is written next to the image
as `out-mainline/dtb-mainline.dtb` and *not* packed into the boot image,
because a header-v4 image has no field for it (see above).

M1 — DTS skeleton. Write `sm8475.dtsi` (sm8450 base + cape deltas) and
`sm8475-motorola-bronco.dts` from the downstream `moto-waipio-bronco` DTS in
`kernel-devicetrees/qcom/cape-bronco-*.dts*`, with `qcom,msm-id`/`board-id`,
`simplefb`, UFS, USB gadget. Goal: enumerate as much as possible.

M2 — Go/no-go on hardware. Flash a header-v4 `boot.img` with the mainline
Image plus the DTB delivered through `dtbo` (see the boot contract above),
built with `simplefb` console. Success = kernel messages on screen and
USB/adb up. Failure (silent hang) = ABL is clobbering the DT → port
`uniLoader` (SM8450 target already exists) so the DT never leaves our control.

M3 — Core drivers. Display (DPU/DSI + panel driver, see r8q's panel work),
Adreno 730, touch controller, USB-C/charger, WiFi/BT (WCN6855), suspend.

M4 — Android userspace. Fork `device/mainline/qcom-common` adding
`soc/sm8475/`, `device/mainline/common`, `hardware/mainline/qcom`,
`external/linux-firmware-mainline`, Mesa + `drm_hwcomposer-upstream`,
`mm-radio`/ModemManager for telephony.

M5 — The hard parts. Mobile data (needs IPA; nothing upstream) and camera
(needs CAMSS VFE; nothing upstream). Treat both as out of scope until someone
writes the drivers; a mainline bronco without mobile data is the realistic
first result, exactly like the SM8450 ports that exist today.

## Root on mainline

BakaSU is a KernelSU fork built against the 5.10 vendor tree, and SUSFS +
NoMount patches target vendor kernels. On mainline the realistic setup is
upstream KernelSU (LSM or inline call-site hooks — the r8q fork carries
KernelSU 3.3.1 with inline hooks); expect no SUSFS/NoMount at first.

## Reference implementations

- `vanadium-oss/sm8250/samsung/r8q/Mainline/AOSP/android_device_samsung_r8q`
  — device tree, `lineage-24.0`. Anatomy in [r8q-reference.md](r8q-reference.md).
- `gitlab.com/vanadium-oss/sm8250/mainline/linux` — their kernel fork, base
  **Linux 7.4-rc7** with ~40 patches (branch `vanadium/mainline`; was
  `lineage-24.0/7.4-rc5/r8q` when first documented here).
- `github.com/droidian-devices/linux-android-lenovo-bronco` + the Droidian
  device page — official bronco port, but on a **downstream 5.10** kernel,
  not mainline; anatomy and reuse limits in
  [droidian-reference.md](droidian-reference.md), which also covers
  `sm8450-mainline/linux` (`sm8475.dtsi`, Nothing Phone 2 board) as the
  closest cape-family mainline skeleton to port from.
- `github.com/me-cafebabe-aosp-mainline/{android_device_mainline_common,
  android_device_mainline_qcom-common,android_kernel_mainline_configs}`
  (mirrored under `github.com/LineageOS/`), docs in `docs/KERNELS.md`,
  `BOOTLOADERS.md`, `ADDING_A_SOC.md`, `MODEM_STACK.md`.
- `github.com/sm8450-mainline/linux` (`next-new`) and `galaxy-s22` ports —
  the closest SoC family that actually boots Android userspace.
- `github.com/Pinniped-OS/packages` issue #61 — planned `sm8475.dtsi` +
  Motorola `zeekr` (razr+, same cape family) work. No bronco work exists.
- `github.com/ivoszbg/uniLoader` — secondary loader with an SM8450 target,
  the fallback if ABL fights the DT.
- `github.com/theimpulson/android_kernel_motorola_sm8475` — downstream
  reference for the board wiring to translate into a mainline DTS.

## Open questions

1. Does Motorola ABL hand a mainline DT to the kernel untouched? (M2)
2. Which cape/waipio deltas does SM8475 need beyond `sm8450.dtsi`? Reference:
   downstream `cape-atp`, `cape-cdp`, `cape-mtp` DTS in this repo's
   `kernel-devicetrees`.
3. Suspend on SM8450-class boards is unproven upstream (`TARGET_SUPPORTS_SUSPEND := false`
   on r8q for that reason). Budget for it.
