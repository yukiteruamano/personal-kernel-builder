# shellcheck shell=bash
# Unit tests: personal.config backups. Sourced by tests/unit.sh
# shellcheck disable=SC2034,SC2153,SC2329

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

