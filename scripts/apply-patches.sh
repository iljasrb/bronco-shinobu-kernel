#!/usr/bin/env bash
set -euo pipefail

readonly root_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
readonly source_manifest="$root_dir/sources.env"
readonly patch_dir="$root_dir/patches"

[[ -f "$source_manifest" ]] || {
    printf 'source manifest is missing at %s\n' "$source_manifest" >&2
    exit 1
}
# shellcheck disable=SC1091
source "$source_manifest"

readonly kernel_dir="$root_dir/$KERNEL_DIRECTORY"
# experimental vendors kernel/ in this repo (no nested .git); the main
# branch clones it as a separate repository. Accept either layout.
git -C "$kernel_dir" rev-parse --git-dir >/dev/null 2>&1 || {
    printf 'kernel source is missing at %s\n' "$kernel_dir" >&2
    exit 1
}

grep -qx "# SUSFS_REVISION=$SUSFS_REVISION" "$patch_dir/0001-susfs.patch" || {
    printf '%s\n' 'SUSFS patch does not match its pin; run scripts/refresh-susfs.sh' >&2
    exit 1
}

for patch in "$patch_dir"/*.patch; do
    patch_name="${patch#"$patch_dir"/}"

    # Patches are rooted at the kernel tree. Standalone clone (main):
    # apply inside kernel/. Vendored in this repo (experimental): apply
    # from the project root with --directory=kernel.
    if [[ -e "$kernel_dir/.git" ]]; then
        apply_cmd=(git -C "$kernel_dir" apply)
    else
        apply_cmd=(git -C "$root_dir" apply --directory="$KERNEL_DIRECTORY")
    fi

    if "${apply_cmd[@]}" --reverse --check "$patch" 2>/dev/null; then
        printf 'Kernel patch already applied: %s\n' "$patch_name"
        continue
    fi

    if ! "${apply_cmd[@]}" --check "$patch"; then
        printf 'cannot apply kernel patch: %s\n' "$patch_name" >&2
        exit 1
    fi

    printf 'Applying kernel patch: %s\n' "$patch_name"
    "${apply_cmd[@]}" "$patch"
done
