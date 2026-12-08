--!strict
-- Runs the `qf` CLI. The plugin never handles tokens: `qf login` keeps them in
-- the user's config, and every call here goes through the CLI.

local M = {}

-- Tern started from the Dock gets a short PATH, so after PATH look in the
-- usual install places too.
local CANDIDATES = {
	"/opt/homebrew/bin/qf",
	"/usr/local/bin/qf",
	"/home/linuxbrew/.linuxbrew/bin/qf",
}

-- The `qf` executable: the `qf_path` setting, then QF_BIN, then each PATH
-- directory, then known install locations, then the bare name. Nothing is
-- cached, so installing qf (or changing the setting) works without a restart.
function M.bin(): string
	local configured = tern.kv.get("qf_path")
	if type(configured) == "string" and configured ~= "" then
		return configured
	end
	local env = tern.getenv("QF_BIN")
	if env and env ~= "" then
		return env
	end
	local list = {}
	for dir in string.gmatch(tern.getenv("PATH") or "", "[^:]+") do
		table.insert(list, dir .. "/qf")
	end
	for _, p in CANDIDATES do
		table.insert(list, p)
	end
	local home = tern.getenv("HOME")
	if home then
		table.insert(list, home .. "/.local/bin/qf")
		table.insert(list, home .. "/go/bin/qf")
	end
	for _, p in list do
		if tern.fs.exists(p) then
			return p
		end
	end
	return "qf"
end

-- What a `qf` exit status means (qualflare-cli cmd/main.go).
function M.explain(status: number): (string, string)
	if status == 0 then
		return "Uploaded", "success"
	elseif status == 3 then
		return "Not logged in", "bad"
	elseif status == 4 then
		return "Forbidden or plan limit", "bad"
	elseif status == 5 then
		return "Not found", "bad"
	elseif status == 7 then
		return "Network or server problem, retry", "warn"
	elseif status == -1 then
		return "Timed out", "warn"
	end
	return "Failed", "bad"
end

-- The title and tone for a read (`launches list`, `overview`) that failed
-- with `status`; `what` names what was being loaded ("launches", "the
-- dashboard"). Status 0 here means qf exited cleanly but printed no JSON.
function M.explain_read(status: number, what: string): (string, string)
	if status == 0 then
		return "Qualflare answered unexpectedly", "bad"
	elseif status == -1 then
		return "Timed out", "warn"
	elseif status == 7 then
		return "Can't reach Qualflare", "warn"
	elseif status == 3 then
		return "Not logged in", "bad"
	elseif status == 4 then
		-- 402 and 403 both exit 4; qf's own error line says which.
		return "No access or plan limit", "bad"
	elseif status == 5 then
		return "Not found", "bad"
	elseif status == 127 then
		return "Can't run qf", "bad"
	end
	return `Couldn't load {what}`, "bad"
end

-- The line of qf's stderr worth showing: the last `Error:` line, else the
-- last line that isn't a `warning: ` or `note: `, else `exit N`.
function M.error_text(stderr: string, status: number): string
	local err, other = nil, nil
	for line in string.gmatch(stderr, "[^\n]+") do
		local t = string.match(line, "^%s*(.-)%s*$") or ""
		if string.sub(t, 1, 6) == "Error:" then
			err = t
		elseif t ~= "" and string.sub(t, 1, 9) ~= "warning: " and string.sub(t, 1, 6) ~= "note: " then
			other = t
		end
	end
	return err or other or `exit {status}`
end

-- Whether a failed `qf … overview --days N` came from a qf without the
-- command: any stderr line names the unknown flag or command.
function M.lacks_overview(stderr: string?): boolean
	if stderr == nil then
		return false
	end
	return string.find(stderr, "unknown flag: --days", 1, true) ~= nil
		or string.find(stderr, 'unknown command "overview"', 1, true) ~= nil
end

-- The body of a pane's error state: qf's own text, unless it is a login
-- failure (exit 3) with nothing on stderr (`err` is nil, empty or the
-- `exit N` fallback), which gets the login line for project `id`.
function M.read_error_text(status: number, err: string?, id: string?): string
	local text = err or ""
	if status == 3 and id ~= nil and (text == "" or string.match(text, "^exit %-?%d+$") ~= nil) then
		return `Run qf login {id} in a terminal.`
	end
	return text
end

-- `out` is the start of stdout when it wasn't JSON, so a caller can tell a
-- help page from, say, a proxy's login page. `stderr` is all of qf's stderr.
export type Result = { ok: boolean, data: any?, status: number, err: string?, out: string?, stderr: string? }

-- Runs `qf <args>`; spawn failures (almost always `qf` missing) come back as
-- status 127 with an install hint. qf gets QF_TIMEOUT=15s (unless the user
-- exported their own) so it gives up and exits 7 on its own; the 30 s kill is
-- only a backstop. No token variable is ever passed (qf reads its own).
local function spawn(args: { string }, cwd: string?, cb: (ProcessResult?, string?) -> ())
	local argv = { M.bin() }
	for _, a in args do
		table.insert(argv, a)
	end
	local opts: ProcessOptions = { cwd = cwd, timeout_ms = 30000 }
	local user_timeout = tern.getenv("QF_TIMEOUT")
	if user_timeout == nil or user_timeout == "" then
		opts.env = { QF_TIMEOUT = "15s" }
	end
	local ok, err = pcall(function()
		tern.process.run(argv, opts, function(res: ProcessResult)
			cb(res, nil)
		end)
	end)
	if not ok then
		cb(nil, "Can't run qf (" .. tostring(err) .. "). Install it with `brew install qualflare/tap/qf`.")
	end
end

-- What a failed run says went wrong.
local function failure(res: ProcessResult): string
	if res.timed_out then
		return "qf didn't answer in time"
	end
	return M.error_text(res.stderr, res.status)
end

-- Runs a read command (`qf <id> launches list`, …) and decodes its JSON.
function M.read(args: { string }, cwd: string?, cb: (Result) -> ())
	spawn(args, cwd, function(res, spawn_err)
		if res == nil then
			cb({ ok = false, status = 127, err = spawn_err })
			return
		end
		if res.timed_out or res.status ~= 0 then
			cb({ ok = false, status = res.status, err = failure(res), stderr = res.stderr })
			return
		end
		local dok, data = pcall(tern.json.decode, res.stdout)
		if not dok then
			cb({ ok = false, status = 0, err = "qf printed something that isn't JSON", out = string.sub(res.stdout, 1, 2000), stderr = res.stderr })
			return
		end
		cb({ ok = true, status = 0, data = data, stderr = res.stderr })
	end)
end

export type Lines = { ok: boolean, lines: { string }, status: number, err: string?, stderr: string? }

-- Runs a command that prints plain lines (`qf projects`): its non-empty
-- lines, trimmed.
function M.lines(args: { string }, cwd: string?, cb: (Lines) -> ())
	spawn(args, cwd, function(res, spawn_err)
		if res == nil then
			cb({ ok = false, lines = {}, status = 127, err = spawn_err })
			return
		end
		if res.timed_out or res.status ~= 0 then
			cb({ ok = false, lines = {}, status = res.status, err = failure(res), stderr = res.stderr })
			return
		end
		local out: { string } = {}
		for line in string.gmatch(res.stdout, "[^\n]+") do
			local t = string.match(line, "^%s*(.-)%s*$")
			if t and t ~= "" then
				table.insert(out, t)
			end
		end
		cb({ ok = true, lines = out, status = 0, stderr = res.stderr })
	end)
end

-- Quotes `s` for a POSIX shell.
function M.quote(s: string): string
	if string.match(s, "^[%w%._/:@%-+=]+$") then
		return s
	end
	return "'" .. string.gsub(s, "'", "'\\''") .. "'"
end

-- False when `s` has a control byte (below 0x20, or 0x7f), a C1 control
-- (U+0080 to U+009F) or bytes that aren't valid UTF-8: typed into a pane, a
-- newline would run the command, and an escape or a stray 0x9b (CSI) would
-- drive the terminal. Also false for the characters that make a typed line
-- display differently from what runs: zero-width and direction marks
-- (U+200B to U+200F), line and paragraph separators (U+2028, U+2029), bidi
-- embeddings and overrides (U+202A to U+202E), bidi isolates (U+2066 to
-- U+2069) and the byte order mark (U+FEFF).
function M.is_typable(s: string): boolean
	return string.find(s, "[\0-\31\127]") == nil
		and utf8.len(s) ~= nil
		and string.find(s, "\194[\128-\159]") == nil
		and string.find(s, "\226\128[\139-\143\168-\174]") == nil -- U+200B-200F, U+2028-202E
		and string.find(s, "\226\129[\166-\169]") == nil -- U+2066-2069
		and string.find(s, "\239\187\191") == nil -- U+FEFF
end

-- Quotes a file argument; a leading `-` or `=` gets `./` so qf can't read it
-- as a flag.
function M.quote_path(p: string): string
	local c = string.sub(p, 1, 1)
	if c == "-" or c == "=" then
		p = "./" .. p
	end
	return M.quote(p)
end

return M
