#!/usr/bin/env bash
set -Eeuo pipefail

ROOT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
WORK_DIR="${WORK_DIR:-$ROOT_DIR/work}"
STOCK_INPUT_DIR="${STOCK_INPUT_DIR:?Set STOCK_INPUT_DIR to extracted stock inputs}"
KERNEL_COMMIT="b575a0b6e6473964ce34c8c826208c18ca54c498"
MANIFEST_BRANCH="common-android16-6.12-2025-09"
KSU_REF="v3.4.2"
EXPECTED_RELEASE="6.12.38-android16-5-gb575a0b6e647-ab14355190-4k"
DIST_DIR="$ROOT_DIR/out-x6886/dist"
REPORT_DIR="$ROOT_DIR/out-x6886/report"

die() { echo "ERROR: $*" >&2; exit 1; }
for c in git repo curl python3 sha256sum strings awk; do command -v "$c" >/dev/null 2>&1 || die "Missing command: $c"; done
[[ -s "$STOCK_INPUT_DIR/config.txt" ]] || die "Missing stock config.txt"
[[ -s "$STOCK_INPUT_DIR/Module.symvers" ]] || die "Missing stock Module.symvers"

mkdir -p "$WORK_DIR" "$DIST_DIR" "$REPORT_DIR"
FREE_KB="$(df -Pk "$WORK_DIR" | awk 'NR==2 {print $4}')"
(( FREE_KB > 50000000 )) || die "At least 50 GB free space required."

cd "$WORK_DIR"
if [[ ! -d .repo ]]; then
  repo init -u https://android.googlesource.com/kernel/manifest -b "$MANIFEST_BRANCH" --depth=1
fi
repo sync -c -j4

git -C common fetch --depth=1 https://android.googlesource.com/kernel/common "$KERNEL_COMMIT"
git -C common checkout --detach "$KERNEL_COMMIT"
ACTUAL_KERNEL_COMMIT="$(git -C common rev-parse HEAD)"
[[ "$ACTUAL_KERNEL_COMMIT" == "$KERNEL_COMMIT" ]] || die "Kernel source commit mismatch."

# KernelSU-Next integration per upstream instructions, pinned to v3.4.2.
# No SUSFS repository, patch series, or SUSFS configuration is applied.
curl -fsSL "https://raw.githubusercontent.com/KernelSU-Next/KernelSU-Next/$KSU_REF/kernel/setup.sh" |
  (cd common && bash -s "$KSU_REF")

[[ -L common/drivers/kernelsu ]] || die "KernelSU-Next symlink missing"
grep -Fq 'obj-$(CONFIG_KSU) += kernelsu/' common/drivers/Makefile || die "KernelSU Makefile entry missing"
grep -Fq 'source "drivers/kernelsu/Kconfig"' common/drivers/Kconfig || die "KernelSU Kconfig entry missing"

# Install the X6886 passive diagnostics overlay (aggregate RAM + read-only
# touchscreen event trace). It never reads app memory or injects/redirects input.
mkdir -p common/drivers/misc/x6886_diag
cp "$ROOT_DIR/kernel-overlay/drivers/misc/x6886_diag/Kconfig" common/drivers/misc/x6886_diag/Kconfig
cp "$ROOT_DIR/kernel-overlay/drivers/misc/x6886_diag/Makefile" common/drivers/misc/x6886_diag/Makefile
cp "$ROOT_DIR/kernel-overlay/drivers/misc/x6886_diag/x6886_diag.c" common/drivers/misc/x6886_diag/x6886_diag.c
grep -Fq 'source "drivers/misc/x6886_diag/Kconfig"' common/drivers/misc/Kconfig ||
  printf '\nsource "drivers/misc/x6886_diag/Kconfig"\n' >> common/drivers/misc/Kconfig
grep -Fq 'obj-$(CONFIG_X6886_DIAG) += x6886_diag/' common/drivers/misc/Makefile ||
  printf '\nobj-$(CONFIG_X6886_DIAG) += x6886_diag/\n' >> common/drivers/misc/Makefile

python3 - "$STOCK_INPUT_DIR/config.txt" "$WORK_DIR/common/x6886_stock_defconfig" <<'PY'
import re, sys
src, dst = sys.argv[1:]
text = open(src, encoding="utf-8", errors="replace").read()
for key in ("CONFIG_KSU",):
    text = re.sub(r"(?m)^" + re.escape(key) + r"=.*(?:\n|$)", "", text)
if re.search(r"(?m)^CONFIG_(?:SUSFS|KSU_SUSFS)=y$", text):
    raise SystemExit("Stock config contains an enabled SUSFS option; refusing.")
text = text.rstrip() + "\n\n# KernelSU-Next only; SUSFS intentionally excluded\n"
text += "CONFIG_KSU=y\\nCONFIG_X6886_DIAG=y\\n"
open(dst, "w", encoding="utf-8").write(text)
PY

# Register the local defconfig fragment for Kleaf.
grep -Fq 'exports_files(["x6886_stock_defconfig"])' common/BUILD.bazel ||
  printf '\nexports_files(["x6886_stock_defconfig"])\n' >> common/BUILD.bazel

(
  cd "$WORK_DIR"
  tools/bazel run --defconfig_fragment=//common:x6886_stock_defconfig \
    //common:kernel_aarch64_dist -- --destdir="$DIST_DIR"
) 2>&1 | tee "$REPORT_DIR/kleaf-build.log"

IMAGE="$DIST_DIR/Image"
[[ -s "$IMAGE" ]] || die "Kleaf did not produce dist/Image."
strings "$IMAGE" | grep -Fq "$EXPECTED_RELEASE" || die "Built image release string mismatch."

NEW_SYMVERS="$(find "$DIST_DIR" -type f -name Module.symvers -print -quit)"
if [[ -z "$NEW_SYMVERS" ]]; then
  NEW_SYMVERS="$(find "$WORK_DIR" -type f -name Module.symvers -not -path '*/.repo/*' -not -path '*/bazel-*/*' -print -quit)"
fi
[[ -s "$NEW_SYMVERS" ]] || die "Generated Module.symvers not found."

python3 - "$STOCK_INPUT_DIR/Module.symvers" "$NEW_SYMVERS" "$REPORT_DIR/kmi-compare.txt" <<'PY'
import sys
stock_path, new_path, report_path = sys.argv[1:]
def read(path):
    d = {}
    with open(path, encoding="utf-8", errors="replace") as f:
        for line in f:
            p = line.split()
            if len(p) >= 2:
                d[p[1]] = p[0].lower()
    return d
stock, new = read(stock_path), read(new_path)
missing = sorted(set(stock) - set(new))
changed = sorted(k for k in stock.keys() & new.keys() if stock[k] != new[k])
lines = [
    f"Stock symbols: {len(stock)}",
    f"Built symbols: {len(new)}",
    f"Missing stock symbols: {len(missing)}",
    f"CRC differences: {len(changed)}",
    f"Stock module_layout: {stock.get('module_layout', 'MISSING')}",
    f"Built module_layout: {new.get('module_layout', 'MISSING')}",
]
if missing: lines += ["", "MISSING SYMBOLS:", *missing[:200]]
if changed: lines += ["", "CRC DIFFERENCES:", *(f"{k}: {stock[k]} -> {new[k]}" for k in changed[:200])]
open(report_path, "w").write("\n".join(lines) + "\n")
if (not stock.get("module_layout") or stock.get("module_layout") != new.get("module_layout")
        or missing or changed):
    print("\n".join(lines))
    raise SystemExit("KMI comparison failed; do not package.")
print("\n".join(lines))
PY

cat > "$REPORT_DIR/build-identity.txt" <<EOF
Device: Infinix X6886 / MT6789
Kernel commit: $ACTUAL_KERNEL_COMMIT
Manifest branch: $MANIFEST_BRANCH
KernelSU-Next: $KSU_REF
Expected release: $EXPECTED_RELEASE
SUSFS: excluded
Kernel image: $IMAGE
Module.symvers: $NEW_SYMVERS
EOF

echo "KERNEL_BUILD_AND_BASE_KMI_GATE=PASS" | tee "$REPORT_DIR/status.txt"
echo "BOOT_PACKAGING=NOT_RUN"
echo "Full vendor_dlkm/system_dlkm module compatibility and stock boot repacking remain separate gates."
