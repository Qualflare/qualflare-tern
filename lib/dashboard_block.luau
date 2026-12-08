--!strict
-- The Qualflare dashboard: the `qualflare.dashboard` block (args
-- {identifier?}), the project Overview from `qf <id> overview`.

local blockutil = require("./blockutil")
local dashboard = require("./dashboard")
local links = require("./links")
local picker = require("./picker")
local project = require("./project")
local qf = require("./qf")
local views = require("./views")

local M = {}

type DashBlock = dashboard.DashState & {
	cwd: string?,
	timer: TimerHandle?,
	-- bumped per qf overview request; older answers are dropped
	req: number,
	-- the last answer per window (7, 28), so switching back shows numbers at
	-- once and never shows one window's numbers under the other's label
	cache: { [number]: any },
}

local function dash_refresh(s: DashBlock, cx: BlockCx)
	local id = s.identifier
	if id == nil then
		return
	end
	s.loading = true
	s.req += 1
	local req, days = s.req, s.days
	qf.read({ id :: string, "overview", "--days", tostring(days) }, s.cwd, function(r)
		if s.identifier ~= id or s.req ~= req then
			return -- another project, window or refresh went out since
		end
		s.loading = false
		s.now = os.time()
		if r.ok and type(r.data) == "table" and type(r.data.kpis) == "table" then
			local w = r.data.window
			local answered = if type(w) == "table" and (w.days == 7 or w.days == 28) then w.days else days
			s.cache[answered] = r.data
			s.data = s.cache[s.days]
			s.error, s.status, s.outdated = nil, nil, false
			s.refreshed = s.now
		elseif qf.lacks_overview(r.stderr) or (r.status == 0 and string.find(r.out or "", "Usage:", 1, true) ~= nil) then
			-- A qf from before `overview`: with --days it fails on the unknown
			-- flag; asked without flags it prints its help and exits 0. The
			-- `Usage:` text check serves qf versions from before the
			-- exit-code release.
			s.outdated = true
			s.data = nil
		elseif r.status == 0 then
			-- Something else answered: a proxy or login page, or a broken qf.
			local first = string.match(r.out or "", "^%s*([^\n]+)") or ""
			s.outdated = false
			s.error = if first ~= "" then `qf printed something that isn't the overview: {string.sub(first, 1, 120)}` else "qf printed something that isn't the overview"
			s.status = 1
		else
			s.outdated = false
			s.error = r.err
			s.status = r.status
		end
		cx:render()
	end)
end

local function dash_schedule(s: DashBlock, cx: BlockCx)
	if s.timer then
		(s.timer :: TimerHandle):cancel()
	end
	s.timer = tern.timer(blockutil.REFRESH_MS, function()
		if not blockutil.alive(cx.pane) then
			return -- the pane closed
		end
		dash_refresh(s, cx)
		dash_schedule(s, cx)
	end)
end

-- Loads the project list; a pane with no project starts on the first one.
local function dash_load_picker(s: DashBlock, cx: BlockCx)
	picker.load(s, cx, function()
		dash_refresh(s, cx)
		dash_schedule(s, cx)
	end)
end

local function dash_set_project(s: DashBlock, cx: BlockCx, id: string)
	if id == s.identifier then
		return
	end
	s.identifier = id
	s.data, s.error, s.status, s.outdated, s.refreshed = nil, nil, nil, false, nil
	s.cache = {}
	dash_refresh(s, cx)
	dash_schedule(s, cx)
	cx:save()
end

local function dash_set_days(s: DashBlock, cx: BlockCx, days: number)
	if days == s.days then
		return
	end
	s.days = days
	s.data = s.cache[days]
	dash_refresh(s, cx)
	cx:save()
end

local BLOCK: BlockDef<DashBlock> = {
	font = "sans",
	init = function(cx: BlockCx, args: { string }, saved: any): DashBlock
		local s: DashBlock = {
			projects = {},
			days = 7,
			outdated = false,
			loading = false,
			now = os.time(),
			menu_open = false,
			cwd = cx.cwd,
			req = 0,
			cache = {},
		}
		if type(saved) == "table" then
			s.identifier = saved.identifier
			s.days = if saved.days == 28 then 28 else 7
			-- Only numbers saved for this window; anything else is dropped.
			local d = saved.data
			if type(d) == "table" and type(d.window) == "table" and d.window.days == s.days then
				s.data = d
				s.cache[s.days] = d
			end
			s.refreshed = saved.refreshed
		elseif args[1] and args[1] ~= "" then
			s.identifier = args[1]
		elseif cx.cwd then
			local proj = project.find(cx.cwd :: string)
			if proj then
				s.identifier = proj.package.identifier
			end
		end
		if s.identifier then
			s.projects = { s.identifier :: string }
			dash_refresh(s, cx)
			dash_schedule(s, cx)
		end
		dash_load_picker(s, cx)
		return s
	end,
	title = function(s: DashBlock): string?
		return views.pane_title("qualflare.dashboard", s.identifier)
	end,
	view = function(s: DashBlock, _cx: BlockCx): BlockView
		s.now = os.time()
		return dashboard.view(s)
	end,
	event = function(s: DashBlock, ev: UiEvent, cx: BlockCx)
		if picker.event(s, ev, function(id)
			dash_set_project(s, cx, id)
		end) then
			return
		end
		if ev.ev == "action" then
			local act, id = ev.act, s.identifier
			if act == "days7" then
				dash_set_days(s, cx, 7)
			elseif act == "days28" then
				dash_set_days(s, cx, 28)
			elseif (act == "retry" or act == "refresh") and id == nil then
				-- no project: the list failed to load, or the person has not
				-- signed in yet; ask qf again
				dash_load_picker(s, cx)
			elseif act == "refresh" or act == "retry" then
				dash_refresh(s, cx)
			elseif act == "open" and id then
				views.open(cx, views.own(views.overview_url(id :: string)))
			elseif act == "launches" and id then
				cx:open(links.bridge("launches", { id = id :: string }))
			end
		end
	end,
	key = function(s: DashBlock, key: Key, cx: BlockCx): boolean?
		if key.ctrl or key.meta or key.alt then
			return false
		end
		local menu = picker.key(s, key, function(id)
			dash_set_project(s, cx, id)
		end)
		if menu ~= nil then
			return menu
		end
		local n = key.name
		local id = s.identifier
		if n == "w" then
			dash_set_days(s, cx, if s.days == 7 then 28 else 7)
		elseif n == "r" then
			if id == nil then
				dash_load_picker(s, cx)
			else
				dash_refresh(s, cx)
			end
		elseif n == "p" then
			s.menu_open = true
			s.menu_active = s.identifier
		elseif n == "l" and id then
			cx:open(links.bridge("launches", { id = id :: string }))
		elseif n == "enter" and id then
			views.open(cx, views.own(views.overview_url(id :: string)))
		else
			return false
		end
		return true
	end,
	save = function(s: DashBlock): any
		return { identifier = s.identifier, days = s.days, data = s.data, refreshed = s.refreshed }
	end,
}

-- Defines the `dashboard` block.
function M.install()
	tern.block.define("dashboard", BLOCK)
end

return M
