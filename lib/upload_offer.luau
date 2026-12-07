--!strict
-- Upload after tests: a test command finishing in a Qualflare project leaves
-- `qf <id> collect <new reports>` on the prompt, and a finished `qf collect`
-- is remembered for the `last-upload` status widget.

local blockutil = require("./blockutil")
local detect = require("./detect")
local project = require("./project")
local qf = require("./qf")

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
	if not setting_on("auto_prompt") or ev.cwd == nil then
		return
	end
	if not detect.is_test_command(ev.line) then
		return
	end
	local proj = project.find(ev.cwd :: string)
	if proj == nil then
		return
	end
	-- `tern.fs` has no mtime, so `find -newer` compares against this file.
	local marker = `{MARKERS}/{ev.pane}`
	tern.fs.write(marker, "")
	pending[ev.pane] = { cwd = ev.cwd :: string, project = proj, marker = marker }
end

local function offer_upload(ev: { pane: number }, p: Pending, cx: EffectCx)
	local extra = tern.kv.get("report_dirs")
	local dirs = detect.report_dirs(p.project.root, p.project.package.path, if type(extra) == "table" then extra else nil)
	if #dirs == 0 then
		return
	end
	local argv = { "find" }
	for _, d in dirs do
		table.insert(argv, d)
	end
	for _, a in { "-type", "f", "-newer", p.marker, "(", "-name", "*.json", "-o", "-name", "*.jsonl", "-o", "-name", "*.xml", ")", "-print0" } do
		table.insert(argv, a)
	end
	tern.process.run(argv, { timeout_ms = 5000 }, function(res: ProcessResult)
		-- NUL-separated, so a newline in a file name can't split it in two.
		local files = {}
		for f in string.gmatch(res.stdout, "[^%z]+") do
			table.insert(files, f)
		end
		if #files == 0 or blockutil.busy(ev.pane) then
			return
		end
		local targets = detect.collect_targets(files, p.cwd)
		-- The names `collect_targets` refused, counted once each.
		local unusual: { [string]: boolean } = {}
		local dropped = 0
		for _, f in files do
			local r = detect.relative(f, p.cwd)
			if not unusual[r] and not qf.is_typable(r) then
				unusual[r] = true
				dropped += 1
			end
		end
		local left_out = `{dropped} file(s) with unusual names were left out.`
		if #targets == 0 then
			pcall(function()
				cx:toast("info", "No uploadable reports", left_out)
			end)
			return
		end
		local parts = { "qf", p.project.package.identifier, "collect" }
		for _, t in targets do
			table.insert(parts, qf.quote_path(t))
		end
		local cmd = table.concat(parts, " ")
		-- Left on the prompt, not run: the person presses Enter.
		tern.pane.write(ev.pane, cmd)
		pcall(function()
			cx:toast("info", `{#targets} new test report(s)`, if dropped > 0 then left_out else "Press Enter to upload them to Qualflare")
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
