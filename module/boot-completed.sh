#!/system/bin/sh

MODDIR=${0%/*}

[ -e "${MODDIR}/utils.sh" ] && . "${MODDIR}/utils.sh"
nmfh_ensure_config
[ -e "${PERSISTENT_DIR}/config.sh" ] && . "${PERSISTENT_DIR}/config.sh"

if [ "${NMFH_MANUAL_RUN}" = "1" ]; then
	nmfh_log "Rule apply started manually"
else
  nmfh_log "boot-completed.sh started"
fi

lock_wait=30
[ "${NMFH_MANUAL_RUN}" = "1" ] && lock_wait=15
if ! nmfh_acquire_lock "${lock_wait}"; then
	nmfh_log "ERROR: Another NMFH apply/cleanup is already running"
	[ "${NMFH_MANUAL_RUN}" = "1" ] && exit 1
	exit 0
fi
trap 'nmfh_release_lock' EXIT INT TERM

# wait for NoMount (waits longer at boot)
nm_wait=20
[ "${NMFH_MANUAL_RUN}" = "1" ] && nm_wait=3
if ! nmfh_wait_nomount "${nm_wait}"; then
	nmfh_log "ERROR: NoMount not available or unsupported version"
	nmfh_update_description
	[ "${NMFH_MANUAL_RUN}" = "1" ] && exit 1
	exit 0
fi

# clean up rules previously applied by NMFH before re-applying
nmfh_cleanup_applied_rules
rm -rf "${PERSISTENT_DIR}/fake_files"
mkdir -p "${PERSISTENT_DIR}/fake_files"

# Hide suspicious root-related bind mounts by converting them to NoMount rules
if [ "${config_hide_suspicious_mounts}" = "1" ]; then
	nmfh_log "Scanning for suspicious mounts..."
	nmfh_convert_suspicious_mounts
else
	nmfh_revert_converted_mounts
fi

# Preload package->UID cache once if any scope uses package names
need_pkg_cache=0
case "${config_scope_uids}" in
	*.*) need_pkg_cache=1 ;;
esac
if [ "${need_pkg_cache}" = "0" ] && [ -f "${PERSISTENT_DIR}/custom_whiteout.txt" ]; then
	if grep -qE '^[^#]*[[:space:]](!)?[a-zA-Z][a-zA-Z0-9_]*\.[a-zA-Z0-9_.]+' "${PERSISTENT_DIR}/custom_whiteout.txt" 2> /dev/null; then
		need_pkg_cache=1
	fi
fi
[ "${need_pkg_cache}" = "1" ] && nmfh_load_pkg_cache

# build list of existing system partitions (reuseable)
PART_ROOTS=""
for p in /system /system_ext /vendor /product /odm; do
	[ -d "${p}" ] && PART_ROOTS="${PART_ROOTS} ${p}"
done

# pre-warm scope cache in parent shell so pipe subshells inherit it without re-running sort/awk
if [ "${config_hide_addon_d}" = "1" ] \
	|| [ "${config_hide_custom_rom_paths}" = "1" ] \
	|| [ "${config_hide_custom_rom_paths_2}" = "1" ] \
	|| [ "${config_spoof_libstagefright}" = "1" ] \
	|| [ "${config_hide_lineage_strings}" = "1" ] \
	|| [ "${config_hide_lineage_rc}" = "1" ] \
	|| [ "${config_hide_custom_recovery}" = "1" ] \
	|| [ "${config_paths_hiding__non_standard_sdcard}" = "1" ] \
	|| [ "${config_paths_hiding__non_standard_sdcard_android}" = "1" ] \
	|| [ "${config_paths_hiding__data_local_tmp}" = "1" ]; then
	nmfh_ensure_scope_cache "${config_blacklist_mode:-1}" "${config_scope_uids}"
fi

### Custom ROM hiding

# Hide /system/addon.d Path
if [ "${config_hide_addon_d}" = "1" ] && [ -e "/system/addon.d" ]; then
  nmfh_log "Hiding /system/addon.d..."
	nmfh_apply_custom_rom_rule whiteout "/system/addon.d"
fi

# Hide custom ROM paths
if [ "${config_hide_custom_rom_paths}" = "1" ]; then
	nmfh_log "Hiding custom ROM paths..."
  nmfh_find_custom_rom "" ${PART_ROOTS} | while IFS= read -r path; do
		[ -n "${path}" ] && nmfh_apply_custom_rom_rule whiteout "${path}"
	done

	nmfh_find_custom_rom "-maxdepth 1" /data | while IFS= read -r path; do
		[ -n "${path}" ] && nmfh_apply_custom_rom_rule whiteout "${path}"
	done
fi

# Hide Custom ROM Paths (Extreme)
if [ "${config_hide_custom_rom_paths_2}" = "1" ]; then
	nmfh_log "Hiding custom ROM paths (extras)..."
	nmfh_find_custom_rom "" /data/misc /data/dalvik-cache /data/resource-cache | while IFS= read -r path; do
		[ -n "${path}" ] && nmfh_apply_custom_rom_rule whiteout "${path}"
	done
fi

# Spoof /system/lib64/libstagefright.so
# donno any other way to spoof this, maybe i'll drop this soon :b
if [ "${config_spoof_libstagefright}" = "1" ] && [ -f "/system/lib64/libstagefright.so" ]; then
  nmfh_log "Spoofing /system/lib64/libstagefright.so..."
	fake_file=$(nmfh_make_fake_file "/system/lib64/libstagefright.so")
	nmfh_apply_custom_rom_rule redirect "/system/lib64/libstagefright.so" "${fake_file}"
fi

# Hide LineageOS strings (sepolicy.cil, file_contexts, Updater.xml)
if [ "${config_hide_lineage_strings}" = "1" ]; then
	nmfh_log "Hiding LineageOS strings..."
  find ${PART_ROOTS} -type f \( -iname "*sepolicy.cil" -o -iname "*file_contexts" \) 2> /dev/null | while IFS= read -r path; do
		[ -f "${path}" ] && [ ! -L "${path}" ] || continue
		if [ "${config_hide_custom_rom_paths}" = "1" ] && nmfh_path_matches_custom_rom "${path}"; then
			continue
		fi
		if grep -iq "lineage" "${path}" 2> /dev/null; then
			fake_file=$(nmfh_make_sanitized_file "${path}")
			nmfh_apply_custom_rom_rule redirect "${path}" "${fake_file}"
		fi
	done

	for updater_xml in \
		"/system/etc/permissions/Updater.xml" \
		"/system_ext/etc/permissions/Updater.xml" \
		"/product/etc/permissions/Updater.xml"
	do
		if [ -f "${updater_xml}" ] && [ ! -L "${updater_xml}" ]; then
			if [ "${config_hide_custom_rom_paths}" = "1" ] && nmfh_path_matches_custom_rom "${updater_xml}"; then
				continue
			fi
			if grep -iq "lineage" "${updater_xml}" 2> /dev/null; then
				fake_file=$(nmfh_make_sanitized_file "${updater_xml}")
				nmfh_apply_custom_rom_rule redirect "${updater_xml}" "${fake_file}"
			fi
		fi
	done
fi

if [ "${config_hide_lineage_rc}" = "1" ]; then
	nmfh_log "Hiding LineageOS *.rc strings..."
	{
		find / -maxdepth 1 -type f -iname "*.rc" 2> /dev/null
		find ${PART_ROOTS} -type f -iname "*.rc" 2> /dev/null
	} | while IFS= read -r path; do
		case "${path}" in
			//*) path="/${path#//}" ;;
		esac
		[ -f "${path}" ] && [ ! -L "${path}" ] || continue
		if [ "${config_hide_custom_rom_paths}" = "1" ] && nmfh_path_matches_custom_rom "${path}"; then
			continue
		fi
		if grep -iq "lineage" "${path}" 2> /dev/null; then
			fake_file=$(nmfh_make_sanitized_file "${path}")
			nmfh_apply_custom_rom_rule redirect "${path}" "${fake_file}"
		fi
	done
fi

# Remove custom ROM props
if [ "${config_rom_props}" = "1" ]; then
	if command -v resetprop > /dev/null 2>&1; then
		nmfh_log "Removing custom ROM props..."
		resetprop 2> /dev/null | grep -iE "^\[[^]]*(${CUSTOM_ROM_NAMES})[^]]*\]|^\[ro\.(${CUSTOM_ROM_PROP_PREFIXES})\.|^\[ro\.modversion\]" | sed -n 's/^\[\([^]]*\)\].*/\1/p' | while IFS= read -r prop; do
			[ -n "${prop}" ] || continue
			if resetprop -d "${prop}" 2> /dev/null; then
				nmfh_log "deleted ${prop}"
			fi
		done
	else
		nmfh_log "WARN: resetprop not found, skipped custom ROM props"
	fi
fi

# Remove PIF props
if [ "${config_pif_props}" = "1" ]; then
	if command -v resetprop > /dev/null 2>&1; then
		nmfh_log "Removing PIF props..."
		resetprop 2> /dev/null | grep -iE "^\[[^]]*(pihook|pixelprops|spoof)[^]]*\]" | sed -n 's/^\[\([^]]*\)\].*/\1/p' | while IFS= read -r prop; do
			[ -n "${prop}" ] || continue
			if resetprop -d -p "${prop}" 2> /dev/null || resetprop -d "${prop}" 2> /dev/null; then
				nmfh_log "deleted ${prop}"
			fi
		done
	else
		nmfh_log "WARN: resetprop not found, skipped PIF props"
	fi
fi

### Storage & Paths hiding

# avoid useless wait (saves 1min in 10y ahhhh moment)
need_sdcard=0
if [ "${config_hide_custom_recovery}" = "1" ] \
	|| [ "${config_paths_hiding__non_standard_sdcard}" = "1" ] \
	|| [ "${config_paths_hiding__non_standard_sdcard_android}" = "1" ]; then
	need_sdcard=1
elif [ -f "${PERSISTENT_DIR}/custom_whiteout.txt" ] \
	&& grep -qE '^[^#]*(/storage/emulated/0|/sdcard)' "${PERSISTENT_DIR}/custom_whiteout.txt" 2> /dev/null; then
	need_sdcard=1
fi

# Wait until /storage/emulated/0/Android accessible, up to 60s
# only 3s for manual triggering (webui)
if [ "${need_sdcard}" = "1" ]; then
	sdcard_wait=60
	[ "${NMFH_MANUAL_RUN}" = "1" ] && sdcard_wait=3
	wait_sec=0
	while [ ! -e "/storage/emulated/0/Android" ] && [ "${wait_sec}" -lt "${sdcard_wait}" ]; do
		sleep 1
		wait_sec=$((wait_sec + 1))
	done
	if [ ! -e "/storage/emulated/0/Android" ]; then
		nmfh_log "WARN: /storage/emulated/0/Android not accessible yet"
	fi
fi

# Hide Custom Recovery
# i can only think of those custom rec, feel free to PR if you want to add
# more thingy :p
if [ "${config_hide_custom_recovery}" = "1" ]; then
	nmfh_log "Hiding custom recovery..."
	recovery_paths="/data/recovery /vendor/bin/install-recovery.sh /system/bin/install-recovery.sh"
	if [ "${config_paths_hiding__non_standard_sdcard}" != "1" ]; then
		recovery_paths="/storage/emulated/0/Fox /storage/emulated/0/TWRP /storage/emulated/0/PitchBlack ${recovery_paths}"
	fi
	for path in ${recovery_paths}; do
		if [ -e "${path}" ] || [ -L "${path}" ]; then
			nmfh_apply_paths_hiding_rule "${path}"
		fi
	done
fi

# Non-standard /storage/emulated/0
if [ "${config_paths_hiding__non_standard_sdcard}" = "1" ]; then
	nmfh_log "Hiding non-standard /sdcard..."
	standard_paths="Alarms Android Audiobooks DCIM Documents Download Movies Music Notifications Pictures Podcasts Recordings Ringtones MIUI"

	for entry in /storage/emulated/0/*; do
    [ -e "${entry}" ] || [ -L "${entry}" ] || continue
		base=${entry##*/}
		pass=0
		for std in ${standard_paths}; do
			if [ "${base}" = "${std}" ]; then
				pass=1
				break
			fi
		done
		[ "${pass}" = "1" ] && continue
		nmfh_apply_paths_hiding_rule "${entry}"
	done
fi

# Non-standard /storage/emulated/0/Android
if [ "${config_paths_hiding__non_standard_sdcard_android}" = "1" ]; then
	nmfh_log "Hiding non-standard /sdcard/Android..."
	for entry in /storage/emulated/0/Android/*; do
    [ -e "${entry}" ] || [ -L "${entry}" ] || continue
		base=${entry##*/}
		case "${base}" in
			data | media | obb) continue ;;
		esac
		nmfh_apply_paths_hiding_rule "${entry}"
	done
fi

# /data/local/tmp
if [ "${config_paths_hiding__data_local_tmp}" = "1" ]; then
	nmfh_log "Hiding /data/local/tmp..."
	for entry in /data/local/tmp/* /data/local/tmp/.*; do
		[ -e "${entry}" ] || [ -L "${entry}" ] || continue
		base=${entry##*/}
		case "${base}" in
			. | ..) continue ;;
		esac
		nmfh_apply_paths_hiding_rule "${entry}"
	done
fi

# Load custom_whiteout.txt
if [ -f "${PERSISTENT_DIR}/custom_whiteout.txt" ]; then
	while IFS= read -r line || [ -n "${line}" ]; do
		nmfh_apply_whiteout_line "${line}"
	done < "${PERSISTENT_DIR}/custom_whiteout.txt"
fi

nmfh_update_description
nmfh_log "ok ($(nmfh_count_applied_rules) rules)"
