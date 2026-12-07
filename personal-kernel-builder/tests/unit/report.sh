# shellcheck shell=bash
# Unit tests: init, verify, status and updates. Sourced by tests/unit.sh
# shellcheck disable=SC2034,SC2153,SC2329

# --- init ---------------------------------------------------------------------
test_init_dry_run() {
	build_sandbox
	ETC_DIR=$SANDBOX/etc-new
	CONF_FILE=$ETC_DIR/pkb.conf
	PERSONAL_CFG=$ETC_DIR/personal.config
	DEFAULT_CFG=$ETC_DIR/default.config
	BACKUP_DIR=$ETC_DIR/backups
	BOOT_DIR=$SANDBOX/boot
	SLACKWARE_CONFIG=$SANDBOX/boot/config
	mkdir -p "$BOOT_DIR"
	echo "# Linux/x86 7.3.3 Kernel Configuration" >"$SLACKWARE_CONFIG"
	DRY_RUN=yes
	local output
	output=$(cmd_init 2>&1) || { echo "$output"; return 1; }
	[[ $output == *"Importing Slackware's default config"* && $output == *"[dry-run]"* ]] || { echo "$output"; return 1; }
	[[ ! -e $ETC_DIR ]]
}
ok "init --dry-run names its steps and creates nothing" test_init_dry_run

test_init_other_arch() {
	build_sandbox
	SLACKWARE_CONFIG=$SANDBOX/boot/config
	mkdir -p "$SANDBOX/boot"
	echo "# Linux/x86 7.3.3 Kernel Configuration" >"$SLACKWARE_CONFIG"
	IMPORT_CONFIG=$SANDBOX/arm.config
	echo "# Linux/arm64 7.3.3 Kernel Configuration" >"$IMPORT_CONFIG"
	DRY_RUN=yes
	fails_with "only i386 and x86_64 are supported" cmd_init
}
ok "init rejects a config of another architecture" test_init_other_arch

test_init_needs_builder() {
	build_sandbox
	BUILDER=""
	logname() { return 1; }
	DRY_RUN=yes
	fails_with "who builds the kernel?" cmd_init
}
ok "init asks for --builder when it cannot tell who builds" test_init_needs_builder

# --- verify -------------------------------------------------------------------
# supply NAME KEY=VALUE...: a power supply with those sysfs attributes
supply() {
	local dir=$POWER_SUPPLY_DIR/$1 attribute
	mkdir -p "$dir"
	for attribute in "${@:2}"; do
		echo "${attribute#*=}" >"$dir/${attribute%%=*}"
	done
}

# power_sandbox: no power supplies
power_sandbox() {
	POWER_SUPPLY_DIR=$SANDBOX/power
	rm -rf "$POWER_SUPPLY_DIR"
	mkdir -p "$POWER_SUPPLY_DIR"
}

test_verify_charging() {
	power_sandbox
	supply ADP1 type=Mains online=1
	supply BAT1 type=Battery status=Charging capacity=40
	# The battery of a mouse is not the machine's
	supply hidpp_battery_0 type=Battery scope=Device status=Discharging capacity=10
	verify_charging
}
ok "verify accepts a battery that charges, whatever its name" test_verify_charging

test_verify_thresholds() {
	power_sandbox
	supply AC type=Mains online=0
	supply ucsi-source-psy-1 type=USB online=1
	supply BAT0 type=Battery status="Not charging" capacity=80 \
		charge_control_start_threshold=75 charge_control_end_threshold=80
	[[ $(verify_charging 2>&1) == *"only charges below 75%"* ]]
}
ok "verify explains a battery held by its charge thresholds" test_verify_thresholds

test_verify_not_charging() {
	power_sandbox
	supply AC type=Mains online=1
	supply BAT0 type=Battery status=Discharging capacity=50
	verify_charging
}
fails "verify fails when a battery does not charge for no known reason" test_verify_not_charging

test_verify_no_battery() {
	power_sandbox
	supply AC type=Mains online=1
	fails_with "no battery found" verify_charging
}
ok "verify fails when the battery is missing" test_verify_no_battery

test_verify() {
	power_sandbox
	supply AC type=Mains online=0
	supply BAT0 type=Battery status=Discharging capacity=50
	uname() { echo 7.3.3-volfread; }
	ARGS=()
	VERIFY_MODULES=""
	VERIFY_BATTERY=yes
	[[ $(cmd_verify 2>&1) == *"Verify OK"* ]] || return 1
	VERIFY_MODULES=no_such_module_loaded
	fails_with "verify found 1 problem(s)" cmd_verify || return 1
	uname() { echo 7.3.3-generic; }
	fails_with "not running the -volfread kernel" cmd_verify
}
ok "verify checks the release, the modules and the battery" test_verify

# --- status and updates ---------------------------------------------------------
test_status() {
	build_sandbox
	install_sandbox
	touch "$STATE_DIR/7.3.2-volfread.info" "$BOOT_DIR/vmlinuz-7.3.2-volfread" "$STATE_DIR/7.3.1-volfread.info"
	echo 'GRUB_TOP_LEVEL="'"$BOOT_DIR"'/vmlinuz-7.3.2-volfread"' >>"$GRUB_DEFAULTS"
	uname() { echo 7.3.2-volfread; }
	ARGS=()
	local output
	output=$(cmd_status 2>&1) || { echo "$output"; return 1; }
	[[ $output == *"Name: -volfread (next release: 7.3.3-volfread)"* &&
		$output == *"7.3.2-volfread [running] [default]"* &&
		$output == *"7.3.1-volfread [missing in $BOOT_DIR]"* ]] || { echo "$output"; return 1; }
}
ok "status shows the next release and the installed kernels" test_status

test_status_series() {
	build_sandbox
	install_sandbox
	KERNEL_SOURCE=upstream
	KERNEL_SERIES=6.12
	rm -rf "$CACHE_DIR"
	ARGS=()
	local output
	output=$(cmd_status 2>&1) || { echo "$output"; return 1; }
	[[ $output == *"Sources: kernel.org, the latest 6.12 release (downloaded: none)"* ]] || { echo "$output"; return 1; }
}
ok "status names the series --upstream follows" test_status_series

test_updates() {
	build_sandbox
	install_sandbox
	ARGS=()
	[[ $(cmd_updates) == *"No -volfread kernel is installed"* ]] || return 1
	touch "$STATE_DIR/7.3.2-volfread.info" "$STATE_DIR/7.9.9-other.info"
	[[ $(cmd_updates) == *"Newer than the installed 7.3.2-volfread"* ]] || return 1
	touch "$STATE_DIR/7.3.3-volfread.info"
	[[ $(cmd_updates) == *"Up to date: 7.3.3-volfread is installed"* ]]
}
ok "updates compares the sources with the newest installed kernel" test_updates

test_updates_upstream() {
	upstream_sandbox
	install_sandbox
	announce 9.9.1
	touch "$STATE_DIR/9.9.0-volfread.info"
	ARGS=()
	local output
	output=$(cmd_updates) || return 1
	[[ $output == *"kernel.org: the latest stable release is 9.9.1"* && $output == *"Newer than the installed 9.9.0-volfread"* ]] || { echo "$output"; return 1; }
	# Asking downloads nothing
	! grep -q 'tar\.xz' "$SANDBOX/requests" || return 1
	# A series is compared with the kernels of that series only
	announce 9.9.1 8.4.20
	KERNEL_SERIES=8.4
	[[ $(cmd_updates) == *"No 8.4 -volfread kernel is installed"* ]] || return 1
	touch "$STATE_DIR/8.4.3-volfread.info"
	[[ $(cmd_updates) == *"Newer than the installed 8.4.3-volfread"* ]] || return 1
	touch "$STATE_DIR/8.4.20-volfread.info"
	[[ $(cmd_updates) == *"Up to date: 8.4.20-volfread is installed"* ]]
}
if [[ $EUID -ne 0 ]] && command -v gpg >/dev/null; then
	ok "updates asks kernel.org without downloading the kernel" test_updates_upstream
fi

test_diff_release() {
	build_sandbox
	install_sandbox
	cp "$PERSONAL_CFG" "$BOOT_DIR/config-7.3.2-volfread"
	echo "CONFIG_EXTRA=y" >>"$PERSONAL_CFG"
	ARGS=(7.3.2-volfread)
	local output
	output=$(cmd_diff) || return 1
	[[ $output == *"config-7.3.2-volfread to $PERSONAL_CFG"* && $output == *"+CONFIG_EXTRA=y"* ]] || { echo "$output"; return 1; }
	ARGS=(7.3.0-volfread)
	fails_with "backup id must look like" cmd_diff
}
ok "diff compares personal.config with the config of an installed release" test_diff_release
