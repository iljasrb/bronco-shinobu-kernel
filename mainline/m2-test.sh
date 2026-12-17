#!/usr/bin/env bash
set -euo pipefail

# mainline/m2-test.sh - repeatable M2 hardware harness for the Motorola
# ThinkPhone "bronco" (SM8475).
#
# The M2 question is "does Motorola ABL hand our DT to the kernel, and does the
# kernel run". The first hardware attempt produced a sub-second splash and then
# the bootloader's fastboot screen; a control run with the stock vendor_boot
# restored failed identically. Neither outcome was observable beyond "no adb",
# so nothing could be attributed. This script exists to make every variant a
# *recorded observation* instead of a guess:
#
#   one run = flash this host's boot + vendor_boot + dtbo to slot _a, reboot,
#   watch adb and fastboot every 0.5 s for up to --timeout seconds, then dump
#   everything the device will tell us into
#   out-mainline/m2-runs/<UTC>-<variant>/report.md and append one line to
#   out-mainline/m2-runs/index.md.
#
# The timing of the first fastboot sighting after the handover is the M2
# signal: a device back in fastboot after well under a second never ran a
# kernel; adb appearing means userspace started and died (or survived).
#
# Safety model (bronco slot _a is the test slot, slot _b holds the working
# stock system and is the only recovery path):
#   * slot _a is the only slot this harness writes. The device must be in
#     fastboot and current-slot must be a; --allow-slot-b overrides the latter.
#   * only boot, vendor_boot and dtbo may be written. vbmeta, bootloader, modem
#     and every other partition are refused by construction (one whitelist,
#     checked at the single place that talks to `fastboot flash`).
#   * `--set-active` is never issued unless --recover is given, which points
#     the device back at slot _b and reboots.
#   * every write prints the partition, the target slot, the local path, its
#     size, its sha256 and the literal fastboot command before it runs.
#
# Exit status: 0 when the run completed and the report was written, whatever
# the verdict was (a failed boot is the measurement, not a harness error).
# 1 on a precondition/harness failure, 2 on a usage error.

readonly script_name="${0##*/}"
readonly root_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
readonly out_dir="$(realpath -m "${OUT_DIR:-$root_dir/out-mainline}")"

# Everything this script produces lives here: one directory per run, a rolling
# index, and a hidden ledger of what was last flashed to which slot.
readonly runs_dir="$out_dir/m2-runs"
readonly state_dir="$runs_dir/.state"
readonly index_file="$runs_dir/index.md"

# The only partitions m2-test.sh is allowed to write. Anything else is a bug,
# not a feature: the dtbo/vbmeta/bootloader/modem partitions are off limits.
readonly allowed_partitions="boot vendor_boot dtbo"

# A fastboot device that answers again within this many milliseconds of the
# handover has been returned to the bootloader: the kernel either never started
# or died before it could say anything. Override with FAST_FALLBACK_MS.
readonly fast_fallback_ms="${FAST_FALLBACK_MS:-5000}"

variant=""
boot_img="$out_dir/boot-mainline.img"
vendor_boot_img="$out_dir/vendor_boot-mainline.img"
dtbo_img="$out_dir/dtbo-mainline.img"

explicit_boot=""
explicit_vendor_boot=""
explicit_dtbo=""

# Named variants from docs/mainline/m2-triage.md. They only pick images; every
# explicit --boot/--vendor-boot/--dtbo still wins.
preset_images() {
    case "$1" in
        console-mem)      # our DTB (with /memory) + console initramfs
            boot_img="$out_dir/boot-mainline.img"
            vendor_boot_img="$out_dir/vendor_boot-mainline.img"
            dtbo_img="$out_dir/dtbo-mainline.img" ;;
        console-control)  # same kernel, stock vendor_boot DTB back in place
            boot_img="$out_dir/boot-mainline.img"
            vendor_boot_img="$root_dir/inputs/vendor_boot.img"
            dtbo_img="$out_dir/dtbo-mainline.img" ;;
        console-bootonly) # boot image only; leave vendor_boot/dtbo as they are
            boot_img="$out_dir/boot-mainline.img"
            vendor_boot_img=""
            dtbo_img="" ;;
        *) return 0 ;;
    esac
    return 0
}
allow_slot_b=0
do_recover=0
force_flash=0
dry_run=0
serial=""
poll_timeout="${M2_POLL_TIMEOUT:-120}"

# Filled in by poll_after_reboot(); bash has no tuples, so these are globals.
adb_at_ms=""
fb_at_ms=""
left_fastboot_at_ms=""
adb_state=""
never_left_fastboot=0

usage() {
    cat <<'EOF'
Usage: mainline/m2-test.sh [options] <variant>
       mainline/m2-test.sh --recover

Flash one M2 variant to slot _a of an unlocked bronco, reboot, watch for adb
and fastboot every 0.5 s, and write one report per run plus an index line.

The variant name labels the run; it becomes part of a directory name, so it
must match [A-Za-z0-9._-]+. These names also pick the image set:
  console-mem       boot + our vendor_boot + our dtbo      (defaults)
  console-control   boot + the stock inputs/vendor_boot.img + our dtbo
  console-bootonly  boot image only, nothing else written

Options:
  --boot PATH         boot image            (default: out-mainline/boot-mainline.img)
  --vendor-boot PATH  vendor_boot image    (default: out-mainline/vendor_boot-mainline.img)
  --dtbo PATH         dtbo image           (default: out-mainline/dtbo-mainline.img)
  --serial SERIAL     device serial        (default: adb/fastboot pick the only device)
  --timeout SECONDS   how long to poll for adb/fastboot after rebooting (default 120)
  --force             flash all three images even if the ledger says the
                      device already holds exactly these bytes
  --allow-slot-b      let the run continue when the active slot is b. The write
                      target follows the active slot, so this overwrites the
                      working stock system and a failed test then has no slot to
                      fall back to. Refused by default.
  --dry-run           touch no hardware: hash the images, print every command
                      that would run, and exercise report + index writing
  --recover           do not flash anything; `fastboot --set-active=b` and
                      reboot into the working stock slot
  -h, --help          this text

Partitions written: boot, vendor_boot, dtbo. Nothing else, ever.
Recovery path:      mainline/m2-test.sh --recover   (needs the device in fastboot)
EOF
}

fail() {
    printf '%s: %s\n' "$script_name" "$1" >&2
    exit "${2:-1}"
}

# Millisecond wall clock. Bash integer arithmetic on this is exact (int64 holds
# ~9.2e18), unlike awk/doubles, which lose up to 256 ms at this magnitude.
now_ms() {
    printf '%s\n' "$(( $(date +%s%N) / 1000000 ))"
}

# 12345 -> 12.345
fmt_ms() {
    local ms="$1"
    if (( ms < 0 )); then
        ms=0
    fi
    printf '%d.%03d' "$(( ms / 1000 ))" "$(( ms % 1000 ))"
}

utc_now() {
    date -u +%Y-%m-%dT%H:%M:%SZ
}

# Echo the adb state (device/recovery/sideload) if adb can see our device,
# otherwise echo nothing. Every probe is wrapped in `timeout` so a wedged adb
# server cannot stall the 0.5 s poll loop.
probe_adb() {
    local out
    out="$(timeout --kill-after=1 3 adb devices 2>/dev/null || true)"
    awk -v want="$serial" '
        NR > 1 && NF >= 2 && $2 ~ /^(device|recovery|sideload)$/ {
            if (want == "" || $1 == want) { print $2; exit }
        }' <<<"$out"
}

# Count the adb transports visible right now, whatever their state. A second
# phone on the same host makes every "adb appeared" timestamp meaningless, so
# the caller refuses to run instead of reporting another device's boot.
count_adb_transports() {
    timeout --kill-after=1 3 adb devices 2>/dev/null | awk 'NR > 1 && NF >= 2 { n++ } END { print n + 0 }'
}

# Echo "fastboot" if fastboot can see our device, otherwise echo nothing.
probe_fastboot() {
    local out
    out="$(timeout --kill-after=1 3 fastboot devices 2>/dev/null || true)"
    awk -v want="$serial" '
        NF >= 2 && $2 == "fastboot" {
            if (want == "" || $1 == want) { print "fastboot"; exit }
        }' <<<"$out"
}

# Read one getvar key. fastboot prints getvar results on stderr on some
# versions and stderr only on others, so merge both and strip the "(bootloader) "
# prefix the bootloader itself uses.
fb_getvar_value() {
    local key="$1" out
    out="$(timeout 60 fastboot getvar "$key" 2>&1 | tr -d '\r' || true)"
    # Tolerate both getvar dialects: the legacy "(bootloader) key: value" and
    # the modern plain "key: value", with or without the space after the colon.
    awk -v key="$key" '
        { sub(/^\(bootloader\) /, "") }
        index($0, key ":") == 1 {
            value = substr($0, length(key) + 2)
            sub(/^ /, "", value)
            print value
            exit
        }' <<<"$out"
}

# The filtered part of `getvar all`: only the five keys that describe which
# slot we are in and why the bootloader is here. The full dump is hundreds of
# lines of noise, so it is never stored.
slot_state_body() {
    local raw status=0
    raw="$(mktemp)"
    timeout 120 fastboot getvar all >"$raw" 2>&1 || status=$?
    printf 'fastboot getvar all exit: %d\n' "$status"
    printf -- '--- current-slot / securestate / reason / slot-successful / slot-retry-count ---\n'
    tr -d '\r' <"$raw" |
        grep -E '^(\(bootloader\) )?(current-slot|securestate|reason|slot-successful|slot-retry-count)[:]' ||
        printf '(no matching getvar lines)\n'
    rm -f "$raw"
}

# Store the before/after bootloader state of one run.
capture_slot_state() {
    local destination="$1"
    if ((dry_run)); then
        {
            printf 'captured: %s\n' "$(utc_now)"
            printf '(dry-run: fastboot getvar all was not executed)\n'
        } >"$destination"
        return 0
    fi
    {
        printf 'captured: %s\n' "$(utc_now)"
        slot_state_body
    } >"$destination"
}

# Run a shell command on the device and store stdout+stderr verbatim, CRs
# stripped. Returns the remote exit status so callers can record failures
# (dmesg and /sys/fs/pstore are commonly not permitted to the shell user).
adb_capture() {
    local destination="$1" status=0
    shift
    if ((dry_run)); then
        printf '(dry-run: adb shell %s was not executed)\n' "$*" >"$destination"
        return 0
    fi
    timeout 30 adb shell "$@" >"$destination.raw" 2>&1 || status=$?
    tr -d '\r' <"$destination.raw" >"$destination"
    rm -f "$destination.raw"
    return "$status"
}

sha256_of() {
    sha256sum -- "$1" | awk '{ print $1 }'
}

# The single place this harness writes to the device.
flash_partition() {
    local partition="$1" image="$2" sha="$3" ledger="$4"

    case " $allowed_partitions " in
        *" $partition "*) ;;
        *) fail "refusing to flash partition '$partition' (allowed: $allowed_partitions)" ;;
    esac
    [[ -f "$image" ]] || fail "image for $partition is missing: $image"

    printf '\n==> FLASH  slot _%s  partition %s\n' "$slot" "$partition"
    printf '    image    %s\n' "$image"
    printf '    bytes    %s\n' "$(stat --format=%s -- "$image")"
    printf '    sha256   %s\n' "$sha"
    printf '    command  fastboot --slot %s flash %s %s\n' "$slot" "$partition" "$image"
    if ((dry_run)); then
        printf '    (dry run: nothing written)\n'
        return 0
    fi

    timeout 300 fastboot --slot "$slot" flash "$partition" "$image"
    mkdir -p "$(dirname -- "$ledger")"
    printf '%s\n' "$sha" >"$ledger"
}

# Poll adb and fastboot every 0.5 s until adb answers or the timeout expires,
# recording the elapsed milliseconds to the first appearance of each.
#
# The device is in fastboot when we call this, so a fastboot sighting only
# counts *after* the device has been seen to leave: otherwise every run would
# report "fastboot at 0.0 s". left_fastboot_at_ms records the handover and
# fb_at_ms records the bootloader coming back, which is the actual M2 signal.
poll_after_reboot() {
    local start_ms now deadline_ms elapsed adb_now fb_now
    start_ms="$(now_ms)"
    deadline_ms=$(( start_ms + poll_timeout * 1000 ))

    while :; do
        now="$(now_ms)"
        elapsed=$(( now - start_ms ))
        adb_now="$(probe_adb)"
        fb_now="$(probe_fastboot)"

        if [[ -z "$fb_now" && -z "$left_fastboot_at_ms" ]]; then
            left_fastboot_at_ms="$elapsed"
        fi
        if [[ -n "$fb_now" && -n "$left_fastboot_at_ms" && -z "$fb_at_ms" ]]; then
            fb_at_ms="$elapsed"
        fi
        if [[ -n "$adb_now" && -z "$adb_at_ms" ]]; then
            adb_at_ms="$elapsed"
            adb_state="$adb_now"
            # Userspace answered; nothing more to learn from polling.
            break
        fi

        if (( now >= deadline_ms )); then
            break
        fi
        sleep 0.5
    done

    if [[ -z "$left_fastboot_at_ms" ]]; then
        never_left_fastboot=1
    fi
}

# --- argument parsing -------------------------------------------------------

require_value() {
    if [[ -z "${2:-}" ]]; then
        printf '%s: %s needs a value\n\n' "$script_name" "$1" >&2
        usage >&2
        exit 2
    fi
}

while (($#)); do
    arg="$1"
    shift

    # Accept --opt=value as well as --opt value.
    if [[ "$arg" == --?*=* ]]; then
        set -- "${arg%%=*}" "${arg#*=}" "$@"
        arg="$1"
        shift
    fi

    case "$arg" in
        -h | --help)
            usage
            exit 0
            ;;
        --boot)
            require_value "$arg" "${1:-}"
            boot_img="$1"; explicit_boot="$1"
            shift
            ;;
        --vendor-boot)
            require_value "$arg" "${1:-}"
            vendor_boot_img="$1"; explicit_vendor_boot="$1"
            shift
            ;;
        --dtbo)
            require_value "$arg" "${1:-}"
            dtbo_img="$1"; explicit_dtbo="$1"
            shift
            ;;
        --serial)
            require_value "$arg" "${1:-}"
            serial="$1"
            shift
            ;;
        --timeout)
            require_value "$arg" "${1:-}"
            poll_timeout="$1"
            shift
            ;;
        --allow-slot-b)
            allow_slot_b=1
            ;;
        --force)
            force_flash=1
            ;;
        --dry-run)
            dry_run=1
            ;;
        --recover)
            do_recover=1
            ;;
        -*)
            printf '%s: unknown option %s\n\n' "$script_name" "$arg" >&2
            usage >&2
            exit 2
            ;;
        *)
            [[ -z "$variant" ]] || fail "more than one variant name given ('$variant' and '$arg')" 2
            variant="$arg"
            ;;
    esac
done

# A known variant name may pick the image set; explicit flags were recorded
# above and are re-applied on top.
preset_images "$variant"
[[ -z "$explicit_boot" ]] || boot_img="$explicit_boot"
[[ -z "$explicit_vendor_boot" ]] || vendor_boot_img="$explicit_vendor_boot"
[[ -z "$explicit_dtbo" ]] || dtbo_img="$explicit_dtbo"

[[ "$poll_timeout" =~ ^[0-9]+$ ]] && (( poll_timeout > 0 && poll_timeout <= 3600 )) ||
    fail "--timeout must be a positive number of seconds, got '$poll_timeout'" 2
[[ "$fast_fallback_ms" =~ ^[0-9]+$ ]] ||
    fail "FAST_FALLBACK_MS must be a number of milliseconds, got '$fast_fallback_ms'"

# Both tools honour ANDROID_SERIAL; only set it when a serial was given so
# "the only connected device" stays the default.
if [[ -n "$serial" ]]; then
    export ANDROID_SERIAL="$serial"
elif (( $(count_adb_transports) > 1 )); then
    printf 'more than one adb device is attached; pass --serial so the run\n' >&2
    printf 'cannot mistake another device for bronco booting\n' >&2
    exit 2
fi

check_tools() {
    local tool
    for tool in fastboot adb sha256sum timeout awk; do
        command -v "$tool" >/dev/null 2>&1 || fail "required command not found: $tool"
    done
}

# --- recovery mode ----------------------------------------------------------

if ((do_recover)); then
    [[ -z "$variant" ]] || fail '--recover does not flash, so it takes no variant name' 2
    check_tools

    printf '%s: recovery mode\n' "$script_name"
    printf '\n==> SET-ACTIVE  slot _b (the working stock slot)\n'
    printf '    command  fastboot --set-active=b\n'
    printf '    then     fastboot reboot\n'
    if ((dry_run)); then
        printf '    (dry run: nothing written)\n'
        exit 0
    fi

    [[ -n "$(probe_fastboot)" ]] || fail 'no fastboot device; put the phone in the bootloader first'

    before="$(mktemp)"
    capture_slot_state "$before"
    cat "$before"
    rm -f "$before"

    timeout 120 fastboot --set-active=b
    timeout 120 fastboot reboot
    printf '\n%s: slot _b is now active; the phone should boot the stock system.\n' "$script_name"
    exit 0
fi

[[ -n "$variant" ]] || {
    printf '%s: missing variant name\n\n' "$script_name" >&2
    usage >&2
    exit 2
}
[[ "$variant" =~ ^[A-Za-z0-9._-]+$ ]] ||
    fail "variant name must match [A-Za-z0-9._-]+, got '$variant'" 2

check_tools
# An empty path means "do not touch that partition" (the console-bootonly
# preset); anything else must exist.
for image in "$boot_img" "$vendor_boot_img" "$dtbo_img"; do
    [[ -z "$image" || -f "$image" ]] ||
        fail "image not found: $image (build it with mainline/build.sh, or pass --boot/--vendor-boot/--dtbo)"
done
[[ -n "$boot_img$vendor_boot_img$dtbo_img" ]] ||
    fail 'every image path is empty; nothing to flash'

# --- preconditions: fastboot present, test slot active ----------------------

if ((dry_run)); then
    slot="a"
    printf '%s: dry run - no adb/fastboot commands will touch the device\n' "$script_name"
    printf '%s: assuming slot _a and that the ledger is authoritative\n' "$script_name"
else
    [[ -n "$(probe_fastboot)" ]] ||
        fail 'no fastboot device found; put the phone in the bootloader (power+volume down) first'

    current_slot="$(fb_getvar_value current-slot)"
    [[ -n "$current_slot" ]] || fail 'could not read current-slot from the bootloader'
    case "$current_slot" in
        a) ;;
        b)
            # The guard exists so a test cannot quietly overwrite the working
            # system. --allow-slot-b is the explicit override, and it is loud:
            # the run then writes slot _b, so a failed test leaves no slot to
            # --set-active back to.
            if ((allow_slot_b)); then
                printf '\n!!!! --allow-slot-b: current-slot is _b.\n' >&2
                printf '!!!! Slot _b holds the working stock system and is the recovery path.\n' >&2
                printf '!!!! This run will overwrite it. If the new image does not boot,\n' >&2
                printf '!!!! there is no working slot left to switch back to.\n' >&2
                printf '!!!! Continuing in 5 s; Ctrl-C to stop.\n\n' >&2
                if ((dry_run == 0)); then
                    sleep 5
                fi
            else
                fail "current-slot is 'b', not 'a'; refusing to write the working slot. Recovery: $script_name --recover. Testing from _b anyway needs --allow-slot-b, which overwrites the stock system" 2
            fi
            ;;
        *)
            fail "current-slot is '$current_slot', which is not a or b; refusing to guess" 2
            ;;
    esac
    slot="$current_slot"
fi

# --- run directory ----------------------------------------------------------

run_utc="$(utc_now)"
run_stamp="$(date -u +%Y%m%dT%H%M%SZ)"
run_id="$run_stamp-$variant"
mkdir -p "$runs_dir"
# Same variant twice within a second would otherwise collide.
suffix=1
while [[ -e "$runs_dir/$run_id" ]]; do
    suffix=$(( suffix + 1 ))
    run_id="$run_stamp-$variant.$suffix"
done
report_dir="$runs_dir/$run_id"
raw_dir="$report_dir/raw"
mkdir -p "$raw_dir"
report_file="$report_dir/report.md"
ledger_dir="$state_dir/slot-$slot"

# --- images ----------------------------------------------------------------

declare -A image_sha image_bytes image_action ledger_of
ledger_of[boot]="$ledger_dir/boot.sha256"
ledger_of[vendor_boot]="$ledger_dir/vendor_boot.sha256"
ledger_of[dtbo]="$ledger_dir/dtbo.sha256"

for partition in boot vendor_boot dtbo; do
    case "$partition" in
        boot) image="$boot_img" ;;
        vendor_boot) image="$vendor_boot_img" ;;
        dtbo) image="$dtbo_img" ;;
    esac
    if [[ -z "$image" ]]; then
        # Empty path: this variant deliberately leaves the partition alone.
        image_sha[$partition]="-"
        image_bytes[$partition]="0"
        image_action[$partition]="skip (not part of this variant)"
        continue
    fi
    image_sha[$partition]="$(sha256_of "$image")"
    image_bytes[$partition]="$(stat --format=%s -- "$image")"

    # fastboot cannot read a partition back cheaply, so the "recorded copy" is
    # a local ledger: $state_dir/slot-<slot>/<partition>.sha256 holds the sha256
    # of the image we last flashed *successfully* to that partition of that
    # slot. Equal means the device already holds exactly these bytes, so skip
    # the write. Missing/stale ledger or --force falls back to flashing.
    if ((force_flash)); then
        image_action[$partition]="flash (--force)"
    elif [[ -f "${ledger_of[$partition]}" && "$(cat "${ledger_of[$partition]}")" == "${image_sha[$partition]}" ]]; then
        image_action[$partition]="skip (ledger matches)"
    elif [[ -f "${ledger_of[$partition]}" ]]; then
        image_action[$partition]="flash (ledger differs)"
    else
        image_action[$partition]="flash (no ledger)"
    fi
done

# --- what we are about to do ------------------------------------------------

printf '%s: M2 variant %s -> slot _%s\n' "$script_name" "$variant" "$slot"
for partition in boot vendor_boot dtbo; do
    case "$partition" in
        boot) image="$boot_img" ;;
        vendor_boot) image="$vendor_boot_img" ;;
        dtbo) image="$dtbo_img" ;;
    esac
    printf '  %-12s %-22s %s  %10s B  %s\n' \
        "$partition" "${image_action[$partition]}" "${image_sha[$partition]}" \
        "${image_bytes[$partition]}" "$image"
done
printf '  report       %s\n' "$report_file"

# --- fastboot state before --------------------------------------------------

capture_slot_state "$raw_dir/fastboot-before.txt"

# --- flash ------------------------------------------------------------------

if ((dry_run)); then
    printf '\n(dry run: not flashing, not rebooting, not polling)\n'
    for partition in boot vendor_boot dtbo; do
        case "${image_action[$partition]}" in
            skip*) printf '  skip %s: %s\n' "$partition" "${image_action[$partition]}" ;;
            *)
                case "$partition" in
                    boot) image="$boot_img" ;;
                    vendor_boot) image="$vendor_boot_img" ;;
                    dtbo) image="$dtbo_img" ;;
                esac
                # Show the real command without running it.
                printf '\n==> FLASH  slot _%s  partition %s\n' "$slot" "$partition"
                printf '    image    %s\n' "$image"
                printf '    bytes    %s\n' "${image_bytes[$partition]}"
                printf '    sha256   %s\n' "${image_sha[$partition]}"
                printf '    command  fastboot --slot %s flash %s %s\n' "$slot" "$partition" "$image"
                printf '    (dry run: nothing written)\n'
                ;;
        esac
    done
    adb_at_ms=""
    fb_at_ms=""
else
    for partition in boot vendor_boot dtbo; do
        case "${image_action[$partition]}" in
            skip*) printf '\n==> SKIP   slot _%s  partition %s (device already holds %s)\n' \
                       "$slot" "$partition" "${image_sha[$partition]}" ;;
            *)
                case "$partition" in
                    boot) image="$boot_img" ;;
                    vendor_boot) image="$vendor_boot_img" ;;
                    dtbo) image="$dtbo_img" ;;
                esac
                flash_partition "$partition" "$image" "${image_sha[$partition]}" "${ledger_of[$partition]}"
                ;;
        esac
    done

    # The adb server is local and starting it now keeps the first poll honest.
    adb start-server >/dev/null 2>&1 || true

    printf '\n==> REBOOT  slot _%s into the new boot image\n' "$slot"
    printf '    command  fastboot reboot\n'
    timeout 120 fastboot reboot
    poll_after_reboot
fi

# --- verdict ----------------------------------------------------------------

verdict="no-device"
if ((dry_run)); then
    verdict="dry-run"
elif [[ -n "$adb_at_ms" ]]; then
    verdict="userspace"
elif ((never_left_fastboot)); then
    verdict="stuck-in-fastboot"
elif [[ -n "$fb_at_ms" ]] && (( fb_at_ms <= fast_fallback_ms )); then
    verdict="fast-fallback"
elif [[ -n "$fb_at_ms" ]]; then
    verdict="late-fallback"
fi

# --- device output ----------------------------------------------------------

adb_note="not reached (adb never appeared)"
if ((dry_run)); then
    adb_capture "$raw_dir/adb-uname.txt" 'uname -a'
    adb_capture "$raw_dir/adb-cmdline.txt" 'cat /proc/cmdline'
    adb_capture "$raw_dir/adb-dmesg.txt" 'dmesg | head -n 200'
    adb_capture "$raw_dir/adb-slot.txt" 'getprop ro.boot.slot_suffix'
    adb_capture "$raw_dir/adb-pstore.txt" 'ls -la /sys/fs/pstore'
    adb_note="dry run"
elif [[ -n "$adb_at_ms" ]]; then
    adb_note="adb state '$adb_state' at $(fmt_ms "$adb_at_ms") s"

    adb_capture "$raw_dir/adb-uname.txt" 'uname -a' || true
    adb_capture "$raw_dir/adb-cmdline.txt" 'cat /proc/cmdline' || true
    adb_capture "$raw_dir/adb-slot.txt" 'getprop ro.boot.slot_suffix' || true

    # dmesg needs CAP_SYSLOG; on a stock Android shell user it is usually
    # refused. Record the refusal rather than pretending the log is empty.
    dmesg_status=0
    adb_capture "$raw_dir/adb-dmesg.txt" 'dmesg | head -n 200' || dmesg_status=$?

    # /sys/fs/pstore holds the previous boot's console-ramoops, which is the
    # most valuable artifact in a failed-boot investigation. Try the shell
    # user, then root, and record whichever refusal we hit.
    pstore_status=0
    adb_capture "$raw_dir/adb-pstore.txt" 'ls -la /sys/fs/pstore' || pstore_status=$?
    if ((pstore_status != 0)); then
        pstore_root_status=0
        adb_capture "$raw_dir/adb-pstore-root.txt" 'su -c "ls -la /sys/fs/pstore"' ||
            pstore_root_status=$?
        if ((pstore_root_status == 0)); then
            pstore_note="listed via su -c (root shell available)"
        else
            pstore_note="not permitted: shell exited $pstore_status, su -c exited $pstore_root_status"
        fi
    else
        pstore_note="listed as the shell user"
    fi
else
    :
fi

# --- fastboot state after ---------------------------------------------------

if ((dry_run)); then
    capture_slot_state "$raw_dir/fastboot-after.txt"
else
    {
        printf 'captured: %s\n' "$(utc_now)"
        if [[ -n "$(probe_fastboot)" ]]; then
            printf 'device is back in fastboot\n'
            slot_state_body
        elif [[ -n "$(probe_adb)" ]]; then
            printf 'device is in adb (bootloader getvars are not reachable)\n'
            printf 'ro.boot.slot_suffix: %s\n' \
                "$(timeout 20 adb shell getprop ro.boot.slot_suffix 2>/dev/null | tr -d '\r' || true)"
        else
            printf 'device answers neither adb nor fastboot at %s\n' "$(utc_now)"
        fi
    } >"$raw_dir/fastboot-after.txt"
fi

# --- report -----------------------------------------------------------------

read_block() {
    # Read a captured block, or say it was not collected. Never fails, so one
    # unreadable artifact cannot cost us the whole report.
    if [[ -s "$1" ]]; then
        cat "$1"
    else
        printf '(empty or not captured)\n'
    fi
}

adb_col="—"
fb_col="—"
left_col="—"
if [[ -n "$adb_at_ms" ]]; then
    adb_col="$(fmt_ms "$adb_at_ms")"
fi
if ((never_left_fastboot)); then
    left_col="never"
elif [[ -n "$left_fastboot_at_ms" ]]; then
    left_col="$(fmt_ms "$left_fastboot_at_ms")"
fi
if [[ -n "$fb_at_ms" ]]; then
    fb_col="$(fmt_ms "$fb_at_ms")"
fi
if ((dry_run)); then
    adb_col="—"
    fb_col="—"
    left_col="—"
fi

images_col=""
for partition in boot vendor_boot dtbo; do
    case "${image_action[$partition]}" in
        skip*) : ;;
        *)
            if [[ -z "$images_col" ]]; then
                images_col="$partition"
            else
                images_col="$images_col+$partition"
            fi
            ;;
    esac
done
if [[ -z "$images_col" ]]; then
    images_col="none"
fi

# report.md is self-contained: raw/ holds the same blocks verbatim for grepping.
{
    printf '# M2 hardware test: %s\n\n' "$variant"
    printf '| field | value |\n'
    printf '| --- | --- |\n'
    printf '| run id | `%s` |\n' "$run_id"
    printf '| utc start | %s |\n' "$run_utc"
    printf '| variant | `%s` |\n' "$variant"
    printf '| serial | `%s` |\n' "${serial:-<the only adb/fastboot device>}"
    printf '| test slot | `_%s` |\n' "$slot"
    printf '| verdict | **%s** |\n' "$verdict"
    printf '| adb appeared at | %s s |\n' "$adb_col"
    printf '| left fastboot at | %s s |\n' "$left_col"
    printf '| fastboot reappeared at | %s s |\n' "$fb_col"
    printf '| fast-fallback threshold | %s ms |\n' "$fast_fallback_ms"
    printf '| poll timeout | %s s |\n' "$poll_timeout"
    printf '| dry run | %s |\n\n' "$dry_run"

    printf 'Verdicts: `userspace` — adb answered, a kernel ran and userspace\n'
    printf 'came up; `fast-fallback` — fastboot was back within the threshold, so\n'
    printf 'the kernel never produced output (ABL rejected the image or the DT);\n'
    printf '`late-fallback` — fastboot came back late enough that the kernel may\n'
    printf 'have started and died; `stuck-in-fastboot` — the device never left the\n'
    printf 'bootloader, so `fastboot reboot` did not hand over at all;\n'
    printf '`no-device` — neither interface answered before the timeout.\n\n'

    printf '## What was written\n\n'
    printf '| partition | action | bytes | sha256 | image |\n'
    printf '| --- | --- | --- | --- | --- |\n'
    for partition in boot vendor_boot dtbo; do
        case "$partition" in
            boot) image="$boot_img" ;;
            vendor_boot) image="$vendor_boot_img" ;;
            dtbo) image="$dtbo_img" ;;
        esac
        printf '| %s | %s | %s | `%s` | `%s` |\n' \
            "$partition" "${image_action[$partition]}" "${image_bytes[$partition]}" \
            "${image_sha[$partition]}" "$image"
    done
    printf '\nLedger for this decision: `%s` (sha256 of what was last flashed to\n' "$ledger_dir"
    printf 'slot _%s, written only after a successful flash).\n\n' "$slot"

    printf '## Timing\n\n'
    printf 'Run started %s. Elapsed times are measured from when\n' "$run_utc"
    printf '`fastboot reboot` returned, sampled every 0.5 s, shown in seconds.\n\n'
    printf '| event | elapsed (s) |\n'
    printf '| --- | --- |\n'
    printf '| device left fastboot | %s |\n' "$left_col"
    printf '| fastboot reappeared | %s |\n' "$fb_col"
    printf '| adb appeared | %s |\n\n' "$adb_col"

    printf '## fastboot state before\n\n'
    printf '```\n'
    read_block "$raw_dir/fastboot-before.txt"
    printf '```\n\n'

    printf '## fastboot state after\n\n'
    printf '```\n'
    read_block "$raw_dir/fastboot-after.txt"
    printf '```\n\n'

    printf '## Device output\n\n'
    printf 'adb: %s\n\n' "$adb_note"
    if [[ -n "$adb_at_ms" ]] || ((dry_run)); then
        printf '### uname -a\n\n```\n'
        read_block "$raw_dir/adb-uname.txt"
        printf '```\n\n'
        printf '### /proc/cmdline\n\n```\n'
        read_block "$raw_dir/adb-cmdline.txt"
        printf '```\n\n'
        printf '### current slot (ro.boot.slot_suffix)\n\n```\n'
        read_block "$raw_dir/adb-slot.txt"
        printf '```\n\n'
        printf '### dmesg (first 200 lines)\n\n'
        printf 'exit status: %s\n\n```\n' "${dmesg_status:-not run}"
        read_block "$raw_dir/adb-dmesg.txt"
        printf '```\n\n'
        printf '### /sys/fs/pstore\n\n'
        printf 'result: %s\n\n```\n' "${pstore_note:-not run}"
        read_block "$raw_dir/adb-pstore.txt"
        printf '```\n\n'
        if [[ -s "$raw_dir/adb-pstore-root.txt" ]]; then
            printf 'root attempt (`su -c`):\n\n```\n'
            read_block "$raw_dir/adb-pstore-root.txt"
            printf '```\n\n'
        fi
    else
        printf 'No adb output: the device never answered on adb, so the kernel\n'
        printf 'either did not run or died before USB gadget enumeration.\n\n'
    fi

    printf '## Reproduce\n\n'
    printf '```\n'
    printf 'mainline/build.sh\n'
    printf 'mainline/m2-test.sh \\\n'
    printf '    --boot %s \\\n' "$boot_img"
    printf '    --vendor-boot %s \\\n' "$vendor_boot_img"
    printf '    --dtbo %s \\\n' "$dtbo_img"
    printf '    --force %s\n' "$variant"
    printf '```\n\n'
    printf 'Recovery if the phone is stuck in the bootloader:\n'
    printf '`mainline/m2-test.sh --recover` (activates slot _b and reboots).\n'
} >"$report_file"

# --- rolling index ----------------------------------------------------------

if [[ ! -f "$index_file" ]]; then
    {
        printf '# M2 hardware test runs\n\n'
        printf 'One line per `mainline/m2-test.sh` run, oldest first. The report for\n'
        printf 'each row is the linked directory; `raw/` inside it holds the same\n'
        printf 'captures verbatim. Verdict `fast-fallback` means the bootloader came\n'
        printf 'back within the threshold (the kernel never ran).\n\n'
        printf '| utc | variant | slot | adb (s) | left fastboot (s) | fastboot (s) | verdict | flashed | report |\n'
        printf '| --- | --- | --- | --- | --- | --- | --- | --- | --- |\n'
    } >"$index_file"
fi

printf '| %s | %s | _%s | %s | %s | %s | %s | %s | [%s](%s/report.md) |\n' \
    "$run_utc" "$variant" "$slot" "$adb_col" "$left_col" "$fb_col" "$verdict" \
    "$images_col" "$run_id" "$run_id" >>"$index_file"

# --- summary on stdout ------------------------------------------------------

printf '\n%s: %s (slot _%s)\n' "$script_name" "$verdict" "$slot" | tee "$report_dir/summary.txt" >/dev/null
printf 'adb at %s s, left fastboot at %s s, fastboot back at %s s\n' \
    "$adb_col" "$left_col" "$fb_col" >>"$report_dir/summary.txt"

printf '\n'
printf '| utc | variant | slot | adb (s) | left fastboot (s) | fastboot (s) | verdict | flashed | report |\n'
printf '| --- | --- | --- | --- | --- | --- | --- | --- | --- |\n'
printf '| %s | %s | _%s | %s | %s | %s | %s | %s | %s |\n' \
    "$run_utc" "$variant" "$slot" "$adb_col" "$left_col" "$fb_col" "$verdict" \
    "$images_col" "$report_dir/report.md"
printf '\nreport: %s\n' "$report_file"
printf 'index:  %s\n' "$index_file"
