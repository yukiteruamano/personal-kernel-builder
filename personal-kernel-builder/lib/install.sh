# shellcheck shell=bash
# Root commands that change /boot, /lib/modules and GRUB: install, uninstall, adopt.

# cmd_install: copy a staged build into the system and make it GRUB's default entry
cmd_install() {
	CURRENT_STEP=install
	require_args 0 "install [--initrd]"
	require_root install
	lock_system
	find_stage
	snapshot_stage
	local release
	release=$(<"$SNAPSHOT/release")
	valid_release "$release" || die "invalid release in the stage: $release"
	[[ $release == *"-$NAME" ]] || die "staged $release does not end in -$NAME (NAME changed? rebuild)"
	check_not_running "$release"
	check_snapshot "$release"
	grub_preflight
	check_space "$BOOT_DIR" "$MIN_FREE_BOOT_MB"
	check_space "$MODULES_DIR" "$(modules_space_mb "$release")"
	install_files "$release"
	if [[ $USE_INITRD == yes ]]; then
		make_initrd "$release"
	elif [[ -e $BOOT_DIR/initrd-$release.img ]]; then
		# GRUB pairs any initrd named like the kernel, even one left by an older install
		info "Removing the initrd an older install of $release left"
		remove_initrd "$release"
	fi
	register_release "$release" installed
	keep_build_log "$release"
	save_grub_defaults
	set_grub_top_level "$release"
	update_grub "$release"
	info "Installed $release as the default kernel. Reboot, then run '$PROG verify'."
}

# find_stage: set STAGE_DIR to BUILDER's finished build
find_stage() {
	[[ -n $BUILDER ]] || die "BUILDER is not set: run '$PROG init --builder USER'"
	local dir
	dir=$(work_dir "$BUILDER")
	[[ -d $dir && ! -L $dir ]] || die "$dir not found: run '$PROG build' as $BUILDER first (before rebooting)"
	local owner mode
	read -r owner mode < <(stat -c '%U %a' -- "$dir")
	[[ $owner == "${dir##*/personal-kernel-builder-}" && $mode == 700 ]] ||
		die "$dir must belong to the user it is named after and have mode 700"
	lock_existing "$dir/.lock"
	STAGE_DIR=$dir/stage
	[[ -f $STAGE_DIR/release ]] || die "no finished build in $STAGE_DIR: run '$PROG build'"
}

# check_not_running RELEASE: refuse to replace the running kernel without --force: every
# build signs its modules with a new key, so the running kernel could not load them
check_not_running() {
	[[ $1 == "$(uname -r)" && $FORCE == no ]] || return 0
	die "$1 is the running kernel: its new modules are signed with a key it does not know, so it could not load any module until you reboot. Boot another kernel first, or pass --force"
}

# snapshot_stage: copy the user's stage into a root-only directory, so nothing can
# change it between the checks and the copy into the system. Files are read with
# BUILDER's permissions: a hard link to a file only root may read is never copied
snapshot_stage() {
	SNAPSHOT=$(mktemp -d "$BUILD_ROOT/pkb-install.XXXXXX")
	trap 'rm -rf -- "$SNAPSHOT"' EXIT
	info "Copying $STAGE_DIR to $SNAPSHOT"
	local odd path
	odd=$(find "$STAGE_DIR" -mindepth 1 ! -type f ! -type d -print -quit)
	[[ -z $odd ]] || die "unexpected symlink or special file in the stage: ${odd#"$STAGE_DIR"/}"
	local -a reader=(cat --)
	if [[ $EUID -eq 0 ]]; then
		reader=(setpriv --reuid="$BUILDER" --regid="$(id -gn -- "$BUILDER")" --init-groups -- cat --)
	fi
	# find lists each directory before its contents
	while IFS= read -r -d '' path; do
		path=${path#"$STAGE_DIR"/}
		if [[ -d $STAGE_DIR/$path ]]; then
			mkdir -m 0755 -- "$SNAPSHOT/$path"
		else
			"${reader[@]}" "$STAGE_DIR/$path" >"$SNAPSHOT/$path"
			chmod 0644 -- "$SNAPSHOT/$path"
			touch -r "$STAGE_DIR/$path" -- "$SNAPSHOT/$path"
		fi
	done < <(find "$STAGE_DIR" -mindepth 1 -print0)
}

# check_snapshot RELEASE: accept only regular files and directories in the expected places
check_snapshot() {
	local release=$1 odd
	odd=$(find "$SNAPSHOT" -mindepth 1 ! -type f ! -type d -print -quit)
	[[ -z $odd ]] || die "unexpected symlink or special file in the stage: ${odd#"$SNAPSHOT"/}"
	odd=$(find "$SNAPSHOT" -mindepth 1 -maxdepth 3 \
		! -path "$SNAPSHOT/release" ! -path "$SNAPSHOT/build.log" \
		! -path "$SNAPSHOT/boot" ! -path "$SNAPSHOT/boot/vmlinuz-$release" \
		! -path "$SNAPSHOT/boot/System.map-$release" ! -path "$SNAPSHOT/boot/config-$release" \
		! -path "$SNAPSHOT/lib" ! -path "$SNAPSHOT/lib/modules" ! -path "$SNAPSHOT/lib/modules/$release" \
		-print -quit)
	[[ -z $odd ]] || die "unexpected file in the stage: ${odd#"$SNAPSHOT"/}"
	local file
	for file in "boot/vmlinuz-$release" "boot/System.map-$release" "boot/config-$release"; do
		[[ -s $SNAPSHOT/$file ]] || die "missing $file in the stage"
	done
	[[ -d $SNAPSHOT/lib/modules/$release/kernel ]] || die "missing modules in the stage"
}

# modules_space_mb RELEASE: free space (MiB) the staged modules need, with some margin
modules_space_mb() {
	local size
	size=$(du -sm -- "$SNAPSHOT/lib/modules/$1" | cut -f1)
	echo $((size + 16))
}

# install_files RELEASE: modules into /lib/modules, kernel files into /boot. Everything
# is first copied under temporary names, and only when all of it is there is it renamed
# into place: a copy that fails half way (disk full) leaves what was installed untouched
install_files() {
	local release=$1 file
	owned_by_package "boot/vmlinuz-$release" && die "$BOOT_DIR/vmlinuz-$release belongs to a Slackware package"
	[[ $release != "$(uname -r)" ]] || warn "replacing the modules of the running kernel: it cannot load modules until you reboot"
	local new=$MODULES_DIR/$release.pkb-new old=$MODULES_DIR/$release.pkb-old
	info "Copying modules and kernel files next to $MODULES_DIR/$release and into $BOOT_DIR"
	run rm -rf -- "$new" "$old"
	run cp -dR --preserve=mode,timestamps -- "$SNAPSHOT/lib/modules/$release" "$new" ||
		abort_install "$release" "could not copy the modules into $MODULES_DIR"
	# Dot files: grub-mkconfig only lists vmlinuz-*
	for file in vmlinuz System.map config; do
		run cp --preserve=mode,timestamps -- "$SNAPSHOT/boot/$file-$release" "$BOOT_DIR/.$file-$release.pkb-new" ||
			abort_install "$release" "could not copy $file-$release into $BOOT_DIR"
	done
	info "Installing $release"
	# Renames inside one filesystem: they need no space
	[[ ! -e $MODULES_DIR/$release ]] || run mv -- "$MODULES_DIR/$release" "$old"
	if ! run mv -- "$new" "$MODULES_DIR/$release"; then
		[[ ! -e $old ]] || mv -- "$old" "$MODULES_DIR/$release"
		abort_install "$release" "could not rename the modules in $MODULES_DIR"
	fi
	for file in vmlinuz System.map config; do
		run mv -f -- "$BOOT_DIR/.$file-$release.pkb-new" "$BOOT_DIR/$file-$release" ||
			die "could not rename $file-$release in $BOOT_DIR: $release is half installed, run '$PROG install' again"
	done
	run rm -rf -- "$old"
	run depmod -a "$release"
}

# abort_install RELEASE MESSAGE: drop the temporary copies of a failed install and stop
abort_install() {
	local file
	rm -rf -- "$MODULES_DIR/$1.pkb-new"
	for file in vmlinuz System.map config; do
		rm -f -- "$BOOT_DIR/.$file-$1.pkb-new"
	done
	die "$2: nothing was replaced"
}

# make_initrd RELEASE: /boot/initrd-RELEASE.img with Slackware's mkinitrd
make_initrd() {
	local release=$1 uuid fstype image tree
	uuid=${ROOT_UUID:-$(findmnt -no UUID /)}
	[[ -n $uuid ]] || die "could not determine the UUID of /"
	fstype=$(findmnt -no FSTYPE /)
	[[ -n $fstype ]] || die "could not determine the filesystem type of /"
	# GRUB only pairs an initrd named like the kernel: vmlinuz-<release> -> initrd-<release>.img
	image="$BOOT_DIR/initrd-$release.img"
	# Own tree: -c wipes it, and /boot/initrd-tree belongs to the generic kernel's initrd
	tree="$BOOT_DIR/initrd-tree-$release"
	info "Creating $image (root=UUID=$uuid${RESUME_DEV:+, resume=$RESUME_DEV})"
	local -a resume=()
	[[ -z $RESUME_DEV ]] || resume=(-h "$RESUME_DEV")
	# No -m module list: the root disk and filesystem drivers must be built in
	# (list them as NAME=y in CRITICAL_OPTIONS)
	run mkinitrd -c -k "$release" -s "$tree" -f "$fstype" -r "UUID=$uuid" "${resume[@]}" -u -o "$image"
}

# remove_initrd RELEASE: delete the initrd of RELEASE and the tree mkinitrd built it from
remove_initrd() {
	run rm -rf -- "$BOOT_DIR/initrd-$1.img" "$BOOT_DIR/initrd-tree-$1"
}

# register_release RELEASE HOW: record RELEASE so uninstall may remove it later
register_release() {
	local name=$NAME
	# An adopted kernel may carry another name; names may contain hyphens
	[[ $1 == *"-$NAME" ]] || name=${1#*-}
	info "Registering $1 in $STATE_DIR"
	run install -d -m 0755 "$STATE_DIR"
	if [[ $DRY_RUN == no ]]; then
		printf 'release=%s\nname=%s\n%s=%s\n' "$1" "$name" "$2" "$(date '+%F %T')" >"$STATE_DIR/$1.info"
	fi
}

# keep_build_log RELEASE: save the build log next to the tool's own log
keep_build_log() {
	run install -d -m 0755 "$LOG_DIR"
	run cp -- "$SNAPSHOT/build.log" "$LOG_DIR/build-$1-$(date +%Y%m%d-%H%M%S).log"
	prune_old "$KEEP_LOGS" "$LOG_DIR/build-*.log"
}

# cmd_uninstall: remove registered personal kernels and fix GRUB's default
cmd_uninstall() {
	CURRENT_STEP=uninstall
	require_root uninstall
	local -a targets
	if [[ -n $KEEP_KERNELS ]]; then
		require_args 0 "uninstall --keep N"
		mapfile -t targets < <(registered_releases | head -n "-$KEEP_KERNELS")
	else
		require_args 1 "uninstall <release> | --keep N"
		targets=("${ARGS[0]}")
	fi
	((${#targets[@]})) || { info "Nothing to uninstall"; return 0; }
	lock_system
	local release top removed=no count=0
	# Every target is checked before any is removed
	for release in "${targets[@]}"; do
		valid_release "$release" || die "invalid release: $release"
		is_registered "$release" || die "$release is not registered (see '$PROG status'; '$PROG adopt' it first)"
		owned_by_package "boot/vmlinuz-$release" && die "$BOOT_DIR/vmlinuz-$release belongs to a Slackware package"
		[[ $release != "$(uname -r)" || -n $KEEP_KERNELS ]] || die "$release is the running kernel"
	done
	top=$(grub_top_level_release)
	for release in "${targets[@]}"; do
		if [[ $release == "$(uname -r)" ]]; then
			warn "keeping $release: it is the running kernel"
			continue
		fi
		remove_release "$release"
		count=$((count + 1))
		[[ $release != "$top" ]] || removed=yes
	done
	((count)) || { info "Nothing was removed"; return 0; }
	save_grub_defaults
	if [[ $removed == yes ]]; then
		set_grub_top_level "$(newest_installed)"
	fi
	update_grub
}

# remove_release RELEASE: delete the files install puts in /boot and /lib/modules (the
# caller checked that no package owns them)
remove_release() {
	local release=$1
	info "Removing $release"
	run rm -f -- "$BOOT_DIR/vmlinuz-$release" "$BOOT_DIR/System.map-$release" "$BOOT_DIR/config-$release"
	run rm -rf -- "$MODULES_DIR/$release"
	remove_initrd "$release"
	run rm -f -- "$STATE_DIR/$release.info"
}

# newest_installed: newest registered release whose kernel is still in /boot
newest_installed() {
	local release newest=""
	while read -r release; do
		[[ ! -f $BOOT_DIR/vmlinuz-$release ]] || newest=$release
	done < <(registered_releases)
	echo "$newest"
}

# cmd_adopt: register a personal kernel installed by other means, so uninstall can remove it
cmd_adopt() {
	CURRENT_STEP=adopt
	require_root adopt
	require_args 1 "adopt <release>"
	local release=${ARGS[0]}
	valid_release "$release" || die "invalid release: $release"
	[[ -f $BOOT_DIR/vmlinuz-$release ]] || die "$BOOT_DIR/vmlinuz-$release not found"
	owned_by_package "boot/vmlinuz-$release" && die "$release belongs to a Slackware package"
	is_registered "$release" && die "$release is already registered"
	register_release "$release" adopted
}
