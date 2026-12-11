#!/system/bin/sh

PATH="/data/adb/ksu/bin:/data/adb/ap/bin:/data/adb/magisk:${PATH}"
export PATH

if [ -z "${MODDIR}" ]; then
	case "$0" in
		*/*) MODDIR=${0%/*} ;;
		*) MODDIR="/data/adb/modules/nmfh" ;;
	esac
	[ -f "${MODDIR}/utils.sh" ] || MODDIR="/data/adb/modules/nmfh"
fi
KSU_BIN=/data/adb/ksud
AP_BIN=/data/adb/apd
NM_BIN=/data/adb/modules/nomount/bin/nm
NM_BIN_UPDATE=/data/adb/modules_update/nomount/bin/nm
PERSISTENT_DIR=/data/adb/nmfh
APPLIED_RULES_FILE="${PERSISTENT_DIR}/.applied_rules"
LOCK_DIR="${PERSISTENT_DIR}/.lock"
USER_APP_UID_RANGE="10000-19999"

## custom rom name
# unique name (does not match the system's)
CUSTOM_ROM_NAMES="lineage|infinity|evolution|crdroid|mistos|axion|pixelos|pixelexperience|rising|lunaris|halcyon|havoc|alphadroid|bliss|calyx|derpfest|graphene|lmodroid|lumine|matrixx|clover|yaap|aospa|cherish|corvus|bananadroid|ricedroid|afterlife|voltageos|arrowos|sparkos|superioros|projectelixir"

# names could conflict with important props (too short, etc)
CUSTOM_ROM_PROP_PREFIXES="cm|voltage|spark|arrow|superior|elixir|ancient|awaken|derp"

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
      log -t nmfh -p i "$*" 2> /dev/null || true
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

nmfh_acquire_lock() {
	lock_wait=${1:-30}
	lock_elapsed=0
	mkdir -p "${PERSISTENT_DIR}" 2> /dev/null
	while ! mkdir "${LOCK_DIR}" 2> /dev/null; do
		if [ -f "${LOCK_DIR}/pid" ]; then
			lock_pid=$(cat "${LOCK_DIR}/pid" 2> /dev/null)
			if [ -n "${lock_pid}" ] && ! kill -0 "${lock_pid}" 2> /dev/null; then
				rm -rf "${LOCK_DIR}" 2> /dev/null
				continue
			fi
		fi
		[ "${lock_elapsed}" -ge "${lock_wait}" ] && return 1
		sleep 1
		lock_elapsed=$((lock_elapsed + 1))
	done
	printf '%s\n' "$$" > "${LOCK_DIR}/pid" 2> /dev/null
	return 0
}

nmfh_release_lock() {
	rm -rf "${LOCK_DIR}" 2> /dev/null
}

clone_perm() {
	TO=$1
	FROM=$2

	if [ -z "${TO}" ] || [ -z "${FROM}" ] || [ ! -e "${FROM}" ]; then
		return 1
	fi

  stat_out=$(busybox stat -c "%a %u %g" "${FROM}" 2> /dev/null || stat -c "%a %u %g" "${FROM}" 2> /dev/null)
	[ -z "${stat_out}" ] && return 1

	set -- ${stat_out}

	# NOTE: permission=$1
	#       owner=$2
	#       group=$3
  busybox chmod "$1" "${TO}" 2> /dev/null || chmod "$1" "${TO}" 2> /dev/null || true
	busybox chown "$2:$3" "${TO}" 2> /dev/null || chown "$2:$3" "${TO}" 2> /dev/null || true
	busybox chcon --reference="${FROM}" "${TO}" 2> /dev/null || chcon --reference="${FROM}" "${TO}" 2> /dev/null || true
}

nmfh_make_fake_file() {
	src_path=$1
	mkdir -p "${PERSISTENT_DIR}/fake_files"
	safe_name=$(printf '%s' "${src_path}" | sed 's|^/||; s|/|_|g')
	fake_file_path="${PERSISTENT_DIR}/fake_files/${safe_name}"
	: > "${fake_file_path}"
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

# Track rules applied by NMFH so re-applying cleanly removes stale/disabled rules
# without touching rules created by other modules
# format: <mode:range|uid|default> <uid_arg> <excl_arg_or_-> <vpath>
nmfh_record_rule() {
	mkdir -p "${PERSISTENT_DIR}" 2> /dev/null
	printf '%s %s %s %s\n' "$1" "$2" "$3" "$4" >> "${APPLIED_RULES_FILE}" 2> /dev/null
}

nmfh_cleanup_applied_rules() {
	[ -f "${APPLIED_RULES_FILE}" ] || return 0
	[ -x "${NM_BIN}" ] || {
		: > "${APPLIED_RULES_FILE}" 2> /dev/null
		return 0
	}

	removed=0
	while IFS=' ' read -r r_mode r_uid r_excl r_vpath || [ -n "${r_mode}" ]; do
		[ -n "${r_vpath}" ] || continue
		set -- rule del
		case "${r_mode}" in
			range) set -- "$@" --uid-range "${r_uid}" ;;
			uid) set -- "$@" --uid "${r_uid}" ;;
			default) ;;
			*) continue ;;
		esac
		if [ -n "${r_excl}" ] && [ "${r_excl}" != "-" ]; then
			set -- "$@" --uid-excluded "${r_excl}"
		fi
		set -- "$@" "${r_vpath}"
		"${NM_BIN}" "$@" 2> /dev/null && removed=$((removed + 1))
	done < "${APPLIED_RULES_FILE}"

	: > "${APPLIED_RULES_FILE}" 2> /dev/null
	if [ "${removed}" -gt 0 ]; then
		nmfh_log "Cleaned up ${removed} previous NMFH rule(s)"
	fi
}

nmfh_hide_range() {
	vpath=$1
	range=${2:-${USER_APP_UID_RANGE}}
	excl=$3
	[ -n "${vpath}" ] || return 1

	set -- rule add --whiteout "${vpath}" --uid-range "${range}"
	[ -n "${excl}" ] && set -- "$@" --uid-excluded "${excl}"

	err=$("${NM_BIN}" "$@" 2>&1)
	if [ $? -eq 0 ]; then
		nmfh_record_rule range "${range}" "${excl:--}" "${vpath}"
		nmfh_log "whiteout ${vpath} [uid-range ${range}${excl:+ !${excl}}]"
		return 0
	else
		nmfh_log "FAILED whiteout ${vpath} [uid-range ${range}${excl:+ !${excl}}]${err:+ (${err})}"
		return 1
	fi
}

nmfh_hide_uid() {
	vpath=$1
	uid=$2
	[ -n "${vpath}" ] && [ -n "${uid}" ] || return 1

  err=$("${NM_BIN}" rule add --whiteout "${vpath}" --uid "${uid}" 2>&1)
  if [ $? -eq 0 ]; then
    nmfh_record_rule uid "${uid}" "-" "${vpath}"
		nmfh_log "whiteout ${vpath} [uid ${uid}]"
		return 0
	else
    nmfh_log "FAILED whiteout ${vpath} [uid ${uid}]${err:+ (${err})}"
		return 1
	fi
}

# Internal redirect helpers (used by LineageOS strings / libstagefright spoofing)
nmfh_redirect_range() {
	vpath=$1
	rpath=$2
	range=${3:-${USER_APP_UID_RANGE}}
	excl=$4
	[ -n "${vpath}" ] && [ -n "${rpath}" ] || return 1

	set -- rule add "${vpath}" "${rpath}" --uid-range "${range}"
	[ -n "${excl}" ] && set -- "$@" --uid-excluded "${excl}"

	err=$("${NM_BIN}" "$@" 2>&1)
	if [ $? -eq 0 ]; then
		nmfh_record_rule range "${range}" "${excl:--}" "${vpath}"
		nmfh_log "redirect ${vpath} -> ${rpath} [uid-range ${range}${excl:+ !${excl}}]"
		return 0
	else
		nmfh_log "FAILED redirect ${vpath} -> ${rpath} [uid-range ${range}${excl:+ !${excl}}]${err:+ (${err})}"
		return 1
	fi
}

nmfh_redirect_uid() {
	vpath=$1
	rpath=$2
	uid=$3
	[ -n "${vpath}" ] && [ -n "${rpath}" ] && [ -n "${uid}" ] || return 1

  err=$("${NM_BIN}" rule add "${vpath}" "${rpath}" --uid "${uid}" 2>&1)
  if [ $? -eq 0 ]; then
		nmfh_record_rule uid "${uid}" "-" "${vpath}"
		nmfh_log "redirect ${vpath} -> ${rpath} [uid ${uid}]"
		return 0
	else
    nmfh_log "FAILED redirect ${vpath} -> ${rpath} [uid ${uid}]${err:+ (${err})}"
		return 1
	fi
}

NMFH_PKG_CACHE=""
NMFH_PKG_CACHE_LOADED=0

nmfh_load_pkg_cache() {
  [ "${NMFH_PKG_CACHE_LOADED}" = "1" ] && [ -n "${NMFH_PKG_CACHE}" ] && return 0

  max_wait=30
  # for webui call
	[ "${NMFH_MANUAL_RUN}" = "1" ] && max_wait=3

  wait_sec=0
  while [ "${wait_sec}" -lt "${max_wait}" ]; do
		NMFH_PKG_CACHE=$(cmd package list packages -U 2> /dev/null)
		[ -z "${NMFH_PKG_CACHE}" ] && NMFH_PKG_CACHE=$(pm list packages -U 2> /dev/null)
		if [ -n "${NMFH_PKG_CACHE}" ]; then
			NMFH_PKG_CACHE_LOADED=1
			return 0
		fi
		sleep 1
		wait_sec=$((wait_sec + 1))
	done

	# fallback to read /data/system/packages.list if pm is unavailable
  if [ -r "/data/system/packages.list" ]; then
		NMFH_PKG_CACHE=$(awk '{print "package:"$1" uid:"$2}' /data/system/packages.list 2> /dev/null)
		if [ -n "${NMFH_PKG_CACHE}" ]; then
			NMFH_PKG_CACHE_LOADED=1
			return 0
		fi
	fi

	NMFH_PKG_CACHE_LOADED=1
	return 1
}

nmfh_is_pkg_name() {
	case "$1" in
		*.*)
			case "$1" in
				*[!a-zA-Z0-9_.]* | .* | *. | *..*) return 1 ;;
				*) return 0 ;;
			esac
			;;
		*) return 1 ;;
	esac
}

# parse "<lo>-<hi>" into NMFH_RANGE_LO and NMFH_RANGE_HI (swapping if lo > hi)
nmfh_parse_uid_range() {
	_spec=$1
	_lo=${_spec%-*}
	_hi=${_spec#*-}
	if [ -z "${_lo}" ] || [ -z "${_hi}" ]; then
		return 1
	fi
	case "${_lo}${_hi}" in
		*[!0-9]*) return 1 ;;
	esac
	if [ "${_lo}" -gt "${_hi}" ]; then
		_tmp=${_lo}
		_lo=${_hi}
		_hi=${_tmp}
	fi
	NMFH_RANGE_LO=${_lo}
	NMFH_RANGE_HI=${_hi}
	return 0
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


NMFH_SCOPE_CACHE_KEY=""
NMFH_SCOPE_CACHE_RULES=""

# Resolve a group's scope into minimal non-overlapping nm rule specs:
#   blacklist_mode != 0 -> Blacklist mode: USER_APP_UID_RANGE minus uid_list
#   blacklist_mode == 0 -> Whitelist mode: merged intervals from uid_list
# Output lines stored in NMFH_SCOPE_CACHE_RULES:
#   range <lo>-<hi> <excl_or_->
#   uid <uid> -
nmfh_build_scope_rules() {
	bl_mode=$1
	b_list=$2
	NMFH_SCOPE_CACHE_RULES=""

	raw_uids=$(printf '%s' "${b_list}" | tr ',' ' ' | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')

	if [ "${bl_mode}" != "0" ] && [ -z "${raw_uids}" ]; then
		NMFH_SCOPE_CACHE_RULES="range ${USER_APP_UID_RANGE} -"
		return 0
	fi

	if [ "${bl_mode}" = "0" ] && [ -z "${raw_uids}" ]; then
		return 0
	fi

	intervals=""
	set -f
	for token in ${raw_uids}; do
		case "${token}" in
			*-*)
				if ! nmfh_parse_uid_range "${token}"; then
					nmfh_log "SKIP invalid UID range: ${token}"
					continue
				fi
				intervals="${intervals}${NMFH_RANGE_LO} ${NMFH_RANGE_HI}
"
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
						intervals="${intervals}${ruid} ${ruid}
"
					done
					continue
				fi

				case "${token}" in
					'' | *[!0-9]*)
						nmfh_log "SKIP invalid target: ${token}"
						continue
						;;
				esac
				intervals="${intervals}${token} ${token}
"
				;;
		esac
	done
	set +f

	if [ -z "${intervals}" ]; then
		if [ "${bl_mode}" != "0" ]; then
			NMFH_SCOPE_CACHE_RULES="range ${USER_APP_UID_RANGE} -"
		fi
		return 0
	fi

	NMFH_SCOPE_CACHE_RULES=$(printf '%s' "${intervals}" | sort -n -k1,1 -k2,2 | awk -v bl="${bl_mode}" -v blo="${USER_APP_UID_RANGE%-*}" -v bhi="${USER_APP_UID_RANGE#*-}" '
		BEGIN { blo += 0; bhi += 0 }
		NF == 2 {
			a = $1 + 0; b = $2 + 0
			if (bl != "0") {
				if (b < blo || a > bhi) next
				if (a < blo) a = blo
				if (b > bhi) b = bhi
			}
			if (m == 0 || a > mhi[m] + 1) { m++; mlo[m] = a; mhi[m] = b }
			else if (b > mhi[m]) mhi[m] = b
		}
		END {
			if (bl == "0") {
				for (i = 1; i <= m; i++)
					if (mlo[i] == mhi[i]) printf "uid %d -\n", mlo[i]
					else printf "range %d-%d -\n", mlo[i], mhi[i]
				exit
			}
			cur = blo
			for (i = 1; i <= m; i++) {
				if (mlo[i] > cur) { k++; ilo[k] = cur; ihi[k] = mlo[i] - 1 }
				cur = mhi[i] + 1
			}
			if (cur <= bhi) { k++; ilo[k] = cur; ihi[k] = bhi }
			for (i = 1; i <= k; i++) {
				if (i + 1 <= k) { printf "range %d-%d %d-%d\n", ilo[i], ihi[i + 1], ihi[i] + 1, ilo[i + 1] - 1; i++ }
				else if (ilo[i] == ihi[i]) printf "uid %d -\n", ilo[i]
				else printf "range %d-%d -\n", ilo[i], ihi[i]
			}
		}
	')
}

# Apply a rule with a group's scope settings:
#   blacklist_mode != 0 -> Blacklist mode (all user apps 10000-19999 except listed apps/UIDs)
#   blacklist_mode == 0 -> Whitelist mode (only listed apps/UIDs)
# Usage: nmfh_apply_scoped_rule <blacklist_mode> <uid_spec_list> <whiteout|redirect> <vpath> [rpath]
nmfh_apply_scoped_rule() {
	blacklist_mode=$1
	uid_list=$2
	mode=$3
	vpath=$4
	rpath=$5

	[ -n "${vpath}" ] || return 1

	scope_key="${blacklist_mode}|${uid_list}"
	if [ "${scope_key}" != "${NMFH_SCOPE_CACHE_KEY}" ]; then
		nmfh_build_scope_rules "${blacklist_mode}" "${uid_list}"
		NMFH_SCOPE_CACHE_KEY="${scope_key}"
	fi

	if [ -z "${NMFH_SCOPE_CACHE_RULES}" ]; then
		nmfh_log "SKIP ${mode} ${vpath}: target scope is empty"
		return 0
	fi

	printf '%s\n' "${NMFH_SCOPE_CACHE_RULES}" | while IFS=' ' read -r s_type s_uid s_excl; do
		[ -n "${s_type}" ] || continue
		[ "${s_excl}" = "-" ] && s_excl=""
		if [ "${s_type}" = "range" ]; then
			if [ "${mode}" = "whiteout" ]; then
				nmfh_hide_range "${vpath}" "${s_uid}" "${s_excl}"
			else
				nmfh_redirect_range "${vpath}" "${rpath}" "${s_uid}" "${s_excl}"
			fi
		else
			if [ "${mode}" = "whiteout" ]; then
				nmfh_hide_uid "${vpath}" "${s_uid}"
			else
				nmfh_redirect_uid "${vpath}" "${rpath}" "${s_uid}"
			fi
		fi
	done
}

nmfh_apply_paths_hiding_rule() {
	nmfh_apply_scoped_rule "${config_paths_hiding_blacklist_mode:-${config_paths_hiding_all_user_apps:-1}}" "${config_paths_hiding_uids}" whiteout "$1"
}

nmfh_apply_custom_rom_rule() {
	nmfh_apply_scoped_rule "${config_custom_rom_blacklist_mode:-${config_custom_rom_all_user_apps:-1}}" "${config_custom_rom_uids}" "$1" "$2" "$3"
}

# check whether any component of a path matches CUSTOM_ROM_NAMES (case-insensitive)
nmfh_path_matches_custom_rom() {
	printf '%s' "$1" | grep -qiE "${CUSTOM_ROM_NAMES}"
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
  set -- "$@" -mindepth 1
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
	trimmed=$(printf '%s' "${line}" | sed 's/^[[:space:]]*//; s/[[:space:]]#.*$//; s/[[:space:]]*$//')
	case "${trimmed}" in
		'' | \#*) return 0 ;;
	esac

	set -f
	# shellcheck disable=SC2086
	set -- ${trimmed}
	set +f

	vpath=$1
	shift || return 0
	case "${vpath}" in
		/sdcard) vpath="/storage/emulated/0" ;;
		/sdcard/*) vpath="/storage/emulated/0${vpath#/sdcard}" ;;
	esac
	while [ "${vpath}" != "/" ] && [ "${vpath%/}" != "${vpath}" ]; do
		vpath=${vpath%/}
	done

	case "${vpath}" in
		/*) ;;
		*)
			nmfh_log "SKIP custom whiteout invalid path: ${vpath}"
			return 0
			;;
	esac

	uid_spec=""
	excl_spec=""
	for arg in "$@"; do
		case "${arg}" in
			!*) excl_spec=${arg#!} ;;
			*) [ -z "${uid_spec}" ] && uid_spec=${arg} ;;
		esac
	done

	[ -z "${uid_spec}" ] && uid_spec="${USER_APP_UID_RANGE}"

  uid_targets=""
	if nmfh_is_pkg_name "${uid_spec}"; then
		nmfh_load_pkg_cache
		resolved=$(nmfh_resolve_pkg_uids "${uid_spec}")
		if [ -z "${resolved}" ]; then
			nmfh_log "SKIP custom whiteout ${vpath}: package not found (${uid_spec})"
			return 0
		fi
    uid_targets="${resolved}"
	else
		uid_targets="${uid_spec}"
	fi

	excl_range=""
	if [ -n "${excl_spec}" ]; then
		if nmfh_is_pkg_name "${excl_spec}"; then
			nmfh_load_pkg_cache
			resolved_excl=$(nmfh_resolve_pkg_uids "${excl_spec}")
			if [ -z "${resolved_excl}" ]; then
				nmfh_log "WARN custom whiteout ${vpath}: excluded package not found (${excl_spec}), applying without exclusion"
			else
				first_excl=${resolved_excl%% *}
				excl_range="${first_excl}-${first_excl}"
			fi
		else
			case "${excl_spec}" in
				*-*)
					if ! nmfh_parse_uid_range "${excl_spec}"; then
						nmfh_log "SKIP custom whiteout ${vpath}: invalid excluded range (${excl_spec})"
						return 0
					fi
					excl_range="${NMFH_RANGE_LO}-${NMFH_RANGE_HI}"
					;;
				*[!0-9]* | '')
					nmfh_log "SKIP custom whiteout ${vpath}: invalid excluded UID (${excl_spec})"
					return 0
					;;
				*)
					excl_range="${excl_spec}-${excl_spec}"
					;;
			esac
		fi
	fi

	set -f
	for target in ${uid_targets}; do
		rec_mode=""
		rec_uid=""
		rec_excl="-"
		set --

		case "${target}" in
			all)
				set -- "$@" --uid-range all
				rec_mode="range"
				rec_uid="all"
				;;
			*-*)
				if ! nmfh_parse_uid_range "${target}"; then
					nmfh_log "SKIP custom whiteout ${vpath}: invalid UID range (${target})"
					continue
				fi
				if [ "${NMFH_RANGE_LO}" -eq "${NMFH_RANGE_HI}" ] && [ -z "${excl_range}" ]; then
					set -- "$@" --uid "${NMFH_RANGE_LO}"
					rec_mode="uid"
					rec_uid="${NMFH_RANGE_LO}"
				else
					set -- "$@" --uid-range "${NMFH_RANGE_LO}-${NMFH_RANGE_HI}"
					rec_mode="range"
					rec_uid="${NMFH_RANGE_LO}-${NMFH_RANGE_HI}"
				fi
				;;
			*[!0-9]* | '')
				nmfh_log "SKIP custom whiteout ${vpath}: invalid target (${target})"
				continue
				;;
			*)
				set -- "$@" --uid "${target}"
				rec_mode="uid"
				rec_uid="${target}"
				;;
		esac

		if [ -n "${excl_range}" ]; then
			set -- "$@" --uid-excluded "${excl_range}"
			rec_excl="${excl_range}"
		fi

		err=$("${NM_BIN}" rule add --whiteout "${vpath}" "$@" 2>&1)
		if [ $? -eq 0 ]; then
			nmfh_record_rule "${rec_mode}" "${rec_uid}" "${rec_excl}" "${vpath}"
			nmfh_log "custom whiteout ${vpath} [${rec_uid}${excl_range:+ !${excl_range}}]"
		else
			nmfh_log "FAILED custom whiteout ${vpath} [${rec_uid}]${err:+ (${err})}"
		fi
	done
	set +f
}

nmfh_count_applied_rules() {
	[ -f "${APPLIED_RULES_FILE}" ] || {
		printf '0'
		return 0
	}
	count=$(grep -c '[^[:space:]]' "${APPLIED_RULES_FILE}" 2> /dev/null | tr -d ' ')
	printf '%s' "${count:-0}"
}

# remove a single rule entry from .applied_rules (used by WebUI per-rule delete)
nmfh_unrecord_rule() {
	[ -f "${APPLIED_RULES_FILE}" ] || return 0
	t_mode=$1
	t_uid=$2
	t_excl=${3:--}
	t_vpath=$4
	[ -n "${t_vpath}" ] || return 1

	tmp_file="${APPLIED_RULES_FILE}.tmp.$$"
	awk -v tm="${t_mode}" -v tu="${t_uid}" -v te="${t_excl}" -v tv="${t_vpath}" '
		function norm_vpath(p) {
			while (length(p) > 1 && substr(p, length(p), 1) == "/") {
				p = substr(p, 1, length(p) - 1)
			}
			return p
		}
		BEGIN { tv = norm_vpath(tv) }
		{
			line = $0
			sub(/^[[:space:]]+/, "", line)
			if (line == "") next
			n = split(line, f, " ")
			if (n < 4) { print; next }
			m = f[1]; u = f[2]; e = f[3]
			v = substr(line, length(m) + length(u) + length(e) + 4)
			v = norm_vpath(v)
			if (m == "range" && index(u, "-") > 0) {
				split(u, r, "-")
				if (r[1] == r[2]) { m = "uid"; u = r[1] }
			}
			if (m == tm && u == tu && e == te && v == tv) next
			if (tm == "range" && tu == "all" && m == "uid" && u == "0" && e == te && v == tv) next
			print
		}
	' "${APPLIED_RULES_FILE}" > "${tmp_file}" 2> /dev/null && mv -f "${tmp_file}" "${APPLIED_RULES_FILE}" || rm -f "${tmp_file}"
}

nmfh_update_description() {
	[ -x "${KSU_BIN}" ] || [ -x "${AP_BIN}" ] || return 0
	description="An addon for NoMount to hide files and paths"

	if nmfh_is_nm_supported; then
		new_desc="[✅ Active | NMFH Rules: $(nmfh_count_applied_rules)] ${description}"
	else
		new_desc="[❌ Inactive | NoMount unavailable] ${description}"
	fi

  # incase has mutiple binary (ksud and apd)
	if [ -x "${KSU_BIN}" ]; then
		KSU_MODULE="${KSU_MODULE:-nmfh}" "${KSU_BIN}" module config set override.description "${new_desc}" 2> /dev/null
	fi
	if [ -x "${AP_BIN}" ]; then
		AP_MODULE="${AP_MODULE:-nmfh}" "${AP_BIN}" module config set override.description "${new_desc}" 2> /dev/null
	fi
	return 0
}
