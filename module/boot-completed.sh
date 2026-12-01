#!/system/bin/sh

MODDIR=${0%/*}

[ -e "${MODDIR}/utils.sh" ] && . "${MODDIR}/utils.sh"
nmfh_ensure_config
[ -e "${PERSISTENT_DIR}/config.sh" ] && . "${PERSISTENT_DIR}/config.sh"

nmfh_log "boot-completed.sh started"

# Wait for NoMount
if ! nmfh_wait_nomount 20; then
	nmfh_log "NoMount not available"
	nmfh_update_description
	exit 0
fi

# Preload package->UID cache once if any scope uses package names
case "${config_paths_hiding_uids}${config_custom_rom_uids}" in
	*.*) nmfh_load_pkg_cache ;;
esac

### Custom ROM hiding

# Hide /system/addon.d Path
if [ "${config_hide_addon_d}" = "1" ] && [ -e "/system/addon.d" ]; then
	nmfh_apply_custom_rom_rule whiteout "/system/addon.d"
fi

# Hide custom ROM paths
if [ "${config_hide_custom_rom_paths}" = "1" ]; then
	nmfh_log "--- Hide Custom ROM Paths ---"
	nmfh_find_custom_rom "" /system /system_ext /vendor /product | while IFS= read -r path; do
		[ -n "${path}" ] && nmfh_apply_custom_rom_rule whiteout "${path}"
	done

	nmfh_find_custom_rom "-maxdepth 1" /data | while IFS= read -r path; do
		[ -n "${path}" ] && nmfh_apply_custom_rom_rule whiteout "${path}"
	done
fi

# Hide Custom ROM Paths (Extreme)
if [ "${config_hide_custom_rom_paths_2}" = "1" ]; then
	nmfh_log "--- Hide Custom ROM Paths (Extreme) ---"
	nmfh_find_custom_rom "" /data/misc /data/dalvik-cache /data/resource-cache | while IFS= read -r path; do
		[ -n "${path}" ] && nmfh_apply_custom_rom_rule whiteout "${path}"
	done
fi

# Spoof /system/lib64/libstagefright.so
if [ "${config_spoof_libstagefright}" = "1" ] && [ -f "/system/lib64/libstagefright.so" ]; then
	fake_file=$(nmfh_make_fake_file "/system/lib64/libstagefright.so")
	nmfh_apply_custom_rom_rule redirect "/system/lib64/libstagefright.so" "${fake_file}"
fi

# Hide LineageOS strings (sepolicy.cil, file_contexts, Updater.xml)
if [ "${config_hide_lineage_strings}" = "1" ]; then
	nmfh_log "Hiding LineageOS strings..."
	find /system /system_ext /vendor /product \( -iname "*sepolicy.cil" -o -iname "*file_contexts" \) 2> /dev/null | while IFS= read -r path; do
		[ -f "${path}" ] || continue
		if grep -iq "lineage" "${path}" 2> /dev/null; then
			fake_file=$(nmfh_make_sanitized_file "${path}")
			nmfh_apply_custom_rom_rule redirect "${path}" "${fake_file}"
		fi
	done

	updater_xml="/system_ext/etc/permissions/Updater.xml"
	if [ -f "${updater_xml}" ]; then
		fake_file=$(nmfh_make_sanitized_file "${updater_xml}")
		nmfh_apply_custom_rom_rule redirect "${updater_xml}" "${fake_file}"
	fi
fi

# Hide LineageOS strings in *.rc files
if [ "${config_hide_lineage_rc}" = "1" ]; then
	nmfh_log "Hiding LineageOS *.rc strings..."
	find /system /system_ext /vendor /product -iname "*.rc" 2> /dev/null | while IFS= read -r path; do
		[ -f "${path}" ] || continue
		if grep -iq "lineage" "${path}" 2> /dev/null; then
			fake_file=$(nmfh_make_sanitized_file "${path}")
			nmfh_apply_custom_rom_rule redirect "${path}" "${fake_file}"
		fi
	done
fi

# Remove Custom ROM props (from original BRENE)
if [ "${config_rom_props}" = "1" ]; then
	nmfh_log "Removing Custom ROM props..."
	resetprop 2> /dev/null | grep -iE "${CUSTOM_ROM_NAMES}" | sed -n 's/^\[\([^]]*\)\].*/\1/p' | while IFS= read -r prop; do
		[ -n "${prop}" ] && resetprop -d "${prop}" 2> /dev/null
	done
	resetprop -d "ro.modversion" 2> /dev/null
fi

# Remove PIF props (from original BRENE)
if [ "${config_pif_props}" = "1" ]; then
	nmfh_log "Removing PIF props..."
	resetprop 2> /dev/null | grep -iE "pihook|pixelprops|spoof" | sed -n 's/^\[\([^]]*\)\].*/\1/p' | while IFS= read -r prop; do
		[ -n "${prop}" ] && resetprop -d -p "${prop}" 2> /dev/null
	done
fi

### Storage & Paths hiding

# Wait until /storage/emulated/0/Android accessible (up to 60s)
wait_sec=0
while [ ! -e "/storage/emulated/0/Android" ] && [ "${wait_sec}" -lt 60 ]; do
	sleep 1
	wait_sec=$((wait_sec + 1))
done

# Hide Custom Recovery
if [ "${config_hide_custom_recovery}" = "1" ]; then
	nmfh_log "Hiding Custom recovery..."
	for path in \
		"/storage/emulated/0/Fox" \
		"/storage/emulated/0/TWRP" \
		"/data/recovery" \
		"/vendor/bin/install-recovery.sh" \
		"/system/bin/install-recovery.sh"
	do
		[ -e "${path}" ] && nmfh_apply_paths_hiding_rule "${path}"
	done
fi

# Non-standard /storage/emulated/0
if [ "${config_paths_hiding__non_standard_sdcard}" = "1" ]; then
	nmfh_log "Hiding non-standard /sdcard..."
	standard_paths="Alarms Android Audiobooks DCIM Documents Download Movies Music Notifications Pictures Podcasts Recordings Ringtones MIUI"

	for entry in /storage/emulated/0/*; do
		[ -e "${entry}" ] || continue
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
		[ -e "${entry}" ] || continue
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
	for entry in /data/local/tmp/*; do
		[ -e "${entry}" ] || continue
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
nmfh_log "ok"
