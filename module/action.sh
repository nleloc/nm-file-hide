#!/system/bin/sh

MODDIR=${0%/*}

[ -e "${MODDIR}/utils.sh" ] && . "${MODDIR}/utils.sh"
nmfh_ensure_config
[ -e "${PERSISTENT_DIR}/config.sh" ] && . "${PERSISTENT_DIR}/config.sh"

echo "- Triggering boot-completed.sh..."
if NMFH_MANUAL_RUN=1 sh "${MODDIR}/boot-completed.sh"; then
	ok=1
else
	ok=0
fi

nmfh_ver=$(grep "^version=" "${MODDIR}/module.prop" 2> /dev/null | cut -d'=' -f2)
nm_ver=$(nmfh_get_nm_version)

echo "- NMFH Version: ${nmfh_ver:-unknown}"
if [ "${ok}" = "1" ] && nmfh_is_nm_supported; then
	rule_count=$(nmfh_count_whiteout_rules)
  redirect_count=$(nmfh_count_redirect_rules)
	echo "- Status: ✅ Active"
	echo "- NoMount version: v${nm_ver}"
	echo "- Whiteout rules: ${rule_count}"
  [ "${redirect_count}" -gt 0 ] && echo "- NMFH Redirect rules: ${redirect_count}"
else
	echo "- Status: ❌ Inactive (${nm_ver:-NoMount not loaded})"
fi

if [ "${config_paths_hiding_blacklist_mode:-1}" != "0" ]; then
  echo "- Paths Hiding Scope: Blacklist (${USER_APP_UID_RANGE})${config_paths_hiding_uids:+ excluding ${config_paths_hiding_uids}}"
else
  echo "- Paths Hiding Scope: Whitelist (${config_paths_hiding_uids:-none})"
fi

if [ "${config_custom_rom_blacklist_mode:-1}" != "0" ]; then
	echo "- Custom ROM Scope: Blacklist (${USER_APP_UID_RANGE})${config_custom_rom_uids:+ excluding ${config_custom_rom_uids}}"
else
	echo "- Custom ROM Scope: Whitelist (${config_custom_rom_uids:-none})"
fi

echo "- Device: $(resetprop ro.product.manufacturer 2> /dev/null) $(resetprop ro.product.model 2> /dev/null) ($(resetprop ro.product.device 2> /dev/null))"
echo "- Android: $(resetprop ro.build.version.release 2> /dev/null) (API $(resetprop ro.build.version.sdk 2> /dev/null))"
echo "- Kernel: $(uname -r 2> /dev/null)"
