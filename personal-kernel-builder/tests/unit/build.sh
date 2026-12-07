# shellcheck shell=bash
# Unit tests: check, build and clean. Sourced by tests/unit.sh
# shellcheck disable=SC2034,SC2153,SC2329

# build_sandbox: Slackware sources of 7.3.3, a personal.config for them and an empty build
# directory
build_sandbox() {
	KERNEL_SOURCE=slackware
	KERNEL_VERSION=""
	KERNEL_SERIES=""
	DRY_RUN=no
	ARGS=()
	BUILDER=$(id -un)
	JOBS=3
	CRITICAL_OPTIONS="MODULES=y MODULE_SIG"
	SRC_DIR=$SANDBOX/linux
	WORK_DIR=$(work_dir "$BUILDER")
	rm -rf "$SRC_DIR" "$WORK_DIR" "$SANDBOX/make.log"
	mkdir -p "$SRC_DIR"
	printf 'VERSION = 7\nPATCHLEVEL = 3\nSUBLEVEL = 3\nEXTRAVERSION =\n' >"$SRC_DIR/Makefile"
	{
		echo "# Linux/x86 7.3.3 Kernel Configuration"
		echo "CONFIG_MODULES=y"
		echo "CONFIG_MODULE_SIG=y"
		echo "CONFIG_MODULE_SIG_ALL=y"
		echo 'CONFIG_MODULE_SIG_KEY="certs/signing_key.pem"'
		echo 'CONFIG_LOCALVERSION="-volfread"'
	} >"$PERSONAL_CFG"
	unset ARCH
	uname() { echo x86_64; }
	check_space() { :; }
	COMPILE_FAILS=no
}

# make ARG...: stand-in for the kernel's make. It logs each call with the KBUILD_OUTPUT
# it sees, and leaves what the real targets leave
make() {
	local dir=. target="" mod_path="" arg
	while (($#)); do
		case $1 in
		-C) dir=$2; shift ;;
		INSTALL_MOD_PATH=*) mod_path=${1#*=} ;;
		-*) ;;
		*) target=$1 ;;
		esac
		shift
	done
	echo "${target:-all} KBUILD_OUTPUT=${KBUILD_OUTPUT-unset}" >>"$SANDBOX/make.log"
	case $target in
	kernelrelease) echo 7.3.3-volfread ;;
	modules_install)
		mkdir -p "$mod_path/lib/modules/7.3.3-volfread/kernel"
		echo ko >"$mod_path/lib/modules/7.3.3-volfread/kernel/a.ko"
		ln -s "$PWD" "$mod_path/lib/modules/7.3.3-volfread/build"
		;;
	"")
		mkdir -p "$dir/arch/x86/boot" "$dir/certs"
		echo key >"$dir/certs/signing_key.pem"
		[[ $COMPILE_FAILS == no ]] || return 2
		echo image >"$dir/arch/x86/boot/bzImage"
		echo map >"$dir/System.map"
		;;
	esac
}

test_build() {
	build_sandbox
	export KBUILD_OUTPUT=/somewhere/else
	cmd_build || return 1
	local stage=$WORK_DIR/stage
	equals 7.3.3-volfread "$(<"$stage/release")" || return 1
	equals image "$(<"$stage/boot/vmlinuz-7.3.3-volfread")" || return 1
	[[ -s $stage/boot/System.map-7.3.3-volfread && -s $stage/boot/config-7.3.3-volfread ]] || return 1
	[[ -f $stage/lib/modules/7.3.3-volfread/kernel/a.ko && -f $stage/build.log ]] || return 1
	# Nothing in the stage may point into the build tree, and the key must be gone
	[[ ! -e $stage/lib/modules/7.3.3-volfread/build && ! -e $WORK_DIR/src/certs/signing_key.pem ]] || return 1
	# The user's environment does not reach make
	! grep -qv 'KBUILD_OUTPUT=unset$' "$SANDBOX/make.log"
}

test_build_fails() {
	build_sandbox
	COMPILE_FAILS=yes
	cmd_build
}

test_build_failed_cleanly() {
	WORK_DIR=$(work_dir "$(id -un)")
	# The failed build did create the key
	grep -q '^all ' "$SANDBOX/make.log" || return 1
	[[ ! -e $WORK_DIR/src/certs/signing_key.pem && ! -e $WORK_DIR/stage/release ]]
}

test_build_other_name() {
	build_sandbox
	NAME=other
	fails_with "does not end in -other" cmd_build
}

test_build_config_drift() {
	build_sandbox
	# olddefconfig turns an option of personal.config off
	make() {
		[[ " $* " != *" olddefconfig "* ]] ||
			sed -i 's/^CONFIG_MODULES=y$/CONFIG_MODULES=y\n# CONFIG_MODULE_SIG_ALL is not set/; /^CONFIG_MODULE_SIG_ALL=y$/d; /^CONFIG_MODULE_SIG=y$/d' .config
	}
	CRITICAL_OPTIONS="MODULES=y"
	fails_with "does not match these sources" cmd_build
}

test_who_looks_for_releases() {
	build_sandbox
	# Stop at prepare_tree, noting how it was asked for the sources
	prepare_tree() {
		echo "${1:-look}" >>"$SANDBOX/prepare.log"
		exit 0
	}
	rm -f "$SANDBOX/prepare.log"
	(cmd_build)
	ARGS=(olddefconfig)
	(cmd_config)
	equals "reuse look" "$(paste -sd' ' "$SANDBOX/prepare.log")"
}

test_check() {
	build_sandbox
	printf 'GRUB_TIMEOUT=5\nGRUB_DISABLE_LINUX_UUID=true\n' >"$GRUB_DEFAULTS"
	BOOT_DIR=$SANDBOX/boot
	MODULES_DIR=$SANDBOX/modules
	EFI_VARS_DIR=$SANDBOX/efivars
	rm -rf "$EFI_VARS_DIR"
	mkdir -p "$BOOT_DIR" "$MODULES_DIR" "$EFI_VARS_DIR"
	# Tools missing on the test machine only warn in a dry run
	DRY_RUN=yes
	local output
	output=$(cmd_check 2>&1) || { echo "$output"; return 1; }
	[[ $output == *"Release to build: 7.3.3-volfread"* && $output != *"Secure Boot"* ]] || { echo "$output"; return 1; }
	printf '\006\000\000\000\001' >"$EFI_VARS_DIR/SecureBoot-8be4df61-93ca-11d2-aa0d-00e098032b8c"
	[[ $(cmd_check 2>&1) == *"Secure Boot is enabled"* ]] || return 1
	printf '\006\000\000\000\000' >"$EFI_VARS_DIR/SecureBoot-8be4df61-93ca-11d2-aa0d-00e098032b8c"
	[[ $(cmd_check 2>&1) != *"Secure Boot"* ]]
}

test_check_wrong_version() {
	build_sandbox
	sed -i 's/7\.3\.3 Kernel/7.2.0 Kernel/' "$PERSONAL_CFG"
	DRY_RUN=yes
	[[ $(cmd_check 2>&1) == *"sources are 7.3.3 but personal.config was made for 7.2.0"* ]]
}

test_clean_foreign_dir() {
	build_sandbox
	ln -s "$SANDBOX/linux" "$WORK_DIR"
	fails_with "is a symlink" cmd_clean || return 1
	[[ -f $SANDBOX/linux/Makefile ]]
}

if [[ $EUID -eq 0 ]]; then
	echo "skipped: build tests (build refuses to run as root)" >&2
else
	ok "build compiles in the private tree and stages kernel, modules and log" test_build
	fails "build stops when the compilation fails" test_build_fails
	ok "a failed build leaves no signing key and no stage" test_build_failed_cleanly
	ok "build refuses a release that does not end in -NAME" test_build_other_name
	ok "build refuses a personal.config that olddefconfig changes" test_build_config_drift
	ok "clean refuses a build directory that is a symlink" test_clean_foreign_dir
	ok "build keeps the downloaded release, config looks for a newer one" test_who_looks_for_releases
fi
ok "check reports the release to build and warns about Secure Boot" test_check
ok "check warns when personal.config was made for other sources" test_check_wrong_version
