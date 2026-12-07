--!strict
-- Report files for `qf <id> collect`, shared by the upload offer after a test
-- run and the palette's Upload command: finding them, grouping them by
-- package and building the typed command.

local detect = require("./detect")
local project = require("./project")
local qf = require("./qf")

local M = {}

-- Report files typed under one identifier.
export type Group = { identifier: string, files: { string } }

-- The report files under `dirs`, each once; only those changed after
-- `marker` (a file) when it is given. `cx` is the window context the process
-- callback hands over (nil in the host). `err` is set, with no files, when
-- `find` was stopped (its timeout or a signal), since its list may then be
-- partial, or when its answer has no NUL at all, as when the separators got
-- lost on the way.
function M.find(dirs: { string }, marker: string?, cb: (files: { string }, cx: WindowCx?, err: string?) -> ())
	local argv = { "find" }
	for _, d in dirs do
		table.insert(argv, d)
	end
	table.insert(argv, "-type")
	table.insert(argv, "f")
	if marker ~= nil then
		-- `tern.fs` has no mtime, so `find -newer` compares against the file.
		table.insert(argv, "-newer")
		table.insert(argv, marker)
	end
	for _, a in { "(", "-name", "*.json", "-o", "-name", "*.jsonl", "-o", "-name", "*.xml", ")", "-print0" } do
		table.insert(argv, a)
	end
	tern.process.run(argv, { timeout_ms = 5000 }, function(res: ProcessResult, cx: WindowCx?)
		if res.timed_out then
			cb({}, cx, "Searching for reports took too long")
			return
		elseif res.status < 0 then
			cb({}, cx, "Searching for reports stopped early")
			return
		elseif res.stdout ~= "" and string.find(res.stdout, "\0", 1, true) == nil then
			cb({}, cx, "Couldn't read the list of reports")
			return
		end
		-- NUL-separated, so a newline in a file name can't split it in two.
		-- `-print0` ends every name with a NUL: text after the last one is a
		-- name cut short (stdout is capped), so it is left out.
		local seen: { [string]: boolean } = {}
		local files = {}
		for f in string.gmatch(res.stdout, "([^%z]+)%z") do
			if not seen[f] then
				seen[f] = true
				table.insert(files, f)
			end
		end
		cb(files, cx, nil)
	end)
end

-- `qf <identifier> collect <files>` with the files relative to `cwd` (full
-- paths when it is nil), or nil when none can be typed; then how many files
-- it names and how many names `detect.collect_targets` refused (each counted
-- once).
function M.command(identifier: string, files: { string }, cwd: string?): (string?, number, number)
	local targets = detect.collect_targets(files, cwd)
	local unusual: { [string]: boolean } = {}
	local dropped = 0
	for _, f in files do
		local r = detect.relative(f, cwd)
		if not unusual[r] and not qf.is_typable(r) then
			unusual[r] = true
			dropped += 1
		end
	end
	if #targets == 0 then
		return nil, 0, dropped
	end
	local parts = { "qf", qf.quote(identifier), "collect" }
	for _, t in targets do
		table.insert(parts, qf.quote_path(t))
	end
	return table.concat(parts, " "), #targets, dropped
end

-- The toast line for `dropped` refused names.
function M.left_out(dropped: number): string
	return `{dropped} file(s) with unusual names were left out.`
end

-- `files` split by the identifier of the package whose folder holds each one
-- (a file in no package's folder goes to `fallback`): one group per
-- identifier, sorted by it, each keeping its files in order. Names that
-- can't be typed stay in their group; `command` counts them as left out.
function M.by_package(proj: project.Project, files: { string }, fallback: string): { Group }
	local groups: { Group } = {}
	local by_id: { [string]: Group } = {}
	for _, f in files do
		local pkg = project.package_of(proj, f)
		local id = if pkg then pkg.identifier else fallback
		local g = by_id[id]
		if g == nil then
			g = { identifier = id, files = {} }
			by_id[id] = g
			table.insert(groups, g)
		end
		table.insert((g :: Group).files, f)
	end
	table.sort(groups, function(a: Group, b: Group): boolean
		return a.identifier < b.identifier
	end)
	return groups
end

-- One `command` per group, joined with ` && ` so the chain stops at the first
-- upload that fails; groups with nothing to type are skipped. Then the files
-- named, the names left out, and how many groups typed a command. The line
-- is nil when none did.
function M.commands(groups: { Group }, cwd: string?): (string?, number, number, number)
	local parts: { string } = {}
	local typed, dropped = 0, 0
	for _, g in groups do
		local cmd, t, d = M.command(g.identifier, g.files, cwd)
		typed += t
		dropped += d
		if cmd ~= nil then
			table.insert(parts, cmd)
		end
	end
	if #parts == 0 then
		return nil, typed, dropped, 0
	end
	return table.concat(parts, " && "), typed, dropped, #parts
end

-- The report folders to search: every package's, or, when `only` is an
-- identifier, only those of its package(s), without the root's. An `only`
-- that names no package searches the root's.
function M.dirs(proj: project.Project, extra: { string }?, only: string?): { string }
	if only == nil then
		local paths: { string } = {}
		for _, pkg in proj.packages do
			table.insert(paths, pkg.path)
		end
		return detect.report_dirs(proj.root, paths, extra)
	end
	local out: { string } = {}
	local found = false
	for _, pkg in proj.packages do
		if pkg.identifier == only then
			found = true
			local folder = if pkg.path == "" then proj.root else proj.root .. "/" .. pkg.path
			for _, d in detect.report_dirs(folder, { "" }, extra) do
				if not table.find(out, d) then
					table.insert(out, d)
				end
			end
		end
	end
	if not found then
		return detect.report_dirs(proj.root, { "" }, extra)
	end
	return out
end

-- The parts a toast adds to its own title and sub line: ` in {k} packages`
-- after the count when reports span several, and the left-out sentence when
-- names were refused.
function M.summary(packages: number, dropped: number): (string, string?)
	local suffix = if packages == 1 then "" else ` in {packages} packages`
	return suffix, if dropped > 0 then M.left_out(dropped) else nil
end

return M
