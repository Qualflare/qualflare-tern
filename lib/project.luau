--!strict
-- Finds the Qualflare project a directory belongs to, from the
-- `.qualflare/test-state.md` that `/qf-init` writes (from Claude Code, Codex,
-- OpenCode or omp).

local M = {}

export type Package = {
	path: string, -- relative to root; "" for the root package
	identifier: string, -- the `qf <identifier>` alias
}

export type Project = {
	root: string, -- absolute directory holding `.qualflare/`
	package: Package, -- the package `cwd` falls in
	packages: { Package },
}

local function parent(dir: string): string?
	local p = string.match(dir, "^(.*)/[^/]+/?$")
	if p == nil then
		return nil
	end
	return if p == "" then "/" else p
end

local function trim(s: string): string
	return (string.gsub(s, "^%s*(.-)%s*$", "%1"))
end

-- Names qf keeps for its own commands, so `qf <name>` never reaches a project.
-- Mirrors `reservedNames` in qualflare-cli's internal/auth/identifier.go
-- (`validate` included).
M.RESERVED = {
	login = true,
	logout = true,
	projects = true,
	version = true,
	["list-formats"] = true,
	formats = true,
	lf = true,
	help = true,
	completion = true,
	__complete = true,
	validate = true,
} :: { [string]: boolean }

-- A project identifier as `qf projects` prints it: not a sentence qf may print
-- instead, not a flag (leading `-`) and not one of qf's own command names.
function M.is_identifier(s: string): boolean
	return string.match(s, "^[%w][%w%-_%.]*$") ~= nil and not M.RESERVED[s]
end

-- A package path that stays inside the project root: relative, no `~`, no `..`.
local function safe_path(path: string): boolean
	if string.sub(path, 1, 1) == "/" or string.sub(path, 1, 1) == "~" then
		return false
	end
	for seg in string.gmatch(path, "[^/]+") do
		if seg == ".." then
			return false
		end
	end
	return true
end

-- Reads the `## Packages` table: `| Path | Identifier |` rows.
function M.parse_packages(text: string): { Package }
	local out: { Package } = {}
	local in_table = false
	for line in string.gmatch(text .. "\n", "([^\n]*)\n") do
		if string.match(line, "^##%s") then
			in_table = string.match(line, "^##%s+Packages%s*$") ~= nil
		elseif in_table then
			local a, b = string.match(line, "^%s*|([^|]*)|([^|]*)|")
			if a and b then
				local path, ident = trim(a), trim(b)
				local is_header = path == "Path" or string.match(path, "^%-+$") ~= nil
				if not is_header and M.is_identifier(ident) and safe_path(path) then
					if path == "(root)" or path == "." then
						path = ""
					end
					path = (string.gsub(path, "/+$", ""))
					table.insert(out, { path = path, identifier = ident })
				end
			end
		end
	end
	return out
end

-- The package whose folder holds `rel`, a path relative to the project root
-- ("" for the root itself): the one with the longest path containing it.
local function deepest(packages: { Package }, rel: string): Package?
	local best: Package? = nil
	for _, p in packages do
		local inside = p.path == "" or rel == p.path or string.sub(rel, 1, #p.path + 1) == p.path .. "/"
		if inside and (best == nil or #p.path > #(best :: Package).path) then
			best = p
		end
	end
	return best
end

-- `dir`/`name`, without doubling the slash when `dir` is "/".
local function join(dir: string, name: string): string
	return if dir == "/" then "/" .. name else dir .. "/" .. name
end

-- Walks up from `cwd` to the nearest directory with `.qualflare/test-state.md`.
-- The walk ends at the Git root (after reading its own test-state.md) and on
-- reaching $HOME, whose test-state.md is never read: neither belongs to a project
-- the terminal is in. A `.git` file (a submodule or linked worktree) does not end
-- the walk, but the test-state.md found above it counts only when it lists that
-- folder as a package.
function M.find(cwd: string): Project?
	local home = tern.getenv("HOME")
	if home then
		home = string.gsub(home, "(.)/+$", "%1")
	end
	cwd = string.gsub(cwd, "(.)/+$", "%1")
	local boundary: string? = nil -- the nearest folder below `dir` with a `.git` file
	local dir: string? = cwd
	while dir do
		if dir == home then
			break
		end
		local state = join(dir, ".qualflare/test-state.md")
		if tern.fs.exists(state) then
			local ok, text = pcall(tern.fs.read, state, 256 * 1024)
			if not ok then
				return nil
			end
			local packages = M.parse_packages(text)
			if #packages == 0 then
				return nil
			end
			local base = if dir == "/" then 2 else #dir + 2
			-- The package whose path is the longest prefix of cwd.
			local rel = if cwd == dir then "" else string.sub(cwd, base)
			local found = deepest(packages, rel)
			if boundary then
				-- A submodule below this state counts only when the cwd is in a
				-- package the state lists at the submodule's folder or below it.
				local sub = string.sub(boundary, base)
				if not found or not (found.path == sub or string.sub(found.path, 1, #sub + 1) == sub .. "/") then
					return nil
				end
			end
			local best = found or packages[1]
			return { root = dir, package = best, packages = packages }
		end
		if dir == "/" or tern.fs.exists(join(dir, ".git/HEAD")) then
			break
		elseif tern.fs.exists(join(dir, ".git")) then
			boundary = boundary or dir
		end
		dir = parent(dir)
	end
	return nil
end

-- The package of `proj` whose folder holds `path` (absolute); nil when
-- `path` is outside the project or in no package's folder.
function M.package_of(proj: Project, path: string): Package?
	local root = proj.root
	local prefix = if root == "/" then "/" else root .. "/"
	if path == root then
		return deepest(proj.packages, "")
	elseif string.sub(path, 1, #prefix) == prefix then
		return deepest(proj.packages, string.sub(path, #prefix + 1))
	end
	return nil
end

-- `find`, remembered for a while per directory: the window calls it from
-- formatters with a 4 ms budget, where walking up the tree each time is too slow.
local CACHE_MS = 15000
local cache: { [string]: { at: number, project: Project? } } = {}

function M.find_cached(cwd: string): Project?
	local now = tern.now()
	local hit = cache[cwd]
	if hit and now - hit.at < CACHE_MS then
		return hit.project
	end
	local p = M.find(cwd)
	cache[cwd] = { at = now, project = p }
	return p
end

return M
