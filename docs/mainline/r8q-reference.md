# The r8q mainline stack, annotated

Reference: `gitlab.com/vanadium-oss/sm8250/samsung/r8q/Mainline/AOSP/android_device_samsung_r8q`
(`lineage-24.0`, public, cloned and read for this note) plus its kernel fork
`gitlab.com/vanadium-oss/sm8250/mainline/linux`.

Device: Galaxy S20 FE 5G (`r8q`), SM8250, Android 17 / LineageOS 24.0
userspace, upstream kernel. The only publicly documented case of a Samsung
Qualcomm phone running a *current* upstream kernel under a LineageOS build.

## Repository anatomy

```
android_device_samsung_r8q/
├── BoardConfig.mk          # kernel source/config/fragments, boot args, dtb, partitions
├── device.mk               # HAL selection, firmware packages, module load lists
├── lineage.dependencies    # device/mainline/qcom-common, kernel/mainline/configs, ...
├── configs/kernel/         # r8q.config (board Kconfig) + fixups.config (AOSP-required)
├── configs/modprobe/       # modules.load.{basic,drm,touchscreen,normal}, blocklist
├── build/core/             # ESP image definition (boots from the cache partition)
├── patches/{device,hardware,external,packages}/<mirrored repo path>/*.patch
├── misc/                   # grub.cfg, fastboot-info.txt, releasetools.py
└── vendorsetup.sh          # applies patches/<repo>/../*.patch to the AOSP tree
```

## What is worth copying (and it is not the boot method)

**1. Kernel wiring instead of hand-rolled tooling.**

```make
TARGET_KERNEL_SOURCE := kernel/mainline/sm8250
TARGET_KERNEL_CONFIG := defconfig
TARGET_KERNEL_CONFIG_EXT := \
    device/samsung/r8q/configs/kernel/r8q.config \
    kernel/mainline/configs/fragments/android-base-pre/{common,arm64}.config \
    kernel/configs/b/android-6.12/android-base.config \
    kernel/mainline/configs/fragments/... \
    device/samsung/r8q/configs/kernel/fixups.config
```

One board fragment + the shared AOSP/mainline fragments, merged by the normal
LineageOS `kernel.mk` path. No bespoke configure script. For us this maps onto
splitting today's inline `make ... scripts/config --enable ...` list in
`scripts/build-kernel.sh` into a checked-in fragment file, which is the same
idea with less shell.

**2. Board config lives in files that a reviewer can diff** —
`configs/kernel/r8q.config` is grouped and commented by subsystem (SoC core,
UFS, USB gadget, pstore, display, touch, charging, WiFi, modem, Bluetooth).
Our 60 lines of `scripts/config` flags would read much better that way.

**3. Module load lists as data, not in `device.mk`** —
`configs/modprobe/modules.load.{basic,drm,touchscreen}` +
`TARGET_AUTO_COLLECT_KERNEL_MODULE_DEPS := true`.

**4. Patches addressed by destination repository.** `vendorsetup.sh` walks
`patches/<repo-relative-path>/*.patch` and applies each to
`$ANDROID_BUILD_TOP/<repo>` with `git am`, skipping already-applied and
conflicting ones with a warning. It is the multi-repository version of our
`scripts/apply-patches.sh` and the pattern to reuse for the AOSP-mainline side
(e.g. the `mm-radio` module patch for `device/mainline/common`).

**5. `PRODUCT_OTA_ENFORCE_VINTF_KERNEL_REQUIREMENTS := false`** — required
once the kernel is not the vendor kernel. Also
`TARGET_SUPPORTS_SUSPEND := false` (no suspend on this class of board, so
userspace is told the truth instead of fighting it).

## Boot chain: why it does not transfer

r8q boots **UEFI → GRUB → Android images**:

```
U-Boot 2026.10 (vanadium-oss) → GRUB (misc/grub.cfg)
  devicetree /dtb/qcom/sm8250-samsung-r8q.dtb
  linux (boot)/kernel $android_boot_img_cmdline ...
  initrd (boot)/ramdisk.img ... (vendor_boot)/bootconfig.bin
```

The DTB comes from an ESP on the cache partition, not from the boot image, so
the bootloader never chooses or merges a DT. That is only possible because
Samsung's unlocked ABL boots UEFI payloads and because U-Boot has an SM8250
port. Motorola's ABL gives us neither, and U-Boot has no cape/waipio target.
For bronco the DT must therefore travel inside a header-v4 boot image (or
inside `uniLoader`), and ABL's DTBO merging becomes the risk factor.

## Kernel fork: what 40 patches on top of 7.4-rc5 actually contains

Base `fe6ff8d5d6 "Linux 7.4-rc5"`, then (condensed from the real history):

| Area | Patches |
|---|---|
| Display | Samsung `s6e3fc3` panel driver (AMS646YD01, EA8079B 120 Hz, EA8076A), `drm/simpledrm` DSI connector, `dispcc-sm8250` stop parking the MDP clock, `drm/msm/dsi` no link-clock reprogram per command |
| GPU | `drm/msm/adreno` load zap shader through a dynamic DMA region, `a6xx` `zap_secvid`/`no_ppt` params |
| Touch | FTS5CU56A hookup, zinitix ZT7650 support |
| USB/charging | MAX77705 Type-C/MUIC driver, `usb: gadget: configfs` uevent |
| I2C | `i2c-qcom-geni` `r8q_force_fifo` + DMA FSM reset on address NACK |
| Modem | SDX55M over PCIe MHI: UCI client driver, EFS channels, firmware load retry on ENOENT, MSI-X disable, DTS PCIe2 link + AP2MDM GPIOs |
| Camera | IMX616 + S5K3L6 sensor drivers, CAMSS subdev registration when bound |
| DT | reserved-memory TZ/XPU layout, serial0 alias, QCA6390 BT, `sm8250-samsung-r8q` updates |
| Android glue | memfd-ashmem shim (+ shmem ioctl), KernelSU 3.3.1 with inline call-site hooks |
| Root | KernelSU only — **no SUSFS, no NoMount** (they target vendor trees) |

Two lessons for bronco: expect the same shape of work (panel + touch +
PMIC/charger + modem + camera, in that order of usefulness), and expect root
to degrade to plain KernelSU on a mainline kernel.

## Config fragments they rely on

`configs/kernel/fixups.config` is the part that is easy to get wrong from
scratch and is worth copying nearly verbatim:

- `CONFIG_GENDWARFKSYMS=y`, `# CONFIG_DEBUG_INFO_BTF is not set` (no BTF
  toolchain dependency)
- `CONFIG_RUST=y` + `CONFIG_ANDROID_BINDER_IPC_RUST=y` + binder devices string
- `CONFIG_MEMFD_ASHMEM_SHIM=y`
- Android base bits missing from arm64 `defconfig`: `IFB`, `NET_ACT_MIRRED`,
  `BLK_DEV_LOOP_MIN_COUNT=64`, `CMA_SYSFS`, empty
  `STATIC_USERMODEHELPER_PATH`
- `LRU_GEN=y/enabled`, DMA-BUF heap decision, no `FW_LOADER_USER_HELPER`
- ftrace/kprobe/uprobe/BPF events on (Android tooling expects them)
