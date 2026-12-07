#!/usr/bin/env bash
set -euo pipefail

# Build path for the mainline (upstream Linux 7.x) product.
#
# M0 milestone only: fetch the pinned upstream tree, merge the bronco board
# fragment on top of arm64 defconfig, build Image + dtbs, and repack the stock
# LineageOS boot image with our kernel and a DTB. The DTB is a stand-in
# (MAINLINE_DTB in sources.env) until a bronco DTS exists, so the resulting
# image is a build-pipeline check, not something to flash.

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
    make -C "$linux_dir" O="$out_dir" ARCH=arm64 LLVM=1 LLVM_IAS=1 \
        -j"$jobs" Image dtbs
}

pack_boot_image() {
    local input_boot_img="${INPUT_BOOT_IMG:-$root_dir/inputs/boot.img}"
    local dtb="$out_dir/arch/arm64/boot/dts/$MAINLINE_DTB"
    local kernel_image="$out_dir/arch/arm64/boot/Image"
    local output_boot_img="${OUTPUT_BOOT_IMG:-$out_dir/boot-mainline.img}"
    local work_dir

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
    mainline_work_dir="$work_dir"

    python3 "$root_dir/$MKBOOTIMG_DIRECTORY/unpack_bootimg.py" \
        --boot_img "$input_boot_img" --out "$work_dir/unpacked" \
        --format=mkbootimg -0 > "$work_dir/mkbootimg.args"

    # Keep everything from the stock image (ramdisk, cmdline, bootconfig,
    # header version, pagesize) and swap only the kernel, adding our DTB.
    local -a mkbootimg_args=()
    local arg
    while IFS= read -r -d '' arg; do
        case "$arg" in
            --kernel) IFS= read -r -d '' _ ;;
            *) mkbootimg_args+=("$arg") ;;
        esac
    done < "$work_dir/mkbootimg.args"

    # A header-v3/v4 boot image has no dtb field: mkbootimg only writes --dtb
    # for header v2. bronco is header v4, its stock kernel has no appended DTB
    # and its device tree is selected from the dtbo partition
    # (BOARD_USES_QCOM_MERGE_DTBS_SCRIPT, TARGET_NEEDS_DTBOIMAGE), so a mainline
    # DTB has to be delivered there or in vendor_boot. Do not pretend otherwise.
    local header_version
    header_version="$(tr '\0' '\n' < "$work_dir/mkbootimg.args" |
        grep -A1 '^--header_version$' | tail -1)"

    if (( header_version <= 2 )); then
        python3 "$root_dir/$MKBOOTIMG_DIRECTORY/mkbootimg.py" \
            "${mkbootimg_args[@]}" --kernel "$kernel_image" --dtb "$dtb" \
            --output "$work_dir/boot.img"
    else
        python3 "$root_dir/$MKBOOTIMG_DIRECTORY/mkbootimg.py" \
            "${mkbootimg_args[@]}" --kernel "$kernel_image" \
            --output "$work_dir/boot.img"
        cp "$dtb" "$out_dir/dtb-mainline.dtb"
        printf 'NOTE: header v%d cannot carry a DTB; wrote %s/dtb-mainline.dtb\n' \
            "$header_version" "$out_dir" >&2
        printf 'NOTE: this image boots only where the DTB is supplied separately (dtbo/vendor_boot).\n' >&2
    fi

    local input_size output_size
    input_size="$(stat --format=%s "$input_boot_img")"
    output_size="$(stat --format=%s "$work_dir/boot.img")"
    (( output_size <= input_size )) || {
        printf 'repacked boot image (%s bytes) exceeds the boot partition (%s bytes)\n' \
            "$output_size" "$input_size" >&2
        exit 1
    }

    python3 "$root_dir/$MKBOOTIMG_DIRECTORY/unpack_bootimg.py" \
        --boot_img "$work_dir/boot.img" --out "$work_dir/verified" --format=info
    cmp "$kernel_image" "$work_dir/verified/kernel"
    cmp "$work_dir/unpacked/ramdisk" "$work_dir/verified/ramdisk"

    mkdir -p "$(dirname -- "$output_boot_img")"
    cp "$work_dir/boot.img" "$output_boot_img"
    printf 'Wrote %s (DTB %s)\n' "$output_boot_img" "$MAINLINE_DTB"
}

mainline_work_dir=""
trap '[[ -z "$mainline_work_dir" ]] || rm -rf "$mainline_work_dir"' EXIT

printf 'ThinkPhone mainline bring-up (Linux %s)\n' "$LINUX_BASE_VERSION"
printf 'Linux revision: %s\n' "$LINUX_REVISION"
printf 'Output: %s\n' "$out_dir"

fetch_linux
configure
build
pack_boot_image
