import { exec, toast, listPackages, getPackagesInfo } from './assets/kernelsu.js'
import './assets/mwc.js'

document.querySelectorAll('.preload-hidden').forEach((el) => el.classList.remove('preload-hidden'))

const navItems = Array.from(document.querySelectorAll('.bottom-nav__item[data-tab]'))
const tabSections = Array.from(document.querySelectorAll('.ui-section[data-tab]'))

function setActiveTab(tabName) {
	for (const item of navItems) {
		const active = item.dataset.tab === tabName
		item.classList.toggle('is-active', active)
		item.setAttribute('aria-selected', String(active))
	}

	for (const section of tabSections) {
		section.classList.toggle('hidden', section.dataset.tab !== tabName)
	}
}

for (const item of navItems) {
	item.addEventListener('click', () => {
		const targetTab = item.dataset.tab
		if (!targetTab || item.classList.contains('is-active')) return
		setActiveTab(targetTab)
		window.scrollTo({ top: 0, behavior: 'instant' })
	})
}

setActiveTab('status')

const MODDIR = '/data/adb/modules/nmfh'
const PERSISTENT_DIR = '/data/adb/nmfh'
const NM_BIN = '/data/adb/modules/nomount/bin/nm'
const RULES_PREVIEW_LIMIT = 5

const shellQuote = (str) => `'${String(str).replace(/'/g, "'\\''")}'`

const PKG_NAME_RE = /^[a-zA-Z][a-zA-Z0-9_]*(\.[a-zA-Z0-9_]+)+$/

const SCOPE_GROUPS = [
	{
		switchId: 'paths_hiding_all_user_apps',
		uidConfigKey: 'config_paths_hiding_uids',
		rowId: 'paths-hiding-uid-row',
		subId: 'paths-hiding-scope-sub',
		fieldId: 'paths_hiding_uids_field',
		pickBtnId: 'pick_paths_apps_btn',
		saveBtnId: 'save_paths_hiding_uids_btn',
	},
	{
		switchId: 'custom_rom_all_user_apps',
		uidConfigKey: 'config_custom_rom_uids',
		rowId: 'custom-rom-uid-row',
		subId: 'custom-rom-scope-sub',
		fieldId: 'custom_rom_uids_field',
		pickBtnId: 'pick_rom_apps_btn',
		saveBtnId: 'save_custom_rom_uids_btn',
	},
]

const toggleConfigs = [
	{ id: 'paths_hiding_all_user_apps' },
	{ id: 'hide_custom_recovery' },
	{ id: 'paths_hiding__non_standard_sdcard' },
	{ id: 'paths_hiding__non_standard_sdcard_android' },
	{ id: 'paths_hiding__data_local_tmp' },
	{ id: 'custom_rom_all_user_apps' },
	{ id: 'hide_custom_rom_paths' },
	{ id: 'hide_custom_rom_paths_2' },
	{ id: 'hide_addon_d' },
	{ id: 'hide_lineage_strings' },
	{ id: 'hide_lineage_rc' },
	{ id: 'spoof_libstagefright' },
	{ id: 'rom_props' },
	{ id: 'pif_props' },
	{ id: 'nmfh_logs' },
]

let whiteoutRules = []
let searchQuery = ''
let showAllRules = false
let uidLabelMap = new Map()
let installedAppsCache = null

function updateConfig(key, value) {
	const safeVal = String(value).replace(/[&|\\]/g, '\\$&')
	return exec(
		`mkdir -p ${PERSISTENT_DIR}; if grep -q "^${key}=" ${PERSISTENT_DIR}/config.sh 2>/dev/null; then sed -i "s|^${key}=.*|${key}=${safeVal}|" ${PERSISTENT_DIR}/config.sh; else echo "${key}=${value}" >> ${PERSISTENT_DIR}/config.sh; fi`,
	).then((result) => {
		if (result.errno !== 0) toast('Failed to update config')
		return result
	})
}

function updateQuotedConfig(key, value) {
	const cleaned = String(value).replace(/'/g, '')
	const safeVal = cleaned.replace(/[&|\\]/g, '\\$&')
	return exec(
		`mkdir -p ${PERSISTENT_DIR}; if grep -q "^${key}=" ${PERSISTENT_DIR}/config.sh 2>/dev/null; then sed -i "s|^${key}=.*|${key}='${safeVal}'|" ${PERSISTENT_DIR}/config.sh; else echo "${key}='${cleaned}'" >> ${PERSISTENT_DIR}/config.sh; fi`,
	).then((result) => {
		if (result.errno !== 0) toast('Failed to update config')
		return result
	})
}

// 1. Status

async function loadStatusAndNoMount() {
	const versionEl = document.getElementById('nm-version-text')
	const rulesEl = document.getElementById('nm-rules-text')
	const statusBadgeEl = document.getElementById('nm-status-badge')

	const res = await exec(`${NM_BIN} version`)
	const rawVer = res.errno === 0 ? res.stdout.trim().split('\n')[0] : ''
	const verNum = parseInt(rawVer, 10)

	if (rawVer && !Number.isNaN(verNum) && verNum >= 22) {
		statusBadgeEl.textContent = 'Working'
		statusBadgeEl.className = 'rule-chip card-row__tag--primary'
		versionEl.textContent = `Version: v${rawVer}`
		return { ok: true, version: rawVer }
	}

	statusBadgeEl.textContent = 'Not working'
	statusBadgeEl.className = 'rule-chip card-row__tag--danger'
	versionEl.textContent = rawVer ? `Unsupported version: v${rawVer} (requires v22+)` : 'Version: not loaded'
	rulesEl.textContent = '0 whiteout rules'
	return { ok: false, version: rawVer }
}

// 2. Installed Apps & UID Resolution

async function loadInstalledApps() {
	if (installedAppsCache) return installedAppsCache

	const apps = []
	try {
		const pkgs = await listPackages('user')
		if (Array.isArray(pkgs) && pkgs.length > 0) {
			try {
				const infos = await getPackagesInfo(pkgs)
				const list = Array.isArray(infos) ? infos : [infos]
				for (const info of list) {
					if (!info || !info.packageName) continue
					const uid = Number(info.uid)
					if (!Number.isNaN(uid)) {
						apps.push({
							uid,
							packageName: info.packageName,
							appLabel: info.appLabel || info.packageName,
						})
					}
				}
			} catch {
				// Fallback below
			}
		}
	} catch {
		// Fallback below
	}

	if (apps.length === 0) {
		const res = await exec('pm list packages -3 -U 2>/dev/null')
		if (res.errno === 0 && res.stdout) {
			for (const line of res.stdout.split('\n')) {
				const match = line.match(/^package:(\S+)\s+uid:(\d+)/)
				if (match) {
					apps.push({
						packageName: match[1],
						appLabel: match[1],
						uid: Number(match[2]),
					})
				}
			}
		}
	}

	apps.sort((a, b) => a.appLabel.localeCompare(b.appLabel))
	uidLabelMap = new Map()
	for (const app of apps) {
		if (!uidLabelMap.has(app.uid)) {
			uidLabelMap.set(app.uid, app.appLabel)
		}
	}

	installedAppsCache = apps
	return apps
}

// 3. Whiteout Rules viewer

function formatRuleUidBadge(rule) {
	const hasRange = typeof rule.uid === 'number' || typeof rule.uid_end === 'number'
	let text = 'All UIDs'

	if (hasRange) {
		const start = rule.uid ?? 0
		const end = rule.uid_end ?? 0
		if ((start === 0 && end === 4294967295) || (start === 0 && end === 0)) {
			text = 'All UIDs'
		} else if (start === end) {
			const label = uidLabelMap.get(start)
			text = label ? `UID: ${start} (${label})` : `UID: ${start}`
		} else {
			text = `UID: ${start}-${end}`
		}
	}

	if (rule.deny_start) {
		const excl = rule.deny_start === rule.deny_end ? `${rule.deny_start}` : `${rule.deny_start}-${rule.deny_end}`
		text += ` • excl ${excl}`
	}

	return text
}

function buildDeleteRuleCmd(rule) {
	const args = [NM_BIN, 'rule', 'del']
	const hasRange = typeof rule.uid === 'number' || typeof rule.uid_end === 'number'

	if (hasRange && !(rule.uid === 0 && rule.uid_end === 0)) {
		if (rule.uid === 0 && rule.uid_end === 4294967295) {
			args.push('--uid-range', 'all')
		} else if (rule.uid === rule.uid_end) {
			args.push('--uid', String(rule.uid))
		} else {
			args.push('--uid-range', `${rule.uid}-${rule.uid_end}`)
		}
	}

	if (rule.deny_start) {
		args.push('--uid-excluded', `${rule.deny_start}-${rule.deny_end || rule.deny_start}`)
	}

	args.push(shellQuote(rule.virtual))
	return args.join(' ')
}

function renderActiveRules() {
	const listEl = document.getElementById('active-rules-list')
	const countEl = document.getElementById('rules-count')
	const moreRow = document.getElementById('rules-more-row')
	const moreBtn = document.getElementById('rules-toggle-more-btn')

	const q = searchQuery.trim().toLowerCase()
	const filtered = whiteoutRules.filter((rule) => {
		if (!q) return true
		const uidText = formatRuleUidBadge(rule).toLowerCase()
		return (rule.virtual && rule.virtual.toLowerCase().includes(q)) || uidText.includes(q)
	})

	countEl.textContent = String(whiteoutRules.length)
	listEl.replaceChildren()

	if (filtered.length === 0) {
		const emptyRow = document.createElement('div')
		emptyRow.className = 'card-row'
		emptyRow.innerHTML = `<div class="card-row__body"><span class="card-row__sub">${whiteoutRules.length === 0 ? 'No active whiteout rules.' : 'No matching rules.'}</span></div>`
		listEl.appendChild(emptyRow)
		moreRow.classList.add('hidden')
		return
	}

	const visible = showAllRules ? filtered : filtered.slice(0, RULES_PREVIEW_LIMIT)

	for (const rule of visible) {
		const row = document.createElement('div')
		row.className = 'card-row rule-row'

		const body = document.createElement('div')
		body.className = 'card-row__body'

		const vpathEl = document.createElement('span')
		vpathEl.className = 'rule-path'
		vpathEl.textContent = rule.virtual
		body.appendChild(vpathEl)

		const meta = document.createElement('div')
		meta.className = 'rule-meta'

		const uidChip = document.createElement('span')
		uidChip.className = 'rule-chip card-row__tag--secondary'
		uidChip.textContent = formatRuleUidBadge(rule)
		meta.appendChild(uidChip)

		body.appendChild(meta)
		row.appendChild(body)

		const delBtn = document.createElement('button')
		delBtn.type = 'button'
		delBtn.className = 'rule-del-btn'
		delBtn.title = 'Delete rule'
		delBtn.textContent = '✕'
		delBtn.addEventListener('click', async () => {
			const res = await exec(buildDeleteRuleCmd(rule))
			if (res.errno === 0) {
				toast('Rule removed')
				await refreshRulesAndStatus()
			} else {
				toast(res.stderr || 'Failed to delete rule')
			}
		})
		row.appendChild(delBtn)

		listEl.appendChild(row)
	}

	if (filtered.length > RULES_PREVIEW_LIMIT) {
		moreRow.classList.remove('hidden')
		moreBtn.textContent = showAllRules ? 'Show less' : `Show all (${filtered.length})`
	} else {
		moreRow.classList.add('hidden')
	}
}

async function refreshRulesAndStatus() {
	const status = await loadStatusAndNoMount()
	const res = await exec(`${NM_BIN} rule list --json`)

	if (res.errno === 0 && res.stdout.trim()) {
		try {
			const parsed = JSON.parse(res.stdout)
			whiteoutRules = Array.isArray(parsed) ? parsed.filter((r) => Boolean(r.whiteout)) : []
		} catch {
			whiteoutRules = []
		}
	} else {
		whiteoutRules = []
	}

	if (status.ok) {
		const rulesEl = document.getElementById('nm-rules-text')
		const count = whiteoutRules.length
		rulesEl.textContent = `${count} whiteout ${count === 1 ? 'rule' : 'rules'}`
	}

	renderActiveRules()
}

document.getElementById('rules-search').addEventListener('input', (e) => {
	searchQuery = e.target.value || ''
	showAllRules = false
	renderActiveRules()
})

document.getElementById('rules-toggle-more-btn').addEventListener('click', () => {
	showAllRules = !showAllRules
	renderActiveRules()
})

document.getElementById('refresh-rules-btn').addEventListener('click', async () => {
	await refreshRulesAndStatus()
	toast('Refreshed')
})

// 4. Custom Whiteouts Editor

;(async () => {
	const field = document.getElementById('custom_whiteout_text_field')
	const saveBtn = document.getElementById('custom_rules_save_btn')
	const applyBtn = document.getElementById('custom_rules_apply_btn')

	exec(`cat ${PERSISTENT_DIR}/custom_whiteout.txt 2>/dev/null`).then((res) => {
		field.value = res.errno === 0 ? res.stdout : ''
	})

	async function saveCustomWhiteouts(applyLive) {
		const normalized = (field.value || '').replaceAll('/sdcard', '/storage/emulated/0')
		field.value = normalized

		const writeCmd =
			normalized.trim() === ''
				? `mkdir -p ${PERSISTENT_DIR} && : > ${PERSISTENT_DIR}/custom_whiteout.txt`
				: `mkdir -p ${PERSISTENT_DIR} && cat <<'NMFH_RULES_EOF' > ${PERSISTENT_DIR}/custom_whiteout.txt\n${normalized}\nNMFH_RULES_EOF`

		const writeRes = await exec(writeCmd)
		if (writeRes.errno !== 0) {
			toast(writeRes.stderr || 'Failed to save')
			return
		}

		if (!applyLive) {
			toast('Saved')
			return
		}

		const applyRes = await exec(
			`. ${MODDIR}/utils.sh && nmfh_ensure_config && . ${PERSISTENT_DIR}/config.sh && while IFS= read -r line || [ -n "$line" ]; do nmfh_apply_whiteout_line "$line"; done < ${PERSISTENT_DIR}/custom_whiteout.txt`,
		)
		if (applyRes.errno === 0) {
			toast('Saved & applied')
			await refreshRulesAndStatus()
			await loadLogs()
		} else {
			toast(applyRes.stderr || 'Saved, apply failed')
		}
	}

	saveBtn.addEventListener('click', () => saveCustomWhiteouts(false))
	applyBtn.addEventListener('click', () => saveCustomWhiteouts(true))
})()

// 5. Config & Per-Group Scope (Package names, UIDs, or ranges)

function updateScopeGroupUI(group, allUserApps) {
	const uidRow = document.getElementById(group.rowId)
	const subEl = document.getElementById(group.subId)
	const uidsVal = (document.getElementById(group.fieldId).value || '').trim()

	if (allUserApps) {
		uidRow.classList.add('hidden')
		subEl.textContent = 'UID 10000-19999'
	} else {
		uidRow.classList.remove('hidden')
		subEl.textContent = uidsVal ? `Scope: ${uidsVal}` : 'Custom packages, UIDs, or ranges'
	}
}

function validateTargetSpecList(raw) {
	const tokens = raw
		.split(/[\s,]+/)
		.map((t) => t.trim())
		.filter(Boolean)

	for (const token of tokens) {
		if (token === 'all') continue
		if (/^\d+$/.test(token)) continue
		if (/^\d+-\d+$/.test(token)) {
			const [lo, hi] = token.split('-').map(Number)
			if (lo <= hi) continue
		}
		if (PKG_NAME_RE.test(token)) continue
		return { valid: false, invalidToken: token, normalized: '' }
	}

	return { valid: true, invalidToken: '', normalized: tokens.join(',') }
}

function parseConfigOutput(stdout) {
	return Object.fromEntries(
		stdout
			.split('\n')
			.filter((line) => {
				const t = line.trim()
				return t && !t.startsWith('#') && t.includes('=')
			})
			.map((line) => {
				const [key, ...val] = line.split('=')
				return [
					key.trim(),
					val
						.join('=')
						.trim()
						.replace(/^['"](.*)['"]$/, '$1'),
				]
			}),
	)
}

async function loadConfigIntoUI(attachListeners = false) {
	await exec(`. ${MODDIR}/utils.sh && nmfh_ensure_config`)
	const result = await exec(`cat ${PERSISTENT_DIR}/config.sh`)
	if (result.errno !== 0) {
		toast('Failed to load config')
		return
	}

	const configValues = parseConfigOutput(result.stdout)

	for (const group of SCOPE_GROUPS) {
		document.getElementById(group.fieldId).value = configValues[group.uidConfigKey] || ''
	}

	toggleConfigs.forEach((cfg) => {
		const configKey = `config_${cfg.id}`
		const el = document.getElementById(cfg.id)
		if (!el) return

		const val = configValues[configKey]
		if (val !== undefined) {
			el.selected = parseInt(val, 10) === 1
		}

		if (attachListeners) {
			el.addEventListener('change', () => {
				const enabled = el.selected
				updateConfig(configKey, +enabled)
				const group = SCOPE_GROUPS.find((g) => g.switchId === cfg.id)
				if (group) updateScopeGroupUI(group, enabled)
				if (cfg.action) cfg.action(enabled)
			})
		}
	})

	for (const group of SCOPE_GROUPS) {
		const allUserApps = parseInt(configValues[`config_${group.switchId}`] ?? '1', 10) === 1
		updateScopeGroupUI(group, allUserApps)
	}
}

for (const group of SCOPE_GROUPS) {
	document.getElementById(group.saveBtnId).addEventListener('click', async () => {
		const field = document.getElementById(group.fieldId)
		const check = validateTargetSpecList(field.value || '')
		if (!check.valid) {
			toast(`Invalid target: ${check.invalidToken}`)
			return
		}
		field.value = check.normalized
		const res = await updateQuotedConfig(group.uidConfigKey, check.normalized)
		if (res.errno === 0) {
			updateScopeGroupUI(group, document.getElementById(group.switchId).selected)
			toast(check.normalized ? `Saved: ${check.normalized}` : 'Cleared targets')
		}
	})
}

// 6. Shared App Picker Dialog (saves package names instead of pinning UIDs)

;(async () => {
	const dialog = document.getElementById('app-picker-dialog')
	const listEl = document.getElementById('app-picker-list')
	const searchEl = document.getElementById('app-picker-search')
	const cancelBtn = document.getElementById('app-picker-cancel')
	const confirmBtn = document.getElementById('app-picker-confirm')

	let activeGroup = null
	let selectedPkgs = new Set()
	let preservedTokens = []

	function renderAppPicker(apps, filterText = '') {
		const q = filterText.trim().toLowerCase()
		const filtered = apps.filter(
			(a) => !q || a.appLabel.toLowerCase().includes(q) || a.packageName.toLowerCase().includes(q) || String(a.uid).includes(q),
		)

		listEl.replaceChildren()
		if (filtered.length === 0) {
			listEl.textContent = 'No matching apps.'
			return
		}

		for (const app of filtered) {
			const item = document.createElement('label')
			item.className = 'app-picker-item'

			const cb = document.createElement('md-checkbox')
			cb.checked = selectedPkgs.has(app.packageName)
			cb.addEventListener('change', () => {
				if (cb.checked) selectedPkgs.add(app.packageName)
				else selectedPkgs.delete(app.packageName)
			})

			const info = document.createElement('div')
			info.className = 'app-picker-item__info'

			const nameEl = document.createElement('span')
			nameEl.className = 'app-picker-item__name'
			nameEl.textContent = app.appLabel

			const pkgEl = document.createElement('span')
			pkgEl.className = 'app-picker-item__pkg'
			pkgEl.textContent = `${app.packageName} • UID ${app.uid}`

			info.appendChild(nameEl)
			info.appendChild(pkgEl)
			item.appendChild(cb)
			item.appendChild(info)
			listEl.appendChild(item)
		}
	}

	for (const group of SCOPE_GROUPS) {
		document.getElementById(group.pickBtnId).addEventListener('click', async () => {
			activeGroup = group
			const existing = (document.getElementById(group.fieldId).value || '')
				.split(/[\s,]+/)
				.map((t) => t.trim())
				.filter(Boolean)

			selectedPkgs = new Set()
			preservedTokens = []
			for (const tok of existing) {
				if (PKG_NAME_RE.test(tok)) selectedPkgs.add(tok)
				else preservedTokens.push(tok)
			}

			searchEl.value = ''
			listEl.textContent = 'Loading...'
			dialog.show()

			const apps = await loadInstalledApps()
			renderAppPicker(apps)
		})
	}

	searchEl.addEventListener('input', () => {
		if (installedAppsCache) {
			renderAppPicker(installedAppsCache, searchEl.value)
		}
	})

	cancelBtn.addEventListener('click', () => dialog.close())

	confirmBtn.addEventListener('click', async () => {
		if (!activeGroup) return
		const combined = [...preservedTokens, ...Array.from(selectedPkgs).sort()]
		const field = document.getElementById(activeGroup.fieldId)
		const normalized = combined.join(',')
		field.value = normalized
		dialog.close()

		const res = await updateQuotedConfig(activeGroup.uidConfigKey, normalized)
		if (res.errno === 0) {
			updateScopeGroupUI(activeGroup, document.getElementById(activeGroup.switchId).selected)
			toast(normalized ? `Saved: ${normalized}` : 'Cleared targets')
		}
	})
})()

// 7. Logs, Apply Now & Reset

async function loadLogs() {
	const container = document.getElementById('logs')
	const result = await exec('logcat -d -v time -t 150 -s nmfh:I 2>/dev/null | grep -v "^--------- beginning"')
	if (result.errno !== 0 || !result.stdout.trim()) {
		container.textContent = 'No logs yet.'
		return
	}
	container.textContent = result.stdout.trim()
}

document.getElementById('refresh_logs_btn').addEventListener('click', loadLogs)

document.getElementById('clear_logs_btn').addEventListener('click', async () => {
	await exec('logcat -c 2>/dev/null')
	await loadLogs()
	toast('Logs cleared')
})

document.getElementById('apply_now_btn').addEventListener('click', async () => {
	const btn = document.getElementById('apply_now_btn')
	btn.disabled = true
	toast('Applying...')
	const res = await exec(`sh ${MODDIR}/boot-completed.sh`)
	btn.disabled = false
	toast(res.errno === 0 ? 'Applied' : res.stderr || 'Apply failed')
	await refreshRulesAndStatus()
	await loadLogs()
})

const DEFAULT_TOGGLE_CONFIG_ENTRIES = [
	['config_paths_hiding_all_user_apps', '1'],
	['config_paths_hiding_uids', "''"],
	['config_paths_hiding__data_local_tmp', '0'],
	['config_paths_hiding__non_standard_sdcard', '0'],
	['config_paths_hiding__non_standard_sdcard_android', '0'],
	['config_hide_custom_recovery', '0'],
	['config_custom_rom_all_user_apps', '1'],
	['config_custom_rom_uids', "''"],
	['config_hide_custom_rom_paths', '0'],
	['config_hide_custom_rom_paths_2', '0'],
	['config_hide_addon_d', '0'],
	['config_hide_lineage_strings', '0'],
	['config_hide_lineage_rc', '0'],
	['config_spoof_libstagefright', '0'],
	['config_rom_props', '0'],
	['config_pif_props', '0'],
]

function buildResetTogglesCmd() {
	const assignments = DEFAULT_TOGGLE_CONFIG_ENTRIES.map(([key, val]) => `"${key}=${val}"`).join(' ')
	return [
		`mkdir -p ${PERSISTENT_DIR}`,
		`if [ ! -f ${PERSISTENT_DIR}/config.sh ]; then if [ -f ${MODDIR}/config.sh ]; then cp -f ${MODDIR}/config.sh ${PERSISTENT_DIR}/config.sh; else : > ${PERSISTENT_DIR}/config.sh; fi; fi`,
		`for kv in ${assignments}; do k=\${kv%%=*}; if grep -q "^$k=" ${PERSISTENT_DIR}/config.sh 2>/dev/null; then sed -i "s|^$k=.*|$kv|" ${PERSISTENT_DIR}/config.sh; else printf '%s\\n' "$kv" >> ${PERSISTENT_DIR}/config.sh; fi; done`,
	].join('; ')
}

function buildResetConfigCmd() {
	const fallbackLines = [...DEFAULT_TOGGLE_CONFIG_ENTRIES, ['config_nmfh_logs', '0']]
		.map(([key, val]) => `${key}=${val}`)
		.join('\n')
	return [
		`mkdir -p ${PERSISTENT_DIR}`,
		`if [ -f ${MODDIR}/config.sh ]; then cp -f ${MODDIR}/config.sh ${PERSISTENT_DIR}/config.sh; else cat <<'NMFH_CFG_EOF' > ${PERSISTENT_DIR}/config.sh\n${fallbackLines}\nNMFH_CFG_EOF\nfi`,
	].join('; ')
}

function buildResetCustomWhiteoutsCmd() {
	return `mkdir -p ${PERSISTENT_DIR} && : > ${PERSISTENT_DIR}/custom_whiteout.txt`
}

const resetDialog = document.getElementById('reset-dialog')
const resetDialogHeadline = resetDialog.querySelector('[slot="headline"]')
const resetDialogForm = document.getElementById('reset-form')
let pendingResetMode = null

const RESET_ACTIONS = {
	toggles: {
		headline: 'Reset toggles',
		message: 'Restore all toggles and target scopes to default values?',
		successToast: 'Toggles reset',
		run: async () => {
			const res = await exec(buildResetTogglesCmd())
			if (res.errno === 0) await loadConfigIntoUI(false)
			return res
		},
	},
	'custom-whiteouts': {
		headline: 'Reset custom whiteouts',
		message: 'Clear all custom whiteout rules?',
		successToast: 'Custom whiteouts reset',
		run: async () => {
			const res = await exec(buildResetCustomWhiteoutsCmd())
			if (res.errno === 0) {
				document.getElementById('custom_whiteout_text_field').value = ''
			}
			return res
		},
	},
	all: {
		headline: 'Reset all',
		message: 'Restore all default config values and clear custom whiteouts?',
		successToast: 'All settings and custom whiteouts reset',
		run: async () => {
			const res = await exec(`${buildResetConfigCmd()} && ${buildResetCustomWhiteoutsCmd()}`)
			if (res.errno === 0) {
				await loadConfigIntoUI(false)
				document.getElementById('custom_whiteout_text_field').value = ''
			}
			return res
		},
	},
	settings: {
		headline: 'Reset settings',
		message: 'Restore default config values?',
		successToast: 'Settings reset',
		run: async () => {
			const res = await exec(buildResetConfigCmd())
			if (res.errno === 0) await loadConfigIntoUI(false)
			return res
		},
	},
}

document.querySelectorAll('[data-reset-mode]').forEach((btn) => {
	btn.addEventListener('click', () => {
		const mode = btn.dataset.resetMode
		const spec = RESET_ACTIONS[mode]
		if (!spec) return
		pendingResetMode = mode
		resetDialogHeadline.textContent = spec.headline
		resetDialogForm.textContent = spec.message
		resetDialog.show()
	})
})

resetDialog.addEventListener('close', async () => {
	const mode = pendingResetMode
	pendingResetMode = null
	if (resetDialog.returnValue !== 'confirm' || !mode) return
	const spec = RESET_ACTIONS[mode]
	if (!spec) return

	const res = await spec.run()
	if (res.errno === 0) {
		toast(spec.successToast)
	} else {
		toast(res.stderr || 'Reset failed')
	}
})

// Init
;(async () => {
	await loadConfigIntoUI(true)
	await loadInstalledApps().catch(() => {})
	await refreshRulesAndStatus()
	await loadLogs()
})()
