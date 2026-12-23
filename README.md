# X6886 original-GKI build (KernelSU-Next, no SUSFS)

This repository contains a **build-and-preliminary-KMI-check** script for the
Infinix HOT 60 Pro+ (X6886 / MT6789). It is pinned to the device's supplied
kernel commit and does not switch to the separate Rival Abadi kernel fork.

## Pinned inputs

- Kernel common commit: `b575a0b6e6473964ce34c8c826208c18ca54c498`
- Manifest branch: `common-android16-6.12-2025-09`
- Expected release string: `6.12.38-android16-5-gb575a0b6e647-ab14355190-4k`
- KernelSU-Next: `v3.4.2`
- SUSFS: **not integrated** (no SUSFS patch tree or SUSFS configuration is applied)

Kleaf syncs the matching Android build workspace and uses its pinned prebuilt
toolchain. Do not download an unrelated Clang archive and substitute it.

## Build on Ubuntu 24.04 x86_64

Recommended: at least 16 vCPU, 32 GB RAM, and 100 GB free disk. The script
refuses to start with less than 50 GB free.

Install prerequisites:

```bash
sudo apt-get update
sudo apt-get install -y git curl python3 python3-venv python3-pip   build-essential bc bison flex libssl-dev libelf-dev   libncurses-dev rsync unzip zip zstd lz4 xz-utils   openssl pahole dwarves perl rsync
mkdir -p "$HOME/bin"
curl -fsSL https://storage.googleapis.com/git-repo-downloads/repo -o "$HOME/bin/repo"
chmod 0755 "$HOME/bin/repo"
export PATH="$HOME/bin:$PATH"
```

Download the stock-input bundle attached in the ChatGPT conversation to the VM,
then run:

```bash
mkdir -p "$HOME/x6886"
tar -xzf x6886-stock-inputs-partial.tar.gz -C "$HOME/x6886"
git clone https://github.com/mluyastewart-cmd/x6886-kernel-build.git "$HOME/x6886/build"
cd "$HOME/x6886/build"
export PATH="$HOME/bin:$PATH"
STOCK_INPUT_DIR="$HOME/x6886/x6886-stock-inputs" ./scripts/build_x6886.sh
```

The bundle's SHA-256 is:

```
878dc2b62a84548bdb1b71f5ef16e36181595aef3cfd24f06149e3d381bc058c
```

Verify it before extraction:

```bash
echo '4c8bf158957f3e77dae6e7a0b979519f600fb9684f859f14349c6702b5865224  x6886-stock-inputs-partial.tar.gz' | sha256sum -c -
```

## What the script currently does

1. Initializes the Android kernel manifest workspace.
2. Checks out the exact supplied kernel commit.
3. Integrates KernelSU-Next at the pinned release tag.
4. Applies the supplied kernel config as a Kleaf defconfig fragment and enables
   the built-in X6886 diagnostics overlay (aggregate RAM statistics and passive
   touchscreen multitouch-event tracing).
5. Builds the arm64 kernel distribution with Kleaf.
6. Checks the expected kernel release string.
7. Performs a strict preliminary comparison of stock and generated
   `Module.symvers` entries and CRCs.

A non-zero result from the KMI comparison is a hard failure. Do not weaken the
comparison to make a build pass.

## X6886 diagnostics overlay

When `CONFIG_X6886_DIAG=y` is built successfully, the kernel registers `/dev/x6886_diag`.
The node is created with mode `0600` (root-only). Its ioctl reports aggregate
system RAM/swap counters; reads return passive touchscreen events including
`ABS_MT_SLOT`, `ABS_MT_TRACKING_ID`, `ABS_MT_POSITION_X/Y`, pressure and
`BTN_TOUCH`, with monotonic timestamps. This is diagnostic telemetry only: it
does not read another app's private memory, infer game targets, synthesize
input, or move/redirect a finger. Device-specific runtime availability still
needs verification on the phone.

## Important limitations

This is **not yet a flashable boot-image pipeline**. The stock-input bundle
contains `boot.img`, `vendor_boot.img`, and `vendor_dlkm.img`, but the
available Library set did not include `system_dlkm_b.img` or a complete
system_dlkm module inventory. It also has not yet completed the device-specific
vendor-module rebuild/import checks or boot-header/ramdisk repack validation.

The current script therefore stops after the kernel build and preliminary
KMI check. It does not emit a flashable `boot.img`. A successful kernel build
alone is not evidence that all stock vendor modules will load.

Before any flashable package is created, complete these gates:

- Determine whether this firmware has a system_dlkm partition and obtain its
  matching image/module inventory if present.
- Extract and inventory all modules from vendor_dlkm and system_dlkm.
- Rebuild/check the device and MediaTek module repositories at the supplied
  pinned commits against the newly built KMI.
- Check every module's vermagic, imported symbol CRCs, signature policy and
  loadability constraints.
- Repack using the exact stock boot header/command-line/page-size layout and
  independently inspect the output.

Keep the original boot, vendor_boot, dtbo and vbmeta images backed up. Unlocking
the bootloader commonly erases user data. Never flash an image until all gates
are complete and the exact device firmware/build fingerprint is confirmed.
