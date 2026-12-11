#!/usr/bin/env bash
set -euo pipefail

readonly root_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
readonly source_manifest="$root_dir/sources.env"

[[ -f "$source_manifest" ]] || {
    printf 'source manifest is missing at %s\n' "$source_manifest" >&2
    exit 1
}
# shellcheck disable=SC1091
source "$source_manifest"

readonly out_dir="$(realpath "${OUT_DIR:-$root_dir/out}")"
readonly boot_tool_dir="$root_dir/$MKBOOTIMG_DIRECTORY"
readonly input_boot_img="${INPUT_BOOT_IMG:-$root_dir/inputs/boot.img}"
readonly kernel_image="${KERNEL_IMAGE:-$out_dir/arch/arm64/boot/Image}"
readonly kernel_release_file="${KERNEL_RELEASE_FILE:-$out_dir/include/config/kernel.release}"
readonly output_boot_img="${OUTPUT_BOOT_IMG:-$out_dir/boot-custom.img}"

mkdir -p "$out_dir"
readonly work_dir="$(mktemp -d "$out_dir/boot-package.XXXXXX")"

cleanup() {
    rm -rf "$work_dir"
}
trap cleanup EXIT

[[ -f "$input_boot_img" ]] || {
    printf 'boot image is missing at %s\n' "$input_boot_img" >&2
    exit 1
}
[[ -f "$kernel_image" ]] || {
    printf 'kernel image is missing at %s\n' "$kernel_image" >&2
    exit 1
}
[[ -f "$kernel_release_file" ]] || {
    printf 'kernel release is missing at %s; run build-kernel.sh first\n' "$kernel_release_file" >&2
    exit 1
}

python3 "$boot_tool_dir/unpack_bootimg.py" \
    --boot_img "$input_boot_img" \
    --out "$work_dir/unpacked" \
    --format=mkbootimg \
    -0 > "$work_dir/mkbootimg.args"

input_kernel_release="$(
    python3 - "$work_dir/unpacked/kernel" <<'PY'
from pathlib import Path
import gzip
import re
import sys

kernel = Path(sys.argv[1]).read_bytes()
if kernel.startswith(b"\x1f\x8b"):
    kernel = gzip.decompress(kernel)
match = re.search(rb"Linux version ([0-9][^ ]*) \(", kernel)
if match is None:
    raise SystemExit("could not extract the kernel release from the input boot image")
print(match.group(1).decode("ascii"))
PY
)"
readonly input_kernel_release
readonly kernel_release="$(<"$kernel_release_file")"

# The input boot image carries LineageOS's kernel release, while this kernel's
# config advertises its actual KMI. The label may therefore differ, but the
# version and git revision must agree: the ramdisk, cmdline and DTB come from
# the input image and belong to the kernel built here. When kernel/ is
# vendored in this repo (experimental), its git suffix derives from this
# repo's HEAD instead of the LineageOS pin, so only the version prefix is
# comparable there; the standalone-clone layout keeps the strict check.
# Vendored also permits the stable sublevel to advance past the stock boot
# image (ACK -lts merges: 5.10.272 stock vs 5.10.276 built): same
# major.minor + android KMI generation is the comparable invariant, and
# the KMI CRC gate in build-kernel.sh is the real ABI guard (vendor
# modules' vermagic release string is ignored when CRCs are present).
normalized_release() {
    local release="${1%-dirty}"
    if [[ -e "$root_dir/$KERNEL_DIRECTORY/.git" ]]; then
        printf '%s\n' "$release" | sed -E 's/-android[0-9]+-/-android-/'
    else
        # Vendored: git suffixes are incomparable across repos; compare
        # only major.minor, requiring an android KMI label.
        if [[ "$release" == *-android* ]]; then
            local version="${release%%-*}"
            printf '%s-android\n' "${version%.*}"
        else
            printf '%s\n' "$release"
        fi
    fi
}
[[ "$(normalized_release "$kernel_release")" == "$(normalized_release "$input_kernel_release")" ]] || {
    printf 'input boot image kernel release is %s; built kernel release is %s\n' \
        "$input_kernel_release" "$kernel_release" >&2
    exit 1
}

mkbootimg_args=()
while IFS= read -r -d '' arg; do
    if [[ "$arg" == --kernel ]]; then
        IFS= read -r -d '' _
    elif [[ "$arg" == --cmdline ]]; then
        IFS= read -r -d '' value
        mkbootimg_args+=(--cmdline "${value}${BOOT_CMDLINE_EXTRA:+ $BOOT_CMDLINE_EXTRA}")
    else
        mkbootimg_args+=("$arg")
    fi
done < "$work_dir/mkbootimg.args"

python3 "$boot_tool_dir/mkbootimg.py" \
    "${mkbootimg_args[@]}" \
    --kernel "$kernel_image" \
    --output "$work_dir/boot.img"

readonly input_size="$(stat --format=%s "$input_boot_img")"
readonly output_size="$(stat --format=%s "$work_dir/boot.img")"
(( output_size <= input_size )) || {
    printf 'repacked boot image (%s bytes) exceeds the input partition image (%s bytes)\n' \
        "$output_size" "$input_size" >&2
    exit 1
}

python3 "$boot_tool_dir/unpack_bootimg.py" \
    --boot_img "$work_dir/boot.img" \
    --out "$work_dir/verified" \
    --format=info
cmp "$kernel_image" "$work_dir/verified/kernel"
cmp "$work_dir/unpacked/ramdisk" "$work_dir/verified/ramdisk"

mkdir -p "$(dirname -- "$output_boot_img")"
cp "$work_dir/boot.img" "$output_boot_img"
