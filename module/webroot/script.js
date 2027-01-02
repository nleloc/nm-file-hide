import { exec, toast, listPackages, getPackagesInfo } from './assets/kernelsu.js'

const MODDIR = '/data/adb/modules/nmfh'
const PERSISTENT_DIR = '/data/adb/nmfh'
const NM_BIN = '/data/adb/modules/nomount/bin/nm'
const NM_BIN_UPDATE = '/data/adb/modules_update/nomount/bin/nm'
const RULES_BATCH_SIZE = 30

const PKG_NAME_RE = /^[a-zA-Z][a-zA-Z0-9_]*(\.[a-zA-Z0-9_]+)+$/

const DEFAULT_CONFIG = {
	config_blacklist_mode: '1',
	config_scope_uids: '',
	config_include_secondary_users: '0',
	config_hide_suspicious_mounts: '0',
	config_paths_hiding__data_local_tmp: '0',
	config_hide_custom_recovery: '0',
	config_custom_rom_strict_mode: '0',
	config_hide_custom_rom_paths: '0',
	config_hide_custom_rom_paths_2: '0',
	config_hide_addon_d: '0',
	config_hide_lineage_strings: '0',
	config_hide_lineage_rc: '0',
	config_spoof_libstagefright: '0',
	config_rom_props: '0',
	config_pif_props: '0',
	config_nmfh_logs: '0',
}

const SCOPE_GROUPS = [
	{
		switchId: 'blacklist_mode',
		uidConfigKey: 'config_scope_uids',
		rowId: 'scope-uid-row',
		subId: 'scope-sub',
		fieldId: 'scope_uids_field',
		pickBtnId: 'pick_scope_apps_btn',
		saveBtnId: 'save_scope_uids_btn',
	},
]

const TOGGLE_IDS = [
	'blacklist_mode',
	'include_secondary_users',
	'hide_suspicious_mounts',
	'hide_custom_recovery',
	'paths_hiding__data_local_tmp',
	'custom_rom_strict_mode',
	'hide_custom_rom_paths',
	'hide_custom_rom_paths_2',
	'hide_addon_d',
	'hide_lineage_strings',
	'hide_lineage_rc',
	'spoof_libstagefright',
	'rom_props',
	'pif_props',
	'nmfh_logs',
]

// shared runtime state
let resolvedNmBin = null
let configState = { ...DEFAULT_CONFIG }
let configWriteChain = Promise.resolve()
let currentPage = 'home'

let whiteoutRules = []
let redirectRules = []
let convertedMounts = new Map()
let activeRuleTab = 'whiteout'
let ruleSearchQuery = ''
let filteredRules = []
let renderedRulesCount = 0

let rawLogLines = []
let logSearchQuery = ''
let logsLoadedOnce = false

let uidLabelMap = new Map()
let installedAppsCache = null
let appsLoadingPromise = null

const shellQuote = (str) => `'${String(str).replace(/'/g, "'\\''")}'`

function debounce(fn, delayMs = 120) {
	let timer = null
	return (...args) => {
		clearTimeout(timer)
		timer = setTimeout(() => fn(...args), delayMs)
	}
}

// prompt Snackbar

let promptTimer = null
function showPrompt(message, isSuccess = true, duration = 2200) {
	const promptEl = document.getElementById('prompt')
	const textEl = document.getElementById('prompt-text')
	if (!promptEl || !textEl) {
		toast(message)
		return
	}

	textEl.textContent = String(message).trim()
	promptEl.classList.toggle('error', !isSuccess)

	clearTimeout(promptTimer)
	promptEl.classList.remove('show')
	requestAnimationFrame(() => {
		promptEl.classList.add('show')
		promptTimer = setTimeout(() => {
			promptEl.classList.remove('show')
		}, duration)
	})
}

function setupRipples() {
	document.addEventListener('pointerdown', (e) => {
		const host = e.target.closest('.ripple-host')
		if (!host || host.disabled) return
		const rect = host.getBoundingClientRect()
		const size = Math.max(rect.width, rect.height)
		const wave = document.createElement('span')
		wave.className = 'ripple-wave'
		wave.style.width = `${size}px`
		wave.style.height = `${size}px`
		wave.style.left = `${e.clientX - rect.left - size / 2}px`
		wave.style.top = `${e.clientY - rect.top - size / 2}px`
		host.appendChild(wave)
		const cleanup = () => wave.remove()
		wave.addEventListener('animationend', cleanup, { once: true })
		setTimeout(cleanup, 520)
	})
}

function checkMMRL() {
	if (typeof $nmfh !== 'undefined' && Object.keys($nmfh).length > 0) {
		try {
			$nmfh.setLightStatusBars(!window.matchMedia('(prefers-color-scheme: dark)').matches)
		} catch {
			// ignore unsupported status bar API
		}
	}
}


const PAGE_TITLES = {
	home: 'NM File Hide',
	toggles: 'Options',
	custom: 'Custom',
	logs: 'Logs',
}

function navigate(page) {
	if (!PAGE_TITLES[page] || currentPage === page) return
	currentPage = page

	document.querySelectorAll('.page-view').forEach((view) => {
		const isTarget = view.id === `page-${page}`
		if (isTarget) {
			view.style.transition = 'none'
			view.setAttribute('data-active', 'false')
			// trigger reflow for clean fade-in
			void view.offsetHeight
			view.style.transition = ''
			view.setAttribute('data-active', 'true')
		} else {
			view.setAttribute('data-active', 'false')
		}
	})

	// Logs is a sub-view of Home, so keep Home highlighted in the bottom bar
	const navTarget = page === 'logs' ? 'home' : page
	document.querySelectorAll('.bottom-bar-item').forEach((btn) => {
		if (btn.dataset.page === navTarget) btn.setAttribute('selected', '')
		else btn.removeAttribute('selected')
	})

	const titleEl = document.getElementById('title')
	const versionEl = document.getElementById('version-text')
	if (titleEl) titleEl.textContent = PAGE_TITLES[page]
	if (versionEl) versionEl.style.display = page === 'home' ? 'inline' : 'none'

	document.getElementById('back-btn')?.classList.toggle('show', page === 'logs')
	document.getElementById('open-logs-btn')?.classList.toggle('show', page === 'home')
	document.getElementById('apply-fab')?.classList.toggle('show', page === 'toggles' || page === 'custom')
	document.getElementById('copy-logs-btn')?.classList.toggle('show', page === 'logs')
	document.getElementById('save-logs-btn')?.classList.toggle('show', page === 'logs')

	if (page === 'logs' && !logsLoadedOnce) {
		loadLogs()
	}
}

// NoMount binary & Serialized Config I/O

async function getNmBin() {
	if (resolvedNmBin) return resolvedNmBin
	const res = await exec(
		`if [ -x ${NM_BIN} ]; then echo ${NM_BIN}; elif [ -x ${NM_BIN_UPDATE} ]; then echo ${NM_BIN_UPDATE}; fi`,
	)
	const found = res.errno === 0 ? res.stdout.trim() : ''
	if (found) resolvedNmBin = found
	return found || NM_BIN
}

function enqueueConfigWrite(task) {
	configWriteChain = configWriteChain.then(task).catch(() => ({ errno: 1, stdout: '', stderr: 'Write error' }))
	return configWriteChain
}

function updateConfig(key, value) {
	const valStr = String(value).replace(/[\r\n]/g, '')
	configState[key] = valStr
	return enqueueConfigWrite(async () => {
		const safeSedVal = valStr.replace(/[&|\\]/g, '\\$&')
		const sedExpr = shellQuote(`s|^${key}=.*|${key}=${safeSedVal}|`)
		const cmd = [
			`mkdir -p ${PERSISTENT_DIR}`,
			`if grep -q "^${key}=" ${PERSISTENT_DIR}/config.sh 2>/dev/null; then`,
			`  if sed ${sedExpr} ${PERSISTENT_DIR}/config.sh > ${PERSISTENT_DIR}/config.sh.tmp; then`,
			`    mv -f ${PERSISTENT_DIR}/config.sh.tmp ${PERSISTENT_DIR}/config.sh`,
			`  else`,
			`    rm -f ${PERSISTENT_DIR}/config.sh.tmp; exit 1`,
			`  fi`,
			`else`,
			`  [ -s ${PERSISTENT_DIR}/config.sh ] && [ -n "$(tail -c 1 ${PERSISTENT_DIR}/config.sh 2>/dev/null)" ] && printf '\\n' >> ${PERSISTENT_DIR}/config.sh`,
			`  printf '%s=%s\\n' ${shellQuote(key)} ${shellQuote(valStr)} >> ${PERSISTENT_DIR}/config.sh`,
			`fi`,
		].join('\n')
		const res = await exec(cmd)
		if (res.errno !== 0) showPrompt('Failed to save config', false)
		return res
	})
}

function updateQuotedConfig(key, value) {
	const cleaned = String(value).replace(/['\r\n]/g, '')
	configState[key] = cleaned
	return enqueueConfigWrite(async () => {
		const safeSedVal = cleaned.replace(/[&|\\]/g, '\\$&')
		const sedExpr = shellQuote(`s|^${key}=.*|${key}='${safeSedVal}'|`)
		const cmd = [
			`mkdir -p ${PERSISTENT_DIR}`,
			`if grep -q "^${key}=" ${PERSISTENT_DIR}/config.sh 2>/dev/null; then`,
			`  if sed ${sedExpr} ${PERSISTENT_DIR}/config.sh > ${PERSISTENT_DIR}/config.sh.tmp; then`,
			`    mv -f ${PERSISTENT_DIR}/config.sh.tmp ${PERSISTENT_DIR}/config.sh`,
			`  else`,
			`    rm -f ${PERSISTENT_DIR}/config.sh.tmp; exit 1`,
			`  fi`,
			`else`,
			`  [ -s ${PERSISTENT_DIR}/config.sh ] && [ -n "$(tail -c 1 ${PERSISTENT_DIR}/config.sh 2>/dev/null)" ] && printf '\\n' >> ${PERSISTENT_DIR}/config.sh`,
			`  printf "%s='%s'\\n" ${shellQuote(key)} ${shellQuote(cleaned)} >> ${PERSISTENT_DIR}/config.sh`,
			`fi`,
		].join('\n')
		const res = await exec(cmd)
		if (res.errno !== 0) showPrompt('Failed to save config', false)
		return res
	})
}

function parseConfigOutput(stdout) {
	const out = { ...DEFAULT_CONFIG }
	for (const line of stdout.split(/\r?\n/)) {
		const trimmed = line.trim()
		if (!trimmed || trimmed.startsWith('#') || !trimmed.includes('=')) continue
		const eqIdx = trimmed.indexOf('=')
		const key = trimmed.slice(0, eqIdx).trim()
		const val = trimmed
			.slice(eqIdx + 1)
			.trim()
			.replace(/^'(.*)'$|^"(.*)"$/, '$1$2')
		if (key) out[key] = val
	}
	return out
}

// Home — Status & Active Whiteout Rules

async function loadModuleVersion() {
	const versionEl = document.getElementById('version-text')
	if (!versionEl) return
	const res = await exec(`grep "^version=" ${MODDIR}/module.prop 2>/dev/null | head -n 1 | cut -d'=' -f2`)
	const ver = res.errno === 0 ? res.stdout.trim() : ''
	if (ver) versionEl.textContent = ver
}

async function loadInstalledApps() {
	if (installedAppsCache) return installedAppsCache
	if (appsLoadingPromise) return appsLoadingPromise

	const includeSecondary = configState.config_include_secondary_users === '1'

	appsLoadingPromise = (async () => {
		try {
			const byPkg = new Map()
			const nextUidLabelMap = new Map()
			const addEntry = (packageName, appLabel, uid) => {
				if (!packageName || Number.isNaN(uid)) return
				const userId = Math.floor(uid / 100000)
				const existing = byPkg.get(packageName)
				const resolvedLabel =
					existing && existing.appLabel !== packageName ? existing.appLabel : appLabel || packageName
				if (existing) {
					if (appLabel && appLabel !== packageName && existing.appLabel === packageName) {
						existing.appLabel = appLabel
					}
					if (!existing.uids.includes(uid)) existing.uids.push(uid)
				} else {
					byPkg.set(packageName, {
						uid,
						uids: [uid],
						packageName,
						appLabel: resolvedLabel,
					})
				}
				const badgeLabel = userId > 0 ? `${resolvedLabel} (U${userId})` : resolvedLabel
				if (!nextUidLabelMap.has(uid)) {
					nextUidLabelMap.set(uid, badgeLabel)
				}
			}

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
								addEntry(info.packageName, info.appLabel || info.packageName, uid)
							}
						}
					} catch {
						// fallback below
					}
				}
			} catch {
				// fallback below
			}

			if (byPkg.size === 0) {
				const res = await exec('cmd package list packages -3 -U 2>/dev/null || pm list packages -3 -U 2>/dev/null')
				if (res.errno === 0 && res.stdout) {
					for (const line of res.stdout.split(/\r?\n/)) {
						const match = line.match(/^package:(\S+)\s+uid:([\d,]+)/)
						if (match) {
							for (const uStr of match[2].split(',')) {
								const uid = Number(uStr)
								if (!Number.isNaN(uid)) {
									addEntry(match[1], match[1], uid)
								}
							}
						}
					}
				}
			}

			if (includeSecondary) {
				const usersRes = await exec('cmd user list 2>/dev/null || pm list users 2>/dev/null')
				const secondaryUsers = []
				if (usersRes.errno === 0 && usersRes.stdout) {
					const seenU = new Set()
					for (const line of usersRes.stdout.split(/\r?\n/)) {
						const m = line.match(/UserInfo\{(\d+):/)
						if (m) {
							const u = Number(m[1])
							if (u > 0 && !seenU.has(u)) {
								seenU.add(u)
								secondaryUsers.push(u)
							}
						}
					}
				}
				if (secondaryUsers.length > 0) {
					const uList = secondaryUsers.join(' ')
					const secRes = await exec(
						`for u in ${uList}; do cmd package list packages --user "$u" -3 -U 2>/dev/null || pm list packages --user "$u" -3 -U 2>/dev/null; done; true`,
					)
					if (secRes.errno === 0 && secRes.stdout) {
						for (const line of secRes.stdout.split(/\r?\n/)) {
							const match = line.match(/^package:(\S+)\s+uid:([\d,]+)/)
							if (match) {
								for (const uStr of match[2].split(',')) {
									const uid = Number(uStr)
									if (!Number.isNaN(uid)) {
										addEntry(match[1], match[1], uid)
									}
								}
							}
						}
					}
				}
			}

			const apps = Array.from(byPkg.values())
			for (const app of apps) {
				app.uids.sort((a, b) => a - b)
				app.uid = app.uids[0]
			}
			apps.sort((a, b) => a.appLabel.localeCompare(b.appLabel))
			uidLabelMap = nextUidLabelMap

			// only cache if include_secondary_users did not change mid-flight
			if (apps.length > 0 && (configState.config_include_secondary_users === '1') === includeSecondary) {
				installedAppsCache = apps
			}
			return apps
		} finally {
			appsLoadingPromise = null
		}
	})()

	return appsLoadingPromise
}

function formatRuleUidBadge(rule) {
	const hasRange = typeof rule.uid === 'number' || typeof rule.uid_end === 'number'
	if (!hasRange) return 'All UIDs'

	const start = rule.uid ?? 0
	const end = rule.uid_end ?? 0
	if ((start === 0 && end === 4294967295) || (start === 0 && end === 0)) {
		return 'All UIDs'
	}
	if (start === end) {
		const label = uidLabelMap.get(start)
		return label ? `UID ${start} (${label})` : `UID ${start}`
	}
	return `UID ${start}-${end}`
}

function buildDeleteRuleCmd(nmBin, rule) {
	const args = [nmBin, 'rule', 'del']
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

function createRuleRowElement(rule) {
	const row = document.createElement('div')
	row.className = 'rule-item'

	const info = document.createElement('div')
	info.className = 'rule-info'

	const pathEl = document.createElement('span')
	pathEl.className = 'rule-path'
	pathEl.textContent = rule.virtual || ''
	info.appendChild(pathEl)

	if (!rule.whiteout && rule.real) {
		const targetEl = document.createElement('span')
		targetEl.className = 'rule-redirect-target'
		targetEl.textContent = `→ ${rule.real}`
		info.appendChild(targetEl)
	}

	const badges = document.createElement('div')
	badges.className = 'rule-badges'

	const uidBadge = document.createElement('span')
	uidBadge.className = 'rule-badge'
	uidBadge.textContent = formatRuleUidBadge(rule)
	badges.appendChild(uidBadge)

	const parts = ruleToAppliedParts(rule)
	const isGlobalRule =
		(rule.uid ?? 0) === 0 && ((rule.uid_end ?? 0) === 0 || (rule.uid_end ?? 0) === 4294967295) && !rule.deny_start
	const rpath = (rule.real || '').replace(/(.+?)\/+$/, '$1')
	const isConvertedMount = !rule.whiteout && isGlobalRule && Boolean(rpath) && convertedMounts.get(parts.vpath) === rpath

	if (!rule.whiteout) {
		const typeBadge = document.createElement('span')
		typeBadge.className = 'rule-badge rule-badge--redirect'
		typeBadge.textContent = isConvertedMount ? 'Converted' : 'Redirect'
		badges.appendChild(typeBadge)
	}

	if (rule.deny_start) {
		const exclBadge = document.createElement('span')
		exclBadge.className = 'rule-badge rule-badge--excl'
		const excl = rule.deny_start === rule.deny_end ? `${rule.deny_start}` : `${rule.deny_start}-${rule.deny_end}`
		exclBadge.textContent = `excl ${excl}`
		badges.appendChild(exclBadge)
	}

	info.appendChild(badges)
	row.appendChild(info)

	const delBtn = document.createElement('button')
	delBtn.type = 'button'
	delBtn.className = 'remove-btn ripple-host'
	delBtn.title = isConvertedMount ? 'Revert converted mount' : 'Delete rule'
	delBtn.setAttribute('aria-label', `${isConvertedMount ? 'Revert converted mount' : 'Delete rule'} ${rule.virtual}`)
	delBtn.innerHTML = isConvertedMount
		? '<svg viewBox="0 -960 960 960" aria-hidden="true"><path d="M280-200v-80h284q63 0 109.5-40T720-420q0-60-46.5-100T564-560H312l104 104-56 56-200-200 200-200 56 56-104 104h252q97 0 166.5 63T800-420q0 94-69.5 157T564-200H280Z"/></svg>'
		: '<svg viewBox="0 -960 960 960" aria-hidden="true"><path d="M280-120q-33 0-56.5-23.5T200-200v-520h-40v-80h200v-40h240v40h200v80h-40v520q0 33-23.5 56.5T680-120H280Zm400-600H280v520h400v-520ZM360-280h80v-360h-80v360Zm160 0h80v-360h-80v360Z"/></svg>'

	delBtn.addEventListener('click', async () => {
		delBtn.disabled = true
		if (isConvertedMount) {
			const res = await exec(
				`( NMFH_MANUAL_RUN=1; [ -f ${PERSISTENT_DIR}/config.sh ] && . ${PERSISTENT_DIR}/config.sh; MODDIR=${MODDIR} . ${MODDIR}/utils.sh && nmfh_acquire_lock 10 || exit 1; trap 'nmfh_release_lock' EXIT; rc=0; nmfh_revert_converted_mount ${shellQuote(parts.vpath)} || rc=1; nmfh_update_description; exit $rc )`,
			)
			await Promise.all([refreshStatusAndRules(), loadLogs()])
			if (res.errno === 0) {
				showPrompt(`Reverted ${rule.virtual}`)
			} else {
				delBtn.disabled = false
				showPrompt(res.stderr || 'Failed to revert mount', false)
			}
			return
		}
		const nmBin = await getNmBin()
		const res = await exec(buildDeleteRuleCmd(nmBin, rule))
		if (res.errno === 0) {
			await exec(
				`MODDIR=${MODDIR} . ${MODDIR}/utils.sh && nmfh_unrecord_rule ${shellQuote(parts.mode)} ${shellQuote(parts.uid)} ${shellQuote(parts.excl)} ${shellQuote(parts.vpath)} && nmfh_update_description`,
			)
			showPrompt(`Removed ${rule.virtual}`)
			await refreshStatusAndRules()
		} else {
			delBtn.disabled = false
			showPrompt(res.stderr || 'Failed to delete rule', false)
		}
	})

	row.appendChild(delBtn)
	return row
}

function appendNextRulesBatch() {
	const listEl = document.getElementById('active-rules-list')
	if (!listEl || renderedRulesCount >= filteredRules.length) return

	const fragment = document.createDocumentFragment()
	const end = Math.min(renderedRulesCount + RULES_BATCH_SIZE, filteredRules.length)
	for (let i = renderedRulesCount; i < end; i++) {
		fragment.appendChild(createRuleRowElement(filteredRules[i]))
	}
	listEl.appendChild(fragment)
	renderedRulesCount = end
}

function renderActiveRules() {
	const listEl = document.getElementById('active-rules-list')
	const countEl = document.getElementById('rules-count')
	const whiteoutTabCount = document.getElementById('tab-whiteout-count')
	const redirectTabCount = document.getElementById('tab-redirect-count')
	if (!listEl) return

	if (whiteoutTabCount) whiteoutTabCount.textContent = String(whiteoutRules.length)
	if (redirectTabCount) redirectTabCount.textContent = String(redirectRules.length)

	if (countEl) countEl.textContent = String(whiteoutRules.length + redirectRules.length)

	const sourceList = activeRuleTab === 'redirect' ? redirectRules : whiteoutRules

	const q = ruleSearchQuery.trim().toLowerCase()
	filteredRules = sourceList.filter((rule) => {
		if (!q) return true
		const vpath = (rule.virtual || '').toLowerCase()
		const rpath = (rule.real || '').toLowerCase()
		const badge = formatRuleUidBadge(rule).toLowerCase()
		return vpath.includes(q) || rpath.includes(q) || badge.includes(q)
	})

	listEl.replaceChildren()
	listEl.scrollTop = 0
	renderedRulesCount = 0

	if (filteredRules.length === 0) {
		const empty = document.createElement('div')
		empty.className = 'empty-state'
		const label =
			sourceList.length === 0
				? activeRuleTab === 'redirect'
					? 'No active NMFH redirect rules.'
					: 'No active NMFH whiteout rules.'
				: 'No matching rules found.'
    empty.textContent = label
		listEl.appendChild(empty)
		return
	}

	appendNextRulesBatch()
}

function ruleToAppliedParts(r) {
	const uid = r.uid ?? 0
	const end = r.uid_end ?? uid
	let mode = 'range'
	let uidArg = `${uid}-${end}`
	if (uid === 0 && (end === 0 || end === 4294967295)) {
		mode = 'range'
		uidArg = 'all'
	} else if (uid === end) {
		mode = 'uid'
		uidArg = String(uid)
	}
	const excl = r.deny_start ? `${r.deny_start}-${r.deny_end || r.deny_start}` : '-'
	const vpath = (r.virtual || '').replace(/(.+?)\/+$/, '$1')
	return { mode, uid: uidArg, excl, vpath }
}

function matchesAppliedSet(appliedSet, r) {
	const p = ruleToAppliedParts(r)
	const vpath = p.vpath
	if (appliedSet.has(`${p.mode} ${p.uid} ${p.excl} ${vpath}`)) return true
	// global/default rule forms
	if ((r.uid ?? 0) === 0 && ((r.uid_end ?? 0) === 0 || (r.uid_end ?? 0) === 4294967295) && !r.deny_start) {
		const rpath = (r.real || '').replace(/(.+?)\/+$/, '$1')
		if (!r.whiteout && rpath && convertedMounts.get(vpath) === rpath) return true
		if (appliedSet.has(`default - - ${vpath}`)) return true
		if (appliedSet.has(`range all - ${vpath}`)) return true
		if (appliedSet.has(`uid 0 - ${vpath}`)) return true
	}
	if ((r.uid ?? 0) === 0 && (r.uid_end ?? 0) === 0) {
		return appliedSet.has(`uid 0 ${p.excl} ${vpath}`)
	}
	return false
}

let activeRefreshPromise = null
let pendingRefresh = false
let pendingRefreshFeedback = false

function refreshStatusAndRules(showFeedback = false) {
	if (activeRefreshPromise) {
		pendingRefresh = true
		pendingRefreshFeedback = pendingRefreshFeedback || showFeedback
		return activeRefreshPromise
	}

	const refreshBtn = document.getElementById('refresh-rules-btn')
	refreshBtn?.classList.add('spinning')

	activeRefreshPromise = (async () => {
		let feedback = showFeedback
		try {
			do {
				pendingRefresh = false
				pendingRefreshFeedback = false

				const nmBin = await getNmBin()
				const [verRes, listRes, appliedRes, convertedRes, savedBootRes, curBootRes] = await Promise.all([
					exec(`${nmBin} version`),
					exec(`${nmBin} rule list --json`),
					exec(`cat ${PERSISTENT_DIR}/.applied_rules 2>/dev/null`),
					exec(`cat ${PERSISTENT_DIR}/.converted_mounts 2>/dev/null`),
					exec(`cat ${PERSISTENT_DIR}/.boot_id 2>/dev/null`),
					exec(
						'cat /proc/sys/kernel/random/boot_id 2>/dev/null || awk \'$1 == "btime" && $2 != "" { print "fallback-" $2; exit }\' /proc/stat 2>/dev/null',
					),
				])
				const appliedSet = new Set(
					(appliedRes.errno === 0 ? appliedRes.stdout : '')
						.split(/\r?\n/)
						.map((l) => l.trim().replace(/^range (\d+)-\1 /, 'uid $1 ').replace(/(.+?)\/+$/, '$1'))
						.filter(Boolean),
				)
				const curBootId = curBootRes.errno === 0 ? curBootRes.stdout.trim() : ''
				const savedBootId = savedBootRes.errno === 0 ? savedBootRes.stdout.trim() : ''
				const convertedBootValid = !curBootId || (Boolean(savedBootId) && savedBootId === curBootId)
				convertedMounts = new Map(
					convertedBootValid
						? (convertedRes.errno === 0 ? convertedRes.stdout : '')
								.split(/\r?\n/)
								.map((l) => l.replace(/\r$/, '').split('\t'))
								.filter((cols) => cols.length >= 2 && cols[0] && cols[1])
								.map((cols) => [cols[0].replace(/(.+?)\/+$/, '$1'), cols[1].replace(/(.+?)\/+$/, '$1')])
						: [],
				)

				const rawVer = verRes.errno === 0 ? verRes.stdout.trim().split(/\r?\n/)[0] : ''
				const verNum = parseInt(rawVer, 10)
				const supported = Boolean(rawVer && !Number.isNaN(verNum) && verNum >= 22)

				if (listRes.errno === 0 && listRes.stdout.trim()) {
					try {
						const parsed = JSON.parse(listRes.stdout)
						if (Array.isArray(parsed)) {
							whiteoutRules = parsed.filter((r) => Boolean(r.whiteout) && matchesAppliedSet(appliedSet, r))
							redirectRules = parsed.filter(
								(r) =>
									!r.whiteout && !r.virtual_dir && typeof r.real === 'string' && matchesAppliedSet(appliedSet, r),
							)
						} else {
							whiteoutRules = []
							redirectRules = []
						}
					} catch {
						whiteoutRules = []
						redirectRules = []
					}
				} else {
					whiteoutRules = []
					redirectRules = []
				}

				// Update Status Card
				const statusBox = document.getElementById('status-box')
				const statusChip = document.getElementById('status-chip')
				const statusText = document.getElementById('status-text')

				statusBox?.classList.toggle('is-error', !supported)
				statusChip?.classList.toggle('status-chip--ok', supported)
				statusChip?.classList.toggle('status-chip--error', !supported)

				if (supported) {
					if (statusChip) statusChip.textContent = 'Active'
					if (statusText) statusText.textContent = `NoMount v${rawVer}`
				} else {
					if (statusChip) statusChip.textContent = 'Inactive'
					if (statusText) {
						statusText.textContent = rawVer ? `NoMount v${rawVer} (requires v22+)` : 'NoMount unavailable'
					}
				}
				renderActiveRules()

				// lazily resolve app labels ONLY if any rule targets a single user-app UID
				const hasSingleUserUid = [...whiteoutRules, ...redirectRules].some(
					(r) => typeof r.uid === 'number' && r.uid === r.uid_end && r.uid >= 10000,
				)
				if (hasSingleUserUid && !installedAppsCache) {
					loadInstalledApps()
						.then(() => renderActiveRules())
						.catch(() => {})
				}

				if (feedback) showPrompt('Refreshed')
				feedback = pendingRefreshFeedback
			} while (pendingRefresh)
		} finally {
			activeRefreshPromise = null
			refreshBtn?.classList.remove('spinning')
		}
	})()

	return activeRefreshPromise
}

// Toggles, Scopes, App Picker, Custom Whiteouts, Apply & Reset

function updateScopeGroupUI(group, allUserApps) {
	const subEl = document.getElementById(group.subId)
	const fieldEl = document.getElementById(group.fieldId)

	if (allUserApps) {
		if (subEl) {
			subEl.textContent = 'Working as Blacklist mode, rules apply to all user apps, excluding apps below'
		}
		if (fieldEl) fieldEl.placeholder = "Excluded apps' package name / UIDs / ranges"
	} else {
		if (subEl) {
			subEl.textContent = 'Working as Whitelist mode, rules only apply to apps listed below'
		}
		if (fieldEl) fieldEl.placeholder = "Target apps' package name / UIDs / ranges"
	}
}

function validateTargetSpecList(raw) {
	const tokens = raw
		.split(/[\s,]+/)
		.map((t) => t.trim())
		.filter(Boolean)

	for (const token of tokens) {
		if (/^\d+$/.test(token)) continue
		if (/^\d+-\d+$/.test(token)) {
			const [lo, hi] = token.split('-').map(Number)
			if (lo <= hi) continue
		}
		if (PKG_NAME_RE.test(token)) continue
		return { valid: false, invalidToken: token, normalized: '', display: '' }
	}

	return { valid: true, invalidToken: '', normalized: tokens.join(','), display: tokens.join('\n') }
}

async function loadConfigIntoUI() {
	const prevSecondary = configState.config_include_secondary_users
	await exec(`MODDIR=${MODDIR} . ${MODDIR}/utils.sh && nmfh_ensure_config`)
	const result = await exec(`cat ${PERSISTENT_DIR}/config.sh`)
	if (result.errno !== 0) {
		configState = { ...DEFAULT_CONFIG }
	} else {
		configState = parseConfigOutput(result.stdout)
	}
	if (configState.config_include_secondary_users !== prevSecondary) {
		installedAppsCache = null
		if (
			configState.config_include_secondary_users === '1' &&
			[...whiteoutRules, ...redirectRules].some((r) => typeof r.uid === 'number' && r.uid === r.uid_end && r.uid >= 100000)
		) {
			loadInstalledApps()
				.then(() => renderActiveRules())
				.catch(() => {})
		}
	}

	const scopeSwitchIds = new Set(SCOPE_GROUPS.map((g) => g.switchId))

	for (const group of SCOPE_GROUPS) {
		const field = document.getElementById(group.fieldId)
		if (field) {
			field.value = (configState[group.uidConfigKey] || '')
				.split(/[\s,]+/)
				.map((t) => t.trim())
				.filter(Boolean)
				.join('\n')
		}
	}

	for (const id of TOGGLE_IDS) {
		const input = document.getElementById(id)
		if (!input) continue
		const key = `config_${id}`
		const val = configState[key] ?? DEFAULT_CONFIG[key] ?? '0'
		if (scopeSwitchIds.has(id)) {
			input.checked = val !== '0'
		} else {
			input.checked = parseInt(val, 10) === 1
		}
	}

	for (const group of SCOPE_GROUPS) {
		const val = configState[`config_${group.switchId}`] ?? '1'
		updateScopeGroupUI(group, val !== '0')
	}
}

function setupToggleListeners() {
	// Make entire .list-item row toggle its switch cleanly
	document.querySelectorAll('.list-item[data-switch]').forEach((row) => {
		const switchId = row.dataset.switch
		const input = document.getElementById(switchId)
		if (!input) return

		row.addEventListener('click', (e) => {
			// if clicked directly on the label/checkbox, let native checkbox change handle it
			if (e.target.closest('.m3-switch')) return
			input.checked = !input.checked
			input.dispatchEvent(new Event('change', { bubbles: true }))
		})

		input.addEventListener('change', () => {
			const enabled = input.checked
			updateConfig(`config_${switchId}`, enabled ? 1 : 0)

			if (switchId === 'include_secondary_users') {
				installedAppsCache = null
			}

			const group = SCOPE_GROUPS.find((g) => g.switchId === switchId)
			if (group) updateScopeGroupUI(group, enabled)
		})
	})

	// Scope Save buttons
	for (const group of SCOPE_GROUPS) {
		document.getElementById(group.saveBtnId)?.addEventListener('click', async () => {
			await saveScopeGroup(group, true)
		})
	}
}

async function saveScopeGroup(group, notify = false) {
	const field = document.getElementById(group.fieldId)
	if (!field) return true
	const check = validateTargetSpecList(field.value || '')
	if (!check.valid) {
		showPrompt(`Invalid target: ${check.invalidToken}`, false)
		return false
	}
	field.value = check.display
	const res = await updateQuotedConfig(group.uidConfigKey, check.normalized)
	if (res.errno === 0) {
		const sw = document.getElementById(group.switchId)
		updateScopeGroupUI(group, sw ? sw.checked : true)
		if (notify) showPrompt(check.normalized ? `Saved: ${check.normalized}` : 'Cleared targets')
		return true
	}
	return false
}

async function loadCustomWhiteouts() {
	const field = document.getElementById('custom_whiteout_text_field')
	if (!field) return
	const res = await exec(`cat ${PERSISTENT_DIR}/custom_whiteout.txt 2>/dev/null`)
	field.value = res.errno === 0 ? res.stdout : ''
}

async function saveCustomWhiteouts(notify = false) {
	const field = document.getElementById('custom_whiteout_text_field')
	if (!field) return true
	const normalized = (field.value || '')
		.replace(/\r\n?/g, '\n')
		.replace(/^([ \t]*["']?)\/sdcard(?=\/|["'\s]|$)/gm, '$1/storage/emulated/0')
	field.value = normalized

	const writeCmd =
		normalized.trim() === ''
			? `mkdir -p ${PERSISTENT_DIR} && : > ${PERSISTENT_DIR}/custom_whiteout.txt`
			: `mkdir -p ${PERSISTENT_DIR} && printf '%s\\n' ${shellQuote(normalized)} > ${PERSISTENT_DIR}/custom_whiteout.txt.tmp && mv -f ${PERSISTENT_DIR}/custom_whiteout.txt.tmp ${PERSISTENT_DIR}/custom_whiteout.txt`

	const res = await exec(writeCmd)
	if (res.errno !== 0) {
		showPrompt(res.stderr || 'Failed to save custom whiteouts', false)
		return false
	}
	if (notify) showPrompt('Custom whiteouts saved')
	return true
}

function setupAppPicker() {
	const dialog = document.getElementById('app-picker-dialog')
	const listEl = document.getElementById('app-picker-list')
	const searchEl = document.getElementById('app-picker-search')
	const cancelBtn = document.getElementById('app-picker-cancel')
	const confirmBtn = document.getElementById('app-picker-confirm')
	if (!dialog || !listEl || !searchEl) return

	let activeGroup = null
	let selectedPkgs = new Set()
	let preservedTokens = []

	function renderApps(apps, query = '') {
		const q = query.trim().toLowerCase()
		const filtered = apps.filter(
			(a) =>
				!q ||
				a.appLabel.toLowerCase().includes(q) ||
				a.packageName.toLowerCase().includes(q) ||
				(a.uids || [a.uid]).some((u) => String(u).includes(q)),
		)

		listEl.replaceChildren()
		if (filtered.length === 0) {
			const empty = document.createElement('div')
			empty.className = 'empty-state'
			empty.textContent = 'No matching apps.'
			listEl.appendChild(empty)
			return
		}

		const frag = document.createDocumentFragment()
		for (const app of filtered) {
			const item = document.createElement('label')
			item.className = 'app-picker-item'

			const cb = document.createElement('input')
			cb.type = 'checkbox'
			cb.checked = selectedPkgs.has(app.packageName)
			cb.addEventListener('change', () => {
				if (cb.checked) selectedPkgs.add(app.packageName)
				else selectedPkgs.delete(app.packageName)
			})

			const info = document.createElement('div')
			info.className = 'app-picker-info'

			const nameEl = document.createElement('span')
			nameEl.className = 'app-picker-name'
			nameEl.textContent = app.appLabel

			const pkgEl = document.createElement('span')
			pkgEl.className = 'app-picker-pkg'
			const uidList = (app.uids || [app.uid]).map((u) => {
				const userId = Math.floor(u / 100000)
				return userId > 0 ? `${u} (U${userId})` : String(u)
			})
			pkgEl.textContent = `${app.packageName} • UID ${uidList.join(', ')}`

			info.appendChild(nameEl)
			info.appendChild(pkgEl)
			item.appendChild(cb)
			item.appendChild(info)
			frag.appendChild(item)
		}
		listEl.appendChild(frag)
	}

	for (const group of SCOPE_GROUPS) {
		document.getElementById(group.pickBtnId)?.addEventListener('click', async () => {
			activeGroup = group
			const existing = (document.getElementById(group.fieldId)?.value || '')
				.split(/[\s,]+/)
				.map((t) => t.trim())
				.filter(Boolean)

			selectedPkgs = new Set()
			const preservedSet = new Set()
			for (const tok of existing) {
				if (PKG_NAME_RE.test(tok)) selectedPkgs.add(tok)
				else preservedSet.add(tok)
			}
			preservedTokens = Array.from(preservedSet)

			searchEl.value = ''
			listEl.innerHTML = '<div class="empty-state"><span>Loading apps...</span></div>'
			dialog.showModal()

			const apps = await loadInstalledApps()
			if (dialog.open && activeGroup === group) {
				renderApps(apps)
			}
		})
	}

	searchEl.addEventListener(
		'input',
		debounce(() => {
			if (installedAppsCache) renderApps(installedAppsCache, searchEl.value)
		}, 120),
	)

	cancelBtn?.addEventListener('click', () => dialog.close())

	confirmBtn?.addEventListener('click', async () => {
		if (!activeGroup) return
		const combined = [...preservedTokens, ...Array.from(selectedPkgs).sort()]
		const check = validateTargetSpecList(combined.join(','))
		if (!check.valid) {
			showPrompt(`Invalid target: ${check.invalidToken}`, false)
			return
		}
		const field = document.getElementById(activeGroup.fieldId)
		if (field) field.value = check.display
		dialog.close()

		const res = await updateQuotedConfig(activeGroup.uidConfigKey, check.normalized)
		if (res.errno === 0) {
			const sw = document.getElementById(activeGroup.switchId)
			updateScopeGroupUI(activeGroup, sw ? sw.checked : true)
			if (!check.normalized) {
				showPrompt('Cleared targets')
			} else if (preservedTokens.length > 0) {
				showPrompt(`Saved ${combined.length} target(s)`)
			} else {
				showPrompt(`Saved ${selectedPkgs.size} app(s)`)
			}
		}
	})
}

async function resetOptionsConfig() {
	installedAppsCache = null
	const logsInput = document.getElementById('nmfh_logs')
	const prevLogs = logsInput
		? logsInput.checked
			? '1'
			: '0'
		: (configState.config_nmfh_logs ?? DEFAULT_CONFIG.config_nmfh_logs)

	const cpRes = await enqueueConfigWrite(() =>
		exec(`mkdir -p ${PERSISTENT_DIR} && cp -f ${MODDIR}/config.sh ${PERSISTENT_DIR}/config.sh`),
	)
	if (cpRes.errno !== 0) return cpRes

	if (prevLogs !== DEFAULT_CONFIG.config_nmfh_logs) {
		return updateConfig('config_nmfh_logs', prevLogs)
	}
	return cpRes
}

async function resetCustomWhiteouts() {
	const res = await exec(`mkdir -p ${PERSISTENT_DIR} && : > ${PERSISTENT_DIR}/custom_whiteout.txt`)
	if (res.errno === 0) {
		const field = document.getElementById('custom_whiteout_text_field')
		if (field) field.value = ''
	}
	return res
}

function setupApplyAndReset() {
	const applyBtn = document.getElementById('apply-btn')
	const resetBtn = document.getElementById('reset-btn')
	const resetDialog = document.getElementById('reset-dialog')
	const resetOptConfig = document.getElementById('reset-opt-config')
	const resetOptCustom = document.getElementById('reset-opt-custom')
	const resetCancelBtn = document.getElementById('reset-cancel-btn')
	const resetConfirmBtn = document.getElementById('reset-confirm-btn')

	document.getElementById('custom_rules_save_btn')?.addEventListener('click', () => saveCustomWhiteouts(true))

	applyBtn?.addEventListener('click', async () => {
		if (applyBtn.disabled) return

		// Persist any unsaved scope fields & custom whiteouts before applying
		for (const group of SCOPE_GROUPS) {
			const ok = await saveScopeGroup(group, false)
			if (!ok) return
		}
		const savedCustom = await saveCustomWhiteouts(false)
		if (!savedCustom) return

		const origHtml = applyBtn.innerHTML
		applyBtn.disabled = true
		applyBtn.innerHTML = '<span class="btn-spinner"></span><span>Applying...</span>'

		try {
			// Ensure all queued toggle writes finish before boot-completed.sh reads config.sh
			await configWriteChain
			const res = await exec(`NMFH_MANUAL_RUN=1 sh ${MODDIR}/boot-completed.sh`)
			await Promise.all([refreshStatusAndRules(false), loadLogs()])
			if (res.errno === 0) {
				const totalRules = whiteoutRules.length + redirectRules.length
				showPrompt(`Applied (${totalRules} rules)`)
			} else {
				showPrompt(res.stderr?.trim() || 'Apply failed — check NoMount status & Logs', false, 3200)
			}
		} finally {
			applyBtn.disabled = false
			applyBtn.innerHTML = origHtml
		}
	})

	const syncResetConfirmState = () => {
		if (!resetConfirmBtn) return
		resetConfirmBtn.disabled = !(resetOptConfig?.checked || resetOptCustom?.checked)
	}

	resetOptConfig?.addEventListener('change', syncResetConfirmState)
	resetOptCustom?.addEventListener('change', syncResetConfirmState)

	resetBtn?.addEventListener('click', () => {
		if (resetOptConfig) resetOptConfig.checked = true
		if (resetOptCustom) resetOptCustom.checked = false
		syncResetConfirmState()
		resetDialog?.showModal()
	})
	resetCancelBtn?.addEventListener('click', () => resetDialog?.close())
	resetConfirmBtn?.addEventListener('click', async () => {
		const doOptions = Boolean(resetOptConfig?.checked)
		const doCustom = Boolean(resetOptCustom?.checked)
		if (!doOptions && !doCustom) return

		resetDialog?.close()

		if (doOptions) {
			const res = await resetOptionsConfig()
			if (res.errno !== 0) {
				showPrompt(res.stderr || 'Failed to reset options', false)
				return
			}
			await loadConfigIntoUI()
		}

		if (doCustom) {
			const res = await resetCustomWhiteouts()
			if (res.errno !== 0) {
				showPrompt(res.stderr || 'Failed to clear custom whiteouts', false)
				return
			}
		}

		if (doOptions && doCustom) {
			showPrompt('Options & custom whiteouts reset, press Apply to update rules')
		} else if (doOptions) {
			showPrompt('Options reset, press Apply to update rules')
		} else {
			showPrompt('Custom whiteouts cleared, press Apply to update rules')
		}
	})
}

// Logs tab

function renderLogs() {
	const container = document.getElementById('logs-output')
	const countEl = document.getElementById('logs-count')
	if (!container) return

	const q = logSearchQuery.trim().toLowerCase()
	const filtered = q ? rawLogLines.filter((line) => line.toLowerCase().includes(q)) : rawLogLines

	if (countEl) countEl.textContent = String(filtered.length)
	container.replaceChildren()

	if (filtered.length === 0) {
		container.textContent = rawLogLines.length === 0 ? 'No logs yet.' : 'No matching log lines.'
		return
	}

	const frag = document.createDocumentFragment()
	for (const line of filtered) {
		const p = document.createElement('p')
		p.className = 'log-line'

		// Parse Android logcat -v time format: "MM-DD HH:MM:SS.mmm I/nmfh ( 123): message"
		const logcatMatch = line.match(/^(\d{2}-\d{2}\s+\d{2}:\d{2}:\d{2})(?:\.\d+)?\s+[VDIWEFA]\/[^:(]+\(\s*\d+\):\s*(.*)$/)
		const msg = logcatMatch ? logcatMatch[2] : line

		if (msg.startsWith('---')) {
			p.classList.add('log-line--section')
		} else if (msg.includes('FAILED') || msg.startsWith('ERROR')) {
			p.classList.add('log-line--error')
		} else if (msg.startsWith('SKIP') || msg.startsWith('WARN')) {
			p.classList.add('log-line--warn')
		} else if (
			msg.startsWith('ok (') ||
			msg.startsWith('whiteout ') ||
			msg.startsWith('redirect ') ||
			msg.startsWith('custom whiteout ') ||
			msg.startsWith('deleted ')
		) {
			p.classList.add('log-line--ok')
		}

		if (logcatMatch) {
			const timeSpan = document.createElement('span')
			timeSpan.className = 'log-time'
			timeSpan.textContent = `[${logcatMatch[1]}]`
			p.appendChild(timeSpan)
			p.appendChild(document.createTextNode(msg))
		} else {
			p.textContent = line
		}

		frag.appendChild(p)
	}

	container.appendChild(frag)
	container.scrollTop = container.scrollHeight
}

async function loadLogs(showFeedback = false) {
	const refreshBtn = document.getElementById('refresh-logs-btn')
	refreshBtn?.classList.add('spinning')

	try {
		logsLoadedOnce = true
		const res = await exec('logcat -d -v time -t 200 -s nmfh:I 2>/dev/null | grep -v "^--------- beginning"')

		if (res.errno === 0 && res.stdout.trim()) {
			rawLogLines = res.stdout.trim().split(/\r?\n/).filter(Boolean)
		} else {
			rawLogLines = []
		}

		renderLogs()
		if (showFeedback) showPrompt('Logs refreshed')
	} finally {
		refreshBtn?.classList.remove('spinning')
	}
}

function setupLogsHandlers() {
	const searchInput = document.getElementById('logs-search')
	const clearSearchBtn = document.getElementById('logs-clear-search-btn')
	const searchBtn = document.getElementById('logs-search-btn')

	const applyFilter = () => {
		logSearchQuery = searchInput?.value || ''
		clearSearchBtn?.classList.toggle('visible', logSearchQuery.length > 0)
		renderLogs()
	}

	searchInput?.addEventListener('input', debounce(applyFilter, 120))
	searchInput?.addEventListener('keydown', (e) => {
		if (e.key === 'Enter') applyFilter()
	})
	searchBtn?.addEventListener('click', applyFilter)
	clearSearchBtn?.addEventListener('click', () => {
		if (searchInput) searchInput.value = ''
		applyFilter()
	})

	document.getElementById('refresh-logs-btn')?.addEventListener('click', () => loadLogs(true))

	document.getElementById('copy-logs-btn')?.addEventListener('click', async () => {
		if (rawLogLines.length === 0) {
			showPrompt('No logs to copy', false)
			return
		}
		const text = rawLogLines.join('\n')
		try {
			await navigator.clipboard.writeText(text)
			showPrompt('Logs copied to clipboard')
		} catch {
			const ta = document.createElement('textarea')
			ta.value = text
			ta.style.position = 'fixed'
			ta.style.opacity = '0'
			document.body.appendChild(ta)
			ta.select()
			const ok = document.execCommand('copy')
			ta.remove()
			showPrompt(ok ? 'Logs copied to clipboard' : 'Failed to copy logs', ok)
		}
	})

	document.getElementById('save-logs-btn')?.addEventListener('click', async () => {
		if (rawLogLines.length === 0) {
			showPrompt('No logs to save', false)
			return
		}
		const stamp = new Date().toISOString().replace(/[:.]/g, '-').slice(0, 19)
		const outDir = '/storage/emulated/0/Download'
		const outPath = `${outDir}/nmfh_logs_${stamp}.txt`
		const content = rawLogLines.join('\n')
		const res = await exec(`mkdir -p ${outDir} && printf '%s\\n' ${shellQuote(content)} > ${shellQuote(outPath)}`)
		if (res.errno === 0) {
			showPrompt(`Saved to Download/nmfh_logs_${stamp}.txt`)
		} else {
			showPrompt('Failed to save logs', false)
		}
	})
}

// Home Events & Dialog Backdrop Close

function setupHomeHandlers() {
	const searchInput = document.getElementById('rules-search')
	const clearBtn = document.getElementById('rules-clear-btn')
	const searchBtn = document.getElementById('rules-search-btn')
	const rulesListEl = document.getElementById('active-rules-list')

	const applyFilter = () => {
		ruleSearchQuery = searchInput?.value || ''
		clearBtn?.classList.toggle('visible', ruleSearchQuery.length > 0)
		renderActiveRules()
	}

	searchInput?.addEventListener('input', debounce(applyFilter, 120))
	searchInput?.addEventListener('keydown', (e) => {
		if (e.key === 'Enter') applyFilter()
	})
	searchBtn?.addEventListener('click', applyFilter)
	clearBtn?.addEventListener('click', () => {
		if (searchInput) searchInput.value = ''
		applyFilter()
	})

	// Infinite scroll batch loading (kang bindhosts)
	rulesListEl?.addEventListener('scroll', () => {
		if (rulesListEl.scrollTop + rulesListEl.clientHeight >= rulesListEl.scrollHeight - 160) {
			appendNextRulesBatch()
		}
	})

	document.querySelectorAll('#rule-filter-tabs .filter-chip').forEach((chip) => {
		chip.addEventListener('click', () => {
			const nextTab = chip.dataset.ruleTab
			if (!nextTab || nextTab === activeRuleTab) return
			activeRuleTab = nextTab
			document.querySelectorAll('#rule-filter-tabs .filter-chip').forEach((c) => {
				c.classList.toggle('active', c.dataset.ruleTab === activeRuleTab)
			})
			renderActiveRules()
		})
	})

	document.getElementById('refresh-rules-btn')?.addEventListener('click', () => refreshStatusAndRules(true))

	const removeRulesBtn = document.getElementById('remove-rules-btn')
	const removeRulesDialog = document.getElementById('remove-rules-dialog')
	const removeOptRules = document.getElementById('remove-opt-rules')
	const removeOptConverted = document.getElementById('remove-opt-converted')
	const removeCancelBtn = document.getElementById('remove-rules-cancel-btn')
	const removeConfirmBtn = document.getElementById('remove-rules-confirm-btn')

	const syncRemoveConfirmState = () => {
		if (!removeConfirmBtn) return
		removeConfirmBtn.disabled = !(removeOptRules?.checked || removeOptConverted?.checked)
	}

	removeOptRules?.addEventListener('change', syncRemoveConfirmState)
	removeOptConverted?.addEventListener('change', syncRemoveConfirmState)

	removeRulesBtn?.addEventListener('click', () => {
		if (removeOptRules) removeOptRules.checked = true
		if (removeOptConverted) removeOptConverted.checked = false
		syncRemoveConfirmState()
		removeRulesDialog?.showModal()
	})
	removeCancelBtn?.addEventListener('click', () => removeRulesDialog?.close())
	removeConfirmBtn?.addEventListener('click', async () => {
		const doRules = Boolean(removeOptRules?.checked)
		const doConverted = Boolean(removeOptConverted?.checked)
		if (!doRules && !doConverted) return

		removeRulesDialog?.close()
		await configWriteChain

		const steps = ['rc=0']
		if (doRules) {
			steps.push(
				`{ nmfh_cleanup_applied_rules && rm -rf ${PERSISTENT_DIR}/fake_files && mkdir -p ${PERSISTENT_DIR}/fake_files; } || rc=1`,
			)
		}
		if (doConverted) {
			steps.push('nmfh_revert_converted_mounts || rc=1')
		}
		steps.push('nmfh_update_description', 'exit $rc')

		const res = await exec(
			`( NMFH_MANUAL_RUN=1; [ -f ${PERSISTENT_DIR}/config.sh ] && . ${PERSISTENT_DIR}/config.sh; MODDIR=${MODDIR} . ${MODDIR}/utils.sh && nmfh_acquire_lock 10 || exit 1; trap 'nmfh_release_lock' EXIT; ${steps.join('; ')} )`,
		)
		await Promise.all([refreshStatusAndRules(false), loadLogs()])
		if (res.errno === 0) {
			if (doRules && doConverted) {
				showPrompt('Hiding rules removed & converted mounts reverted')
			} else if (doRules) {
				showPrompt('NMFH hiding rules removed')
			} else {
				showPrompt('Converted mounts reverted')
			}
		} else {
			showPrompt(
				res.stderr || (doConverted && !doRules ? 'Failed to revert converted mounts' : 'Failed to remove NMFH rules'),
				false,
			)
		}
	})
}

function setupDialogBackdrops() {
	document.querySelectorAll('dialog.m3-dialog').forEach((dialog) => {
		dialog.addEventListener('click', (e) => {
			if (e.target === dialog) dialog.close()
		})
	})
}



// init
document.addEventListener('DOMContentLoaded', () => {
	document.querySelectorAll('[unresolved]').forEach((el) => el.removeAttribute('unresolved'))

	checkMMRL()
	setupRipples()
	setupDialogBackdrops()
	setupHomeHandlers()
	setupToggleListeners()
	setupAppPicker()
	setupApplyAndReset()
	setupLogsHandlers()

	document.getElementById('open-logs-btn')?.addEventListener('click', () => navigate('logs'))
	document.getElementById('back-btn')?.addEventListener('click', () => navigate('home'))

	document.querySelectorAll('.bottom-bar-item').forEach((btn) => {
		btn.addEventListener('click', () => navigate(btn.dataset.page))
	})

	// Load initial state in parallel for fast startup
	Promise.all([loadModuleVersion(), loadConfigIntoUI(), loadCustomWhiteouts(), refreshStatusAndRules(false)]).catch(
		() => {},
	)
})
