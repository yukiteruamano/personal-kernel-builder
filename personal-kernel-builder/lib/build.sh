# shellcheck shell=bash
# Build commands: check, build and clean. Everything here runs without root, in a private
# copy of the sources under BUILD_ROOT, so /usr/src/linux stays as Slackware ships it.

# Variables of the user's environment that would change what the kernel's make builds,
# or where it leaves it
MAKE_ENV_DROPPED=(KBUILD_OUTPUT KBUILD_EXTMOD CROSS_COMPILE LLVM LLVM_IAS KCFLAGS KAFLAGS
	KCPPFLAGS KRUSTFLAGS LOCALVERSION KCONFIG_CONFIG KCONFIG_ALLCONFIG INSTALL_PATH
	INSTALL_MOD_PATH INSTALL_MOD_DIR INSTALL_MOD_STRIP MAKEFLAGS MFLAGS GNUMAKEFLAGS)

# kernel_make ARG...: the kernel's make, without those variables (ARCH stays: see
# check_build_arch)
kernel_make() {
	(
		unset -v "${MAKE_ENV_DROPPED[@]}"
		make "$@"
	)
}

# make_private_dir DIR: create DIR (mode 0700) or accept it only if it is ours and private
make_private_dir() {
	local dir=$1 owner mode
	[[ ! -L $dir ]] || die "$dir is a symlink"
	[[ -d $dir ]] || mkdir -m 0700 -- "$dir"
	read -r owner mode < <(stat -c '%u %a' -- "$dir")
	[[ $owner == "$EUID" && $mode == 700 ]] || die "$dir must be a directory owned by you with mode 700"
}

# source_version: kernel version of the sources in use; empty for upstream sources
# until --kernel-version or a download says which
source_version() {
	if [[ $KERNEL_SOURCE == upstream ]]; then
		upstream_known_version
	else
		src_version
	fi
}

# expected_release: release the sources in use and NAME produce (empty if not known yet)
expected_release() {
	local version
	version=$(source_version)
	[[ -z $version ]] || echo "$version-$NAME"
}

# prepare_tree [reuse]: lock WORK_DIR and set TREE to a private tree of the sources in use
# (a copy of SRC_DIR, or the kernel.org tarball unpacked), reusing the tree (and its
# objects) while the sources stay the same. "reuse" keeps the kernel.org release
# downloaded earlier instead of looking for a newer one
prepare_tree() {
	check_build_arch
	WORK_DIR=$(work_dir "$(id -un)")
	make_private_dir "$WORK_DIR"
	lock_file "$WORK_DIR/.lock"
	TREE=$WORK_DIR/src
	local source="" origin
	if [[ $KERNEL_SOURCE == upstream ]]; then
		prepare_upstream "${1:-}"
		origin="upstream $UPSTREAM_VERSION $(<"$UPSTREAM_DIR/linux-$UPSTREAM_VERSION.verified")"
	else
		[[ -f $SRC_DIR/Makefile ]] || die "$SRC_DIR/Makefile not found (is kernel-source installed?)"
		source=$(readlink -f -- "$SRC_DIR")
		origin="$source $(stat -c %Y -- "$source/Makefile")"
	fi
	if [[ -f $TREE/.pkb-origin && $(<"$TREE/.pkb-origin") == "$origin" ]]; then
		return 0
	fi
	check_space "$BUILD_ROOT" "$MIN_FREE_BUILD_MB"
	if [[ $KERNEL_SOURCE == upstream ]]; then
		extract_upstream "$UPSTREAM_VERSION"
	else
		copy_slackware_sources "$source"
	fi
	echo "$origin" >"$TREE/.pkb-origin"
}

# copy_slackware_sources SOURCE: make TREE a pristine copy of Slackware's kernel-source
copy_slackware_sources() {
	info "Copying $1 to $TREE"
	rm -rf -- "$TREE"
	cp -R --preserve=mode,timestamps -- "$1" "$TREE"
	# Slackware's kernel-source ships a configured tree: start from a pristine one
	kernel_make -C "$TREE" -s mrproper
}

# cmd_check: validate everything needed before building (read-only)
cmd_check() {
	CURRENT_STEP=check
	require_args 0 check
	if [[ $KERNEL_SOURCE == upstream ]]; then
		info "Checking sources: $(upstream_wanted) from kernel.org"
	else
		info "Checking sources in $SRC_DIR"
		[[ -f $SRC_DIR/Makefile ]] || die "$SRC_DIR/Makefile not found (is kernel-source installed?)"
	fi
	[[ -r $PERSONAL_CFG ]] || die "$PERSONAL_CFG not found: run '$PROG init' as root"
	check_build_arch
	check_config_arch "$PERSONAL_CFG"
	local src_ver cfg_ver release
	src_ver=$(source_version)
	cfg_ver=$(config_version "$PERSONAL_CFG")
	[[ -z $src_ver || $src_ver == "$cfg_ver" ]] ||
		warn "sources are $src_ver but personal.config was made for ${cfg_ver:-unknown}: run '$PROG config olddefconfig$SOURCE_FLAGS'"
	check_critical "$PERSONAL_CFG"
	check_signing "$PERSONAL_CFG"
	[[ $(config_value LOCALVERSION "$PERSONAL_CFG") == "-$NAME" ]] ||
		warn "personal.config LOCALVERSION is not -$NAME (build sets it anyway)"
	check_default_origin
	local tool missing=()
	local -a tools=(make gcc ld flex bison bc perl openssl zstd depmod grub-mkconfig flock)
	[[ $KERNEL_SOURCE != upstream ]] || tools+=(curl gpg xz sha256sum tar)
	for tool in "${tools[@]}"; do
		command -v "$tool" >/dev/null || missing+=("$tool")
	done
	if [[ $USE_INITRD == yes ]]; then
		command -v mkinitrd >/dev/null || missing+=(mkinitrd)
	fi
	((${#missing[@]} == 0)) || check_failed "missing tools: ${missing[*]}"
	check_space "$BUILD_ROOT" "$MIN_FREE_BUILD_MB"
	[[ $KERNEL_SOURCE != upstream ]] || check_space "$(upstream_dir)" "$MIN_FREE_CACHE_MB"
	check_space "$BOOT_DIR" "$MIN_FREE_BOOT_MB"
	check_space "$MODULES_DIR" "$MIN_FREE_MODULES_MB"
	grub_preflight
	[[ -d /sys/firmware/efi ]] || warn "not booted in UEFI mode"
	! secure_boot_enabled ||
		warn "Secure Boot is enabled: this kernel is not signed for it, so the firmware will refuse to boot it (disable Secure Boot, or sign the kernel with your own key)"
	release=$(expected_release)
	info "Release to build: ${release:-$(upstream_wanted) from kernel.org (config finds out which)}"
}

# secure_boot_enabled: true if the firmware enforces Secure Boot (the value is the byte
# after the four attribute bytes of the EFI variable)
secure_boot_enabled() {
	local var
	var=$(compgen -G "$EFI_VARS_DIR/SecureBoot-*" | head -1 || true)
	[[ -n $var && -r $var ]] || return 1
	[[ $(od -An -tu1 -j4 -N1 -- "$var" 2>/dev/null | tr -d ' ') == 1 ]]
}

# check_default_origin: warn when /boot/config moved since init imported it
check_default_origin() {
	[[ -f $DEFAULT_ORIGIN ]] || return 0
	local now
	now=$(readlink -f -- "$SLACKWARE_CONFIG" 2>/dev/null || true)
	[[ $now == "$(<"$DEFAULT_ORIGIN")" ]] ||
		warn "$SLACKWARE_CONFIG now points to ${now:-nothing}: run '$PROG init' to import the new default"
}

# cmd_build: compile personal.config in the private tree and stage the result for install
cmd_build() {
	CURRENT_STEP=build
	require_args 0 "build [--jobs N]"
	require_user build
	require_no_dry_run build
	[[ -r $PERSONAL_CFG ]] || die "$PERSONAL_CFG not found: run '$PROG init' as root"
	check_config_arch "$PERSONAL_CFG"
	[[ $(id -un) == "$BUILDER" ]] || warn "install only takes the build of BUILDER=${BUILDER:-unset}, not $(id -un)"
	prepare_tree reuse
	cd "$TREE" || die "cannot enter $TREE"
	# The private key must not outlive the build, even one that fails
	trap 'rm -f -- "$TREE/certs/signing_key.pem"' EXIT
	cp -- "$PERSONAL_CFG" .config
	set_localversion .config
	# The kernel generates this key when it is missing: a fresh one for every build
	set_config_str .config MODULE_SIG_KEY certs/signing_key.pem
	rm -f -- certs/signing_key.pem certs/signing_key.x509
	kernel_make -s olddefconfig
	check_critical .config
	check_signing .config
	local changes
	changes=$(config_changes "$PERSONAL_CFG" .config)
	if [[ -n $changes ]]; then
		head -20 <<<"$changes" >&2
		die "personal.config does not match these sources: run '$PROG config olddefconfig$SOURCE_FLAGS' first"
	fi
	local release log start=$SECONDS elapsed
	release=$(kernel_make -s kernelrelease)
	[[ $release == *"-$NAME" ]] || die "kernel release $release does not end in -$NAME"
	log=$WORK_DIR/build.log
	info "Compiling $release with $JOBS jobs (log: $log)"
	kernel_make -j"$JOBS" 2>&1 | tee "$log"
	stage_build "$release"
	elapsed=$((SECONDS - start))
	info "Built $release in $((elapsed / 60))m$((elapsed % 60))s: run '$PROG install' as root before rebooting"
}

# stage_build RELEASE: install modules and kernel files into WORK_DIR/stage, the only
# thing install (root) reads, so root never runs make on this tree
stage_build() {
	local release=$1 stage=$WORK_DIR/stage
	info "Staging $release in $stage"
	rm -rf -- "$stage"
	mkdir -p -- "$stage/boot"
	kernel_make -s INSTALL_MOD_PATH="$stage" modules_install
	[[ -d $stage/lib/modules/$release ]] || die "modules_install did not create $stage/lib/modules/$release"
	# They point into BUILD_ROOT, which does not survive a reboot
	rm -f -- "$stage/lib/modules/$release/build" "$stage/lib/modules/$release/source"
	# i386 and x86_64 both leave the image in arch/x86 (see SUPPORTED_ARCHS)
	cp -- arch/x86/boot/bzImage "$stage/boot/vmlinuz-$release"
	cp -- System.map "$stage/boot/System.map-$release"
	cp -- .config "$stage/boot/config-$release"
	cp -- "$WORK_DIR/build.log" "$stage/build.log"
	echo "$release" >"$stage/release"
	# Modules are signed by now: without the private key nothing else can be signed for this kernel
	rm -f -- certs/signing_key.pem
}

# cmd_clean: free the current user's build tree and staged build; with --all, the
# kernel.org downloads too
cmd_clean() {
	CURRENT_STEP=clean
	require_args 0 "clean [--all]"
	require_user clean
	require_no_dry_run clean
	local dir
	dir=$(work_dir "$(id -un)")
	if [[ -e $dir || -L $dir ]]; then
		make_private_dir "$dir"
		lock_file "$dir/.lock"
		info "Removing the build tree and the staged build in $dir"
		# upstream: where 1.12 kept its downloads
		rm -rf -- "$dir/src" "$dir/stage" "$dir/unpack" "$dir/upstream" "$dir/build.log" "$dir/rejected.config"
	else
		info "Nothing to clean in $dir"
	fi
	[[ $CLEAN_ALL == yes ]] || return 0
	open_upstream_cache
	info "Removing the kernel.org downloads in $UPSTREAM_DIR"
	# The keyring and the latest-release markers stay: the markers are what refuses a downgrade
	find "$UPSTREAM_DIR" -maxdepth 1 -type f \( -name 'linux-*' -o -name '*.part' -o -name releases.json \) -delete
}
