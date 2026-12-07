--!strict
-- Decides which shell commands are test runs, and where their reports land.

local qf = require("./qf")

local M = {}

-- Splits a command line into words (no quote handling; good enough to look
-- at the program and its first arguments).
function M.words(line: string): { string }
	local out = {}
	for w in string.gmatch(line, "%S+") do
		table.insert(out, w)
	end
	return out
end

-- Drops what comes before the real program: `VAR=value` assignments,
-- wrappers such as `npx`, `bunx`, `env`, `time` with their leading flags
-- (`npx --yes`, `env -i`, `sudo -E`), `pnpm exec`/`npm exec`/`pnpm dlx`, and
-- two-word runners such as `bundle exec` and `uv run`.
function M.strip_wrappers(words: { string }): { string }
	local WRAPPERS = { npx = 1, bunx = 1, env = 1, time = 1, sudo = 1, dotenv = 1 }
	local MANAGERS = { pnpm = 1, yarn = 1, bun = 1, npm = 1 } -- `pnpm exec x`, `pnpm dlx x`
	local TWO_WORD: { [string]: string } = { bundle = "exec", uv = "run", poetry = "run", pipenv = "run", pdm = "run", rye = "run" }
	local wrapped = false
	local i = 1
	while i <= #words do
		local w = words[i]
		if string.match(w, "^[%a_][%w_]*=") then
			i += 1
		elseif WRAPPERS[w] then
			wrapped = true
			i += 1
		elseif wrapped and string.sub(w, 1, 1) == "-" then
			i += 1
		elseif (TWO_WORD[w] ~= nil and TWO_WORD[w] == words[i + 1]) or (MANAGERS[w] and (words[i + 1] == "exec" or words[i + 1] == "dlx")) then
			wrapped = true
			i += 2
		else
			break
		end
	end
	return table.move(words, i, #words, 1, {})
end

-- Runners that always mean a test run, whatever their arguments.
local ALWAYS: { [string]: boolean } = {
	jest = true,
	vitest = true,
	mocha = true,
	pytest = true,
	["py.test"] = true,
	maestro = true,
	["cucumber-js"] = true,
	rspec = true,
	phpunit = true,
	xctest = true,
	-- Qualflare's own wrappers for Go and Maestro
	["qualflare-go"] = true,
	["qualflare-maestro"] = true,
}

-- Tools where only one subcommand runs tests.
local SUBCOMMAND: { [string]: string } = {
	go = "test",
	flutter = "test",
	dart = "test",
	playwright = "test",
	cypress = "run",
	wdio = "run",
	detox = "test",
	dotnet = "test",
}

local PACKAGE_MANAGERS: { [string]: boolean } = { npm = true, pnpm = true, yarn = true, bun = true }

-- Package-manager flags that take the next word as their value
-- (`pnpm --filter web test`, `npm --prefix web test`).
local MANAGER_VALUE_FLAGS: { [string]: boolean } = {
	["--filter"] = true,
	["-F"] = true,
	["--prefix"] = true,
	["--dir"] = true,
	["-C"] = true,
	["--cwd"] = true,
	["--workspace"] = true,
}

-- `make`/`just` flags that take the next word as their value (`make -C dir`).
local MAKE_VALUE_FLAGS: { [string]: boolean } = { ["-C"] = true, ["-f"] = true, ["--directory"] = true, ["--file"] = true }

-- Script and target names that mean tests: `test`, `tests`, `e2e`, and
-- `test:e2e`, `test-ci`, `test_unit`, `e2e:ci` and the like; not `testbed`.
local function is_test_name(name: string): boolean
	if name == "test" or name == "tests" or name == "e2e" then
		return true
	end
	return string.match(name, "^test[:%-_]") ~= nil or string.match(name, "^e2e[:%-_]") ~= nil
end

-- Whether any argument after the program (flags skipped) satisfies `pred`.
local function any_arg(words: { string }, pred: (string) -> boolean): boolean
	for i = 2, #words do
		local a = words[i]
		if string.sub(a, 1, 1) ~= "-" and pred(a) then
			return true
		end
	end
	return false
end

-- Whether one simple command, wrappers already stripped, is a test run.
local function is_test_words(words: { string }): boolean
	if #words == 0 then
		return false
	end
	local program = string.match(words[1], "([^/]+)$") or words[1]
	local sub = words[2]

	-- Runners whose name alone means a test run (`vendor/bin/phpunit` too).
	if ALWAYS[program] then
		return true
	end
	-- `python -m pytest`
	if (program == "python" or program == "python3") and sub == "-m" and words[3] == "pytest" then
		return true
	end
	-- `<tool> <subcommand>`: `go test` counts, `go build` doesn't.
	if sub ~= nil and SUBCOMMAND[program] == sub then
		return true
	end
	-- Gradle: any task ending in "test" (`test`, `connectedAndroidTest`, `:app:testDebugUnitTest`).
	if program == "gradle" or program == "gradlew" then
		return any_arg(words, function(a)
			local task = string.match(a, "([^:]+)$") or a
			return string.match(string.lower(task), "test$") ~= nil
		end)
	end
	if program == "mvn" or program == "mvnw" then
		return any_arg(words, function(a)
			return a == "test" or a == "verify" or a == "integration-test"
		end)
	end
	-- Package managers: `npm test`, `npm t`, `npm run test:e2e`, `pnpm e2e`,
	-- `pnpm --filter web test`, `yarn workspace web test`; anything else is
	-- the command it runs (`yarn jest`, `pnpm --filter web exec vitest`).
	if PACKAGE_MANAGERS[program] then
		local i = 2
		while i <= #words do
			local w = words[i]
			if MANAGER_VALUE_FLAGS[w] or w == "workspace" then
				i += 2
			elseif string.sub(w, 1, 1) == "-" then
				i += 1
			else
				break
			end
		end
		local verb = words[i]
		if verb == nil then
			return false
		end
		if program == "npm" and verb == "t" then
			return true
		end
		if verb == "run" or verb == "run-script" then
			local script = words[i + 1]
			return script ~= nil and is_test_name(script)
		end
		if is_test_name(verb) then
			return true
		end
		if verb == "exec" or verb == "dlx" then
			i += 1
		end
		return is_test_words(M.strip_wrappers(table.move(words, i, #words, 1, {})))
	end
	-- `make test`, `make -j4 test-e2e`, `just e2e`; not `make -C test-fixtures build`.
	if program == "make" or program == "just" then
		local i = 2
		while i <= #words do
			local w = words[i]
			if MAKE_VALUE_FLAGS[w] then
				i += 2
			elseif string.sub(w, 1, 1) ~= "-" and is_test_name(w) then
				return true
			else
				i += 1
			end
		end
	end
	return false
end

-- The commands of `line`: its parts between `&&`, `||`, `;` and `|` (no
-- quote handling, like `words`).
function M.simple_commands(line: string): { string }
	local out = {}
	local parts = string.gsub(string.gsub(line, "&&", ";"), "|", ";")
	for part in string.gmatch(parts, "[^;]+") do
		table.insert(out, part)
	end
	return out
end

-- Is `line`, as typed at the prompt, a test run worth offering an upload for?
--
-- The line is split by `simple_commands`, and it counts when any part does:
-- `cd packages/web && npm test`, `go test ./... | tee out.txt`. Each part
-- has its wrappers and `VAR=` prefixes removed, so
-- `CI=1 npx playwright test --project=chromium` is looked at as
-- {"playwright", "test", "--project=chromium"}; the program may still carry a
-- path (`./gradlew`, `vendor/bin/phpunit`).
--
-- Returning true only arms the check: nothing is suggested unless the command
-- also wrote a report file into one of `report_dirs` while it ran.
function M.is_test_command(line: string): boolean
	for _, part in M.simple_commands(line) do
		if is_test_words(M.strip_wrappers(M.words(part))) then
			return true
		end
	end
	return false
end

-- Whether `line` may leave the shell in another folder than it started in:
-- a `cd`, `pushd`, `popd` or zsh's `chdir` anywhere in it. One in a subshell
-- counts too, which only means the offer types full paths.
function M.changes_dir(line: string): boolean
	for w in string.gmatch(line, "[^%s;&|(){}]+") do
		if w == "cd" or w == "pushd" or w == "popd" or w == "chdir" then
			return true
		end
	end
	return false
end

-- Whether a command that ended with `status` should still get the upload
-- prompt: passes and failures yes, a run interrupted with Ctrl-C or killed
-- by a signal (128 + signal, or negative) no, since its report may be partial.
function M.finished_normally(status: number): boolean
	return status >= 0 and status < 128
end

-- Where reports from a run in the project at `root` can land, as absolute
-- directories that exist: `.qualflare/results/` (`/qf-run` writes there) and
-- `qualflare-results/` (the Qualflare reporters' default) at the root and in
-- each package of `package_paths` (relative to `root`, "" for the root
-- package), then `extra`, the `report_dirs` setting's folders, relative to
-- each of those packages.
function M.report_dirs(root: string, package_paths: { string }, extra: { string }?): { string }
	local dirs: { string } = {}
	local function add(d: string)
		if not table.find(dirs, d) then
			table.insert(dirs, d)
		end
	end
	local pkgs: { string } = {}
	for _, path in package_paths do
		table.insert(pkgs, if path == "" then root else root .. "/" .. path)
	end
	local bases = table.clone(pkgs)
	table.insert(bases, 1, root)
	for _, base in bases do
		add(base .. "/.qualflare/results")
		add(base .. "/qualflare-results")
	end
	local list: { string } = extra or {}
	for _, pkg in pkgs do
		for _, d in list do
			add(if string.sub(d, 1, 1) == "/" then d else pkg .. "/" .. d)
		end
	end
	local out = {}
	for _, d in dirs do
		if tern.fs.exists(d) then
			table.insert(out, d)
		end
	end
	return out
end

-- `p` relative to `cwd` when it is inside it, else unchanged (always, when
-- `cwd` is nil).
function M.relative(p: string, cwd: string?): string
	if cwd ~= nil and string.sub(p, 1, #cwd + 1) == cwd .. "/" then
		return string.sub(p, #cwd + 2)
	end
	return p
end

-- What to put after `qf <id> collect`: every file, relative to `cwd` (full
-- paths when it is nil), sorted and without repeats. Names a terminal would
-- act on (control characters) are dropped, since the command is typed into a
-- pane.
function M.collect_targets(files: { string }, cwd: string?): { string }
	local seen: { [string]: boolean } = {}
	local out = {}
	for _, f in files do
		local r = M.relative(f, cwd)
		if not seen[r] and qf.is_typable(r) then
			seen[r] = true
			table.insert(out, r)
		end
	end
	table.sort(out)
	return out
end

return M
