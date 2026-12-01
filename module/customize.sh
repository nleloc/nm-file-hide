#!/system/bin/sh

MODDIR="${MODPATH}"
[ -e "${MODPATH}/utils.sh" ] && . "${MODPATH}/utils.sh"

while IFS= read -r line; do
	ui_print "$line"
done << 'EOF'
                  __ _
 _ __  _ __ ___  / _| |__
| '_ \| '_ ` _ \| |_| '_ \
| | | | | | | | |  _| | | |
|_| |_|_| |_| |_|_| |_| |_|
EOF
ui_print "- An addon for NoMount for file & path hiding"

# Check Compatibility
if [ -z "${KSU}" ] && [ -z "${APATCH}" ]; then
	abort "[❌] NM File Hide is only for APatch / KernelSU and forks!"
fi

nm_version=$(nmfh_get_nm_version)
if [ -z "${nm_version}" ]; then
	abort "[❌] NoMount module is not installed or kernel driver is not loaded!"
fi

if nmfh_is_nm_supported; then
	ui_print "[✅] Supported NoMount version: ${nm_version}"
else
	abort "[❌] Unsupported NoMount version: ${nm_version} (requires v22+)"
fi

mkdir -p "${PERSISTENT_DIR}"

if [ ! -f "${PERSISTENT_DIR}/custom_whiteout.txt" ]; then
	: > "${PERSISTENT_DIR}/custom_whiteout.txt" && ui_print "[✅] Created custom_whiteout.txt"
fi

if [ ! -f "${PERSISTENT_DIR}/config.sh" ]; then
	cp "${MODPATH}/config.sh" "${PERSISTENT_DIR}/config.sh" && ui_print "[✅] Installed default config.sh"
else
	while IFS='=' read -r key value || [ -n "${key}" ]; do
		trimmed=$(printf '%s' "${key}" | sed 's/^[[:space:]]*//')
		case "${trimmed}" in
			'' | \#*) continue ;;
		esac

		if ! grep -q "^${trimmed}=" "${PERSISTENT_DIR}/config.sh"; then
			echo "${trimmed}=${value}" >> "${PERSISTENT_DIR}/config.sh"
			ui_print "[➕] Added missing config: ${trimmed}=${value}"
		fi
	done < "${MODPATH}/config.sh"
fi

# Reset fake_files folder
rm -rf "${PERSISTENT_DIR}/fake_files"
mkdir -p "${PERSISTENT_DIR}/fake_files"

# Set script permissions
for script in boot-completed.sh action.sh uninstall.sh utils.sh; do
	[ -f "${MODPATH}/${script}" ] && chmod 0755 "${MODPATH}/${script}"
done

# Hot install support
if [ "${KSU_HAS_HOT_INSTALL}" = "true" ]; then
	export MODULE_HOT_INSTALL_REQUEST=true
fi
