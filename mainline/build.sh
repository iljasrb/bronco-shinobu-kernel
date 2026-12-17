#!/usr/bin/env bash
set -euo pipefail

# Build path for the mainline (upstream Linux 7.x) product.
#
# M1/M2: fetch the pinned upstream tree, apply the small bronco driver
# patches, install the bronco DTS, build the kernel and only the bronco DTB,
# then repack the stock boot and vendor_boot images. The stock dtbo payload is
# replaced by a valid empty image so Motorola ABL cannot apply its overlays to
# the mainline tree.

readonly root_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
readonly manifest="$root_dir/mainline/sources.env"

(($# == 0)) || {
    printf '%s\n' 'Usage: mainline/build.sh' >&2
    exit 2
}

[[ -f "$manifest" ]] || {
    printf 'mainline source manifest is missing at %s\n' "$manifest" >&2
    exit 1
}
# shellcheck disable=SC1090
source "$manifest"

readonly linux_dir="$root_dir/$LINUX_DIRECTORY"
readonly out_dir="$(realpath -m "${OUT_DIR:-$root_dir/out-mainline}")"
readonly clang_dir="${ANDROID_CLANG_DIR:-$root_dir/$ANDROID_CLANG_PATH}"
readonly jobs="${JOBS:-$(nproc)}"
readonly fragment="$root_dir/mainline/bronco.config"
readonly patch_dir="$root_dir/mainline/patches"
readonly dts_dir="$root_dir/mainline/dts"

# The vendor product's sync-sources.sh fetches the clang pinned in
# sources.env; this branch pins a different one, so fetch it on demand.
ensure_clang() {
    [[ -z "${ANDROID_CLANG_DIR:-}" ]] || return 0
    [[ -x "$clang_dir/bin/clang" ]] && return 0

    local repository_dir="$root_dir/tools/android-clang"
    [[ "$ANDROID_CLANG_REVISION" =~ ^[0-9a-f]{40}$ ]] || {
        printf 'ANDROID_CLANG_REVISION is not pinned in %s\n' "$manifest" >&2
        exit 1
    }
    if [[ ! -d "$repository_dir/.git" ]]; then
        mkdir -p "$repository_dir"
        git init -q "$repository_dir"
        git -C "$repository_dir" remote add origin "$ANDROID_CLANG_REPOSITORY"
    fi
    printf 'Fetching %s %s\n' "$ANDROID_CLANG_DIRECTORY" "$ANDROID_CLANG_REVISION"
    git -C "$repository_dir" fetch --filter=blob:none --depth 1 origin \
        "$ANDROID_CLANG_REVISION"
    git -C "$repository_dir" sparse-checkout set "$ANDROID_CLANG_DIRECTORY"
    git -C "$repository_dir" checkout --detach FETCH_HEAD
}

ensure_clang

[[ -x "$clang_dir/bin/clang" ]] || {
    printf 'clang is missing at %s/bin/clang\n' "$clang_dir" >&2
    exit 1
}
export PATH="$clang_dir/bin:$PATH"
export KBUILD_BUILD_USER=shinobu KBUILD_BUILD_HOST=mainline KBUILD_BUILD_VERSION=1

fetch_linux() {
    [[ "$LINUX_REVISION" =~ ^[0-9a-f]{40}$ ]] || {
        printf 'LINUX_REVISION is not pinned in %s\n' "$manifest" >&2
        exit 1
    }
    if [[ ! -d "$linux_dir/.git" ]]; then
        mkdir -p "$linux_dir"
        git init -q "$linux_dir"
        git -C "$linux_dir" remote add origin "$LINUX_REPOSITORY"
    fi
    if [[ "$(git -C "$linux_dir" rev-parse HEAD 2>/dev/null || true)" == "$LINUX_REVISION" ]]; then
        printf 'Linux tree already at %s\n' "$LINUX_REVISION"
        return
    fi
    printf 'Fetching %s %s\n' "$LINUX_REF" "$LINUX_REVISION"
    git -C "$linux_dir" fetch --filter=blob:none --depth 1 origin "$LINUX_REVISION"
    [[ "$(git -C "$linux_dir" rev-parse FETCH_HEAD)" == "$LINUX_REVISION" ]] || {
        printf 'fetched revision does not match the pin for %s\n' "$LINUX_DIRECTORY" >&2
        exit 1
    }
    git -C "$linux_dir" checkout --detach FETCH_HEAD
}

prepare_linux() {
    local patch dts

    # linux-mainline is a disposable checkout of the pinned tag. Patches and
    # the copied DTS leave tracked and untracked changes behind, so make every
    # run start from exactly the pin before applying them again.
    printf 'Resetting %s to %s\n' "$LINUX_DIRECTORY" "$LINUX_REVISION"
    git -C "$linux_dir" reset --hard --quiet "$LINUX_REVISION"
    git -C "$linux_dir" clean -fdq

    [[ -d "$patch_dir" ]] || {
        printf 'patch directory is missing at %s\n' "$patch_dir" >&2
        exit 1
    }
    for patch in "$patch_dir"/*.patch; do
        [[ -f "$patch" ]] || continue
        printf 'Applying %s\n' "$(basename "$patch")"
        git -C "$linux_dir" apply --check "$patch"
        git -C "$linux_dir" apply "$patch"
    done

    [[ -d "$dts_dir" ]] || {
        printf 'DTS directory is missing at %s\n' "$dts_dir" >&2
        exit 1
    }
    for dts in "$dts_dir"/*.dts "$dts_dir"/*.dtsi; do
        [[ -f "$dts" ]] || continue
        install -m 0644 "$dts" "$linux_dir/arch/arm64/boot/dts/qcom/"
    done
}

configure() {
    mkdir -p "$out_dir"
    rm -f "$out_dir/.config"
    make -C "$linux_dir" O="$out_dir" ARCH=arm64 LLVM=1 defconfig >/dev/null
    KCONFIG_CONFIG="$out_dir/.config" "$linux_dir/scripts/kconfig/merge_config.sh" \
        -m -y "$out_dir/.config" "$fragment" >/dev/null
    make -C "$linux_dir" O="$out_dir" ARCH=arm64 LLVM=1 olddefconfig >/dev/null

    [[ "$(grep -c '^CONFIG_ARCH_QCOM=y' "$out_dir/.config" || true)" == 1 ]] || {
        printf 'CONFIG_ARCH_QCOM is missing after the merge\n' >&2
        exit 1
    }
}

build() {
    # qcom/sm8475-motorola-bronco.dtb is not in the qcom Makefile; the
    # top-level %.dtb rule builds it from the copied source regardless.
    #
    # DTC_FLAGS=-@ makes dtc emit __symbols__. Motorola's ABL looks up the
    # qcom_tzlog and arch_timer labels there before it applies a dtbo; without
    # the section it fails straight back to the bootloader menu.
    make -C "$linux_dir" O="$out_dir" ARCH=arm64 LLVM=1 LLVM_IAS=1 \
        -j"$jobs" DTC_FLAGS="-@" Image "$MAINLINE_DTB"
}

check_image_size() {
    local what="$1" input="$2" output="$3"

    [[ -f "$input" ]] || {
        printf 'stock %s image is missing at %s\n' "$what" "$input" >&2
        exit 1
    }
    [[ -f "$output" ]] || {
        printf 'repacked %s image is missing at %s\n' "$what" "$output" >&2
        exit 1
    }
    (( $(stat --format=%s "$output") <= $(stat --format=%s "$input") )) || {
        printf 'repacked %s image (%s bytes) exceeds the stock image (%s bytes)\n' \
            "$what" "$(stat --format=%s "$output")" "$(stat --format=%s "$input")" >&2
        exit 1
    }
}

pack_boot_image() {
    local input_boot_img="${INPUT_BOOT_IMG:-$root_dir/inputs/boot.img}"
    local dtb="$out_dir/arch/arm64/boot/dts/$MAINLINE_DTB"
    local kernel_image="$out_dir/arch/arm64/boot/Image"
    local output_boot_img="${OUTPUT_BOOT_IMG:-$out_dir/boot-mainline.img}"
    # MAINLINE_RAMDISK replaces the stock ramdisk with a self-contained one,
    # which is how a boot gets a console when no matching Android system
    # exists to run (see mainline/console/).
    local ramdisk="${MAINLINE_RAMDISK:-}"
    local work_dir

    [[ -z "$ramdisk" ]] || [[ -f "$ramdisk" ]] || {
        printf 'MAINLINE_RAMDISK does not exist: %s\n' "$ramdisk" >&2
        exit 1
    }
    [[ -f "$input_boot_img" ]] || {
        printf 'stock boot image is missing at %s\n' "$input_boot_img" >&2
        exit 1
    }
    [[ -f "$dtb" ]] || {
        printf 'DTB is missing at %s (MAINLINE_DTB=%s)\n' "$dtb" "$MAINLINE_DTB" >&2
        exit 1
    }
    [[ -f "$kernel_image" ]] || {
        printf 'kernel image is missing at %s\n' "$kernel_image" >&2
        exit 1
    }

    work_dir="$(mktemp -d "$out_dir/boot-package.XXXXXX")"
    work_dirs+=("$work_dir")

    python3 "$root_dir/$MKBOOTIMG_DIRECTORY/unpack_bootimg.py" \
        --boot_img "$input_boot_img" --out "$work_dir/unpacked" \
        --format=mkbootimg -0 > "$work_dir/mkbootimg.args"

    # Keep everything from the stock image (ramdisk, cmdline, bootconfig,
    # header version, pagesize) and swap only the kernel — plus the ramdisk
    # when MAINLINE_RAMDISK asked for a replacement.
    local -a mkbootimg_args=()
    local arg expected_ramdisk
    while IFS= read -r -d '' arg; do
        case "$arg" in
            --kernel) IFS= read -r -d '' _ ;;
            --ramdisk) [[ -n "$ramdisk" ]] && IFS= read -r -d '' _ \
                || mkbootimg_args+=("$arg") ;;
            *) mkbootimg_args+=("$arg") ;;
        esac
    done < "$work_dir/mkbootimg.args"
    expected_ramdisk="$work_dir/unpacked/ramdisk"

    # A header-v3/v4 boot image has no dtb field. bronco receives its DTB
    # through vendor_boot below; keep a copy next to the image for inspection.
    if [[ -n "$ramdisk" ]]; then
        expected_ramdisk="$ramdisk"
    fi

    python3 "$root_dir/$MKBOOTIMG_DIRECTORY/mkbootimg.py" \
        "${mkbootimg_args[@]}" --kernel "$kernel_image" \
        --ramdisk "$expected_ramdisk" \
        --output "$work_dir/boot.img"

    check_image_size boot "$input_boot_img" "$work_dir/boot.img"

    python3 "$root_dir/$MKBOOTIMG_DIRECTORY/unpack_bootimg.py" \
        --boot_img "$work_dir/boot.img" --out "$work_dir/verified" --format=info
    cmp "$kernel_image" "$work_dir/verified/kernel"
    cmp "$expected_ramdisk" "$work_dir/verified/ramdisk"

    mkdir -p "$(dirname -- "$output_boot_img")"
    cp "$work_dir/boot.img" "$output_boot_img"
    cp "$dtb" "$out_dir/dtb-mainline.dtb"
    printf 'Wrote %s (kernel only, DTB is in vendor_boot)\n' "$output_boot_img"
}

pack_vendor_boot_image() {
    local input_vendor_boot_img="${INPUT_VENDOR_BOOT_IMG:-$root_dir/inputs/vendor_boot.img}"
    local dtb="$out_dir/arch/arm64/boot/dts/$MAINLINE_DTB"
    local output_vendor_boot_img="${OUTPUT_VENDOR_BOOT_IMG:-$out_dir/vendor_boot-mainline.img}"
    local work_dir file name

    [[ -f "$input_vendor_boot_img" ]] || {
        printf 'stock vendor_boot image is missing at %s\n' "$input_vendor_boot_img" >&2
        printf 'download %s (sha256 %s) or set INPUT_VENDOR_BOOT_IMG\n' \
            "${VENDOR_BOOT_IMAGE_URL:-unknown}" "${VENDOR_BOOT_IMAGE_SHA256:-unknown}" >&2
        exit 1
    }
    [[ -f "$dtb" ]] || {
        printf 'DTB is missing at %s (MAINLINE_DTB=%s)\n' "$dtb" "$MAINLINE_DTB" >&2
        exit 1
    }

    work_dir="$(mktemp -d "$out_dir/vendor-boot-package.XXXXXX")"
    work_dirs+=("$work_dir")

    python3 "$root_dir/$MKBOOTIMG_DIRECTORY/unpack_bootimg.py" \
        --boot_img "$input_vendor_boot_img" --out "$work_dir/unpacked" \
        --format=mkbootimg -0 > "$work_dir/mkbootimg.args"

    # Keep the stock vendor ramdisk, command line, bootconfig and header
    # geometry. Replace only the base DTB blob.
    local -a mkbootimg_args=()
    local arg
    while IFS= read -r -d '' arg; do
        case "$arg" in
            --dtb) IFS= read -r -d '' _ ;;
            *) mkbootimg_args+=("$arg") ;;
        esac
    done < "$work_dir/mkbootimg.args"

    python3 "$root_dir/$MKBOOTIMG_DIRECTORY/mkbootimg.py" \
        "${mkbootimg_args[@]}" --dtb "$dtb" \
        --vendor_boot "$work_dir/vendor_boot.img"

    check_image_size vendor_boot "$input_vendor_boot_img" "$work_dir/vendor_boot.img"

    python3 "$root_dir/$MKBOOTIMG_DIRECTORY/unpack_bootimg.py" \
        --boot_img "$work_dir/vendor_boot.img" --out "$work_dir/verified" --format=info
    cmp "$dtb" "$work_dir/verified/dtb"
    cmp "$work_dir/unpacked/bootconfig" "$work_dir/verified/bootconfig"
    for file in "$work_dir/unpacked"/vendor_ramdisk*; do
        [[ -f "$file" ]] || continue
        name="$(basename "$file")"
        cmp "$file" "$work_dir/verified/$name"
    done

    mkdir -p "$(dirname -- "$output_vendor_boot_img")"
    cp "$work_dir/vendor_boot.img" "$output_vendor_boot_img"
    printf 'Wrote %s (DTB %s)\n' "$output_vendor_boot_img" "$MAINLINE_DTB"
}

write_empty_dtbo() {
    local output_dtbo="${OUTPUT_DTBO_IMG:-$out_dir/dtbo-mainline.img}"
    local image_size="${DTBO_IMAGE_SIZE:-25165824}"

    [[ "$image_size" =~ ^[0-9]+$ ]] && (( image_size >= 4096 )) || {
        printf 'DTBO_IMAGE_SIZE is invalid in %s\n' "$manifest" >&2
        exit 1
    }

    mkdir -p "$(dirname -- "$output_dtbo")"
    OUTPUT_DTBO="$output_dtbo" DTBO_IMAGE_SIZE="$image_size" python3 - <<'PY'
import os
import struct

path = os.environ["OUTPUT_DTBO"]
size = int(os.environ["DTBO_IMAGE_SIZE"])

# Android dtbo header: magic, total_size, header_size, dt_entry_size,
# dt_entry_count, dt_entries_offset, page_size, version.
header = struct.pack(
    ">8I",
    0xD7B7AB1E,
    32,
    32,
    32,
    0,
    32,
    4096,
    0,
)

with open(path, "wb") as image:
    image.write(header)
    image.truncate(size)

with open(path, "rb") as image:
    if image.read(len(header)) != header:
        raise SystemExit("dtbo header verification failed")
PY

    printf 'Wrote %s (valid dtbo image, no overlays)\n' "$output_dtbo"
}

work_dirs=()
trap 'for dir in "${work_dirs[@]}"; do rm -rf "$dir"; done' EXIT

printf 'ThinkPhone mainline bring-up (Linux %s)\n' "$LINUX_BASE_VERSION"
printf 'Linux revision: %s\n' "$LINUX_REVISION"
printf 'Output: %s\n' "$out_dir"

fetch_linux
prepare_linux
configure
build
pack_boot_image
pack_vendor_boot_image
write_empty_dtbo
