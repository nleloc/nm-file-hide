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
CONVERTED_MOUNTS_FILE="${PERSISTENT_DIR}/.converted_mounts"
BOOT_ID_FILE="${PERSISTENT_DIR}/.boot_id"
LOCK_DIR="${PERSISTENT_DIR}/.lock"
USER_APP_UID_RANGE="10000-19999"
NMFH_NL='
'

## custom rom name
# unique name (does not match the system's)
CUSTOM_ROM_UNIQUE_NAMES="lineage|crdroid|mistos|axion|pixelos|pixelexperience|lunaris|halcyon|alphadroid|calyx|derpfest|graphene|lmodroid|lumine|matrixx|aospa|corvus|bananadroid|ricedroid|voltageos|arrowos|sparkos|superioros|projectelixir"

# generic / short words need word/camelCase boundary matching
CUSTOM_ROM_BOUNDARY_NAMES="infinity|evolution|rising|havoc|bliss|clover|cherish|afterlife|yaap"

CUSTOM_ROM_NAMES="${CUSTOM_ROM_UNIQUE_NAMES}|${CUSTOM_ROM_BOUNDARY_NAMES}"

# names could conflict with important props (too short, etc)
CUSTOM_ROM_PROP_PREFIXES="cm|voltage|spark|arrow|superior|elixir|ancient|awaken|derp"

nmfh_resolve_nm_bin() {
	if [ -x "${NM_BIN}" ]; then
		return 0
	elif [ -x "${NM_BIN_UPDATE}" ]; then
		NM_BIN="${NM_BIN_UPDATE}"
		return 0
	fi
	return 1
}

nmfh_resolve_nm_bin || true

nmfh_ensure_config() {
	mkdir -p "${PERSISTENT_DIR}/fake_files"
	if [ ! -f "${PERSISTENT_DIR}/config.sh" ] && [ -f "${MODDIR}/config.sh" ]; then
		cp "${MODDIR}/config.sh" "${PERSISTENT_DIR}/config.sh"
		return 0
	fi
	# merge missing keys from module config (keeps user values)
	[ -f "${PERSISTENT_DIR}/config.sh" ] || return 0
	[ -f "${MODDIR}/config.sh" ] || return 0

	# drop legacy split-scope config cleanly
	if grep -qE '^config_(paths_hiding|custom_rom)_(blacklist_mode|uids)=' "${PERSISTENT_DIR}/config.sh" 2>/dev/null; then
		cp -f "${MODDIR}/config.sh" "${PERSISTENT_DIR}/config.sh"
		return 0
	fi

	while IFS='=' read -r _k _v || [ -n "$_k" ]; do
		_k=$(printf '%s' "$_k" | sed 's/^[[:space:]]*//')
		case "$_k" in ''|'#'*) continue ;; esac
		grep -q "^${_k}=" "${PERSISTENT_DIR}/config.sh" 2>/dev/null && continue
		[ -s "${PERSISTENT_DIR}/config.sh" ] && [ -n "$(tail -c 1 "${PERSISTENT_DIR}/config.sh" 2>/dev/null)" ] && printf '\n' >> "${PERSISTENT_DIR}/config.sh"
		printf '%s=%s\n' "$_k" "$_v" >> "${PERSISTENT_DIR}/config.sh"
	done < "${MODDIR}/config.sh"
}

nmfh_log() {
	if [ "${config_nmfh_logs}" = "1" ]; then
      log -t nmfh -p i "$*" 2> /dev/null || true
	fi
}

nmfh_get_nm_version() {
	nmfh_resolve_nm_bin || return 1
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

nmfh_fake_file_path() {
	printf '%s/fake_files/%s' "${PERSISTENT_DIR}" "${1#/}"
}

nmfh_make_fake_file() {
	src_path=$1
	fake_file_path=$(nmfh_fake_file_path "${src_path}")
	mkdir -p "${fake_file_path%/*}"
	: > "${fake_file_path}"
	clone_perm "${fake_file_path}" "${src_path}"
	printf '%s' "${fake_file_path}"
}

# Copy real file and replace "lineage" with "android"
# Preserves file size and valid CIL/XML/RC syntax instead of 0-byte truncation
nmfh_make_sanitized_file() {
	src_path=$1
	fake_file_path=$(nmfh_fake_file_path "${src_path}")
	mkdir -p "${fake_file_path%/*}"
	sed 's/[Ll][Ii][Nn][Ee][Aa][Gg][Ee]/android/g' "${src_path}" > "${fake_file_path}" 2> /dev/null || : > "${fake_file_path}"
	clone_perm "${fake_file_path}" "${src_path}"
	printf '%s' "${fake_file_path}"
}

# Track rules applied by NMFH so re-applying cleanly removes stale/disabled rules
# without touching rules created by other modules
# format: <mode:range|uid|default> <uid_arg> <excl_arg_or_-> <vpath>
nmfh_record_rule() {
	mkdir -p "${PERSISTENT_DIR}" 2> /dev/null
	rule_line="$1 $2 $3 $4"
	if [ -f "${APPLIED_RULES_FILE}" ] && grep -Fxq -- "${rule_line}" "${APPLIED_RULES_FILE}" 2> /dev/null; then
		return 0
	fi
	printf '%s\n' "${rule_line}" >> "${APPLIED_RULES_FILE}" 2> /dev/null
}

nmfh_cleanup_applied_rules() {
	[ -f "${APPLIED_RULES_FILE}" ] || return 0
	if ! nmfh_resolve_nm_bin; then
		nmfh_log "WARN: NoMount binary not available, skipped rule cleanup"
		return 1
	fi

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
	return 0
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

NMFH_ACTIVE_USERS=""
NMFH_ACTIVE_USERS_LOADED=0

# list active users (only 0 unless secondary users are enabled)
nmfh_load_active_users() {
	if [ "${config_include_secondary_users}" != "1" ]; then
		NMFH_ACTIVE_USERS="0"
		NMFH_ACTIVE_USERS_LOADED=0
		return 0
	fi
	if [ "${NMFH_ACTIVE_USERS_LOADED}" = "1" ] && [ -n "${NMFH_ACTIVE_USERS}" ]; then
		return 0
	fi

	_users=""
	_raw_users=$(cmd user list 2> /dev/null)
	[ -z "${_raw_users}" ] && _raw_users=$(pm list users 2> /dev/null)
	if [ -n "${_raw_users}" ]; then
		_users=$(printf '%s\n' "${_raw_users}" | sed -n 's/.*UserInfo{\([0-9][0-9]*\):.*/\1/p')
	fi
	if [ -z "${_users}" ]; then
		for _ud in /data/user/[0-9]*; do
			[ -d "${_ud}" ] || continue
			_uid_dir=${_ud##*/}
			case "${_uid_dir}" in
				'' | *[!0-9]*) continue ;;
			esac
			_users="${_users}${NMFH_NL}${_uid_dir}"
		done
	fi
	NMFH_ACTIVE_USERS=$(printf '0\n%s\n' "${_users}" | awk '/^[0-9]+$/ && !seen[$0]++ { print $0 }' | sort -n | tr '\n' ' ' | sed 's/[[:space:]]*$//')
	[ -n "${NMFH_ACTIVE_USERS}" ] || NMFH_ACTIVE_USERS="0"
	NMFH_ACTIVE_USERS_LOADED=1
}

NMFH_PKG_CACHE=""
NMFH_PKG_CACHE_LOADED=0

nmfh_load_pkg_cache() {
	if [ "${NMFH_PKG_CACHE_LOADED}" = "1" ]; then
		[ -n "${NMFH_PKG_CACHE}" ] && return 0
		return 1
	fi

	nmfh_load_active_users
	max_wait=30
  # for webui call
	[ "${NMFH_MANUAL_RUN}" = "1" ] && max_wait=3

	wait_sec=0
	while [ "${wait_sec}" -lt "${max_wait}" ]; do
		if [ "${config_include_secondary_users}" = "1" ]; then
			_cache=""
			for _u in ${NMFH_ACTIVE_USERS}; do
				_out=$(cmd package list packages --user "${_u}" -U 2> /dev/null)
				[ -z "${_out}" ] && _out=$(pm list packages --user "${_u}" -U 2> /dev/null)
				if [ -z "${_out}" ] && [ "${_u}" = "0" ]; then
					_out=$(cmd package list packages -U 2> /dev/null)
					[ -z "${_out}" ] && _out=$(pm list packages -U 2> /dev/null)
				fi
				[ -n "${_out}" ] && _cache="${_cache}${_cache:+${NMFH_NL}}${_out}"
			done
			NMFH_PKG_CACHE="${_cache}"
		else
			NMFH_PKG_CACHE=$(cmd package list packages -U 2> /dev/null)
			[ -z "${NMFH_PKG_CACHE}" ] && NMFH_PKG_CACHE=$(pm list packages -U 2> /dev/null)
		fi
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
		if [ "${config_include_secondary_users}" = "1" ] && [ -n "${NMFH_PKG_CACHE}" ]; then
			for _u in ${NMFH_ACTIVE_USERS}; do
				[ "${_u}" = "0" ] && continue
				[ -d "/data/user/${_u}" ] || continue
				_extra=$(awk -v u="${_u}" '{
					pkg = $1; aid = $2 + 0
					if (aid >= 10000 && aid <= 19999) {
						print "package:" pkg " uid:" (u * 100000 + aid)
					}
				}' /data/system/packages.list 2> /dev/null)
				[ -n "${_extra}" ] && NMFH_PKG_CACHE="${NMFH_PKG_CACHE}${NMFH_NL}${_extra}"
			done
		fi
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
	uids=$(printf '%s\n' "${NMFH_PKG_CACHE}" \
		| sed -n "s/^package:${escaped} uid:\([0-9,][0-9,]*\).*/\1/p" \
		| tr ',' '\n' \
		| awk '
			/^[0-9]+$/ {
				u = $0 + 0
				if (!seen[u]++) {
					printf "%s%d", (n++ ? " " : ""), u
				}
			}
		')
	[ -n "${uids}" ] || return 1
	printf '%s' "${uids}"
}


NMFH_SCOPE_CACHE_KEY=""
NMFH_SCOPE_CACHE_RULES=""

# Resolve a group's scope into minimal non-overlapping nm rule specs:
#   blacklist_mode != 0 -> Blacklist mode: active user app ranges minus uid_list
#   blacklist_mode == 0 -> Whitelist mode: merged intervals from uid_list
# Output lines stored in NMFH_SCOPE_CACHE_RULES:
#   range <lo>-<hi> <excl_or_->
#   uid <uid> -
nmfh_build_scope_rules() {
	bl_mode=$1
	b_list=${2:-}
	NMFH_SCOPE_CACHE_RULES=""

	nmfh_load_active_users

	raw_uids=$(printf '%s' "${b_list}" | tr ',' ' ' | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')

	if [ "${bl_mode}" != "0" ] && [ -z "${raw_uids}" ]; then
		for _u in ${NMFH_ACTIVE_USERS}; do
			_ulo=$((_u * 100000 + 10000))
			_uhi=$((_u * 100000 + 19999))
			NMFH_SCOPE_CACHE_RULES="${NMFH_SCOPE_CACHE_RULES}${NMFH_SCOPE_CACHE_RULES:+${NMFH_NL}}range ${_ulo}-${_uhi} -"
		done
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
				intervals="${intervals}${NMFH_RANGE_LO} ${NMFH_RANGE_HI}${NMFH_NL}"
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
						intervals="${intervals}${ruid} ${ruid}${NMFH_NL}"
					done
					continue
				fi

				case "${token}" in
					'' | *[!0-9]*)
						nmfh_log "SKIP invalid target: ${token}"
						continue
						;;
				esac
				intervals="${intervals}${token} ${token}${NMFH_NL}"
				;;
		esac
	done
	set +f

	if [ -z "${intervals}" ]; then
		if [ "${bl_mode}" != "0" ]; then
			for _u in ${NMFH_ACTIVE_USERS}; do
				_ulo=$((_u * 100000 + 10000))
				_uhi=$((_u * 100000 + 19999))
				NMFH_SCOPE_CACHE_RULES="${NMFH_SCOPE_CACHE_RULES}${NMFH_SCOPE_CACHE_RULES:+${NMFH_NL}}range ${_ulo}-${_uhi} -"
			done
		fi
		return 0
	fi

	if [ "${bl_mode}" = "0" ]; then
		NMFH_SCOPE_CACHE_RULES=$(printf '%s' "${intervals}" | sort -n -k1,1 -k2,2 | awk '
			NF == 2 {
				a = $1 + 0; b = $2 + 0
				if (m == 0 || a > mhi[m] + 1) { m++; mlo[m] = a; mhi[m] = b }
				else if (b > mhi[m]) mhi[m] = b
			}
			END {
				for (i = 1; i <= m; i++)
					if (mlo[i] == mhi[i]) printf "uid %d -\n", mlo[i]
					else printf "range %d-%d -\n", mlo[i], mhi[i]
			}
		')
		return 0
	fi

	# subtract excluded intervals per active user app range to skip system UIDs
	_sorted_intervals=$(printf '%s' "${intervals}" | sort -n -k1,1 -k2,2)
	for _u in ${NMFH_ACTIVE_USERS}; do
		_ulo=$((_u * 100000 + 10000))
		_uhi=$((_u * 100000 + 19999))
		_urules=$(printf '%s\n' "${_sorted_intervals}" | awk -v blo="${_ulo}" -v bhi="${_uhi}" '
			BEGIN { blo += 0; bhi += 0 }
			NF == 2 {
				a = $1 + 0; b = $2 + 0
				if (b < blo || a > bhi) next
				if (a < blo) a = blo
				if (b > bhi) b = bhi
				if (m == 0 || a > mhi[m] + 1) { m++; mlo[m] = a; mhi[m] = b }
				else if (b > mhi[m]) mhi[m] = b
			}
			END {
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
		[ -n "${_urules}" ] && NMFH_SCOPE_CACHE_RULES="${NMFH_SCOPE_CACHE_RULES}${NMFH_SCOPE_CACHE_RULES:+${NMFH_NL}}${_urules}"
	done
}

nmfh_ensure_scope_cache() {
	nmfh_load_active_users
	scope_key="${1:-}|${2:-}|${config_include_secondary_users:-0}|${NMFH_ACTIVE_USERS}"
	if [ "${scope_key}" != "${NMFH_SCOPE_CACHE_KEY}" ]; then
		nmfh_build_scope_rules "${1:-}" "${2:-}"
		NMFH_SCOPE_CACHE_KEY="${scope_key}"
	fi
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

	nmfh_ensure_scope_cache "${blacklist_mode}" "${uid_list}"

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
	nmfh_apply_scoped_rule "${config_blacklist_mode:-1}" "${config_scope_uids}" whiteout "$1"
}

nmfh_apply_custom_rom_rule() {
	nmfh_apply_scoped_rule "${config_blacklist_mode:-1}" "${config_scope_uids}" "$1" "$2" "$3"
}

# canonicalize Treble partition symlinks and /sdcard
nmfh_canon_sys_path() {
	NMFH_CANON_PATH=$1
	case "${NMFH_CANON_PATH}" in
		/system/vendor | /system/vendor/*) NMFH_CANON_PATH="/vendor${NMFH_CANON_PATH#/system/vendor}" ;;
		/system/product | /system/product/*) NMFH_CANON_PATH="/product${NMFH_CANON_PATH#/system/product}" ;;
		/system/system_ext | /system/system_ext/*) NMFH_CANON_PATH="/system_ext${NMFH_CANON_PATH#/system/system_ext}" ;;
		/system/odm | /system/odm/*) NMFH_CANON_PATH="/odm${NMFH_CANON_PATH#/system/odm}" ;;
		/sdcard | /sdcard/*) NMFH_CANON_PATH="/storage/emulated/0${NMFH_CANON_PATH#/sdcard}" ;;
	esac
	while [ "${#NMFH_CANON_PATH}" -gt 1 ]; do
		case "${NMFH_CANON_PATH}" in
			*/) NMFH_CANON_PATH=${NMFH_CANON_PATH%/} ;;
			*) break ;;
		esac
	done
}

NMFH_ZYGOTE_PATHS=""
NMFH_ZYGOTE_PATHS_LOADED=0

# collect files mapped or opened by zygote processes
nmfh_load_zygote_paths() {
	[ "${NMFH_ZYGOTE_PATHS_LOADED}" = "1" ] && return 0
	NMFH_ZYGOTE_PATHS=""
	NMFH_ZYGOTE_PATHS_LOADED=1

	_zpids=""
	for _zname in zygote64 zygote; do
		_zfound=""
		if [ -x /system/bin/pidof ]; then
			_zfound=$(/system/bin/pidof "${_zname}" 2> /dev/null)
		fi
		if [ -z "${_zfound}" ]; then
			_zfound=$(pidof "${_zname}" 2> /dev/null)
		fi
		[ -n "${_zfound}" ] && _zpids="${_zpids} ${_zfound}"
	done

	if [ -z "${_zpids}" ]; then
		_ps_out=$(/system/bin/ps -A -o PID,NAME 2> /dev/null || ps -A 2> /dev/null)
		if [ -n "${_ps_out}" ]; then
			_zpids=$(printf '%s\n' "${_ps_out}" | awk '
				{
					name = $NF
					if (name == "zygote" || name == "zygote64") {
						for (i = 1; i <= NF; i++) {
							if ($i ~ /^[0-9]+$/) { print $i; break }
						}
					}
				}
			')
		fi
	fi

	_zpids=$(printf '%s\n' ${_zpids} | awk '/^[0-9]+$/ && !seen[$0]++ { printf "%s ", $0 }')
	[ -n "${_zpids}" ] || return 0

	NMFH_ZYGOTE_PATHS=$(
		{
			for _zpid in ${_zpids}; do
				if [ -r "/proc/${_zpid}/maps" ]; then
					awk '{
						idx = index($0, "/")
						if (idx > 0) print substr($0, idx)
					}' "/proc/${_zpid}/maps" 2> /dev/null
				fi
				for _fd in "/proc/${_zpid}/fd"/*; do
					[ -L "${_fd}" ] || continue
					_tgt=$(readlink "${_fd}" 2> /dev/null)
					case "${_tgt}" in
						/*) printf '%s\n' "${_tgt}" ;;
					esac
				done
			done
		} | awk '
			{
				sub(/\r$/, "")
				sub(/ \(deleted\)$/, "")
				if ($0 !~ /^\//) next
				if ($0 ~ /^\/(dev|proc|sys|memfd|anon_inode)(\/|$)/) next
				p = $0
				if (p ~ /^\/system\/(vendor|product|system_ext|odm)(\/|$)/) sub(/^\/system/, "", p)
				if (length(p) > 1) sub(/\/+$/, "", p)
				if (!seen[p]++) print p
			}
		'
	)
}

nmfh_is_zygote_path() {
	[ -n "${NMFH_ZYGOTE_PATHS}" ] || return 1
	nmfh_canon_sys_path "$1"
	case "${NMFH_NL}${NMFH_ZYGOTE_PATHS}${NMFH_NL}" in
		*"${NMFH_NL}${NMFH_CANON_PATH}${NMFH_NL}"* | *"${NMFH_NL}${NMFH_CANON_PATH}/"*) return 0 ;;
	esac
	return 1
}

# check whether any component of a path matches CUSTOM_ROM_NAMES (case-insensitive)
nmfh_path_matches_custom_rom() {
	printf '%s\n' "$1" | LC_ALL=C grep -qiE "${CUSTOM_ROM_UNIQUE_NAMES}" && return 0
	printf '%s\n' "$1" |
		LC_ALL=C sed -E 's/([a-z])([A-Z])/\1_\2/g; s/([A-Z])([A-Z][a-z])/\1_\2/g' |
		LC_ALL=C grep -qiE "(^|[^a-zA-Z])(lib)?(${CUSTOM_ROM_BOUNDARY_NAMES})(os|roms?|x)?([^a-zA-Z]|$)"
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

	# group -o branches inside outer parens so -mindepth / extra apply to all branches
	set -- "$@" "("
	if [ "${config_custom_rom_strict_mode}" != "1" ]; then
		set -- "$@" \
			"(" -type d "(" -iname "fonts" -o -iname "media" ")" -prune ")" \
			-o "(" -iname "*wallpaper*" -prune ")" \
			-o "(" -type f "(" -iname "*.ttf" -o -iname "*.otf" -o -iname "*.ttc" ")" ")" -o
	fi
	set -- "$@" "(" "("
	first=1
	for name in $(printf '%s' "${CUSTOM_ROM_UNIQUE_NAMES}" | tr '|' ' '); do
		if [ "${first}" = "1" ]; then
			set -- "$@" -iname "*${name}*"
			first=0
		else
			set -- "$@" -o -iname "*${name}*"
		fi
	done
	set -- "$@" ")" -prune -print ")"

	# don't prune boundary names in find so real ROM files inside false-positive dirs are still found
	set -- "$@" -o "(" "("
	first=1
	for name in $(printf '%s' "${CUSTOM_ROM_BOUNDARY_NAMES}" | tr '|' ' '); do
		if [ "${first}" = "1" ]; then
			set -- "$@" -iname "*${name}*"
			first=0
		else
			set -- "$@" -o -iname "*${name}*"
		fi
	done
	set -- "$@" ")" -print ")" ")"

	find "$@" 2> /dev/null | while IFS= read -r _p; do
		[ -n "${_p}" ] && nmfh_path_matches_custom_rom "${_p}" && printf '%s\n' "${_p}"
	done | awk '{sub(/\r$/, ""); if (length($0) > 1) sub(/\/+$/, ""); a = $0; while (sub(/\/[^\/]+$/, "", a) && a != "") if (a in k) next; k[$0] = 1; print}'
}

nmfh_escape_mountinfo() {
	case "$1" in
		*\\* | *' '* | *'	'*)
			printf '%s\n' "$1" | sed -e 's/\\/\\134/g' -e 's/ /\\040/g' -e 's/	/\\011/g'
			;;
		*)
			printf '%s' "$1"
			;;
	esac
}

nmfh_mountinfo_has_mp() {
	_minfo_file=$1
	_mp_esc=$2
	[ -r "${_minfo_file}" ] || return 1
	grep -F " ${_mp_esc} " "${_minfo_file}" > /dev/null 2>&1 || return 1
	_NMFH_MP="${_mp_esc}" awk '$5 == ENVIRON["_NMFH_MP"] { found = 1; exit } END { exit !found }' "${_minfo_file}" 2> /dev/null
}

nmfh_resolve_nsenter() {
	if command -v nsenter > /dev/null 2>&1; then
		printf 'nsenter'
		return 0
	fi
	for _bb in "$(command -v busybox 2> /dev/null || true)" /data/adb/ksu/bin/busybox /data/adb/ap/bin/busybox; do
		[ -n "${_bb}" ] && [ -x "${_bb}" ] || continue
		if "${_bb}" --list 2> /dev/null | grep -qx 'nsenter'; then
			printf '%s nsenter' "${_bb}"
			return 0
		fi
	done
	return 1
}

nmfh_umount_mountpoint_all_ns() {
	_mp=$1
	_seen_ns=" "
	_any_ok=0
	_mp_esc=$(nmfh_escape_mountinfo "${_mp}")
	_nsenter_cmd=$(nmfh_resolve_nsenter || true)

	if [ -z "${_nsenter_cmd}" ]; then
		if umount "${_mp}" 2> /dev/null || umount -l "${_mp}" 2> /dev/null; then
			return 0
		fi
		return 1
	fi

	for _f in /proc/1/mountinfo /proc/[0-9]*/mountinfo; do
		nmfh_mountinfo_has_mp "$_f" "${_mp_esc}" || continue

		_pid=${_f#/proc/}
		_pid=${_pid%/mountinfo}
		[ -n "$_pid" ] || continue

		_ns=$(readlink "/proc/${_pid}/ns/mnt" 2> /dev/null || true)
		if [ -n "$_ns" ]; then
			case "$_seen_ns" in *" $_ns "*) continue ;; esac
			_seen_ns="${_seen_ns}${_ns} "
		fi

		if ${_nsenter_cmd} -t "$_pid" -m -- umount "$_mp" 2> /dev/null \
			|| ${_nsenter_cmd} -t "$_pid" -m -- umount -l "$_mp" 2> /dev/null; then
			_any_ok=1
		fi
	done
	[ "$_any_ok" -eq 1 ]
}

nmfh_convert_suspicious_mounts() {
	_minfo="/proc/self/mountinfo"
	[ -r /proc/1/mountinfo ] && _minfo="/proc/1/mountinfo"
	[ -r "$_minfo" ] || { nmfh_log "WARN: mountinfo not readable, skipping suspicious mount conversion"; return 0; }

	nmfh_reapply_converted_mounts

	_tmp="${PERSISTENT_DIR}/.suspicious_mounts.$$"
	_rules_cache=""
	_rules_loaded=0

	# index device roots, detect suspicious mounts, and emit candidates.
	awk '
	function unescape(s) {
		gsub(/\\040/, " ", s)
		gsub(/\\011/, "\t", s)
		gsub(/\\012/, "\n", s)
		gsub(/\\134/, "\\", s)
		return s
	}
	function should_skip(mp, fs) {
		if (mp == "/" || mp ~ /^\/(proc|sys|dev|linkerconfig|debug_ramdisk|apex|metadata)(\/|$)/ || mp ~ /^\/data\/adb(\/|$)/) return 1
		if (fs ~ /^(proc|sysfs|selinuxfs|devpts|devtmpfs|tmpfs|cgroup|cgroup2|binder|functionfs|tracefs|configfs|fusectl|bpf|pstore|securityfs|rpc_pipefs|debugfs|none)$/) return 1
		return 0
	}
	function detect_reason(mp, src, root, opts, sopts, fs,    exist, fsl) {
		exist = tolower(mp "\n" src "\n" root "\n" opts "\n" sopts)
		if (exist ~ /(\/adb\/|\/adb$)/) return "adb-path"
		if (exist ~ /magisk/) return "magisk"
		if (exist ~ /(^|[^a-z0-9])(kernelsu|ksud|ksu)([^a-z0-9]|$)/) return "ksu"
		if (exist ~ /(^|[^a-z0-9])(apatch|apd)([^a-z0-9]|$)/) return "apatch"
		if (exist ~ /zygisk/) return "zygisk"
		if (exist ~ /riru/) return "riru"
		fsl = tolower(fs)
		if (fsl ~ /(magisk|kernelsu|apatch|zygisk)/) return "fs:" fsl
		return ""
	} {
		sep = 0
		for (i = 1; i <= NF; i++) {
			if ($i == "-") { sep = i; break }
		}
		if (sep < 6) next
		dev = $3
		root = unescape($4)
		mp = unescape($5)
		opts = unescape($6)
		fs = unescape($(sep + 1))
		src = unescape($(sep + 2))
		sopts = unescape($(sep + 3))

		if (root == "/" && !(dev in dev_base)) dev_base[dev] = mp
		if (should_skip(mp, fs)) next
		reason = detect_reason(mp, src, root, opts, sopts, fs)
		if (reason == "") next

		if (fs == "overlay") {
			printf "LOG\tSKIP suspicious mount (overlay): %s [%s]\n", mp, reason
			next
		}
		if (mp in seen_mp) next
		seen_mp[mp] = 1

		n_cand++
		cand_mp[n_cand] = mp
		cand_dev[n_cand] = dev
		cand_root[n_cand] = root
		cand_src[n_cand] = src
		cand_reason[n_cand] = reason
	} END {
		for (k = 1; k <= n_cand; k++) {
			mp = cand_mp[k]
			dev = cand_dev[k]
			root = cand_root[k]
			reason = cand_reason[k]
			if (!(dev in dev_base)) {
				printf "LOG\tSKIP suspicious mount (no backing path): %s src=%s root=%s [%s]\n", mp, cand_src[k], root, reason
				continue
			}
			base = dev_base[dev]
			backing = (base == "/") ? root : (base root)
			gsub(/\/\/+/, "/", backing)
			if (length(backing) > 1) sub(/\/$/, "", backing)
			if (length(mp) > 1) sub(/\/$/, "", mp)
			if (backing == mp) {
				if (root == "/") {
					printf "LOG\tSKIP suspicious mount (device root): %s [%s]\n", mp, reason
					continue
				}
				printf "CAND\t%s\t__SELF__\t%s\n", mp, reason
			} else {
				printf "CAND\t%s\t%s\t%s\n", mp, backing, reason
			}
		}
	}
	' "$_minfo" > "$_tmp" 2>/dev/null

	while IFS=$(printf '\t') read -r _kind _a _b _c || [ -n "$_kind" ]; do
		case "$_kind" in
			LOG)
				nmfh_log "$_a"
				continue
				;;
			CAND) ;;
			*) continue ;;
		esac
		_mp=$_a
		_backing=$_b
		_reason=$_c
		[ -n "$_mp" ] || continue

		if [ "$_backing" != "__SELF__" ] && [ "$(nmfh_norm_vpath "$_backing")" = "$(nmfh_norm_vpath "$_mp")" ]; then
			nmfh_log "SKIP suspicious mount (self-loop): ${_mp} -> ${_backing} [${_reason}]"
			continue
		fi

		if [ "$_backing" != "__SELF__" ] && [ ! -e "$_backing" ]; then
			nmfh_log "SKIP suspicious mount (no backing path): ${_mp} root=${_backing} [${_reason}]"
			continue
		fi

		nmfh_log "suspicious mount: ${_mp} -> ${_backing} [${_reason}]"

		if [ "$_backing" = "__SELF__" ]; then
			if nmfh_umount_mountpoint_all_ns "$_mp"; then
				nmfh_log "ok (unmounted suspicious self-bind): ${_mp} [${_reason}]"
			else
				nmfh_log "FAILED unmount suspicious self-bind: ${_mp} [${_reason}]"
			fi
			continue
		fi

		if ! nmfh_umount_mountpoint_all_ns "$_mp"; then
			nmfh_log "FAILED umount suspicious mount: ${_mp} [${_reason}]"
			continue
		fi

		err=$("${NM_BIN}" rule add "$_mp" "$_backing" 2>&1)
		_rc=$?
		if [ $_rc -eq 0 ]; then
			nmfh_record_converted_mount "$_mp" "$_backing"
			nmfh_log "ok (converted mount): ${_mp} -> ${_backing} [${_reason}]"
		else
			if [ "$_rules_loaded" -eq 0 ]; then
				_rules_cache=$("${NM_BIN}" rule list 2>/dev/null || true)
				_rules_loaded=1
			fi
			if printf '%s\n' "$_rules_cache" | grep -Fxq -- "$_mp -> $_backing"; then
				nmfh_record_converted_mount "$_mp" "$_backing"
				nmfh_log "ok (converted mount, rule existed): ${_mp} -> ${_backing} [${_reason}]"
			else
				nmfh_log "FAILED add rule after umount: ${_mp} -> ${_backing} [${_reason}]${err:+ (${err})}"
			fi
		fi
	done < "$_tmp"

	rm -f "$_tmp"
	return 0
}

nmfh_get_boot_id() {
	boot_id=""
	[ -r /proc/sys/kernel/random/boot_id ] && boot_id=$(tr -d '\r\n' < /proc/sys/kernel/random/boot_id 2> /dev/null)
	[ -n "${boot_id}" ] && { printf '%s' "${boot_id}"; return 0; }

	boot_id=$(grep '^btime ' /proc/stat 2> /dev/null | cut -d' ' -f2 | tr -d '\r\n')
	[ -n "${boot_id}" ] && printf 'fallback-%s' "${boot_id}"
}

nmfh_norm_vpath() {
	path=$1
	while [ "${path}" != "/" ] && [ "${path%/}" != "${path}" ]; do
		path=${path%/}
	done
	printf '%s' "${path}"
}

# reset .converted_mounts after reboot (runs once per shell)
nmfh_sync_converted_mounts_boot() {
	[ "${NMFH_BOOT_SYNCED:-0}" = "1" ] && return 0
	NMFH_BOOT_SYNCED=1

	cur_boot=$(nmfh_get_boot_id)
	saved_boot=$(cat "${BOOT_ID_FILE}" 2> /dev/null | tr -d '\r\n')

	if [ -n "${cur_boot}" ]; then
		if [ "${saved_boot}" != "${cur_boot}" ]; then
			mkdir -p "${PERSISTENT_DIR}" 2> /dev/null
			printf '%s\n' "${cur_boot}" > "${BOOT_ID_FILE}" 2> /dev/null
			: > "${CONVERTED_MOUNTS_FILE}" 2> /dev/null
		fi
	elif [ "${NMFH_MANUAL_RUN}" != "1" ]; then
		: > "${CONVERTED_MOUNTS_FILE}" 2> /dev/null
	fi
	return 0
}

# track converted mounts separately so manual re-apply doesn't drop them
# format: <vpath><TAB><rpath>
nmfh_record_converted_mount() {
	vpath=$(nmfh_norm_vpath "$1")
	rpath=$2
	[ -n "${vpath}" ] && [ -n "${rpath}" ] || return 1

	mkdir -p "${PERSISTENT_DIR}" 2> /dev/null
	nmfh_sync_converted_mounts_boot
	nmfh_unrecord_converted_mount "${vpath}"
	printf '%s\t%s\n' "${vpath}" "${rpath}" >> "${CONVERTED_MOUNTS_FILE}" 2> /dev/null
}

nmfh_unrecord_converted_mount() {
	[ -s "${CONVERTED_MOUNTS_FILE}" ] || return 0
	u_vpath=$(nmfh_norm_vpath "$1")
	[ -n "${u_vpath}" ] || return 1

	tmp_file="${CONVERTED_MOUNTS_FILE}.tmp.$$"
	NMFH_TV="${u_vpath}" awk -F '\t' 'NF >= 2 && $1 != ENVIRON["NMFH_TV"]' "${CONVERTED_MOUNTS_FILE}" > "${tmp_file}" 2> /dev/null \
		&& mv -f "${tmp_file}" "${CONVERTED_MOUNTS_FILE}" || rm -f "${tmp_file}"
}

nmfh_is_mounted_in_pid1() {
	minfo="/proc/self/mountinfo"
	[ -r /proc/1/mountinfo ] && minfo="/proc/1/mountinfo"
	mp_esc=$(nmfh_escape_mountinfo "$1")
	nmfh_mountinfo_has_mp "${minfo}" "${mp_esc}"
}

nmfh_mount_bind_global() {
	src=$1
	dst=$2
	[ -e "${src}" ] && [ -e "${dst}" ] || return 1

	nsenter_cmd=$(nmfh_resolve_nsenter || true)
	if [ -n "${nsenter_cmd}" ]; then
		${nsenter_cmd} -t 1 -m -- mount -o bind "${src}" "${dst}" 2> /dev/null \
			|| ${nsenter_cmd} -t 1 -m -- mount --bind "${src}" "${dst}" 2> /dev/null
	else
		mount -o bind "${src}" "${dst}" 2> /dev/null \
			|| mount --bind "${src}" "${dst}" 2> /dev/null
	fi
}

# re-ensure converted mounts from this boot stay active on manual apply
nmfh_reapply_converted_mounts() {
	[ -f "${CONVERTED_MOUNTS_FILE}" ] || return 0
	nmfh_sync_converted_mounts_boot
	[ -s "${CONVERTED_MOUNTS_FILE}" ] || return 0

	tab=$(printf '\t')
	tmp_file="${CONVERTED_MOUNTS_FILE}.tmp.$$"
	rules_cache=""
	rules_loaded=0
	: > "${tmp_file}" 2> /dev/null

	while IFS="${tab}" read -r mp backing || [ -n "${mp}" ]; do
		[ -n "${mp}" ] && [ -n "${backing}" ] || continue

		mp_norm=$(nmfh_norm_vpath "${mp}")
		backing_norm=$(nmfh_norm_vpath "${backing}")
		case "${mp_norm}" in
			/ | /proc | /proc/* | /sys | /sys/* | /dev | /dev/* | /linkerconfig | /linkerconfig/* | /debug_ramdisk | /debug_ramdisk/* | /apex | /apex/* | /metadata | /metadata/* | /data/adb | /data/adb/*)
				"${NM_BIN}" rule del "${mp_norm}" 2> /dev/null || true
				[ "${mp}" != "${mp_norm}" ] && "${NM_BIN}" rule del "${mp}" 2> /dev/null || true
				nmfh_log "SKIP converted mount (protected path): ${mp} -> ${backing}"
				continue
				;;
		esac
		if [ "${backing_norm}" = "${mp_norm}" ]; then
			"${NM_BIN}" rule del "${mp_norm}" 2> /dev/null || true
			[ "${mp}" != "${mp_norm}" ] && "${NM_BIN}" rule del "${mp}" 2> /dev/null || true
			nmfh_log "SKIP converted mount (self-loop): ${mp} -> ${backing}"
			continue
		fi

		if [ ! -e "${backing}" ]; then
			nmfh_log "SKIP converted mount (backing missing): ${mp} -> ${backing}"
			continue
		fi

		if ! err=$("${NM_BIN}" rule add "${mp}" "${backing}" 2>&1); then
			if [ "${rules_loaded}" -eq 0 ]; then
				rules_cache=$("${NM_BIN}" rule list 2> /dev/null || true)
				rules_loaded=1
			fi
			if ! printf '%s\n' "${rules_cache}" | grep -Fxq -- "${mp} -> ${backing}"; then
				nmfh_log "FAILED restore converted mount: ${mp} -> ${backing}${err:+ (${err})}"
			fi
		fi
		printf '%s\t%s\n' "${mp}" "${backing}" >> "${tmp_file}" 2> /dev/null
	done < "${CONVERTED_MOUNTS_FILE}"

	mv -f "${tmp_file}" "${CONVERTED_MOUNTS_FILE}" 2> /dev/null || rm -f "${tmp_file}"
	return 0
}

# delete NoMount rule and re-bind <backing> onto <mp>
nmfh_restore_bind_mount() {
	mp=$1
	backing=$2
	"${NM_BIN}" rule del "${mp}" 2> /dev/null || true

	if nmfh_is_mounted_in_pid1 "${mp}"; then
		nmfh_log "ok (reverted converted mount, already mounted): ${mp}"
	elif [ ! -e "${backing}" ] || [ ! -e "${mp}" ]; then
		nmfh_log "WARN: removed converted mount rule but skipped re-bind (path missing): ${mp} <- ${backing}"
	elif nmfh_mount_bind_global "${backing}" "${mp}"; then
		nmfh_log "ok (reverted converted mount): ${mp} <- ${backing}"
	else
		nmfh_log "WARN: removed converted mount rule but failed re-bind: ${mp} <- ${backing}"
		return 1
	fi
	return 0
}

# revert a single converted mount from .converted_mounts (used by WebUI per-rule delete)
nmfh_revert_converted_mount() {
	vpath=$(nmfh_norm_vpath "$1")
	[ -n "${vpath}" ] || return 1
	[ -f "${CONVERTED_MOUNTS_FILE}" ] || return 1
	nmfh_sync_converted_mounts_boot
	[ -s "${CONVERTED_MOUNTS_FILE}" ] || return 1

	if ! nmfh_resolve_nm_bin; then
		nmfh_log "WARN: NoMount binary not available, cannot revert ${vpath}"
		return 1
	fi

	rpath=$(NMFH_TV="${vpath}" awk -F '\t' 'NF >= 2 && $1 == ENVIRON["NMFH_TV"] { print $2; exit }' "${CONVERTED_MOUNTS_FILE}" 2> /dev/null)
	[ -n "${rpath}" ] || return 1

	nmfh_restore_bind_mount "${vpath}" "${rpath}" || return 1
	nmfh_unrecord_converted_mount "${vpath}"
	return 0
}

# revert all converted mounts back to bind mounts
nmfh_revert_converted_mounts() {
	[ -f "${CONVERTED_MOUNTS_FILE}" ] || return 0
	nmfh_sync_converted_mounts_boot
	[ -s "${CONVERTED_MOUNTS_FILE}" ] || return 0

	if ! nmfh_resolve_nm_bin; then
		nmfh_log "WARN: NoMount binary not available, skipped converted mount revert"
		return 1
	fi

	reverted=0
	failed=0
	tab=$(printf '\t')
	tmp_file="${CONVERTED_MOUNTS_FILE}.tmp.$$"
	sorted_file="${CONVERTED_MOUNTS_FILE}.sort.$$"
	src_file="${CONVERTED_MOUNTS_FILE}"
	if LC_ALL=C sort "${CONVERTED_MOUNTS_FILE}" > "${sorted_file}" 2> /dev/null && [ -s "${sorted_file}" ]; then
		src_file="${sorted_file}"
	fi
	: > "${tmp_file}" 2> /dev/null
	while IFS="${tab}" read -r vpath rpath || [ -n "${vpath}" ]; do
		[ -n "${vpath}" ] && [ -n "${rpath}" ] || continue
		if nmfh_restore_bind_mount "${vpath}" "${rpath}"; then
			reverted=$((reverted + 1))
		else
			printf '%s\t%s\n' "${vpath}" "${rpath}" >> "${tmp_file}" 2> /dev/null
			failed=$((failed + 1))
		fi
	done < "${src_file}"
	rm -f "${sorted_file}"

	mv -f "${tmp_file}" "${CONVERTED_MOUNTS_FILE}" 2> /dev/null || rm -f "${tmp_file}"
	if [ "${reverted}" -gt 0 ]; then
		nmfh_log "Reverted ${reverted} converted mount(s)"
	fi
	[ "${failed}" -eq 0 ]
}


# subtract "<lo> <hi>" exclusion intervals from [blo, bhi]
nmfh_subtract_intervals() {
	_blo=$1
	_bhi=$2
	_excls=$3
	if [ -z "${_excls}" ]; then
		if [ "${_blo}" = "${_bhi}" ]; then
			printf 'uid %s -\n' "${_blo}"
		else
			printf 'range %s-%s -\n' "${_blo}" "${_bhi}"
		fi
		return 0
	fi
	printf '%s' "${_excls}" | sort -n -k1,1 -k2,2 | awk -v blo="${_blo}" -v bhi="${_bhi}" '
		BEGIN { blo += 0; bhi += 0 }
		NF == 2 {
			a = $1 + 0; b = $2 + 0
			if (b < blo || a > bhi) next
			if (a < blo) a = blo
			if (b > bhi) b = bhi
			if (m == 0 || a > mhi[m] + 1) { m++; mlo[m] = a; mhi[m] = b }
			else if (b > mhi[m]) mhi[m] = b
		}
		END {
			cur = blo
			for (i = 1; i <= m; i++) {
				if (mlo[i] > cur) { k++; ilo[k] = cur; ihi[k] = mlo[i] - 1 }
				cur = mhi[i] + 1
			}
			if (cur <= bhi) { k++; ilo[k] = cur; ihi[k] = bhi }
			for (i = 1; i <= k; i++) {
				if (i + 1 <= k) { printf "range %.0f-%.0f %.0f-%.0f\n", ilo[i], ihi[i + 1], ihi[i] + 1, ilo[i + 1] - 1; i++ }
				else if (ilo[i] == ihi[i]) printf "uid %.0f -\n", ilo[i]
				else printf "range %.0f-%.0f -\n", ilo[i], ihi[i]
			}
		}
	'
}

# Parse and apply one line from custom_whiteout.txt
# Format: <vpath> [pkg | uid | start-end | all] [!excl_pkg | !excl_uid | !start-end]
# paths with spaces can be wrapped in "..." or '...'
nmfh_apply_whiteout_line() {
	line=$(printf '%s' "$1" | tr -d '\r')
	trimmed=$(printf '%s' "${line}" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')
	case "${trimmed}" in
		'' | \#*) return 0 ;;
	esac

	vpath=""
	rest=""
	case "${trimmed}" in
		\"*)
			_after=${trimmed#\"}
			case "${_after}" in
				*\"*)
					vpath=${_after%%\"*}
					rest=${_after#*\"}
					;;
				*)
					nmfh_log "SKIP custom whiteout unclosed quote: ${trimmed}"
					return 0
					;;
			esac
			;;
		\'*)
			_after=${trimmed#\'}
			case "${_after}" in
				*\'*)
					vpath=${_after%%\'*}
					rest=${_after#*\'}
					;;
				*)
					nmfh_log "SKIP custom whiteout unclosed quote: ${trimmed}"
					return 0
					;;
			esac
			;;
		*)
			_nocom=$(printf '%s' "${trimmed}" | sed 's/[[:space:]]#.*$//; s/[[:space:]]*$//')
			vpath=$(printf '%s' "${_nocom}" | awk '{ print $1 }')
			rest=$(printf '%s' "${_nocom}" | sed 's/^[^[:space:]]*//')
			;;
	esac

	rest=$(printf '%s' "${rest}" | sed 's/^[[:space:]]*//; s/^#.*$//; s/[[:space:]]#.*$//; s/[[:space:]]*$//')

	case "${vpath}" in
		/sdcard) vpath="/storage/emulated/0" ;;
		/sdcard/*) vpath="/storage/emulated/0${vpath#/sdcard}" ;;
	esac
	while [ "${#vpath}" -gt 1 ] && [ "${vpath%/}" != "${vpath}" ]; do
		vpath=${vpath%/}
	done

	case "${vpath}" in
		/)
			nmfh_log "SKIP custom whiteout refused root path: /"
			return 0
			;;
		/*) ;;
		*)
			nmfh_log "SKIP custom whiteout invalid path: ${vpath}"
			return 0
			;;
	esac

	uid_spec=""
	excl_spec=""
	if [ -n "${rest}" ]; then
		case "$-" in
			*f*) _had_noglob=1 ;;
			*) _had_noglob=0; set -f ;;
		esac
		# shellcheck disable=SC2086
		set -- ${rest}
		[ "${_had_noglob}" = "0" ] && set +f
		for arg in "$@"; do
			case "${arg}" in
				!*) excl_spec=${arg#!} ;;
				*) [ -z "${uid_spec}" ] && uid_spec=${arg} ;;
			esac
		done
	fi

	uid_targets=""
	if [ -z "${uid_spec}" ]; then
		nmfh_load_active_users
		_sd_user=""
		case "${vpath}" in
			/storage/emulated/[0-9]*)
				_sd_rem=${vpath#/storage/emulated/}
				_sd_cand=${_sd_rem%%/*}
				case "${_sd_cand}" in
					'' | *[!0-9]*) ;;
					*) _sd_user="${_sd_cand}" ;;
				esac
				;;
		esac
		if [ -n "${_sd_user}" ]; then
			_ulo=$((_sd_user * 100000 + 10000))
			_uhi=$((_sd_user * 100000 + 19999))
			uid_targets="${_ulo}-${_uhi}"
		else
			for _u in ${NMFH_ACTIVE_USERS}; do
				_ulo=$((_u * 100000 + 10000))
				_uhi=$((_u * 100000 + 19999))
				uid_targets="${uid_targets}${uid_targets:+ }${_ulo}-${_uhi}"
			done
		fi
	elif nmfh_is_pkg_name "${uid_spec}"; then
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

	excl_intervals=""
	excl_count=0
	if [ -n "${excl_spec}" ]; then
		if nmfh_is_pkg_name "${excl_spec}"; then
			nmfh_load_pkg_cache
			resolved_excl=$(nmfh_resolve_pkg_uids "${excl_spec}")
			if [ -z "${resolved_excl}" ]; then
				nmfh_log "WARN custom whiteout ${vpath}: excluded package not found (${excl_spec}), applying without exclusion"
			else
				for _exu in ${resolved_excl}; do
					excl_intervals="${excl_intervals}${_exu} ${_exu}${NMFH_NL}"
					excl_count=$((excl_count + 1))
				done
			fi
		else
			case "${excl_spec}" in
				*-*)
					if ! nmfh_parse_uid_range "${excl_spec}"; then
						nmfh_log "SKIP custom whiteout ${vpath}: invalid excluded range (${excl_spec})"
						return 0
					fi
					excl_intervals="${NMFH_RANGE_LO} ${NMFH_RANGE_HI}${NMFH_NL}"
					excl_count=1
					;;
				*[!0-9]* | '')
					nmfh_log "SKIP custom whiteout ${vpath}: invalid excluded UID (${excl_spec})"
					return 0
					;;
				*)
					excl_intervals="${excl_spec} ${excl_spec}${NMFH_NL}"
					excl_count=1
					;;
			esac
		fi
	fi

	case "$-" in
		*f*) _had_noglob=1 ;;
		*) _had_noglob=0; set -f ;;
	esac

	for target in ${uid_targets}; do
		_specs=""
		case "${target}" in
			all)
				if [ "${excl_count}" -eq 0 ]; then
					_specs="range all -"
				elif [ "${excl_count}" -eq 1 ]; then
					_ex_pair=$(printf '%s' "${excl_intervals}" | tr '\n' ' ')
					_ex_lo=${_ex_pair%% *}
					_ex_hi=${_ex_pair#* }
					_ex_hi=${_ex_hi%% *}
					_specs="range all ${_ex_lo}-${_ex_hi}"
				else
					_specs=$(nmfh_subtract_intervals 0 2147483647 "${excl_intervals}")
				fi
				;;
			*-*)
				if ! nmfh_parse_uid_range "${target}"; then
					nmfh_log "SKIP custom whiteout ${vpath}: invalid UID range (${target})"
					continue
				fi
				_specs=$(nmfh_subtract_intervals "${NMFH_RANGE_LO}" "${NMFH_RANGE_HI}" "${excl_intervals}")
				;;
			*[!0-9]* | '')
				nmfh_log "SKIP custom whiteout ${vpath}: invalid target (${target})"
				continue
				;;
			*)
				_specs=$(nmfh_subtract_intervals "${target}" "${target}" "${excl_intervals}")
				;;
		esac

		[ -n "${_specs}" ] || continue
		printf '%s\n' "${_specs}" | while IFS=' ' read -r rec_mode rec_uid rec_excl; do
			[ -n "${rec_mode}" ] || continue
			_eff_excl=""
			[ "${rec_excl}" != "-" ] && _eff_excl="${rec_excl}"
			set --
			if [ "${rec_mode}" = "range" ]; then
				set -- "$@" --uid-range "${rec_uid}"
				[ -n "${_eff_excl}" ] && set -- "$@" --uid-excluded "${_eff_excl}"
			else
				set -- "$@" --uid "${rec_uid}"
				rec_excl="-"
			fi

			err=$("${NM_BIN}" rule add --whiteout "${vpath}" "$@" 2>&1)
			if [ $? -eq 0 ]; then
				nmfh_record_rule "${rec_mode}" "${rec_uid}" "${rec_excl}" "${vpath}"
				nmfh_log "custom whiteout ${vpath} [${rec_uid}${_eff_excl:+ !${_eff_excl}}]"
			else
				nmfh_log "FAILED custom whiteout ${vpath} [${rec_uid}]${err:+ (${err})}"
			fi
		done
	done

	[ "${_had_noglob}" = "0" ] && set +f
}

nmfh_count_applied_rules() {
	count=0
	if [ -f "${APPLIED_RULES_FILE}" ]; then
		applied_count=$(grep -c '[^[:space:]]' "${APPLIED_RULES_FILE}" 2> /dev/null | tr -d ' ')
		count=$((count + ${applied_count:-0}))
	fi
	if [ -s "${CONVERTED_MOUNTS_FILE}" ]; then
		cur_boot=$(nmfh_get_boot_id)
		saved_boot=$(cat "${BOOT_ID_FILE}" 2> /dev/null | tr -d '\r\n')
		if [ -z "${cur_boot}" ] || [ "${saved_boot}" = "${cur_boot}" ]; then
			conv_count=$(grep -c '[^[:space:]]' "${CONVERTED_MOUNTS_FILE}" 2> /dev/null | tr -d ' ')
			count=$((count + ${conv_count:-0}))
		fi
	fi
	printf '%s' "${count}"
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
