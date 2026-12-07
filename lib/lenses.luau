--!strict
-- The `qf` lenses: `qf <id> collect` as an upload card, and
-- `qf <id> launches|clusters|defects list` as tables.

local qf = require("./qf")
local views = require("./views")

local ui = tern.ui
local M = {}

---------------------------------------------------------------------------
-- Lens: qf <id> collect
---------------------------------------------------------------------------

type CollectState = { identifier: string, lines: { string }, status: number? }

local COLLECT: LensDef<CollectState> = {
	open = function(run: LensRun, _cx: EffectCx): CollectState
		return { identifier = run.args[1] or "", lines = {}, status = nil }
	end,
	line = function(s: CollectState, l: LensLine)
		if #s.lines < 500 then
			table.insert(s.lines, l.text)
		end
	end,
	finish = function(s: CollectState, status: number)
		s.status = status
	end,
	view = function(s: CollectState): Node?
		local notes: { Node } = {}
		local files: string? = nil
		local message: string? = nil
		for _, line in s.lines do
			local n = string.match(line, "^Processing (%d+) test result file")
			if n then
				files = n
			elseif string.match(line, "^OK ") then
				message = string.sub(line, 4)
			elseif string.match(line, "^ERR ") or string.match(line, "^Error:") then
				message = (string.gsub(line, "^ERR ", ""))
			elseif string.match(line, "^ignored ") or string.match(line, "^skipped ") or string.match(line, "^merging ") then
				table.insert(notes, ui.text({ ui.span(line, "muted") }))
			elseif line ~= "" then
				table.insert(notes, ui.text(line))
			end
		end
		if s.status == nil then
			return ui.progress(nil, if files then `Uploading {files} file(s) to Qualflare…` else "Uploading to Qualflare…")
		end
		local label, tone = qf.explain(s.status :: number)
		local head = ui.row({
			ui.badge(label, if tone == "warn" then "warning" elseif tone == "bad" then "error" else "success"),
			ui.text({ ui.span(s.identifier, "mono") }),
			if files then ui.text({ ui.span(`{files} file(s)`, "muted") }) else ui.text(""),
		})
		local body: { Node } = { head }
		if message then
			table.insert(body, ui.text(message))
		end
		-- A rejected QF_TOKEN isn't fixed by logging in: qf's own line says what to do.
		local token_env = false
		for _, line in s.lines do
			if string.find(line, "QF_TOKEN", 1, true) then
				token_env = true
			end
		end
		if s.status == 3 and not token_env then
			table.insert(body, ui.text({ ui.span("Run ", "muted"), ui.span(`qf login {s.identifier}`, "code"), ui.span(" in your terminal.", "muted") }))
		end
		for _, n in notes do
			table.insert(body, n)
		end
		if s.status == 0 then
			table.insert(body, ui.button("Open launches", { icon = "open", actions = { click = "open" } }))
		end
		return ui.col(body)
	end,
	event = function(s: CollectState, ev: UiEvent, cx: EffectCx)
		if ev.ev == "action" and ev.act == "open" then
			views.open(cx, views.project_url(s.identifier, "launches"))
		end
	end,
}

---------------------------------------------------------------------------
-- Lens: qf <id> launches|clusters|defects list
---------------------------------------------------------------------------

type ListState = { identifier: string, kind: string, lines: { string }, data: any?, done: boolean }

-- Row ids and button acts both name the item: "launch=12", "cluster=7",
-- "defect=3". Returns the dashboard URL for an open (button or double-click).
local function item_url(identifier: string, ev: UiEvent): string?
	local s = if ev.ev == "action" then ev.act elseif ev.ev == "activate" then ev.item else nil
	if type(s) ~= "string" then
		return nil
	end
	local kind, value = string.match(s, "^(%a+)=(.+)$")
	if kind == "launch" then
		return views.own(views.launch_url(identifier, value))
	elseif kind == "cluster" then
		return views.cluster_url(identifier, value)
	elseif kind == "defect" then
		return views.defect_url(identifier, value)
	end
	return nil
end

local LIST: LensDef<ListState> = {
	open = function(run: LensRun, _cx: EffectCx): ListState
		return { identifier = run.args[1] or "", kind = run.args[2] or "", lines = {}, data = nil, done = false }
	end,
	line = function(s: ListState, l: LensLine)
		table.insert(s.lines, l.text)
	end,
	finish = function(s: ListState, status: number)
		s.done = true
		if status == 0 then
			local ok, data = pcall(tern.json.decode, table.concat(s.lines, "\n"))
			if ok then
				s.data = data
			end
		end
		s.lines = {}
	end,
	view = function(s: ListState): Node?
		if not s.done or s.data == nil then
			return nil -- raw output until the JSON parses
		end
		local items = views.items(s.data)
		if items == nil then
			return nil
		end
		if s.kind == "launches" then
			return views.launches_table(items)
		elseif s.kind == "clusters" then
			return views.clusters_table(items)
		end
		return views.defects_table(items)
	end,
	event = function(s: ListState, ev: UiEvent, cx: EffectCx)
		local url = item_url(s.identifier, ev)
		if url then
			views.open(cx, url)
		end
	end,
}

-- Defines the `collect` and `list` lenses.
function M.install()
	tern.lens.define("collect", COLLECT)
	tern.lens.define("list", LIST)
end

return M
