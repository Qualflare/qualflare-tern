--!strict
-- Upload after tests: a test command finishing in a Qualflare project leaves
-- `qf <id> collect <new reports>` on the prompt, and a finished `qf collect`
-- is remembered for the `last-upload` status widget.

local blockutil = require("./blockutil")
local detect = require("./detect")
local project = require("./project")
local qf = require("./qf")
local reports = require("./reports")

local M = {}

local MARKERS = tern.plugin.data .. "/markers"

type Pending = { cwd: string, project: project.Project, marker: string }
local pending: { [number]: Pending } = {}

-- Refreshes open panes on a project after an upload to it; set by `install`.
local on_upload: (identifier: string, took_ms: number) -> () = function(_identifier: string, _took_ms: number) end

local function setting_on(key: string): boolean
	return tern.kv.get(key) ~= false
end

local function command_started(ev: { pane: number, line: string, cwd: string? }, _cx: EffectCx)
	pending[ev.pane] = nil
	if ev.cwd == nil or not detect.is_test_command(ev.line) then
		return
	end
	local proj = project.find(ev.cwd :: string)
	if proj == nil then
		return
	end
	-- `tern.fs` has no mtime, so `find -newer` compares against this file.
	local marker = `{MARKERS}/{ev.pane}`
	tern.fs.write(marker, "")
	-- The newest run per project, kept whether or not the prompt is on: the
	-- palette's Upload command types only reports newer than it.
	local runs = tern.kv.get("last_runs")
	local last_runs: { [string]: string } = if type(runs) == "table" then runs else {}
	last_runs[proj.root] = marker
	tern.kv.set("last_runs", last_runs)
	if setting_on("auto_prompt") then
		pending[ev.pane] = { cwd = ev.cwd :: string, project = proj, marker = marker }
	end
end

-- The identifier to type for `files`: that of the package whose folder
-- holds them, a file in no package's folder counting for the package the
-- command started in. Nil, with the identifiers sorted, when they span
-- packages.
local function identifier_for(proj: project.Project, files: { string }): (string?, { string })
	local ids: { string } = {}
	for _, f in files do
		if qf.is_typable(f) then
			local pkg = project.package_of(proj, f) or proj.package
			if not table.find(ids, pkg.identifier) then
				table.insert(ids, pkg.identifier)
			end
		end
	end
	if #ids <= 1 then
		return ids[1] or proj.package.identifier, ids
	end
	table.sort(ids)
	return nil, ids
end

local function offer_upload(ev: { pane: number, line: string }, p: Pending, cx: EffectCx)
	local extra = tern.kv.get("report_dirs")
	-- Every package's folders, not only those of the package the command
	-- started in: `cd packages/web && npm test` and `pnpm --filter web test`
	-- write into another package's.
	local paths: { string } = {}
	for _, pkg in p.project.packages do
		table.insert(paths, pkg.path)
	end
	local dirs = detect.report_dirs(p.project.root, paths, if type(extra) == "table" then extra else nil)
	if #dirs == 0 then
		return
	end
	reports.find(dirs, p.marker, function(files: { string }, _fresh: WindowCx?, err: string?)
		if err ~= nil then
			pcall(function()
				cx:toast("info", err :: string, "Nothing was typed.")
			end)
			return
		end
		if #files == 0 or blockutil.busy(ev.pane) then
			return
		end
		local id, ids = identifier_for(p.project, files)
		if id == nil then
			pcall(function()
				cx:toast("info", `New reports in {#ids} packages`, `{table.concat(ids, ", ")}. Nothing was typed: upload each with qf <identifier> collect.`)
			end)
			return
		end
		-- Relative to the folder the command started in only while the shell
		-- is still there: after a `cd` (which Tern may not show yet), or when
		-- Tern shows the pane in another folder or none, paths are typed in full.
		local base: string? = p.cwd
		if detect.changes_dir(ev.line) or blockutil.cwd(ev.pane) ~= p.cwd then
			base = nil
		end
		local cmd, typed, dropped = reports.command(id :: string, files, base)
		if cmd == nil then
			pcall(function()
				cx:toast("info", "No uploadable reports", reports.left_out(dropped))
			end)
			return
		end
		-- Left on the prompt, not run: the person presses Enter.
		tern.pane.write(ev.pane, cmd :: string)
		pcall(function()
			cx:toast("info", `{typed} new test report(s)`, if dropped > 0 then reports.left_out(dropped) else "Press Enter to upload them to Qualflare")
		end)
	end)
end

-- `qf <id> collect …` finishing: remember the result for the status widget.
local function record_upload(line: string, status: number, took_ms: number)
	local words = detect.strip_wrappers(detect.words(line))
	if #words < 3 or (string.match(words[1], "([^/]+)$")) ~= "qf" or words[3] ~= "collect" then
		return
	end
	if table.find(words, "--dry-run") then
		return
	end
	local label = qf.explain(status)
	tern.kv.set("last_upload", {
		identifier = words[2],
		status = status,
		label = label,
		took_ms = took_ms,
	})
	pcall(tern.chrome.refresh)
	if status == 0 then
		on_upload(words[2], took_ms)
	end
end

local function command_finished(ev: { pane: number, line: string, status: number, took_ms: number }, cx: EffectCx)
	record_upload(ev.line, ev.status, ev.took_ms)
	local p = pending[ev.pane]
	pending[ev.pane] = nil
	if p and detect.finished_normally(ev.status) then
		offer_upload(ev, p, cx)
	end
end

local function pane_exited(ev: { pane: number })
	pending[ev.pane] = nil
end

-- Status widget: the last upload.
local function render_last_upload(_pane: StatusPaneInfo?): WidgetView?
	local u = tern.kv.get("last_upload")
	if type(u) ~= "table" then
		return nil
	end
	local label, tone = qf.explain(u.status)
	return {
		text = `{u.identifier}: {label}`,
		tone = if tone == "success" then "success" elseif tone == "warn" then "warning" else "error",
		title = "Last qf collect. Click to open launches.",
		command = "plugin.qualflare.launches",
	}
end

-- Registers the hooks and the `last-upload` widget. `uploaded` runs after a
-- `qf <id> collect` succeeds.
function M.install(uploaded: (identifier: string, took_ms: number) -> ())
	on_upload = uploaded
	tern.fs.mkdir(MARKERS)
	tern.on("command_started", command_started)
	tern.on("command_finished", command_finished)
	tern.on("pane_exited", pane_exited)
	pcall(tern.chrome.widget, "last-upload", {
		name = "Qualflare upload",
		description = "Result of the last qf collect",
		icon = "list-checks",
		render = render_last_upload,
	})
end

return M
