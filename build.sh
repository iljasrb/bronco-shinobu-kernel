#!/usr/bin/env bash
set -euo pipefail

readonly root_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
readonly source_manifest="$root_dir/sources.env"
readonly script_dir="$root_dir/scripts"
(($# == 0)) || {
    printf '%s\n' 'Usage: ./build.sh' >&2
    exit 2
}

[[ -f "$source_manifest" ]] || {
    printf 'source manifest is missing at %s\n' "$source_manifest" >&2
    exit 1
}
# shellcheck disable=SC1091
source "$source_manifest"

readonly out_dir="${OUT_DIR:-$root_dir/out}"

printf '%s\n' 'ThinkPhone Shinobu Kernel'
printf 'Project version: %s\n' "$PROJECT_VERSION"
printf 'Kernel revision: %s\n' "$KERNEL_REVISION"
printf 'Boot image: %s\n' "${INPUT_BOOT_IMG:-$root_dir/inputs/boot.img}"
printf 'Output image: %s\n' "${OUTPUT_BOOT_IMG:-$out_dir/boot-custom.img}"
printf 'Output AnyKernel3: %s\n' \
    "${OUTPUT_ANYKERNEL3_ZIP:-$out_dir/shinobu-kernel-${PROJECT_VERSION}-anykernel3.zip}"

"$script_dir/integrate-bakasu.sh"
"$script_dir/apply-patches.sh"
"$script_dir/integrate-nomount.sh"

"$script_dir/fetch-boot-image.sh"
"$script_dir/build-kernel.sh"
"$script_dir/make-boot-image.sh"

readonly output_boot_img="${OUTPUT_BOOT_IMG:-$out_dir/boot-custom.img}"
readonly input_boot_img="${INPUT_BOOT_IMG:-$root_dir/inputs/boot.img}"
readonly release_name="shinobu-kernel-${PROJECT_VERSION}"
readonly release_img="$out_dir/$release_name.img"
readonly release_zip="${OUTPUT_ANYKERNEL3_ZIP:-$out_dir/$release_name-anykernel3.zip}"

OUTPUT_ANYKERNEL3_ZIP="$release_zip" "$script_dir/make-anykernel3.sh"

readonly manifest_path="$out_dir/build-manifest"
{
    printf 'project_version=%s\n' "$PROJECT_VERSION"
    printf 'project_revision=%s\n' "$(git -C "$root_dir" rev-parse HEAD)"
    printf 'project_dirty=%s\n' "$(test -z "$(git -C "$root_dir" status --porcelain)" && echo false || echo true)"
    printf 'built_at=%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    printf 'kernel_revision=%s\n' "$(git -C "$root_dir/$KERNEL_DIRECTORY" rev-parse HEAD)"
    printf 'devicetree_revision=%s\n' \
        "$(git -C "$root_dir/$DEVICE_TREE_DIRECTORY" rev-parse HEAD)"
    printf 'bakasu_revision=%s\n' \
        "$(git -C "$root_dir/$BAKASU_DIRECTORY" rev-parse HEAD)"
    printf 'susfs_revision=%s\n' "$SUSFS_REVISION"
    printf 'nomount_revision=%s\n' \
        "$(git -C "$root_dir/$NOMOUNT_DIRECTORY" rev-parse HEAD)"
    printf 'anykernel3_revision=%s\n' \
        "$(git -C "$root_dir/$ANYKERNEL3_DIRECTORY" rev-parse HEAD)"
    printf 'mkbootimg_revision=%s\n' \
        "$(git -C "$root_dir/$MKBOOTIMG_DIRECTORY" rev-parse HEAD)"
    printf 'clang_ref=%s\n' "$ANDROID_CLANG_REF"
    printf 'clang_revision=%s\n' \
        "$(git -C "$root_dir/tools/android-clang" rev-parse HEAD)"
    printf 'input_boot_sha256=%s\n' \
        "$(sha256sum "$input_boot_img" | cut -d' ' -f1)"
    printf 'output_boot_sha256=%s\n' \
        "$(sha256sum "$output_boot_img" | cut -d' ' -f1)"
    printf 'anykernel3_sha256=%s\n' \
        "$(sha256sum "$release_zip" | cut -d' ' -f1)"
    printf 'config_sha256=%s\n' "$(sha256sum "$out_dir/.config" | cut -d' ' -f1)"
    printf '%s\n' '[patches]'
    (cd "$root_dir/patches" && sha256sum -- *.patch) 2>/dev/null || true
} > "$manifest_path"
printf 'Recorded build manifest at %s\n' "$manifest_path"

readonly kernel_release="$(<"$out_dir/include/config/kernel.release")"
readonly bakasu_describe="$(git -C "$root_dir/$BAKASU_DIRECTORY" describe --tags --always 2>/dev/null || true)"
readonly susfs_version="$(sed -n 's/^#define SUSFS_VERSION "\(.*\)"/\1/p' "$root_dir/$KERNEL_DIRECTORY/include/linux/susfs.h" 2>/dev/null | head -1)"
readonly nomount_version="$(sed -n 's/^version=//p' "$root_dir/$NOMOUNT_DIRECTORY/module/module.prop" 2>/dev/null | head -1)"
readonly adios_version="$(sed -n 's/^#define ADIOS_VERSION "\(.*\)"/\1/p' "$root_dir/$KERNEL_DIRECTORY/block/adios.c" 2>/dev/null | head -1)"
readonly reflex_version="$(sed -n 's/^#define CPUFREQ_REFLEX_VERSION[[:space:]]*"\([^"]*\)".*/\1/p' "$root_dir/$KERNEL_DIRECTORY/kernel/sched/cpufreq_reflex.c" 2>/dev/null | head -1)"
readonly bbr_version="$(sed -n 's/^#define BBR_VERSION[[:space:]]*\([0-9]\).*/v\1/p' "$root_dir/$KERNEL_DIRECTORY/net/ipv4/tcp_bbr3.c" 2>/dev/null | head -1)"
# BORE has no version macro in-tree; keep this in sync with the vendored import.

cp "$output_boot_img" "$release_img"

readonly img_sha256="$(sha256sum "$release_img" | cut -d" " -f1)"
readonly zip_sha256="$(sha256sum "$release_zip" | cut -d" " -f1)"

{
    printf 'Kernel %s for Motorola ThinkPhone (bronco) on AOSP-based Android 17.\n\n' "${kernel_release%%-*}"
    printf '## Versions\n\n'
    printf -- '- Kernel: %s\n' "${kernel_release%%-*}"
    printf -- '- BakaSU: %s\n' "$bakasu_describe"
    printf -- '- SUSFS: %s\n' "$susfs_version"
    printf -- '- NoMount: %s\n' "$nomount_version"
    printf -- '- BBR: %s\n' "$bbr_version"
    printf -- '- ADIOS: %s\n' "$adios_version"
    printf -- '- BORE: 5.1.0\n'
    printf -- '- Reflex: %s\n' "$reflex_version"
    printf '\n## Hashes\n\n'
    printf 'SHA-256:\n\n'
    printf -- '- `%s`: `%s`\n' "$(basename -- "$release_img")" "$img_sha256"
    printf -- '- `%s`: `%s`\n' "$(basename -- "$release_zip")" "$zip_sha256"
} > "$out_dir/release-notes.md"

printf 'Created %s (%s) and %s; full hashes in %s\n' \
    "$release_img" "$output_boot_img" "$release_zip" "$out_dir/release-notes.md"
