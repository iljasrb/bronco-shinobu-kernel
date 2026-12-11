#!/usr/bin/env python3
from pathlib import Path
import gzip
import os
import shutil
import subprocess
import tempfile
import textwrap
import zipfile

repo = Path(__file__).resolve().parents[1]


def run(*args, ok=True, **kwargs):
    result = subprocess.run(args, capture_output=True, text=True, timeout=30, **kwargs)
    assert (result.returncode == 0) == ok, result.stdout + result.stderr
    return result.stdout.strip()


with tempfile.TemporaryDirectory(prefix="shinobu-build-") as temporary:
    root = Path(temporary)
    (root / "scripts").mkdir()
    (root / "patches").mkdir()
    shutil.copy2(repo / "sources.env", root)
    for name in ("refresh-susfs.sh", "apply-patches.sh", "make-anykernel3.sh",
                 "anykernel3.sh.in"):
        shutil.copy2(repo / "scripts" / name, root / "scripts")
    upstream = root / "upstream"
    hooks = upstream / "50_add_susfs_in_gki-android13-5.10.patch"
    upstream.mkdir()
    hooks.write_text("diff --git a/example b/example\n--- a/example\n+++ b/example\n"
                     "@@ -1 +1 @@\n-old\n+new\n")
    for name in ("fs/susfs.c", "include/linux/susfs.h", "include/linux/susfs_def.h"):
        file = upstream / name
        file.parent.mkdir(parents=True, exist_ok=True)
        file.write_text("test source\n")
    mock_bin = root / "bin"
    mock_bin.mkdir()
    curl = mock_bin / "curl"
    curl.write_text('''#!/bin/sh
while [ "$#" -gt 0 ]; do
    case "$1" in
        -o) output="$2"; shift ;;
        */kernel_patches/*) url="$1" ;;
    esac
    shift
done
cp "$TEST_UPSTREAM/${url##*/kernel_patches/}" "$output"
''')
    curl.chmod(0o755)
    env = dict(os.environ, PATH=f"{mock_bin}:{os.environ['PATH']}", TEST_UPSTREAM=str(upstream))
    refresh = str(root / "scripts/refresh-susfs.sh")
    run("bash", refresh, "--check", env=env, ok=False)
    run("bash", refresh, env=env)
    patch = root / "patches/0001-susfs.patch"
    generated = patch.read_bytes()
    run("bash", refresh, "--check", env=env)
    run("bash", refresh, env=env)
    assert patch.read_bytes() == generated
    hooks.write_text("not a patch\n")
    run("bash", refresh, env=env, ok=False)
    assert patch.read_bytes() == generated

    kernel = root / "kernel"
    run("git", "init", "-q", str(kernel))
    (kernel / "example").write_text("old\n")
    apply = str(root / "scripts/apply-patches.sh")
    run("bash", apply)
    run("bash", apply)
    assert (kernel / "example").read_text() == "new\n"
    patch.write_bytes(generated.replace(b"# SUSFS_REVISION=", b"# WRONG_REVISION="))
    run("bash", apply, ok=False)
    assert (kernel / "example").read_text() == "new\n"

    # Test sparse source checkout and preservation of edits on failed fetches.
    seed = root / "seed"
    run("git", "init", "-q", str(seed))
    run("git", "-C", str(seed), "config", "uploadpack.allowFilter", "true")
    for name in ("clang-needed/bin/clang", "unused/bin/clang"):
        file = seed / name
        file.parent.mkdir(parents=True)
        file.write_text("compiler\n")
    run("git", "-C", str(seed), "add", ".")
    run("git", "-C", str(seed), "-c", "user.name=Test", "-c", "user.email=test@example.invalid",
        "commit", "-qm", "source")
    revision = run("git", "-C", str(seed), "rev-parse", "HEAD")
    sync = (repo / "sync-sources.sh").read_text()
    latest = sync.split("latest_revision() {", 1)[1].split("\nlatest_lineage_updates() {", 1)[0]
    for tag, annotated in (("lightweight", False), ("annotated", True)):
        args = ("-a", "-m", "tag") if annotated else ()
        run("git", "-C", str(seed), "-c", "user.name=Test", "-c", "user.email=test@example.invalid",
            "-c", "tag.gpgsign=false", "tag", *args, tag)
        script = 'latest_revision() {' + latest + '\nlatest_revision "$1" "$2"\n'
        assert run("bash", "-c", script, "test", seed.as_uri(), tag) == revision
    function = sync.split("prepare_repository() {", 1)[1].split('\nif [[ -n "$pull_target" ]]', 1)[0]
    script = ('set -euo pipefail\nroot_dir="$1"\nprepare_repository() {' + function +
              '\nprepare_repository tools/android-clang "$2" "$3" clang-needed\n')
    command = ("bash", "-c", script, "test", str(root), seed.as_uri(), revision)
    run(*command)
    checkout = root / "tools/android-clang"
    assert (checkout / "clang-needed/bin/clang").is_file()
    assert not (checkout / "unused").exists()
    compiler = checkout / "clang-needed/bin/clang"
    compiler.write_text("local edit\n")
    run(*command[:-1], "2" * 40, ok=False)
    assert compiler.read_text() == "local edit\n"
    run(*command)
    assert compiler.read_text() == "compiler\n"

    # Test AnyKernel3 packaging without downloading the upstream template.
    out = root / "out"
    kernel_image = out / "arch/arm64/boot/Image"
    kernel_image.parent.mkdir(parents=True)
    kernel_image.write_bytes(b"fake kernel image\n")
    kernel_release = out / "include/config/kernel.release"
    kernel_release.parent.mkdir(parents=True)
    kernel_release.write_text("5.10.269-android12-0-g0e4b4e9fccd7-dirty\n")
    ak3 = root / "AnyKernel3"
    (ak3 / "META-INF/com/google/android").mkdir(parents=True)
    (ak3 / "tools").mkdir()
    update_binary = ak3 / "META-INF/com/google/android/update-binary"
    update_binary.write_text("#!/bin/sh\nchmod -R 755 tools bin;\n")
    update_binary.chmod(0o755)
    for name in ("ak3-core.sh", "magiskboot", "busybox"):
        file = ak3 / "tools" / name
        file.write_text("# fake tool\n")
        file.chmod(0o755)
    (ak3 / "anykernel.sh").write_text("upstream template is replaced\n")
    zip_path = out / "test-anykernel3.zip"
    env = dict(os.environ, OUT_DIR=str(out), ANYKERNEL3_DIR=str(ak3),
               KERNEL_IMAGE=str(kernel_image), KERNEL_RELEASE_FILE=str(kernel_release),
               OUTPUT_ANYKERNEL3_ZIP=str(zip_path))
    package = str(root / "scripts/make-anykernel3.sh")
    run("bash", package, env=env)
    generated = zip_path.read_bytes()
    with zipfile.ZipFile(zip_path) as archive:
        assert "Image" in archive.namelist()
        assert "anykernel.sh" in archive.namelist()
        assert "version" in archive.namelist()
        assert "shinobu-info.txt" in archive.namelist()
        script = archive.read("anykernel.sh").decode()
        assert "device.name1=bronco" in script
        assert "BLOCK=boot;" in script
        assert "IS_SLOT_DEVICE=1;" in script
        assert "5.10.269-android12-0-g0e4b4e9fccd7-dirty" in script
        assert "Package build: LineageOS " in script
        assert "@PROJECT_VERSION@" not in script
        assert "@KERNEL_RELEASE@" not in script
        assert "@LINEAGEOS_BUILD@" not in script
        assert "NO_MAGISK_CHECK=1;" in script
        info = archive.getinfo("META-INF/com/google/android/update-binary")
        assert (info.external_attr >> 16) & 0o777 == 0o755
    run("bash", package, env=env)
    assert zip_path.read_bytes() == generated
    core = ak3 / "tools/ak3-core.sh"
    core.write_text("# fake tool\n[ $? == 1 ] && splitfail=1;\n")
    run("bash", package, env=env, ok=False)
    assert zip_path.read_bytes() == generated
    core.write_text("# fake tool\n")
    update_binary.write_text("#!/bin/sh\n")
    run("bash", package, env=env, ok=False)
    assert zip_path.read_bytes() == generated

    workflow = (repo / ".github/workflows/build.yml").read_text()
    assert "\n  tag:" not in workflow and "git push" not in workflow
    assert "fetch-depth: 0" in workflow
    assert "branches: [main, dev, experimental]" in workflow and "    paths:" not in workflow
    assert "    tags:" not in workflow
    publish = workflow.split("\n  publish:\n", 1)[1]
    assert "    if: needs.build.outputs.release == 'true'\n" in publish
    assert "          path: out\n" not in publish
    assert "            inputs/boot.img\n" in workflow
    assert "            out/.config\n" in workflow and "include-hidden-files: true" in workflow
    assert "out/shinobu-kernel-*-anykernel3.zip\n" in workflow
    assert "out/shinobu-kernel-*-anykernel3.zip\n" in workflow
    assert "body_path: out/release-notes.md\n" in workflow
    assert "INFO.md" not in workflow and ".img.sha" not in workflow
    update_workflow = (repo / ".github/workflows/update.yml").read_text()
    assert "name: update source pins" in update_workflow
    assert "./sync-sources.sh --pull-latest all --pins-only" in update_workflow
    assert "./scripts/refresh-susfs.sh" in update_workflow
    assert "patches/0001-susfs.patch" in update_workflow
    assert "automation/source-update" in update_workflow
    assert "lineage-update" not in update_workflow
    assert "out/shinobu-kernel-*-anykernel3.zip\n" in update_workflow
    assert "out/release-notes.md\n" in update_workflow
    step = workflow.split("      - name: Load project version\n", 1)[1].split("\n      - name:", 1)[0]
    step = textwrap.dedent(step.split("run: |\n", 1)[1])
    run("git", "init", "-q", str(root))
    run("git", "-C", str(root), "config", "user.name", "Test")
    run("git", "-C", str(root), "config", "user.email", "test@example.invalid")
    (root / "sources.env").write_text('PROJECT_VERSION="0.2.2"\n')
    run("git", "-C", str(root), "add", "sources.env")
    run("git", "-C", str(root), "commit", "-qm", "version")
    output = root / "github_output"
    env = dict(os.environ, GITHUB_REF="refs/heads/main", GITHUB_OUTPUT=str(output))
    output.write_text("")
    run("bash", "-c", step, cwd=root, env=env)
    assert "version=0.2.2" in output.read_text() and "release=true" in output.read_text()
    run("git", "-c", "tag.gpgsign=false", "-C", str(root), "tag", "v0.2.2")
    output.write_text("")
    run("bash", "-c", step, cwd=root, env=env)
    assert "release=false" in output.read_text()
    output.write_text("")
    run("bash", "-c", step, cwd=root, env=dict(env, GITHUB_REF="refs/heads/dev"))
    assert "release=false" in output.read_text()

    build = (repo / "scripts/build-kernel.sh").read_text()
    guard = ('for option in ' +
             build.split('for option in ', 1)[1].split('\ndone\n', 1)[0] + '\ndone\n')
    config = ["CONFIG_KSU=y", "CONFIG_KSU_SUSFS=y", "CONFIG_KEYS=y", "CONFIG_NOMOUNT=y",
              "CONFIG_WQ_POWER_EFFICIENT_DEFAULT=y", "CONFIG_TCP_CONG_BBR3=y",
              "CONFIG_DEFAULT_BBR3=y", "CONFIG_MQ_IOSCHED_ADIOS=y", "CONFIG_NTSYNC=y",
              "CONFIG_CPU_FREQ_GOV_REFLEX=y", "CONFIG_SYSVIPC=y",
              "CONFIG_POSIX_MQUEUE=y", "CONFIG_PID_NS=y", "CONFIG_IPC_NS=y",
              "CONFIG_USER_NS=y", "CONFIG_CIFS=y", "CONFIG_NFS_FS=y",
              "CONFIG_SQUASHFS=y", "CONFIG_OVERLAY_FS_INDEX=y",
              "CONFIG_OVERLAY_FS_METACOPY=y", "CONFIG_OVERLAY_FS_REDIRECT_DIR=y",
              "CONFIG_SCHED_BORE=y", "CONFIG_NETFILTER_XT_TARGET_HL=y",
              "CONFIG_NET_SCH_CAKE=y", "CONFIG_IP_NF_TARGET_TTL=y",
              "CONFIG_IP6_NF_TARGET_HL=y", "CONFIG_NETFILTER_XT_SET=y"]
    for missing in (None, *config):
        (root / ".config").write_text("\n".join(line for line in config if line != missing) + "\n")
        run("bash", "-c", 'set -eu; out_dir="$1"; ' + guard, "test", str(root), ok=missing is None)

    packaging = (repo / "scripts/make-boot-image.sh").read_text()
    extract = packaging.split("input_kernel_release=", 1)[1].split("<<'PY'\n", 1)[1].split("\nPY\n", 1)[0]
    raw = b"prefix Linux version 5.10.123-test (builder) suffix"
    for data in (raw, gzip.compress(raw)):
        image = root / "image"
        image.write_bytes(data)
        assert run("python3", "-c", extract, str(image)) == "5.10.123-test"
    image.write_bytes(b"invalid kernel")
    run("python3", "-c", extract, str(image), ok=False)

    build_script = (repo / "build.sh").read_text()
    assert '"$script_dir/make-anykernel3.sh"' in build_script
    assert 'release_name-anykernel3.zip' in build_script
    manifest = (repo / "sources.env").read_text()
    assert "ANYKERNEL3_REVISION=" in manifest
    assert "ANYKERNEL3_DIRECTORY=" in manifest
    sync_text = (repo / "sync-sources.sh").read_text()
    assert "anykernel3" in sync_text
    assert 'prepare_repository "$ANYKERNEL3_DIRECTORY"' in sync_text

print("PASS: SUSFS reproduction, pin guard, sparse checkout, dev CI, release bumps, "
      "AnyKernel3 packaging and gzip kernels")
