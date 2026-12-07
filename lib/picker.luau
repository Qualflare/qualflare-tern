--!strict
-- The project picker both Qualflare panes share: the project list from
-- `qf projects`, the menu's events and keys. When the pane has no project
-- and `qf projects` fails, the pane keeps the reason (`error`, `status`)
-- so its view says why instead of showing the /qf-init state.

local copy = require("./copy")
local project = require("./project")
local qf = require("./qf")

local M = {}

export type PickerState = {
	identifier: string?,
	projects: { string },
	menu_open: boolean,
	-- the highlighted project while the menu is open
	menu_active: string?,
	cwd: string?,
	error: string?,
	status: number?,
	-- why the list is empty when `qf projects` listed no project and the
	-- pane has none: qf's own "No projects ..." line, else copy.SIGNED_OUT
	signed_out: string?,
}

-- Loads the project list. On success it records `known_identifiers` (the
-- link route reads them) and, when the pane has no project yet, shows the
-- first one and calls `on_first`. A failure leaves the stored list alone.
function M.load(s: PickerState, cx: BlockCx, on_first: (id: string) -> ())
	qf.lines({ "projects" }, s.cwd, function(r)
		if not r.ok then
			if s.identifier == nil then
				s.error = r.err
				s.status = r.status
			end
			s.signed_out = nil
			cx:render()
			return
		end
		local list: { string } = {}
		for _, line in r.lines do
			if project.is_identifier(line) then
				table.insert(list, line)
			end
		end
		tern.kv.set("known_identifiers", table.clone(list))
		-- A project folder's identifier counts even if `qf projects` lacks it.
		local id = s.identifier
		if id ~= nil and not table.find(list, id) then
			table.insert(list, 1, id)
		end
		s.projects = list
		s.signed_out = nil
		if id == nil and #list == 0 then
			-- Only qf's own sentence is shown; any other line (a version
			-- notice) is not.
			s.signed_out = copy.SIGNED_OUT
			for _, line in r.lines do
				if string.sub(line, 1, 11) == "No projects" then
					s.signed_out = line
					break
				end
			end
		end
		if id == nil then
			-- With no project, any error is an earlier load's: qf answered now.
			s.error = nil
			s.status = nil
			if #list > 0 then
				s.identifier = list[1]
				on_first(list[1])
			end
		end
		cx:render()
	end)
end

-- The `project` menu's events: `change` picks a project, `toggle` opens or
-- closes the menu. True when `ev` was one of them.
function M.event(s: PickerState, ev: UiEvent, on_pick: (id: string) -> ()): boolean
	local last = if type(ev.id) == "string" then string.match(ev.id, "([^%.]+)$") else nil
	if last ~= "project" then
		return false
	end
	if ev.ev == "change" and type(ev.value) == "string" then
		s.menu_open = false
		on_pick(ev.value)
		return true
	elseif ev.ev == "toggle" then
		s.menu_open = if type(ev.open) == "boolean" then ev.open else not s.menu_open
		return true
	end
	return false
end

-- The menu has the keys while it's open: up/k and down/j move, Enter picks,
-- Escape closes; any other key is not handled (`false`). Nil when the menu
-- is closed, so the pane handles the key itself.
function M.key(s: PickerState, key: Key, on_pick: (id: string) -> ()): boolean?
	if not s.menu_open then
		return nil
	end
	local n = key.name
	local at = table.find(s.projects, s.menu_active or s.identifier or "") or 0
	if n == "up" or n == "k" then
		s.menu_active = s.projects[math.max(at - 1, 1)]
	elseif n == "down" or n == "j" then
		s.menu_active = s.projects[math.min(at + 1, #s.projects)]
	elseif n == "enter" then
		s.menu_open = false
		if s.menu_active then
			on_pick(s.menu_active :: string)
		end
	elseif n == "escape" then
		s.menu_open = false
	else
		return false
	end
	return true
end

return M
