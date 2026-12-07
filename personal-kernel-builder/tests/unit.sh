#!/bin/bash
# Unit tests: run the library functions against a throwaway directory tree. The tests
# themselves are in tests/unit/, one file per area.
# Usage: tests/unit.sh
# The tests set variables (ARGS, DRY_RUN, BUILDER...) that the sourced library reads, and
# replace library functions inside subshells, so shellcheck sees them as never called
# shellcheck disable=SC2034,SC2153,SC2329
set -Eeuo pipefail

TEST_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
LIB_DIR=$TEST_DIR/../lib
export PROG=personal-kernel-builder
# shellcheck source=../lib/common.sh
source "$LIB_DIR/common.sh"
# shellcheck source=../lib/kconfig.sh
source "$LIB_DIR/kconfig.sh"
# shellcheck source=../lib/personal.sh
source "$LIB_DIR/personal.sh"
# shellcheck source=../lib/upstream.sh
source "$LIB_DIR/upstream.sh"
# shellcheck source=../lib/build.sh
source "$LIB_DIR/build.sh"
# shellcheck source=../lib/grub.sh
source "$LIB_DIR/grub.sh"
# shellcheck source=../lib/install.sh
source "$LIB_DIR/install.sh"
# shellcheck source=../lib/report.sh
source "$LIB_DIR/report.sh"

SANDBOX=$(mktemp -d)
trap 'rm -rf -- "$SANDBOX"' EXIT
PASSED=0
FAILED=0

# ok and fails run the command in a background subshell, with its output in SANDBOX/out.
# In the background and outside any condition, because bash ignores set -e in everything
# a condition runs: this way a command that fails inside a test stops it, as it stops
# the tool

# ok DESCRIPTION CMD...: the command must succeed
ok() {
	local description=$1
	shift
	("$@") >"$SANDBOX/out" 2>&1 &
	if wait $!; then
		PASSED=$((PASSED + 1))
	else
		FAILED=$((FAILED + 1))
		echo "FAIL (expected success): $description" >&2
		sed 's/^/    /' "$SANDBOX/out" >&2
	fi
}

# fails DESCRIPTION CMD...: the command must fail
fails() {
	local description=$1
	shift
	("$@") >"$SANDBOX/out" 2>&1 &
	if wait $!; then
		FAILED=$((FAILED + 1))
		echo "FAIL (expected failure): $description" >&2
	else
		PASSED=$((PASSED + 1))
	fi
}

# equals EXPECTED ACTUAL: string equality for use with ok/fails
equals() {
	[[ $1 == "$2" ]] || {
		echo "expected [$1], got [$2]"
		return 1
	}
}

# Point every system path into the sandbox
ETC_DIR=$SANDBOX/etc/pkb
CONF_FILE=$ETC_DIR/pkb.conf
PERSONAL_CFG=$ETC_DIR/personal.config
BACKUP_DIR=$ETC_DIR/backups
STATE_DIR=$SANDBOX/state
GRUB_DEFAULTS=$SANDBOX/grub
BUILD_ROOT=$SANDBOX/tmp
mkdir -p "$ETC_DIR" "$BACKUP_DIR" "$STATE_DIR" "$BUILD_ROOT"
NAME=volfread
# kernel.org downloads never go to the real ~/.cache
CACHE_DIR=$SANDBOX/cache
# A GRUB that knows GRUB_TOP_LEVEL
GRUB_LINUX_SCRIPT=$SANDBOX/10_linux
echo '# handles GRUB_TOP_LEVEL' >"$GRUB_LINUX_SCRIPT"

# fails_with MESSAGE CMD...: CMD must fail and print MESSAGE
fails_with() {
	local message=$1 output
	shift
	output=$( ("$@") 2>&1) && return 1
	[[ $output == *"$message"* ]] || {
		echo "$output"
		return 1
	}
}

# shellcheck source=unit/settings.sh
source "$TEST_DIR/unit/settings.sh"
# shellcheck source=unit/kconfig.sh
source "$TEST_DIR/unit/kconfig.sh"
# shellcheck source=unit/personal.sh
source "$TEST_DIR/unit/personal.sh"
# shellcheck source=unit/install.sh
source "$TEST_DIR/unit/install.sh"
# shellcheck source=unit/upstream.sh
source "$TEST_DIR/unit/upstream.sh"
# shellcheck source=unit/build.sh
source "$TEST_DIR/unit/build.sh"
# shellcheck source=unit/report.sh
source "$TEST_DIR/unit/report.sh"

echo "passed: $PASSED, failed: $FAILED"
((FAILED == 0))
