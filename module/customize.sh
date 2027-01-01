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
ui_print "A NoMount addon for file & path hiding"

# Check Compatibility
if [ -z "${KSU}" ] && [ -z "${APATCH}" ]; then
  abort "ERROR: NoMount File Hide, same as NoMount, only work with KernelSU or APatch (-based)!"
fi

nm_version=$(nmfh_get_nm_version)
if [ -z "${nm_version}" ]; then
	abort "ERROR: NoMount MetaModule is not installed / kernel driver is not loaded!"
fi

if nmfh_is_nm_supported; then
	ui_print "- Supported NoMount version: ${nm_version}"
else
	abort "ERROR: Unsupported NoMount version: ${nm_version} (requires v22+)"
fi

mkdir -p "${PERSISTENT_DIR}"

if [ ! -f "${PERSISTENT_DIR}/custom_whiteout.txt" ]; then
	: > "${PERSISTENT_DIR}/custom_whiteout.txt" && ui_print "- Created custom_whiteout.txt"
fi

if [ ! -f "${PERSISTENT_DIR}/config.sh" ] || grep -qE '^config_(paths_hiding|custom_rom)_(blacklist_mode|uids)=' "${PERSISTENT_DIR}/config.sh" 2> /dev/null; then
	cp -f "${MODPATH}/config.sh" "${PERSISTENT_DIR}/config.sh" && ui_print "- Reset config.sh"
else
	# ensure existing config.sh ends with a newline before appending
	if [ -s "${PERSISTENT_DIR}/config.sh" ] && [ -n "$(tail -c 1 "${PERSISTENT_DIR}/config.sh" 2> /dev/null)" ]; then
		printf '\n' >> "${PERSISTENT_DIR}/config.sh"
	fi

	while IFS='=' read -r key value || [ -n "${key}" ]; do
		trimmed=$(printf '%s' "${key}" | sed 's/^[[:space:]]*//')
		case "${trimmed}" in
			'' | \#*) continue ;;
		esac

		if ! grep -q "^${trimmed}=" "${PERSISTENT_DIR}/config.sh"; then
			printf '%s=%s\n' "${trimmed}" "${value}" >> "${PERSISTENT_DIR}/config.sh"
			ui_print "- Added missing config: ${trimmed}=${value}"
		fi
	done < "${MODPATH}/config.sh"
fi

# Ensure fake_files folder
mkdir -p "${PERSISTENT_DIR}/fake_files"

# Set script permissions
for script in boot-completed.sh action.sh uninstall.sh utils.sh; do
	[ -f "${MODPATH}/${script}" ] && chmod 0755 "${MODPATH}/${script}"
done

# Hot install
if [ "${KSU_HAS_HOT_INSTALL}" = "true" ]; then
	export MODULE_HOT_INSTALL_REQUEST=true
fi
