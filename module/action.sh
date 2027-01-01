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

nmfh_ver=$(grep "^version=" "${MODDIR}/module.prop" 2> /dev/null | head -n 1 | cut -d'=' -f2 | tr -d '\r')
nm_ver=$(nmfh_get_nm_version)

echo "- NMFH Version: ${nmfh_ver:-unknown}"
if [ "${ok}" = "1" ] && nmfh_is_nm_supported; then
	echo "- Status: ✅ Active"
	echo "- NoMount version: v${nm_ver}"
  echo "- Active rules: $(nmfh_count_applied_rules)"
elif nmfh_is_nm_supported; then
	echo "- Status: ❌ Apply failed (NoMount v${nm_ver})"
else
	echo "- Status: ❌ Inactive (${nm_ver:+v${nm_ver}, requires v22+}${nm_ver:-NoMount not loaded})"
fi

nmfh_load_active_users
_scope_users=""
if [ "${config_include_secondary_users}" = "1" ]; then
	_scope_users=" (users: ${NMFH_ACTIVE_USERS})"
fi
if [ "${config_blacklist_mode:-1}" != "0" ]; then
	echo "- Scope: Blacklist (${USER_APP_UID_RANGE})${_scope_users}${config_scope_uids:+ excluding ${config_scope_uids}}"
else
	echo "- Scope: Whitelist (${config_scope_uids:-none})${_scope_users}"
fi
