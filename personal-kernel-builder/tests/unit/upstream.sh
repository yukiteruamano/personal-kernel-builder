# shellcheck shell=bash
# Unit tests: upstream sources (kernel.org). Sourced by tests/unit.sh
# shellcheck disable=SC2034,SC2153,SC2329

# A fake kernel.org in the sandbox: curl is replaced by a function that serves its files,
# and releases are signed with throwaway keys

KORG=$SANDBOX/korg
SIGNER_HOME=$SANDBOX/signer
OFFLINE=no
STALL=no

# Stand-in where xz is not installed (the tool itself needs the real one)
if ! command -v xz >/dev/null; then
	xz() {
		if [[ $1 == -dc ]]; then
			python3 -c 'import lzma, sys; sys.stdout.buffer.write(lzma.open(sys.argv[1]).read())' "${@: -1}"
		else
			python3 -c 'import lzma, sys; sys.stdout.buffer.write(lzma.compress(sys.stdin.buffer.read()))'
		fi
	}
fi

# signer ARG...: gpg with the throwaway secret keys
signer() {
	gpg --batch --quiet --yes --homedir "$SIGNER_HOME" --pinentry-mode loopback --passphrase '' "$@"
}

# key_fingerprint USER: fingerprint of the throwaway key of USER
key_fingerprint() {
	signer --list-keys --with-colons "$1@example.invalid" | awk -F: '$1 == "fpr" { print $10; exit }'
}

# make_signers: create the keys "trusted" and "rogue" and set TRUSTED_FPR and ROGUE_FPR
make_signers() {
	mkdir -m 0700 "$SIGNER_HOME"
	signer --quick-generate-key 'trusted <trusted@example.invalid>' ed25519 sign never
	signer --quick-generate-key 'rogue <rogue@example.invalid>' ed25519 sign never
	TRUSTED_FPR=$(key_fingerprint trusted)
	ROGUE_FPR=$(key_fingerprint rogue)
}

# curl ARG... URL: serve URL from KORG into the file given with --output
curl() {
	local out="" url="${*: -1}" file="" resume=no
	[[ " $* " != *" --continue-at "* ]] || resume=yes
	while (($#)); do
		[[ $1 != --output ]] || out=$2
		shift
	done
	[[ $OFFLINE == no ]] || return 6
	echo "$url" >>"$SANDBOX/requests"
	case $url in
	"$KORG_INDEX") file=$KORG/releases.json ;;
	"$KORG_MIRROR"/*) file=$KORG/${url#"$KORG_MIRROR"/} ;;
	"$KORG_WKD"/*) file=$KORG/keys/${url##*=} ;;
	esac
	[[ -f $file ]] || return 22
	# A tarball that stalls after its first bytes
	if [[ $STALL == yes && $url == *.tar.xz ]]; then
		echo "first bytes" >"$out"
		return 28
	fi
	# What is left of another download cannot be continued
	[[ $resume == no || ! -s $out ]] || return 33
	cp -- "$file" "$out"
}

# upstream_sandbox: an empty kernel.org and an empty build directory; both keys are
# published, only "trusted" is trusted
upstream_sandbox() {
	KERNEL_SOURCE=upstream
	KERNEL_VERSION=""
	KERNEL_SERIES=""
	OFFLINE=no
	STALL=no
	SIGNER=trusted@example.invalid
	WORK_DIR=$(work_dir "$(id -un)")
	TREE=$WORK_DIR/src
	rm -rf "$KORG" "$SANDBOX/pub" "$WORK_DIR" "$CACHE_DIR" "$SANDBOX/requests"
	mkdir -p "$KORG/keys" "$SANDBOX/pub"
	mkdir -m 0700 "$WORK_DIR"
	signer --export trusted@example.invalid >"$KORG/keys/trusted"
	signer --export rogue@example.invalid >"$KORG/keys/rogue"
	KORG_WKD_KEYS='trusted:hash1 rogue:hash2'
	KORG_RELEASE_SIGNERS=$TRUSTED_FPR
	KORG_CHECKSUM_SIGNERS=$TRUSTED_FPR
	# The sandbox does not have room for a real kernel tree
	check_space() { :; }
}

# sign_sums DIR: publish the signed checksums of the tarballs in DIR
sign_sums() {
	(cd "$1" && sha256sum linux-*.tar.xz >"$SANDBOX/pub/sums")
	signer --local-user "$SIGNER" --output "$1/sha256sums.asc" --clearsign "$SANDBOX/pub/sums"
}

# publish VERSION [TOP_DIR]: publish the tarball of VERSION, its signature and checksums
publish() {
	local version=$1 top=${2:-linux-$1} dir
	dir=$KORG/v${version%%.*}.x
	mkdir -p "$dir" "$SANDBOX/pub/$top"
	echo "VERSION = $version" >"$SANDBOX/pub/$top/Makefile"
	tar -cf "$SANDBOX/pub/linux-$version.tar" -C "$SANDBOX/pub" "$top"
	xz -c <"$SANDBOX/pub/linux-$version.tar" >"$dir/linux-$version.tar.xz"
	signer --local-user "$SIGNER" --output "$dir/linux-$version.tar.sign" --detach-sign "$SANDBOX/pub/linux-$version.tar"
	sign_sums "$dir"
}

# announce VERSION [LONGTERM...]: make VERSION the latest stable in releases.json, next
# to the LONGTERM releases
announce() {
	local longterm
	printf '{\n "releases": [\n  { "moniker": "mainline", "version": "9.10-rc6" },\n' >"$KORG/releases.json"
	for longterm in "${@:2}"; do
		printf '  { "moniker": "longterm", "version": "%s" },\n' "$longterm" >>"$KORG/releases.json"
	done
	printf '  { "moniker": "stable", "version": "%s" }\n ],\n' "$1" >>"$KORG/releases.json"
	printf ' "latest_stable": {\n  "version": "%s"\n }\n}\n' "$1" >>"$KORG/releases.json"
}

ok "valid_kernel_version accepts 7.3.8" valid_kernel_version 7.3.8
ok "valid_kernel_version accepts 7.4" valid_kernel_version 7.4
fails "valid_kernel_version rejects release candidates" valid_kernel_version 7.4-rc6
fails "valid_kernel_version rejects linux-next" valid_kernel_version next-20261204
fails "valid_kernel_version rejects path characters" valid_kernel_version 7.3/../8

test_parse_latest() {
	KORG=$SANDBOX
	announce 7.3.8
	KERNEL_SERIES=""
	announce 7.3.8 6.12.121 6.12.9 6.1.194
	equals 7.3.8 "$(parse_latest_release "$SANDBOX/releases.json")" || return 1
	tr -d ' \n' <"$SANDBOX/releases.json" >"$SANDBOX/minified.json"
	equals 7.3.8 "$(parse_latest_release "$SANDBOX/minified.json")"
}
ok "parse_latest_release reads latest_stable, not the mainline -rc" test_parse_latest

test_parse_series() {
	KORG=$SANDBOX
	announce 7.3.8 6.12.121 6.12.9 6.1.194
	KERNEL_SERIES=6.12
	equals 6.12.121 "$(parse_latest_release "$SANDBOX/releases.json")" || return 1
	# 9.10 only has an -rc, and 6.1 must not match 6.12
	KERNEL_SERIES=9.10
	equals "" "$(parse_latest_release "$SANDBOX/releases.json")" || return 1
	KERNEL_SERIES=6.1
	equals 6.1.194 "$(parse_latest_release "$SANDBOX/releases.json")"
}
ok "parse_latest_release finds the newest release of KERNEL_SERIES" test_parse_series

test_bad_series() {
	KERNEL_SERIES=6.12.3
	validate_settings
}
fails "validate_settings rejects a KERNEL_SERIES that is a release" test_bad_series

test_cli_series_and_version() {
	fails_with "exclude each other" \
		"$TEST_DIR/../personal-kernel-builder" --kernel-series 6.12 --kernel-version 6.12.3 check
}
ok "--kernel-series and --kernel-version exclude each other" test_cli_series_and_version

test_pinned_release() {
	KERNEL_SOURCE=upstream
	KERNEL_VERSION=9.9
	equals 9.9.0-volfread "$(expected_release)"
}
ok "expected_release of --kernel-version 9.9 is 9.9.0-NAME" test_pinned_release

test_pinned_rc() {
	KERNEL_VERSION=7.4-rc6
	validate_settings
}
fails "validate_settings rejects --kernel-version with an -rc" test_pinned_rc

test_bad_source() {
	KERNEL_SOURCE=debian
	validate_settings
}
fails "validate_settings rejects an unknown KERNEL_SOURCE" test_bad_source

test_cli_upstream_install() {
	fails_with "only apply to config, check, build, status and updates" \
		"$TEST_DIR/../personal-kernel-builder" --upstream install
}
ok "--upstream is refused by install" test_cli_upstream_install

test_fetch_url_host() {
	fails_with "refusing to download" fetch_url https://kernel.org.example.invalid/x "$SANDBOX/x" || return 1
	fails_with "refusing to download" fetch_url https://example.invalid/.kernel.org/x "$SANDBOX/x" || return 1
	fails_with "refusing to download" fetch_url http://kernel.org/x "$SANDBOX/x"
}
ok "fetch_url only downloads from kernel.org" test_fetch_url_host

test_new_settings() {
	CONF_FILE=$SANDBOX/merge.conf
	printf 'NAME=x\nJOBS=4\n' >"$CONF_FILE"
	printf '# doc\nNAME=\nKERNEL_SOURCE=slackware\nJOBS=4\n' >"$CONF_FILE.new"
	[[ $(report_new_settings) == *"(defaults apply): KERNEL_SOURCE" ]]
}
ok "status names the settings a package upgrade added" test_new_settings

test_upstream_download() {
	upstream_sandbox
	publish 9.9.1
	announce 9.9.1
	prepare_upstream || return 1
	equals 9.9.1 "$UPSTREAM_VERSION" || return 1
	is_verified 9.9.1 || return 1
	equals 9.9.1 "$(<"$UPSTREAM_DIR/latest")" || return 1
	[[ -z $(compgen -G "$UPSTREAM_DIR/*.part") ]] || return 1
	extract_upstream 9.9.1 || return 1
	equals "VERSION = 9.9.1" "$(<"$TREE/Makefile")"
}

test_upstream_reuse() {
	upstream_sandbox
	publish 9.9.1
	announce 9.9.1
	prepare_upstream || return 1
	: >"$SANDBOX/requests"
	prepare_upstream || return 1
	! grep -q 'tar\.xz' "$SANDBOX/requests"
}

test_upstream_tree() {
	upstream_sandbox
	publish 9.9.1
	announce 9.9.1
	prepare_tree || return 1
	[[ $(<"$TREE/.pkb-origin") == "upstream 9.9.1 "* ]] || return 1
	touch "$TREE/built.o"
	prepare_tree || return 1
	[[ -f $TREE/built.o ]] || return 1
	# A new release replaces the tree and the tarball
	publish 9.9.2
	announce 9.9.2
	prepare_tree || return 1
	[[ ! -e $TREE/built.o && $(<"$TREE/Makefile") == "VERSION = 9.9.2" ]] || return 1
	[[ ! -e $UPSTREAM_DIR/linux-9.9.1.tar.xz ]]
}

test_upstream_tampered() {
	upstream_sandbox
	publish 9.9.1
	announce 9.9.1
	echo tampered >>"$KORG/v9.x/linux-9.9.1.tar.xz"
	fails_with "SHA-256 is" prepare_upstream || return 1
	# Nothing is kept, not even to continue the download
	[[ -z $(compgen -G "$CACHE_DIR/linux-*") && -z $(compgen -G "$CACHE_DIR/*.part") ]]
}

test_upstream_series() {
	upstream_sandbox
	publish 9.9.1
	publish 8.4.20
	announce 9.9.1 8.4.20 8.4.3
	KERNEL_SERIES=8.4
	prepare_upstream || return 1
	equals "8.4.20 8.4.20" "$UPSTREAM_VERSION $(<"$UPSTREAM_DIR/latest-8.4")" || return 1
	[[ ! -e $UPSTREAM_DIR/latest ]] || return 1
	# Following the latest stable afterwards is not a downgrade, nor the other way round
	KERNEL_SERIES=""
	prepare_upstream || return 1
	equals 9.9.1 "$UPSTREAM_VERSION" || return 1
	KERNEL_SERIES=8.4
	prepare_upstream || return 1
	KERNEL_SERIES=8.7
	fails_with "lists no release of the 8.7 series" prepare_upstream
}

test_upstream_build_reuses() {
	upstream_sandbox
	publish 9.9.1
	announce 9.9.1
	prepare_upstream || return 1
	publish 9.9.2
	announce 9.9.2
	: >"$SANDBOX/requests"
	# build: the release config left, without asking kernel.org
	prepare_upstream reuse || return 1
	equals 9.9.1 "$UPSTREAM_VERSION" || return 1
	[[ ! -s $SANDBOX/requests ]] || return 1
	# config: the new one
	prepare_upstream || return 1
	equals 9.9.2 "$UPSTREAM_VERSION"
}

test_upstream_resume() {
	upstream_sandbox
	publish 9.9.1
	announce 9.9.1
	mkdir -m 0700 "$CACHE_DIR"
	echo "what a broken download left" >"$CACHE_DIR/linux-9.9.1.tar.xz.part"
	echo stale >"$CACHE_DIR/linux-9.9.0.tar.xz.part"
	prepare_upstream || return 1
	is_verified 9.9.1 && [[ -z $(compgen -G "$CACHE_DIR/*.part") ]]
}

test_upstream_stalled() {
	upstream_sandbox
	publish 9.9.1
	announce 9.9.1
	STALL=yes
	fails_with "could not download linux-9.9.1.tar.xz" prepare_upstream || return 1
	# What arrived is kept for the next run, not thrown away to start again at once
	equals "first bytes" "$(<"$CACHE_DIR/linux-9.9.1.tar.xz.part")" || return 1
	equals 1 "$(grep -c 'tar\.xz$' "$SANDBOX/requests")" || return 1
	STALL=no
	local output
	output=$(prepare_upstream 2>&1) || { echo "$output"; return 1; }
	[[ $output == *"Continuing the download left in"* ]] || { echo "$output"; return 1; }
	UPSTREAM_DIR=$CACHE_DIR
	is_verified 9.9.1
}

test_upstream_clean() {
	upstream_sandbox
	publish 9.9.1
	announce 9.9.1
	# In a subshell, so its lock is released before clean takes it
	(prepare_tree) || return 1
	mkdir "$WORK_DIR/stage"
	ARGS=()
	(cmd_clean) || return 1
	[[ ! -e $TREE && ! -e $WORK_DIR/stage ]] || return 1
	UPSTREAM_DIR=$CACHE_DIR
	is_verified 9.9.1 || return 1
	(CLEAN_ALL=yes cmd_clean) || return 1
	# The marker stays: it is what refuses a downgrade
	[[ ! -e $CACHE_DIR/linux-9.9.1.tar.xz && -f $CACHE_DIR/latest && -d $CACHE_DIR/gnupg ]]
}

test_upstream_bad_tar_signature() {
	upstream_sandbox
	publish 9.9.1
	announce 9.9.1
	echo other >"$SANDBOX/pub/other"
	signer --local-user "$SIGNER" --output "$KORG/v9.x/linux-9.9.1.tar.sign" --detach-sign "$SANDBOX/pub/other"
	fails_with "linux-9.9.1.tar: PGP verification failed" prepare_upstream
}

test_upstream_rogue_tarball() {
	upstream_sandbox
	SIGNER=rogue@example.invalid
	publish 9.9.1
	announce 9.9.1
	SIGNER=trusted@example.invalid
	sign_sums "$KORG/v9.x"
	fails_with "linux-9.9.1.tar: signed by $ROGUE_FPR, not by a trusted" prepare_upstream
}

test_upstream_rogue_sums() {
	upstream_sandbox
	publish 9.9.1
	announce 9.9.1
	SIGNER=rogue@example.invalid
	sign_sums "$KORG/v9.x"
	fails_with "sha256sums.asc: signed by $ROGUE_FPR, not by a trusted" prepare_upstream
}

test_upstream_unsigned_checksum() {
	upstream_sandbox
	publish 9.9.1
	announce 9.9.1
	local dir=$KORG/v9.x evil
	echo evil >>"$dir/linux-9.9.1.tar.xz"
	evil=$(file_sha256 "$dir/linux-9.9.1.tar.xz")
	# The checksum of the altered tarball, before the signed text
	cp "$dir/sha256sums.asc" "$SANDBOX/pub/signed"
	{
		echo "$evil  linux-9.9.1.tar.xz"
		cat "$SANDBOX/pub/signed"
	} >"$dir/sha256sums.asc"
	fails_with "linux-9.9.1.tar.xz: SHA-256 is $evil, kernel.org publishes" prepare_upstream
}

test_upstream_no_key() {
	upstream_sandbox
	publish 9.9.1
	announce 9.9.1
	rm "$KORG/keys/trusted"
	fails_with "sha256sums.asc: signed with a key that is not in the keyring" prepare_upstream
}

test_upstream_rc() {
	upstream_sandbox
	publish 9.9.1
	announce 9.10-rc6
	fails_with "not a release version" prepare_upstream
}

test_upstream_downgrade() {
	upstream_sandbox
	publish 9.9.1
	announce 9.9.1
	prepare_upstream || return 1
	publish 9.9.0
	announce 9.9.0
	fails_with "not downgrading" prepare_upstream || return 1
	KERNEL_VERSION=9.9.0
	prepare_upstream || return 1
	equals "9.9.0 9.9.1" "$UPSTREAM_VERSION $(<"$UPSTREAM_DIR/latest")"
}

test_upstream_offline() {
	upstream_sandbox
	publish 9.9.1
	announce 9.9.1
	prepare_upstream || return 1
	OFFLINE=yes
	prepare_upstream 2>/dev/null || return 1
	equals 9.9.1 "$UPSTREAM_VERSION"
}

test_upstream_offline_empty() {
	upstream_sandbox
	OFFLINE=yes
	fails_with "cannot reach kernel.org and no verified kernel" prepare_upstream
}

test_upstream_missing_version() {
	upstream_sandbox
	publish 9.9.1
	KERNEL_VERSION=9.9.7
	fails_with "does 9.9.7 exist?" prepare_upstream
}

test_upstream_cache_changed() {
	upstream_sandbox
	publish 9.9.1
	announce 9.9.1
	prepare_upstream || return 1
	echo changed >>"$UPSTREAM_DIR/linux-9.9.1.tar.xz"
	: >"$SANDBOX/requests"
	prepare_upstream || return 1
	grep -q 'tar\.xz' "$SANDBOX/requests" && is_verified 9.9.1
}

test_upstream_top_dir() {
	upstream_sandbox
	publish 9.9.1 evil
	announce 9.9.1
	prepare_upstream || return 1
	fails_with "does not contain just linux-9.9.1/" extract_upstream 9.9.1
}

if [[ $EUID -eq 0 ]] || ! command -v gpg >/dev/null; then
	echo "skipped: upstream download tests (they need gpg and a user other than root)" >&2
else
	make_signers
	trap 'gpgconf --homedir "$SIGNER_HOME" --kill all 2>/dev/null; rm -rf -- "$SANDBOX"' EXIT
	ok "upstream: downloads, verifies and unpacks the latest stable" test_upstream_download
	ok "upstream: a verified tarball is not downloaded again" test_upstream_reuse
	ok "upstream: prepare_tree keeps the tree until a new release appears" test_upstream_tree
	ok "upstream: rejects a tarball whose SHA-256 differs" test_upstream_tampered
	ok "upstream: KERNEL_SERIES follows the newest release of a series" test_upstream_series
	ok "upstream: build keeps the release config downloaded" test_upstream_build_reuses
	ok "upstream: a download that cannot be continued starts again" test_upstream_resume
	ok "upstream: a stalled download is kept and continued by the next run" test_upstream_stalled
	ok "upstream: clean frees the tree, and with --all the downloads" test_upstream_clean
	ok "upstream: rejects a tarball its signature does not match" test_upstream_bad_tar_signature
	ok "upstream: rejects a tarball signed by an untrusted key" test_upstream_rogue_tarball
	ok "upstream: rejects checksums signed by an untrusted key" test_upstream_rogue_sums
	ok "upstream: ignores checksums outside the signed text" test_upstream_unsigned_checksum
	ok "upstream: fails when a signing key cannot be downloaded" test_upstream_no_key
	ok "upstream: rejects a release candidate announced as stable" test_upstream_rc
	ok "upstream: refuses to downgrade unless --kernel-version asks" test_upstream_downgrade
	ok "upstream: builds the downloaded kernel without network" test_upstream_offline
	ok "upstream: fails without network and without a download" test_upstream_offline_empty
	ok "upstream: reports a version kernel.org does not have" test_upstream_missing_version
	ok "upstream: downloads again a tarball that changed on disk" test_upstream_cache_changed
	ok "upstream: rejects a tarball with another top directory" test_upstream_top_dir
fi
