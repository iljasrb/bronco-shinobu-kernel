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

cp "$output_boot_img" "$release_img"

readonly img_sha256="$(sha256sum "$release_img" | cut -d" " -f1)"
readonly zip_sha256="$(sha256sum "$release_zip" | cut -d" " -f1)"

{
    printf 'Kernel %s for Motorola ThinkPhone (bronco) on AOSP-based Android 17.\n\n' "${kernel_release%%-*}"
    printf '## Features\n\n'
    printf '| Feature | What it does |\n'
    printf '|---|---|\n'
    printf -- '| [BakaSU root](https://github.com/Baka-SU/BakaSU) | Gives root access to apps you allow. |\n'
    printf -- '| [SUSFS](https://gitlab.com/simonpunk/susfs4ksu) | Hides root traces from apps. Blocks unicode path tricks. |\n'
    printf -- '| [NoMount](https://github.com/maxsteeel/nomount) | Hides modules and mounts from apps. |\n'
    printf -- '| [BBRv3 + PLB](https://github.com/google/bbr) | Controls TCP traffic. Gives fast, smooth downloads and uploads. On by default. |\n'
    printf -- '| [fq_codel](https://www.bufferbloat.net/projects/codel/) | Keeps delay low when the network is busy. On by default. CAKE is also available. |\n'
    printf -- '| [BORE](https://github.com/firelzrd/bore-scheduler) | Schedules CPU work for fast response. On by default. Write `0` to `/proc/sys/kernel/sched_bore` to turn it off. |\n'
    printf -- '| Reflex | Sets CPU speed from real demand. Saves power at idle. Off by default. |\n'
    printf -- '| [ADIOS](https://github.com/firelzrd/adios) | Schedules disk work. Keeps apps fast while data is written in the background. Off by default. |\n'
    printf -- '| CVE fixes | Patches known security holes in binder, pipe, exec, and drivers. |\n'
    printf -- '| [NTSync](https://docs.kernel.org/userspace-api/ntsync.html) | Gives Windows games fast lock calls (Wine/Winlator). |\n'
    printf -- '| [DroidSpaces](https://github.com/ravindu644/Droidspaces-OSS) | Runs Linux containers. Gives PID, IPC, and user namespaces, shared memory, macvlan, and IP sets. |\n'
    printf -- '| [TTL/HL](https://netfilter.org/) | Lets you change IP time-to-live values. |\n'
    printf -- '| [IP sets](https://ipset.netfilter.org/) | Matches large IP lists for firewall and VPN apps. |\n'
    printf -- '| [CIFS](https://wiki.samba.org/index.php/LinuxCIFS) and [NFS](https://docs.kernel.org/filesystems/nfs/index.html) | Connects to network file shares. |\n'
    printf -- '| [SquashFS](https://docs.kernel.org/filesystems/squashfs.html) and [OverlayFS](https://docs.kernel.org/filesystems/overlayfs.html) | Mounts compressed images and overlay file systems. |\n'
    printf -- '| Tuning fixes | Improves F2FS storage, wake-up time, and background work. |\n'
    printf -- '| Stock config | `/proc/config.gz` shows the stock config, not this build. |\n'
    printf -- '| [KMI gate](https://source.android.com/docs/core/architecture/kernel/gki-release-builds) | Check at build time. Vendor modules keep working after flashing. |\n'
    printf '\n## Hashes\n\n'
    printf 'SHA-256:\n\n'
    printf -- '- `%s`: `%s`\n' "$(basename -- "$release_img")" "$img_sha256"
    printf -- '- `%s`: `%s`\n' "$(basename -- "$release_zip")" "$zip_sha256"
} > "$out_dir/release-notes.md"

printf 'Created %s (%s) and %s; full hashes in %s\n' \
    "$release_img" "$output_boot_img" "$release_zip" "$out_dir/release-notes.md"
