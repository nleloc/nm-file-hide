#!/system/bin/sh

MODDIR=${0%/*}

[ -e "${MODDIR}/utils.sh" ] && . "${MODDIR}/utils.sh"
[ -e "${PERSISTENT_DIR}/config.sh" ] && . "${PERSISTENT_DIR}/config.sh"

nmfh_ver=$(grep "^version=" "${MODDIR}/module.prop" 2> /dev/null | cut -d'=' -f2)
nm_ver=$(nmfh_get_nm_version)

echo "- NMFH Version: ${nmfh_ver:-unknown}"
if nmfh_is_nm_supported; then
	rule_count=$(nmfh_count_whiteout_rules)
	echo "- Status: Working ✅"
	echo "- NoMount Version: v${nm_ver}"
	echo "- Whiteout Rules: ${rule_count}"
else
	echo "- Status: Not Working ❌ (${nm_ver:-NoMount not loaded})"
fi

if [ "${config_custom_rom_all_user_apps}" != "0" ]; then
	echo "- Custom ROM Scope: All user apps (${USER_APP_UID_RANGE})"
else
	echo "- Custom ROM Scope: ${config_custom_rom_uids:-none}"
fi

echo "- Device: $(resetprop ro.product.manufacturer 2> /dev/null) $(resetprop ro.product.model 2> /dev/null) ($(resetprop ro.product.device 2> /dev/null))"
echo "- Android: $(resetprop ro.build.version.release 2> /dev/null) (API $(resetprop ro.build.version.sdk 2> /dev/null))"
echo "- Kernel: $(uname -r 2> /dev/null)"
