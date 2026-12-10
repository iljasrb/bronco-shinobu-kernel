# ThinkPhone Shinobu Kernel

Custom Linux 5.10 kernel for the Motorola ThinkPhone (`bronco`) on LineageOS
24.0 (Android 17), with BakaSU, SUSFS v2.4.0 and NoMount.

Features beyond stock (vendored kernel commits on this branch, built in):

- **Networking:** BBRv3 + PLB as the default TCP congestion control (BBRv1
  stays selectable via `sysctl net.ipv4.tcp_congestion_control`), and
  `fq_codel` as the default qdisc for BBR pacing.
- **Storage/CPU:** the ADIOS I/O scheduler (opt-in per device via
  `/sys/block/<dev>/queue/scheduler`; `mq-deadline` remains the default), the
  Reflex cpufreq governor (opt-in; `schedutil` remains the default), and the
  BORE scheduler (active by default; write `0` to
  `/proc/sys/kernel/sched_bore` to fall back to stock CFS at runtime),
  plus small upstream F2FS/scheduler/alarmtimer fixes.
- **Security:** critical CVE backports for 5.10 (binder/pipe/exec/HID use-
  after-free fixes; others already present in this tree), the SUSFS unicode
  bypass fix, and the TTL/HL netfilter target. The build fails if exported
  symbol CRCs drift from the GKI ABI (`scripts/kmi_check.py`).
- **Wine:** NTSync driver built in for Winlator/Wine.
- **Filesystem extras:** CIFS, NFS and SquashFS clients and OverlayFS
  index/metacopy/redirect-dir built in. (MPTCP is deliberately excluded: it
  changes `struct tcp_sock` and breaks the vendor module ABI.)
- **Containers:** DroidSpaces support — PID/IPC/user namespaces, SysV IPC,
  POSIX mqueue, tmpfs xattr/ACLs, macvlan and IP sets, enabled through
  `ANDROID_KABI` padding patches so the `android12-5.10` module ABI is
  unchanged. (`CFS_BANDWIDTH`/`CGROUP_PIDS` stay off deliberately: they would
  resize core structs and break the ROM's prebuilt vendor modules.)

## Compatibility

An exact LineageOS version/build match is recommended but not necessary. The
installer warns and continues on a mismatch. Use only on `bronco`.

## Download

Download the latest `.img`, `-anykernel3.zip` and `.sha` files from
[Releases](https://github.com/iljasrb/bronco-shinobu-kernel/releases). Check
`INFO.md` for the validated build and hashes. Verify before flashing:

```sh
sha256sum -c shinobu-kernel-*.img.sha
sha256sum -c shinobu-kernel-*-anykernel3.zip.sha
```

## Install with AnyKernel3

The ZIP can be installed from BakaSU's kernel flash screen or from recovery
(install/apply update, or `adb sideload shinobu-kernel-*-anykernel3.zip`).

It replaces only the kernel and preserves the ramdisk, cmdline and DTB. After
an OTA, select the inactive slot in BakaSU before rebooting. The kernel does not
survive an OTA by itself. Do not use BakaSU's LKM "Install to inactive slot
(After OTA)" flow; this kernel already contains BakaSU.

The kernel advertises **android12-5.10**, matching its actual module ABI, so
KMI-aware managers choose the matching module. The AnyKernel3 ZIP replaces only
the kernel and needs no LKM/KMI selection.

## Install with fastboot

Requires an unlocked bootloader.

```sh
adb reboot bootloader
fastboot flash boot shinobu-kernel-<version>.img
fastboot reboot
```

## Rollback

```sh
fastboot getvar current-slot
fastboot flash boot_<slot> <stock-boot.img>
fastboot reboot
```

Use a stock boot image known to work on the current LineageOS build.

## Root and NoMount

Install the [BakaSU manager](https://bakasu.org/guide/install). For NoMount,
install its [metamodule](https://github.com/maxsteeel/nomount/releases) and use
only one mounting metamodule. Check root with:

```sh
adb shell 'su -c id'
```

It must contain `uid=0(root)` and `u:r:ksu:s0`.
