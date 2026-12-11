# ThinkPhone Shinobu Kernel

Custom kernel 5.10.276 for Motorola ThinkPhone (bronco) on AOSP-based Android 17.

## Features

- **BakaSU root**: gives root access to apps you allow.
- **SUSFS**: hides root traces from apps. Blocks unicode path tricks.
- **NoMount**: hides modules and mounts from apps.
- **BBRv3 + PLB**: controls TCP traffic. Gives fast, smooth downloads and uploads. On by default.
- **fq_codel**: keeps delay low when the network is busy. On by default. CAKE is also available.
- **BORE**: schedules CPU work for fast response. On by default. Write `0` to `/proc/sys/kernel/sched_bore` to turn it off.
- **Reflex**: sets CPU speed from real demand. Saves power at idle. Off by default.
- **ADIOS**: schedules disk work. Keeps apps fast while data is written in the background. Off by default.
- **CVE fixes**: patches known security holes in binder, pipe, exec, and drivers.
- **NTSync**: gives Windows games fast lock calls (Wine/Winlator).
- **DroidSpaces**: runs Linux containers. Gives PID, IPC, and user namespaces, shared memory, macvlan, and IP sets.
- **TTL/HL**: lets you change IP time-to-live values.
- **IP sets**: matches large IP lists for firewall and VPN apps.
- **CIFS and NFS**: connects to network file shares.
- **SquashFS and OverlayFS**: mounts compressed images and overlay file systems.
- **Tuning fixes**: improves F2FS storage, wake-up time, and background work.
- **Stock config**: `/proc/config.gz` shows the stock config, not this build.
- **KMI gate**: check at build time. Vendor modules keep working after flashing.

## Install

Download the `.img` file and the `-anykernel3.zip` file
from [Releases](https://github.com/iljasrb/bronco-shinobu-kernel/releases).

Verify the files first:

```sh
sha256sum shinobu-kernel-*.img
sha256sum shinobu-kernel-*-anykernel3.zip
```

Compare each hash with the hashes at the end of the release note.

### Install with AnyKernel3

1. Open the BakaSU kernel flash screen. Or open recovery and select install. Or type `adb sideload shinobu-kernel-*-anykernel3.zip`.
2. The ZIP replaces only the kernel. It keeps the ramdisk, cmdline, and DTB.

After an OTA update, flash the kernel again: open BakaSU, select the inactive slot, reboot. An OTA removes this kernel.

### Install with fastboot

You need an unlocked bootloader.

```sh
adb reboot bootloader
fastboot flash boot shinobu-kernel-<version>.img
fastboot reboot
```

### Root and NoMount

Install the [BakaSU manager](https://bakasu.org/guide/install).
Install the NoMount [metamodule](https://github.com/maxsteeel/nomount/releases).
Use only one mounting metamodule.

Check root access: `adb shell 'su -c id'`. The output must contain `uid=0(root)` and `u:r:ksu:s0`.

### Rollback

Flash a stock boot image that matches your build:

```sh
fastboot getvar current-slot
fastboot flash boot_<slot> <stock-boot.img>
fastboot reboot
```

## Build

```sh
git clone --recurse-submodules https://github.com/iljasrb/bronco-shinobu-kernel.git
cd bronco-shinobu-kernel
./sync-sources.sh --reset
./build.sh
```

On hosts with OpenSSL 4, run `HOSTCFLAGS=-DOPENSSL_IS_BORINGSSL ./build.sh` instead.

Output files go to `out/`: `shinobu-kernel-<version>.img` and `shinobu-kernel-<version>-anykernel3.zip`.
