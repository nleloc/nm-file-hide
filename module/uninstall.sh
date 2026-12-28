#!/system/bin/sh

MODDIR=${0%/*}
PERSISTENT_DIR=/data/adb/nmfh

# incase soft reboot
if [ -e "${MODDIR}/utils.sh" ]; then
	. "${MODDIR}/utils.sh"
	nmfh_cleanup_applied_rules 2> /dev/null || true
	nmfh_revert_converted_mounts 2> /dev/null || true
fi

rm -rf "${PERSISTENT_DIR}"
