--!strict
-- Report files for `qf <id> collect`, shared by the upload offer after a test
-- run and the palette's Upload command: finding them and building the typed
-- command.

local detect = require("./detect")
local qf = require("./qf")

local M = {}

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

return M
