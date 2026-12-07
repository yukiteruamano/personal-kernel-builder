#!/bin/bash
# Unit tests: run the library functions against a throwaway directory tree.
# Usage: tests/unit.sh
# The tests set variables (ARGS, DRY_RUN, BUILDER...) that the sourced library reads, and
# replace library functions inside subshells, so shellcheck sees them as never called
# shellcheck disable=SC2034,SC2153,SC2329
set -Eeuo pipefail

TEST_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
LIB_DIR=$TEST_DIR/../lib
export PROG=personal-kernel-builder
# shellcheck source=../lib/common.sh
source "$LIB_DIR/common.sh"
# shellcheck source=../lib/kconfig.sh
source "$LIB_DIR/kconfig.sh"
# shellcheck source=../lib/upstream.sh
source "$LIB_DIR/upstream.sh"
# shellcheck source=../lib/build.sh
source "$LIB_DIR/build.sh"
# shellcheck source=../lib/install.sh
source "$LIB_DIR/install.sh"
# shellcheck source=../lib/report.sh
source "$LIB_DIR/report.sh"

SANDBOX=$(mktemp -d)
trap 'rm -rf -- "$SANDBOX"' EXIT
PASSED=0
FAILED=0

# ok DESCRIPTION CMD...: the command must succeed
ok() {
	local description=$1
	shift
	if ("$@") >"$SANDBOX/out" 2>&1; then
		PASSED=$((PASSED + 1))
	else
		FAILED=$((FAILED + 1))
		echo "FAIL (expected success): $description" >&2
		sed 's/^/    /' "$SANDBOX/out" >&2
	fi
}

# fails DESCRIPTION CMD...: the command must fail
fails() {
	local description=$1
	shift
	if ("$@") >"$SANDBOX/out" 2>&1; then
		FAILED=$((FAILED + 1))
		echo "FAIL (expected failure): $description" >&2
	else
		PASSED=$((PASSED + 1))
	fi
}

# equals EXPECTED ACTUAL: string equality for use with ok/fails
equals() {
	[[ $1 == "$2" ]] || {
		echo "expected [$1], got [$2]"
		return 1
	}
}

# Point every system path into the sandbox
ETC_DIR=$SANDBOX/etc/pkb
CONF_FILE=$ETC_DIR/pkb.conf
PERSONAL_CFG=$ETC_DIR/personal.config
BACKUP_DIR=$ETC_DIR/backups
STATE_DIR=$SANDBOX/state
GRUB_DEFAULTS=$SANDBOX/grub
BUILD_ROOT=$SANDBOX/tmp
mkdir -p "$ETC_DIR" "$BACKUP_DIR" "$STATE_DIR" "$BUILD_ROOT"
NAME=volfread

# --- settings ---------------------------------------------------------------
test_load_conf() {
	check_root_owned() { :; }
	printf '# comment\n\nNAME="volfread"\nJOBS=8\nVERIFY_MODULES=a b c\n' >"$CONF_FILE"
	load_conf
	equals "volfread 8 a b c" "$NAME $JOBS $VERIFY_MODULES"
}
ok "load_conf reads KEY=VALUE and strips quotes" test_load_conf

test_load_conf_unknown() {
	check_root_owned() { :; }
	printf 'PATH=/evil\n' >"$CONF_FILE"
	load_conf
}
fails "load_conf rejects unknown settings" test_load_conf_unknown

test_load_conf_code() {
	check_root_owned() { :; }
	# shellcheck disable=SC2016 # the command substitution must stay literal
	printf 'NAME=x\n$(touch %s/pwned)\n' "$SANDBOX" >"$CONF_FILE"
	load_conf
}
fails "load_conf rejects lines that are not KEY=VALUE" test_load_conf_code
ok "load_conf never executes the file" test ! -e "$SANDBOX/pwned"

test_conf_not_root() {
	echo NAME=x >"$CONF_FILE"
	load_conf
}
if [[ $EUID -ne 0 ]]; then
	fails "load_conf refuses a config not owned by root" test_conf_not_root
fi

ok "valid_name accepts volfread" valid_name volfread
fails "valid_name rejects path characters" valid_name ../x
fails "valid_name rejects uppercase and spaces" valid_name "Volf read"
ok "valid_release accepts 7.3.3-e14g2" valid_release 7.3.3-e14g2
fails "valid_release rejects slashes" valid_release 7.3/../../etc

test_validate_bad_jobs() {
	JOBS=0
	validate_settings
}
fails "validate_settings rejects --jobs 0" test_validate_bad_jobs

# --- kernel config helpers --------------------------------------------------
cat >"$SANDBOX/a.config" <<'EOF'
# Linux/x86 7.3.3 Kernel Configuration
CONFIG_LOCALVERSION="-e14g2"
# CONFIG_LOCALVERSION_AUTO is not set
CONFIG_XFS_FS=y
CONFIG_AMD_PMC=m
CONFIG_MODULE_SIG_KEY="certs/signing_key.pem"
CONFIG_CC_VERSION_TEXT="gcc 15"
EOF

test_localversion() {
	cp "$SANDBOX/a.config" "$SANDBOX/b.config"
	set_localversion "$SANDBOX/b.config"
	equals "-volfread" "$(config_value LOCALVERSION "$SANDBOX/b.config")"
}
ok "set_localversion writes -NAME" test_localversion

test_set_unset_option() {
	printf '# CONFIG_FOO is not set\n' >"$SANDBOX/c.config"
	set_config_str "$SANDBOX/c.config" FOO bar
	equals 'CONFIG_FOO="bar"' "$(cat "$SANDBOX/c.config")"
}
ok "set_config_str replaces 'is not set' lines" test_set_unset_option

test_critical_ok() {
	CRITICAL_OPTIONS="XFS_FS=y AMD_PMC"
	check_critical "$SANDBOX/a.config"
}
ok "check_critical accepts y and m" test_critical_ok

test_critical_builtin() {
	CRITICAL_OPTIONS="AMD_PMC=y"
	check_critical "$SANDBOX/a.config"
}
fails "check_critical requires =y when asked" test_critical_builtin

test_signing_all() {
	printf 'CONFIG_MODULE_SIG=y\nCONFIG_MODULE_SIG_ALL=y\n' >"$SANDBOX/s.config"
	check_signing "$SANDBOX/s.config"
}
ok "check_signing accepts MODULE_SIG with MODULE_SIG_ALL" test_signing_all

test_signing_missing_all() {
	printf 'CONFIG_MODULE_SIG=y\n# CONFIG_MODULE_SIG_ALL is not set\n' >"$SANDBOX/s.config"
	check_signing "$SANDBOX/s.config"
}
fails "check_signing rejects MODULE_SIG without MODULE_SIG_ALL" test_signing_missing_all

test_signing_off() {
	printf '# CONFIG_MODULE_SIG is not set\n' >"$SANDBOX/s.config"
	check_signing "$SANDBOX/s.config"
}
ok "check_signing ignores configs without MODULE_SIG" test_signing_off

test_config_rejects_bad_personal() {
	CRITICAL_OPTIONS="MODULE_SIG"
	printf '# CONFIG_MODULE_SIG is not set\n' >"$PERSONAL_CFG"
	prepare_tree() { echo "must not copy the sources"; exit 3; }
	ARGS=(olddefconfig)
	cmd_config
}
test_config_message() {
	local output
	output=$( (test_config_rejects_bad_personal) 2>&1 || true)
	[[ $output == *"critical options wrong in $PERSONAL_CFG: MODULE_SIG=unset"* ]] || {
		echo "$output"
		return 1
	}
}
fails "config olddefconfig stops before copying when personal.config lacks a critical option" \
	test_config_rejects_bad_personal
ok "config olddefconfig names personal.config in the error" test_config_message

test_critical_empty_warns() {
	CRITICAL_OPTIONS=""
	local output
	output=$(check_critical "$SANDBOX/a.config" 2>&1)
	[[ $output == *"CRITICAL_OPTIONS is empty"* ]]
}
ok "check_critical warns when CRITICAL_OPTIONS is empty" test_critical_empty_warns

test_create_conf_from_template() {
	DRY_RUN=no
	CONF_FILE=$SANDBOX/new-etc/pkb.conf
	mkdir -p "$SANDBOX/new-etc"
	printf 'CRITICAL_OPTIONS=MODULE_SIG\n' >"$CONF_FILE.new"
	# The real install needs root for -o/-g; create_conf calls this stand-in through run
	install() { cp -- "${@: -2:1}" "${@: -1}"; }
	create_conf
	grep -q '^CRITICAL_OPTIONS=MODULE_SIG$' "$CONF_FILE"
}
ok "create_conf starts from the package's .conf.new" test_create_conf_from_template

test_changes_ignored() {
	sed -e 's/e14g2/volfread/' -e 's/certs.*pem/\/etc\/key.pem/' -e 's/gcc 15/gcc 16/' \
		"$SANDBOX/a.config" >"$SANDBOX/d.config"
	equals "" "$(config_changes "$SANDBOX/a.config" "$SANDBOX/d.config")"
}
ok "config_changes ignores LOCALVERSION, MODULE_SIG_KEY and toolchain symbols" test_changes_ignored

test_changes_found() {
	sed 's/CONFIG_AMD_PMC=m/# CONFIG_AMD_PMC is not set/' "$SANDBOX/a.config" >"$SANDBOX/e.config"
	equals "CONFIG_AMD_PMC: m -> n" "$(config_changes "$SANDBOX/a.config" "$SANDBOX/e.config")"
}
ok "config_changes reports disabled options as n" test_changes_found

test_changes_gone() {
	printf 'CONFIG_PROC_SYSCTL=y\n# CONFIG_OLD_THING is not set\nCONFIG_BINDGEN_VERSION_TEXT="bindgen 0.73.2"\n' \
		>"$SANDBOX/f.config"
	printf 'CONFIG_SYSCTL=y\n' >"$SANDBOX/g.config"
	equals "CONFIG_PROC_SYSCTL: y -> (gone)" "$(config_changes "$SANDBOX/f.config" "$SANDBOX/g.config")"
}
ok "config_changes marks vanished symbols as gone and skips bindgen and disabled ones" test_changes_gone

test_config_version() {
	printf '# Linux/x86_64 7.3.3 Kernel Configuration\n' >"$SANDBOX/v.config"
	printf '#\n# Machine: x\n# Linux/x86 7.2, reduced from the generic config.\n' >"$SANDBOX/w.config"
	printf '# Linux/i386 7.3.4 Kernel Configuration\n' >"$SANDBOX/i.config"
	equals "7.3.3 7.3.3 7.2 7.3.4" \
		"$(config_version "$SANDBOX/a.config") $(config_version "$SANDBOX/v.config") $(config_version "$SANDBOX/w.config") $(config_version "$SANDBOX/i.config")"
}
ok "config_version reads x86, i386 and x86_64 headers, generated or hand-written" test_config_version

test_config_arch_ok() {
	check_config_arch "$SANDBOX/a.config" || return 1
	printf 'CONFIG_X=y\n' >"$SANDBOX/h.config"
	check_config_arch "$SANDBOX/h.config"
}
ok "check_config_arch accepts x86 configs and configs without a header" test_config_arch_ok

test_config_arch_other() {
	printf '# Linux/arm64 7.3.3 Kernel Configuration\n' >"$SANDBOX/h.config"
	check_config_arch "$SANDBOX/h.config"
}
fails "check_config_arch rejects other architectures" test_config_arch_other

test_build_arch_machine() {
	uname() { echo aarch64; }
	check_build_arch
}
fails "check_build_arch rejects machines that are not x86" test_build_arch_machine

test_build_arch_env() {
	uname() { echo x86_64; }
	ARCH=arm64
	check_build_arch
}
fails "check_build_arch rejects an unsupported ARCH in the environment" test_build_arch_env

test_build_arch_ok() {
	uname() { echo x86_64; }
	ARCH=x86_64
	check_build_arch
}
ok "check_build_arch accepts x86_64" test_build_arch_ok

test_build_arch_i386() {
	uname() { echo i686; }
	ARCH=i386
	check_build_arch
}
ok "check_build_arch accepts ARCH=i386 on an i686 machine" test_build_arch_i386

test_build_arch_x86() {
	uname() { echo x86_64; }
	ARCH=x86
	check_build_arch
}
fails "check_build_arch rejects ARCH=x86: the kernel names are i386 and x86_64" test_build_arch_x86

test_diff_running_cleans_up() {
	BOOT_DIR=$SANDBOX/no-boot
	SRC_DIR=$SANDBOX/no-src
	cp "$SANDBOX/a.config" "$PERSONAL_CFG"
	sed 's/CONFIG_XFS_FS=y/CONFIG_XFS_FS=m/' "$SANDBOX/a.config" >"$SANDBOX/running.config"
	# Stand-in for /proc/config.gz, which only exists on kernels built with IKCONFIG_PROC
	zcat() { cat "$SANDBOX/running.config"; }
	[[ -r /proc/config.gz ]] || return 0
	ARGS=(running)
	(cmd_diff) || return 1
	[[ -z $(compgen -G "$BUILD_ROOT/pkb-diff.*") ]]
}
ok "diff running removes its temporary copy of /proc/config.gz" test_diff_running_cleans_up

# --- backups ----------------------------------------------------------------
test_first_backup() {
	BACKUP_DIR=$SANDBOX/empty-backups
	mkdir -p "$BACKUP_DIR"
	echo "CONFIG_N=0" >"$PERSONAL_CFG"
	backup_personal
	equals 1 "$(list_backups | wc -l)"
}
ok "backup_personal works when there is no backup yet" test_first_backup

test_grub_missing_defaults() {
	GRUB_DEFAULTS=$SANDBOX/no-such-grub
	equals "" "$(grub_top_level_release)"
}
ok "grub_top_level_release copes with a missing /etc/default/grub" test_grub_missing_defaults

test_backup_rotation() {
	KEEP_BACKUPS=7
	local i
	for i in 1 2 3 4 5 6 7 8 9; do
		echo "CONFIG_N=$i" >"$BACKUP_DIR/personal-2026010$i-120000.config"
	done
	echo "CONFIG_N=10" >"$PERSONAL_CFG"
	backup_personal
	equals 7 "$(list_backups | wc -l)"
}
ok "backup_personal keeps at most KEEP_BACKUPS copies" test_backup_rotation

test_backup_skip_identical() {
	local before
	before=$(list_backups | wc -l)
	backup_personal
	equals "$before" "$(list_backups | wc -l)"
}
ok "backup_personal skips a copy identical to the newest" test_backup_skip_identical

ok "find_backup finds a unique prefix" find_backup 20260109
fails "find_backup rejects an ambiguous prefix" find_backup 2026
fails "find_backup rejects path characters" find_backup "../x"

test_restore() {
	ARGS=(20260105-120000)
	cmd_restore
	equals "CONFIG_N=5" "$(cat "$PERSONAL_CFG")"
}
ok "restore copies the backup into personal.config" test_restore

# --- GRUB settings ----------------------------------------------------------
test_grub_top_level() {
	DRY_RUN=no
	KEEP_BACKUPS=1
	printf 'GRUB_TIMEOUT=5\n#GRUB_TOP_LEVEL="/boot/vmlinuz-old"\n' >"$GRUB_DEFAULTS"
	set_grub_top_level 7.3.3-volfread
	equals 7.3.3-volfread "$(grub_top_level_release)" || return 1
	set_grub_top_level ""
	equals "" "$(grub_top_level_release)"
}
ok "set_grub_top_level sets and removes GRUB_TOP_LEVEL" test_grub_top_level

test_grub_short_timeout() {
	printf 'GRUB_TIMEOUT=0\nGRUB_DISABLE_LINUX_UUID=true\n' >"$GRUB_DEFAULTS"
	grub_preflight
}
fails "grub_preflight rejects GRUB_TIMEOUT below GRUB_MIN_TIMEOUT" test_grub_short_timeout

test_grub_uuid() {
	printf 'GRUB_TIMEOUT=5\n' >"$GRUB_DEFAULTS"
	USE_INITRD=no
	grub_preflight
}
fails "grub_preflight requires GRUB_DISABLE_LINUX_UUID without initrd" test_grub_uuid

# --- registry ---------------------------------------------------------------
test_registry_order() {
	touch "$STATE_DIR/7.3.10-volfread.info" "$STATE_DIR/7.3.3-e14g2.info" "$STATE_DIR/7.3.9-volfread.info"
	equals "7.3.3-e14g2 7.3.9-volfread 7.3.10-volfread" "$(registered_releases | paste -sd' ')"
}
ok "registered_releases sorts by version" test_registry_order

# --- install stage ----------------------------------------------------------
make_stage() {
	SNAPSHOT=$SANDBOX/snap
	rm -rf "$SNAPSHOT"
	mkdir -p "$SNAPSHOT/boot" "$SNAPSHOT/lib/modules/$1/kernel"
	local file
	for file in vmlinuz System.map config; do
		echo x >"$SNAPSHOT/boot/$file-$1"
	done
	echo "$1" >"$SNAPSHOT/release"
	echo log >"$SNAPSHOT/build.log"
}

test_stage_ok() {
	make_stage 7.3.3-volfread
	check_snapshot 7.3.3-volfread
}
ok "check_snapshot accepts a complete stage" test_stage_ok

test_stage_symlink() {
	make_stage 7.3.3-volfread
	ln -s /etc/shadow "$SNAPSHOT/lib/modules/7.3.3-volfread/kernel/evil.ko"
	check_snapshot 7.3.3-volfread
}
fails "check_snapshot rejects symlinks" test_stage_symlink

test_stage_extra() {
	make_stage 7.3.3-volfread
	echo x >"$SNAPSHOT/boot/grub.cfg"
	check_snapshot 7.3.3-volfread
}
fails "check_snapshot rejects files outside the expected set" test_stage_extra

test_find_stage() {
	BUILDER=$(id -un)
	local dir
	dir=$(work_dir "$(id -un)")
	mkdir -m 0700 "$dir"
	mkdir "$dir/stage"
	touch "$dir/.lock"
	echo 7.3.3-volfread >"$dir/stage/release"
	find_stage
	equals "$dir/stage" "$STAGE_DIR"
}
ok "find_stage takes BUILDER's private build directory" test_find_stage

test_find_stage_other_builder() {
	BUILDER=someone-else
	find_stage
}
fails "find_stage only takes the build of BUILDER" test_find_stage_other_builder

test_builder_root() {
	BUILDER=root
	validate_settings
}
fails "validate_settings rejects BUILDER=root" test_builder_root

test_find_stage_open() {
	BUILDER=$(id -un)
	chmod 0755 "$(work_dir "$(id -un)")"
	find_stage
}
fails "find_stage rejects a build directory others can read" test_find_stage_open

# --- install and uninstall ----------------------------------------------------
# Tests run inside "if", where set -e does not apply: chain assertions with || return 1

# install_sandbox: empty system paths in the sandbox, and stand-ins for the commands
# install and uninstall run as root
install_sandbox() {
	BUILDER=$(id -un)
	BOOT_DIR=$SANDBOX/boot
	MODULES_DIR=$SANDBOX/modules
	STATE_DIR=$SANDBOX/installed
	LOG_DIR=$SANDBOX/log
	LOCK_FILE=$SANDBOX/pkb.lock
	GRUB_CFG=$SANDBOX/grub.cfg
	USE_INITRD=no
	rm -rf "$BOOT_DIR" "$MODULES_DIR" "$STATE_DIR"
	mkdir -p "$BOOT_DIR" "$MODULES_DIR" "$STATE_DIR"
	printf 'GRUB_TIMEOUT=5\nGRUB_DISABLE_LINUX_UUID=true\n' >"$GRUB_DEFAULTS"
	require_root() { :; }
	uname() { echo 7.2.12; }
	depmod() { :; }
	grub-mkconfig() {
		printf '\tlinux\t%s root=/dev/x\n' "$BOOT_DIR/vmlinuz-$STUB_RELEASE" /boot/vmlinuz-generic >"$2"
	}
}

# stage_release RELEASE: a finished build of RELEASE by the current user
stage_release() {
	STUB_RELEASE=$1
	local dir file
	dir=$(work_dir "$BUILDER")
	rm -rf "$dir/stage"
	mkdir -p "$dir/stage/boot" "$dir/stage/lib/modules/$1/kernel"
	chmod 0700 "$dir"
	touch "$dir/.lock"
	for file in vmlinuz System.map config; do
		echo x >"$dir/stage/boot/$file-$1"
	done
	echo x >"$dir/stage/lib/modules/$1/kernel/a.ko"
	echo "$1" >"$dir/stage/release"
	echo log >"$dir/stage/build.log"
}

test_install() {
	install_sandbox
	stage_release 7.3.3-volfread
	# Files must be world-readable in /boot and /lib/modules whatever root's umask is
	umask 077
	cmd_install || return 1
	[[ -f $BOOT_DIR/vmlinuz-7.3.3-volfread && -f $MODULES_DIR/7.3.3-volfread/kernel/a.ko ]] || return 1
	equals 644 "$(stat -c %a "$BOOT_DIR/vmlinuz-7.3.3-volfread")" || return 1
	equals 7.3.3-volfread "$(grub_top_level_release)" || return 1
	is_registered 7.3.3-volfread
}
ok "install copies the stage into the system and makes it GRUB's default" test_install

test_install_old_initrd() {
	install_sandbox
	stage_release 7.3.3-volfread
	touch "$BOOT_DIR/initrd-7.3.3-volfread.img"
	mkdir "$BOOT_DIR/initrd-tree-7.3.3-volfread"
	cmd_install || return 1
	[[ ! -e $BOOT_DIR/initrd-7.3.3-volfread.img && ! -e $BOOT_DIR/initrd-tree-7.3.3-volfread ]]
}
ok "install without initrd removes the one an older install left" test_install_old_initrd

test_install_running() {
	install_sandbox
	stage_release 7.3.3-volfread
	uname() { echo 7.3.3-volfread; }
	cmd_install
}
fails "install refuses to replace the running kernel" test_install_running

test_install_running_forced() {
	install_sandbox
	stage_release 7.3.3-volfread
	uname() { echo 7.3.3-volfread; }
	FORCE=yes
	cmd_install || return 1
	[[ -f $BOOT_DIR/vmlinuz-7.3.3-volfread ]]
}
ok "install --force replaces the running kernel" test_install_running_forced

test_install_stage_symlink() {
	install_sandbox
	stage_release 7.3.3-volfread
	echo secret >"$SANDBOX/root-only"
	ln -s "$SANDBOX/root-only" "$(work_dir "$BUILDER")/stage/lib/modules/7.3.3-volfread/kernel/b.ko"
	cmd_install
}
fails "install rejects a symlink in the user's stage before copying it" test_install_stage_symlink

test_initrd_fstype() {
	DRY_RUN=yes
	findmnt() { [[ $* == *UUID* ]] && echo 1234-abcd || echo ext4; }
	[[ $(make_initrd 7.3.3-volfread) == *" -f ext4 "* ]]
}
ok "make_initrd uses the filesystem type of /" test_initrd_fstype

test_uninstall() {
	install_sandbox
	stage_release 7.3.3-volfread
	cmd_install || return 1
	touch "$BOOT_DIR/initrd-7.3.3-volfread.img"
	stage_release 7.3.4-volfread
	cmd_install || return 1
	[[ -f $BOOT_DIR/vmlinuz-7.3.3-volfread ]] || return 1
	ARGS=(7.3.3-volfread)
	cmd_uninstall || return 1
	[[ ! -e $BOOT_DIR/vmlinuz-7.3.3-volfread && ! -e $BOOT_DIR/initrd-7.3.3-volfread.img ]] || return 1
	[[ ! -e $MODULES_DIR/7.3.3-volfread && -f $BOOT_DIR/vmlinuz-7.3.4-volfread ]] || return 1
	is_registered 7.3.3-volfread && return 1
	equals 7.3.4-volfread "$(grub_top_level_release)"
}
ok "uninstall removes kernel files, initrd, modules and registry entry" test_uninstall

test_uninstall_default() {
	install_sandbox
	stage_release 7.3.3-volfread
	cmd_install || return 1
	stage_release 7.3.4-volfread
	cmd_install || return 1
	STUB_RELEASE=7.3.3-volfread
	ARGS=(7.3.4-volfread)
	cmd_uninstall || return 1
	equals 7.3.3-volfread "$(grub_top_level_release)"
}
ok "uninstalling GRUB's default makes the newest remaining kernel the default" test_uninstall_default

test_install_copy_fails() {
	install_sandbox
	stage_release 7.3.3-volfread
	# In a subshell, so its lock is released before the second install
	(cmd_install) || return 1
	echo old >"$MODULES_DIR/7.3.3-volfread/kernel/a.ko"
	echo old >"$BOOT_DIR/vmlinuz-7.3.3-volfread"
	stage_release 7.3.3-volfread
	# A disk that fills up while the modules are copied
	cp() {
		if [[ ${*: -1} == "$MODULES_DIR"/* ]]; then
			mkdir -p -- "${@: -1}"
			return 1
		fi
		command cp "$@"
	}
	local output
	output=$( (FORCE=yes cmd_install) 2>&1) && return 1
	[[ $output == *"could not copy the modules"* ]] || { echo "$output"; return 1; }
	equals old "$(cat "$MODULES_DIR/7.3.3-volfread/kernel/a.ko")" || return 1
	equals old "$(cat "$BOOT_DIR/vmlinuz-7.3.3-volfread")" || return 1
	[[ -z $(compgen -G "$MODULES_DIR/*.pkb-*") ]]
}
ok "a failed module copy leaves the installed kernel and modules untouched" test_install_copy_fails

test_install_no_leftovers() {
	install_sandbox
	stage_release 7.3.3-volfread
	cmd_install || return 1
	echo old >"$MODULES_DIR/7.3.3-volfread/kernel/stale.ko"
	stage_release 7.3.3-volfread
	FORCE=yes
	cmd_install || return 1
	[[ ! -e $MODULES_DIR/7.3.3-volfread/kernel/stale.ko ]] || return 1
	[[ -z $(compgen -G "$MODULES_DIR/*.pkb-*") && -z $(compgen -G "$BOOT_DIR/.*.pkb-new") ]]
}
ok "reinstalling replaces the modules and leaves no temporary files" test_install_no_leftovers

test_install_no_space() {
	install_sandbox
	stage_release 7.3.3-volfread
	# Only /lib/modules is full
	df() {
		local free=9999
		[[ ${*: -1} != "$MODULES_DIR" ]] || free=1
		printf 'Filesystem 1M-blocks Used Available\nx 9999 0 %s\n' "$free"
	}
	local output
	output=$( (cmd_install) 2>&1) && return 1
	[[ $output == *"MiB free for $MODULES_DIR"* && ! -e $BOOT_DIR/vmlinuz-7.3.3-volfread ]]
}
ok "install checks the free space for the modules before touching the system" test_install_no_space

test_register_name() {
	install_sandbox
	NAME=my-kernel
	register_release 7.3.3-my-kernel installed || return 1
	grep -qx 'name=my-kernel' "$STATE_DIR/7.3.3-my-kernel.info" || return 1
	register_release 7.3.3-other adopted || return 1
	grep -qx 'name=other' "$STATE_DIR/7.3.3-other.info"
}
ok "register_release records names that contain hyphens" test_register_name

test_uninstall_keep() {
	install_sandbox
	local release
	for release in 7.3.3-volfread 7.3.4-volfread 7.3.10-volfread; do
		stage_release "$release"
		cmd_install || return 1
	done
	ARGS=()
	KEEP_KERNELS=1
	cmd_uninstall || return 1
	equals 7.3.10-volfread "$(registered_releases | paste -sd' ')" || return 1
	[[ ! -e $BOOT_DIR/vmlinuz-7.3.3-volfread && ! -e $MODULES_DIR/7.3.4-volfread ]]
}
ok "uninstall --keep 1 removes all but the newest kernel" test_uninstall_keep

test_uninstall_running() {
	install_sandbox
	stage_release 7.3.3-volfread
	cmd_install || return 1
	uname() { echo 7.3.3-volfread; }
	ARGS=(7.3.3-volfread)
	cmd_uninstall
}
fails "uninstall refuses to remove the running kernel" test_uninstall_running

test_uninstall_unregistered() {
	install_sandbox
	touch "$BOOT_DIR/vmlinuz-7.3.3-other"
	ARGS=(7.3.3-other)
	cmd_uninstall
}
fails "uninstall refuses kernels it did not install" test_uninstall_unregistered

test_adopt() {
	install_sandbox
	touch "$BOOT_DIR/vmlinuz-7.3.3-other"
	mkdir "$MODULES_DIR/7.3.3-other"
	STUB_RELEASE=generic
	ARGS=(7.3.3-other)
	cmd_adopt || return 1
	cmd_uninstall || return 1
	[[ ! -e $BOOT_DIR/vmlinuz-7.3.3-other && ! -e $MODULES_DIR/7.3.3-other ]]
}
ok "adopt registers a kernel so uninstall can remove it" test_adopt

test_adopt_package() {
	install_sandbox
	touch "$BOOT_DIR/vmlinuz-7.2.12"
	owned_by_package() { [[ $1 == boot/vmlinuz-7.2.12 ]]; }
	ARGS=(7.2.12)
	cmd_adopt
}
fails "adopt refuses a kernel that belongs to a Slackware package" test_adopt_package

# --- upstream sources -------------------------------------------------------
# A fake kernel.org in the sandbox: curl is replaced by a function that serves its files,
# and releases are signed with throwaway keys

KORG=$SANDBOX/korg
SIGNER_HOME=$SANDBOX/signer
OFFLINE=no

# Stand-in where xz is not installed (the tool itself needs the real one)
if ! command -v xz >/dev/null; then
	xz() {
		if [[ $1 == -dc ]]; then
			python3 -c 'import lzma, sys; sys.stdout.buffer.write(lzma.open(sys.argv[1]).read())' "${@: -1}"
		else
			python3 -c 'import lzma, sys; sys.stdout.buffer.write(lzma.compress(sys.stdin.buffer.read()))'
		fi
	}
fi

# signer ARG...: gpg with the throwaway secret keys
signer() {
	gpg --batch --quiet --yes --homedir "$SIGNER_HOME" --pinentry-mode loopback --passphrase '' "$@"
}

# key_fingerprint USER: fingerprint of the throwaway key of USER
key_fingerprint() {
	signer --list-keys --with-colons "$1@example.invalid" | awk -F: '$1 == "fpr" { print $10; exit }'
}

# make_signers: create the keys "trusted" and "rogue" and set TRUSTED_FPR and ROGUE_FPR
make_signers() {
	mkdir -m 0700 "$SIGNER_HOME"
	signer --quick-generate-key 'trusted <trusted@example.invalid>' ed25519 sign never
	signer --quick-generate-key 'rogue <rogue@example.invalid>' ed25519 sign never
	TRUSTED_FPR=$(key_fingerprint trusted)
	ROGUE_FPR=$(key_fingerprint rogue)
}

# curl ARG... URL: serve URL from KORG into the file given with --output
curl() {
	local out="" url="${*: -1}" file=""
	while (($#)); do
		[[ $1 != --output ]] || out=$2
		shift
	done
	[[ $OFFLINE == no ]] || return 6
	echo "$url" >>"$SANDBOX/requests"
	case $url in
	"$KORG_INDEX") file=$KORG/releases.json ;;
	"$KORG_MIRROR"/*) file=$KORG/${url#"$KORG_MIRROR"/} ;;
	"$KORG_WKD"/*) file=$KORG/keys/${url##*=} ;;
	esac
	[[ -f $file ]] || return 22
	cp -- "$file" "$out"
}

# upstream_sandbox: an empty kernel.org and an empty build directory; both keys are
# published, only "trusted" is trusted
upstream_sandbox() {
	KERNEL_SOURCE=upstream
	KERNEL_VERSION=""
	OFFLINE=no
	SIGNER=trusted@example.invalid
	WORK_DIR=$(work_dir "$(id -un)")
	TREE=$WORK_DIR/src
	rm -rf "$KORG" "$SANDBOX/pub" "$WORK_DIR" "$SANDBOX/requests"
	mkdir -p "$KORG/keys" "$SANDBOX/pub"
	mkdir -m 0700 "$WORK_DIR"
	signer --export trusted@example.invalid >"$KORG/keys/trusted"
	signer --export rogue@example.invalid >"$KORG/keys/rogue"
	KORG_WKD_KEYS='trusted:hash1 rogue:hash2'
	KORG_RELEASE_SIGNERS=$TRUSTED_FPR
	KORG_CHECKSUM_SIGNERS=$TRUSTED_FPR
	# The sandbox does not have room for a real kernel tree
	check_space() { :; }
}

# sign_sums DIR: publish the signed checksums of the tarballs in DIR
sign_sums() {
	(cd "$1" && sha256sum linux-*.tar.xz >"$SANDBOX/pub/sums")
	signer --local-user "$SIGNER" --output "$1/sha256sums.asc" --clearsign "$SANDBOX/pub/sums"
}

# publish VERSION [TOP_DIR]: publish the tarball of VERSION, its signature and checksums
publish() {
	local version=$1 top=${2:-linux-$1} dir
	dir=$KORG/v${version%%.*}.x
	mkdir -p "$dir" "$SANDBOX/pub/$top"
	echo "VERSION = $version" >"$SANDBOX/pub/$top/Makefile"
	tar -cf "$SANDBOX/pub/linux-$version.tar" -C "$SANDBOX/pub" "$top"
	xz -c <"$SANDBOX/pub/linux-$version.tar" >"$dir/linux-$version.tar.xz"
	signer --local-user "$SIGNER" --output "$dir/linux-$version.tar.sign" --detach-sign "$SANDBOX/pub/linux-$version.tar"
	sign_sums "$dir"
}

# announce VERSION: make VERSION the latest stable in releases.json
announce() {
	printf '{\n "releases": [\n  { "moniker": "mainline", "version": "9.10-rc6" },\n' >"$KORG/releases.json"
	printf '  { "moniker": "stable", "version": "%s" }\n ],\n' "$1" >>"$KORG/releases.json"
	printf ' "latest_stable": {\n  "version": "%s"\n }\n}\n' "$1" >>"$KORG/releases.json"
}

# fails_with MESSAGE CMD...: CMD must fail and print MESSAGE
fails_with() {
	local message=$1 output
	shift
	output=$( ("$@") 2>&1) && return 1
	[[ $output == *"$message"* ]] || {
		echo "$output"
		return 1
	}
}

ok "valid_kernel_version accepts 7.3.8" valid_kernel_version 7.3.8
ok "valid_kernel_version accepts 7.4" valid_kernel_version 7.4
fails "valid_kernel_version rejects release candidates" valid_kernel_version 7.4-rc6
fails "valid_kernel_version rejects linux-next" valid_kernel_version next-20261204
fails "valid_kernel_version rejects path characters" valid_kernel_version 7.3/../8

test_parse_latest() {
	KORG=$SANDBOX
	announce 7.3.8
	equals 7.3.8 "$(parse_latest_stable "$SANDBOX/releases.json")" || return 1
	tr -d ' \n' <"$SANDBOX/releases.json" >"$SANDBOX/minified.json"
	equals 7.3.8 "$(parse_latest_stable "$SANDBOX/minified.json")"
}
ok "parse_latest_stable reads latest_stable, not the mainline -rc" test_parse_latest

test_pinned_release() {
	KERNEL_SOURCE=upstream
	KERNEL_VERSION=9.9
	equals 9.9.0-volfread "$(expected_release)"
}
ok "expected_release of --kernel-version 9.9 is 9.9.0-NAME" test_pinned_release

test_pinned_rc() {
	KERNEL_VERSION=7.4-rc6
	validate_settings
}
fails "validate_settings rejects --kernel-version with an -rc" test_pinned_rc

test_bad_source() {
	KERNEL_SOURCE=debian
	validate_settings
}
fails "validate_settings rejects an unknown KERNEL_SOURCE" test_bad_source

test_cli_upstream_install() {
	fails_with "only apply to config, check, build and status" \
		"$TEST_DIR/../personal-kernel-builder" --upstream install
}
ok "--upstream is refused by install" test_cli_upstream_install

test_fetch_url_host() {
	fails_with "refusing to download" fetch_url https://kernel.org.example.invalid/x "$SANDBOX/x"
}
ok "fetch_url only downloads from kernel.org" test_fetch_url_host

test_new_settings() {
	CONF_FILE=$SANDBOX/merge.conf
	printf 'NAME=x\nJOBS=4\n' >"$CONF_FILE"
	printf '# doc\nNAME=\nKERNEL_SOURCE=slackware\nJOBS=4\n' >"$CONF_FILE.new"
	[[ $(report_new_settings) == *"(defaults apply): KERNEL_SOURCE" ]]
}
ok "status names the settings a package upgrade added" test_new_settings

test_upstream_download() {
	upstream_sandbox
	publish 9.9.1
	announce 9.9.1
	prepare_upstream || return 1
	equals 9.9.1 "$UPSTREAM_VERSION" || return 1
	is_verified 9.9.1 || return 1
	equals 9.9.1 "$(<"$UPSTREAM_DIR/latest")" || return 1
	[[ -z $(compgen -G "$UPSTREAM_DIR/*.part") ]] || return 1
	extract_upstream 9.9.1 || return 1
	equals "VERSION = 9.9.1" "$(<"$TREE/Makefile")"
}

test_upstream_reuse() {
	upstream_sandbox
	publish 9.9.1
	announce 9.9.1
	prepare_upstream || return 1
	: >"$SANDBOX/requests"
	prepare_upstream || return 1
	! grep -q 'tar\.xz' "$SANDBOX/requests"
}

test_upstream_tree() {
	upstream_sandbox
	publish 9.9.1
	announce 9.9.1
	prepare_tree || return 1
	[[ $(<"$TREE/.pkb-origin") == "upstream 9.9.1 "* ]] || return 1
	touch "$TREE/built.o"
	prepare_tree || return 1
	[[ -f $TREE/built.o ]] || return 1
	# A new release replaces the tree and the tarball
	publish 9.9.2
	announce 9.9.2
	prepare_tree || return 1
	[[ ! -e $TREE/built.o && $(<"$TREE/Makefile") == "VERSION = 9.9.2" ]] || return 1
	[[ ! -e $UPSTREAM_DIR/linux-9.9.1.tar.xz ]]
}

test_upstream_tampered() {
	upstream_sandbox
	publish 9.9.1
	announce 9.9.1
	echo tampered >>"$KORG/v9.x/linux-9.9.1.tar.xz"
	fails_with "SHA-256 is" prepare_upstream || return 1
	[[ ! -e $WORK_DIR/upstream/linux-9.9.1.tar.xz ]]
}

test_upstream_bad_tar_signature() {
	upstream_sandbox
	publish 9.9.1
	announce 9.9.1
	echo other >"$SANDBOX/pub/other"
	signer --local-user "$SIGNER" --output "$KORG/v9.x/linux-9.9.1.tar.sign" --detach-sign "$SANDBOX/pub/other"
	fails_with "linux-9.9.1.tar: PGP verification failed" prepare_upstream
}

test_upstream_rogue_tarball() {
	upstream_sandbox
	SIGNER=rogue@example.invalid
	publish 9.9.1
	announce 9.9.1
	SIGNER=trusted@example.invalid
	sign_sums "$KORG/v9.x"
	fails_with "linux-9.9.1.tar: signed by $ROGUE_FPR, not by a trusted" prepare_upstream
}

test_upstream_rogue_sums() {
	upstream_sandbox
	publish 9.9.1
	announce 9.9.1
	SIGNER=rogue@example.invalid
	sign_sums "$KORG/v9.x"
	fails_with "sha256sums.asc: signed by $ROGUE_FPR, not by a trusted" prepare_upstream
}

test_upstream_unsigned_checksum() {
	upstream_sandbox
	publish 9.9.1
	announce 9.9.1
	local dir=$KORG/v9.x evil
	echo evil >>"$dir/linux-9.9.1.tar.xz"
	evil=$(file_sha256 "$dir/linux-9.9.1.tar.xz")
	# The checksum of the altered tarball, before the signed text
	cp "$dir/sha256sums.asc" "$SANDBOX/pub/signed"
	{
		echo "$evil  linux-9.9.1.tar.xz"
		cat "$SANDBOX/pub/signed"
	} >"$dir/sha256sums.asc"
	fails_with "linux-9.9.1.tar.xz: SHA-256 is $evil, kernel.org publishes" prepare_upstream
}

test_upstream_no_key() {
	upstream_sandbox
	publish 9.9.1
	announce 9.9.1
	rm "$KORG/keys/trusted"
	fails_with "sha256sums.asc: signed with a key that is not in the keyring" prepare_upstream
}

test_upstream_rc() {
	upstream_sandbox
	publish 9.9.1
	announce 9.10-rc6
	fails_with "not a release version" prepare_upstream
}

test_upstream_downgrade() {
	upstream_sandbox
	publish 9.9.1
	announce 9.9.1
	prepare_upstream || return 1
	publish 9.9.0
	announce 9.9.0
	fails_with "not downgrading" prepare_upstream || return 1
	KERNEL_VERSION=9.9.0
	prepare_upstream || return 1
	equals "9.9.0 9.9.1" "$UPSTREAM_VERSION $(<"$UPSTREAM_DIR/latest")"
}

test_upstream_offline() {
	upstream_sandbox
	publish 9.9.1
	announce 9.9.1
	prepare_upstream || return 1
	OFFLINE=yes
	prepare_upstream 2>/dev/null || return 1
	equals 9.9.1 "$UPSTREAM_VERSION"
}

test_upstream_offline_empty() {
	upstream_sandbox
	OFFLINE=yes
	fails_with "cannot reach kernel.org and no verified kernel" prepare_upstream
}

test_upstream_missing_version() {
	upstream_sandbox
	publish 9.9.1
	KERNEL_VERSION=9.9.7
	fails_with "does 9.9.7 exist?" prepare_upstream
}

test_upstream_cache_changed() {
	upstream_sandbox
	publish 9.9.1
	announce 9.9.1
	prepare_upstream || return 1
	echo changed >>"$UPSTREAM_DIR/linux-9.9.1.tar.xz"
	: >"$SANDBOX/requests"
	prepare_upstream || return 1
	grep -q 'tar\.xz' "$SANDBOX/requests" && is_verified 9.9.1
}

test_upstream_top_dir() {
	upstream_sandbox
	publish 9.9.1 evil
	announce 9.9.1
	prepare_upstream || return 1
	fails_with "does not contain just linux-9.9.1/" extract_upstream 9.9.1
}

if [[ $EUID -eq 0 ]] || ! command -v gpg >/dev/null; then
	echo "skipped: upstream download tests (they need gpg and a user other than root)" >&2
else
	make_signers
	trap 'gpgconf --homedir "$SIGNER_HOME" --kill all 2>/dev/null; rm -rf -- "$SANDBOX"' EXIT
	ok "upstream: downloads, verifies and unpacks the latest stable" test_upstream_download
	ok "upstream: a verified tarball is not downloaded again" test_upstream_reuse
	ok "upstream: prepare_tree keeps the tree until a new release appears" test_upstream_tree
	ok "upstream: rejects a tarball whose SHA-256 differs" test_upstream_tampered
	ok "upstream: rejects a tarball its signature does not match" test_upstream_bad_tar_signature
	ok "upstream: rejects a tarball signed by an untrusted key" test_upstream_rogue_tarball
	ok "upstream: rejects checksums signed by an untrusted key" test_upstream_rogue_sums
	ok "upstream: ignores checksums outside the signed text" test_upstream_unsigned_checksum
	ok "upstream: fails when a signing key cannot be downloaded" test_upstream_no_key
	ok "upstream: rejects a release candidate announced as stable" test_upstream_rc
	ok "upstream: refuses to downgrade unless --kernel-version asks" test_upstream_downgrade
	ok "upstream: builds the downloaded kernel without network" test_upstream_offline
	ok "upstream: fails without network and without a download" test_upstream_offline_empty
	ok "upstream: reports a version kernel.org does not have" test_upstream_missing_version
	ok "upstream: downloads again a tarball that changed on disk" test_upstream_cache_changed
	ok "upstream: rejects a tarball with another top directory" test_upstream_top_dir
fi

echo "passed: $PASSED, failed: $FAILED"
((FAILED == 0))
