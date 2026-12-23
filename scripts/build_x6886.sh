#!/usr/bin/env bash
set -Eeuo pipefail

# X6886 GKI build: original Google kernel commit + KernelSU-Next only.
# This script builds and checks KMI. It deliberately does NOT create a flashable
# boot.img until the complete stock module set and boot packaging inputs pass.

ROOT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
WORK_DIR="${WORK_DIR:-$ROOT_DIR/work}"
STOCK_INPUT_DIR="${STOCK_INPUT_DIR:?Set STOCK_INPUT_DIR to the extracted stock-input bundle}"
KERNEL_COMMIT="b575a0b6e6473964ce34c8c826208c18ca54c498"
MANIFEST_BRANCH="common-android16-6.12-2025-09"
KSU_REF="v3.0.0"
EXPECTED_RELEASE="6.12.38-android16-5-gb575a0b6e647-ab14355190-4k"
DIST_DIR="$ROOT_DIR/out-x6886/dist"
REPORT_DIR="$ROOT_DIR/out-x6886/report"

die() { echo "ERROR: $*" >&2; exit 1; }
need() { command -v "$1" >/dev/null 2>&1 || die "Missing command: $1"; }

need git
need repo
need curl
need python3
need sha256sum
need strings

[[ -s "$STOCK_INPUT_DIR/config.txt" ]] || die "Missing stock config.txt"
[[ -s "$STOCK_INPUT_DIR/Module.symvers" ]] || die "Missing stock Module.symvers"

mkdir -p "$WORK_DIR" "$DIST_DIR" "$REPORT_DIR"
FREE_KB="$(df -Pk "$WORK_DIR" | awk 'NR==2 {print $4}')"
(( FREE_KB > 50000000 )) || die "Need at least 50 GB free on the build filesystem; found $((FREE_KB / 1024 / 1024)) GB"

if [[ ! -d "$WORK_DIR/.repo" ]]; then
  repo init -u https://android.googlesource.com/kernel/manifest \
    -b "$MANIFEST_BRANCH" --depth=1
fi
repo -C "$WORK_DIR" sync -c -j4

git -C "$WORK_DIR/common" fetch --depth=1 origin "$KERNEL_COMMIT"
git -C "$WORK_DIR/common" checkout --detach "$KERNEL_COMMIT"
ACTUAL_KERNEL_COMMIT="$(git -C "$WORK_DIR/common" rev-parse HEAD)"
[[ "$ACTUAL_KERNEL_COMMIT" == "$KERNEL_COMMIT" ]] || die "Kernel commit mismatch: $ACTUAL_KERNEL_COMMIT"

# Use the upstream KSU-Next setup script from the pinned release. This only
# integrates KernelSU; no SUSFS patch or SUSFS repository is fetched or applied.
curl -fsSL "https://raw.githubusercontent.com/KernelSU-Next/KernelSU-Next/$KSU_REF/kernel/setup.sh" \
  -o "$WORK_DIR/ksu-next-setup.sh"
(
  cd "$WORK_DIR"
  bash ./ksu-next-setup.sh "$KSU_REF"
)

[[ -L "$WORK_DIR/common/drivers/kernelsu" ]] || die "KernelSU-Next integration symlink missing"
grep -Fq 'obj-$(CONFIG_KSU) += kernelsu/' "$WORK_DIR/common/drivers/Makefile" || die "KernelSU Makefile integration missing"
grep -Fq 'source "drivers/kernelsu/Kconfig"' "$WORK_DIR/common/drivers/Kconfig" || die "KernelSU Kconfig integration missing"

# Reuse the device's captured config as a Kleaf defconfig fragment, then enable
# the KSU kprobe backend. Refuse a config that explicitly enables SUSFS.
python3 - "$STOCK_INPUT_DIR/config.txt" "$WORK_DIR/common/x6886_stock_defconfig" <<'PY'
import re, sys
src, dst = sys.argv[1:]
text = open(src, encoding="utf-8", errors="replace").read()
for key in ("CONFIG_KSU", "CONFIG_KSU_KPROBE_HOOKS", "CONFIG_KPROBES", "CONFIG_KPROBE_EVENTS"):
    text = re.sub(r"(?m)^" + re.escape(key) + r"=.*\\n?", "", text)
for line in text.splitlines():
    if re.match(r"^CONFIG_(?:SUSFS|KSU_SUSFS)=y$", line):
        raise SystemExit("Stock config enables SUSFS; refusing a SUSFS build.")
text = text.rstrip() + "\\n\\n# KernelSU-Next (no SUSFS)\\n"
text += "CONFIG_KSU=y\\nCONFIG_KSU_KPROBE_HOOKS=y\\nCONFIG_KPROBES=y\\nCONFIG_KPROBE_EVENTS=y\\n"
open(dst, "w", encoding="utf-8").write(text)
PY

# Kleaf's command-line defconfig fragment must be exported from //common.
if ! grep -Fq 'exports_files(["x6886_stock_defconfig"])' "$WORK_DIR/common/BUILD.bazel"; then
  printf '\nexports_files(["x6886_stock_defconfig"])\n' >> "$WORK_DIR/common/BUILD.bazel"
fi

# Build with the toolchain pinned by the Android kernel manifest/Kleaf workspace.
(
  cd "$WORK_DIR"
  tools/bazel run \
    --defconfig_fragment=//common:x6886_stock_defconfig \
    //common:kernel_aarch64_dist -- --destdir="$DIST_DIR"
) 2>&1 | tee "$REPORT_DIR/kleaf-build.log"

IMAGE="$DIST_DIR/Image"
[[ -s "$IMAGE" ]] || die "Kleaf completed but dist/Image is missing"
strings "$IMAGE" | grep -Fq "$EXPECTED_RELEASE" || die "Built Image does not contain expected release string: $EXPECTED_RELEASE"

NEW_SYMVERS="$(find "$DIST_DIR" "$WORK_DIR" -type f -name Module.symvers -not -path '*/.repo/*' -not -path '*/bazel-*/*' | head -n1)"
[[ -n "$NEW_SYMVERS" && -s "$NEW_SYMVERS" ]] || die "Could not locate generated Module.symvers"

python3 - "$STOCK_INPUT_DIR/Module.symvers" "$NEW_SYMVERS" "$REPORT_DIR/kmi-compare.txt" <<'PY'
import sys
stock_path, new_path, report_path = sys.argv[1:]
def read(path):
    result = {}
    with open(path, encoding="utf-8", errors="replace") as f:
        for line in f:
            p = line.split()
            if len(p) >= 2:
                result[p[1]] = p[0].lower()
    return result
stock, new = read(stock_path), read(new_path)
missing = sorted(set(stock) - set(new))
changed = sorted(k for k in stock.keys() & new.keys() if stock[k] != new[k])
lines = [
    f"Stock exported symbols: {len(stock)}",
    f"New exported symbols: {len(new)}",
    f"Missing stock symbols: {len(missing)}",
    f"Changed CRCs: {len(changed)}",
    f"module_layout stock CRC: {stock.get('module_layout', 'MISSING')}",
    f"module_layout new CRC: {new.get('module_layout', 'MISSING')}",
]
if missing:
    lines += ["", "MISSING:", *missing[:200]]
if changed:
    lines += ["", "CRC CHANGES:", *(f"{k}: {stock[k]} -> {new[k]}" for k in changed[:200])]
open(report_path, "w").write("\\n".join(lines) + "\\n")
if "module_layout" not in stock or "module_layout" not in new or stock["module_layout"] != new["module_layout"] or missing or changed:
    print("\\n".join(lines))
    raise SystemExit("KMI gate FAILED")
print("\\n".join(lines))
PY

cat > "$REPORT_DIR/build-identity.txt" <<EOF
Device: Infinix X6886 / MT6789
Kernel commit: $ACTUAL_KERNEL_COMMIT
Manifest branch: $MANIFEST_BRANCH
KernelSU-Next ref: $KSU_REF
Expected kernel release: $EXPECTED_RELEASE
SUSFS: excluded
Image: $IMAGE
Generated Module.symvers: $NEW_SYMVERS
EOF

echo "KERNEL_BUILD_AND_KMI_GATE=PASS" | tee "$REPORT_DIR/status.txt"
echo "No boot.img was packaged: complete vendor_dlkm + system_dlkm module compatibility and stock boot repacking are separate gates."
