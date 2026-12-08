--!strict
-- The Qualflare tab: the `qualflare.launches` block (args {identifier?, seq?}),
-- which lists a project's launches from `qf <id> launches list`.

local blockutil = require("./blockutil")
local links = require("./links")
local picker = require("./picker")
local project = require("./project")
local qf = require("./qf")
local tab = require("./tab")
local views = require("./views")

local M = {}

type BlockState = {
	identifier: string?,
	projects: { string },
	launches: { any }?,
	more: boolean,
	page: number,
	error: string?,
	status: number?,
	signed_out: string?,
	loading: boolean,
	selected: number?,
	now: number,
	refreshed: number?,
	menu_open: boolean,
	menu_active: string?,
	-- an older launch a link asked for, fetched on its own (not in `launches`)
	pinned: any?,
	cwd: string?,
	root: string?,
	timer: TimerHandle?,
	-- one counter per resource, bumped per request; older answers are dropped.
	-- `list_req` page 1 (refresh), `page_req` Show more, `clusters_req` clusters.
	list_req: number,
	page_req: number,
	clusters_req: number,
	clusters: { any }?,
	fresh: number?,
	-- an upload from a terminal whose launch hasn't been picked out yet:
	-- `base` the newest seq when it finished, `since` when it started (Unix s)
	upload: { base: any, since: number, retried: boolean }?,
}

-- An upload's launch may not be listed at once; look again once after this.
local UPLOAD_RETRY_MS = 5000
local CLUSTERS_SHOWN = 3

-- Open Qualflare panes by pane id, for refreshing after uploads.
local live: { [number]: { s: BlockState, cx: BlockCx } } = {}

local function launch_seq(item: any): number?
	if type(item) ~= "string" then
		return nil
	end
	local seq = string.match(item, "^launch=(%d+)$")
	return if seq then tonumber(seq) else nil
end

local function has_seq(launches: { any }?, seq: number?): boolean
	if launches == nil or seq == nil then
		return false
	end
	for _, l in launches do
		if l.seq == seq then
			return true
		end
	end
	return false
end

local function cluster_id(item: any): string?
	if type(item) ~= "string" then
		return nil
	end
	return string.match(item, "^cluster=(.+)$")
end

local function seqs_of(list: { any }): { [any]: boolean }
	local seen: { [any]: boolean } = {}
	for _, l in list do
		if l.seq ~= nil then
			seen[l.seq] = true
		end
	end
	return seen
end

-- Page 1 from a refresh replaces the top of the list but keeps launches that
-- Show more loaded; a later page is appended. Either way no seq appears twice.
local function apply_page(s: BlockState, data: any, append: boolean)
	local items: { any } = views.items(data) or {}
	local paging = if type(data) == "table" and type(data.paging) == "table" then data.paging else {}
	local page = if type(paging.page) == "number" then paging.page else 1
	local pages = if type(paging.pages) == "number" then paging.pages else page
	local old = s.launches
	if append and old then
		local merged = table.clone(old :: { any })
		local seen = seqs_of(merged)
		for _, l in items do
			if not seen[l.seq] then
				table.insert(merged, l)
				seen[l.seq] = true
			end
		end
		s.launches = merged
		s.page = page
		s.more = page < pages
	elseif old and s.page > 1 then
		local merged = table.clone(items)
		local seen = seqs_of(merged)
		for _, l in old :: { any } do
			if not seen[l.seq] then
				table.insert(merged, l)
				seen[l.seq] = true
			end
		end
		s.launches = merged
	else
		s.launches = items
		s.page = page
		s.more = page < pages
	end
end

-- Fetches a launch the list doesn't hold (a link to an older one) for the card.
local function pin_selected(s: BlockState, cx: BlockCx)
	local id, seq = s.identifier, s.selected
	if id == nil or seq == nil or has_seq(s.launches, seq) then
		return
	end
	if s.pinned and s.pinned.seq == seq then
		return
	end
	qf.read({ id :: string, "launch", "get", tostring(seq) }, s.cwd, function(r)
		if s.identifier ~= id or s.selected ~= seq then
			return
		end
		if r.ok and type(r.data) == "table" then
			s.pinned = r.data
		else
			s.selected = nil
		end
		cx:render()
	end)
end

-- The newest failure clusters, only worth fetching when the newest launch
-- failed. A failed call just leaves them out.
local function load_clusters(s: BlockState, cx: BlockCx)
	local id = s.identifier
	local launches = s.launches
	-- bumped before the check, so a list that no longer needs clusters also
	-- drops an older answer still in flight
	s.clusters_req += 1
	local req = s.clusters_req
	if id == nil or launches == nil or #launches == 0 or not views.failing(launches[1]) then
		s.clusters = nil
		return
	end
	qf.read({ id :: string, "clusters", "list", "--sort-by", "lastSeenAt", "--sort-desc" }, s.cwd, function(r)
		if s.identifier ~= id or s.clusters_req ~= req then
			return
		end
		local items = if r.ok then views.items(r.data) else nil
		if items then
			local top: { any } = {}
			for i = 1, math.min(#items, CLUSTERS_SHOWN) do
				table.insert(top, items[i])
			end
			s.clusters = top
		else
			s.clusters = nil
		end
		cx:render()
	end)
end

local function newest_seq(s: BlockState): any
	local launches = s.launches
	return if launches and launches[1] then launches[1].seq else nil
end

local refresh: (s: BlockState, cx: BlockCx) -> ()

-- After an upload, the first answer that has its launch selects and marks it.
-- Kept as state, so any refresh (R, the timer, the retry) can finish it.
local function pick_upload(s: BlockState, cx: BlockCx)
	local up = s.upload
	if up == nil then
		s.fresh = nil -- an ordinary refresh clears the mark
		return
	end
	local launches = s.launches
	local newest = if launches then launches[1] else nil
	local seq = newest_seq(s)
	local created = if newest then views.epoch(newest.createdAt) else nil
	-- New since the upload finished, or created while it ran (a refresh may
	-- have listed it before collect returned).
	if seq ~= nil and (seq ~= up.base or (created ~= nil and created >= up.since)) then
		s.selected = seq
		s.pinned = nil
		s.fresh = seq
		s.upload = nil
	elseif not up.retried then
		up.retried = true
		tern.timer(UPLOAD_RETRY_MS, function()
			if blockutil.alive(cx.pane) and s.upload == up then
				refresh(s, cx)
			end
		end)
	else
		s.upload = nil
	end
end

function refresh(s: BlockState, cx: BlockCx)
	local id = s.identifier
	if id == nil then
		return
	end
	s.loading = true
	s.list_req += 1
	-- a refresh replaces the list, so a Show more answer in flight is dropped
	s.page_req += 1
	local req = s.list_req
	qf.read({ id, "launches", "list" }, s.cwd, function(r)
		if s.identifier ~= id or s.list_req ~= req then
			return -- the project changed, or a newer request went out
		end
		s.loading = false
		s.now = os.time()
		if r.ok then
			apply_page(s, r.data, false)
			s.error = nil
			s.status = nil
			s.refreshed = s.now
			pick_upload(s, cx)
			if not has_seq(s.launches, s.selected) and not (s.pinned and s.pinned.seq == s.selected) then
				pin_selected(s, cx)
			end
			load_clusters(s, cx)
		else
			s.error = r.err
			s.status = r.status
		end
		cx:render()
	end)
end

-- Slack for clock differences between this machine and the server.
local UPLOAD_SLACK_S = 30

-- Refreshes the open panes on `identifier` after an upload to it, and picks
-- out the new launch. Handed to `upload_offer.install`.
function M.on_upload(identifier: string, took_ms: number)
	for pane, b in live do
		if not blockutil.alive(pane) then
			live[pane] = nil
		elseif b.s.identifier == identifier then
			b.s.upload = {
				base = newest_seq(b.s),
				since = os.time() - took_ms // 1000 - UPLOAD_SLACK_S,
				retried = false,
			}
			refresh(b.s, b.cx)
		end
	end
end

local function load_more(s: BlockState, cx: BlockCx)
	local id = s.identifier
	if id == nil or not s.more or s.loading then
		return
	end
	s.loading = true
	s.page_req += 1
	local req = s.page_req
	qf.read({ id, "launches", "list", "--page", tostring(s.page + 1) }, s.cwd, function(r)
		if s.identifier ~= id or s.page_req ~= req then
			return
		end
		s.loading = false
		if r.ok then
			apply_page(s, r.data, true)
		else
			s.error = r.err
			s.status = r.status
		end
		cx:render()
	end)
end

local function schedule(s: BlockState, cx: BlockCx)
	if s.timer then
		(s.timer :: TimerHandle):cancel()
	end
	s.timer = tern.timer(blockutil.REFRESH_MS, function()
		if not blockutil.alive(cx.pane) then
			live[cx.pane] = nil
			return -- the pane closed
		end
		refresh(s, cx)
		schedule(s, cx)
	end)
end

-- Loads the project list; a pane with no project starts on the first one.
local function load_picker(s: BlockState, cx: BlockCx)
	picker.load(s, cx, function()
		refresh(s, cx)
		schedule(s, cx)
	end)
end

-- The folder of the tab's project, when the tab's folder belongs to it.
-- Upload and Fix need it; without it they're refused.
local function root_for(cwd: string?, id: string?): string?
	if cwd == nil or id == nil then
		return nil
	end
	local proj = project.find(cwd :: string)
	if proj == nil then
		return nil
	end
	for _, pkg in (proj :: project.Project).packages do
		if pkg.identifier == id then
			return proj.root
		end
	end
	return nil
end

local function set_project(s: BlockState, cx: BlockCx, id: string)
	if id == s.identifier then
		return
	end
	s.identifier = id
	s.root = root_for(s.cwd, id)
	s.launches = nil
	s.pinned = nil
	s.selected = nil
	s.error = nil
	s.status = nil
	s.more = false
	s.page = 1
	s.refreshed = nil
	s.clusters = nil
	s.clusters_req += 1 -- the old project's clusters answer is dropped
	s.fresh = nil
	s.upload = nil
	refresh(s, cx)
	schedule(s, cx)
	cx:save()
end

local function selected_seq(s: BlockState): number?
	local l = tab.selected_launch(s)
	return if l and type(l.seq) == "number" then l.seq else nil
end

local function open_selected(s: BlockState, cx: BlockCx, seq: number?)
	local id = s.identifier
	local target = seq or selected_seq(s)
	if id and target then
		views.open(cx, views.own(views.launch_url(id :: string, target)))
	end
end

-- Steps the selection through the list (`-1` up, `1` down).
local function move(s: BlockState, step: number)
	local launches = s.launches
	if launches == nil or #launches == 0 then
		return
	end
	local at = 1
	local current = selected_seq(s)
	for i, l in launches do
		if l.seq == current then
			at = i
		end
	end
	local next_at = math.clamp(at + step, 1, #launches)
	s.selected = launches[next_at].seq
end

local function hand_off(s: BlockState, cx: BlockCx, action: string)
	local id = s.identifier
	if id == nil then
		return
	end
	if s.root == nil then
		cx:toast("info", `{id} isn't in this pane's folder`, "Open the pane from a folder of that project to upload or fix.")
		return
	end
	cx:open(links.bridge(action, { id = id :: string, root = s.root :: string }))
end

local BLOCK: BlockDef<BlockState> = {
	font = "sans",
	init = function(cx: BlockCx, args: { string }, saved: any): BlockState
		local s: BlockState = {
			projects = {},
			more = false,
			page = 1,
			loading = false,
			now = os.time(),
			menu_open = false,
			cwd = cx.cwd,
			list_req = 0,
			page_req = 0,
			clusters_req = 0,
		}
		local proj = if cx.cwd then project.find(cx.cwd :: string) else nil
		if type(saved) == "table" then
			-- A restart (reload, daemon restart) brings the same args back;
			-- what the person changed since lives in `saved`.
			s.identifier = saved.identifier
			s.launches = saved.launches
			s.selected = saved.selected
			s.refreshed = saved.refreshed
		else
			if args[1] and args[1] ~= "" then
				s.identifier = args[1]
			elseif proj then
				s.identifier = proj.package.identifier
			end
			s.selected = if args[2] then tonumber(args[2]) else nil
		end
		s.root = root_for(cx.cwd, s.identifier)
		if s.identifier then
			s.projects = { s.identifier :: string }
			refresh(s, cx)
			schedule(s, cx)
		end
		load_picker(s, cx)
		live[cx.pane] = { s = s, cx = cx }
		return s
	end,
	title = function(s: BlockState): string?
		return views.pane_title("qualflare.launches", s.identifier)
	end,
	view = function(s: BlockState, _cx: BlockCx): BlockView
		s.now = os.time()
		return tab.view(s)
	end,
	event = function(s: BlockState, ev: UiEvent, cx: BlockCx)
		if picker.event(s, ev, function(id)
			set_project(s, cx, id)
		end) then
			return
		end
		if ev.ev == "select" and launch_seq(ev.item) then
			s.selected = launch_seq(ev.item)
		elseif ev.ev == "activate" and launch_seq(ev.item) then
			s.selected = launch_seq(ev.item)
			open_selected(s, cx, s.selected)
		elseif ev.ev == "activate" and cluster_id(ev.item) and s.identifier then
			views.open(cx, views.own(views.cluster_url(s.identifier :: string, cluster_id(ev.item))))
		elseif ev.ev == "action" then
			local act = ev.act
			if act == "open" then
				open_selected(s, cx, nil)
			elseif (act == "retry" or act == "refresh") and s.identifier == nil then
				-- no project: the list failed to load, or the person has not
				-- signed in yet; ask qf again
				load_picker(s, cx)
			elseif act == "refresh" or act == "retry" then
				refresh(s, cx)
			elseif act == "more" then
				load_more(s, cx)
			elseif act == "upload" or act == "fix" then
				hand_off(s, cx, act)
			elseif act == "dashboard" and s.identifier then
				cx:open(links.bridge("dashboard", { id = s.identifier :: string }))
			elseif cluster_id(act) and s.identifier then
				views.open(cx, views.own(views.cluster_url(s.identifier :: string, cluster_id(act))))
			end
		end
	end,
	key = function(s: BlockState, key: Key, cx: BlockCx): boolean?
		if key.ctrl or key.meta or key.alt then
			return false
		end
		-- The project menu has the keys while it's open.
		local menu = picker.key(s, key, function(id)
			set_project(s, cx, id)
		end)
		if menu ~= nil then
			return menu
		end
		local n = key.name
		if n == "r" then
			if s.identifier == nil then
				load_picker(s, cx)
			else
				refresh(s, cx)
			end
		elseif n == "u" then
			hand_off(s, cx, "upload")
		elseif n == "d" and s.identifier then
			cx:open(links.bridge("dashboard", { id = s.identifier :: string }))
		elseif n == "p" then
			s.menu_open = true
			s.menu_active = s.identifier
		elseif n == "up" or n == "k" then
			move(s, -1)
		elseif n == "down" or n == "j" then
			move(s, 1)
		elseif n == "enter" then
			open_selected(s, cx, nil)
		else
			return false
		end
		return true
	end,
	save = function(s: BlockState): any
		return { identifier = s.identifier, launches = s.launches, selected = s.selected, refreshed = s.refreshed }
	end,
}

-- Defines the `launches` block.
function M.install()
	tern.block.define("launches", BLOCK)
end

return M
