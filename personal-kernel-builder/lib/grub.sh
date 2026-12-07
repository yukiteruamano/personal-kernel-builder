# shellcheck shell=bash
# GRUB: reading and changing /etc/default/grub, and regenerating grub.cfg.

# grub_setting NAME: value of NAME in /etc/default/grub, without quotes
grub_setting() {
	local value
	value=$(sed -n "s/^$1=//p" "$GRUB_DEFAULTS" 2>/dev/null | tail -1 || true)
	unquote "$value"
}

# grub_uuid_disabled: true if GRUB passes root=/dev/... instead of root=UUID=
grub_uuid_disabled() {
	[[ $(grub_setting GRUB_DISABLE_LINUX_UUID) == true ]]
}

# grub_preflight: make sure a failed boot can still reach Slackware's kernel, and that
# booting without initrd gets a root= the kernel understands
grub_preflight() {
	local timeout
	timeout=$(grub_setting GRUB_TIMEOUT)
	[[ ${timeout:-5} =~ ^[0-9]+$ && ${timeout:-5} -ge $GRUB_MIN_TIMEOUT ]] ||
		check_failed "GRUB_TIMEOUT=$timeout: set it to $GRUB_MIN_TIMEOUT or more in $GRUB_DEFAULTS to pick another kernel if this one fails"
	[[ $(grub_setting GRUB_TIMEOUT_STYLE) != hidden ]] ||
		warn "GRUB_TIMEOUT_STYLE=hidden: press Esc at boot to reach the menu"
	grep -qs GRUB_TOP_LEVEL -- "$GRUB_LINUX_SCRIPT" ||
		check_failed "$GRUB_LINUX_SCRIPT does not know GRUB_TOP_LEVEL (it needs GRUB 2.12 or later): the kernel could not be made the default entry"
	local default
	default=$(grub_setting GRUB_DEFAULT)
	[[ -z $default || $default == 0 ]] ||
		warn "GRUB_DEFAULT=$default: GRUB_TOP_LEVEL only makes the kernel the first entry"
	if [[ $USE_INITRD == no && $FIX_GRUB_UUID == no ]] && ! grub_uuid_disabled; then
		check_failed "no initrd: set GRUB_DISABLE_LINUX_UUID=true in $GRUB_DEFAULTS, or use --fix-grub-uuid or --initrd"
	fi
}

# set_grub_setting NAME VALUE: replace NAME in /etc/default/grub, or drop it when VALUE is empty
set_grub_setting() {
	run sed -i "/^#\{0,1\}$1=/d" "$GRUB_DEFAULTS"
	[[ -z $2 ]] || append_line "$1=\"$2\"" "$GRUB_DEFAULTS"
}

# set_grub_top_level RELEASE: make RELEASE the first entry, or restore GRUB's order if empty
set_grub_top_level() {
	backup_file "$GRUB_DEFAULTS"
	if [[ $USE_INITRD == no && $FIX_GRUB_UUID == yes ]] && ! grub_uuid_disabled; then
		info "Setting GRUB_DISABLE_LINUX_UUID=true in $GRUB_DEFAULTS"
		set_grub_setting GRUB_DISABLE_LINUX_UUID true
	fi
	if [[ -n $1 ]]; then
		info "Setting GRUB_TOP_LEVEL to $BOOT_DIR/vmlinuz-$1"
		set_grub_setting GRUB_TOP_LEVEL "$BOOT_DIR/vmlinuz-$1"
	else
		info "Removing GRUB_TOP_LEVEL: GRUB picks the default kernel again"
		set_grub_setting GRUB_TOP_LEVEL ""
	fi
}

# grub_top_level_release: release GRUB_TOP_LEVEL points to, if any
grub_top_level_release() {
	local top
	top=$(grub_setting GRUB_TOP_LEVEL)
	[[ $top == "$BOOT_DIR"/vmlinuz-* ]] && echo "${top#"$BOOT_DIR"/vmlinuz-}"
	return 0
}

# save_grub_defaults: keep a copy of /etc/default/grub that grub_failed can put back
save_grub_defaults() {
	[[ ! -f $GRUB_DEFAULTS ]] || run cp -a -- "$GRUB_DEFAULTS" "$GRUB_DEFAULTS.pkb-prev"
}

# grub_failed MESSAGE: stop without a new grub.cfg, with /etc/default/grub as it was
grub_failed() {
	rm -f -- "$GRUB_CFG.pkb-new"
	[[ ! -f $GRUB_DEFAULTS.pkb-prev ]] || mv -f -- "$GRUB_DEFAULTS.pkb-prev" "$GRUB_DEFAULTS"
	die "$1: $GRUB_CFG and $GRUB_DEFAULTS are left as they were"
}

# update_grub [RELEASE]: regenerate grub.cfg. The new one replaces the current one only
# if grub-mkconfig worked and RELEASE is its first entry; warn if no fallback remains
update_grub() {
	local new=$GRUB_CFG.pkb-new kernels first
	info "Regenerating $GRUB_CFG"
	if [[ $DRY_RUN == yes ]]; then
		run grub-mkconfig -o "$GRUB_CFG"
		return 0
	fi
	grub-mkconfig -o "$new" || grub_failed "grub-mkconfig failed"
	kernels=$(grep -E '^[[:space:]]*linux[[:space:]]' "$new" | awk '{ print $2 }' || true)
	first=$(head -1 <<<"$kernels")
	if [[ -n ${1:-} && $first != */vmlinuz-"$1" ]]; then
		grub_failed "the first GRUB entry would be ${first:-none}, not $1 (check GRUB_TOP_LEVEL in $GRUB_DEFAULTS)"
	fi
	backup_file "$GRUB_CFG"
	mv -f -- "$new" "$GRUB_CFG"
	rm -f -- "$GRUB_DEFAULTS.pkb-prev"
	info "First GRUB entry: $first"
	[[ -n $kernels ]] && grep -qv -- "/vmlinuz-${1:-none}\$" <<<"$kernels" ||
		warn "$GRUB_CFG has no other kernel to fall back to"
}
