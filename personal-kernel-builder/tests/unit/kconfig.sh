# shellcheck shell=bash
# Unit tests: kernel config helpers. Sourced by tests/unit.sh
# shellcheck disable=SC2034,SC2153,SC2329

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

