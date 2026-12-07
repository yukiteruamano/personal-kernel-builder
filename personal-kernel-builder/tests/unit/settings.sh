# shellcheck shell=bash
# Unit tests: settings. Sourced by tests/unit.sh
# shellcheck disable=SC2034,SC2153,SC2329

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


test_jobs_auto() {
	JOBS=auto
	nproc() { echo 12; }
	validate_settings
	equals 12 "$JOBS"
}
ok "JOBS=auto uses one job per CPU" test_jobs_auto

test_critical_prefix() {
	CRITICAL_OPTIONS="MODULES=y CONFIG_XFS_FS=y"
	fails_with "write XFS_FS=y, without CONFIG_" validate_settings
}
ok "validate_settings rejects CRITICAL_OPTIONS written with CONFIG_" test_critical_prefix

test_critical_value() {
	CRITICAL_OPTIONS="XFS_FS=Y"
	fails_with "must be NAME, NAME=y or NAME=m" validate_settings
}
ok "validate_settings rejects a CRITICAL_OPTIONS value other than y or m" test_critical_value

test_verify_modules_name() {
	VERIFY_MODULES="thinkpad_acpi ../x"
	fails_with "is not a module name" validate_settings
}
ok "validate_settings rejects a VERIFY_MODULES entry that is not a module" test_verify_modules_name

test_cache_dir_relative() {
	CACHE_DIR=cache
	fails_with "CACHE_DIR must be an absolute path" validate_settings
}
ok "validate_settings rejects a relative CACHE_DIR" test_cache_dir_relative

test_cli_version() {
	local version
	version=$(sed -n 's/^VERSION=//p' "$TEST_DIR/../personal-kernel-builder")
	[[ $version =~ ^[0-9]+\.[0-9]+$ ]] || return 1
	equals "personal-kernel-builder $version" "$("$TEST_DIR/../personal-kernel-builder" --version)" || return 1
	# The package must carry the same version
	equals "$version" "$(sed -n 's/^VERSION=${VERSION:-\(.*\)}$/\1/p' "$TEST_DIR/../personal-kernel-builder.SlackBuild")"
}
ok "--version prints the version of the SlackBuild" test_cli_version

test_installed_layout() {
	# As a package installs it: <prefix>/bin and <prefix>/share/personal-kernel-builder
	local prefix=$SANDBOX/prefix
	mkdir -p "$prefix/bin" "$prefix/share/personal-kernel-builder"
	cp "$TEST_DIR/../personal-kernel-builder" "$prefix/bin/"
	cp "$LIB_DIR"/*.sh "$prefix/share/personal-kernel-builder/"
	[[ $("$prefix/bin/personal-kernel-builder" --help) == *"Usage: personal-kernel-builder"* ]] || return 1
	# Options are read after the libraries are loaded
	fails_with "no command given" "$prefix/bin/personal-kernel-builder"
}
ok "the script finds its libraries under any prefix" test_installed_layout
