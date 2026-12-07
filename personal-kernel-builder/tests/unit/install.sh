# shellcheck shell=bash
# Unit tests: GRUB settings, the registry, the install stage, install and uninstall. Sourced by tests/unit.sh
# shellcheck disable=SC2034,SC2153,SC2329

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

test_grub_preflight_ok() {
	printf 'GRUB_TIMEOUT=5\nGRUB_DISABLE_LINUX_UUID=true\n' >"$GRUB_DEFAULTS"
	USE_INITRD=no
	grub_preflight
}
ok "grub_preflight accepts a GRUB that is ready" test_grub_preflight_ok

test_grub_too_old() {
	printf 'GRUB_TIMEOUT=5\nGRUB_DISABLE_LINUX_UUID=true\n' >"$GRUB_DEFAULTS"
	GRUB_LINUX_SCRIPT=$SANDBOX/10_linux-2.06
	echo 'linux_entry "${OS}" "${version}" simple' >"$GRUB_LINUX_SCRIPT"
	fails_with "needs GRUB 2.12" grub_preflight
}
ok "grub_preflight rejects a GRUB without GRUB_TOP_LEVEL" test_grub_too_old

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

test_install_boot_copy_fails() {
	install_sandbox
	stage_release 7.3.3-volfread
	(cmd_install) || return 1
	echo old >"$MODULES_DIR/7.3.3-volfread/kernel/a.ko"
	echo old >"$BOOT_DIR/vmlinuz-7.3.3-volfread"
	stage_release 7.3.3-volfread
	# /boot fills up, with the modules already copied
	cp() {
		[[ ${*: -1} != "$BOOT_DIR"/* ]] || return 1
		command cp "$@"
	}
	fails_with "nothing was replaced" eval 'FORCE=yes cmd_install' || return 1
	equals old "$(cat "$MODULES_DIR/7.3.3-volfread/kernel/a.ko")" || return 1
	equals old "$(cat "$BOOT_DIR/vmlinuz-7.3.3-volfread")" || return 1
	[[ -z $(compgen -G "$MODULES_DIR/*.pkb-*") && -z $(compgen -G "$BOOT_DIR/.*.pkb-new") ]]
}
ok "a failed copy into /boot leaves the installed kernel and modules untouched" test_install_boot_copy_fails

test_install_grub_fails() {
	install_sandbox
	echo "the old grub.cfg" >"$GRUB_CFG"
	stage_release 7.3.3-volfread
	grub-mkconfig() {
		echo broken >"$2"
		return 1
	}
	fails_with "grub-mkconfig failed" cmd_install || return 1
	equals "the old grub.cfg" "$(<"$GRUB_CFG")" || return 1
	equals "" "$(grub_top_level_release)" || return 1
	[[ ! -e $GRUB_CFG.pkb-new && ! -e $GRUB_DEFAULTS.pkb-prev ]]
}
ok "a failing grub-mkconfig leaves grub.cfg and /etc/default/grub as they were" test_install_grub_fails

test_install_grub_wrong_first() {
	install_sandbox
	echo "the old grub.cfg" >"$GRUB_CFG"
	stage_release 7.3.3-volfread
	STUB_RELEASE=generic
	fails_with "the first GRUB entry would be" cmd_install || return 1
	equals "the old grub.cfg" "$(<"$GRUB_CFG")" || return 1
	equals "" "$(grub_top_level_release)"
}
ok "a grub.cfg that does not boot the new kernel first is not installed" test_install_grub_wrong_first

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

test_uninstall_keep_checks_first() {
	install_sandbox
	local release
	for release in 7.3.1-volfread 7.3.2-volfread 7.3.3-volfread; do
		stage_release "$release"
		(cmd_install) || return 1
	done
	owned_by_package() { [[ $1 == boot/vmlinuz-7.3.2-volfread ]]; }
	KEEP_KERNELS=1
	ARGS=()
	fails_with "belongs to a Slackware package" cmd_uninstall || return 1
	[[ -f $BOOT_DIR/vmlinuz-7.3.1-volfread && -f $STATE_DIR/7.3.1-volfread.info ]]
}
ok "uninstall removes nothing when one of the kernels cannot be removed" test_uninstall_keep_checks_first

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

