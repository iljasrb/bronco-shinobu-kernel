# Toolchain and kernel tree

Short answer:

- **Clang:** we moved to the newest AOSP prebuilt that builds this kernel
  cleanly, `clang-r614150` (LLVM **23.0.1**, tag `android-17.0.0_r2`). Evidence
  below; the only thing left is a boot test on hardware.
- **Kernel tree:** the vendor product keeps pinning
  `LineageOS/android_kernel_motorola_sm8475` and fetching it (see "Why not
  vendor the tree"). The *upstream* tree lives on the `mainline` branch.

## Clang

AOSP publishes prebuilts on release tags only — `refs/heads/main` of
`platform/prebuilts/clang/host/linux-x86` is stale and stops at
`clang-r547379`, so the pin must be a tag plus a directory name.

| directory | version | where |
|---|---|---|
| `clang-r547379` | 20.0.0 | `android-17.0.0_r1`, `_r2` |
| `clang-r563880c` | 21.0.0 | `android-17.0.0_r1` (dropped in `_r2`) |
| `clang-r584948` | 22.0.0 | `android-17.0.0_r1` — the previous pin |
| `clang-r584948b` | 22.0.1 | `android-17.0.0_r1`, `_r2` |
| `clang-r596125` | 22.0.2 | `android-17.0.0_r1`, `_r2` |
| `clang-r614150` | 23.0.1 | `android-17.0.0_r2` — **current pin** |

`sources.env` now pins `ANDROID_CLANG_REF=android-17.0.0_r2`,
`ANDROID_CLANG_REVISION=f2a51799ed27862d57ebe4e6411f4d6b41f89dd7` (the peeled
tag commit) and `ANDROID_CLANG_DIRECTORY=clang-r614150`.
`./sync-sources.sh --pull-latest clang --pins-only` resolves the tag to exactly
that commit.

### Evidence for the bump

Built the whole kernel twice from scratch, same `.config` inputs, differing
only in the compiler (`out/` = 22.0.0, `out-clang23/` = 23.0.1):

| | 22.0.0 (`r584948`) | 23.0.1 (`r614150`) |
|---|---|---|
| compiler warnings | 0 | **0** |
| errors | 0 | **0** |
| modules built | 317 | **317** |
| `kernel.release` | `5.10.272-android12-0-g184ff4a88320-dirty` | identical |
| `.config` differences | — | only `CONFIG_CC_VERSION_TEXT` / `CONFIG_CLANG_VERSION` / `CONFIG_AS_VERSION` |
| exported symbols | 16572 | 16572 |
| **symbol CRCs, export type, namespace** | — | **identical for all 16572** |
| `arch/arm64/boot/Image` | 41,443,452 B | 41,443,452 B (different content) |
| `vmlinux` | 555,286,928 B | 555,752,808 B (+0.08%) |

`Module.symvers` comparison (script: `awk` on columns symbol, CRC, export,
namespace, sorted) shows **zero** differing lines, so `genksyms` output is
unaffected and the ROM's prebuilt `vendor_dlkm` modules still resolve against
this kernel. ThinLTO + `CFI_CLANG` + `CFI_CLANG_SHADOW` are all still enabled;
no `-Wno-*` workarounds were needed (which is why the upgrade stops here and
not at a trunk toolchain: clang ≥ 20 is where `-Wunused-but-set-variable` and
fortify-string usually start biting on 5.10, and this tree did not need it).

### Residual risk before shipping

The build is ABI-identical, but two things can only be settled on the phone:

1. Boot + full `vendor_dlkm` load (the modules call back into the kernel; a
   mismatch shows up as a symbol error in `dmesg`, not at build time).
2. `CFI_CLANG` type hashes across the kernel↔module boundary. Those are
   compiler-derived and are *not* covered by `Module.symvers`. If the vendor
   modules were built with a different CFI scheme this breaks with clang 22 as
   well — but a compiler major bump is exactly the change most likely to
   surface it, so boot-test before publishing.
3. Sanity: `dmesg | grep -i cfi` should be clean.

Rollback is a three-line revert of `ANDROID_CLANG_REF` / `_REVISION` /
`_DIRECTORY` / `_PATH` in `sources.env` back to `android-17.0.0_r1` +
`29182889399818f97baa65ea238c80e8117981eb` + `clang-r584948`.

Alternatives considered and rejected: `clang-r596125` (22.0.2, same major,
strictly less new than the pin we verified), `clang-r584948b` (22.0.1, same),
ZyCromerZ/WeebX and Neutron-Toolchains builds (trunk toolchains, no
KMI/GKI validation, and this kernel must keep the vendor module ABI), plain
llvm.org releases (no Android patches, no bundled binutils).

### The mainline tree needs LLVM 22, not 23

The pin above applies to the **vendor 5.10 product**. Upstream Linux 7.3
does not build with LLVM 23, so `mainline/sources.env` pins `clang-r596125`
(22.0.2) instead.

Cause: 7.3 enables compiler context analysis by default
(`CONFIG_WARN_CONTEXT_ANALYSIS=y`, `scripts/Makefile.context-analysis`) and
compiles with `-fexperimental-late-parse-attributes` so that annotations like

```c
struct blk_holder_ops {
        void (*mark_dead)(struct block_device *bdev, bool surprise)
                __releases(&bdev->bd_holder_lock);
```

can name a parameter inside a member declaration. LLVM 23 still accepts the
flag but parses those attributes eagerly again, so `bdev` is undeclared at
that point:

```
include/linux/blkdev.h:1664:15: error: use of undeclared identifier 'bdev'
make[4]: *** [.../scripts/Makefile.build:290: block/bdev.o] Error 1
```

Verified by compiling `block/bdev.o` of Linux 7.3.8 with three toolchains:

| clang | result |
|---|---|
| `clang-r584948` (22.0.0) | builds |
| `clang-r596125` (22.0.2) | builds |
| `clang-r614150` (23.0.1) | 4 errors, as above |

So the two products legitimately sit on different LLVM majors until upstream
drops or fixes the late-parse dependency.

### Local build environment gotcha (not a clang issue)

On a host whose OpenSSL has no ENGINE API (Arch, OpenSSL 4.x), a **fresh** out
directory fails at `scripts/extract-cert`:

```
undefined reference to `ENGINE_load_builtin_engines'
```

`scripts/extract-cert.c` only avoids that code path under
`OPENSSL_IS_BORINGSSL`, so build with
`HOSTCFLAGS=-DOPENSSL_IS_BORINGSSL ./build.sh` locally, or build inside the
`flake.nix` dev shell. The CI runners (Ubuntu 24.04, OpenSSL 3.0) are
unaffected. An existing `out/` hides the problem because the host tool is
already built.

## Kernel tree

Today `sources.env` pins `LineageOS/android_kernel_motorola_sm8475` at a full
40-character revision and `sync-sources.sh` fetches that exact commit with
`--depth 1` (plus `--filter=blob:none` for the clang checkout). The pinned
revision is not a moving branch: the tree a build uses is reproducible and
recorded in `out/build-manifest`. Pin updates are manual:
`./sync-sources.sh --pull-latest all --pins-only`, review, build, commit.

### Why not vendor the tree into this repository

- The qcom 5.10 tree is ~1.4 GB of shallow checkout; a full-history clone is
  several GB. Committing it makes every clone of this repository pay for it,
  and GitHub warns above 1 GB per repository (and hard-limits individual
  files).
- It would fork us from the LineageOS tree, so their `lineage-24.0` updates
  (which track the ROM's kernel; the ROM's ramdisk and modules are built for
  it) would have to be merged by hand.
- The pin + manifest already give provenance: `out/build-manifest` records the
  kernel, devicetree, BakaSU, SUSFS, NoMount, AnyKernel3, mkbootimg and clang
  revisions plus every patch hash.

If offline builds ever matter, the cheap option is a local
`--reference`/mirror clone (or a tarball in CI cache) rather than a commit.

### Experimental branch: vendored kernel, KernelSU submodule

The `experimental` branch deliberately departs from the model above for
fast iteration: the kernel source is vendored directly on the branch as an
import series (snapshot at the `sources.env` pin, then one commit per
feature patch — KMI label, BBRv3, ADIOS, DroidSpaces ABI, NTSync, Reflex,
tuning bundles, CVE backports, BORE, unicode fix), and BakaSU is a git
submodule at `KernelSU/` pinned by gitlink. Commits are the single source
of truth for kernel changes on this branch; `patches/` contains only the
generated SUSFS patch (`0001`), which `apply-patches.sh` applies at build
time so the `refresh-susfs.sh` regeneration flow keeps working. Everything
else (devicetrees, NoMount, AnyKernel3, mkbootimg, clang) keeps the
pin/clone flow in `sync-sources.sh`.

Trade-offs accepted on this branch only: clones pay for the ~1.4 GB tree
(compressed in `.git`), and merging `experimental` into `main` would make
that permanent — hence the pin model stays for the release product.
Following a new LineageOS pin means re-importing the snapshot and
cherry-picking the patch-commit series on top, then updating
`KERNEL_REVISION`.

The base can also advance within the same KMI generation by merging
ACK `android12-5.10-lts` into the LineageOS pin (done for 5.10.276:
merge `d5c0b800` into `184ff4a8`, resolve the handful of conflicts
vendor-favoring for QCOM hardware, re-import as a squash, replay the
series). This is safe for boot-only flashing because the vendor ABI
does not move: the `-lts` tip's `abi_gki_aarch64.xml` is CRC-identical
to the pin's, and `same_magic()` in `kernel/module.c` ignores the
vermagic release string for modversions modules. `KERNEL_REVISION`
still names the LineageOS pin; `make-boot-image.sh`'s vendored release
check compares major.minor only, and the KMI gate in
`build-kernel.sh` is the real ABI guard. When the base moves this way,
refresh `arch/arm64/configs/stock_defconfig`'s banner line to the new
sublevel.

### The upstream tree is a separate branch

The mainline (upstream Linux 7.x) product keeps its own tree, pins and build
path — see `mainline/` and `docs/mainline/README.md`. It is not a different
revision of the vendor tree: different kernel, different userspace, different
packaging.
