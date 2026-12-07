#!/bin/bash
# End-to-end test: build the latest stable kernel of kernel.org with the tool, for real,
# and rehearse its installation with --dry-run.
# It needs root (it creates a user and /etc/personal-kernel-builder), network, a kernel
# toolchain and several minutes, so it only runs in a throwaway container, as CI does.
# Usage: PKB_E2E=yes tests/e2e.sh
set -Eeuo pipefail

TEST_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
ETC_DIR=/etc/personal-kernel-builder
BUILDER=pkb-e2e
NAME=e2e

# die MESSAGE: print an error to stderr and exit non-zero
die() {
	echo "error: $*" >&2
	exit 1
}

# as_builder CMD...: run CMD as BUILDER, with its own home (the downloads go to ~/.cache)
as_builder() {
	env HOME="/home/$BUILDER" USER="$BUILDER" LOGNAME="$BUILDER" \
		setpriv --reuid="$BUILDER" --regid="$BUILDER" --init-groups -- "$@"
}

[[ ${PKB_E2E:-} == yes ]] || die "this test changes the system: run it in a throwaway container, with PKB_E2E=yes"
[[ $EUID -eq 0 ]] || die "run as root: it creates the user $BUILDER and $ETC_DIR"
[[ ! -e $ETC_DIR ]] || die "$ETC_DIR exists: this is not a throwaway system"

# A copy every user can read, wherever the repository was checked out
TOOL_DIR=$(mktemp -d)
cp -R -- "$TEST_DIR/.." "$TOOL_DIR/tool"
chmod -R a+rX "$TOOL_DIR"
TOOL=$TOOL_DIR/tool/personal-kernel-builder

id -u "$BUILDER" >/dev/null 2>&1 || useradd --create-home "$BUILDER"
install -d -m 0755 "$ETC_DIR"
install -d -m 0755 -o "$BUILDER" "$ETC_DIR/backups"
cat >"$ETC_DIR/personal-kernel-builder.conf" <<EOF
NAME=$NAME
BUILDER=$BUILDER
KERNEL_SOURCE=upstream
CRITICAL_OPTIONS=MODULES=y MODULE_SIG DUMMY=m
EOF
# A fragment: olddefconfig fills in the defaults, which make a small kernel with one module
cat >"$ETC_DIR/personal.config" <<'EOF'
CONFIG_64BIT=y
CONFIG_MODULES=y
CONFIG_MODULE_SIG=y
CONFIG_MODULE_SIG_ALL=y
CONFIG_NET=y
CONFIG_NETDEVICES=y
CONFIG_NET_CORE=y
CONFIG_DUMMY=m
EOF
chown "$BUILDER" "$ETC_DIR/personal.config"

echo "### $("$TOOL" --version)"
as_builder "$TOOL" config olddefconfig
as_builder "$TOOL" updates
as_builder "$TOOL" build

STAGE=/tmp/personal-kernel-builder-$BUILDER/stage
RELEASE=$(<"$STAGE/release")
[[ $RELEASE =~ ^[0-9]+\.[0-9]+\.[0-9]+-$NAME$ ]] || die "unexpected release: $RELEASE"
[[ -s $STAGE/boot/vmlinuz-$RELEASE ]] || die "no kernel image in the stage"
[[ -n $(find "$STAGE/lib/modules/$RELEASE/kernel" -name 'dummy.ko*' -print -quit) ]] ||
	die "the dummy module is not in the stage"
[[ ! -e /tmp/personal-kernel-builder-$BUILDER/src/certs/signing_key.pem ]] ||
	die "the module signing key outlived the build"
# The name of a .0 release has two numbers (linux-7.4), so no version is spelled here
[[ -n $(as_builder find "/home/$BUILDER/.cache/personal-kernel-builder" -name 'linux-*.verified' -print -quit) ]] ||
	die "the verified download is not in the cache"

# The container has no GRUB: the dry run warns about it and changes nothing
"$TOOL" --dry-run install
[[ ! -e /boot/vmlinuz-$RELEASE ]] || die "install --dry-run installed the kernel"

as_builder "$TOOL" clean --all
[[ ! -e $STAGE ]] || die "clean left the stage"
echo "### end-to-end test passed: built $RELEASE"
