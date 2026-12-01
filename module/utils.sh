#!/system/bin/sh

[ -z "${MODDIR}" ] && MODDIR=${0%/*}
KSU_BIN=/data/adb/ksud
KSU_MODULES_DIR=/data/adb/modules
NM_BIN=/data/adb/modules/nomount/bin/nm
NM_BIN_UPDATE=/data/adb/modules_update/nomount/bin/nm
PERSISTENT_DIR=/data/adb/nmfh
USER_APP_UID_RANGE="10000-19999"
CUSTOM_ROM_NAMES="lineage|infinity|evolution|crdroid|mistos|axion|pixelos|rising|lunaris|halcyon|havoc|alphadroid|bliss|calyx|derpfest|graphene|lmodroid|lumine|matrixx|clover|yaap|aospa"

if [ ! -x "${NM_BIN}" ] && [ -x "${NM_BIN_UPDATE}" ]; then
	NM_BIN="${NM_BIN_UPDATE}"
fi

nmfh_ensure_config() {
	mkdir -p "${PERSISTENT_DIR}/fake_files"
	if [ ! -f "${PERSISTENT_DIR}/config.sh" ] && [ -f "${MODDIR}/config.sh" ]; then
		cp "${MODDIR}/config.sh" "${PERSISTENT_DIR}/config.sh"
	fi
}

nmfh_log() {
	if [ "${config_nmfh_logs}" = "1" ]; then
    log -t nmfh -p i "$*"
	fi
}

nmfh_get_nm_version() {
	[ -x "${NM_BIN}" ] || return 1
	"${NM_BIN}" version 2> /dev/null | head -n 1 | tr -d '\r'
}

nmfh_is_nm_supported() {
	ver=$(nmfh_get_nm_version)
	[ -n "${ver}" ] || return 1
	ver_num=${ver%% *}
	case "${ver_num}" in
		'' | *[!0-9]*) return 1 ;;
	esac
	[ "${ver_num}" -ge 22 ]
}

nmfh_wait_nomount() {
	max_wait=${1:-20}
	elapsed=0
	while [ "${elapsed}" -lt "${max_wait}" ]; do
		if nmfh_is_nm_supported; then
			return 0
		fi
		sleep 1
		elapsed=$((elapsed + 1))
	done
	return 1
}

clone_perm() {
	TO=$1
	FROM=$2

	if [ -z "${TO}" ] || [ -z "${FROM}" ] || [ ! -e "${FROM}" ]; then
		return
	fi

	stat_out=$(busybox stat -c "%a %U %G" "${FROM}" 2> /dev/null || stat -c "%a %U %G" "${FROM}" 2> /dev/null)
	[ -z "${stat_out}" ] && return

	set -- ${stat_out}
	permission=$1
	owner=$2
	group=$3

	chmod "${permission}" "${TO}" 2> /dev/null
	chown "${owner}:${group}" "${TO}" 2> /dev/null
	chcon --reference="${FROM}" "${TO}" 2> /dev/null || busybox chcon --reference="${FROM}" "${TO}" 2> /dev/null
}

nmfh_make_fake_file() {
	src_path=$1
	mkdir -p "${PERSISTENT_DIR}/fake_files"
	safe_name=$(printf '%s' "${src_path}" | sed 's|^/||; s|/|_|g')
	fake_file_path="${PERSISTENT_DIR}/fake_files/${safe_name}"
	if [ ! -f "${fake_file_path}" ]; then
		: > "${fake_file_path}"
	fi
	clone_perm "${fake_file_path}" "${src_path}"
	printf '%s' "${fake_file_path}"
}

# Copy real file and replace "lineage" with "android"
# Preserves file size and valid CIL/XML/RC syntax instead of 0-byte truncation
nmfh_make_sanitized_file() {
	src_path=$1
	mkdir -p "${PERSISTENT_DIR}/fake_files"
	safe_name=$(printf '%s' "${src_path}" | sed 's|^/||; s|/|_|g')
	fake_file_path="${PERSISTENT_DIR}/fake_files/${safe_name}"
	sed 's/[Ll][Ii][Nn][Ee][Aa][Gg][Ee]/android/g' "${src_path}" > "${fake_file_path}" 2> /dev/null || : > "${fake_file_path}"
	clone_perm "${fake_file_path}" "${src_path}"
	printf '%s' "${fake_file_path}"
}

nmfh_hide_range() {
	vpath=$1
	range=${2:-${USER_APP_UID_RANGE}}
	[ -n "${vpath}" ] || return 1

	if "${NM_BIN}" rule add --whiteout "${vpath}" --uid-range "${range}" 2> /dev/null; then
		nmfh_log "whiteout ${vpath} [uid-range ${range}]"
		return 0
	else
		nmfh_log "FAILED whiteout ${vpath} [uid-range ${range}]"
		return 1
	fi
}

nmfh_hide_uid() {
	vpath=$1
	uid=$2
	[ -n "${vpath}" ] && [ -n "${uid}" ] || return 1

	if "${NM_BIN}" rule add --whiteout "${vpath}" --uid "${uid}" 2> /dev/null; then
		nmfh_log "whiteout ${vpath} [uid ${uid}]"
		return 0
	else
		nmfh_log "FAILED whiteout ${vpath} [uid ${uid}]"
		return 1
	fi
}

# Internal redirect helpers (used by LineageOS strings / libstagefright spoofing)
nmfh_redirect_range() {
	vpath=$1
	rpath=$2
	range=${3:-${USER_APP_UID_RANGE}}
	[ -n "${vpath}" ] && [ -n "${rpath}" ] || return 1

	if "${NM_BIN}" rule add "${vpath}" "${rpath}" --uid-range "${range}" 2> /dev/null; then
		nmfh_log "redirect ${vpath} -> ${rpath} [uid-range ${range}]"
		return 0
	else
		nmfh_log "FAILED redirect ${vpath} -> ${rpath} [uid-range ${range}]"
		return 1
	fi
}

nmfh_redirect_uid() {
	vpath=$1
	rpath=$2
	uid=$3
	[ -n "${vpath}" ] && [ -n "${rpath}" ] && [ -n "${uid}" ] || return 1

	if "${NM_BIN}" rule add "${vpath}" "${rpath}" --uid "${uid}" 2> /dev/null; then
		nmfh_log "redirect ${vpath} -> ${rpath} [uid ${uid}]"
		return 0
	else
		nmfh_log "FAILED redirect ${vpath} -> ${rpath} [uid ${uid}]"
		return 1
	fi
}

NMFH_PKG_CACHE=""
NMFH_PKG_CACHE_LOADED=0

nmfh_load_pkg_cache() {
	[ "${NMFH_PKG_CACHE_LOADED}" = "1" ] && return 0

	wait_sec=0
	while [ "${wait_sec}" -lt 30 ]; do
		NMFH_PKG_CACHE=$(cmd package list packages -U 2> /dev/null || pm list packages -U 2> /dev/null)
		if [ -n "${NMFH_PKG_CACHE}" ]; then
			NMFH_PKG_CACHE_LOADED=1
			return 0
		fi
		sleep 1
		wait_sec=$((wait_sec + 1))
	done

	NMFH_PKG_CACHE_LOADED=1
	return 1
}

nmfh_is_pkg_name() {
	case "$1" in
		*.* )
			case "$1" in
				*[!a-zA-Z0-9_.]* | .* | *. | *..*) return 1 ;;
				*) return 0 ;;
			esac
			;;
		*) return 1 ;;
	esac
}

# Resolve an Android package name (e.g. com.vnid) to its UID(s)
nmfh_resolve_pkg_uids() {
	pkg=$1
	nmfh_load_pkg_cache || return 1
	escaped=$(printf '%s' "${pkg}" | sed 's/\./\\./g')
	uids=$(printf '%s\n' "${NMFH_PKG_CACHE}" | sed -n "s/^package:${escaped} uid:\([0-9,][0-9,]*\).*/\1/p" | tr ',' ' ' | tr '\n' ' ')
	uids=$(printf '%s' "${uids}" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')
	[ -n "${uids}" ] || return 1
	printf '%s' "${uids}"
}

# Apply a rule with a group's target scope settings (package names, UIDs, ranges, or 'all')
# Usage: nmfh_apply_scoped_rule <all_user_apps_flag> <target_spec_list> <whiteout|redirect> <vpath> [rpath]
nmfh_apply_scoped_rule() {
	all_flag=$1
	uid_list=$2
	mode=$3
	vpath=$4
	rpath=$5

	[ -n "${vpath}" ] || return 1

	if [ "${all_flag}" != "0" ]; then
		if [ "${mode}" = "whiteout" ]; then
			nmfh_hide_range "${vpath}" "${USER_APP_UID_RANGE}"
		else
			nmfh_redirect_range "${vpath}" "${rpath}" "${USER_APP_UID_RANGE}"
		fi
		return $?
	fi

	raw_uids=$(printf '%s' "${uid_list}" | tr ',' ' ')
	if [ -z "${raw_uids}" ]; then
		nmfh_log "SKIP ${mode} ${vpath}: target scope is empty"
		return 0
	fi

	for token in ${raw_uids}; do
		case "${token}" in
			all)
				if [ "${mode}" = "whiteout" ]; then
					nmfh_hide_range "${vpath}" "all"
				else
					nmfh_redirect_range "${vpath}" "${rpath}" "all"
				fi
				;;
			*-*)
				lo=${token%-*}
				hi=${token#*-}
				case "${lo}${hi}" in
					'' | *[!0-9]*)
						nmfh_log "SKIP invalid UID range: ${token}"
						continue
						;;
				esac
				if [ "${mode}" = "whiteout" ]; then
					nmfh_hide_range "${vpath}" "${lo}-${hi}"
				else
					nmfh_redirect_range "${vpath}" "${rpath}" "${lo}-${hi}"
				fi
				;;
			*)
				if nmfh_is_pkg_name "${token}"; then
					nmfh_load_pkg_cache || continue
					resolved=$(nmfh_resolve_pkg_uids "${token}")
					if [ -z "${resolved}" ]; then
						nmfh_log "SKIP package not found: ${token}"
						continue
					fi
					for ruid in ${resolved}; do
						if [ "${mode}" = "whiteout" ]; then
							nmfh_hide_uid "${vpath}" "${ruid}"
						else
							nmfh_redirect_uid "${vpath}" "${rpath}" "${ruid}"
						fi
					done
					continue
				fi

				case "${token}" in
					'' | *[!0-9]*)
						nmfh_log "SKIP invalid target: ${token}"
						continue
						;;
				esac
				if [ "${mode}" = "whiteout" ]; then
					nmfh_hide_uid "${vpath}" "${token}"
				else
					nmfh_redirect_uid "${vpath}" "${rpath}" "${token}"
				fi
				;;
		esac
	done
}

nmfh_apply_paths_hiding_rule() {
	nmfh_apply_scoped_rule "${config_paths_hiding_all_user_apps}" "${config_paths_hiding_uids}" whiteout "$1"
}

nmfh_apply_custom_rom_rule() {
	nmfh_apply_scoped_rule "${config_custom_rom_all_user_apps}" "${config_custom_rom_uids}" "$1" "$2" "$3"
}

# Single-pass find with -prune so nested children inside matched dirs are not flooded
# Usage: nmfh_find_custom_rom <extra_find_args_or_empty> <dir1> [dir2 ...]
nmfh_find_custom_rom() {
	extra=$1
	shift

	roots=""
	for d in "$@"; do
		[ -d "${d}" ] && roots="${roots} ${d}"
	done
	[ -n "${roots}" ] || return 0

	set --
	for d in ${roots}; do
		set -- "$@" "${d}"
	done
	if [ -n "${extra}" ]; then
		# shellcheck disable=SC2086
		set -- "$@" ${extra}
	fi

	set -- "$@" "("
	first=1
	for name in $(printf '%s' "${CUSTOM_ROM_NAMES}" | tr '|' ' '); do
		if [ "${first}" = "1" ]; then
			set -- "$@" -iname "*${name}*"
			first=0
		else
			set -- "$@" -o -iname "*${name}*"
		fi
	done
	set -- "$@" ")" -prune -print

	find "$@" 2> /dev/null
}

# Parse and apply one line from custom_whiteout.txt
# Format: <vpath> [pkg | uid | start-end | all] [!excl_pkg | !excl_uid | !start-end]
nmfh_apply_whiteout_line() {
	line=$(printf '%s' "$1" | tr -d '\r')
	trimmed=$(printf '%s' "${line}" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')
	case "${trimmed}" in
		'' | \#*) return 0 ;;
	esac

	set -f
	# shellcheck disable=SC2086
	set -- ${trimmed}
	set +f

	vpath=$(printf '%s' "$1" | sed 's|^/sdcard|/storage/emulated/0|')
	shift || return 0

	uid_spec=""
	excl_spec=""
	for arg in "$@"; do
		case "${arg}" in
			!*) excl_spec=${arg#!} ;;
			*) [ -z "${uid_spec}" ] && uid_spec=${arg} ;;
		esac
	done

	[ -z "${uid_spec}" ] && uid_spec="${USER_APP_UID_RANGE}"

	if nmfh_is_pkg_name "${uid_spec}"; then
		nmfh_load_pkg_cache
		resolved=$(nmfh_resolve_pkg_uids "${uid_spec}")
		if [ -z "${resolved}" ]; then
			nmfh_log "SKIP custom whiteout ${vpath}: package not found (${uid_spec})"
			return 0
		fi
		uid_spec=${resolved%% *}
	fi

	if [ -n "${excl_spec}" ] && nmfh_is_pkg_name "${excl_spec}"; then
		nmfh_load_pkg_cache
		resolved_excl=$(nmfh_resolve_pkg_uids "${excl_spec}")
		if [ -z "${resolved_excl}" ]; then
			nmfh_log "SKIP excluded package not found: ${excl_spec}"
			excl_spec=""
		else
			excl_spec=${resolved_excl%% *}
		fi
	fi

	set -- --whiteout
	case "${uid_spec}" in
		all) set -- "$@" --uid-range all ;;
		*-*) set -- "$@" --uid-range "${uid_spec}" ;;
		*) set -- "$@" --uid "${uid_spec}" ;;
	esac

	if [ -n "${excl_spec}" ]; then
		case "${excl_spec}" in
			*-*) set -- "$@" --uid-excluded "${excl_spec}" ;;
			*) set -- "$@" --uid-excluded "${excl_spec}-${excl_spec}" ;;
		esac
	fi

	if "${NM_BIN}" rule add "$@" "${vpath}" 2> /dev/null; then
		nmfh_log "custom whiteout ${vpath} [${uid_spec}${excl_spec:+ !${excl_spec}}]"
	else
		nmfh_log "FAILED custom whiteout ${vpath} [${uid_spec}]"
	fi
}

nmfh_count_whiteout_rules() {
	"${NM_BIN}" rule list 2> /dev/null | grep -c "(whiteout)" | tr -d ' '
}

nmfh_update_description() {
	[ -x "${KSU_BIN}" ] || return 0

	nm_version=$(nmfh_get_nm_version)
	description="An addon for NoMount to hide files and paths"

	if nmfh_is_nm_supported; then
		rule_count=$(nmfh_count_whiteout_rules)
		"${KSU_BIN}" module config set override.description "[Status: Active ✅ | NoMount: v${nm_version} | Whiteouts: ${rule_count}] ${description}" 2> /dev/null
	else
		"${KSU_BIN}" module config set override.description "[Status: Not Working ❌ | NoMount: unavailable] ${description}" 2> /dev/null
	fi
}
