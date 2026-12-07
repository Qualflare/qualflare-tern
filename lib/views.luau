--!strict
-- Views shared by the lenses and the launches block. Field names follow the
-- token API (api-service public/api/responses): lists are {items, paging}.

local ui = tern.ui
local M = {}

local DEFAULT_APP = "https://app.qualflare.com"
M.DEFAULT_APP = DEFAULT_APP
local DEFAULT_API = "https://api.qualflare.com"

-- The `app_url` setting when it is an http(s) URL with a host, trailing
-- slashes removed; else nil (unset, or a value the plugin ignores).
local function configured_app(): string?
	local v = tern.kv.get("app_url")
	if type(v) == "string" then
		local url = string.gsub(v, "/+$", "")
		for _, prefix in { "https://", "http://" } do
			if string.sub(url, 1, #prefix) == prefix and #url > #prefix then
				return url
			end
		end
	end
	return nil
end

-- The website's origin: the usable `app_url` setting, else the production
-- website.
function M.app(): string
	return configured_app() or DEFAULT_APP
end

-- `url` as `scheme://host[:port]/path`: drops the userinfo (`user:password@`,
-- up to the authority's last `@`), the query and the fragment; the path is
-- kept. qf trims spaces, Unicode ones too, off QF_API_URL and then needs it
-- to start with `http`, so all whitespace and non-ASCII bytes before the
-- scheme go first, as does ASCII whitespace at the end.
function M.redact_url(url: string): string
	url = string.match(url, "^[%s\128-\255]*(.-)%s*$") or url
	local s, r = string.match(url, "^(%a[%w+.%-]*://)(.*)$")
	local scheme: string, rest: string = s or "", r or url
	local cut = string.find(rest, "[/?#]")
	local authority = if cut then string.sub(rest, 1, cut - 1) else rest
	local tail = if cut then string.sub(rest, cut) else ""
	authority = string.match(authority, "^.*@(.*)$") or authority
	tail = string.match(tail, "^[^?#]*") or ""
	return scheme .. authority .. tail
end

-- Whether this VM already said that QF_API_URL and the website differ (host
-- and window are separate VMs, so each says it at most once).
local warned = false

-- Opens a website URL. While QF_API_URL names another endpoint than
-- production and app_url is unset or not a usable http(s) URL, the first
-- open in this VM first says the website may be the wrong one. The plugin's
-- own `qualflare-tern:` links don't come through here.
-- `cx` is any: the analyzer can't call a method on `EffectCx | WindowCx`, and
-- the two calls here (`toast`, and `open` with only a URL) are the same on
-- both. The typed overloads below are what callers see.
local function open(cx: any, url: string)
	local api = tern.getenv("QF_API_URL")
	if not warned and api ~= nil and api ~= "" and configured_app() == nil then
		local shown = M.redact_url(api)
		local trimmed = string.gsub(shown, "/+$", "")
		if trimmed ~= DEFAULT_API then
			warned = pcall(function()
				cx:toast("info", `QF_API_URL points at {shown}, but the website opens on {M.app()}`, "Set app_url in the plugin settings if that is wrong.")
			end)
		end
	end
	cx:open(url)
end
M.open = open :: ((cx: EffectCx, url: string) -> ()) & ((cx: WindowCx, url: string) -> ())

-- The dashboard slug for a `qf` identifier: the `slugs` setting, else the
-- identifier itself (the CLI README suggests naming it after the slug).
function M.slug(identifier: string): string
	local map = tern.kv.get("slugs")
	if type(map) == "table" and type(map[identifier]) == "string" then
		return map[identifier]
	end
	return identifier
end

function M.launch_url(identifier: string, seq: any): string
	return `{M.app()}/project/{M.slug(identifier)}/launches?p=launch&p.seq={seq}`
end

function M.cluster_url(identifier: string, id: any): string
	return `{M.app()}/project/{M.slug(identifier)}/clusters/{id}`
end

function M.defect_url(identifier: string, seq: any): string
	return `{M.app()}/project/{M.slug(identifier)}/defects?p=defect&p.seq={seq}`
end

-- Marks a dashboard URL the plugin itself opens, so the link route lets it
-- through to the browser instead of opening the tab again.
M.OWN = "src=tern"

function M.own(url: string): string
	return url .. (if string.find(url, "?", 1, true) then "&" else "?") .. M.OWN
end

-- The project's home page, where the website's Overview lives.
function M.overview_url(identifier: string): string
	return `{M.app()}/project/{M.slug(identifier)}`
end

function M.project_url(identifier: string, page: string?): string
	return `{M.app()}/project/{M.slug(identifier)}/{page or "launches"}`
end

local PANE_TITLES: { [string]: string } = {
	["qualflare.launches"] = "Qualflare",
	["qualflare.dashboard"] = "Qualflare dashboard",
}

-- The title a Qualflare block kind gives its pane for a project. The blocks
-- use it, and the window finds a project's open view by it.
function M.pane_title(kind: string, identifier: string?): string
	local base = PANE_TITLES[kind] or "Qualflare"
	return if identifier then `{base} · {identifier}` else base
end

local STATUS_TONE: { [string]: string } = {
	passed = "success",
	failed = "error",
	error = "error",
	timeout = "error",
	aborted = "warning",
	skipped = "muted",
	pending = "info",
	draft = "muted",
	-- clusters
	analysed = "success",
	-- severities
	critical = "error",
	high = "error",
	medium = "warning",
	low = "muted",
}

local function str(v: any): string
	if v == nil or v == tern.json.null then
		return ""
	end
	return tostring(v)
end

local function num(v: any): number
	return if type(v) == "number" then v else 0
end

-- "2026-11-15T14:32:10Z" -> "2026-11-15 14:32"
function M.when(ts: any): string
	local s = str(ts)
	local d, t = string.match(s, "^(%d%d%d%d%-%d%d%-%d%d)T(%d%d:%d%d)")
	return if d then `{d} {t}` else s
end

-- Days since 1970-01-01 for a civil date (Howard Hinnant's days_from_civil).
local function days_from_civil(y: number, m: number, d: number): number
	if m <= 2 then
		y -= 1
	end
	local era = y // 400
	local yoe = y - era * 400
	local mp = if m > 2 then m - 3 else m + 9
	local doy = (153 * mp + 2) // 5 + d - 1
	local doe = yoe * 365 + yoe // 4 - yoe // 100 + doy
	return era * 146097 + doe - 719468
end

-- An ISO-8601 UTC timestamp ("2026-10-28T12:24:11.911391Z") as Unix seconds.
function M.epoch(ts: any): number?
	local y, mo, d, h, mi, se = string.match(str(ts), "^(%d%d%d%d)%-(%d%d)%-(%d%d)T(%d%d):(%d%d):(%d%d)")
	if y == nil then
		return nil
	end
	local days = days_from_civil(tonumber(y) :: number, tonumber(mo) :: number, tonumber(d) :: number)
	return days * 86400 + (tonumber(h) :: number) * 3600 + (tonumber(mi) :: number) * 60 + (tonumber(se) :: number)
end

local MONTHS = { "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec" }

-- Whole days since `ts` (an ISO timestamp or Unix seconds), or nil.
function M.days(ts: any, now: number): number?
	local t = if type(ts) == "number" then ts else M.epoch(ts)
	if t == nil then
		return nil
	end
	return math.max(0, now - t) // 86400
end

-- "just now", "5 min ago", "3 h ago", "12 d ago", then the date ("Oct 28",
-- or "Oct 28, 2025" in another year) from 30 days on.
-- `ts` is an ISO timestamp or Unix seconds; seconds always stay relative.
function M.ago(ts: any, now: number): string
	local t = if type(ts) == "number" then ts else M.epoch(ts)
	if t == nil then
		return ""
	end
	local secs = math.max(0, now - t)
	if secs < 60 then
		return "just now"
	elseif secs < 3600 then
		return `{secs // 60} min ago`
	elseif secs < 86400 then
		return `{secs // 3600} h ago`
	elseif secs < 30 * 86400 or type(ts) == "number" then
		return `{secs // 86400} d ago`
	end
	local y, mo, d = string.match(str(ts), "^(%d%d%d%d)%-(%d%d)%-(%d%d)")
	local year, month, day = tonumber(y) :: number, tonumber(mo) :: number, tonumber(d) :: number
	local label = `{MONTHS[month] or mo} {day}`
	local next_year = days_from_civil(year + 1, 1, 1) * 86400
	if now >= next_year then
		return `{label}, {year}`
	end
	return label
end

-- How a launch differs from the one before it, e.g.
-- "+2 tests · 8 more failing than #41", or "Same counts as #41".
function M.change(cur: any, prev: any): string
	local parts: { string } = {}
	local tests = num(cur.totalCount) - num(prev.totalCount)
	if tests > 0 then
		table.insert(parts, `+{tests} tests`)
	elseif tests < 0 then
		table.insert(parts, `−{-tests} tests`)
	end
	local failing = M.failed(cur) - M.failed(prev)
	local ref = `#{str(prev.seq)}`
	if failing > 0 then
		table.insert(parts, `{failing} more failing than {ref}`)
	elseif failing < 0 then
		table.insert(parts, `{-failing} fewer failing than {ref}`)
	elseif #parts > 0 then
		parts[#parts] ..= ` since {ref}`
	end
	if #parts == 0 then
		return `Same counts as {ref}`
	end
	return table.concat(parts, " · ")
end

-- Failures of any kind in a launch: failed, errored and timed out.
function M.failed(l: any): number
	return num(l.failedCount) + num(l.errorCount) + num(l.timeoutCount)
end

local FAILING_STATUS: { [string]: boolean } = { failed = true, error = true, timeout = true }

-- Whether a launch failed: by its counts, or by its status when the counts
-- say nothing (a run that broke before reporting tests).
function M.failing(l: any): boolean
	return M.failed(l) > 0 or FAILING_STATUS[str(l.status)] == true
end

export type Summary = { text: string, risk: string?, why: string?, areas: { string }, recommendations: { string } }

-- One line for an item of `failingAreas` or `recommendations`: a string, or
-- a table with a name (`area`, `name`, `title`) and maybe a `description`.
local function line_of(v: any): string?
	if type(v) == "string" then
		return if v ~= "" then v else nil
	end
	if type(v) ~= "table" then
		return nil
	end
	local name = v.area or v.name or v.title or v.text
	local desc = v.description or v.detail
	if type(name) == "string" and type(desc) == "string" and desc ~= "" then
		return `{name}: {desc}`
	end
	return if type(name) == "string" then name elseif type(desc) == "string" then desc else nil
end

local function lines_of(v: any): { string }
	local out: { string } = {}
	if type(v) == "table" then
		for _, item in v do
			local l = line_of(item)
			if l then
				table.insert(out, l)
			end
		end
	end
	return out
end

-- Qualflare's AI summary of a launch (`aiSummary`, a JSON string), or nil
-- while there is none, it is still pending, or it doesn't parse.
function M.summary(l: any): Summary?
	local raw = l.aiSummary
	if type(raw) ~= "string" then
		return nil
	end
	local ok, data = pcall(tern.json.decode, raw)
	if not ok or type(data) ~= "table" then
		return nil
	end
	local text = data.executiveSummary
	if type(text) ~= "string" or text == "" then
		return nil
	end
	return {
		text = text,
		risk = if type(data.riskLevel) == "string" then data.riskLevel else nil,
		why = if type(data.riskJustification) == "string" then data.riskJustification else nil,
		areas = lines_of(data.failingAreas),
		recommendations = lines_of(data.recommendations),
	}
end

-- The tone a status or severity is drawn in.
function M.tone(status: any): string
	return STATUS_TONE[str(status)] or "muted"
end

function M.badge(status: any): BadgeCell
	return { badge = { text = str(status), tone = M.tone(status) } }
end

export type Items = { any }

-- `{items = [...]}` (list endpoints) or a bare array.
function M.items(data: any): Items?
	if type(data) ~= "table" then
		return nil
	end
	if type(data.items) == "table" then
		return data.items
	end
	if data[1] ~= nil then
		return data
	end
	return nil
end

-- `now` (Unix seconds) shows ages ("12 min ago") instead of dates; `buttons =
-- false` drops the trailing open button (the tab opens the selected row).
function M.launches_table(items: Items, opts: { selected: string?, max: number?, now: number?, buttons: boolean? }?): Node
	local now = if opts then opts.now else nil
	local buttons = not (opts and opts.buttons == false)
	local max = if opts and opts.max then opts.max else 200
	-- A column no shown run fills is only noise.
	local has_env, has_branch = false, false
	for i, l in items do
		if i > max then
			break
		end
		has_env = has_env or str(l.environmentName) ~= ""
		has_branch = has_branch or str(l.branch) ~= ""
	end
	local cols: { Col } = {
		{ id = "seq", head = "#", mono = true, align = "end" },
		{ id = "status", head = "Status" },
		{ id = "pass", head = "Pass rate", grow = 1 },
		{ id = "counts", head = "Passed / failed / skipped", mono = true, priority = -1 },
	}
	if has_env then
		table.insert(cols, { id = "env", head = "Environment", priority = -2 })
	end
	if has_branch then
		table.insert(cols, { id = "branch", head = "Branch", mono = true, priority = -3, truncate = "middle" })
	end
	table.insert(cols, { id = "created", head = if now then "Age" else "Created", mono = true, priority = -1 })
	if buttons then
		table.insert(cols, { id = "open", head = "" })
	end
	local rows: { TableRow } = {}
	for i, l in items do
		if i > max then
			break
		end
		local total = num(l.totalCount)
		local passed = num(l.passedCount)
		local failed = M.failed(l)
		local rate = if total > 0 then passed / total else 0
		local cells: { Cell } = {
			"#" .. str(l.seq),
			M.badge(l.status),
			ui.meter_cell(rate),
			`{passed} / {failed} / {num(l.skippedCount)}`,
		}
		if has_env then
			table.insert(cells, str(l.environmentName))
		end
		if has_branch then
			table.insert(cells, str(l.branch))
		end
		table.insert(cells, if now then M.ago(l.createdAt, now :: number) else M.when(l.createdAt))
		if buttons then
			table.insert(cells, { button = { text = "", icon = "open", act = "launch=" .. str(l.seq) } })
		end
		table.insert(rows, { id = "launch=" .. str(l.seq), cells = cells })
	end
	local out = ui.table(cols, rows, {
		selectable = true,
		selected = if opts then opts.selected else nil,
		empty = "No launches yet. Upload results with qf <id> collect.",
	})
	if #items > max then
		return ui.col({ out, ui.overflow(#items - max) })
	end
	return out
end

-- `now` (Unix seconds) shows "Last seen" as an age instead of a date.
function M.clusters_table(items: Items, now: number?): Node
	local cols: { Col } = {
		{ id = "severity", head = "Severity" },
		{ id = "label", head = "Failure", grow = 1 },
		{ id = "count", head = "Failures", mono = true, align = "end" },
		{ id = "last", head = "Last seen", mono = true, priority = -1 },
		{ id = "open", head = "" },
	}
	local rows: { TableRow } = {}
	for _, c in items do
		table.insert(rows, {
			id = "cluster=" .. str(c.id),
			title = str(c.summary),
			cells = ({
				M.badge(c.severity),
				str(c.label),
				str(c.failureCount),
				if now then M.ago(c.lastSeenAt, now :: number) else M.when(c.lastSeenAt),
				{ button = { text = "", icon = "open", act = "cluster=" .. str(c.id) } },
			} :: { Cell }),
		})
	end
	return ui.table(cols, rows, { selectable = true, empty = "No failure clusters." })
end

function M.defects_table(items: Items): Node
	local cols: { Col } = {
		{ id = "seq", head = "#", mono = true, align = "end" },
		{ id = "severity", head = "Severity" },
		{ id = "title", head = "Title", grow = 1 },
		{ id = "status", head = "Status" },
		{ id = "open", head = "" },
	}
	local rows: { TableRow } = {}
	for _, d in items do
		table.insert(rows, {
			id = "defect=" .. str(d.seq),
			cells = ({
				"#" .. str(d.seq),
				M.badge(d.severity),
				str(d.title or d.name),
				M.badge(d.status),
				{ button = { text = "", icon = "open", act = "defect=" .. str(d.seq) } },
			} :: { Cell }),
		})
	end
	return ui.table(cols, rows, { selectable = true, empty = "No defects." })
end

return M
