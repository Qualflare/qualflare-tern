-- Plugin tests outside Tern: `luau tests/run.luau` (see README).
local S = require("./stub")
local detect = require("../lib/detect")
local project = require("../lib/project")
local qf = require("../lib/qf")
local reports = require("../lib/reports")
local views = require("../lib/views")
local links = require("../lib/links")
local tab = require("../lib/tab")
local dashboard = require("../lib/dashboard")
local copy = require("../lib/copy")

local passed, failed, pending = 0, 0, 0
local function test(name: string, fn: () -> ())
	S.reset()
	local ok, err = pcall(fn)
	if ok then
		passed += 1
	else
		failed += 1
		print("FAIL " .. name .. "\n     " .. tostring(err))
	end
end
local function eq(a: any, b: any, msg: string?)
	if a ~= b then
		error(`{msg or "values differ"}: expected {tostring(b)}, got {tostring(a)}`, 2)
	end
end
local function has(hay: string, needle: string)
	if not string.find(hay, needle, 1, true) then
		error(`expected to find "{needle}" in: {hay}`, 2)
	end
end
local function no(hay: string, needle: string)
	if string.find(hay, needle, 1, true) then
		error(`expected no "{needle}" in: {hay}`, 2)
	end
end

local function st(over: any): any
	local s: any = { identifier = "demo-app", projects = { "demo-app", "web" }, launches = nil, more = false, loading = false, now = 1763294400, menu_open = false, selected = nil }
	for k, v in over do
		s[k] = v
	end
	return s
end

local STATE = [[
<!-- qualflare-test-state v:1 -->
## Packages
| Path | Identifier |
|------|------------|
| (root) | demo-app |
| packages/web | acme-web |

## Frameworks in use
| Package | Slug | Language | File count | Top-level paths |
|---------|------|----------|------------|-----------------|
| (root) | jest | TypeScript | 3 | src/**/*.test.ts |
]]

---------------------------------------------------------------------------
-- lib
---------------------------------------------------------------------------

test("parse_packages reads the Packages table only", function()
	local p = project.parse_packages(STATE)
	eq(#p, 2)
	eq(p[1].path, "")
	eq(p[1].identifier, "demo-app")
	eq(p[2].path, "packages/web")
	eq(p[2].identifier, "acme-web")
end)

test("find picks the deepest package containing cwd", function()
	S.files["/w/repo/.qualflare/test-state.md"] = STATE
	eq((project.find("/w/repo/packages/web/src") :: any).package.identifier, "acme-web")
	eq((project.find("/w/repo/docs") :: any).package.identifier, "demo-app")
	eq((project.find("/w/repo") :: any).root, "/w/repo")
	eq(project.find("/elsewhere"), nil)
end)

test("project.is_identifier accepts qf's identifiers and refuses the rest", function()
	for _, id in { "demo-app", "web", "a.b", "Acme_1" } do
		eq(project.is_identifier(id), true, `expected is_identifier("{id}")`)
	end
	for _, id in { "", "-x", "--help", ".hidden", "a b", "a/b", "No projects configured." } do
		eq(project.is_identifier(id), false, `expected not is_identifier("{id}")`)
	end
	for _, id in { "login", "logout", "projects", "version", "list-formats", "formats", "lf", "help", "completion", "__complete", "validate" } do
		eq(project.is_identifier(id), false, `expected reserved "{id}" refused`)
	end
end)

test("parse_packages skips reserved identifiers and unsafe paths", function()
	local p = project.parse_packages([[
## Packages
| Path | Identifier |
|------|------------|
| (root) | login |
| ../../.. | evil |
| /etc | abs |
| a/../b | x |
| ~/x | tilde |
| packages/web | acme-web |
]])
	eq(#p, 1)
	eq(p[1].path, "packages/web")
	eq(p[1].identifier, "acme-web")
end)

test("find stops at the Git root", function()
	S.files["/w/.qualflare/test-state.md"] = STATE
	S.files["/w/repo/.git/HEAD"] = ""
	eq(project.find("/w/repo/src"), nil)
	S.files["/w/repo/.qualflare/test-state.md"] = STATE
	eq((project.find("/w/repo/src") :: any).root, "/w/repo")
end)

test("find walks past a submodule .git file when the parent lists it", function()
	S.files["/w/.qualflare/test-state.md"] = STATE
	S.files["/w/.git/HEAD"] = ""
	S.files["/w/packages/web/.git"] = "gitdir: ../../.git/modules/web"
	S.files["/w/packages/web/src/x.ts"] = ""
	for _, cwd in { "/w/packages/web/src", "/w/packages/web" } do
		local p = project.find(cwd) :: any
		eq(p and p.root, "/w", cwd)
		eq(p and p.package.identifier, "acme-web", cwd)
	end
end)

test("find stops at a submodule .git file the parent does not list", function()
	S.files["/w/.qualflare/test-state.md"] = STATE
	S.files["/w/.git/HEAD"] = ""
	S.files["/w/packages/other/.git"] = "gitdir: ../../.git/modules/other"
	S.files["/w/packages/other/src/x.ts"] = ""
	eq(project.find("/w/packages/other/src"), nil)
	S.files["/w/packages/web/.git"] = "gitdir: ../../.git/modules/web"
	S.files["/w/.qualflare/test-state.md"] = [[
## Packages
| Path | Identifier |
|------|------------|
| (root) | demo-app |
]]
	eq(project.find("/w/packages/web/src"), nil)
end)

test("find: a listed package inside an unlisted submodule root is found", function()
	S.files["/w/.qualflare/test-state.md"] = [[
## Packages
| Path | Identifier |
|------|------------|
| libs/shared/a | shared-a |
]]
	S.files["/w/.git/HEAD"] = ""
	S.files["/w/libs/shared/.git"] = "gitdir: ../../.git/modules/shared"
	local p = project.find("/w/libs/shared/a/src") :: any
	eq(p and p.root, "/w")
	eq(p and p.package.identifier, "shared-a")
	eq((project.find("/w/libs/shared/a") :: any).package.identifier, "shared-a")
	-- the submodule's own root is in no listed package
	eq(project.find("/w/libs/shared/src"), nil)
end)

test("find stops at a real .git directory under a submodule's ancestor", function()
	S.files["/w/.qualflare/test-state.md"] = STATE
	S.files["/w/packages/web/.git"] = "gitdir: ../.git/modules/web"
	S.files["/w/packages/.git/HEAD"] = ""
	eq(project.find("/w/packages/web/src"), nil)
	eq(project.find("/w/packages/web"), nil)
end)

test("find: a project at / finds its package", function()
	S.files["/.qualflare/test-state.md"] = STATE
	eq((project.find("/packages/web") :: any).package.identifier, "acme-web")
	eq((project.find("/") :: any).package.identifier, "demo-app")
end)

test("find ignores a trailing slash in cwd", function()
	S.files["/w/repo/.qualflare/test-state.md"] = STATE
	eq((project.find("/w/repo/") :: any).root, "/w/repo")
	eq((project.find("/w/repo//") :: any).root, "/w/repo")
	S.files["/home/u/.qualflare/test-state.md"] = STATE
	eq(project.find("/home/u/"), nil)
	eq(project.find("/home/u//"), nil)
	S.reset()
	eq(project.find("/"), nil)
end)

test("find ignores a test-state.md in the home folder", function()
	S.files["/home/u/.qualflare/test-state.md"] = STATE
	eq(project.find("/home/u/proj"), nil)
	eq(project.find("/home/u"), nil)
end)

test("strip_wrappers drops env assignments and runners", function()
	local w = detect.strip_wrappers(detect.words("CI=1 FOO=bar npx playwright test --project=x"))
	eq(w[1], "playwright")
	eq(w[2], "test")
	local p = detect.strip_wrappers(detect.words("pnpm exec vitest run"))
	eq(p[1], "vitest")
end)

test("collect_targets lists every file, never a directory", function()
	local five = {}
	for i = 1, 5 do
		table.insert(five, `/r/.qualflare/results/junit/T{i}.xml`)
	end
	local t = detect.collect_targets(five, "/r")
	eq(#t, 5)
	for i = 1, 5 do
		eq(t[i], `.qualflare/results/junit/T{i}.xml`)
	end
end)

test("collect_targets drops names with control characters", function()
	local t = detect.collect_targets({ "/r/q/a.json", "/r/q/b\27[31m.json", "/r/q/c\r.json" }, "/r")
	eq(#t, 1)
	eq(t[1], "q/a.json")
end)

test("qf.quote leaves plain paths and quotes the rest", function()
	eq(qf.quote("qualflare-results/a.json"), "qualflare-results/a.json")
	eq(qf.quote("my results/a.json"), "'my results/a.json'")
	eq(qf.quote("it's"), "'it'\\''s'")
end)

test("qf.is_typable", function()
	eq(qf.is_typable("a/b.json"), true)
	eq(qf.is_typable("é.json"), true)
	eq(qf.is_typable("a\nb"), false)
	eq(qf.is_typable("a\27b"), false)
	eq(qf.is_typable("a\127b"), false)
	eq(qf.is_typable("a\155b"), false) -- raw 0x9b
	eq(qf.is_typable("a\194\155b"), false) -- U+009B
	eq(qf.is_typable("\194\128"), false) -- U+0080
	eq(qf.is_typable("\194\159"), false) -- U+009F
	eq(qf.is_typable("a\226\130"), false) -- truncated
	eq(qf.is_typable("a\255b"), false)
	eq(qf.is_typable("\194\160.json"), true) -- U+00A0
	eq(qf.is_typable("日本語.json"), true)
	eq(qf.is_typable("a\240\159\145\141.json"), true)
end)

test("qf.is_typable rejects bidi and format characters", function()
	local function u(cp: number): string
		return "a" .. utf8.char(cp) .. ".json"
	end
	-- each range's edges are rejected, and the code points just outside are not
	for _, range in { { 0x200B, 0x200F }, { 0x2028, 0x2029 }, { 0x202A, 0x202E }, { 0x2066, 0x2069 }, { 0xFEFF, 0xFEFF } } do
		for _, cp in { range[1], range[2] } do
			eq(qf.is_typable(u(cp)), false, string.format("U+%04X", cp))
		end
	end
	for cp = 0x202A, 0x202E do
		eq(qf.is_typable(u(cp)), false, string.format("U+%04X", cp))
	end
	for cp = 0x2066, 0x2069 do
		eq(qf.is_typable(u(cp)), false, string.format("U+%04X", cp))
	end
	for cp = 0x200B, 0x200F do
		eq(qf.is_typable(u(cp)), false, string.format("U+%04X", cp))
	end
	for _, cp in { 0x200A, 0x2010, 0x2027, 0x202F, 0x2065, 0x206A, 0xFEFE, 0xFF00 } do
		eq(qf.is_typable(u(cp)), true, string.format("U+%04X", cp))
	end
	eq(qf.is_typable("rapport-\195\169t\195\169-\230\151\165\230\156\172.json"), true)
	eq(qf.is_typable("\226\128\174gnp.json"), false) -- a right-to-left override, raw bytes
end)

test("qf.quote_path guards a leading dash or equals", function()
	eq(qf.quote_path("-x.json"), "./-x.json")
	eq(qf.quote_path("=a"), "./=a")
	eq(qf.quote_path("a b/-x"), "'a b/-x'")
	eq(qf.quote_path("-a b"), "'./-a b'")
end)

test("qf.explain maps the CLI's exit codes", function()
	eq((qf.explain(0)), "Uploaded")
	eq((qf.explain(3)), "Not logged in")
	eq((qf.explain(4)), "Forbidden or plan limit")
	eq((qf.explain(7)), "Network or server problem, retry")
end)

test("qf.explain_read: titles and tones", function()
	local rows: { { any } } = {
		{ 0, "Qualflare answered unexpectedly", "bad" },
		{ -1, "Timed out", "warn" },
		{ 7, "Can't reach Qualflare", "warn" },
		{ 3, "Not logged in", "bad" },
		{ 4, "No access or plan limit", "bad" },
		{ 5, "Not found", "bad" },
		{ 127, "Can't run qf", "bad" },
	}
	for _, row in rows do
		local title, tone = qf.explain_read(row[1], "launches")
		eq(title, row[2], `title for {row[1]}`)
		eq(tone, row[3], `tone for {row[1]}`)
	end
	local title, tone = qf.explain_read(1, "launches")
	eq(title, "Couldn't load launches")
	eq(tone, "bad")
	eq((qf.explain_read(1, "the dashboard")), "Couldn't load the dashboard")
end)

test("explain_read: exit 4 title", function()
	eq((qf.explain_read(4, "launches")), "No access or plan limit")
end)

test("qf.error_text: a warning first does not hide the error", function()
	eq(qf.error_text("warning: could not save token\nError: get launches: forbidden (status: 403)\n", 4), "Error: get launches: forbidden (status: 403)")
	eq(qf.error_text("Error: first\nwarning: w\nError: second\n", 1), "Error: second")
	eq(qf.error_text("warning: w\nnote: n\n", 7), "exit 7")
	eq(qf.error_text("Usage: x", 1), "Usage: x")
	eq(qf.error_text("", 3), "exit 3")
end)

test("qf.lacks_overview: finds the flag error behind a warning", function()
	eq(qf.lacks_overview("warning: x\nError: unknown flag: --days\n"), true)
	eq(qf.lacks_overview('Error: unknown command "overview" for "qf"'), true)
	eq(qf.lacks_overview("Error: forbidden"), false)
	eq(qf.lacks_overview(nil), false)
end)

test("qf.bin: a failed lookup is not remembered", function()
	S.kv.qf_path = nil
	eq(qf.bin(), "qf")
	S.files["/opt/homebrew/bin/qf"] = ""
	eq(qf.bin(), "/opt/homebrew/bin/qf")
end)

test("qf.bin: a later qf_path takes effect", function()
	S.kv.qf_path = "/x/qf"
	eq(qf.bin(), "/x/qf")
	S.kv.qf_path = "/y/qf"
	eq(qf.bin(), "/y/qf")
end)

test("qf.bin: PATH wins over the fixed directories", function()
	S.kv.qf_path = nil
	S.env.PATH = "/a/bin:/b/bin"
	S.files["/b/bin/qf"] = ""
	S.files["/usr/local/bin/qf"] = ""
	eq(qf.bin(), "/b/bin/qf")
end)

test("qf.bin: qf_path beats QF_BIN beats PATH", function()
	S.kv.qf_path = "/k/qf"
	S.env.QF_BIN = "/e/qf"
	S.env.PATH = "/a/bin"
	S.files["/a/bin/qf"] = ""
	eq(qf.bin(), "/k/qf")
	S.kv.qf_path = nil
	eq(qf.bin(), "/e/qf")
	S.env.QF_BIN = nil
	eq(qf.bin(), "/a/bin/qf")
end)

test("qf.bin: an empty PATH entry is skipped", function()
	S.kv.qf_path = nil
	S.env.PATH = ":/a/bin"
	S.files["/qf"] = ""
	S.files["/a/bin/qf"] = ""
	eq(qf.bin(), "/a/bin/qf")
end)

test("qf: reads give qf 15s and a 30s kill backstop", function()
	qf.read({ "demo-app", "launches", "list" }, nil, function() end)
	eq(S.last_opts.timeout_ms, 30000)
	eq(S.last_opts.env.QF_TIMEOUT, "15s")
end)

test("qf: a QF_TIMEOUT the user set is left alone", function()
	S.env.QF_TIMEOUT = "45s"
	qf.read({ "demo-app", "launches", "list" }, nil, function() end)
	eq(S.last_opts.env == nil or S.last_opts.env.QF_TIMEOUT == nil, true, "QF_TIMEOUT passed over the user's own")
end)

test("qf: no token variable is ever passed", function()
	S.env.QF_TOKEN = "qfp_secret"
	qf.read({ "demo-app", "launches", "list" }, nil, function() end)
	for k in S.last_opts.env or {} do
		eq(string.find(k, "TOKEN", 1, true), nil, `{k} passed to qf`)
	end
end)

---------------------------------------------------------------------------
-- host.luau
---------------------------------------------------------------------------

require("../host")

local LAUNCHES = [[{
  "items": [
    {"seq": 42, "status": "failed", "totalCount": 120, "passedCount": 110, "failedCount": 7, "errorCount": 1, "skippedCount": 2, "flakyCount": 3, "environmentName": "staging", "branch": "feat/checkout", "createdAt": "2026-11-15T14:32:10Z"},
    {"seq": 41, "status": "passed", "totalCount": 118, "passedCount": 118, "failedCount": 0, "skippedCount": 0, "environmentName": "staging", "branch": null, "createdAt": "2026-11-15T09:01:44Z"}
  ],
  "paging": {"page": 1, "pages": 1, "perPage": 20, "totalItems": 2}
}]]
local CLUSTERS = [[{"items": [{"id": 7, "label": "TimeoutError waiting for #pay-button", "summary": "Checkout button never shows", "severity": "high", "failureCount": 5, "lastSeenAt": "2026-11-15T14:32:10Z"}], "paging": {}}]]

local function lines(text: string): { { text: string, links: {} } }
	local out = {}
	for l in string.gmatch(text .. "\n", "([^\n]*)\n") do
		table.insert(out, { text = l, links = {} })
	end
	return out
end

local function key(name: string): any
	return { name = name, ctrl = false, alt = false, shift = false, meta = false }
end

local function plain_projects()
	S.process["/bin/qf projects"] = { status = 0, stdout = "demo-app\nweb\n", stderr = "", timed_out = false }
	S.process["/bin/qf demo-app launches list"] = { status = 0, stdout = LAUNCHES, stderr = "", timed_out = false }
	S.process["/bin/qf web launches list"] = { status = 0, stdout = LAUNCHES, stderr = "", timed_out = false }
end

test("host registers both lenses, the block and the widget", function()
	assert(S.lenses.collect, "collect lens")
	assert(S.lenses.list, "list lens")
	assert(S.blocks.launches, "launches block")
	assert(S.widgets["last-upload"], "widget")
end)

test("collect lens: progress while running, card when done", function()
	local L = S.lenses.collect
	local s = L.open({ line = "qf demo-app collect r.xml", typed = "", program = "qf", args = { "demo-app", "collect", "r.xml" } }, S.effect_cx())
	for _, l in lines("Processing 2 test result file(s)...") do
		L.line(s, l)
	end
	eq(L.view(s).k, "progress")
	for _, l in lines("skipped 1 video attachment(s): upload them with --upload-artifacts=video\nOK Test results collected successfully") do
		L.line(s, l)
	end
	L.finish(s, 0)
	local t = S.text(L.view(s))
	has(t, "Uploaded")
	has(t, "2 file(s)")
	has(t, "skipped 1 video")
	has(t, "Test results collected successfully")
	L.event(s, { ev = "action", act = "open" }, S.effect_cx())
	eq(S.opened[1], "https://app.qualflare.com/project/demo-app/launches")
end)

test("collect lens: exit 3 says how to log in", function()
	local L = S.lenses.collect
	local s = L.open({ line = "", typed = "", program = "qf", args = { "demo-app", "collect", "x" } }, S.effect_cx())
	L.line(s, { text = "ERR no token loaded", links = {} })
	L.finish(s, 3)
	local t = S.text(L.view(s))
	has(t, "Not logged in")
	has(t, "qf login demo-app")
end)

test("collect lens: exit 7 badge and no login hint under QF_TOKEN", function()
	local L = S.lenses.collect
	local busy = L.open({ line = "", typed = "", program = "qf", args = { "demo-app", "collect", "x" } }, S.effect_cx())
	L.line(busy, { text = "Error: collect: failed to send request", links = {} })
	L.finish(busy, 7)
	has(S.text(L.view(busy)), "Network or server problem, retry")
	local s = L.open({ line = "", typed = "", program = "qf", args = { "demo-app", "collect", "x" } }, S.effect_cx())
	L.line(s, {
		text = "Error: collect: unauthorized (status: 401) — QF_TOKEN was rejected; check that the secret is a current token for this project",
		links = {},
	})
	L.finish(s, 3)
	local t = S.text(L.view(s))
	has(t, "Not logged in")
	has(t, "QF_TOKEN was rejected")
	no(t, "qf login demo-app")
end)

test("list lens: raw until JSON parses, then a launches table", function()
	local L = S.lenses.list
	local s = L.open({ line = "", typed = "", program = "qf", args = { "demo-app", "launches", "list" } }, S.effect_cx())
	for _, l in lines(LAUNCHES) do
		L.line(s, l)
	end
	eq(L.view(s), nil, "view before finish")
	L.finish(s, 0)
	local v = L.view(s)
	eq(v.k, "table")
	eq(#v.p.rows, 2)
	eq(v.p.rows[1].id, "launch=42")
	has(S.text(v), "#42")
	has(S.text(v), "110 / 8 / 2")
	-- open button and double-click
	L.event(s, { ev = "action", act = "launch=42" }, S.effect_cx())
	L.event(s, { ev = "activate", item = "launch=41" }, S.effect_cx())
	eq(S.opened[1], "https://app.qualflare.com/project/demo-app/launches?p=launch&p.seq=42&src=tern")
	eq(S.opened[2], "https://app.qualflare.com/project/demo-app/launches?p=launch&p.seq=41&src=tern")
end)

test("list lens: a failed qf leaves raw output", function()
	local L = S.lenses.list
	local s = L.open({ line = "", typed = "", program = "qf", args = { "demo-app", "launches", "list" } }, S.effect_cx())
	L.line(s, { text = "Error: unauthorized", links = {} })
	L.finish(s, 3)
	eq(L.view(s), nil)
end)

test("slugs setting overrides the dashboard slug", function()
	S.kv.slugs = { ["demo-app"] = "demo" }
	local L = S.lenses.list
	local s = L.open({ line = "", typed = "", program = "qf", args = { "demo-app", "clusters", "list" } }, S.effect_cx())
	for _, l in lines(CLUSTERS) do
		L.line(s, l)
	end
	L.finish(s, 0)
	L.event(s, { ev = "action", act = "cluster=7" }, S.effect_cx())
	eq(S.opened[1], "https://app.qualflare.com/project/demo/clusters/7")
end)

test("block loads projects and launches through qf", function()
	S.process["/bin/qf projects"] = { status = 0, stdout = "demo-app\nweb\n", stderr = "", timed_out = false }
	S.process["/bin/qf demo-app launches list"] = { status = 0, stdout = LAUNCHES, stderr = "", timed_out = false }
	local B = S.blocks.launches
	local cx = S.block_cx(5, "/w/repo")
	local s = B.init(cx, { "demo-app" }, nil)
	eq(B.title(s), "Qualflare · demo-app")
	eq(#s.projects, 2)
	eq(S.kv.known_identifiers[2], "web")
	has(S.text(B.view(s, cx).main), "8 of 120 failing")
	B.event(s, { ev = "activate", item = "launch=42" }, cx)
	eq(S.opened[#S.opened], "https://app.qualflare.com/project/demo-app/launches?p=launch&p.seq=42&src=tern")
	B.event(s, { ev = "select", item = "launch=41" }, cx)
	B.event(s, { ev = "action", act = "open" }, cx)
	eq(S.opened[#S.opened], "https://app.qualflare.com/project/demo-app/launches?p=launch&p.seq=41&src=tern")
	eq(B.save(s).identifier, "demo-app")
	eq(B.save(s).selected, 41)
end)

test("block opens on a launch from args and switches project", function()
	plain_projects()
	local B = S.blocks.launches
	local cx = S.block_cx(8, nil)
	local s = B.init(cx, { "demo-app", "41" }, nil)
	eq(s.selected, 41)
	B.event(s, { ev = "change", id = "main.head.start.project", value = "web" }, cx)
	eq(s.identifier, "web")
	eq(s.selected, nil)
	eq(B.title(s), "Qualflare · web")
end)

test("block keeps the selected launch across refresh", function()
	plain_projects()
	local B = S.blocks.launches
	local cx = S.block_cx(9, nil)
	local s = B.init(cx, { "demo-app" }, nil)
	B.event(s, { ev = "select", item = "launch=41" }, cx)
	B.key(s, { name = "r", ctrl = false, alt = false, shift = false, meta = false }, cx)
	eq(s.selected, 41)
	s.selected = 9999
	B.key(s, { name = "r", ctrl = false, alt = false, shift = false, meta = false }, cx)
	eq(s.selected, nil)
end)

test("block moves the selection with arrow keys", function()
	plain_projects()
	local B = S.blocks.launches
	local cx = S.block_cx(12, nil)
	local s = B.init(cx, { "demo-app" }, nil)
	local k = function(name: string): any
		return { name = name, ctrl = false, alt = false, shift = false, meta = false }
	end
	eq(B.key(s, k("down"), cx), true)
	eq(s.selected, 41)
	B.key(s, k("up"), cx)
	eq(s.selected, 42)
	B.key(s, k("enter"), cx)
	eq(S.opened[#S.opened], "https://app.qualflare.com/project/demo-app/launches?p=launch&p.seq=42&src=tern")
	eq(B.key(s, k("x"), cx), false)
end)

test("block pages with Show more", function()
	plain_projects()
	S.process["/bin/qf paged launches list"] = { status = 0, stdout = '{"items":[{"seq":3,"status":"passed"}],"paging":{"page":1,"pages":2}}', stderr = "", timed_out = false }
	S.process["/bin/qf paged launches list --page 2"] = { status = 0, stdout = '{"items":[{"seq":2,"status":"passed"}],"paging":{"page":2,"pages":2}}', stderr = "", timed_out = false }
	local B = S.blocks.launches
	local cx = S.block_cx(11, nil)
	local s = B.init(cx, { "paged" }, nil)
	eq(s.more, true)
	B.event(s, { ev = "action", act = "more" }, cx)
	eq(#s.launches, 2)
	eq(s.more, false)
end)

test("block shows qf's error and the login hint", function()
	plain_projects()
	-- The CLI's no-token error is a generic failure (exit 1) and already says
	-- how to log in: qf's own text wins, the plugin adds nothing.
	S.process["/bin/qf nologin launches list"] = {
		status = 1,
		stdout = "",
		stderr = "Error: no token loaded: set QF_TOKEN in the environment, or run 'qf login <identifier>' (the token is read from a prompt or standard input, never as an argument; `qf login` no longer reads `QF_TOKEN`)\n",
		timed_out = false,
	}
	local B = S.blocks.launches
	local cx = S.block_cx(6, nil)
	local s = B.init(cx, { "nologin" }, nil)
	local t = S.text(B.view(s, cx).main)
	has(t, "no token loaded: set QF_TOKEN")
	no(t, "qf login nologin")
	-- exit 3 with nothing on stderr: the plugin says how to log in
	S.process["/bin/qf nologin launches list"] = { status = 3, stdout = "", stderr = "", timed_out = false }
	local cx2 = S.block_cx(13, nil)
	local s2 = B.init(cx2, { "nologin" }, nil)
	has(S.text(B.view(s2, cx2).main), "Run qf login nologin in a terminal.")
end)

test("launches pane: a non-JSON answer is not titled Uploaded", function()
	plain_projects()
	S.process["/bin/qf demo-app launches list"] = { status = 0, stdout = "<html>login</html>", stderr = "", timed_out = false }
	local B = S.blocks.launches
	local cx = S.block_cx(14, nil)
	local s = B.init(cx, { "demo-app" }, nil)
	local t = S.text(B.view(s, cx).main)
	has(t, "Qualflare answered unexpectedly")
	has(t, "qf printed something that isn't JSON")
	no(t, "Uploaded")
end)

test("launches pane: a timed out qf says so", function()
	plain_projects()
	S.process["/bin/qf demo-app launches list"] = { status = -1, stdout = "", stderr = "", timed_out = true }
	local B = S.blocks.launches
	local cx = S.block_cx(15, nil)
	local s = B.init(cx, { "demo-app" }, nil)
	local t = S.text(B.view(s, cx).main)
	has(t, "Timed out")
	has(t, "qf didn't answer in time")
	no(t, "exit -1")
end)

test("launches pane: exit 7 shows the network title and qf's own line", function()
	plain_projects()
	S.process["/bin/qf demo-app launches list"] = { status = 7, stdout = "", stderr = "warning: w\nError: get launches: failed to send request", timed_out = false }
	local B = S.blocks.launches
	local cx = S.block_cx(16, nil)
	local s = B.init(cx, { "demo-app" }, nil)
	local t = S.text(B.view(s, cx).main)
	has(t, "Can't reach Qualflare")
	has(t, "failed to send request")
	no(t, "warning: w")
end)

test("launches pane: exit 3 shows qf's hint, not a fixed login line", function()
	plain_projects()
	S.process["/bin/qf demo-app launches list"] = {
		status = 3,
		stdout = "",
		stderr = "Error: get launches: unauthorized (status: 401) — QF_TOKEN was rejected; check that the secret is a current token for this project",
		timed_out = false,
	}
	local B = S.blocks.launches
	local cx = S.block_cx(17, nil)
	local s = B.init(cx, { "demo-app" }, nil)
	local t = S.text(B.view(s, cx).main)
	has(t, "QF_TOKEN was rejected")
	no(t, "Run qf login")
	S.process["/bin/qf demo-app launches list"] = { status = 3, stdout = "", stderr = "", timed_out = false }
	local cx2 = S.block_cx(18, nil)
	local s2 = B.init(cx2, { "demo-app" }, nil)
	has(S.text(B.view(s2, cx2).main), "Run qf login demo-app in a terminal.")
end)

test("block without a project explains /qf-init", function()
	local B = S.blocks.launches
	local cx = S.block_cx(7, "/nowhere")
	S.process["/bin/qf projects"] = { status = 0, stdout = "", stderr = "", timed_out = false }
	local s = B.init(cx, {}, nil)
	has(S.text(B.view(s, cx).main), "/qf-init")
end)

test("block buttons hand upload and fix to the window", function()
	plain_projects()
	S.files["/w/repo/.qualflare/test-state.md"] = STATE
	local B = S.blocks.launches
	local cx = S.block_cx(10, "/w/repo")
	local s = B.init(cx, { "demo-app" }, nil)
	B.event(s, { ev = "action", act = "upload" }, cx)
	has(S.opened[#S.opened], "qualflare-tern:upload?id=demo-app")
	B.event(s, { ev = "action", act = "fix" }, cx)
	has(S.opened[#S.opened], "qualflare-tern:fix?id=demo-app")
	has(S.opened[#S.opened], "root=%2Fw%2Frepo")
end)

test("finished qf collect updates the status widget", function()
	S.fire("command_finished", { pane = 1, line = "qf demo-app collect r.xml", status = 0, took_ms = 900 })
	eq(S.kv.last_upload.identifier, "demo-app")
	local w = S.widgets["last-upload"].render(nil)
	eq(w.text, "demo-app: Uploaded")
	eq(w.tone, "success")
	S.fire("command_finished", { pane = 1, line = "qf demo-app collect r.xml --dry-run", status = 1, took_ms = 9 })
	eq(S.kv.last_upload.status, 0, "dry runs don't count")
end)

-- How `real_find` bends its answer, for a `find` that was stopped or whose
-- output got damaged: `status` and `timed_out` replace the result's fields,
-- and `transform` rewrites its stdout last (NULs lost, a name cut short).
type FindShape = { status: number?, timed_out: boolean?, transform: ((stdout: string) -> string)? }

-- A `find` stub that answers like the real one: the files of `fresh` (all
-- newer than any marker) and, when argv has no `-newer`, of `old`, that lie
-- under the folders named in argv. Each file also goes into S.files, so its
-- folders exist. `shape` bends the answer (see FindShape).
local function real_find(fresh: { string }, old: { string }?, shape: FindShape?)
	for _, f in fresh do
		S.files[f] = ""
	end
	for _, f in old or {} do
		S.files[f] = ""
	end
	S.process["find"] = function(argv)
		local dirs = {}
		local i = 2
		while argv[i] ~= nil and string.sub(argv[i], 1, 1) ~= "-" and argv[i] ~= "(" do
			table.insert(dirs, argv[i])
			i += 1
		end
		local pool = table.clone(fresh)
		if not table.find(argv, "-newer") then
			for _, f in old or {} do
				table.insert(pool, f)
			end
		end
		local out = {}
		for _, f in pool do
			for _, d in dirs do
				if string.sub(f, 1, #d + 1) == d .. "/" then
					table.insert(out, f .. "\0")
					break
				end
			end
		end
		local res = { status = 0, stdout = table.concat(out), stderr = "", timed_out = false }
		if shape ~= nil then
			if shape.status ~= nil then
				res.status = shape.status
			end
			if shape.timed_out ~= nil then
				res.timed_out = shape.timed_out
			end
			if shape.transform ~= nil then
				res.stdout = shape.transform(res.stdout)
			end
		end
		return res
	end
end

-- A test command (`line`, `npx jest` by default) runs and finishes in an idle
-- pane at the root of demo-app, having written `fresh`; `find` answers like
-- the real one, bent by `shape`.
local function offer_after(fresh: { string }, shape: FindShape?, line: string?)
	local cmd = line or "npx jest"
	S.files["/w/repo/.qualflare/test-state.md"] = STATE
	S.files["/w/repo/qualflare-results/.keep"] = ""
	S.panes = { { pane = 3, cwd = "/w/repo", program = "zsh", title = "", busy = false } }
	real_find(fresh, nil, shape)
	local real = detect.is_test_command
	detect.is_test_command = function(_line)
		return true
	end
	S.fire("command_started", { pane = 3, line = cmd, cwd = "/w/repo" })
	S.fire("command_finished", { pane = 3, line = cmd, status = 1, took_ms = 4000 })
	detect.is_test_command = real
end

test("a test run that writes reports leaves qf collect on the prompt", function()
	S.files["/w/repo/.qualflare/test-state.md"] = STATE
	S.files["/w/repo/qualflare-results/.keep"] = ""
	S.panes = { { pane = 3, cwd = "/w/repo", program = "zsh", title = "", busy = false } }
	real_find({ "/w/repo/qualflare-results/jest.json" })
	local real = detect.is_test_command
	detect.is_test_command = function(_line)
		return true
	end
	S.fire("command_started", { pane = 3, line = "npx jest", cwd = "/w/repo" })
	S.fire("command_finished", { pane = 3, line = "npx jest", status = 1, took_ms = 4000 })
	detect.is_test_command = real
	eq(#S.writes, 1)
	eq(S.writes[1].text, "qf demo-app collect qualflare-results/jest.json")
	eq(S.toasts[1][2], "1 new test report(s)")
end)

test("no upload offer when the run wrote nothing new", function()
	S.files["/w/repo/.qualflare/test-state.md"] = STATE
	S.files["/w/repo/qualflare-results/.keep"] = ""
	S.panes = { { pane = 3, cwd = "/w/repo", program = "zsh", title = "", busy = false } }
	-- only a report from before the run, which `-newer` leaves out
	real_find({}, { "/w/repo/qualflare-results/old.json" })
	local real = detect.is_test_command
	detect.is_test_command = function(_line)
		return true
	end
	S.fire("command_started", { pane = 3, line = "npx jest", cwd = "/w/repo" })
	S.fire("command_finished", { pane = 3, line = "npx jest", status = 0, took_ms = 4000 })
	detect.is_test_command = real
	eq(#S.writes, 0)
end)

test("upload offer: find uses -print0", function()
	offer_after({})
	local found = false
	for _, argv in S.runs do
		if argv[1] == "find" then
			found = true
			assert(table.find(argv, "-print0"), "find without -print0: " .. table.concat(argv, " "))
		end
	end
	assert(found, "find never ran")
end)

test("upload offer: five junit files are typed as five paths", function()
	local five = {}
	for i = 1, 5 do
		table.insert(five, `/w/repo/.qualflare/results/junit/T{i}.xml`)
	end
	offer_after(five)
	eq(#S.writes, 1)
	eq(
		S.writes[1].text,
		"qf demo-app collect .qualflare/results/junit/T1.xml .qualflare/results/junit/T2.xml .qualflare/results/junit/T3.xml .qualflare/results/junit/T4.xml .qualflare/results/junit/T5.xml"
	)
	eq(S.toasts[1][2], "5 new test report(s)")
end)

test("upload offer: NUL-separated stdout reaches the offer intact", function()
	-- c.json lies outside every searched folder, so find never lists it
	offer_after({ "/w/repo/qualflare-results/a.json", "/w/repo/qualflare-results/b.xml", "/r/qualflare-results/c.json" })
	eq(#S.writes, 1)
	eq(S.writes[1].text, "qf demo-app collect qualflare-results/a.json qualflare-results/b.xml")
	eq(S.toasts[1][2], "2 new test report(s)")
	eq(S.toasts[1][3], "Press Enter to upload them to Qualflare")
end)

test("upload offer: every file dropped types nothing", function()
	offer_after({ "/w/repo/qualflare-results/a\nb.json" })
	eq(#S.writes, 0)
	eq(#S.toasts, 1)
	eq(S.toasts[1][2], "No uploadable reports")
	eq(S.toasts[1][3], "1 file(s) with unusual names were left out.")
end)

test("upload offer: the count is the typed count", function()
	offer_after({ "/w/repo/qualflare-results/a.json", "/w/repo/qualflare-results/b\nc.json" })
	eq(#S.writes, 1)
	eq(S.toasts[1][2], "1 new test report(s)")
end)

test("upload offer: a file name with a newline is not split and is left out", function()
	offer_after({ "/w/repo/qualflare-results/a.json", "/w/repo/qualflare-results/b\nc.json" })
	eq(#S.writes, 1)
	eq(S.writes[1].text, "qf demo-app collect qualflare-results/a.json")
	eq(S.toasts[1][3], "1 file(s) with unusual names were left out.")
end)

-- `find` killed mid-answer: the last name loses its end and its NUL
-- ("b.js" of "b.json").
local function cut_short(s: string): string
	return string.sub(s, 1, -4)
end

test("upload offer: a find that times out types nothing and says so", function()
	-- killed mid-answer: the last name is cut short ("b.js" of "b.json")
	offer_after({ "/w/repo/qualflare-results/a.json", "/w/repo/qualflare-results/b.json" }, { status = -1, timed_out = true, transform = cut_short })
	eq(#S.writes, 0)
	eq(#S.toasts, 1)
	eq(S.toasts[1][2], "Searching for reports took too long")
	eq(S.toasts[1][3], "Nothing was typed.")
end)

test("upload offer: a last name with no NUL after it is left out", function()
	offer_after({ "/w/repo/qualflare-results/a.json", "/w/repo/qualflare-results/b.json" }, { transform = cut_short })
	eq(#S.writes, 1)
	eq(S.writes[1].text, "qf demo-app collect qualflare-results/a.json")
	eq(S.toasts[1][2], "1 new test report(s)")
end)

test("upload offer: an answer that lost its NUL bytes types nothing", function()
	-- NULs stripped: two names run together into one path
	offer_after({ "/w/repo/qualflare-results/a.json", "/w/repo/qualflare-results/b.json" }, {
		transform = function(s)
			return (string.gsub(s, "%z", ""))
		end,
	})
	eq(#S.writes, 0)
	eq(S.toasts[#S.toasts][2], "Couldn't read the list of reports")
	eq(S.toasts[#S.toasts][3], "Nothing was typed.")
	-- cut at the first NUL: only the first name, with nothing after it
	S.writes, S.toasts = {}, {}
	offer_after({ "/w/repo/qualflare-results/a.json", "/w/repo/qualflare-results/b.json" }, {
		transform = function(s)
			return (string.match(s, "^[^%z]*"))
		end,
	})
	eq(#S.writes, 0)
	eq(S.toasts[#S.toasts][2], "Couldn't read the list of reports")
end)

test("reports.find says why a list is missing and keeps only whole names", function()
	local function answer(res: any): ({ string }, string?)
		S.process["find /d"] = res
		local files: { string }, why: string? = {}, nil
		reports.find({ "/d" }, nil, function(f, _cx, err)
			files, why = f, err
		end)
		return files, why
	end
	local f, why = answer({ status = -1, stdout = "/d/a.json\0", stderr = "", timed_out = true })
	eq(#f, 0)
	eq(why, "Searching for reports took too long")
	f, why = answer({ status = -1, stdout = "/d/a.json\0", stderr = "", timed_out = false })
	eq(#f, 0)
	eq(why, "Searching for reports stopped early")
	f, why = answer({ status = 0, stdout = "/d/a.json", stderr = "", timed_out = false })
	eq(#f, 0)
	eq(why, "Couldn't read the list of reports")
	-- find exits 1 when a folder can't be read, after listing the rest
	f, why = answer({ status = 1, stdout = "/d/a.json\0/d/b.json\0/d/c.js", stderr = "find: /d/x: Permission denied", timed_out = false })
	eq(why, nil)
	eq(#f, 2)
	eq(f[2], "/d/b.json")
	f, why = answer({ status = 0, stdout = "", stderr = "", timed_out = false })
	eq(#f, 0)
	eq(why, nil)
end)

test("reports.command counts a C1 or invalid-UTF-8 name as left out", function()
	local cmd, typed, dropped = reports.command("demo-app", { "/w/a\155b.json", "/w/ok.json" }, nil)
	eq(cmd, "qf demo-app collect /w/ok.json")
	eq(typed, 1)
	eq(dropped, 1)
end)

test("reports.by_package groups by package, sorted, strays to the fallback", function()
	S.files["/w/repo/.qualflare/test-state.md"] = STATE
	local proj = project.find("/w/repo") :: project.Project
	local g = reports.by_package(proj, { "/w/repo/packages/web/qualflare-results/b.json", "/w/repo/qualflare-results/a.json", "/elsewhere/c.json" }, "demo-app")
	eq(#g, 2)
	eq(g[1].identifier, "acme-web")
	eq(table.concat(g[1].files, ","), "/w/repo/packages/web/qualflare-results/b.json")
	eq(g[2].identifier, "demo-app")
	eq(table.concat(g[2].files, ","), "/w/repo/qualflare-results/a.json,/elsewhere/c.json")
end)

test("reports.by_package keys groups by identifier", function()
	local pa = { path = "a", identifier = "same" }
	local proj: project.Project = { root = "/w", packages = { pa, { path = "b", identifier = "same" } }, package = pa }
	local g = reports.by_package(proj, { "/w/a/x.json", "/w/b/y.json" }, "same")
	eq(#g, 1)
	eq(#g[1].files, 2)
end)

test("reports.commands joins one command per package with &&", function()
	local groups = {
		{ identifier = "acme-web", files = { "/w/repo/packages/web/qualflare-results/b.json" } },
		{ identifier = "demo-app", files = { "/w/repo/qualflare-results/a.json", "/elsewhere/c.json" } },
	}
	local cmd, typed, dropped, n = reports.commands(groups, nil)
	eq(cmd, "qf acme-web collect /w/repo/packages/web/qualflare-results/b.json && qf demo-app collect /elsewhere/c.json /w/repo/qualflare-results/a.json")
	eq(typed, 3); eq(dropped, 0); eq(n, 2)
	local c2, t2, d2, n2 = reports.commands({ { identifier = "acme-web", files = { "/w/b\nc.json" } }, groups[2] }, nil)
	eq(c2, "qf demo-app collect /elsewhere/c.json /w/repo/qualflare-results/a.json")
	eq(t2, 2); eq(d2, 1); eq(n2, 1)
	local c3, t3, d3, n3 = reports.commands({ { identifier = "acme-web", files = { "/w/b\nc.json" } } }, nil)
	eq(c3, nil); eq(t3, 0); eq(d3, 1); eq(n3, 0)
end)

test("reports.dirs and reports.summary", function()
	S.files["/w/repo/.qualflare/test-state.md"] = STATE
	S.files["/w/repo/qualflare-results/.keep"] = ""
	S.files["/w/repo/packages/web/qualflare-results/.keep"] = ""
	local proj = project.find("/w/repo") :: project.Project
	local all = reports.dirs(proj, nil, nil)
	local web = reports.dirs(proj, nil, "acme-web")
	assert(table.find(all, "/w/repo/qualflare-results") and table.find(all, "/w/repo/packages/web/qualflare-results"), "all packages")
	assert(table.find(web, "/w/repo/packages/web/qualflare-results") and not table.find(web, "/w/repo/qualflare-results"), "only web")
	local suffix, left = reports.summary(1, 0)
	eq(suffix, ""); eq(left, nil)
	suffix, left = reports.summary(2, 3)
	eq(suffix, " in 2 packages"); eq(left, "3 file(s) with unusual names were left out.")
end)

test("command_started records the marker per project root", function()
	S.files["/w/repo/.qualflare/test-state.md"] = STATE
	S.fire("command_started", { pane = 4, line = "npm test", cwd = "/w/repo/src" })
	eq(type(S.kv.last_runs), "table", "last_runs recorded")
	eq(S.kv.last_runs["/w/repo"], "/data/markers/4")
	eq(S.files["/data/markers/4"], "", "the marker file is written")
	S.fire("command_started", { pane = 6, line = "npm test", cwd = "/w/repo" })
	eq(S.kv.last_runs["/w/repo"], "/data/markers/6", "the newest run wins")
	S.kv.auto_prompt = false
	S.fire("command_started", { pane = 7, line = "npm test", cwd = "/w/repo" })
	eq(S.kv.last_runs["/w/repo"], "/data/markers/7", "recorded with the upload prompt off too")
end)

test("report_dirs covers the root and every package's report folders", function()
	for _, f in {
		"/w/repo/.qualflare/results/a",
		"/w/repo/qualflare-results/a",
		"/w/repo/packages/web/.qualflare/results/a",
		"/w/repo/packages/web/qualflare-results/a",
		"/w/repo/packages/web/out/a",
		"/abs/a",
	} do
		S.files[f] = ""
	end
	local d = detect.report_dirs("/w/repo", { "", "packages/web" }, { "out", "/abs" })
	eq(
		table.concat(d, " "),
		"/w/repo/.qualflare/results /w/repo/qualflare-results /w/repo/packages/web/.qualflare/results /w/repo/packages/web/qualflare-results /abs /w/repo/packages/web/out"
	)
	eq(table.concat(detect.report_dirs("/w/repo", { "" }, nil), " "), "/w/repo/.qualflare/results /w/repo/qualflare-results")
end)

test("project.package_of picks the package whose folder holds a path", function()
	S.files["/w/repo/.qualflare/test-state.md"] = STATE
	local p = project.find("/w/repo") :: any
	eq(project.package_of(p, "/w/repo/packages/web/qualflare-results/a.json").identifier, "acme-web")
	eq(project.package_of(p, "/w/repo/qualflare-results/a.json").identifier, "demo-app")
	eq(project.package_of(p, "/w/repo/packages/webapp/a.json").identifier, "demo-app")
	eq(project.package_of(p, "/w/repo-old/a.json"), nil)
	eq(project.package_of(p, "/elsewhere/a.json"), nil)
	S.files["/v/.qualflare/test-state.md"] = "## Packages\n| Path | Identifier |\n|---|---|\n| web | v-web |\n"
	local v = project.find("/v/web") :: any
	eq(project.package_of(v, "/v/qualflare-results/a.json"), nil, "no package holds the root's own folder")
end)

test("detect.changes_dir spots a folder change anywhere in the line", function()
	for _, l in { "cd packages/web && npm test", "npm test; cd ..", "(cd web && npm test)", "pushd web && npm test", "{ cd web; npm test; }", "FOO=1 cd web&&npm test" } do
		eq(detect.changes_dir(l), true, `expected changes_dir("{l}")`)
	end
	for _, l in { "npm test", "pnpm --filter web test", "npx jest --cd", "go test ./cdk/..." } do
		eq(detect.changes_dir(l), false, `expected not changes_dir("{l}")`)
	end
end)

test("monorepo: a --filter run from the root offers the package's reports under its identifier", function()
	S.files["/w/repo/.qualflare/test-state.md"] = STATE
	S.panes = { { pane = 3, cwd = "/w/repo", program = "zsh", title = "", busy = false } }
	real_find({ "/w/repo/packages/web/qualflare-results/a.json" })
	S.fire("command_started", { pane = 3, line = "pnpm --filter web test", cwd = "/w/repo" })
	S.fire("command_finished", { pane = 3, line = "pnpm --filter web test", status = 1, took_ms = 4000 })
	eq(#S.writes, 1)
	eq(S.writes[1].text, "qf acme-web collect packages/web/qualflare-results/a.json")
	eq(S.toasts[#S.toasts][2], "1 new test report(s)")
end)

test("upload offer: a run inside a package offers its own .qualflare/results", function()
	S.files["/w/repo/.qualflare/test-state.md"] = STATE
	S.panes = { { pane = 3, cwd = "/w/repo/packages/web", program = "zsh", title = "", busy = false } }
	real_find({ "/w/repo/packages/web/.qualflare/results/junit/T1.xml" })
	S.fire("command_started", { pane = 3, line = "npm test", cwd = "/w/repo/packages/web" })
	S.fire("command_finished", { pane = 3, line = "npm test", status = 1, took_ms = 4000 })
	eq(#S.writes, 1)
	eq(S.writes[1].text, "qf acme-web collect .qualflare/results/junit/T1.xml")
end)

test("monorepo: after a cd the offer types full paths", function()
	S.files["/w/repo/.qualflare/test-state.md"] = STATE
	S.panes = { { pane = 3, cwd = "/w/repo", program = "zsh", title = "", busy = false } }
	real_find({ "/w/repo/qualflare-results/a.json" })
	local line = "cd packages/web && npm test"
	S.fire("command_started", { pane = 3, line = line, cwd = "/w/repo" })
	-- Tern may not show the new folder yet: the cd in the line is enough
	S.fire("command_finished", { pane = 3, line = line, status = 0, took_ms = 4000 })
	eq(#S.writes, 1)
	eq(S.writes[1].text, "qf demo-app collect /w/repo/qualflare-results/a.json")
end)

test("upload offer: full paths when Tern shows the shell in another folder or none", function()
	S.files["/w/repo/.qualflare/test-state.md"] = STATE
	S.panes = { { pane = 3, cwd = "/w/repo", program = "zsh", title = "", busy = false } }
	real_find({ "/w/repo/qualflare-results/a.json" })
	S.fire("command_started", { pane = 3, line = "npm test", cwd = "/w/repo" })
	S.panes[1].cwd = "/w/repo/docs" -- an alias or function moved the shell
	S.fire("command_finished", { pane = 3, line = "npm test", status = 0, took_ms = 4000 })
	eq(#S.writes, 1)
	eq(S.writes[1].text, "qf demo-app collect /w/repo/qualflare-results/a.json")
	S.panes[1].cwd = "/w/repo"
	S.fire("command_started", { pane = 3, line = "npm test", cwd = "/w/repo" })
	S.panes[1].cwd = nil
	S.fire("command_finished", { pane = 3, line = "npm test", status = 0, took_ms = 4000 })
	eq(#S.writes, 2)
	eq(S.writes[2].text, "qf demo-app collect /w/repo/qualflare-results/a.json")
end)

test("monorepo: reports from two packages are typed one command per package", function()
	S.files["/w/repo/.qualflare/test-state.md"] = STATE
	S.panes = { { pane = 3, cwd = "/w/repo", program = "zsh", title = "", busy = false } }
	real_find({ "/w/repo/qualflare-results/a.json", "/w/repo/packages/web/qualflare-results/b.json" })
	S.fire("command_started", { pane = 3, line = "pnpm -r test", cwd = "/w/repo" })
	S.fire("command_finished", { pane = 3, line = "pnpm -r test", status = 0, took_ms = 4000 })
	eq(#S.writes, 1)
	eq(S.writes[1].text, "qf acme-web collect packages/web/qualflare-results/b.json && qf demo-app collect qualflare-results/a.json")
	eq(S.toasts[#S.toasts][2], "2 new test report(s) in 2 packages")
	eq(S.toasts[#S.toasts][3], "One qf collect per package. Press Enter to upload.")
end)

test("monorepo: a chain after a cd uses full paths", function()
	S.files["/w/repo/.qualflare/test-state.md"] = STATE
	S.panes = { { pane = 3, cwd = "/w/repo", program = "zsh", title = "", busy = false } }
	real_find({ "/w/repo/qualflare-results/a.json", "/w/repo/packages/web/qualflare-results/b.json" })
	local line = "cd packages/web && npm test"
	S.fire("command_started", { pane = 3, line = line, cwd = "/w/repo" })
	S.fire("command_finished", { pane = 3, line = line, status = 0, took_ms = 4000 })
	eq(#S.writes, 1)
	eq(S.writes[1].text, "qf acme-web collect /w/repo/packages/web/qualflare-results/b.json && qf demo-app collect /w/repo/qualflare-results/a.json")
	eq(S.toasts[#S.toasts][2], "2 new test report(s) in 2 packages")
	eq(S.toasts[#S.toasts][3], "One qf collect per package. Press Enter to upload.")
end)

test("monorepo: a chain uses full paths when Tern shows the pane in another folder", function()
	S.files["/w/repo/.qualflare/test-state.md"] = STATE
	S.panes = { { pane = 3, cwd = "/w/repo", program = "zsh", title = "", busy = false } }
	real_find({ "/w/repo/qualflare-results/a.json", "/w/repo/packages/web/qualflare-results/b.json" })
	S.fire("command_started", { pane = 3, line = "pnpm -r test", cwd = "/w/repo" })
	S.panes[1].cwd = "/w/repo/packages/web"
	S.fire("command_finished", { pane = 3, line = "pnpm -r test", status = 0, took_ms = 4000 })
	eq(#S.writes, 1)
	eq(S.writes[1].text, "qf acme-web collect /w/repo/packages/web/qualflare-results/b.json && qf demo-app collect /w/repo/qualflare-results/a.json")
	eq(S.toasts[#S.toasts][2], "2 new test report(s) in 2 packages")
	eq(S.toasts[#S.toasts][3], "One qf collect per package. Press Enter to upload.")
end)

test("monorepo: an unusable group does not block the others", function()
	S.files["/w/repo/.qualflare/test-state.md"] = STATE
	S.panes = { { pane = 3, cwd = "/w/repo", program = "zsh", title = "", busy = false } }
	real_find({ "/w/repo/qualflare-results/a.json", "/w/repo/packages/web/qualflare-results/b\nc.json" })
	S.fire("command_started", { pane = 3, line = "pnpm -r test", cwd = "/w/repo" })
	S.fire("command_finished", { pane = 3, line = "pnpm -r test", status = 0, took_ms = 4000 })
	eq(#S.writes, 1)
	eq(S.writes[1].text, "qf demo-app collect qualflare-results/a.json")
	eq(S.toasts[#S.toasts][2], "1 new test report(s)")
	eq(S.toasts[#S.toasts][3], "1 file(s) with unusual names were left out.")
end)

test("monorepo: every group unusable types nothing", function()
	S.files["/w/repo/.qualflare/test-state.md"] = STATE
	S.panes = { { pane = 3, cwd = "/w/repo", program = "zsh", title = "", busy = false } }
	real_find({ "/w/repo/qualflare-results/a\nb.json", "/w/repo/packages/web/qualflare-results/b\nc.json" })
	S.fire("command_started", { pane = 3, line = "pnpm -r test", cwd = "/w/repo" })
	S.fire("command_finished", { pane = 3, line = "pnpm -r test", status = 0, took_ms = 4000 })
	eq(#S.writes, 0)
	eq(S.toasts[#S.toasts][2], "No uploadable reports")
	eq(S.toasts[#S.toasts][3], "2 file(s) with unusual names were left out.")
end)

test("monorepo: a 300-file chain across 3 packages is typed whole", function()
	S.files["/w/repo/.qualflare/test-state.md"] = "## Packages\n| Path | Identifier |\n|---|---|\n| (root) | demo-app |\n| packages/web | acme-web |\n| packages/api | acme-api |\n"
	S.panes = { { pane = 3, cwd = "/w/repo", program = "zsh", title = "", busy = false } }
	local fresh = {}
	for _, dir in { "/w/repo", "/w/repo/packages/web", "/w/repo/packages/api" } do
		for i = 1, 100 do
			table.insert(fresh, `{dir}/qualflare-results/r{i}.json`)
		end
	end
	real_find(fresh)
	S.fire("command_started", { pane = 3, line = "pnpm -r test", cwd = "/w/repo" })
	S.fire("command_finished", { pane = 3, line = "pnpm -r test", status = 0, took_ms = 4000 })
	eq(#S.writes, 1)
	local text = S.writes[1].text
	eq(select(2, string.gsub(text, "%.json", "")), 300)
	eq(select(2, string.gsub(text, " && ", "")), 2)
	eq(S.toasts[#S.toasts][2], "300 new test report(s) in 3 packages")
end)

---------------------------------------------------------------------------
-- window.luau
---------------------------------------------------------------------------

require("../window")

test("window registers commands and Carly exports", function()
	for _, id in { "launches", "upload", "dashboard", "fix", "toggle_prompt" } do
		assert(S.commands[id], "command " .. id)
	end
	assert(S.exports.launches and S.exports.clusters and S.exports.project, "exports")
end)

test("Show launches opens the block in a pane beside the focused one", function()
	S.files["/w/repo/.qualflare/test-state.md"] = STATE
	S.panes = { { pane = 3, cwd = "/w/repo/packages/web", title = "" } }
	local cx = S.window_cx(3)
	S.commands.launches.run(cx)
	eq(cx.blocks[1][1], "qualflare.launches")
	eq(cx.blocks[1][2][1], "acme-web")
	eq(cx.blocks[1][3], "beside")
end)

test("Fix with omp starts an agent on qf-fix at the project root", function()
	S.files["/w/repo/.qualflare/test-state.md"] = STATE
	S.panes = { { pane = 3, cwd = "/w/repo/src", title = "" } }
	S.commands.fix.run(S.window_cx(3))
	eq(S.runs[1][1], "agent")
	eq(S.runs[1][2], "/skill:qf-fix")
	eq(S.runs[1][3], "/w/repo")
end)

test("route opens launch links from terminals in the tab", function()
	S.kv.known_identifiers = { "demo-app" }
	S.panes = { { pane = 1, kind = "terminal", cwd = "/w/repo", title = "" } }
	local d = S.routes[1]({ url = "https://app.qualflare.com/project/demo-app/launches?p=launch&p.seq=42", pane = 1, mods = {} }, S.window_cx(1))
	eq(d.block, "qualflare.launches")
	eq(d.args[1], "demo-app")
	eq(d.args[2], "42")
end)

test("route knows the focused pane's project without qf projects", function()
	S.files["/w/repo/.qualflare/test-state.md"] = STATE
	S.panes = { { pane = 1, kind = "terminal", cwd = "/w/repo/packages/web", title = "" } }
	local d = S.routes[1]({ url = "https://app.qualflare.com/project/acme-web/launches?p=launch&p.seq=3", pane = 1, mods = {} }, S.window_cx(1))
	eq(d.args[1], "acme-web")
end)

test("route ignores links from non-terminal panes", function()
	S.kv.known_identifiers = { "demo-app" }
	S.panes = { { pane = 2, kind = "plugin", cwd = "", title = "" } }
	eq(S.routes[1]({ url = "https://app.qualflare.com/project/demo-app/launches?p=launch&p.seq=42", pane = 2, mods = {} }, S.window_cx(2)), nil)
end)

test("route passes links for unknown slugs", function()
	S.kv.known_identifiers = { "demo-app" }
	S.panes = { { pane = 1, kind = "terminal", cwd = "/elsewhere", title = "" } }
	eq(S.routes[1]({ url = "https://app.qualflare.com/project/other/launches?p=launch&p.seq=1", pane = 1, mods = {} }, S.window_cx(1)), nil)
end)

test("route_links=false passes every Qualflare link", function()
	S.kv.known_identifiers = { "demo-app" }
	S.kv.route_links = false
	S.panes = { { pane = 1, kind = "terminal", cwd = "/w/repo", title = "" } }
	eq(S.routes[1]({ url = "https://app.qualflare.com/project/demo-app/launches?p=launch&p.seq=42", pane = 1, mods = {} }, S.window_cx(1)), nil)
end)

-- What Carly hands an export: records the outcome instead of answering.
local function fake_call(): any
	local call: any = { failed = nil, replied = nil }
	function call:fail(msg: string)
		self.failed = msg
	end
	function call:reply(data: any)
		self.replied = data
	end
	function call:wait(ms: number)
		self.waited = ms
	end
	return call
end

test("carly launches export refuses an identifier that is a qf subcommand", function()
	for _, id in { "login", "logout", "validate" } do
		local call = fake_call()
		S.exports.launches.fn(id, S.window_cx(nil), call)
		has(call.failed or "", "Not a Qualflare identifier")
		eq(call.replied, nil, `no reply for {id}`)
	end
	eq(#S.runs, 0, "no qf run")
end)

test("carly clusters export refuses flag-like ids", function()
	for _, id in { "--help", "-x", "a b" } do
		local call = fake_call()
		S.exports.clusters.fn(id, S.window_cx(nil), call)
		has(call.failed or "", "Not a Qualflare identifier")
	end
	eq(#S.runs, 0, "no qf run")
end)

test("carly launches export runs qf for a valid id", function()
	S.process["/bin/qf web launches list"] = { status = 0, stdout = LAUNCHES, stderr = "", timed_out = false }
	local call = fake_call()
	S.exports.launches.fn("web", S.window_cx(nil), call)
	eq(call.failed, nil, "no failure")
	assert(call.replied ~= nil, "replied")
	eq(#S.runs, 1)
	eq(table.concat(S.runs[1], " "), "/bin/qf web launches list")
	eq(#S.runs[1], 4)
end)

test("carly launches and clusters exports wait 35000", function()
	S.process["/bin/qf web launches list"] = { status = 0, stdout = LAUNCHES, stderr = "", timed_out = false }
	S.process["/bin/qf web clusters list"] = { status = 0, stdout = "[]", stderr = "", timed_out = false }
	local call = fake_call()
	S.exports.launches.fn("web", S.window_cx(nil), call)
	eq(call.waited, 35000, "launches")
	local call2 = fake_call()
	S.exports.clusters.fn("web", S.window_cx(nil), call2)
	eq(call2.waited, 35000, "clusters")
end)

test("carly export falls back to the focused project when no id is given", function()
	S.files["/w/repo/.qualflare/test-state.md"] = STATE
	S.panes = { { pane = 3, kind = "terminal", cwd = "/w/repo", title = "" } }
	S.process["/bin/qf demo-app launches list"] = { status = 0, stdout = LAUNCHES, stderr = "", timed_out = false }
	local call = fake_call()
	S.exports.launches.fn(nil, S.window_cx(3), call)
	eq(call.failed, nil, "no failure")
	assert(call.replied ~= nil, "replied")
	eq(table.concat(S.runs[1], " "), "/bin/qf demo-app launches list")
end)

test("known_identifiers drops entries that are not identifiers", function()
	S.kv.known_identifiers = { "login", "web" }
	S.panes = { { pane = 1, kind = "terminal", cwd = "/elsewhere", title = "" } }
	eq(S.routes[1]({ url = "https://app.qualflare.com/project/login/launches?p=launch&p.seq=3", pane = 1, mods = {} }, S.window_cx(1)), nil)
	local d = S.routes[1]({ url = "https://app.qualflare.com/project/web/launches?p=launch&p.seq=3", pane = 1, mods = {} }, S.window_cx(1))
	eq(d.block, "qualflare.launches")
	eq(d.args[1], "web")
	eq(d.args[2], "3")
end)

test("bridge fix starts omp at the project root; upload types into a terminal", function()
	S.files["/w/repo/.qualflare/test-state.md"] = STATE
	S.files["/w/repo/qualflare-results/.keep"] = ""
	S.panes = { { pane = 3, kind = "plugin", cwd = "", title = "", block = "qualflare.launches" } }
	local cx = S.window_cx(3)
	local d = S.routes[1]({ url = "qualflare-tern:fix?id=demo-app&root=%2Fw%2Frepo", pane = 3, mods = {} }, cx)
	eq(d.handled, true)
	local r = S.runs[#S.runs]
	eq(r[2], "/skill:qf-fix")
	eq(r[3], "/w/repo")
	S.panes = {
		{ pane = 3, kind = "plugin", cwd = "", title = "", block = "qualflare.launches" },
		{ pane = 5, kind = "terminal", cwd = "/elsewhere", title = "", at_prompt = true },
		{ pane = 4, kind = "terminal", cwd = "/w/repo", title = "", at_prompt = true },
	}
	real_find({ "/w/repo/qualflare-results/a.json" })
	S.routes[1]({ url = "qualflare-tern:upload?id=demo-app&root=%2Fw%2Frepo", pane = 3, mods = {} }, cx)
	eq(S.writes[#S.writes].pane, 4)
	eq(S.writes[#S.writes].text, "qf demo-app collect qualflare-results/a.json")
end)

test("bridge upload with no terminal in the project says where to open one", function()
	S.files["/w/repo/.qualflare/test-state.md"] = STATE
	S.files["/w/repo/qualflare-results/.keep"] = ""
	S.panes = { { pane = 3, kind = "plugin", cwd = "", title = "", block = "qualflare.launches" } }
	S.routes[1]({ url = "qualflare-tern:upload?id=demo-app&root=%2Fw%2Frepo", pane = 3, mods = {} }, S.window_cx(3))
	eq(#S.writes, 0)
	has(S.toasts[#S.toasts][2], "Open a terminal in /w/repo")
end)

-- The palette's Upload command, run with pane 3 focused; call `real_find`
-- first for `find`'s answers. By default pane 3 is an idle terminal at the
-- root of demo-app.
local function upload_from(panes: { any }?)
	S.files["/w/repo/.qualflare/test-state.md"] = STATE
	S.panes = panes or { { pane = 3, kind = "terminal", cwd = "/w/repo", title = "", at_prompt = true } }
	S.commands.upload.run(S.window_cx(3))
end

-- The argv of every `find` that ran.
local function find_runs(): { { string } }
	local out = {}
	for _, argv in S.runs do
		if argv[1] == "find" then
			table.insert(out, argv)
		end
	end
	return out
end

test("upload command: reports from every report folder are typed", function()
	-- c.json lies outside every searched folder, so find never lists it
	real_find({ "/w/repo/qualflare-results/b.json", "/w/repo/.qualflare/results/a.xml", "/elsewhere/c.json" })
	upload_from()
	local f = find_runs()
	eq(#f, 1)
	assert(table.find(f[1], "/w/repo/.qualflare/results"), "find skips .qualflare/results: " .. table.concat(f[1], " "))
	assert(table.find(f[1], "/w/repo/qualflare-results"), "find skips qualflare-results: " .. table.concat(f[1], " "))
	eq(#S.writes, 1)
	eq(S.writes[1].pane, 3)
	eq(S.writes[1].text, "qf demo-app collect .qualflare/results/a.xml qualflare-results/b.json")
	eq(S.toasts[#S.toasts][2], "Typed an upload of 2 report(s)")
	eq(S.toasts[#S.toasts][3], "Check the list, then press Enter.")
end)

test("upload command: uses the marker of the last test run", function()
	S.kv.last_runs = { ["/w/repo"] = "/data/markers/5" }
	S.files["/data/markers/5"] = ""
	real_find({ "/w/repo/qualflare-results/b.json" })
	upload_from()
	local f = find_runs()
	eq(#f, 1)
	local i = table.find(f[1], "-newer")
	assert(i, "find without -newer: " .. table.concat(f[1], " "))
	eq(f[1][(i :: number) + 1], "/data/markers/5")
	eq(S.writes[1].text, "qf demo-app collect qualflare-results/b.json")
	eq(S.toasts[#S.toasts][3], "Check the list, then press Enter.")
end)

test("upload command: with no new reports it falls back to all and says so", function()
	S.kv.last_runs = { ["/w/repo"] = "/data/markers/5" }
	S.files["/data/markers/5"] = ""
	real_find({}, { "/w/repo/qualflare-results/old.json" })
	upload_from()
	eq(#find_runs(), 2)
	eq(#S.writes, 1)
	eq(S.writes[1].text, "qf demo-app collect qualflare-results/old.json")
	eq(S.toasts[#S.toasts][2], "Typed an upload of 1 report(s)")
	eq(S.toasts[#S.toasts][3], "No new reports since your last test run, so this includes older ones.")
end)

test("upload command: no reports at all", function()
	S.files["/w/repo/.qualflare/results/.keep"] = ""
	S.files["/w/repo/qualflare-results/.keep"] = ""
	real_find({})
	upload_from()
	eq(#S.writes, 0)
	eq(S.toasts[#S.toasts][2], "No reports found")
	eq(S.toasts[#S.toasts][3], "Looked in: .qualflare/results, qualflare-results")
end)

test("upload command: unusual names are left out and counted", function()
	real_find({ "/w/repo/qualflare-results/a.json", "/w/repo/qualflare-results/b\nc.json" })
	upload_from()
	eq(S.writes[1].text, "qf demo-app collect qualflare-results/a.json")
	eq(S.toasts[#S.toasts][2], "Typed an upload of 1 report(s)")
	eq(S.toasts[#S.toasts][3], "Check the list, then press Enter. 1 file(s) with unusual names were left out.")
	S.writes, S.toasts = {}, {}
	real_find({ "/w/repo/qualflare-results/b\nc.json" })
	upload_from()
	eq(#S.writes, 0)
	eq(S.toasts[#S.toasts][2], "No uploadable reports")
	eq(S.toasts[#S.toasts][3], "1 file(s) with unusual names were left out.")
end)

test("upload command: a busy focused pane is not typed into", function()
	real_find({ "/w/repo/qualflare-results/b.json" })
	upload_from({
		{ pane = 3, kind = "terminal", cwd = "/w/repo", title = "", at_prompt = false },
		{ pane = 4, kind = "terminal", cwd = "/w/repo", title = "", at_prompt = true },
	})
	eq(#S.writes, 1)
	eq(S.writes[1].pane, 4)
	eq(S.writes[1].text, "qf demo-app collect qualflare-results/b.json")
	eq(S.focused_panes[#S.focused_panes], 4)
end)

test("upload command: a parked or non-terminal focused pane is skipped", function()
	real_find({ "/w/repo/qualflare-results/b.json" })
	upload_from({ { pane = 3, kind = "plugin", cwd = "/w/repo", title = "", block = "qualflare.launches" } })
	eq(#S.writes, 0)
	eq(S.toasts[#S.toasts][2], "Open a terminal in /w/repo at its prompt to upload")
	upload_from({ { pane = 3, kind = "terminal", cwd = "/w/repo", title = "", at_prompt = true, parked = true } })
	eq(#S.writes, 0)
	eq(S.toasts[#S.toasts][2], "Open a terminal in /w/repo at its prompt to upload")
end)

test("upload command: a find that times out types nothing and is not retried", function()
	S.kv.last_runs = { ["/w/repo"] = "/data/markers/5" }
	S.files["/data/markers/5"] = ""
	real_find({ "/w/repo/qualflare-results/b.json" }, nil, { status = -1, timed_out = true })
	upload_from()
	eq(#find_runs(), 1)
	eq(#S.writes, 0)
	eq(S.toasts[#S.toasts][2], "Searching for reports took too long")
	eq(S.toasts[#S.toasts][3], "Nothing was typed.")
end)

test("upload command: a package's own .qualflare/results is searched", function()
	S.files["/w/repo/.qualflare/test-state.md"] = STATE
	S.panes = { { pane = 3, kind = "terminal", cwd = "/w/repo/packages/web", title = "", at_prompt = true } }
	real_find({ "/w/repo/packages/web/.qualflare/results/junit/T1.xml" })
	S.commands.upload.run(S.window_cx(3))
	eq(#S.writes, 1)
	eq(S.writes[1].text, "qf acme-web collect .qualflare/results/junit/T1.xml")
end)

test("upload command: reports in two packages are typed one command per package", function()
	real_find({ "/w/repo/qualflare-results/a.json", "/w/repo/packages/web/qualflare-results/b.json" })
	upload_from()
	eq(#S.writes, 1)
	eq(S.writes[1].text, "qf acme-web collect packages/web/qualflare-results/b.json && qf demo-app collect qualflare-results/a.json")
	eq(S.toasts[#S.toasts][2], "Typed an upload of 2 report(s) in 2 packages")
	eq(S.toasts[#S.toasts][3], "Check the list, then press Enter.")
end)

test("upload command: a package's pane types the other package's reports under their own identifier", function()
	real_find({ "/w/repo/qualflare-results/a.json" })
	upload_from({ { pane = 3, kind = "terminal", cwd = "/w/repo/packages/web", title = "", at_prompt = true } })
	eq(#S.writes, 1)
	eq(S.writes[1].text, "qf demo-app collect /w/repo/qualflare-results/a.json")
	eq(S.toasts[#S.toasts][2], "Typed an upload of 1 report(s)")
end)

test("upload command: a stray report counts for the pane's package", function()
	S.kv.report_dirs = { "/elsewhere" }
	real_find({ "/elsewhere/c.json", "/w/repo/packages/web/qualflare-results/b.json" })
	upload_from({ { pane = 3, kind = "terminal", cwd = "/w/repo/packages/web", title = "", at_prompt = true } })
	eq(#S.writes, 1)
	eq(S.writes[1].text, "qf acme-web collect /elsewhere/c.json qualflare-results/b.json")
	eq(S.toasts[#S.toasts][2], "Typed an upload of 2 report(s)")
end)

test("bridge upload: the tab's button uploads only its own package", function()
	S.files["/w/repo/.qualflare/test-state.md"] = STATE
	S.panes = {
		{ pane = 3, kind = "plugin", cwd = "", title = "", block = "qualflare.launches" },
		{ pane = 4, kind = "terminal", cwd = "/w/repo", title = "", at_prompt = true },
	}
	real_find({ "/w/repo/qualflare-results/a.json", "/w/repo/packages/web/qualflare-results/b.json" })
	S.routes[1]({ url = "qualflare-tern:upload?id=acme-web&root=%2Fw%2Frepo", pane = 3, mods = {} }, S.window_cx(3))
	eq(#S.writes, 1)
	eq(S.writes[1].pane, 4)
	eq(S.writes[1].text, "qf acme-web collect packages/web/qualflare-results/b.json")
	local f = find_runs()
	eq(#f, 1)
	assert(table.find(f[1], "/w/repo/packages/web/qualflare-results"), "find skips web's folder: " .. table.concat(f[1], " "))
	assert(not table.find(f[1], "/w/repo/qualflare-results"), "find searches the root's folder: " .. table.concat(f[1], " "))
end)

---------------------------------------------------------------------------
-- Final review fixes
---------------------------------------------------------------------------

test("review: a restored tab keeps its saved project over launch args", function()
	plain_projects()
	local B = S.blocks.launches
	local s = B.init(S.block_cx(20, nil), { "demo-app", "42" }, { identifier = "web", selected = 41 })
	eq(s.identifier, "web")
	eq(s.selected, 41)
end)

test("review: the refresh timer stops once the tab's pane is gone", function()
	plain_projects()
	S.panes = { { pane = 21, title = "" } }
	local B = S.blocks.launches
	B.init(S.block_cx(21, nil), { "demo-app" }, nil)
	local t = S.timers[#S.timers]
	S.panes = {}
	local before = #S.runs
	t.fn()
	eq(#S.runs, before, "no qf run after the pane closed")
	eq(#S.timers, 1, "no new timer scheduled")
end)

test("review: refresh keeps Show more pages, dedupes and keeps the selection", function()
	plain_projects()
	S.process["/bin/qf pg launches list"] = { status = 0, stdout = '{"items":[{"seq":4,"status":"passed"},{"seq":3,"status":"passed"}],"paging":{"page":1,"pages":2}}', stderr = "", timed_out = false }
	S.process["/bin/qf pg launches list --page 2"] = { status = 0, stdout = '{"items":[{"seq":3,"status":"passed"},{"seq":1,"status":"passed"}],"paging":{"page":2,"pages":2}}', stderr = "", timed_out = false }
	local B = S.blocks.launches
	local cx = S.block_cx(22, nil)
	local s = B.init(cx, { "pg" }, nil)
	B.event(s, { ev = "action", act = "more" }, cx)
	eq(#s.launches, 3, "duplicate #3 dropped")
	B.event(s, { ev = "select", item = "launch=1" }, cx)
	B.key(s, key("r"), cx)
	eq(#s.launches, 3, "refresh keeps the extra page")
	eq(s.selected, 1)
end)

test("review: a link to an older launch fetches and shows it", function()
	plain_projects()
	S.process["/bin/qf demo-app launch get 5"] = { status = 0, stdout = '{"seq":5,"status":"failed","totalCount":3,"passedCount":1,"failedCount":2,"branch":"old-branch"}', stderr = "", timed_out = false }
	local B = S.blocks.launches
	local cx = S.block_cx(23, nil)
	local s = B.init(cx, { "demo-app", "5" }, nil)
	eq(s.selected, 5)
	has(S.text(B.view(s, cx).main), "old-branch")
end)

test("review: the project menu takes arrow keys and Enter while open", function()
	plain_projects()
	local B = S.blocks.launches
	local cx = S.block_cx(24, nil)
	local s = B.init(cx, { "demo-app" }, nil)
	local opened = #S.opened
	B.key(s, key("p"), cx)
	B.key(s, key("down"), cx)
	B.key(s, key("enter"), cx)
	eq(s.identifier, "web")
	eq(s.menu_open, false)
	eq(#S.opened, opened, "Enter in the menu doesn't open the website")
end)

test("review: qf projects' no-projects sentence isn't a project", function()
	S.process["/bin/qf projects"] = { status = 0, stdout = "No projects configured. Run 'qf login <identifier> <token>' to get started.\n", stderr = "", timed_out = false }
	S.kv.known_identifiers = { "stale" }
	local B = S.blocks.launches
	local s = B.init(S.block_cx(25, "/nowhere"), {}, nil)
	eq(s.identifier, nil)
	eq(#s.projects, 0)
	eq(#S.kv.known_identifiers, 0)
end)

test("launches pane: qf's own no-projects line is shown", function()
	S.process["/bin/qf projects"] = { status = 0, stdout = "No projects configured. Run 'qf login <identifier>' to sign in.\n", stderr = "", timed_out = false }
	local B = S.blocks.launches
	local cx = S.block_cx(40, "/nowhere")
	local s = B.init(cx, {}, nil)
	local t = S.text(B.view(s, cx).main)
	has(t, "No projects configured. Run 'qf login <identifier>' to sign in.")
	has(t, "No Qualflare project here")
	has(t, "Claude Code, Codex, OpenCode or omp")
	no(t, "exit")
end)

test("launches pane: an empty answer shows the login hint", function()
	S.process["/bin/qf projects"] = { status = 0, stdout = "", stderr = "", timed_out = false }
	local B = S.blocks.launches
	local cx = S.block_cx(40, "/nowhere")
	local s = B.init(cx, {}, nil)
	local t = S.text(B.view(s, cx).main)
	has(t, copy.SIGNED_OUT)
	has(t, "No Qualflare project here")
	has(t, "Claude Code, Codex, OpenCode or omp")
end)

test("launches pane: a notice line before the sentence is not shown", function()
	local B = S.blocks.launches
	S.process["/bin/qf projects"] = { status = 0, stdout = "qf 1.2 is available\nNo projects configured. Run 'qf login <identifier>' to sign in.\n", stderr = "", timed_out = false }
	local cx = S.block_cx(40, "/nowhere")
	local s = B.init(cx, {}, nil)
	local t = S.text(B.view(s, cx).main)
	has(t, "No projects configured. Run 'qf login <identifier>' to sign in.")
	no(t, "is available")

	S.process["/bin/qf projects"] = { status = 0, stdout = "qf 1.2 is available\n", stderr = "", timed_out = false }
	local cx2 = S.block_cx(41, "/nowhere")
	local s2 = B.init(cx2, {}, nil)
	local t2 = S.text(B.view(s2, cx2).main)
	has(t2, copy.SIGNED_OUT)
	no(t2, "is available")
end)

test("dashboard: qf's own no-projects line is shown", function()
	S.process["/bin/qf projects"] = { status = 0, stdout = "No projects configured. Run 'qf login <identifier>' to sign in.\n", stderr = "", timed_out = false }
	local B = S.blocks.dashboard
	local cx = S.block_cx(40, "/nowhere")
	local s = B.init(cx, {}, nil)
	local t = S.text(B.view(s, cx).main)
	has(t, "No projects configured. Run 'qf login <identifier>' to sign in.")
	has(t, "No Qualflare project here")
	has(t, "Claude Code, Codex, OpenCode or omp")
	no(t, "exit")
end)

test("dashboard: an empty answer shows the login hint", function()
	S.process["/bin/qf projects"] = { status = 0, stdout = "", stderr = "", timed_out = false }
	local B = S.blocks.dashboard
	local cx = S.block_cx(40, "/nowhere")
	local s = B.init(cx, {}, nil)
	local t = S.text(B.view(s, cx).main)
	has(t, copy.SIGNED_OUT)
	has(t, "No Qualflare project here")
	has(t, "Claude Code, Codex, OpenCode or omp")
end)

test("launches pane: a listed project clears the hint", function()
	S.process["/bin/qf projects"] = { status = 0, stdout = "", stderr = "", timed_out = false }
	local B = S.blocks.launches
	local cx = S.block_cx(40, "/nowhere")
	local s = B.init(cx, {}, nil)
	has(S.text(B.view(s, cx).main), copy.SIGNED_OUT)
	S.process["/bin/qf projects"] = { status = 0, stdout = "demo-app\n", stderr = "", timed_out = false }
	S.process["/bin/qf demo-app launches list"] = { status = 0, stdout = LAUNCHES, stderr = "", timed_out = false }
	B.event(s, { ev = "action", act = "retry" }, cx)
	eq(s.signed_out, nil)
	local t = S.text(B.view(s, cx).main)
	no(t, "No projects")
	has(t, "8 of 120 failing")
end)

test("the signed-out copy says to sign in, then press r", function()
	eq(copy.SIGNED_OUT, "No projects found. Run qf login <identifier> in a terminal, then press r to refresh.")
end)

local function signed_out_then_in(name: string, block: string, act_or_key: string)
	test(name, function()
		S.process["/bin/qf projects"] = { status = 0, stdout = "", stderr = "", timed_out = false }
		local B = S.blocks[block]
		local cx = S.block_cx(40, "/nowhere")
		local s = B.init(cx, {}, nil)
		local t = S.text(B.view(s, cx).main)
		has(t, "then press r to refresh.")
		has(t, "Retry")
		-- the person runs qf login; qf now answers
		S.process["/bin/qf projects"] = { status = 0, stdout = "demo-app\n", stderr = "", timed_out = false }
		S.process["/bin/qf demo-app launches list"] = { status = 0, stdout = LAUNCHES, stderr = "", timed_out = false }
		S.process["/bin/qf demo-app overview --days 7 --json"] = { status = 0, stdout = "{}", stderr = "", timed_out = false }
		if act_or_key == "r" then
			B.key(s, { name = "r", ctrl = false, alt = false, shift = false, meta = false }, cx)
		else
			B.event(s, { ev = "action", act = act_or_key }, cx)
		end
		eq(s.identifier, "demo-app")
		eq(s.signed_out, nil)
		no(S.text(B.view(s, cx).main), "No projects")
	end)
end
signed_out_then_in("launches pane: r on a signed-out pane loads the project list", "launches", "r")
signed_out_then_in("launches pane: Retry on a signed-out pane loads the project list", "launches", "retry")
signed_out_then_in("launches pane: Refresh action on a signed-out pane loads the project list", "launches", "refresh")
signed_out_then_in("dashboard: r on a signed-out pane loads the project list", "dashboard", "r")
signed_out_then_in("dashboard: Retry on a signed-out pane loads the project list", "dashboard", "retry")
signed_out_then_in("dashboard: Refresh action on a signed-out pane loads the project list", "dashboard", "refresh")

local function projects_fail()
	S.process["/bin/qf projects"] = { status = 7, stdout = "", stderr = "Error: x", timed_out = false }
end

test("picker: a failed qf projects keeps known_identifiers", function()
	S.kv.known_identifiers = { "demo-app" }
	projects_fail()
	S.blocks.launches.init(S.block_cx(26, "/nowhere"), {}, nil)
	eq(#S.kv.known_identifiers, 1)
end)

test("launches pane: no project and qf failing shows the reason, not the neutral state", function()
	projects_fail()
	local B = S.blocks.launches
	local cx = S.block_cx(27, "/nowhere")
	local s = B.init(cx, {}, nil)
	local t = S.text(B.view(s, cx).main)
	has(t, "Can't reach Qualflare")
	has(t, "Error: x")
	has(t, "Retry")
	no(t, "No Qualflare project here")
end)

test("launches pane: no project and qf missing shows the install hint", function()
	S.spawn_fail = true
	local B = S.blocks.launches
	local cx = S.block_cx(28, "/nowhere")
	local s = B.init(cx, {}, nil)
	local t = S.text(B.view(s, cx).main)
	has(t, "Can't run qf")
	has(t, "brew install qualflare/tap/qf")
	no(t, "No Qualflare project here")
end)

test("launches pane: no project and qf projects timing out says why and keeps the list", function()
	S.kv.known_identifiers = { "demo-app" }
	S.process["/bin/qf projects"] = { status = -1, stdout = "", stderr = "", timed_out = true }
	local B = S.blocks.launches
	local cx = S.block_cx(30, "/nowhere")
	local s = B.init(cx, {}, nil)
	local t = S.text(B.view(s, cx).main)
	has(t, "Timed out")
	has(t, "qf didn't answer in time")
	has(t, "Retry")
	no(t, "exit -1")
	no(t, "No Qualflare project here")
	eq(#S.kv.known_identifiers, 1)
	eq(S.kv.known_identifiers[1], "demo-app")
end)

test("launches pane: Retry loads the project list again", function()
	projects_fail()
	local B = S.blocks.launches
	local cx = S.block_cx(29, "/nowhere")
	local s = B.init(cx, {}, nil)
	S.process["/bin/qf projects"] = { status = 0, stdout = "demo-app\n", stderr = "", timed_out = false }
	S.process["/bin/qf demo-app launches list"] = { status = 0, stdout = LAUNCHES, stderr = "", timed_out = false }
	B.event(s, { ev = "action", act = "retry" }, cx)
	eq(s.identifier, "demo-app")
	eq(s.error, nil)
	has(S.text(B.view(s, cx).main), "8 of 120 failing")
end)

test("review: hand-offs use the shown project's folder, or are refused", function()
	plain_projects()
	S.files["/w/repo/.qualflare/test-state.md"] = STATE
	S.process["/bin/qf other launches list"] = { status = 0, stdout = LAUNCHES, stderr = "", timed_out = false }
	local B = S.blocks.launches
	local cx = S.block_cx(26, "/w/repo")
	local s = B.init(cx, { "demo-app" }, nil)
	B.event(s, { ev = "change", id = "main.head.start.project", value = "other" }, cx)
	local opened = #S.opened
	B.event(s, { ev = "action", act = "upload" }, cx)
	eq(#S.opened, opened, "no hand-off for a project outside this folder")
	has(S.toasts[#S.toasts][2], "other")
	B.event(s, { ev = "change", id = "main.head.start.project", value = "acme-web" }, cx)
	B.event(s, { ev = "action", act = "upload" }, cx)
	has(S.opened[#S.opened], "id=acme-web")
	has(S.opened[#S.opened], "root=%2Fw%2Frepo")
end)

test("review: upload skips parked panes and prefers the tab's own tab, then focuses it", function()
	S.files["/w/repo/.qualflare/test-state.md"] = STATE
	S.files["/w/repo/qualflare-results/.keep"] = ""
	S.panes = {
		{ pane = 3, kind = "plugin", cwd = "", title = "", tab = 1, block = "qualflare.launches" },
		{ pane = 6, kind = "terminal", cwd = "/w/repo", title = "", at_prompt = true, parked = true },
		{ pane = 7, kind = "terminal", cwd = "/w/repo", title = "", at_prompt = true, tab = 2 },
		{ pane = 8, kind = "terminal", cwd = "/w/repo", title = "", at_prompt = true, tab = 1 },
	}
	real_find({ "/w/repo/qualflare-results/a.json" })
	S.routes[1]({ url = "qualflare-tern:upload?id=demo-app&root=%2Fw%2Frepo", pane = 3, mods = {} }, S.window_cx(3))
	eq(S.writes[#S.writes].pane, 8)
	eq(S.writes[#S.writes].text, "qf demo-app collect qualflare-results/a.json")
	eq(S.focused_panes[#S.focused_panes], 8)
end)

test("review: hand-off links only work from the Qualflare tab, for its project", function()
	S.files["/w/repo/.qualflare/test-state.md"] = STATE
	S.files["/w/repo/qualflare-results/.keep"] = ""
	S.panes = {
		{ pane = 1, kind = "terminal", cwd = "/w/repo", title = "", at_prompt = true },
		{ pane = 3, kind = "plugin", cwd = "", title = "", block = "qualflare.launches" },
	}
	local agents = #S.runs
	S.routes[1]({ url = "qualflare-tern:fix?id=demo-app&root=%2Fw%2Frepo", pane = 1, mods = {} }, S.window_cx(1))
	eq(#S.runs, agents, "a terminal can't start omp through a hand-off link")
	S.routes[1]({ url = "qualflare-tern:fix?id=demo-app&root=%2FUsers%2Fsomeone", pane = 3, mods = {} }, S.window_cx(3))
	eq(#S.runs, agents, "no omp in a folder that isn't the project")
	S.files["/w/repo/.qualflare/test-state.md"] = STATE .. "| other | x; curl evil |\n"
	S.routes[1]({ url = "qualflare-tern:upload?id=x%3B%20curl%20evil&root=%2Fw%2Frepo", pane = 3, mods = {} }, S.window_cx(3))
	for _, w in S.writes do
		assert(not string.find(w.text, "qf x; curl", 1, true), "identifier typed unquoted: " .. w.text)
	end
end)

test("review: the plugin's own website opens aren't routed back into the tab", function()
	S.kv.known_identifiers = { "demo-app" }
	S.panes = { { pane = 1, kind = "terminal", cwd = "/w/repo", title = "" } }
	local L = S.lenses.list
	local ls = L.open({ line = "", typed = "", program = "qf", args = { "demo-app", "launches", "list" } }, S.effect_cx())
	for _, l in lines(LAUNCHES) do
		L.line(ls, l)
	end
	L.finish(ls, 0)
	L.event(ls, { ev = "activate", item = "launch=42" }, S.effect_cx())
	local url = S.opened[#S.opened]
	eq(S.routes[1]({ url = url, pane = 1, mods = {} }, S.window_cx(1)), nil)
end)

---------------------------------------------------------------------------
-- Test-run detection: the rules in lib/detect.luau
---------------------------------------------------------------------------

local SHOULD = {
	-- 1. runners by name
	"npx jest",
	"jest --watch",
	"pnpm exec vitest run",
	"mocha test/",
	"pytest -q tests/",
	"python3 -m pytest -k login",
	"detox test -c ios.sim.release",
	"maestro test flows/",
	"qualflare-go ./...",
	"qualflare-maestro test flows/",
	-- 2. subcommands
	"go test ./...",
	"flutter test",
	"dart test",
	"CI=1 npx playwright test --project=chromium",
	"npx cypress run --spec cypress/e2e/login.cy.ts",
	"npx wdio run ./wdio.conf.ts",
	"./gradlew test",
	"./gradlew :app:connectedAndroidTest",
	"gradle cleanTest test",
	"mvn -q verify",
	"./mvnw test",
	"npm test",
	"npm t",
	"yarn test",
	"bun test",
	-- 3. named scripts
	"npm run test:e2e",
	"pnpm test:unit",
	"yarn run test-ci",
	"pnpm e2e",
	"make test",
	"make -j4 test-e2e",
	"just e2e",
}
local SHOULD_NOT = {
	"ls",
	"git status",
	"npm run build",
	"npm install",
	"go build ./...",
	"go vet ./...",
	"npx playwright install",
	"npx cypress open",
	"flutter run",
	"./gradlew build",
	"mvn package",
	"python3 app.py",
	"make",
	"make build",
	"qf demo collect x.xml",
}

---------------------------------------------------------------------------
-- Qualflare pane v2: clusters and live refresh
---------------------------------------------------------------------------

local CLUSTERS_CMD = "/bin/qf demo-app clusters list --sort-by lastSeenAt --sort-desc"
local FOUR_CLUSTERS = '{"items":[{"id":1,"label":"a"},{"id":2,"label":"b"},{"id":3,"label":"c"},{"id":4,"label":"d"}],"paging":{}}'
local NEWER = '{"items":[{"seq":43,"status":"passed","totalCount":120,"passedCount":120}, {"seq":42,"status":"failed","totalCount":120,"passedCount":110,"failedCount":8}],"paging":{"page":1,"pages":1}}'

local function ran(cmd: string): number
	local n = 0
	for _, argv in S.runs do
		if table.concat(argv, " ") == cmd then
			n += 1
		end
	end
	return n
end

test("v2: a failing newest launch fetches the three newest clusters", function()
	plain_projects()
	S.process[CLUSTERS_CMD] = { status = 0, stdout = FOUR_CLUSTERS, stderr = "", timed_out = false }
	local s = S.blocks.launches.init(S.block_cx(41, nil), { "demo-app" }, nil)
	eq(ran(CLUSTERS_CMD), 1)
	eq(#s.clusters, 3)
	eq(s.clusters[1].label, "a")
end)

test("v2: a passing newest launch skips clusters", function()
	plain_projects()
	S.process["/bin/qf ok launches list"] = { status = 0, stdout = '{"items":[{"seq":2,"status":"passed","totalCount":1,"passedCount":1}],"paging":{}}', stderr = "", timed_out = false }
	local s = S.blocks.launches.init(S.block_cx(42, nil), { "ok" }, nil)
	eq(ran("/bin/qf ok clusters list --sort-by lastSeenAt --sort-desc"), 0)
	eq(s.clusters, nil)
end)

test("v2: a failed clusters call hides them without an error", function()
	plain_projects()
	S.process[CLUSTERS_CMD] = { status = 3, stdout = "", stderr = "no token loaded", timed_out = false }
	local s = S.blocks.launches.init(S.block_cx(43, nil), { "demo-app" }, nil)
	eq(s.clusters, nil)
	eq(s.error, nil)
	eq(#s.launches, 2)
	S.process[CLUSTERS_CMD] = { status = 0, stdout = "not json", stderr = "", timed_out = false }
	S.blocks.launches.key(s, key("r"), S.block_cx(43, nil))
	eq(s.clusters, nil)
end)

test("v2: a cluster row opens the cluster on the website", function()
	plain_projects()
	local B = S.blocks.launches
	local cx = S.block_cx(44, nil)
	local s = B.init(cx, { "demo-app" }, nil)
	B.event(s, { ev = "activate", item = "cluster=7" }, cx)
	eq(S.opened[#S.opened], "https://app.qualflare.com/project/demo-app/clusters/7?src=tern")
	B.event(s, { ev = "action", act = "cluster=8" }, cx)
	eq(S.opened[#S.opened], "https://app.qualflare.com/project/demo-app/clusters/8?src=tern")
	eq(s.selected, nil, "a cluster isn't a launch selection")
end)

test("v2: an upload refreshes open panes on that project only, and marks the new launch", function()
	plain_projects()
	local B = S.blocks.launches
	S.panes = { { pane = 51, title = "" }, { pane = 52, title = "" } }
	local a = B.init(S.block_cx(51, nil), { "demo-app" }, nil)
	local b = B.init(S.block_cx(52, nil), { "web" }, nil)
	local closed = B.init(S.block_cx(53, nil), { "demo-app" }, nil)
	S.process["/bin/qf demo-app launches list"] = { status = 0, stdout = NEWER, stderr = "", timed_out = false }
	local web_runs = ran("/bin/qf web launches list")
	S.fire("command_finished", { pane = 9, line = "qf demo-app collect r.xml", status = 1, took_ms = 5 })
	eq(a.launches[1].seq, 42, "a failed upload refreshes nothing")
	S.fire("command_finished", { pane = 9, line = "qf demo-app collect r.xml", status = 0, took_ms = 5 })
	eq(a.launches[1].seq, 43)
	eq(a.selected, 43)
	eq(a.fresh, 43)
	has(S.text(B.view(a, S.block_cx(51, nil)).main), "new")
	eq(b.launches[1].seq, 42)
	eq(ran("/bin/qf web launches list"), web_runs, "another project's pane isn't refreshed")
	eq(closed.launches[1].seq, 42, "a closed pane isn't refreshed")
	B.key(a, key("r"), S.block_cx(51, nil))
	eq(a.fresh, nil, "an ordinary refresh clears the mark")
end)

test("v2: an upload not listed yet is retried once", function()
	plain_projects()
	local B = S.blocks.launches
	S.panes = { { pane = 61, title = "" } }
	local a = B.init(S.block_cx(61, nil), { "demo-app" }, nil)
	local timers = #S.timers
	S.fire("command_finished", { pane = 9, line = "qf demo-app collect r.xml", status = 0, took_ms = 5 })
	eq(a.fresh, nil)
	eq(#S.timers, timers + 1, "one retry scheduled")
	S.process["/bin/qf demo-app launches list"] = { status = 0, stdout = NEWER, stderr = "", timed_out = false }
	S.timers[#S.timers].fn()
	eq(a.fresh, 43)
	eq(a.selected, 43)
	eq(#S.timers, timers + 1, "no second retry")
end)

test("v2: a pane saved by 0.2.0 restores", function()
	plain_projects()
	local B = S.blocks.launches
	local cx = S.block_cx(71, nil)
	local launches = (tern.json.decode(LAUNCHES) :: any).items
	local s = B.init(cx, { "demo-app" }, { identifier = "demo-app", launches = launches, selected = 41, refreshed = 1 })
	eq(s.selected, 41)
	has(S.text(B.view(s, cx).main), "8 of 120 failing")
end)

test("review2: pressing R while the upload refresh is in flight still marks the new launch", function()
	plain_projects()
	local B = S.blocks.launches
	S.panes = { { pane = 81, title = "" } }
	local cx = S.block_cx(81, nil)
	local a = B.init(cx, { "demo-app" }, nil)
	S.process["/bin/qf demo-app launches list"] = { status = 0, stdout = NEWER, stderr = "", timed_out = false }
	S.defer = true
	S.fire("command_finished", { pane = 9, line = "qf demo-app collect r.xml", status = 0, took_ms = 5 })
	B.key(a, key("r"), cx)
	S.flush()
	S.defer = false
	eq(a.selected, 43)
	eq(a.fresh, 43)
end)

test("review2: a launch listed before collect finished still counts as the upload's", function()
	plain_projects()
	local B = S.blocks.launches
	S.panes = { { pane = 82, title = "" } }
	local now = os.time()
	local just = os.date("!%Y-%m-%dT%H:%M:%SZ", now - 3)
	local list = `\{"items":[\{"seq":43,"status":"passed","totalCount":1,"passedCount":1,"createdAt":"{just}"},\{"seq":42,"status":"failed","totalCount":1,"failedCount":1,"createdAt":"2026-01-01T00:00:00Z"}],"paging":\{}}`
	S.process["/bin/qf demo-app launches list"] = { status = 0, stdout = list, stderr = "", timed_out = false }
	local a = B.init(S.block_cx(82, nil), { "demo-app" }, nil)
	eq(a.launches[1].seq, 43, "already listed")
	S.fire("command_finished", { pane = 9, line = "qf demo-app collect r.xml", status = 0, took_ms = 8000 })
	eq(a.selected, 43)
	eq(a.fresh, 43)
end)

-- The line the upload offer types for reports in two packages, with a
-- Qualflare pane open on each package; returns it and the two panes' states
-- (demo-app's, acme-web's), both listing seq 42 as the newest launch.
local function typed_chain(): (string, any, any)
	S.files["/w/repo/.qualflare/test-state.md"] = STATE
	S.panes = {
		{ pane = 3, cwd = "/w/repo", program = "zsh", title = "", busy = false },
		{ pane = 151, title = "" },
		{ pane = 152, title = "" },
	}
	S.process["/bin/qf projects"] = { status = 0, stdout = "demo-app\nacme-web\n", stderr = "", timed_out = false }
	S.process["/bin/qf demo-app launches list"] = { status = 0, stdout = LAUNCHES, stderr = "", timed_out = false }
	S.process["/bin/qf acme-web launches list"] = { status = 0, stdout = LAUNCHES, stderr = "", timed_out = false }
	local B = S.blocks.launches
	local app = B.init(S.block_cx(151, nil), { "demo-app" }, nil)
	local web = B.init(S.block_cx(152, nil), { "acme-web" }, nil)
	real_find({ "/w/repo/qualflare-results/a.json", "/w/repo/packages/web/qualflare-results/b.json" })
	S.fire("command_started", { pane = 3, line = "pnpm -r test", cwd = "/w/repo" })
	S.fire("command_finished", { pane = 3, line = "pnpm -r test", status = 0, took_ms = 4000 })
	eq(#S.writes, 1)
	local chain = S.writes[1].text
	eq(chain, "qf acme-web collect packages/web/qualflare-results/b.json && qf demo-app collect qualflare-results/a.json")
	eq(app.launches[1].seq, 42)
	eq(web.launches[1].seq, 42)
	return chain, app, web
end

test("upload: a typed chain that uploads refreshes and marks each package's pane", function()
	local chain, app, web = typed_chain()
	S.process["/bin/qf demo-app launches list"] = { status = 0, stdout = NEWER, stderr = "", timed_out = false }
	S.process["/bin/qf acme-web launches list"] = { status = 0, stdout = NEWER, stderr = "", timed_out = false }
	S.fire("command_started", { pane = 3, line = chain, cwd = "/w/repo" })
	S.fire("command_finished", { pane = 3, line = chain, status = 0, took_ms = 3000 })
	eq(S.kv.last_upload.identifier, "acme-web, demo-app")
	eq(S.widgets["last-upload"].render(nil).text, "acme-web, demo-app: Uploaded")
	for pane, s in { [151] = app, [152] = web } do
		eq(s.launches[1].seq, 43, s.identifier)
		eq(s.selected, 43, s.identifier)
		eq(s.fresh, 43, s.identifier)
		has(S.text(S.blocks.launches.view(s, S.block_cx(pane, nil)).main), "new")
	end
	eq(#S.writes, 1, "the upload itself offers nothing")
end)

test("upload: a typed chain that fails names every project in it", function()
	local chain, app, web = typed_chain()
	-- acme-web's upload, first in the chain, went through; demo-app's was refused
	S.process["/bin/qf acme-web launches list"] = { status = 0, stdout = NEWER, stderr = "", timed_out = false }
	S.fire("command_started", { pane = 3, line = chain, cwd = "/w/repo" })
	S.fire("command_finished", { pane = 3, line = chain, status = 3, took_ms = 3000 })
	eq(S.kv.last_upload.identifier, "acme-web, demo-app")
	local w = S.widgets["last-upload"].render(nil)
	eq(w.text, "acme-web, demo-app: Not logged in")
	eq(w.tone, "error")
	eq(web.fresh, 43, "the upload before the failing one went through")
	eq(web.selected, 43)
	eq(app.launches[1].seq, 42)
	eq(app.fresh, nil, "a pane with nothing new marks nothing")
end)

test("upload: every qf collect in a line counts, a dry run does not", function()
	plain_projects()
	local B = S.blocks.launches
	S.panes = { { pane = 153, title = "" }, { pane = 154, title = "" } }
	local app = B.init(S.block_cx(153, nil), { "demo-app" }, nil)
	local web = B.init(S.block_cx(154, nil), { "web" }, nil)
	S.process["/bin/qf demo-app launches list"] = { status = 0, stdout = NEWER, stderr = "", timed_out = false }
	S.process["/bin/qf web launches list"] = { status = 0, stdout = NEWER, stderr = "", timed_out = false }
	S.fire("command_finished", { pane = 9, line = "qf demo-app collect a.xml --dry-run && QF_TIMEOUT=60s qf web collect b.xml | tee up.log", status = 0, took_ms = 5 })
	eq(S.kv.last_upload.identifier, "web")
	eq(app.fresh, nil, "a dry run uploads nothing")
	eq(web.fresh, 43)
	local runs = ran("/bin/qf web launches list")
	S.fire("command_finished", { pane = 9, line = "cd web; qf web collect a.xml; qf web collect b.xml", status = 1, took_ms = 5 })
	eq(S.kv.last_upload.identifier, "web", "one name per project")
	eq(S.kv.last_upload.label, "Failed")
	eq(ran("/bin/qf web launches list"), runs + 1, "the first upload may have gone through: one refresh")
end)

test("Carly: a chain's last upload is told for each project in it, with all their names", function()
	local chain = typed_chain()
	S.fire("command_finished", { pane = 3, line = chain, status = 3, took_ms = 3000 })
	local context = S.exports["@context"].fn
	S.panes = { { pane = 3, cwd = "/w/repo", title = "" }, { pane = 4, cwd = "/w/repo/packages/web", title = "" } }
	eq(context(S.window_cx(3)), 'Focused pane is in Qualflare project "demo-app" (qf demo-app …). Last upload (acme-web, demo-app): Not logged in.')
	eq(context(S.window_cx(4)), 'Focused pane is in Qualflare project "acme-web" (qf acme-web …). Last upload (acme-web, demo-app): Not logged in.')
	S.fire("command_finished", { pane = 3, line = "qf demo-app collect r.xml", status = 0, took_ms = 900 })
	eq(context(S.window_cx(3)), 'Focused pane is in Qualflare project "demo-app" (qf demo-app …). Last upload: Uploaded.')
	eq(context(S.window_cx(4)), 'Focused pane is in Qualflare project "acme-web" (qf acme-web …).')
end)

test("review2: what changed compares with the last run on the same branch and environment", function()
	local launches = {
		{ seq = 42, branch = "feat/checkout", environmentName = "Staging", totalCount = 10, failedCount = 4 },
		{ seq = 41, branch = "main", environmentName = "Production", totalCount = 10, failedCount = 0 },
		{ seq = 40, branch = "feat/checkout", environmentName = "Staging", totalCount = 10, failedCount = 1 },
	}
	local t = S.text(tab.view(st({ launches = launches })).main)
	has(t, "3 more failing than #40")
	no(t, "than #41")
	local other = S.text(tab.view(st({ launches = { launches[1], launches[2] } })).main)
	no(other, "than #41")
	no(other, "Same counts")
end)

test("review2: where to look keeps clusters seen since the newest run, with ages", function()
	local newest = { seq = 9, status = "failed", totalCount = 2, failedCount = 1, createdAt = "2026-11-15T12:00:00Z" }
	local clusters = {
		{ id = 1, label = "fresh one", lastSeenAt = "2026-11-15T12:05:00Z" },
		{ id = 2, label = "old one", lastSeenAt = "2026-11-08T12:00:00Z" },
	}
	local now = views.epoch("2026-11-15T14:05:00Z") :: number
	local t = S.text(tab.view(st({ launches = { newest }, clusters = clusters, now = now })).main)
	has(t, "fresh one")
	no(t, "old one")
	has(t, "2 h ago")
	no(S.text(tab.view(st({ launches = { newest }, clusters = { clusters[2] }, now = now })).main), "Where to look")
end)

test("review2: switching project drops the old project's clusters and mark", function()
	plain_projects()
	S.process[CLUSTERS_CMD] = { status = 0, stdout = FOUR_CLUSTERS, stderr = "", timed_out = false }
	local B = S.blocks.launches
	local cx = S.block_cx(83, nil)
	local s = B.init(cx, { "demo-app" }, nil)
	eq(#s.clusters, 3)
	s.fresh = 42
	S.defer = true
	B.event(s, { ev = "change", id = "main.head.start.project", value = "web" }, cx)
	eq(s.clusters, nil)
	eq(s.fresh, nil)
	S.flush()
end)

local PAGE_ONE = '{"items":[{"seq":43,"status":"failed","failedCount":8,"totalCount":120}],"paging":{"page":1,"pages":2}}'
local PAGE_TWO = '{"items":[{"seq":42,"status":"passed"}],"paging":{"page":2,"pages":2}}'

local function paged_demo_app()
	plain_projects()
	S.process["/bin/qf demo-app launches list"] = { status = 0, stdout = PAGE_ONE, stderr = "", timed_out = false }
	S.process["/bin/qf demo-app launches list --page 2"] = { status = 0, stdout = PAGE_TWO, stderr = "", timed_out = false }
	S.process[CLUSTERS_CMD] = { status = 0, stdout = CLUSTERS, stderr = "", timed_out = false }
end

test("show more while clusters are in flight keeps the clusters", function()
	paged_demo_app()
	local B = S.blocks.launches
	local cx = S.block_cx(84, nil)
	S.defer = true
	local s = B.init(cx, { "demo-app" }, nil)
	S.flush() -- the list answers; the clusters call goes out
	eq(ran(CLUSTERS_CMD), 1)
	B.event(s, { ev = "action", act = "more" }, cx)
	S.flush()
	assert(s.clusters ~= nil and #s.clusters == 1, "the clusters answer is kept")
	eq(#s.launches, 2)
	eq(s.loading, false)
end)

test("a refresh drops an in-flight page answer", function()
	paged_demo_app()
	local B = S.blocks.launches
	local cx = S.block_cx(85, nil)
	S.defer = true
	local s = B.init(cx, { "demo-app" }, nil)
	S.flush()
	eq(#s.launches, 1)
	B.event(s, { ev = "action", act = "more" }, cx)
	eq(ran("/bin/qf demo-app launches list --page 2"), 1)
	B.key(s, { name = "r", ctrl = false, alt = false, shift = false, meta = false }, cx)
	eq(ran("/bin/qf demo-app launches list"), 2, "R refreshes while the page is in flight")
	S.flush()
	eq(#s.launches, 1)
	eq(s.launches[1].seq, 43)
	eq(s.loading, false)
end)

test("a project switch drops a late clusters answer", function()
	paged_demo_app()
	local B = S.blocks.launches
	local cx = S.block_cx(86, nil)
	S.defer = true
	local s = B.init(cx, { "demo-app" }, nil)
	S.flush() -- the clusters call goes out
	eq(ran(CLUSTERS_CMD), 1)
	B.key(s, key("p"), cx)
	B.key(s, key("down"), cx)
	B.key(s, key("enter"), cx)
	eq(s.identifier, "web")
	S.flush()
	eq(s.clusters, nil)
end)

test("polish: a newest run marked failed without counts still fetches clusters", function()
	plain_projects()
	S.process["/bin/qf bare launches list"] = { status = 0, stdout = '{"items":[{"seq":3,"status":"failed","totalCount":0}],"paging":{}}', stderr = "", timed_out = false }
	S.blocks.launches.init(S.block_cx(91, nil), { "bare" }, nil)
	eq(ran("/bin/qf bare clusters list --sort-by lastSeenAt --sort-desc"), 1)
end)

test("Ctrl-C and signals don't get the upload prompt", function()
	eq(detect.finished_normally(0), true)
	eq(detect.finished_normally(1), true)
	eq(detect.finished_normally(130), false)
	eq(detect.finished_normally(137), false)
	eq(detect.finished_normally(-1), false)
	S.files["/w/repo/.qualflare/test-state.md"] = STATE
	S.files["/w/repo/qualflare-results/.keep"] = ""
	S.panes = { { pane = 3, cwd = "/w/repo", program = "zsh", title = "", busy = false } }
	real_find({ "/w/repo/qualflare-results/jest.json" })
	S.fire("command_started", { pane = 3, line = "npx jest", cwd = "/w/repo" })
	S.fire("command_finished", { pane = 3, line = "npx jest", status = 130, took_ms = 2000 })
	eq(#S.writes, 0)
end)

local any_true = false
for _, l in SHOULD do
	any_true = any_true or detect.is_test_command(l)
end
if not any_true then
	pending += 1
	print("PENDING is_test_command: write the rules in lib/detect.luau")
else
	for _, l in SHOULD do
		test("is a test run: " .. l, function()
			eq(detect.is_test_command(l), true)
		end)
	end
	for _, l in SHOULD_NOT do
		test("is not a test run: " .. l, function()
			eq(detect.is_test_command(l), false)
		end)
	end
end

test("is_test_command: compound, monorepo and wrapped forms", function()
	for _, l in {
		"cd packages/web && npm test",
		"pnpm --filter web test",
		"pnpm -r test",
		"yarn workspace web test",
		"npm --prefix web test",
		"yarn jest",
		"yarn test",
		"pnpm exec vitest run",
		"npx --yes jest",
		"env -i X=1 pytest",
		"bundle exec rspec",
		"vendor/bin/phpunit",
		"uv run pytest",
		"dotnet test",
		"go test ./... | tee out.txt",
		"detox test -c ios",
		"npm run test:e2e",
	} do
		eq(detect.is_test_command(l), true, `expected is_test_command("{l}")`)
	end
end)

test("is_test_command: things that are not test runs", function()
	for _, l in {
		"make -C test-fixtures build",
		"detox build",
		"npm run testbed",
		"cd test && ls",
		"yarn build",
		"pnpm --filter web build",
		"git commit -m test",
		"echo hi; npm run lint",
	} do
		eq(detect.is_test_command(l), false, `expected not is_test_command("{l}")`)
	end
end)

test("monorepo: hooks, find and typed command work end to end", function()
	S.files["/w/repo/.qualflare/test-state.md"] = STATE
	S.files["/w/repo/qualflare-results/.keep"] = ""
	S.panes = { { pane = 3, cwd = "/w/repo", program = "zsh", title = "", busy = false } }
	local five = {}
	for i = 1, 5 do
		table.insert(five, `/w/repo/packages/web/.qualflare/results/junit/T{i}.xml`)
	end
	real_find(five)
	local line = "cd packages/web && pnpm --filter web test"
	S.fire("command_started", { pane = 3, line = line, cwd = "/w/repo" })
	eq(S.files["/data/markers/3"], "", "the marker file is written")
	eq(type(S.kv.last_runs), "table", "last_runs recorded")
	eq(S.kv.last_runs["/w/repo"], "/data/markers/3")
	-- the shell ends in the package
	S.panes[1].cwd = "/w/repo/packages/web"
	S.fire("command_finished", { pane = 3, line = line, status = 0, took_ms = 4000 })
	local f = find_runs()
	eq(#f, 1)
	assert(table.find(f[1], "/w/repo/packages/web/.qualflare/results"), "find skips the package's folder: " .. table.concat(f[1], " "))
	eq(#S.writes, 1)
	eq(S.writes[1].text, "qf acme-web collect " .. table.concat(five, " "))
	eq(S.toasts[#S.toasts][2], "5 new test report(s)")
end)


---------------------------------------------------------------------------
-- Qualflare tab helpers
---------------------------------------------------------------------------

test("views.ago buckets relative times", function()
	local t = views.epoch("2026-11-16T12:00:00Z") :: number
	eq(views.epoch("2026-11-16T12:00:00.123456Z"), t)
	eq(views.ago("2026-11-16T12:00:00Z", t + 30), "just now")
	eq(views.ago("2026-11-16T12:00:00Z", t + 300), "5 min ago")
	eq(views.ago("2026-11-16T12:00:00Z", t + 3 * 3600), "3 h ago")
	eq(views.ago("2026-11-16T12:00:00Z", t + 2 * 86400), "2 d ago")
	eq(views.ago("2026-11-16T12:00:00Z", t + 8 * 86400), "8 d ago")
	eq(views.ago("2026-11-16T12:00:00Z", t + 40 * 86400), "Nov 16")
	eq(views.ago("2026-11-16T12:00:00Z", t + 400 * 86400), "Nov 16, 2026")
	eq(views.ago(t, t + 400 * 86400), "400 d ago")
	eq(views.days("2026-11-16T12:00:00Z", t + 8 * 86400 + 5), 8)
	eq(views.days(nil, t), nil)
	eq(views.ago(nil, t), "")
	eq(views.epoch("2000-03-01T00:00:00Z"), 951868800) -- leap-year arithmetic
end)

test("views.change compares a launch with the one before", function()
	local prev = { seq = 41, totalCount = 118, failedCount = 0 }
	eq(views.change({ seq = 42, totalCount = 120, failedCount = 7, errorCount = 1 }, prev), "+2 tests · 8 more failing than #41")
	eq(views.change({ seq = 42, totalCount = 115, failedCount = 0 }, { seq = 41, totalCount = 118, failedCount = 3 }), "−3 tests · 3 fewer failing than #41")
	eq(views.change({ seq = 42, totalCount = 118 }, prev), "Same counts as #41")
	eq(views.change({ seq = 42, totalCount = 118, failedCount = 1 }, prev), "1 more failing than #41")
end)

test("views.failed adds failures, errors and timeouts", function()
	eq(views.failed({ failedCount = 7, errorCount = 1, timeoutCount = 2 }), 10)
	eq(views.failed({}), 0)
end)

test("views.summary tolerates null, pending and bad JSON", function()
	eq(views.summary({}), nil)
	eq(views.summary({ aiSummary = tern.json.null }), nil)
	eq(views.summary({ aiSummary = "not json" }), nil)
	eq(views.summary({ aiSummary = '{"executiveSummary":""}' }), nil)
	local s = views.summary({ aiSummary = '{"executiveSummary":"Checkout broke.","riskLevel":"medium","riskJustification":"Payments fail.","failingAreas":[{"area":"checkout","description":"card form"}, "login"],"recommendations":["Fix the form."]}' }) :: any
	eq(s.text, "Checkout broke.")
	eq(s.risk, "medium")
	eq(s.why, "Payments fail.")
	eq(#s.areas, 2)
	has(s.areas[1], "checkout")
	has(s.areas[1], "card form")
	eq(s.areas[2], "login")
	eq(s.recommendations[1], "Fix the form.")
end)

test("links parse launch URLs and the bridge", function()
	local l = links.launch_from_url("https://app.qualflare.com/project/acme-web/launches?p=launch&p.seq=128") :: any
	eq(l.slug, "acme-web")
	eq(l.seq, 128)
	local l2 = links.launch_from_url("https://app.qualflare.com/project/acme-web/launches?p.seq=7&p=launch") :: any
	eq(l2.seq, 7)
	eq(links.launch_from_url("https://app.qualflare.com/project/acme-web/launches"), nil)
	eq(links.launch_from_url("https://example.com/project/x/launches?p.seq=1"), nil)
	S.kv.slugs = { web = "acme-web" }
	eq(links.identifier_for("acme-web", { "api", "web" }), "web")
	eq(links.identifier_for("api", { "api", "web" }), "api")
	eq(links.identifier_for("nope", { "api", "web" }), nil)
	local u = links.bridge("fix", { id = "web", root = "/w/my repo" })
	eq(u, "qualflare-tern:fix?id=web&root=%2Fw%2Fmy%20repo")
	local action, params = links.parse_bridge(u)
	eq(action, "fix")
	eq(params.root, "/w/my repo")
	eq((links.parse_bridge("https://x")), nil)
end)

test("qf.lines returns trimmed non-empty lines", function()
	S.process["/bin/qf projects"] = { status = 0, stdout = "app-landing\n stage\n\nstarter\n", stderr = "", timed_out = false }
	local got: any
	qf.lines({ "projects" }, nil, function(r)
		got = r
	end)
	eq(got.ok, true)
	eq(#got.lines, 3)
	eq(got.lines[2], "stage")
end)

test("qf.lines: a timeout says qf didn't answer in time", function()
	S.process["/bin/qf projects"] = { status = -1, stdout = "", stderr = "", timed_out = true }
	local got: any
	qf.lines({ "projects" }, nil, function(r)
		got = r
	end)
	eq(got.ok, false)
	eq(got.status, -1)
	eq(got.err, "qf didn't answer in time")
	eq(got.stderr, "")
	eq(#got.lines, 0)
end)


---------------------------------------------------------------------------
-- Qualflare tab page
---------------------------------------------------------------------------


-- The first node in a view tree that `pred` accepts.
local function find(n: any, pred: (any) -> boolean): any
	if type(n) ~= "table" then
		return nil
	end
	if type(n.k) == "string" and pred(n) then
		return n
	end
	for _, v in n do
		local got = find(v, pred)
		if got then
			return got
		end
	end
	return nil
end
local function keyed(key: string): (any) -> boolean
	return function(n)
		return type(n.p) == "table" and n.p.key == key
	end
end

test("tab: launches page has head, verdict, change, trend, table and the selected card", function()
	local launches = (tern.json.decode(LAUNCHES) :: any).items
	local v = tab.view(st({ launches = launches, selected = launches[2].seq, refreshed = 1763294400 - 60 }))
	local t = S.text(v.main)
	has(t, "Qualflare")
	has(t, "updated 1 min ago")
	has(t, "8 of 120 failing")
	no(t, "than #41") -- #41 is on another branch: no like-for-like comparison
	no(S.kind_list(v.main), "stats")
	has(S.kind_list(v.main), "chart")
	has(t, "#" .. tostring(launches[2].seq))
	has(t, "Open on website")
	has(S.kind_list(v.main), "select")
	has(S.text(v.dock), "R refresh")
	eq(tab.selected_launch(st({ launches = launches, selected = 41 })).seq, 41)
	eq(tab.selected_launch(st({ launches = launches })).seq, 42)
	eq(find(v.main, keyed("launches")).p.wrap, true, "table and card wrap in a narrow pane")
end)

test("tab: table and card share the row by starting widths, so the card sits beside the table", function()
	local launches = (tern.json.decode(LAUNCHES) :: any).items
	local v = tab.view(st({ launches = launches }))
	local list = find(v.main, keyed("list"))
	local card = find(v.main, keyed("detail"))
	eq(list.p.basis, 0.6)
	eq(card.p.basis, 0.36)
	-- room for both: 60% + 36% + the gap fits, so wrap only kicks in when the minimums don't
	assert(list.p.basis + card.p.basis < 1)
end)

test("views: launches table hides Branch and Environment when no run has one", function()
	local function heads(n: any): string
		local t = {}
		for _, c in n.p.cols do
			table.insert(t, c.head)
		end
		return table.concat(t, ",")
	end
	local bare = views.launches_table({ { seq = 1, status = "passed", environmentName = "Staging", branch = tern.json.null } }, { now = 0, buttons = false })
	no(heads(bare), "Branch")
	has(heads(bare), "Environment")
	eq(#bare.p.rows[1].cells, #bare.p.cols, "one cell per column")
	local full = views.launches_table({ { seq = 1, status = "passed", branch = "main" } }, { now = 0 })
	has(heads(full), "Branch")
	no(heads(full), "Environment")
	eq(#full.p.rows[1].cells, #full.p.cols)
end)

test("polish: a run marked failed counts as failing even without failure counts", function()
	eq(views.failing({ failedCount = 1 }), true)
	eq(views.failing({ status = "failed" }), true)
	eq(views.failing({ status = "error" }), true)
	eq(views.failing({ status = "timeout" }), true)
	eq(views.failing({ status = "passed" }), false)
	eq(views.failing({ status = "running" }), false)
	local bare = { seq = 3, status = "failed", totalCount = 10, passedCount = 10, environmentName = "Staging" }
	local v = tab.verdict(bare, 0)
	eq(v.tone, "error")
	has(v.text, "✗ Latest run failed · Staging")
	local view = tab.view(st({ launches = { bare, { seq = 2, status = "passed", totalCount = 1, passedCount = 1 } }, clusters = { { id = 1, label = "boom" } } }))
	local chart = find(view.main, function(n)
		return n.k == "chart"
	end)
	eq(chart.p.series[2].tone, "error", "its bar is red")
	has(S.text(view.main), "Fix with omp")
	has(S.text(view.main), "Where to look")
end)

test("polish: failures with no total don't read as 'of 0'", function()
	local v = tab.verdict({ failedCount = 3 }, 0)
	has(v.text, "✗ 3 failing")
	no(v.text, "of 0")
end)

test("polish: trend bars are tall enough to tell 92% from 100%", function()
	local launches = (tern.json.decode(LAUNCHES) :: any).items
	local chart = find(tab.view(st({ launches = launches })).main, function(n)
		return n.k == "chart"
	end)
	eq(chart.p.size, "md")
end)

test("tab: verdict reads failing, passed and other states", function()
	local launches = (tern.json.decode(LAUNCHES) :: any).items
	local now = 1763294400
	local f = tab.verdict(launches[1], now)
	eq(f.tone, "error")
	has(f.text, "✗ 8 of 120 failing · feat/checkout · staging · ")
	local p = tab.verdict(launches[2], now)
	eq(p.tone, "success")
	has(p.text, "✓ Latest run passed · 118 tests · staging · ")
	no(p.text, "no branch")
	has(tab.verdict({ status = "running" }, now).text, "● Latest run running")
	has(tab.verdict({ status = "passed", totalCount = 0 }, now).text, "Latest run passed")
	has(tab.verdict({}, now).text, "Latest run")
end)

test("tab: one launch has no trend and no change line", function()
	local launches = (tern.json.decode(LAUNCHES) :: any).items
	local v = tab.view(st({ launches = { launches[2] } }))
	no(S.kind_list(v.main), "chart")
	no(S.text(v.main), "than #")
	no(S.text(v.main), "Same counts")
end)

test("tab: trend bars run oldest to newest, red where runs failed", function()
	local launches = (tern.json.decode(LAUNCHES) :: any).items
	local chart = find(tab.view(st({ launches = launches })).main, function(n)
		return n.k == "chart"
	end)
	eq(chart.p.kind, "bars")
	eq(#chart.p.series, 2)
	has(chart.p.series[1].title, "#41")
	eq(chart.p.series[1].value, 100)
	eq(chart.p.series[2].tone, "error")
	eq(chart.p.series[2].value, 92) -- 110 of 120
	-- a launch with no tests counts as 0, not NaN
	local zero = find(tab.view(st({ launches = { { seq = 2, totalCount = 0 }, { seq = 1 } } })).main, function(n)
		return n.k == "chart"
	end)
	eq(zero.p.series[1].value, 0)
end)

test("tab: an old newest run says how long ago the last run was", function()
	local launches = (tern.json.decode(LAUNCHES) :: any).items
	local newest = views.epoch(launches[1].createdAt) :: number
	local t = S.text(tab.view(st({ launches = launches, now = newest + 8 * 86400 + 60 })).main)
	has(t, "No runs in 8 days")
	no(S.text(tab.view(st({ launches = launches })).main), "No runs in")
end)

test("tab: the card has its status at the head and wraps its text", function()
	local l = { seq = 5, status = "failed", environmentName = "Staging", totalCount = 10, passedCount = 9, failedCount = 1, framework = "junit", os = "darwin/arm64", aiSummary = '{"executiveSummary":"Checkout broke.","riskLevel":"low","riskJustification":"Only one test.","failingAreas":["checkout"],"recommendations":["Continue monitoring test results for any regressions in later runs."]}' }
	local v = tab.view(st({ launches = { l } }))
	local card = find(v.main, keyed("detail"))
	eq(card.p.props["end"], "main.launches.detail.status", "end takes the badge's full id")
	has(S.text(card.p.head), "#5 · Staging")
	no(S.text(card), "no branch")
	no(S.kind_list(card), "list")
	no(S.kind_list(card), "test_summary")
	has(S.text(card), "Continue monitoring test results for any regressions in later runs.")
	has(S.text(card), "junit · darwin/arm64")
	has(S.text(card), "Only one test.")
end)

test("tab: where to look lists clusters only when the newest run failed", function()
	local launches = (tern.json.decode(LAUNCHES) :: any).items
	local clusters = (tern.json.decode(CLUSTERS) :: any).items
	local t = S.text(tab.view(st({ launches = launches, clusters = clusters })).main)
	has(t, "Where to look")
	has(t, "TimeoutError waiting for #pay-button")
	no(S.text(tab.view(st({ launches = { launches[2] }, clusters = clusters })).main), "Where to look")
	no(S.text(tab.view(st({ launches = launches })).main), "Where to look")
end)

test("tab: a launch just uploaded is marked new", function()
	local launches = (tern.json.decode(LAUNCHES) :: any).items
	has(S.text(tab.view(st({ launches = launches, fresh = 42 })).main), "new")
	no(S.text(tab.view(st({ launches = launches, fresh = 41 })).main), "| new")
end)

test("tab: Fix with omp shows only on failed launches", function()
	local launches = (tern.json.decode(LAUNCHES) :: any).items -- fixture: [1] failed, [2] passed
	has(S.text(tab.view(st({ launches = launches, selected = launches[1].seq })).main), "Fix with omp")
	assert(not string.find(S.text(tab.view(st({ launches = launches, selected = launches[2].seq })).main), "Fix with omp", 1, true))
end)

test("tab: the card shows the AI summary when there is one", function()
	local l = { seq = 5, status = "failed", totalCount = 10, passedCount = 9, failedCount = 1, aiSummary = '{"executiveSummary":"Checkout broke.","riskLevel":"high","riskJustification":"Payments fail.","failingAreas":["checkout"],"recommendations":["Fix the form."]}' }
	local t = S.text(tab.view(st({ launches = { l } })).main)
	has(t, "Checkout broke.")
	has(t, "Payments fail.")
	has(t, "Fix the form.")
end)

test("tab: Show more appears when another page exists", function()
	local launches = (tern.json.decode(LAUNCHES) :: any).items
	has(S.text(tab.view(st({ launches = launches, more = true })).main), "Show more")
	assert(not string.find(S.text(tab.view(st({ launches = launches })).main), "Show more", 1, true))
end)

test("tab: empty launches shows the empty state", function()
	local t = S.text(tab.view(st({ launches = {} })).main)
	has(t, "No launches yet")
	no(t, "Latest run")
end)

test("tab: loading, error and no-project states", function()
	has(S.kind_list(tab.view(st({ loading = true })).main), "skeleton")
	-- exit 3 with an empty stderr: the plugin's login line
	local e = S.text(tab.view(st({ error = "exit 3", status = 3 })).main)
	has(e, "Not logged in")
	has(e, "qf login demo-app")
	has(e, "Retry")
	-- qf's own text wins whenever it printed one
	local said = S.text(tab.view(st({ error = "Error: no token loaded", status = 3 })).main)
	has(said, "Error: no token loaded")
	no(said, "qf login demo-app")
	local none = st({})
	none.identifier = nil
	has(S.text(tab.view(none).main), "No Qualflare project here")
	-- stale data stays on screen while a refresh runs
	local launches = (tern.json.decode(LAUNCHES) :: any).items
	has(S.text(tab.view(st({ loading = true, launches = launches })).main), "8 of 120 failing")
end)

---------------------------------------------------------------------------
-- Qualflare dashboard
---------------------------------------------------------------------------

local OVERVIEW = [[{
  "window": {"from": "2026-11-11", "to": "2026-11-17", "days": 7},
  "buckets": ["2026-11-11","2026-11-12","2026-11-13","2026-11-14","2026-11-15","2026-11-16","2026-11-17"],
  "kpis": [
    {"key":"successRate","label":"Success rate","unit":"percent","latest":94.26,"previous":91,"percentChange":3.5,"trend":"up","target":95,"values":[90,null,92,93,94,94,94.26]},
    {"key":"flakeRate","label":"Flake rate","unit":"percent","latest":1,"previous":1.5,"percentChange":-33.3,"trend":"down","target":2,"values":[1,1,1,1,1,1,1]},
    {"key":"launchP90","label":"Launch p90","unit":"seconds","latest":252,"previous":233,"percentChange":8,"trend":"up","target":null,"values":[230,240,250,252,252,252,252]},
    {"key":"automationRate","label":"Automation","unit":"percent","latest":63.4,"previous":63.4,"percentChange":0,"trend":"none","target":null,"values":[63,63,63,63,63,63,63.4]},
    {"key":"defectsOpened","label":"Defects opened","unit":"count","latest":2,"previous":1,"percentChange":100,"trend":"up","target":null,"values":[0,1,0,2,1,0,2]},
    {"key":"launches","label":"Launches","unit":"count","latest":5,"previous":4,"percentChange":25,"trend":"up","target":null,"values":[3,4,5,4,3,4,5]}
  ],
  "warnings": [],
  "dataThrough": "2026-11-17T09:00:00Z"
}]]
local OV_NOW = 1794906000 -- 2026-11-17T09:00:00Z

local function dst(over: any): any
	local s: any = { identifier = "demo-app", projects = { "demo-app", "web" }, days = 7, data = nil, outdated = false, loading = false, now = OV_NOW + 300, menu_open = false }
	for k, v in over do
		s[k] = v
	end
	return s
end

test("dashboard.headline formats each unit", function()
	eq(dashboard.headline({ key = "successRate", unit = "percent", latest = 94.26 }), "94.3%")
	eq(dashboard.headline({ key = "automationRate", unit = "percent", latest = 63.4 }), "63%")
	eq(dashboard.headline({ key = "launchP90", unit = "seconds", latest = 42 }), "42s")
	eq(dashboard.headline({ key = "launchP90", unit = "seconds", latest = 252 }), "4m 12s")
	eq(dashboard.headline({ key = "launchP90", unit = "seconds", latest = 3780 }), "1h 3m")
	eq(dashboard.headline({ key = "launches", unit = "count", latest = 5 }), "5 today")
	eq(dashboard.headline({ key = "successRate", unit = "percent", latest = nil }), "–")
	eq(dashboard.headline({ key = "successRate", unit = "percent", latest = tern.json.null }), "–")
end)

test("dashboard.change colours by whether the direction is good", function()
	local none = dashboard.change({ key = "automationRate", trend = "none", percentChange = 0 }) :: any
	eq(none.text, "no change")
	eq(none.tone, "muted")
	eq(dashboard.change({ key = "successRate", trend = "neutral", percentChange = nil }), nil)
	local up = dashboard.change({ key = "successRate", trend = "up", percentChange = 3.5 }) :: any
	eq(up.text, "▲ 3.5%")
	eq(up.tone, "success")
	eq((dashboard.change({ key = "flakeRate", trend = "up", percentChange = 2 }) :: any).tone, "error")
	eq((dashboard.change({ key = "launchP90", trend = "down", percentChange = -8 }) :: any).tone, "success")
	eq((dashboard.change({ key = "launches", trend = "up", percentChange = 25 }) :: any).tone, "muted")
	eq((dashboard.change({ key = "defectsOpened", trend = "down", percentChange = -3.26 }) :: any).text, "▼ 3.3%")
end)

test("dashboard.meets compares against the target the website's way", function()
	eq(dashboard.meets({ key = "successRate", latest = 94, target = 95 }), false)
	eq(dashboard.meets({ key = "flakeRate", latest = 1, target = 2 }), true)
	eq(dashboard.meets({ key = "launchP90", latest = 300, target = 300 }), true)
	eq(dashboard.meets({ key = "successRate", latest = 94, target = nil }), nil)
	eq(dashboard.meets({ key = "successRate", latest = nil, target = 95 }), nil)
	eq(dashboard.meets({ key = "launches", latest = 5, target = 3 }), nil)
end)

test("dashboard view: six cards with lines, data age and the window buttons", function()
	local v = dashboard.view(dst({ data = tern.json.decode(OVERVIEW), refreshed = OV_NOW }))
	local t = S.text(v.main)
	for _, k in { "successRate", "flakeRate", "launchP90", "automationRate", "defectsOpened", "launches" } do
		local card = find(v.main, keyed(k))
		assert(card, "card " .. k)
		assert(find(card, function(n)
			return n.k == "chart" and n.p.kind == "line"
		end), "line chart in " .. k)
	end
	has(t, "94.3%")
	has(t, "4m 12s")
	has(t, "5 today")
	has(t, "▲ 3.5%")
	has(t, "no change")
	has(t, "data from 5 min ago")
	local function button(k: string): any
		return find(v.main, function(n)
			return n.k == "button" and n.p.props and n.p.props.key == k
		end)
	end
	local b7 = button("days7")
	local b28 = button("days28")
	eq(b7.p.props.variant, "primary")
	assert(b28.p.props.variant ~= "primary", "28 days isn't the active window")
	has(S.text(v.dock), "W window")
	no(t, "Metrics last updated")
end)

test("dashboard view: a fresh project's nulls show dashes and gaps", function()
	local data = tern.json.decode(OVERVIEW) :: any
	for _, k in data.kpis do
		k.latest, k.previous, k.percentChange, k.trend = tern.json.null, tern.json.null, tern.json.null, "neutral"
		for i in k.values do
			k.values[i] = tern.json.null
		end
	end
	local v = dashboard.view(dst({ data = data }))
	has(S.text(v.main), "–")
	no(S.text(v.main), "▲")
	local chart = find(find(v.main, keyed("successRate")), function(n)
		return n.k == "chart"
	end)
	eq(#chart.p.series, 7)
	eq(type(chart.p.series[1]), "table")
	eq(chart.p.series[1].value, nil)
end)

test("dashboard view: states", function()
	local none = dst({})
	none.identifier = nil
	has(S.text(dashboard.view(none).main), "No Qualflare project here")
	-- exit 3 with an empty stderr: the plugin's login line
	local e = S.text(dashboard.view(dst({ error = "exit 3", status = 3 })).main)
	has(e, "Not logged in")
	has(e, "qf login demo-app")
	has(e, "Retry")
	local said = S.text(dashboard.view(dst({ error = "Error: no token loaded", status = 3 })).main)
	has(said, "Error: no token loaded")
	no(said, "qf login demo-app")
	has(S.kind_list(dashboard.view(dst({ loading = true })).main), "skeleton")
	local old = S.text(dashboard.view(dst({ outdated = true })).main)
	has(old, "Update qf to use the dashboard")
	has(old, "brew install qualflare/tap/qf")
	has(S.text(dashboard.view(dst({ data = tern.json.decode(OVERVIEW), now = OV_NOW + 45 * 60 })).main), "Metrics last updated 45 min ago")
end)

test("views.overview_url is the project home", function()
	eq(views.overview_url("demo-app"), "https://app.qualflare.com/project/demo-app")
end)

local function overview_for(days: number): string
	return (string.gsub(OVERVIEW, '"days": 7', `"days": {days}`))
end

local function dash_projects()
	plain_projects()
	S.process["/bin/qf demo-app overview --days 7"] = { status = 0, stdout = overview_for(7), stderr = "", timed_out = false }
	S.process["/bin/qf demo-app overview --days 28"] = { status = 0, stdout = overview_for(28), stderr = "", timed_out = false }
end

test("dashboard block loads the overview and switches window", function()
	dash_projects()
	local B = S.blocks.dashboard
	local cx = S.block_cx(101, nil)
	local s = B.init(cx, { "demo-app" }, nil)
	eq(B.title(s), "Qualflare dashboard · demo-app")
	eq(s.days, 7)
	eq(s.data.window.days, 7)
	B.event(s, { ev = "action", act = "days28" }, cx)
	eq(s.days, 28)
	eq(s.data.window.days, 28)
	B.key(s, key("w"), cx)
	eq(s.days, 7)
	has(S.text(B.view(s, cx).main), "Success rate")
end)

test("dashboard block: an older window's late answer never wins", function()
	dash_projects()
	local B = S.blocks.dashboard
	local cx = S.block_cx(102, nil)
	local s = B.init(cx, { "demo-app" }, nil)
	S.defer = true
	B.event(s, { ev = "action", act = "refresh" }, cx) -- 7 days, in flight
	B.event(s, { ev = "action", act = "days28" }, cx) -- 28 days, in flight
	local q = S.deferred
	S.deferred = {}
	S.defer = false
	q[2]() -- the 28-day answer lands first
	q[1]() -- then the stale 7-day one
	eq(s.days, 28)
	eq(s.data.window.days, 28)
end)

test("dashboard block: an old qf and a logged-out project", function()
	dash_projects()
	S.process["/bin/qf old overview --days 7"] = { status = 0, stdout = "Usage:\n  qf old [command]\n", stderr = "", timed_out = false }
	S.process["/bin/qf out overview --days 7"] = { status = 3, stdout = "", stderr = "Error: no token loaded", timed_out = false }
	local B = S.blocks.dashboard
	local old = B.init(S.block_cx(103, nil), { "old" }, nil)
	eq(old.outdated, true)
	has(S.text(B.view(old, S.block_cx(103, nil)).main), "Update qf")
	local out = B.init(S.block_cx(104, nil), { "out" }, nil)
	eq(out.status, 3)
	eq(out.outdated, false)
end)

test("dashboard block: records known_identifiers like the launches pane", function()
	dash_projects()
	S.blocks.dashboard.init(S.block_cx(110, nil), { "demo-app" }, nil)
	local known = S.kv.known_identifiers
	eq(type(known), "table", "known_identifiers is written")
	eq(#known, 2)
	eq(known[1], "demo-app")
	eq(known[2], "web")
end)

test("dashboard block: a failed qf projects keeps known_identifiers", function()
	S.kv.known_identifiers = { "demo-app" }
	projects_fail()
	S.blocks.dashboard.init(S.block_cx(111, "/nowhere"), {}, nil)
	eq(#S.kv.known_identifiers, 1)
end)

test("dashboard block: no project and qf failing shows the reason, not the neutral state", function()
	projects_fail()
	local B = S.blocks.dashboard
	local cx = S.block_cx(112, "/nowhere")
	local s = B.init(cx, {}, nil)
	local t = S.text(B.view(s, cx).main)
	has(t, "Can't reach Qualflare")
	has(t, "Error: x")
	has(t, "Retry")
	no(t, "No Qualflare project here")
end)

test("dashboard block: no project and qf missing shows the install hint", function()
	S.spawn_fail = true
	local B = S.blocks.dashboard
	local cx = S.block_cx(113, "/nowhere")
	local s = B.init(cx, {}, nil)
	local t = S.text(B.view(s, cx).main)
	has(t, "Can't run qf")
	has(t, "brew install qualflare/tap/qf")
	no(t, "No Qualflare project here")
end)

test("dashboard block: Retry loads the project list again", function()
	projects_fail()
	local B = S.blocks.dashboard
	local cx = S.block_cx(114, "/nowhere")
	local s = B.init(cx, {}, nil)
	S.process["/bin/qf projects"] = { status = 0, stdout = "demo-app\n", stderr = "", timed_out = false }
	S.process["/bin/qf demo-app overview --days 7"] = { status = 0, stdout = overview_for(7), stderr = "", timed_out = false }
	B.event(s, { ev = "action", act = "retry" }, cx)
	eq(s.identifier, "demo-app")
	eq(s.error, nil)
	has(S.text(B.view(s, cx).main), "Success rate")
end)

test("dashboard block: the refresh timer stops once the pane is gone", function()
	dash_projects()
	S.panes = { { pane = 105, title = "" } }
	S.blocks.dashboard.init(S.block_cx(105, nil), { "demo-app" }, nil)
	local t = S.timers[#S.timers]
	S.panes = {}
	local before = #S.runs
	t.fn()
	eq(#S.runs, before, "no qf after the pane closed")
end)

test("dashboard block: saved state comes back", function()
	dash_projects()
	local B = S.blocks.dashboard
	local s = B.init(S.block_cx(106, nil), { "demo-app" }, nil)
	B.event(s, { ev = "action", act = "days28" }, S.block_cx(106, nil))
	local saved = B.save(s)
	eq(saved.identifier, "demo-app")
	eq(saved.days, 28)
	local back = B.init(S.block_cx(107, nil), { "web" }, saved)
	eq(back.identifier, "demo-app")
	eq(back.days, 28)
end)

test("dashboard and launches panes link to each other and to the website", function()
	dash_projects()
	local B = S.blocks.dashboard
	local cx = S.block_cx(108, nil)
	local s = B.init(cx, { "demo-app" }, nil)
	B.event(s, { ev = "action", act = "open" }, cx)
	eq(S.opened[#S.opened], "https://app.qualflare.com/project/demo-app?src=tern")
	B.event(s, { ev = "action", act = "launches" }, cx)
	eq(S.opened[#S.opened], "qualflare-tern:launches?id=demo-app")
	local L = S.blocks.launches
	local lcx = S.block_cx(109, nil)
	local ls = L.init(lcx, { "demo-app" }, nil)
	L.event(ls, { ev = "action", act = "dashboard" }, lcx)
	eq(S.opened[#S.opened], "qualflare-tern:dashboard?id=demo-app")
	has(S.text(tab.view(ls).main), "Dashboard")
end)

test("window: Show dashboard and the bridge open the dashboard beside", function()
	S.panes = { { pane = 3, cwd = "/w/repo/packages/web", title = "" } }
	S.files["/w/repo/.qualflare/test-state.md"] = STATE
	local cx = S.window_cx(3)
	S.commands.overview.run(cx)
	eq(cx.blocks[1][1], "qualflare.dashboard")
	eq(cx.blocks[1][2][1], "acme-web")
	eq(cx.blocks[1][3], "beside")

	S.panes = {
		{ pane = 3, kind = "plugin", cwd = "", title = "", block = "qualflare.launches" },
		{ pane = 4, kind = "plugin", cwd = "", title = "", block = "qualflare.dashboard" },
		{ pane = 5, kind = "terminal", cwd = "/w/repo", title = "" },
	}
	local wcx = S.window_cx(3)
	eq(S.routes[1]({ url = "qualflare-tern:dashboard?id=demo-app", pane = 3, mods = {} }, wcx).handled, true)
	eq(wcx.blocks[1][1], "qualflare.dashboard")
	eq(wcx.blocks[1][2][1], "demo-app")
	eq(S.routes[1]({ url = "qualflare-tern:launches?id=demo-app", pane = 4, mods = {} }, wcx).handled, true)
	eq(wcx.blocks[2][1], "qualflare.launches")
	-- from a terminal, or with a malformed id: swallowed, nothing opens
	eq(S.routes[1]({ url = "qualflare-tern:dashboard?id=demo-app", pane = 5, mods = {} }, wcx).handled, true)
	eq(S.routes[1]({ url = "qualflare-tern:dashboard?id=..%2Fx", pane = 3, mods = {} }, wcx).handled, true)
	eq(#wcx.blocks, 2)
end)

test("link route: a reserved identifier in a bridge link opens nothing", function()
	S.files["/w/repo/.qualflare/test-state.md"] = STATE
	S.panes = { { pane = 3, kind = "plugin", cwd = "", title = "", block = "qualflare.launches" } }
	local cx = S.window_cx(3)
	eq(S.routes[1]({ url = "qualflare-tern:dashboard?id=login", pane = 3, mods = {} }, cx).handled, true)
	eq(#cx.blocks, 0)
	-- the same link with a real identifier does open, so the 0 above is the rule's doing
	S.routes[1]({ url = "qualflare-tern:dashboard?id=demo-app", pane = 3, mods = {} }, cx)
	eq(#cx.blocks, 1)
end)

test("review: an unknown data age keeps the cards; all-empty numbers explain why", function()
	local data = tern.json.decode(OVERVIEW) :: any
	data.dataThrough = tern.json.null
	local v = dashboard.view(dst({ data = data }))
	assert(find(v.main, keyed("successRate")), "the cards stay when only the data age is unknown")
	has(S.text(v.main), "data age unknown")
	no(S.text(v.main), "No metrics yet")
	local empty = tern.json.decode(OVERVIEW) :: any
	for _, k in empty.kpis do
		k.latest = tern.json.null
	end
	local e = dashboard.view(dst({ data = empty }))
	has(S.text(e.main), "No metrics yet")
	assert(find(e.main, keyed("successRate")), "cards still drawn")
end)

test("review: switching window never shows the other window's numbers as its own", function()
	dash_projects()
	local B = S.blocks.dashboard
	local cx = S.block_cx(110, nil)
	local s = B.init(cx, { "demo-app" }, nil)
	eq(s.data.window.days, 7)
	S.defer = true
	B.key(s, key("w"), cx) -- 28 days asked, not answered yet
	eq(s.days, 28)
	eq(s.data, nil, "no 7-day numbers under the 28-day button while it loads")
	has(S.kind_list(B.view(s, cx).main), "skeleton")
	S.deferred = {}
	S.defer = false
	-- the 28-day request fails: still no 7-day numbers shown as 28
	S.process["/bin/qf demo-app overview --days 28"] = { status = 7, stdout = "", stderr = "Error: timeout", timed_out = false }
	B.event(s, { ev = "action", act = "refresh" }, cx)
	eq(s.data, nil)
	eq(s.status, 7)
	-- back to 7 shows the 7-day numbers it already has, at once
	S.defer = true
	B.key(s, key("w"), cx)
	eq(s.data.window.days, 7)
	S.deferred = {}
	S.defer = false
	-- a save that mixes windows comes back without the mismatched numbers
	local back = B.init(S.block_cx(111, nil), { "demo-app" }, { identifier = "demo-app", days = 28, data = tern.json.decode(OVERVIEW) })
	assert(back.data == nil or back.data.window.days == 28, "restored data must match the window")
end)

test("review: target-coloured headlines keep the title style; open on website; caption", function()
	local v = dashboard.view(dst({ data = tern.json.decode(OVERVIEW) }))
	local card = find(v.main, keyed("successRate"))
	local span = find(card, function(n)
		return n.k == "text" and n.p.spans and n.p.spans[1] and n.p.spans[1].t == "94.3%"
	end)
	eq(span.p.spans[1].s, "title error")
	assert(find(v.main, function(n)
		return n.k == "button" and n.p.props and n.p.props.key == "open"
	end), "an Open on website button")
	has(S.text(v.main), "daily average of the 7 days before")
end)

test("dashboard block: an old qf rejecting --days reads as outdated", function()
	dash_projects()
	S.process["/bin/qf old2 overview --days 7"] = { status = 1, stdout = "", stderr = "Error: unknown flag: --days\nUsage:\n  qf old2 [command]", timed_out = false }
	S.process["/bin/qf old3 overview --days 7"] = { status = 1, stdout = "", stderr = 'Error: unknown command "overview" for "qf old3"', timed_out = false }
	local B = S.blocks.dashboard
	for _, id in { "old2", "old3" } do
		local s = B.init(S.block_cx(120, nil), { id }, nil)
		eq(s.outdated, true, id)
		has(S.text(B.view(s, S.block_cx(120, nil)).main), "Update qf to use the dashboard")
	end
end)

test("dashboard: a warning before the unknown-flag error still shows Update qf", function()
	dash_projects()
	S.process["/bin/qf old5 overview --days 7"] = { status = 1, stdout = "", stderr = "warning: x\nError: unknown flag: --days", timed_out = false }
	local B = S.blocks.dashboard
	local cx = S.block_cx(121, nil)
	local s = B.init(cx, { "old5" }, nil)
	has(S.text(B.view(s, cx).main), "Update qf to use the dashboard")
end)

test("dashboard: errors use the dashboard wording", function()
	dash_projects()
	S.process["/bin/qf boom overview --days 7"] = { status = 1, stdout = "", stderr = "Error: boom", timed_out = false }
	local B = S.blocks.dashboard
	local cx = S.block_cx(122, nil)
	local s = B.init(cx, { "boom" }, nil)
	local state = find(B.view(s, cx).main, keyed("state"))
	eq(state.p.title, "Couldn't load the dashboard")
	eq(state.p.text, "Error: boom")
end)

---------------------------------------------------------------------------
-- Dashboard polish
---------------------------------------------------------------------------

test("polish: the server's data warnings are shown", function()
	local data = tern.json.decode(OVERVIEW) :: any
	data.warnings = { "The window starts before the 90-day retention; older days are empty." }
	has(S.text(dashboard.view(dst({ data = data })).main), "90-day retention")
end)

test("polish: staleness is judged at the last refresh, and an old refresh says so", function()
	-- refreshed 45 min after the newest bucket: the server is stale
	local stale = dashboard.view(dst({ data = tern.json.decode(OVERVIEW), refreshed = OV_NOW + 45 * 60, now = OV_NOW + 46 * 60 }))
	has(S.text(stale.main), "Metrics last updated 46 min ago")
	-- refreshed 5 min after the bucket, then the laptop slept for 14 h: not the server's fault
	local slept = dashboard.view(dst({ data = tern.json.decode(OVERVIEW), refreshed = OV_NOW + 5 * 60, now = OV_NOW + 14 * 3600 }))
	no(S.text(slept.main), "Metrics last updated")
	has(S.text(slept.main), "Last refreshed 13 h ago")
end)

test("polish: only real help output reads as an old qf; other non-JSON is an error", function()
	dash_projects()
	S.process["/bin/qf proxy overview --days 7"] = { status = 0, stdout = "<html><title>Wi-Fi login</title></html>\n", stderr = "", timed_out = false }
	local B = S.blocks.dashboard
	local s = B.init(S.block_cx(130, nil), { "proxy" }, nil)
	eq(s.outdated, false)
	has(s.error or "", "<html><title>Wi-Fi login")
	S.process["/bin/qf old4 overview --days 7"] = { status = 0, stdout = "Usage:\n  qf old4 [command]\n", stderr = "", timed_out = false }
	eq(B.init(S.block_cx(131, nil), { "old4" }, nil).outdated, true)
end)

test("polish: opening a view a project already has focuses that pane", function()
	S.files["/w/repo/.qualflare/test-state.md"] = STATE
	S.panes = {
		{ pane = 3, kind = "plugin", cwd = "", title = "Qualflare · demo-app", block = "qualflare.launches" },
		{ pane = 4, kind = "plugin", cwd = "", title = "Qualflare dashboard · demo-app", block = "qualflare.dashboard" },
		{ pane = 6, kind = "terminal", cwd = "/w/repo/packages/web", title = "" },
		{ pane = 7, kind = "plugin", cwd = "", title = "Qualflare dashboard · acme-web", block = "qualflare.dashboard" },
	}
	local cx = S.window_cx(3)
	eq(S.routes[1]({ url = "qualflare-tern:dashboard?id=demo-app", pane = 3, mods = {} }, cx).handled, true)
	eq(#cx.blocks, 0, "no second dashboard")
	eq(S.focused_panes[#S.focused_panes], 4)
	S.routes[1]({ url = "qualflare-tern:launches?id=demo-app", pane = 4, mods = {} }, cx)
	eq(#cx.blocks, 0)
	eq(S.focused_panes[#S.focused_panes], 3)
	-- the palette command too, for the focused terminal's project
	local wcx = S.window_cx(6)
	S.commands.overview.run(wcx)
	eq(#wcx.blocks, 0)
	eq(S.focused_panes[#S.focused_panes], 7)
	-- a project with no open view still gets a new pane
	S.routes[1]({ url = "qualflare-tern:dashboard?id=web", pane = 3, mods = {} }, cx)
	eq(cx.blocks[1][1], "qualflare.dashboard")
end)

test("views.pane_title matches the block titles", function()
	eq(views.pane_title("qualflare.launches", "demo-app"), S.blocks.launches.title({ identifier = "demo-app" }))
	eq(views.pane_title("qualflare.dashboard", "demo-app"), S.blocks.dashboard.title({ identifier = "demo-app" }))
	eq(views.pane_title("qualflare.launches", nil), "Qualflare")
	eq(views.pane_title("qualflare.dashboard", nil), "Qualflare dashboard")
end)

test("open_view focuses the pane whose title pane_title gives", function()
	S.panes = { { pane = 9, kind = "plugin", cwd = "", title = views.pane_title("qualflare.dashboard", "demo-app"), block = "qualflare.dashboard" } }
	local cx = S.window_cx(9)
	S.routes[1]({ url = "qualflare-tern:dashboard?id=demo-app", pane = 9, mods = {} }, cx)
	eq(S.focused_panes[#S.focused_panes], 9)
	eq(#cx.blocks, 0, "no second dashboard")
	-- another project's dashboard is not this one: a new block opens
	S.panes = { { pane = 9, kind = "plugin", cwd = "", title = "Qualflare dashboard · web", block = "qualflare.dashboard" } }
	local other = S.window_cx(9)
	S.routes[1]({ url = "qualflare-tern:dashboard?id=demo-app", pane = 9, mods = {} }, other)
	eq(other.blocks[1][1], "qualflare.dashboard")
	eq(#S.focused_panes, 1, "the web dashboard is not focused")
end)

test("polish: the Dashboard button has its own icon", function()
	local launches = (tern.json.decode(LAUNCHES) :: any).items
	local v = tab.view(st({ launches = launches }))
	local b = find(v.main, function(n)
		return n.k == "button" and n.p.props and n.p.props.key == "dashboard"
	end)
	eq(b.p.props.icon, "gauge")
end)

---------------------------------------------------------------------------
-- the website origin (app_url) and the QF_API_URL warning
---------------------------------------------------------------------------

test("views.app: default, configured, trimmed, invalid", function()
	eq(views.app(), "https://app.qualflare.com")
	S.kv.app_url = "https://stage.example.com//"
	eq(views.app(), "https://stage.example.com")
	S.kv.app_url = "http://localhost:5173"
	eq(views.app(), "http://localhost:5173")
	for _, bad in { "javascript:x", "http://", "https:///", 42 } :: { any } do
		S.kv.app_url = bad
		eq(views.app(), "https://app.qualflare.com", `app_url {tostring(bad)}`)
	end
end)

test("views URLs honour app_url", function()
	S.kv.app_url = "https://stage.example.com"
	eq(views.launch_url("demo-app", 3), "https://stage.example.com/project/demo-app/launches?p=launch&p.seq=3")
	eq(views.overview_url("demo-app"), "https://stage.example.com/project/demo-app")
	eq(views.project_url("demo-app", "launches"), "https://stage.example.com/project/demo-app/launches")
	eq(views.cluster_url("demo-app", 7), "https://stage.example.com/project/demo-app/clusters/7")
	eq(views.defect_url("demo-app", 2), "https://stage.example.com/project/demo-app/defects?p=defect&p.seq=2")
end)

test("links.launch_from_url accepts the configured origin and the default", function()
	S.kv.app_url = "https://stage.example.com"
	local l = links.launch_from_url("https://stage.example.com/project/acme-web/launches?p=launch&p.seq=5") :: any
	eq(l.slug, "acme-web")
	eq(l.seq, 5)
	local d = links.launch_from_url("https://app.qualflare.com/project/acme-web/launches?p=launch&p.seq=6") :: any
	eq(d.slug, "acme-web")
	eq(d.seq, 6)
	eq(links.launch_from_url("https://other.example.com/project/acme-web/launches?p=launch&p.seq=7"), nil)
end)

test("views.open works for a window context", function()
	S.files["/w/repo/.qualflare/test-state.md"] = STATE
	S.panes = { { pane = 3, cwd = "/w/repo", title = "" } }
	-- a spy proves the command goes through views.open, not a bare cx:open
	local real = views.open
	local calls = 0
	views.open = function(cx, url)
		calls += 1
		return real(cx, url)
	end
	local ok, err = pcall(S.commands.dashboard.run, S.window_cx(3))
	views.open = real
	assert(ok, err)
	eq(calls, 1)
	eq(S.opened[1], "https://app.qualflare.com/project/demo-app/launches")
	eq(#S.toasts, 0)
end)

test("views.redact_url drops userinfo, query and fragment", function()
	eq(views.redact_url("https://api.stage.example.com"), "https://api.stage.example.com")
	eq(views.redact_url("https://u:p@api.stage.example.com:8443/v1?k=1#x"), "https://api.stage.example.com:8443/v1")
	eq(views.redact_url("https://u:p@ss@host/x"), "https://host/x") -- last @ of the authority wins
	eq(views.redact_url("https://:tok@host"), "https://host")
	eq(views.redact_url("user:pw@host:80/a"), "host:80/a") -- no scheme
	eq(views.redact_url("https://api.qualflare.com/"), "https://api.qualflare.com/")
	-- qf trims QF_API_URL before parsing it, so a padded value still works
	eq(views.redact_url(" https://u:tok@api.stage.example.com"), "https://api.stage.example.com")
	eq(views.redact_url("\thttps://u:tok@api.stage.example.com/v1 \n"), "https://api.stage.example.com/v1")
	-- Go's strings.TrimSpace trims Unicode spaces too (U+00A0, U+3000)
	eq(views.redact_url("\u{A0}\u{3000}https://u:tok@api.stage.example.com"), "https://api.stage.example.com")
end)

-- The warning flag lives in the views module for the whole run, and these
-- three tests must keep this order: the two quiet tests come before `warns
-- once`, whose toast proves neither of them used the flag up. Any test that
-- opens a website with QF_API_URL set must also come after them.
test("bridge links do not warn", function()
	S.env.QF_API_URL = "https://api.stage.example.com"
	plain_projects()
	local L = S.blocks.launches
	local lcx = S.block_cx(110, nil)
	local ls = L.init(lcx, { "demo-app" }, nil)
	L.event(ls, { ev = "action", act = "dashboard" }, lcx)
	eq(S.opened[#S.opened], "qualflare-tern:dashboard?id=demo-app")
	S.panes = { { pane = 3, kind = "plugin", cwd = "", title = "", block = "qualflare.launches" } }
	local wcx = S.window_cx(3)
	eq(S.routes[1]({ url = "qualflare-tern:dashboard?id=demo-app", pane = 3, mods = {} }, wcx).handled, true)
	eq(wcx.blocks[1][1], "qualflare.dashboard")
	eq(#S.toasts, 0)
end)

test("views.open stays quiet when app_url is set or the endpoint is the default", function()
	S.env.QF_API_URL = "https://api.stage.example.com"
	S.kv.app_url = "https://stage.example.com"
	views.open(S.effect_cx(), views.overview_url("demo-app"))
	eq(#S.toasts, 0, "app_url set")
	S.kv.app_url = nil
	S.env.QF_API_URL = "https://api.qualflare.com/"
	views.open(S.effect_cx(), views.overview_url("demo-app"))
	eq(#S.toasts, 0, "the default endpoint")
	S.env.QF_API_URL = "https://u:p@api.qualflare.com"
	views.open(S.effect_cx(), views.overview_url("demo-app"))
	eq(#S.toasts, 0, "userinfo only")
	S.env.QF_API_URL = " https://api.qualflare.com "
	views.open(S.effect_cx(), views.overview_url("demo-app"))
	eq(#S.toasts, 0, "padded with spaces, which qf trims")
	eq(#S.opened, 4)
end)

test("views.open warns once when QF_API_URL is not production", function()
	S.env.QF_API_URL = "https://u:secret@api.stage.example.com"
	-- An app_url with no scheme is ignored (the website stays production), so
	-- it must not silence the warning.
	S.kv.app_url = "stage.example.com"
	views.open(S.effect_cx(), "https://app.qualflare.com/project/demo-app")
	eq(#S.toasts, 1, "an unusable app_url still warns")
	eq(S.toasts[1][1], "info")
	eq(S.toasts[1][2], "QF_API_URL points at https://api.stage.example.com, but the website opens on https://app.qualflare.com")
	eq(S.toasts[1][3], "Set app_url in the plugin settings if that is wrong.")
	assert(not string.find(S.toasts[1][2] .. S.toasts[1][3], "secret", 1, true))
	S.kv.app_url = nil
	views.open(S.effect_cx(), "https://app.qualflare.com/project/web")
	eq(#S.toasts, 1, "warns once")
	eq(S.opened[1], "https://app.qualflare.com/project/demo-app")
	eq(S.opened[2], "https://app.qualflare.com/project/web")
end)

---------------------------------------------------------------------------
-- copy: set-up text names every coding agent that runs /qf-init
---------------------------------------------------------------------------

test("copy: the launches pane without a project names all four hosts", function()
	S.process["/bin/qf projects"] = { status = 0, stdout = "", stderr = "", timed_out = false }
	local B = S.blocks.launches
	local cx = S.block_cx(140, "/nowhere")
	local s = B.init(cx, {}, nil)
	local t = S.text(B.view(s, cx).main)
	has(t, "No Qualflare project here")
	has(t, "Claude Code, Codex, OpenCode or omp")
end)

test("copy: the dashboard without a project names all four hosts", function()
	S.process["/bin/qf projects"] = { status = 0, stdout = "", stderr = "", timed_out = false }
	local B = S.blocks.dashboard
	local cx = S.block_cx(141, "/nowhere")
	local s = B.init(cx, {}, nil)
	local t = S.text(B.view(s, cx).main)
	has(t, "No Qualflare project here")
	has(t, "Claude Code, Codex, OpenCode or omp")
end)

test("copy: the no-project toast names all four hosts", function()
	S.panes = { { pane = 3, kind = "terminal", cwd = "/nowhere", title = "", at_prompt = true } }
	S.commands.upload.run(S.window_cx(3))
	eq(#S.toasts, 1)
	eq(S.toasts[1][2], "No Qualflare project here")
	eq(S.toasts[1][3], copy.SET_UP_TOAST)
	eq(#S.writes, 0, "nothing typed")
end)

test("copy: SET_UP_HINT text is pinned", function()
	eq(copy.SET_UP_HINT, "Run /qf-init in your coding agent (Claude Code, Codex, OpenCode or omp), or pick a project above.")
	eq(copy.SET_UP_TOAST, "Run /qf-init in your coding agent (Claude Code, Codex, OpenCode or omp) to set one up.")
end)

---------------------------------------------------------------------------
-- contract: qf's own fixtures (tests/fixtures/contract, copied from qualflare-cli)
---------------------------------------------------------------------------

local F = require("./fixtures")

test("contract: launches-list fixture is what the tab renders", function()
	local d = tern.json.decode(F["contract/launches-list.json"])
	eq(type(d.paging.page), "number")
	eq(type(d.paging.pages), "number")
	eq(type(d.paging.perPage), "number")
	eq(type(d.paging.totalItems), "number")
	local items = views.items(d)
	assert(items ~= nil and #items > 0, "launches-list has items")
	has(S.text(views.launches_table(items)), tostring(items[1].seq))
end)

test("contract: overview fixture drives the dashboard", function()
	local d = tern.json.decode(F["contract/overview.json"])
	eq(#d.kpis, 6)
	local keys: { [string]: boolean } = {}
	for _, kpi in d.kpis do
		keys[kpi.key] = true
	end
	for _, k in { "successRate", "flakeRate", "launchP90", "automationRate", "defectsOpened", "launches" } do
		eq(keys[k], true, `kpi {k}`)
	end
	for _, kpi in d.kpis do
		for _, f in { "key", "label", "unit", "latest", "trend", "values" } do
			assert(kpi[f] ~= nil, `kpi {kpi.key} has {f}`)
		end
		-- null in the contract: the decoder drops null object members
		for _, f in { "previous", "percentChange", "target" } do
			assert(kpi[f] == nil or type(kpi[f]) == "number", `kpi {kpi.key} {f} is nil or a number`)
		end
	end
	eq(type(d.window.from), "string")
	eq(type(d.window.to), "string")
	eq(type(d.window.days), "number")
	eq(type(d.warnings), "table")
	eq(#d.buckets, #d.kpis[1].values)
	local v = dashboard.view({ identifier = "demo-app", projects = { "demo-app" }, days = d.window.days, data = d, outdated = false, loading = false, now = os.time(), menu_open = false })
	for _, kpi in d.kpis do
		has(S.text(v.main), kpi.label)
	end
end)

test("contract: clusters-list fixture decodes to items with paging", function()
	local d = tern.json.decode(F["contract/clusters-list.json"])
	assert(views.items(d) ~= nil, "clusters-list has items")
	eq(type(d.paging.totalItems), "number")
end)

test("contract: the collect lens reads the new success line", function()
	local L = S.lenses.collect
	local s = L.open({ args = { "demo-app" } }, S.effect_cx())
	for _, l in lines("Processing 2 test result file(s)...\nOK Test results collected successfully (launch #12; 5 tests: 4 passed, 1 failed, 0 skipped, 0 errors)") do
		L.line(s, l)
	end
	L.finish(s, 0)
	local v = L.view(s)
	local t = S.text(v)
	has(t, "2 file(s)")
	has(t, "launch #12")
	has(t, "4 passed")
	assert(find(v, function(n)
		return n.k == "button" and n.p.text == "Open launches"
	end), "an Open launches button")
end)

print(`{passed} passed, {failed} failed, {pending} pending`)
if failed > 0 then
	error("tests failed")
end
