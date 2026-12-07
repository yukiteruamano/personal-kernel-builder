# Changelog

## 1.13

Fixed:

- `install` replaced the modules before copying the kernel files: a `/boot` that filled up
  left the new modules with the old kernel, which could not load them. Now everything is
  copied first and renamed at the end.
- The check that keeps downloads on kernel.org accepted any URL with `.kernel.org/` in
  its path.
- `uninstall --keep` could stop half way, with kernels removed and GRUB not regenerated:
  every kernel is checked before any is removed.
- A build that failed left the module signing key in the build tree.

Changed:

- The kernel.org downloads, their keyring and the newest release seen moved from
  `/tmp/personal-kernel-builder-<user>/upstream` to `~/.cache/personal-kernel-builder`
  (`CACHE_DIR=`), so they survive a reboot. `clean` removes the old directory.
- With kernel.org sources, `build` compiles the release `config` downloaded instead of
  asking kernel.org again.
- `make` runs without the variables of the user's environment that change the build
  (`KBUILD_OUTPUT`, `LLVM`, `CROSS_COMPILE`, `KCFLAGS`...).
- A stalled download is given up after a minute, and the next run continues it.
- `grub.cfg` is replaced only if `grub-mkconfig` worked and the new kernel is its first
  entry; otherwise it and `/etc/default/grub` are left as they were.
- `install` and `check` refuse a GRUB older than 2.12, which ignores `GRUB_TOP_LEVEL`.
- `JOBS` defaults to `auto`: one job per CPU.
- `verify` checks every system battery, whatever its name, instead of `BAT0`.
- `CRITICAL_OPTIONS` and `VERIFY_MODULES` are validated: `CONFIG_XFS_FS=y` or `XFS_FS=Y`
  are errors, not options that never match.
- The script knows its version, the same as the SlackBuild's; the tests fail when they
  differ.
- The libraries are found under any prefix, not only `/usr`.

Added:

- `--version`.
- `--kernel-series S` and `KERNEL_SERIES=`: follow the newest release of a series, such as
  a longterm kernel.
- `clean [--all]`: remove the build tree and staged build, and the downloads.
- `updates`: say whether the sources are newer than the installed kernel.
- `diff RELEASE`: compare with the config of an installed kernel.
- `check` warns when Secure Boot is enabled.
- A man page, `personal-kernel-builder(8)`.

## 1.12

- `--upstream`, `--kernel-version V` and `KERNEL_SOURCE=`: build the latest stable release
  of kernel.org, verified by PGP signature and SHA-256.
- Only i386 and x86_64 are supported, and configs of other architectures are rejected.
- `install` copies under temporary names and checks the free space for the modules.
- `status` names the settings a package upgrade added.

## 1.11

- The package installs into `/usr/bin` and `/usr/share/personal-kernel-builder` instead of
  `/usr/local`.
