#!/usr/bin/env bash
#
# Build the bronco mainline "USB console" initramfs.
#
# Compiles mainline/console/init.c into a freestanding static aarch64 /init with
# the clang that is already pinned in this tree, packs it into a newc cpio
# archive together with the mount points init needs, gzips that archive and
# writes it to $1.
#
# No network, no root, no external packages: the archive is written by python3
# (stdlib only) so no cpio/gen_init_cpio binary is required. Re-running produces
# byte-identical output (mtimes are zero, entries are written in a fixed order).
#
# Usage: mainline/console/build-initramfs.sh [output.cpio.gz]
# Default output: out-mainline/ramdisk-console.cpio.gz
#
# The result is a plain gzip'd newc cpio stream. That is exactly what the
# kernel's initramfs unpacker expects (CONFIG_RD_GZIP=y, CONFIG_BLK_DEV_INITRD=y)
# and it is also what mkbootimg.py copies into a boot image header v4, so it can
# be used with the stock vendor_boot that carries the bronco DTB.

set -euo pipefail

readonly root_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)"
readonly src_dir="$root_dir/mainline/console"
readonly manifest="$root_dir/mainline/sources.env"

# Keep the toolchain pin in one place: sources.env is the manifest the rest of
# the branch uses. It is pure variable assignments, so sourcing it is safe and
# avoids a second copy of the revision.
if [[ -f "$manifest" ]]; then
    # shellcheck disable=SC1090
    source "$manifest"
fi

readonly clang_dir="${ANDROID_CLANG_DIR:-$root_dir/${ANDROID_CLANG_PATH:-tools/android-clang/clang-r596125}}"
readonly clang="$clang_dir/bin/clang"

# Identifies this build in the banner. Fixed on purpose: a timestamp here would
# make every rebuild differ, and the kernel release plus /proc/version already
# identify the kernel in the log.
readonly init_tag="console-init-1"

readonly out_path="${1:-$root_dir/out-mainline/ramdisk-console.cpio.gz}"

(( $# <= 1 )) || {
    printf 'usage: %s [output.cpio.gz]\n' "$(basename -- "$0")" >&2
    exit 2
}

[[ -f "$src_dir/init.c" ]] || {
    printf 'init.c is missing at %s\n' "$src_dir/init.c" >&2
    exit 1
}
[[ -x "$clang" ]] || {
    printf 'pinned clang is missing or not executable: %s\n' "$clang" >&2
    printf 'mainline/build.sh fetches it; this script never touches the network\n' >&2
    exit 1
}
command -v python3 >/dev/null || {
    printf 'python3 is required to write the cpio archive\n' >&2
    exit 1
}

work_dir="$(mktemp -d "${TMPDIR:-/tmp}/bronco-console-init.XXXXXX")"
trap 'rm -rf "$work_dir"' EXIT

# ---------------------------------------------------------------------------
# 1. compile /init
# ---------------------------------------------------------------------------
#
# --target=aarch64-linux-gnu plus -nostdlib/-ffreestanding: no crt0, no libc, no
# dynamic loader. -fno-pie keeps the result ET_EXEC so the kernel's binfmt_elf
# loads it without any relocation processing, and -fno-builtin keeps the string
# loops in init.c as written (init.c still defines memcpy/memset/memmove/memcmp
# because the compiler may emit calls to them).
printf 'Compiling %s with %s\n' "$src_dir/init.c" "$clang"

"$clang" \
    --target=aarch64-linux-gnu \
    -static \
    -nostdlib \
    -ffreestanding \
    -O2 \
    -fno-pie \
    -fno-builtin \
    -fno-stack-protector \
    -fno-asynchronous-unwind-tables \
    -fno-unwind-tables \
    -Wall -Wextra -Wno-unused-parameter \
    -DINIT_TAG="\"$init_tag\"" \
    -Wl,--build-id=none \
    -o "$work_dir/init" \
    "$src_dir/init.c"

[[ -s "$work_dir/init" ]] || {
    printf 'clang produced an empty binary\n' >&2
    exit 1
}

# A wrong target or an accidental libc link must fail here rather than on the
# phone, where there is no way to see the error.
python3 - "$work_dir/init" <<'PY'
import struct
import sys

path = sys.argv[1]
blob = open(path, "rb").read()

if blob[:4] != b"\x7fELF":
    raise SystemExit(f"{path}: not an ELF file")
if blob[4] != 2 or blob[5] != 1:
    raise SystemExit(f"{path}: not a 64-bit little-endian ELF")
etype, emachine = struct.unpack("<HH", blob[16:20])
if emachine != 0xB7:
    raise SystemExit(f"{path}: e_machine={emachine:#x}, expected 0xB7 (AArch64)")
if etype != 2:
    raise SystemExit(f"{path}: e_type={etype}, expected 2 (ET_EXEC, not PIE)")

phoff, = struct.unpack("<Q", blob[32:40])
phentsize, phnum = struct.unpack("<HH", blob[54:58])
kinds = []
for i in range(phnum):
    off = phoff + i * phentsize
    ptype, = struct.unpack("<I", blob[off:off + 4])
    kinds.append(ptype)

if 3 in kinds:
    raise SystemExit(f"{path}: has PT_INTERP, i.e. it needs a dynamic loader")
if 2 in kinds:
    raise SystemExit(f"{path}: has PT_DYNAMIC, i.e. it is not statically linked")

print(f"  ELF ok: ET_EXEC, AArch64, {len(blob)} bytes, "
      f"{len(kinds)} program headers, no PT_INTERP, no PT_DYNAMIC")
PY

# ---------------------------------------------------------------------------
# 2. pack the newc cpio archive and gzip it
# ---------------------------------------------------------------------------
#
# The archive contains /init (0755) and the mount points init creates before it
# mounts anything: /dev, /proc, /sys and /sys/kernel/config. sys/kernel is only
# there because configfs has to be mounted below /sys.
printf 'Packing %s\n' "$out_path"

python3 - "$work_dir/init" "$out_path" <<'PY'
import gzip
import io
import os
import sys

init_path, out_path = sys.argv[1], sys.argv[2]
init_blob = open(init_path, "rb").read()

# name, mode, kind ("dir" or "file"), payload
ENTRIES = [
    ("dev",               0o040755, "dir",  b""),
    ("proc",              0o040755, "dir",  b""),
    ("sys",               0o040755, "dir",  b""),
    ("sys/kernel",        0o040755, "dir",  b""),
    ("sys/kernel/config", 0o040755, "dir",  b""),
    ("init",              0o100755, "file", init_blob),
]


def pad4(n):
    """Bytes needed to pad n up to a multiple of four."""
    return (4 - (n % 4)) % 4


archive = bytearray()
ino = 0

for name, mode, kind, body in ENTRIES:
    ino += 1
    name_bytes = name.encode() + b"\0"
    nlink = 2 if kind == "dir" else 1
    # struct cpio_newc_header: 6-byte ASCII magic plus thirteen 8-digit hex
    # fields, 110 bytes in total.
    header = b"070701" + b"".join(
        b"%08x" % value
        for value in (
            ino,        # ino
            mode,       # mode
            0,          # uid
            0,          # gid
            nlink,      # nlink
            0,          # mtime: fixed so rebuilds are byte-identical
            len(body),  # filesize
            0,          # devmajor
            0,          # devminor
            0,          # rdevmajor
            0,          # rdevminor
            len(name_bytes),  # namesize, includes the trailing NUL
            0,          # check
        )
    )
    assert len(header) == 110, len(header)
    archive += header
    archive += name_bytes
    # The name field is padded so that header + name is four-byte aligned;
    # usr/gen_init_cpio.c uses padlen(name_len + CPIO_HDR_LEN, 4).
    archive += b"\0" * pad4(len(header) + len(name_bytes))
    archive += body
    archive += b"\0" * pad4(len(body))

# Trailer
ino += 1
name_bytes = b"TRAILER!!!\0"
header = b"070701" + b"".join(
    b"%08x" % value
    for value in (ino, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, len(name_bytes), 0)
)
archive += header
archive += name_bytes
archive += b"\0" * pad4(len(header) + len(name_bytes))
# gen_init_cpio pads the whole archive to 512 bytes; harmless for the kernel
# and keeps the layout identical to the in-tree tool.
archive += b"\0" * ((512 - len(archive) % 512) % 512)

buffer = io.BytesIO()
# mtime=0 and no stored file name keep the gzip member deterministic.
with gzip.GzipFile(fileobj=buffer, mode="wb", compresslevel=9, mtime=0) as gz:
    gz.write(bytes(archive))
blob = buffer.getvalue()

directory = os.path.dirname(os.path.abspath(out_path))
os.makedirs(directory, exist_ok=True)
temporary = out_path + ".tmp"
with open(temporary, "wb") as handle:
    handle.write(blob)
os.replace(temporary, out_path)

print(f"  {len(archive)} bytes of cpio, {len(blob)} bytes compressed")
PY

# ---------------------------------------------------------------------------
# 3. read the archive back and check what the kernel will see
# ---------------------------------------------------------------------------
printf 'Verifying %s\n' "$out_path"

python3 - "$out_path" "$work_dir/init" <<'PY'
import gzip
import hashlib
import struct
import sys

out_path, init_path = sys.argv[1], sys.argv[2]
blob = open(out_path, "rb").read()

if blob[:2] != b"\x1f\x8b":
    raise SystemExit(f"{out_path}: not a gzip stream")
if blob[:4] == b"\x28\xb5\x2f\xfd":
    raise SystemExit(f"{out_path}: zstd, not gzip")
if blob[:4] == b"\x02\x21\x4c\x18" or blob[:4] == b"\x04\x22\x4d\x18":
    raise SystemExit(f"{out_path}: lz4 framing, not gzip")

raw = gzip.decompress(blob)  # raises on a truncated or corrupt stream
if len(raw) > 262 and raw[257:262] == b"ustar":
    raise SystemExit(f"{out_path}: contains a ustar tar header")

entries = []
offset = 0
while True:
    if raw[offset:offset + 6] != b"070701":
        raise SystemExit(
            f"{out_path}: no newc magic at offset {offset}: "
            f"{raw[offset:offset + 6]!r}"
        )
    header = raw[offset:offset + 110]
    fields = [int(header[6 + 8 * i: 14 + 8 * i], 16) for i in range(13)]
    (ino, mode, uid, gid, nlink, mtime, size, devmajor, devminor,
     rdevmajor, rdevminor, namesize, check) = fields
    name = raw[offset + 110: offset + 110 + namesize - 1].decode()
    offset += 110 + namesize
    offset += (4 - (offset % 4)) % 4
    body = raw[offset: offset + size]
    offset += size
    offset += (4 - (offset % 4)) % 4
    if name == "TRAILER!!!":
        break
    entries.append((name, mode, nlink, body))

by_name = {name: (mode, body) for name, mode, _nlink, body in entries}

expected_dirs = ["dev", "proc", "sys", "sys/kernel", "sys/kernel/config"]
for directory in expected_dirs:
    if directory not in by_name:
        raise SystemExit(f"{out_path}: missing directory {directory}")
    mode = by_name[directory][0]
    if mode & 0o777 != 0o755 or mode & 0o170000 != 0o040000:
        raise SystemExit(f"{out_path}: {directory} has mode {mode:#o}")

if "init" not in by_name:
    raise SystemExit(f"{out_path}: no /init")
init_mode, init_body = by_name["init"]
if init_mode & 0o170000 != 0o100000:
    raise SystemExit(f"{out_path}: /init is not a regular file ({init_mode:#o})")
if init_mode & 0o777 != 0o755:
    raise SystemExit(f"{out_path}: /init has mode {init_mode & 0o777:#o}, not 755")
if init_body != open(init_path, "rb").read():
    raise SystemExit(f"{out_path}: /init payload differs from the compiled binary")

# Everything after the trailer has to be zero padding.
if any(raw[offset:]):
    raise SystemExit(f"{out_path}: non-zero data after the cpio trailer")

print("  entries:")
for name, mode, nlink, body in entries:
    print(f"    {mode:#08o} {name:<18} {len(body):>6} bytes")
print(f"  /init mode 0755, {len(raw)} bytes uncompressed, "
      f"{len(blob)} bytes gzip")
print(f"  sha256 {hashlib.sha256(blob).hexdigest()}")
PY

printf 'Wrote %s\n' "$out_path"
printf '\nBoot image with this ramdisk (header v4, same geometry as the stock\n'
printf 'boot.img: empty cmdline, os 17.0.0, patch 2026-12):\n\n'
printf '  python3 tools/mkbootimg/mkbootimg.py \\\n'
printf '      --header_version 4 --os_version 17.0.0 --os_patch_level 2026-12 \\\n'
printf '      --kernel out-mainline/arch/arm64/boot/Image \\\n'
printf '      --ramdisk %s \\\n' "$out_path"
printf '      --cmdline "" -o out-mainline/boot-console.img\n'
