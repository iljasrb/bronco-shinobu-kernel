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

readonly kernel_dir="$root_dir/$KERNEL_DIRECTORY"
readonly out_dir="$(realpath "${OUT_DIR:-$root_dir/out}")"
readonly devicetree_dir="$root_dir/$DEVICE_TREE_DIRECTORY"
readonly resolved_devicetree_link="$root_dir/sm8475-devicetrees"
readonly qcom_dts_dir="$devicetree_dir/qcom"
readonly bronco_kbuild="$qcom_dts_dir/Kbuild"
readonly android_clang_dir="${ANDROID_CLANG_DIR:-$root_dir/$ANDROID_CLANG_PATH}"
readonly jobs="${JOBS:-$(nproc)}"
readonly config_dir="$kernel_dir/arch/arm64/configs"

[[ -d "$kernel_dir" ]] || {
    printf 'kernel source is missing at %s\n' "$kernel_dir" >&2
    exit 1
}

export KBUILD_BUILD_USER=shinobu
export KBUILD_BUILD_HOST=build
export KBUILD_BUILD_VERSION=1
export KBUILD_BUILD_TIMESTAMP="$(date -u -d "$(git -C "$kernel_dir" show -s --format=%cI HEAD)" '+%Y-%m-%d %H:%M:%S +0000')"

[[ -d "$devicetree_dir" ]] || {
    printf 'device-tree source is missing at %s\n' "$devicetree_dir" >&2
    exit 1
}

[[ -x "$android_clang_dir/bin/clang" ]] || {
    printf 'Android clang is missing at %s\n' "$android_clang_dir/bin/clang" >&2
    exit 1
}
export PATH="$android_clang_dir/bin:$PATH"

[[ ! -e "$bronco_kbuild" ]] || {
    printf 'temporary device-tree Kbuild path already exists at %s\n' "$bronco_kbuild" >&2
    exit 1
}

mkdir -p "$out_dir"

readonly config_stamp="$out_dir/.config.inputs"
readonly config_fragments=(
    "$config_dir/gki_defconfig"
    "$config_dir/vendor/waipio_GKI.config"
    "$config_dir/vendor/ext_config/moto-waipio.config"
    "$config_dir/vendor/ext_config/moto-waipio-bronco.config"
)

[[ ! -e "$resolved_devicetree_link" && ! -L "$resolved_devicetree_link" ]] || {
    printf 'temporary device-tree link path already exists at %s\n' "$resolved_devicetree_link" >&2
    exit 1
}
trap 'rm -f "$bronco_kbuild" "$resolved_devicetree_link"' EXIT
ln -s "$devicetree_dir" "$resolved_devicetree_link"
cat > "$bronco_kbuild" <<'EOF'
dtb-y += cape-moto-bronco-base.dtb cape-v2-moto-bronco-base.dtb
dtbo-y += cape-bronco-evb1-overlay.dtbo cape-bronco-evt1-overlay.dtbo
dtbo-y += cape-bronco-evt2-overlay.dtbo cape-bronco-dvt1-overlay.dtbo
dtbo-y += cape-bronco-dvt2-overlay.dtbo

cape-bronco-evb1-overlay.dtbo-base := cape-moto-bronco-base.dtb
cape-bronco-evt1-overlay.dtbo-base := cape-v2-moto-bronco-base.dtb
cape-bronco-evt2-overlay.dtbo-base := cape-v2-moto-bronco-base.dtb
cape-bronco-dvt1-overlay.dtbo-base := cape-v2-moto-bronco-base.dtb
cape-bronco-dvt2-overlay.dtbo-base := cape-v2-moto-bronco-base.dtb

always-y := $(dtb-y)
EOF

# The GKI defconfig here is a debug one: UBSAN bounds checks every array access in
# mm/sched/drivers and traps on UB. Instrumentation only - the rest of the debug
# cruft has to stay, because the ROM's prebuilt vendor_dlkm modules reference the
# symbols it exports (kasan_flag_enabled, __list_add_valid): dropping KASAN or
# DEBUG_LIST makes all 400+ of them fail to load. Anything struct- or HZ-shaped is
# out for the same reason. WQ_POWER_EFFICIENT_DEFAULT is the one addition: unbound
# workqueues then run on an idle CPU instead of a busy one.
# BBRv3 is the default congestion control (BBRv1 stays selectable); ADIOS, NTSync
# and the Reflex governor are built in but opt-in (schedutil stays the default
# governor, mq-deadline the default elevator). The SYSVIPC/POSIX_MQUEUE/IPC_NS/
# PID_NS options rely on the ANDROID_KABI padding patches (0005/0006) so the
# android12-5.10 KMI does not move; USER_NS is guarded by 0007. Never enable
# CFS_BANDWIDTH or CGROUP_PIDS here: they resize core structs and break every
# prebuilt vendor module. DEFAULT_FQ_CODEL gives BBR fq-family pacing instead
# of pfifo_fast with per-socket timers. CIFS/NFS/SquashFS and the OverlayFS
# index/metacopy/redirect options are self-contained and additive. The full
# ipset type set (MAX 65534, XT_SET), CAKE qdisc (non-default; fq_codel stays
# default), IPv4 TTL + IPv6 HL targets and the DroidSpaces REJECT/LOG/RECENT
# matches are likewise additive config-only completions. MPTCP is
# deliberately not enabled: it adds fields to struct tcp_sock, which changes
# thousands of symbol CRCs and breaks the prebuilt vendor modules (verified
# by CRC comparison; do not re-add without an ABI-safe rework).
config_flags=(
    --enable LTO \
    --enable LTO_CLANG \
    --enable HAS_LTO_CLANG \
    --enable LTO_CLANG_THIN \
    --disable LTO_CLANG_FULL \
    --disable LTO_NONE \
    --enable CFI_CLANG \
    --enable CFI_CLANG_SHADOW \
    --disable CFI_PERMISSIVE \
    --enable TCP_CONG_ADVANCED \
    --enable TCP_CONG_BBR \
    --enable TCP_CONG_BBR3 \
    --enable DEFAULT_BBR3 \
    --disable DEFAULT_BBR \
    --disable DEFAULT_CUBIC \
    --enable MQ_IOSCHED_ADIOS \
    --enable NTSYNC \
    --enable CPU_FREQ_GOV_REFLEX \
    --enable KSU \
    --enable KSU_SUSFS \
    --enable KEYS \
    --enable NOMOUNT \
    --set-str KSU_FULL_NAME_FORMAT "ThinkPhone-Shinobu-v${PROJECT_VERSION}-%TAG_NAME%-%COMMIT_SHA%@%REPO_NAME%" \
    --disable KSU_MANUAL_HOOK \
    --disable KSU_TRACEPOINT_HOOK \
    --disable UBSAN \
    --disable UBSAN_TRAP \
    --enable WQ_POWER_EFFICIENT_DEFAULT \
    --enable SYSVIPC \
    --enable POSIX_MQUEUE \
    --enable PID_NS \
    --enable IPC_NS \
    --enable USER_NS \
    --enable DEVTMPFS \
    --enable TMPFS_XATTR \
    --enable TMPFS_POSIX_ACL \
    --enable MACVLAN \
    --enable IP_SET \
    --set-val IP_SET_MAX 65534 \
    --enable IP_SET_BITMAP_IP \
    --enable IP_SET_BITMAP_IPMAC \
    --enable IP_SET_BITMAP_PORT \
    --enable IP_SET_HASH_IP \
    --enable IP_SET_HASH_IPMARK \
    --enable IP_SET_HASH_IPPORT \
    --enable IP_SET_HASH_IPPORTIP \
    --enable IP_SET_HASH_IPPORTNET \
    --enable IP_SET_HASH_IPMAC \
    --enable IP_SET_HASH_MAC \
    --enable IP_SET_HASH_NETPORTNET \
    --enable IP_SET_HASH_NET \
    --enable IP_SET_HASH_NETNET \
    --enable IP_SET_HASH_NETPORT \
    --enable IP_SET_HASH_NETIFACE \
    --enable IP_SET_LIST_SET \
    --enable NETFILTER_XT_SET \
    --enable NETFILTER_XT_MATCH_ADDRTYPE \
    --enable IP6_NF_NAT \
    --enable IP6_NF_TARGET_MASQUERADE \
    --enable NET_SCH_FQ \
    --enable NET_SCH_CAKE \
    --enable NET_SCH_DEFAULT \
    --enable DEFAULT_FQ_CODEL \
    --enable IP_NF_TARGET_TTL \
    --enable IP6_NF_TARGET_HL \
    --enable IP6_NF_MATCH_HL \
    --enable NETFILTER_XT_TARGET_REJECT \
    --enable NETFILTER_XT_TARGET_LOG \
    --enable NETFILTER_XT_MATCH_RECENT \
    --enable CIFS \
    --enable NFS_FS \
    --enable SQUASHFS \
    --enable OVERLAY_FS_INDEX \
    --enable OVERLAY_FS_METACOPY \
    --enable OVERLAY_FS_REDIRECT_DIR \
    --enable SCHED_BORE \
    --enable NETFILTER_XT_TARGET_HL
)
# shellcheck disable=SC2206  # EXTRA_KCONFIG is a whitespace separated list
config_flags+=(${EXTRA_KCONFIG:-})

# Regenerating on every run rewrites $out_dir/.config, discards whatever is
# there (make menuconfig edits included) and makes kbuild resync and rebuild
# kernel/configs.o each time. Regenerate only when an input changed, and keep
# the previous file for comparison when it does.
config_inputs_hash() {
    {
        git -C "$kernel_dir" rev-parse HEAD
        for fragment in "${config_fragments[@]}"; do
            printf '== %s\n' "${fragment#"$kernel_dir"/}"
            cat "$fragment"
        done
        printf '%s\n' "${config_flags[@]}"
    } | sha256sum | cut -d' ' -f1
}

config_changed=false
readonly config_hash="$(config_inputs_hash)"

# USE_CCACHE=1 wraps the target compiler in ccache: hot-cache rebuilds after
# a clean or a config change are several times faster (the build timestamp is
# pinned to the kernel HEAD commit, so cache keys stay stable). Incremental
# builds gain little, and the ThinLTO link is not cached either way.
compiler="clang"
[[ -z "${USE_CCACHE:-}" ]] || compiler="ccache clang"

make_args=(-C "$kernel_dir" O="$out_dir" ARCH=arm64 LLVM=1 LLVM_IAS=1
    CC="$compiler" HOSTCC=cc HOSTCXX=c++ CROSS_COMPILE=aarch64-linux-gnu-)

if [[ -f "$out_dir/.config" && "$(cat "$config_stamp" 2>/dev/null || true)" == "$config_hash" ]]; then
    printf 'Kernel config inputs unchanged; reusing %s\n' "$out_dir/.config"
else
    candidate="$(mktemp "$out_dir/.config.candidate.XXXXXX")"
    KCONFIG_CONFIG="$candidate" "$kernel_dir/scripts/kconfig/merge_config.sh" -m -r -y \
        "${config_fragments[@]}"
    "$kernel_dir/scripts/config" --file "$candidate" "${config_flags[@]}"

    if [[ -f "$out_dir/.config" ]] && cmp -s "$candidate" "$out_dir/.config"; then
        printf 'Kernel config is unchanged; keeping %s\n' "$out_dir/.config"
        rm -f "$candidate"
    else
        [[ ! -f "$out_dir/.config" ]] || cp -p "$out_dir/.config" "$out_dir/.config.previous"
        mv "$candidate" "$out_dir/.config"
        config_changed=true
        printf 'Kernel config regenerated; previous copy in %s.previous\n' "$out_dir/.config"
    fi
    printf '%s\n' "$config_hash" > "$config_stamp"
fi

make "${make_args[@]}" olddefconfig

for option in KSU KSU_SUSFS KEYS NOMOUNT WQ_POWER_EFFICIENT_DEFAULT \
    TCP_CONG_BBR3 DEFAULT_BBR3 MQ_IOSCHED_ADIOS NTSYNC CPU_FREQ_GOV_REFLEX \
    SYSVIPC POSIX_MQUEUE PID_NS IPC_NS USER_NS \
    CIFS NFS_FS SQUASHFS OVERLAY_FS_INDEX OVERLAY_FS_METACOPY \
    OVERLAY_FS_REDIRECT_DIR SCHED_BORE NETFILTER_XT_TARGET_HL \
    NET_SCH_CAKE IP_NF_TARGET_TTL IP6_NF_TARGET_HL NETFILTER_XT_SET; do
    grep -qx "CONFIG_${option}=y" "$out_dir/.config" || {
        printf 'required CONFIG_%s=y missing after olddefconfig\n' "$option" >&2
        exit 1
    }
done
grep -qx "CONFIG_IP_SET_MAX=65534" "$out_dir/.config" || {
    printf 'required CONFIG_IP_SET_MAX=65534 missing after olddefconfig\n' "$option" >&2
    exit 1
}
for option in UBSAN UBSAN_TRAP; do
    ! grep -qx "CONFIG_${option}=y" "$out_dir/.config" || {
        printf 'CONFIG_%s=y must stay disabled on a release kernel\n' "$option" >&2
        exit 1
    }
done

# configs.o embeds the IKCONFIG blob, which kernel/Makefile sources from the
# committed stock snapshot (arch/arm64/configs/stock_defconfig), not from
# .config; always force it so a stale blob can never survive a config change.
rm -f "$out_dir/kernel/configs.o"

# SKIP_MODULES=1 skips the modules target for iteration builds: only the
# Image is packaged (boot/AnyKernel3), so the 300+ modules are pure overhead
# until a release/KMI-verification build needs Module.symvers.
build_targets=(Image dtbs)
[[ -n "${SKIP_MODULES:-}" ]] || build_targets+=(modules)

make "${make_args[@]}" -j"$jobs" "${build_targets[@]}"

# KMI gate (experimental): fail the build if exported symbol CRCs drift
# from the GKI ABI shipped in the kernel tree, which would stop the ROM's
# prebuilt vendor modules from loading. Needs the modules target; with
# SKIP_MODULES=1 Module.symvers is not produced and the check is skipped.
if [[ -z "${SKIP_MODULES:-}" && -f "$out_dir/Module.symvers" ]]; then
    OP_MODEL=bronco python3 "$root_dir/scripts/kmi_check.py" \
        "$kernel_dir/android/abi_gki_aarch64.xml" \
        "$out_dir/Module.symvers" \
        "$out_dir/kmi-report.txt" || {
        printf 'KMI check failed; report in %s/kmi-report.txt\n' "$out_dir" >&2
        exit 1
    }
fi
