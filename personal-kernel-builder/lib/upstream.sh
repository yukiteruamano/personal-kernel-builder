# shellcheck shell=bash
# Upstream sources (--upstream): download a stable kernel from kernel.org, never an -rc,
# verify its PGP signatures and SHA-256, and unpack it as the private build tree.
# Nothing here runs as root: downloads, keyring and markers live in the user's cache
# directory (CACHE_DIR), which survives a reboot.

KORG_INDEX=https://www.kernel.org/releases.json
KORG_MIRROR=https://cdn.kernel.org/pub/linux/kernel
KORG_WKD=https://kernel.org/.well-known/openpgpkey/hu
# Keys come from kernel.org's Web Key Directory, as user:hash (the hash is the z-base-32
# SHA-1 of the user name), and are trusted only by the fingerprints below
KORG_WKD_KEYS='torvalds:pf113mfnx1f3eb1yiwhsipa91xfc7o4x gregkh:e3n9xnm94c5apezqnj1pmrfuaoyfm8cf sashal:7j1cnb5wfkj3ts7cgy4xz1gwsz9xs5mj autosigner:ew8uiogxwri7d3fuioqgt7u1d5sngorx'
# Linus Torvalds, Greg Kroah-Hartman, Sasha Levin: they sign the release tarballs. These
# are the fingerprints https://www.kernel.org/signature.html lists
KORG_RELEASE_SIGNERS='ABAF11C65A2970B130ABE3C479BE3E4300411886 647F28654894E3BD457199BE38DBBDC86092693E E27E5D8A3403A2EF66873BBCDEA66FF797772CDC'
# Kernel.org checksum autosigner: it signs sha256sums.asc. kernel.org publishes this key
# only in its Web Key Directory, so the fingerprint is the one seen there; the release
# signature above is what authenticates the sources
KORG_CHECKSUM_SIGNERS='B8868C80BA62A1FFFAF5FDA9632D3A06589DA6B1'

# valid_kernel_version VERSION: a released kernel (7.3 or 7.3.8), never an -rc
valid_kernel_version() {
	[[ $1 =~ ^[0-9]+\.[0-9]+(\.[0-9]+)?$ ]]
}

# valid_kernel_series SERIES: a kernel series (6.12), whose releases are 6.12 and 6.12.N
valid_kernel_series() {
	[[ $1 =~ ^[0-9]+\.[0-9]+$ ]]
}

# full_kernel_version VERSION: VERSION as the kernel reports it (7.4 is 7.4.0)
full_kernel_version() {
	if [[ $1 =~ ^[0-9]+\.[0-9]+$ ]]; then
		echo "$1.0"
	else
		echo "$1"
	fi
}

# upstream_wanted: what --upstream follows, in words
upstream_wanted() {
	if [[ -n $KERNEL_VERSION ]]; then
		echo "release $KERNEL_VERSION"
	else
		echo "the latest ${KERNEL_SERIES:-stable} release"
	fi
}

# upstream_dir: the current user's cache of kernel.org downloads
upstream_dir() {
	echo "${CACHE_DIR:-${XDG_CACHE_HOME:-$HOME/.cache}/$PROG}"
}

# latest_marker DIR: file in DIR with the latest release seen of what is being followed
# (the latest stable, or KERNEL_SERIES)
latest_marker() {
	echo "$1/latest${KERNEL_SERIES:+-$KERNEL_SERIES}"
}

# upstream_known_version: version --upstream builds, when it is known without asking
# kernel.org: --kernel-version, or the latest release the current user downloaded
upstream_known_version() {
	local version=$KERNEL_VERSION latest
	latest=$(latest_marker "$(upstream_dir)")
	if [[ -z $version && -r $latest ]]; then
		version=$(<"$latest")
	fi
	[[ -z $version ]] || full_kernel_version "$version"
}

# fetch_url URL FILE [big]: download URL from kernel.org over HTTPS into FILE; a big
# download shows its progress and continues a FILE left half way
fetch_url() {
	local url=$1 file=$2
	local -a mode=(--silent --show-error)
	[[ ${3:-} != big ]] || mode=(--progress-bar --continue-at -)
	[[ $url =~ ^https://([a-z0-9-]+\.)*kernel\.org/ ]] || die "refusing to download $url"
	# No --location: nothing may send the download to another host. A transfer slower
	# than 1 KiB/s for a minute is a stalled one
	curl --fail "${mode[@]}" --proto '=https' --tlsv1.2 --retry 2 --connect-timeout 20 \
		--speed-limit 1024 --speed-time 60 --user-agent "$PROG" --output "$file" -- "$url"
}

# parse_latest_release FILE: in kernel.org's releases.json, the latest stable release, or
# with KERNEL_SERIES the newest release of that series
parse_latest_release() {
	local versions
	versions=$(tr -d ' \t\r\n' <"$1")
	if [[ -z $KERNEL_SERIES ]]; then
		grep -o '"latest_stable":{"version":"[^"]*"' <<<"$versions" | cut -d'"' -f6 || true
	else
		grep -o '"version":"[^"]*"' <<<"$versions" | cut -d'"' -f4 |
			grep -E "^${KERNEL_SERIES//./\\.}(\.[0-9]+)?\$" | sort -V | tail -1 || true
	fi
}

# newer_version A B: true if A is a later version than B
newer_version() {
	[[ $1 != "$2" && $(printf '%s\n' "$1" "$2" | sort -V | tail -1) == "$1" ]]
}

# resolve_upstream_version [reuse]: set UPSTREAM_VERSION to --kernel-version or to the
# latest release kernel.org announces. With "reuse" the release downloaded earlier is
# kept and kernel.org is not asked, so build compiles what config prepared. Without
# network, the latest release already downloaded and verified is used
resolve_upstream_version() {
	if [[ -n $KERNEL_VERSION ]]; then
		UPSTREAM_VERSION=$KERNEL_VERSION
		return 0
	fi
	local index=$UPSTREAM_DIR/releases.json cached="" latest marker
	local what="the latest ${KERNEL_SERIES:-stable} release"
	marker=$(latest_marker "$UPSTREAM_DIR")
	[[ ! -f $marker ]] || cached=$(<"$marker")
	if [[ ${1:-} == reuse ]] && is_verified "$cached"; then
		info "Using linux-$cached, downloaded earlier ('$PROG config olddefconfig$SOURCE_FLAGS' looks for a newer release)"
		UPSTREAM_VERSION=$cached
		return 0
	fi
	if ! fetch_url "$KORG_INDEX" "$index"; then
		is_verified "$cached" || die "cannot reach kernel.org and no verified kernel is downloaded"
		warn "cannot reach kernel.org: using linux-$cached, downloaded earlier"
		UPSTREAM_VERSION=$cached
		return 0
	fi
	latest=$(parse_latest_release "$index")
	[[ -n $latest || -z $KERNEL_SERIES ]] ||
		die "kernel.org lists no release of the $KERNEL_SERIES series (not maintained any more?)"
	valid_kernel_version "$latest" ||
		die "kernel.org announces '$latest' as $what: not a release version"
	# The index is not signed: a forged one could only offer an older, genuine release
	if [[ -n $cached ]] && newer_version "$cached" "$latest"; then
		die "kernel.org announces $latest, older than the $cached seen earlier: not downgrading (--kernel-version $latest builds it anyway)"
	fi
	UPSTREAM_VERSION=$latest
}

# is_verified VERSION: true if the tarball of VERSION is downloaded, was verified and
# has not changed since
is_verified() {
	local tarball=$UPSTREAM_DIR/linux-$1.tar.xz
	[[ -n $1 && -f $tarball && -f $UPSTREAM_DIR/linux-$1.verified ]] || return 1
	[[ $(file_sha256 "$tarball") == "$(<"$UPSTREAM_DIR/linux-$1.verified")" ]]
}

# file_sha256 FILE: SHA-256 of FILE in hexadecimal
file_sha256() {
	sha256sum <"$1" | cut -d' ' -f1
}

# korg_gpg ARG...: gpg with the tool's own keyring, never the user's ~/.gnupg
korg_gpg() {
	gpg --batch --no-tty --no-autostart --homedir "$UPSTREAM_DIR/gnupg" "$@"
}

# refresh_keys: import kernel.org's keys from its Web Key Directory (they are renewed
# there when they expire); what gets trusted is decided by fingerprint in verify_signature
refresh_keys() {
	local entry user key=$UPSTREAM_DIR/key.part
	local -a entries
	install -d -m 0700 -- "$UPSTREAM_DIR/gnupg"
	read -ra entries <<<"$KORG_WKD_KEYS"
	for entry in "${entries[@]}"; do
		user=${entry%%:*}
		if fetch_url "$KORG_WKD/${entry#*:}?l=$user" "$key"; then
			# The exit status says nothing here: gpg also fails when it finds no agent,
			# with the key imported. A missing key shows up in verify_signature
			korg_gpg --quiet --import "$key" 2>/dev/null || true
		else
			warn "could not download the key of $user@kernel.org"
		fi
	done
	rm -f -- "$key"
}

# verify_signature SIGNERS WHAT GPG_ARG...: run a gpg verification and require one good
# signature (not expired, not revoked) made by a key whose fingerprint is in SIGNERS
verify_signature() {
	local signers=$1 what=$2 status fingerprint failed=no
	shift 2
	status=$(korg_gpg --status-fd 1 "$@" 2>/dev/null) || failed=yes
	[[ $status != *"[GNUPG:] NO_PUBKEY "* ]] ||
		die "$what: signed with a key that is not in the keyring (could its key be downloaded from kernel.org?)"
	[[ $failed == no ]] || die "$what: PGP verification failed"
	grep -q '^\[GNUPG:\] GOODSIG ' <<<"$status" || die "$what: no good signature (expired or revoked key?)"
	# The last field is the primary key; two signatures give two lines and match nothing
	fingerprint=$(awk '$2 == "VALIDSIG" { print $NF }' <<<"$status")
	[[ $fingerprint =~ ^[0-9A-F]{40}$ && " $signers " == *" $fingerprint "* ]] ||
		die "$what: signed by ${fingerprint:-nobody}, not by a trusted kernel.org key"
	info "$what: good signature from $fingerprint"
}

# verify_download VERSION: check the three downloaded files of VERSION (*.part): the
# signature of sha256sums.asc, the tarball's SHA-256 against it, and the signature of the
# tarball itself. Any failure aborts
verify_download() {
	local version=$1 tarball=$UPSTREAM_DIR/linux-$1.tar.xz sums=$UPSTREAM_DIR/sha256sums.part
	local want got
	rm -f -- "$sums"
	# --decrypt writes only the signed text: a line added outside the signature is not read
	verify_signature "$KORG_CHECKSUM_SIGNERS" sha256sums.asc \
		--output "$sums" --decrypt "$UPSTREAM_DIR/sha256sums.asc.part"
	want=$(awk -v file="linux-$version.tar.xz" '$2 == file { print $1 }' "$sums")
	rm -f -- "$sums"
	[[ $want =~ ^[0-9a-f]{64}$ ]] || die "sha256sums.asc has no checksum for linux-$version.tar.xz"
	got=$(file_sha256 "$tarball.part")
	[[ $got == "$want" ]] || die "linux-$version.tar.xz: SHA-256 is $got, kernel.org publishes $want"
	info "linux-$version.tar.xz: SHA-256 matches $want"
	# kernel.org signs the uncompressed tar
	xz -dc -- "$tarball.part" |
		verify_signature "$KORG_RELEASE_SIGNERS" "linux-$version.tar" --verify "$UPSTREAM_DIR/linux-$version.tar.sign.part" - ||
		die "linux-$version.tar.xz failed verification: nothing was unpacked"
}

# fetch_upstream VERSION: leave a verified linux-VERSION.tar.xz in UPSTREAM_DIR, reusing
# the one downloaded earlier
fetch_upstream() {
	local version=$1 tarball=$UPSTREAM_DIR/linux-$1.tar.xz base
	if is_verified "$version"; then
		info "Using linux-$version.tar.xz, downloaded and verified earlier"
		return 0
	fi
	base=$KORG_MIRROR/v${version%%.*}.x
	check_space "$UPSTREAM_DIR" "$MIN_FREE_CACHE_MB"
	# Only the tarball of this version may be continued
	find "$UPSTREAM_DIR" -maxdepth 1 -type f -name '*.part' ! -name "linux-$version.tar.xz.part" -delete
	refresh_keys
	info "Downloading linux-$version from $base"
	fetch_url "$base/sha256sums.asc" "$UPSTREAM_DIR/sha256sums.asc.part" ||
		die "could not download sha256sums.asc from $base"
	fetch_url "$base/linux-$version.tar.sign" "$UPSTREAM_DIR/linux-$version.tar.sign.part" ||
		die "could not download linux-$version.tar.sign (does $version exist?)"
	fetch_tarball "$base/linux-$version.tar.xz" "$tarball.part" ||
		die "could not download linux-$version.tar.xz"
	# In a subshell: a download that fails verification must not be continued next time
	if ! (verify_download "$version"); then
		rm -f -- "$UPSTREAM_DIR"/*.part
		exit 1
	fi
	# Only one version is kept
	find "$UPSTREAM_DIR" -maxdepth 1 -type f -name 'linux-*' ! -name '*.part' -delete
	mv -- "$tarball.part" "$tarball"
	file_sha256 "$tarball" >"$UPSTREAM_DIR/linux-$version.verified"
	rm -f -- "$UPSTREAM_DIR"/*.part
}

# fetch_tarball URL FILE: download a tarball, continuing FILE if an earlier run left it
# half way. FILE is kept when the download fails, to be continued by the next run, unless
# the server refuses to continue it (FILE was complete, or is of no use): then it starts again
fetch_tarball() {
	local status=0
	[[ ! -s $2 ]] || info "Continuing the download left in $2"
	fetch_url "$1" "$2" big || status=$?
	# curl: 22 is an HTTP error (416 when nothing is left to send), 33 and 36 a refused range
	if [[ $status == @(22|33|36) && -s $2 ]]; then
		rm -f -- "$2"
		status=0
		fetch_url "$1" "$2" big || status=$?
	fi
	return "$status"
}

# open_upstream_cache: set UPSTREAM_DIR to the user's private cache, creating it
open_upstream_cache() {
	[[ $EUID -ne 0 ]] || die "kernel.org is never contacted as root: run this as ${BUILDER:-your user}"
	UPSTREAM_DIR=$(upstream_dir)
	mkdir -p -- "$(dirname -- "$UPSTREAM_DIR")"
	make_private_dir "$UPSTREAM_DIR"
}

# prepare_upstream [reuse]: set UPSTREAM_VERSION and leave its verified tarball in
# UPSTREAM_DIR (see resolve_upstream_version for "reuse")
prepare_upstream() {
	open_upstream_cache
	resolve_upstream_version "${1:-}"
	fetch_upstream "$UPSTREAM_VERSION"
	[[ -n $KERNEL_VERSION ]] || echo "$UPSTREAM_VERSION" >"$(latest_marker "$UPSTREAM_DIR")"
}

# extract_upstream VERSION: unpack the verified tarball as TREE
extract_upstream() {
	local version=$1 unpack=$WORK_DIR/unpack
	info "Unpacking linux-$version.tar.xz into $TREE"
	rm -rf -- "$TREE" "$unpack"
	mkdir -m 0700 -- "$unpack"
	xz -dc -- "$UPSTREAM_DIR/linux-$version.tar.xz" |
		tar -xf - -C "$unpack" --no-same-owner --no-same-permissions ||
		die "could not unpack linux-$version.tar.xz"
	[[ $(ls -A -- "$unpack") == "linux-$version" && -d $unpack/linux-$version && ! -L $unpack/linux-$version ]] ||
		die "linux-$version.tar.xz does not contain just linux-$version/"
	mv -- "$unpack/linux-$version" "$TREE"
	rmdir -- "$unpack"
}
