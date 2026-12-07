# personal-kernel-builder

Builds a personal kernel from Slackware's `kernel-source` (`/usr/src/linux`), or from the
latest stable release of kernel.org (`--upstream`), with a config kept in
`/etc/personal-kernel-builder`, and installs it as GRUB's default entry.

- `config`, `build`, `clean`, `diff`, `check`, `verify`, `status` and `updates` run
  without root, as the user named in `BUILDER=` (who owns `personal.config` and its
  backups; no extra group).
  Builds happen in a private copy of the sources under
  `/tmp/personal-kernel-builder-<user>` (`BUILD_ROOT=`), with a clean environment: `make`
  does not see `KBUILD_OUTPUT`, `LLVM`, `CROSS_COMPILE`, `KCFLAGS` and the like.
- `init`, `install`, `uninstall` and `adopt` need root. `install` only copies the
  staged build (root never runs `make` on a user's tree) and sets `GRUB_TOP_LEVEL`, which
  needs GRUB 2.12 or later. Nothing installed is replaced until every file is copied, and
  `grub.cfg` is replaced only by one that boots the new kernel first.
- Modules are signed with a key the kernel generates for each build; `build` deletes the
  private key once the modules are signed, so nothing else can be signed for that kernel
  (with `MODULE_SIG_FORCE` it loads only the modules built with it). Out-of-tree modules
  are therefore not supported.

## Layout

```
/usr/bin/personal-kernel-builder
/usr/share/personal-kernel-builder/*.sh
/usr/man/man8/personal-kernel-builder.8.gz
/etc/personal-kernel-builder/
  personal-kernel-builder.conf   settings (NAME=, JOBS=, ...)
  default.config                 copy of the config /boot/config points to
  default.origin                 which file that was
  personal.config                the config that gets built (BUILDER, 0644)
  backups/personal-<date>.config dated backups (KEEP_BACKUPS, default 7; BUILDER's directory,
                                 so root writes there only as BUILDER)
/var/lib/personal-kernel-builder/installed/<release>.info   kernels uninstall may remove
/var/log/personal-kernel-builder/                           root runs and build logs
/tmp/personal-kernel-builder-<user>/                        build tree and staged build
~/.cache/personal-kernel-builder/                           kernel.org downloads and keyring
```

## First setup

```
# as root
installpkg /tmp/personal-kernel-builder-<version>-noarch-1_pkb.txz
personal-kernel-builder init --name NAME --builder <user> --config seed/<config>
personal-kernel-builder adopt <release>     # an older personal kernel, so uninstall can remove it

# as <user>
personal-kernel-builder config olddefconfig
personal-kernel-builder check
personal-kernel-builder build

# as root (before rebooting, if /tmp does not survive it)
personal-kernel-builder install

# after rebooting into it
personal-kernel-builder verify
su -c 'personal-kernel-builder uninstall <old release>'   # once the new one boots fine
```

The packaged `personal-kernel-builder.conf` only requires `EFI_STUB=y MODULES=y MODULE_SIG`.
Add what your machine cannot boot without to `CRITICAL_OPTIONS`, and the modules `verify`
should find to `VERIFY_MODULES`: the repository README lists both for each seed config.
`check` also warns when Secure Boot is enabled: the kernel is not signed for it.

## Building the latest kernel.org release

`--upstream` builds the latest stable kernel of [kernel.org](https://kernel.org/) instead
of `/usr/src/linux`; a release candidate is never used. Everything else stays the same:

```
# as <user>
personal-kernel-builder config olddefconfig --upstream
personal-kernel-builder build --upstream

# as root, before rebooting
personal-kernel-builder install
```

| Option | Setting | Builds |
|---|---|---|
| `--upstream` | `KERNEL_SOURCE=upstream` | the latest stable release |
| `--kernel-series 6.12` | `KERNEL_SERIES=6.12` | the newest release of that series (a longterm kernel, say) |
| `--kernel-version 7.3.8` | | exactly that release |

With `KERNEL_SOURCE=upstream` in the settings no option is needed. Otherwise use the same
options for `config` and `build`.

`config` is the step that asks kernel.org for a newer release, and downloads it. `build`
compiles the release `config` left, without asking again, so a release published between
the two never changes what gets built. `updates` tells whether there is something newer
than the installed kernel, without downloading it:

```
personal-kernel-builder updates --upstream
```

`linux-<version>.tar.xz` is downloaded into `~/.cache/personal-kernel-builder`
(`CACHE_DIR=`) and unpacked only if all of this holds:

1. `sha256sums.asc` carries a good PGP signature of kernel.org's checksum autosigner.
2. The SHA-256 of the tarball is the one that signed file lists.
3. `linux-<version>.tar.sign` is a good PGP signature of the tarball by Linus Torvalds,
   Greg Kroah-Hartman or Sasha Levin.

The keys come from kernel.org's Web Key Directory into a keyring of the tool (never
`~/.gnupg`) and count only if their fingerprint is one of those fixed in
`lib/upstream.sh`. The three developer fingerprints are the ones
<https://www.kernel.org/signature.html> lists; kernel.org publishes the autosigner's key
only in its Web Key Directory, so that fingerprint is the one seen there.

A verified tarball is reused until a newer release appears; only one is kept. A download
that stalls is given up, and the next run continues it. Without network, the release
already downloaded is built. The list of releases is not signed, so a release older than
the newest one seen earlier is refused (`--kernel-version` builds it anyway): the cache
remembers it, which is why it must survive a reboot.

Needs `curl`, `gpg` (gnupg2), `xz`, `sha256sum` and `tar`; `check --upstream` looks for
them. kernel.org is never contacted as root.

## Freeing space

```
personal-kernel-builder clean          # your build tree and staged build
personal-kernel-builder clean --all    # and the kernel.org downloads
```

## Booting without initrd

With `USE_INITRD=no` (the default) the drivers of the root disk and filesystem must be
built in: list them as `NAME=y` in `CRITICAL_OPTIONS` (`BLK_DEV_NVME=y XFS_FS=y`, say), and
set `GRUB_DISABLE_LINUX_UUID=true` (`install --fix-grub-uuid` does it). With `--initrd`,
`install` runs `mkinitrd` for the filesystem type of `/`, still without a module list.

## Rebuilding the running release

Rebuilding the same sources with the same `NAME` gives the release that is running.
`install` refuses to replace it: every build signs its modules with a new key, so the
running kernel could not load any module until the reboot. Boot another kernel first
(Slackware's stays in GRUB), or pass `--force` and reboot right after `install`.

## Renaming the kernel

Change `NAME=` (or `init --name NEW`), then `build` and `install`: the name is part of
the release string compiled into the kernel and every module. Keep the old kernel until
the new one boots, then `uninstall` it.

## Building the package

From the repository root (the version is `VERSION` in the SlackBuild, and the same in the
script, which `personal-kernel-builder --version` prints; the tests fail when they differ):

```
su -c 'make package'      # writes /tmp/personal-kernel-builder-<version>-noarch-1_pkb.txz
```

Since 1.11 the package installs into `/usr/bin` and `/usr/share/personal-kernel-builder`
instead of `/usr/local`; `upgradepkg` removes the old files.

To upgrade, rebuild the package and run `upgradepkg` on it as root. Your
`personal-kernel-builder.conf` is kept, and the packaged one stays next to it as
`personal-kernel-builder.conf.new` when they differ: `status` names the settings it adds
(`KERNEL_SERIES` and `CACHE_DIR` in 1.13), which work with their defaults until you copy
them over. [CHANGELOG.md](../CHANGELOG.md) lists what each version changes.

## Tests

From the repository root:

```
make check      # bash -n, shellcheck, unit and completion tests (make help lists the rest)
```

The unit tests are in `tests/unit/`, one file per area. `tests/e2e.sh` downloads the
latest stable kernel and builds it for real; it needs root, a toolchain and several
minutes, so only CI runs it, in a container.

## Shell completion

The package installs completion for bash (`/usr/share/bash-completion/completions/`) and
zsh (`/usr/share/zsh/site-functions/_personal-kernel-builder`). In zsh it needs
`compinit` in `~/.zshrc`; after installing, open a new shell or run `rm -f ~/.zcompdump*;
compinit`.
