# ThinkPhone Shinobu Kernel

This kernel is a custom Linux 5.10 kernel.
Use it only on the Motorola ThinkPhone (`bronco`).

## Features

| Feature | Function | State |
|---|---|---|
| BakaSU root | Gives root access to permitted apps. | Built in |
| SUSFS v2.4.0 | Hides root traces from apps. | Built in |
| NoMount | Lets you hide mounts from apps. | Built in |
| BBRv3 + PLB | Controls TCP congestion. BBRv1 stays available. | Default on |
| `fq_codel` qdisc | Paces BBR traffic. | Default on |
| BORE scheduler | Schedules tasks for low latency. Write `0` to `/proc/sys/kernel/sched_bore` to stop BORE. | Default on |
| Reflex governor | Sets CPU frequency from measured demand. | Opt-in |
| ADIOS scheduler | Schedules I/O for low latency under load. | Opt-in |
| CVE backports | Fixes use-after-free defects in binder, pipe, exec, and HID. | Built in |
| Unicode fix | Stops unicode spelling tricks against SUSFS path hiding. | Built in |
| TTL/HL target | Lets you change IP TTL and hop limit values. | Built in |
| NTSync | Gives Wine and Winlator fast NT sync primitives. | Built in |
| DroidSpaces support | Lets you run Linux containers. You get PID, IPC, and user namespaces, SysV IPC, POSIX mqueue, macvlan, and IP sets. | Built in |
| CIFS client | Lets you access SMB shares. | Built in |
| NFS client | Lets you access NFS shares. | Built in |
| SquashFS | Lets you mount SquashFS images. | Built in |
| OverlayFS options | Turns on index, metacopy, and redirect-dir features. | Built in |
| Tuning fixes | Improves F2FS, wakeup timing, the idle-CPU scan, and page zeroing. | Built in |
| KMI gate | The build stops if symbol CRCs change. Vendor modules keep working. | Build only |

## Exclusions

The kernel does not include MPTCP.
MPTCP changes `struct tcp_sock`.
The change breaks vendor modules.

The kernel does not include `CFS_BANDWIDTH` or `CGROUP_PIDS`.
These options resize core structures.
The size change breaks vendor modules.

## Compatibility

Use the exact LineageOS build if possible.
An exact match is not mandatory.
The installer shows a warning for a mismatch.
The installer continues after the warning.

## Download

Download the `.img` file, the `-anykernel3.zip` file, and the `.sha` files
from [Releases](https://github.com/iljasrb/bronco-shinobu-kernel/releases).
Read `INFO.md` for the validated build.
Read `INFO.md` for the file hashes.

Verify the files before you flash them:

```sh
sha256sum -c shinobu-kernel-*.img.sha
sha256sum -c shinobu-kernel-*-anykernel3.zip.sha
```

## Install with AnyKernel3

Do this procedure:

1. Open the BakaSU kernel flash screen.
2. Or, open recovery and select install or apply update.
3. Or, type `adb sideload shinobu-kernel-*-anykernel3.zip`.

The ZIP replaces only the kernel.
The ZIP keeps the ramdisk, the cmdline, and the DTB.

After an OTA update, do this procedure:

1. Open BakaSU.
2. Select the inactive slot.
3. Reboot the device.

An OTA update removes this kernel.
You must flash the kernel again after each OTA update.

Do not use the BakaSU LKM workflow "Install to inactive slot (After OTA)".
This kernel already contains BakaSU.

The kernel reports `android12-5.10`.
The report matches the module ABI of this kernel.
Managers that know the KMI select the correct module.
The ZIP needs no LKM or KMI selection.

## Install with fastboot

You must have an unlocked bootloader.

Do this procedure:

```sh
adb reboot bootloader
fastboot flash boot shinobu-kernel-<version>.img
fastboot reboot
```

## Rollback

Do this procedure:

```sh
fastboot getvar current-slot
fastboot flash boot_<slot> <stock-boot.img>
fastboot reboot
```

Use a stock boot image.
The stock boot image must match your LineageOS build.

## Root and NoMount

Install the [BakaSU manager](https://bakasu.org/guide/install).
Install the NoMount [metamodule](https://github.com/maxsteeel/nomount/releases).
Use only one mounting metamodule.

Check root access:

```sh
adb shell 'su -c id'
```

The output must contain `uid=0(root)` and `u:r:ksu:s0`.
