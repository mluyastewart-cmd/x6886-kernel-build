# Infinix Hot 60 Pro+ X6886 — Device and Kernel Details

This document records the device and stock-kernel information supplied for the X6886 kernel-build project. Values described as "reported" come from the device information and files shared for this project; they should be rechecked against the actual device before flashing any image.

## Device identity

- Device: Infinix Hot 60 Pro+
- Model: X6886
- SoC: MediaTek MT6789
- Marketing SoC name reported: MediaTek Helio G200
- CPU/kernel architecture: ARM64 (AArch64)
- Android version: Android 16

## Stock kernel identity

- Linux kernel version: 6.12.38
- Full stock kernel release string:
  `6.12.38-android16-5-gb575a0b6e647-ab14355190-4k`
- Android common kernel repository: https://android.googlesource.com/kernel/common
- Source commit:
  `b575a0b6e6473964ce34c8c826208c18ca54c498`
- Android common branch/tag context supplied:
  `android16-6.12-2025-09_r8`
- Manifest branch context supplied:
  `common-android16-6.12-2025-09`

## Toolchain and build environment

- Original compiler: Android Clang 19.0.1
- Clang build identifier: `14043575`
- Clang prebuilts revision: `r536225`
- `CONFIG_CLANG_VERSION=190001`
- Linker: LLD 19.0.1
- Rust: 1.82.0
- Original build features reported: PGO, BOLT, LTO and MLGO
- Build runner used for the project: GitHub Actions, `ubuntu-24.04`, x86_64
- Runner resources reported: 4 CPU cores and approximately 15 GiB RAM

## Kernel configuration and module compatibility

- Stock kernel config file supplied at build time: `stock-inputs/config.txt`
- Original device-side config location reported: `/sdcard/Download/config.txt`
- Config size reported: 220,160 bytes
- `CONFIG_MODULES=y`
- Module versioning enabled, including extended modversions
- Module signing enabled
- CFI Clang enabled
- Kprobes and kprobe events enabled
- Stock KMI/module-layout CRC reported: `0xe976b219`
- Stock module symbol data supplied as: `stock-inputs/Module.symvers`
- Stock vendor-module vermagic reported:
  `6.12.38-android16-5-gcc51d883045d-4k SMP preempt mod_unload modversions aarch64`

## Touchscreen information

- Touchscreen driver/device label reported: `mtk-tpd`
- Input event node reported: `/dev/input/event4`
- The project’s diagnostic overlay is intended to observe Linux multitouch events such as tracking IDs, X/Y positions, pressure and touch state. The event node and event capabilities must be verified on the running device.

## Stock image files supplied for the project

The following stock partitions/images were supplied or described during the build preparation:

| Image | Reported details |
|---|---|
| `boot.img` | 64 MiB; Android boot image header v4; kernel payload approximately 18.9 MB; reported ramdisk size 0 |
| `vendor_boot.img` | 64 MiB; vendor boot header v4; 4096-byte pages; vendor ramdisk reported as LZ4-compressed, with approximately 32.9 MB compressed payload |
| `dtbo.img` | 8 MiB; one device-tree overlay reported |
| `vbmeta.img` | Approximately 12 KiB; AVB metadata |
| `vendor_dlkm.img` | Supplied for vendor kernel-module inspection and compatibility analysis |

These are stock reference images, not modified outputs. Preserve the original images and verify exact headers, sizes, compression and AVB relationships before any repacking or flashing.

## Vendor/module observations

- Vendor partition/module data identifies the platform as Transsion / MediaTek MT6789.
- Example modules observed in the supplied vendor module data include `mtk_qos.ko`, `zsmalloc.ko` and `mtk_gpu_hal.ko`.
- The official X6886 kernel source was reported as not publicly available at the time of investigation.
- Community/device-tree research references supplied:
  - https://github.com/OpenSource-Infinix/android
  - https://github.com/rey-early/device_infinix_X6886
  - https://github.com/transsion-mt6789-recovery/twrp-device_infinix_Infinix-X6886

## Kernel modification target for this repository

- Base: the stock-matching Android common kernel source commit listed above.
- Root solution: KernelSU-Next v3.4.2.
- SUSFS: intentionally excluded; the device owner plans to handle it separately.
- Build target: ARM64 X6886 kernel distribution, with stock config and strict module/KMI compatibility checks.
- The diagnostic overlay source in `kernel-overlay/drivers/misc/x6886_diag/` is intended to provide aggregate system RAM/swap diagnostics and passive touchscreen event observation. It does not, by itself, read a game's private process memory or redirect/inject touchscreen input.

## Important validation note

This file is a record of supplied device/build details, not proof that a modified kernel or boot image has been successfully built. Do not flash a generated image unless its build succeeds, its kernel/module compatibility checks pass, its boot-image packaging is verified against the original partition format, and the image is tested for the target device.
