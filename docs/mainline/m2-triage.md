# M2 triage, offline

Everything below was established without flashing anything and without building
a kernel: by reading the built artifacts in `out-mainline/`, the vendor DTS in
`kernel-devicetrees/qcom/`, the driver sources in `linux-mainline/`, and — the
useful part — the device tree that is *actually running* on the phone, via
`/proc/device-tree` on slot `_b` (directory listings are readable without root;
property reads are not).

Checked 2026-12-17, after four failed boot attempts on slot `_a`.

## Ruled out

| Hypothesis | Evidence it is not the problem |
|---|---|
| The kernel Image is malformed | header is a real arm64 Image: magic `ARMd` at 0x38, `text_offset` 0, `image_size` 0x2a90000 for a 43,796,992 B file |
| The boot header is wrong | v4, kernel 43,796,992 B, ramdisk is our initramfs byte for byte, `cmp`-verified at build time |
| The kernel cannot unpack the initramfs | `RD_GZIP`, `RD_LZ4`, `RD_ZSTD`, `RD_XZ`, `BLK_DEV_INITRD` all `=y` |
| The gadget stack is modular and therefore absent in an initramfs boot | `USB`, `USB_GADGET`, `USB_DWC3`, `USB_DWC3_QCOM`, `PHY_SNPS_EUSB2`, `PHY_NXP_PTN3222`, `USB_CONFIGFS`, `USB_CONFIGFS_ACM` are all `=y` |
| `dr_mode = "otg"` leaves dwc3 waiting for an ID pin | `dwc3_get_dr_mode()` forces `USB_DR_MODE_PERIPHERAL` when there is no extcon and no `usb-role-switch` property — our DTB has neither, so the controller acts as a device |
| The eUSB2 PHY cannot probe | `phy-snps-eusb2.c` needs match data for `qcom,sm8550-snps-eusb2-phy`, a `ref` clock, `vdd`+`vdda12` supplies and an *optional* repeater; the DTB supplies all four |
| The PTN3222 wiring is wrong | ours matches upstream (`glymur`, `x1-*`): redriver on I2C with `#phy-cells`, reset GPIO, `vdd1v8`/`vdd3v3`, and `phys = <&ptn3222…>` on the eUSB2 PHY |
| Reserved memory clobbers TZ/hyp regions | compared address by address against the vendor DTB: identical coverage; the only difference is `xbl_ramdump`, which ours splits into two adjacent `no-map` nodes |
| The repack loses boot metadata | `vendor_boot` bootconfig (`androidboot.hardware=qcom`, `usbconfigcontroller=a600000.dwc3`, …) and the vendor command line are byte-identical to the stock input |

So: if the kernel had run, a USB ACM device should have enumerated. It did not,
in any of the four attempts. That points at the handover, not at our drivers.

## Found and fixed offline

`/memory`. Upstream `sm8450.dtsi` carries the placeholder as

```
memory@a0000000 { device_type = "memory"; reg = <0x0 0xa0000000 0x0 0x0>; };
```

while both the vendor DTS (`kernel-devicetrees/qcom/`) and the tree running on
the phone have a bare `/memory` at zero:

```
memory { device_type = "memory"; reg = <0x00 0x00 0x00 0x00>; };
```

The size is zero in all three cases — the bootloader is supposed to fill it in.
But it has to find the node it knows about, and the path differs. The board DTS
now deletes the upstream placeholder and declares a bare `/memory` with a zero
`reg`, matching the vendor tree and the live device tree. This is the one
concrete defect found in this pass; whether it is *the* defect is untested.

## Still open, in the order worth testing

1. **ABL never hands over.** Nothing we can see from Linux distinguishes this
   from an early kernel death. Cheapest discriminator: run the same flashes
   with a payload whose kernel is known to boot on this device — which needs
   the stock `boot.img` for the installed build.
2. **The kernel dies before USB comes up.** In that case the console ramdisk
   cannot help by design: it only speaks after `dwc3` enumerates. `pstore`/
   `ramoops` is configured but unreadable without root, and there is no
   accessible UART.
3. **The bootloader patched `/memory` but nothing else** — the fix above is the
   first thing to re-test, and it is cheap: only `vendor_boot` changes.

## Test matrix for the next session

Each row is a `mainline/m2-test.sh` variant; the harness records timings and
bootloader state, and `--serial` is mandatory when a second phone is attached.

| variant | boot | vendor_boot | what a pass means |
|---|---|---|---|
| `console-mem` | mainline Image + console initramfs | ours, DTB with `/memory` | kernel runs and USB works → M2 is answered, from the log |
| `console-control` | same | stock input untouched | distinguishes "our DTB" from "our kernel" if `console-mem` fails and this one runs |
| `console-bootonly` | same, `--force` boot only | whatever is on the slot | isolates a bad `vendor_boot` write from a bad kernel |

If `console-mem` and `console-control` both fail identically *and* a known-good
kernel also fails on this payload, the conclusion is that the payload shape is
wrong for Motorola ABL — which is the point at which `uniLoader` stops being a
fallback and becomes the plan.
