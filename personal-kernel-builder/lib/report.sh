# shellcheck shell=bash
# Read-only reports: verify (the running kernel), status (everything the tool manages)
# and updates (whether newer sources exist).

# sysfs_read FILE: contents of a sysfs attribute, or "n/a" when missing
sysfs_read() {
	cat -- "$1" 2>/dev/null || echo n/a
}

# amd_pmc_device_present: true when firmware exposes the AMD PMC (AMDI0005+),
# which only happens with s0ix ("Windows and Linux" sleep state in the BIOS)
amd_pmc_device_present() {
	compgen -G '/sys/bus/acpi/devices/AMDI000[5-9AB]:*' >/dev/null
}

# mains_online: 1 if a mains or USB power supply is online, 0 if none is, n/a without any
mains_online() {
	local supply online state=n/a
	for supply in "$POWER_SUPPLY_DIR"/*; do
		[[ $(sysfs_read "$supply/type") == @(Mains|USB*) ]] || continue
		online=$(sysfs_read "$supply/online")
		[[ $online != 1 ]] || { echo 1; return 0; }
		[[ $online != 0 ]] || state=0
	done
	echo "$state"
}

# verify_battery SUPPLY AC: show the state of one battery and explain why it is not
# charging; fails only when there is no known reason
verify_battery() {
	local supply=$1 ac=$2 name=${1##*/}
	local status capacity start stop behaviour
	status=$(sysfs_read "$supply/status")
	capacity=$(sysfs_read "$supply/capacity")
	start=$(sysfs_read "$supply/charge_control_start_threshold")
	stop=$(sysfs_read "$supply/charge_control_end_threshold")
	behaviour=$(sysfs_read "$supply/charge_behaviour")
	info "$name: status=$status capacity=$capacity% thresholds=$start-$stop% behaviour=$behaviour (mains online=$ac)"
	[[ $ac == 1 && $status != Charging && $status != Full ]] || return 0
	if [[ $behaviour == *"[inhibit-charge"* ]]; then
		warn "$name: charging is inhibited: echo auto > $supply/charge_behaviour"
	elif [[ $start =~ ^[0-9]+$ && $capacity =~ ^[0-9]+$ ]] && ((capacity >= start)); then
		warn "$name: its charge thresholds hold it: it only charges below $start% (stops at $stop%); lower $supply/charge_control_start_threshold to charge it now"
	else
		warn "$name: mains is online but the battery is '$status' with no threshold reason: check dmesg (battery, ucsi, EC), the charger and the cable"
		return 1
	fi
}

# verify_charging: check every system battery (not the ones of mice or keyboards, whose
# scope is Device); fails when one has a problem or there is none
verify_charging() {
	local supply ac found=no problems=0
	ac=$(mains_online)
	for supply in "$POWER_SUPPLY_DIR"/*; do
		[[ $(sysfs_read "$supply/type") == Battery && $(sysfs_read "$supply/scope") != Device ]] || continue
		found=yes
		verify_battery "$supply" "$ac" || problems=$((problems + 1))
	done
	if [[ $found == no ]]; then
		warn "no battery found (ACPI_BATTERY missing or battery not detected)"
		return 1
	fi
	((problems == 0))
}

# cmd_verify: check the running kernel after rebooting into it (read-only)
cmd_verify() {
	CURRENT_STEP=verify
	require_args 0 verify
	local running module problems=0
	local -a modules
	running=$(uname -r)
	info "Running kernel: $running"
	[[ $running == *"-$NAME" ]] || die "not running the -$NAME kernel: reboot into it first"
	read -ra modules <<<"$VERIFY_MODULES"
	for module in "${modules[@]}"; do
		if [[ -d /sys/module/$module ]]; then
			info "module $module: loaded"
		elif [[ $module == amd_pmc ]] && ! amd_pmc_device_present; then
			info "module amd_pmc: skipped (no AMD PMC ACPI device: firmware uses S3 deep sleep)"
		else
			warn "module $module: not loaded"
			problems=$((problems + 1))
		fi
	done
	local tainted
	tainted=$(sysfs_read /proc/sys/kernel/tainted)
	[[ $tainted == 0 ]] || warn "kernel is tainted ($tainted): see dmesg"
	if [[ $VERIFY_BATTERY == yes ]]; then
		verify_charging || problems=$((problems + 1))
	fi
	((problems == 0)) || die "verify found $problems problem(s)"
	info "Verify OK"
}

# downloaded_upstream: verified kernel.org tarballs in the current user's cache
downloaded_upstream() {
	local file found=""
	for file in "$(upstream_dir)"/linux-*.verified; do
		[[ -e $file ]] || continue
		file=${file##*/linux-}
		found+="${found:+ }${file%.verified}"
	done
	echo "${found:-none}"
}

# report_new_settings: after a package upgrade, name the settings of CONF_FILE.new that
# CONF_FILE lacks (they work with their defaults until the admin merges them)
report_new_settings() {
	[[ -f $CONF_FILE && -f $CONF_FILE.new ]] || return 0
	local missing
	missing=$(comm -13 <(sed -n 's/^\([A-Z_]*\)=.*/\1/p' "$CONF_FILE" | sort -u) \
		<(sed -n 's/^\([A-Z_]*\)=.*/\1/p' "$CONF_FILE.new" | sort -u) | paste -sd' ')
	[[ -z $missing ]] ||
		info "New settings in $CONF_FILE.new, not in $CONF_FILE (defaults apply): $missing"
}

# cmd_status: sources, configs, builds, installed kernels and GRUB's default at a glance
cmd_status() {
	CURRENT_STEP=status
	require_args 0 status
	local running top release marks stage
	running=$(uname -r)
	top=$(grub_top_level_release)
	release=$(expected_release)
	info "Name: -$NAME (next release: ${release:-$(upstream_wanted) from kernel.org})"
	if [[ $KERNEL_SOURCE == upstream ]]; then
		info "Sources: kernel.org, $(upstream_wanted) (downloaded: $(downloaded_upstream))"
	else
		info "Sources: $SRC_DIR -> $(readlink -f -- "$SRC_DIR")"
	fi
	report_new_settings
	if [[ -f $PERSONAL_CFG ]]; then
		info "personal.config: made for Linux $(config_version "$PERSONAL_CFG")"
	else
		warn "$PERSONAL_CFG missing: run '$PROG init' as root"
	fi
	[[ ! -f $DEFAULT_ORIGIN ]] || info "default.config: from $(<"$DEFAULT_ORIGIN")"
	check_default_origin
	local newest
	newest=$(list_backups | head -1)
	info "Backups: $(list_backups | wc -l) of $KEEP_BACKUPS (newest: ${newest:-none})"
	stage=$(work_dir "$(id -un)")/stage/release
	if [[ -r $stage ]]; then
		info "Built and waiting for install: $(<"$stage")"
	fi
	info "Running: $running"
	info "Installed personal kernels:"
	while read -r release; do
		marks=""
		[[ $release != "$running" ]] || marks+=" [running]"
		[[ $release != "$top" ]] || marks+=" [default]"
		[[ -f $BOOT_DIR/vmlinuz-$release ]] || marks+=" [missing in $BOOT_DIR]"
		echo "    $release$marks"
	done < <(registered_releases)
	[[ -n $top ]] || info "GRUB_TOP_LEVEL not set: GRUB boots its own first entry"
}

# newest_personal_version: kernel version of the newest registered -NAME kernel; with
# KERNEL_SERIES, of that series only
newest_personal_version() {
	local release version newest=""
	while read -r release; do
		[[ $release == *"-$NAME" ]] || continue
		version=${release%"-$NAME"}
		[[ -z $KERNEL_SERIES || $version == "$KERNEL_SERIES" || $version == "$KERNEL_SERIES".* ]] || continue
		newest=$version
	done < <(registered_releases)
	echo "$newest"
}

# cmd_updates: say whether the sources in use are newer than the newest installed -NAME
# kernel (of the series followed, if any). With upstream sources this asks kernel.org,
# and downloads nothing
cmd_updates() {
	CURRENT_STEP=updates
	require_args 0 updates
	local available installed
	if [[ $KERNEL_SOURCE == upstream ]]; then
		open_upstream_cache
		resolve_upstream_version
		available=$(full_kernel_version "$UPSTREAM_VERSION")
		info "kernel.org: $(upstream_wanted) is $available"
	else
		[[ -f $SRC_DIR/Makefile ]] || die "$SRC_DIR/Makefile not found (is kernel-source installed?)"
		available=$(src_version)
		info "$SRC_DIR is $available"
	fi
	installed=$(newest_personal_version)
	if [[ -z $installed ]]; then
		info "No ${KERNEL_SERIES:+$KERNEL_SERIES }-$NAME kernel is installed: '$PROG config olddefconfig$SOURCE_FLAGS' and '$PROG build$SOURCE_FLAGS' build $available"
	elif newer_version "$available" "$installed"; then
		info "Newer than the installed $installed-$NAME: '$PROG config olddefconfig$SOURCE_FLAGS' and '$PROG build$SOURCE_FLAGS' build $available"
	else
		info "Up to date: $installed-$NAME is installed"
	fi
}
