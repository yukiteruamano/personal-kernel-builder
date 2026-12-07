# shellcheck shell=bash
# Kernel config files: reading, editing, checking and comparing them.

# Architecture in a config header: a native build leaves ARCH unset and the kernel then
# writes "Linux/x86" for both
CONFIG_ARCHS="x86|$SUPPORTED_ARCHS"
# Symbols derived from the compiler or forced by the tool: ignored when comparing configs
IGNORED_SYMBOLS='^CONFIG_(CC_|GCC_|CLANG_|AS_|LD_|RUSTC_|RUST_|BINDGEN_|PAHOLE_|TOOLS_SUPPORT_|LOCALVERSION=|MODULE_SIG_KEY=)'

# config_value NAME FILE: value of CONFIG_NAME in FILE
config_value() {
	sed -n "s/^CONFIG_$1=\"\{0,1\}\([^\"]*\)\"\{0,1\}$/\1/p" "$2"
}

# config_version FILE: kernel version in the header of FILE ("# Linux/x86 7.3.3 Kernel
# Configuration"; hand-written headers such as "# Linux/x86 7.2, ..." count too)
config_version() {
	sed -nE "/^# Linux\/($CONFIG_ARCHS) ([^ ,]+).*/{s//\2/p;q}" "$1"
}

# check_config_arch FILE: reject a config whose header names an unsupported architecture
check_config_arch() {
	local arch
	arch=$(sed -nE '/^# Linux\/([^ ]+) .*/{s//\1/p;q}' "$1")
	[[ -z $arch || $arch =~ ^($CONFIG_ARCHS)$ ]] ||
		die "$1 is a Linux/$arch config: only i386 and x86_64 are supported"
}

# set_config_str FILE NAME VALUE: set CONFIG_NAME="VALUE" in FILE
set_config_str() {
	local file=$1 name=$2 value=$3
	sed -i "/^# CONFIG_$name is not set$/d" "$file"
	if grep -q "^CONFIG_$name=" "$file"; then
		sed -i "s|^CONFIG_$name=.*|CONFIG_$name=\"$value\"|" "$file"
	else
		printf 'CONFIG_%s="%s"\n' "$name" "$value" >>"$file"
	fi
}

# set_localversion FILE: make the release end in -NAME and nothing else
set_localversion() {
	set_config_str "$1" LOCALVERSION "-$NAME"
	sed -i 's/^CONFIG_LOCALVERSION_AUTO=y$/# CONFIG_LOCALVERSION_AUTO is not set/' "$1"
}

# check_critical FILE: fail if any CRITICAL_OPTIONS entry is not enabled as required in FILE
# (NAME means y or m, NAME=y means built in)
check_critical() {
	local file=$1 entry name want value
	local -a entries bad=()
	if [[ -z $CRITICAL_OPTIONS ]]; then
		warn "CRITICAL_OPTIONS is empty in $CONF_FILE: no option of $file is checked"
		return 0
	fi
	read -ra entries <<<"$CRITICAL_OPTIONS"
	for entry in "${entries[@]}"; do
		name=${entry%%=*}
		want=${entry#"$name"}
		value=$(config_value "$name" "$file")
		if [[ -n $want ]]; then
			[[ "=$value" == "$want" ]] || bad+=("$name=${value:-unset} (needs ${want#=})")
		else
			[[ $value == [ym] ]] || bad+=("$name=${value:-unset} (needs y or m)")
		fi
	done
	((${#bad[@]} == 0)) || die "critical options wrong in $file: ${bad[*]}"
}

# check_signing FILE: with MODULE_SIG, modules must be signed during the build, because
# build deletes the private key afterwards
check_signing() {
	[[ $(config_value MODULE_SIG "$1") != y || $(config_value MODULE_SIG_ALL "$1") == y ]] ||
		die "CONFIG_MODULE_SIG_ALL must be y in $1: the signing key only exists during the build"
}

# config_changes WANTED RESULT: options of WANTED whose value differs in RESULT;
# "n" is a disabled option, "(gone)" a symbol RESULT does not have at all
config_changes() {
	awk -v skip="$IGNORED_SYMBOLS" '
		/^CONFIG_/ { i = index($0, "="); name = substr($0, 1, i - 1); value = substr($0, i + 1) }
		/^# CONFIG_[A-Za-z0-9_]+ is not set$/ { name = $2; value = "n" }
		!/^CONFIG_/ && !/^# CONFIG_[A-Za-z0-9_]+ is not set$/ { next }
		(name "=") ~ skip { next }
		FNR == NR { want[name] = value; next }
		{ got[name] = value }
		END {
			# test "in" first: reading got[name] would create the entry
			for (name in want)
				if (!(name in got)) {
					# a disabled symbol that no longer exists changes nothing
					if (want[name] != "n")
						printf "%s: %s -> (gone)\n", name, want[name]
				} else if (want[name] != got[name])
					printf "%s: %s -> %s\n", name, want[name], got[name]
		}
	' "$1" "$2" | sort
}
