# Qualflare for Tern

A [Tern](https://docs.stencil.so/tern/) plugin for [Qualflare](https://qualflare.com). It turns test runs in your terminal into Qualflare uploads, and shows launches and failures as native views.

```sh
tern plugin install github.com/Qualflare/qualflare-tern
```

It needs the [Qualflare CLI](https://github.com/qualflare/qualflare-cli) (`brew install qualflare/tap/qf`), logged in with `qf login <identifier>`. The plugin never sees your token: every call goes through `qf`. A project is set up when it has `.qualflare/test-state.md`, which `/qf-init` writes from Claude Code, Codex, OpenCode or omp ([qualflare-ai](https://github.com/Qualflare/qualflare-ai)). Tern looks for it in the terminal's folder and every folder above, up to the Git root or your home folder; a Git submodule that the parent project's file lists as a package counts as part of that project.

Both halves are included: `host.luau` runs in Tern's session daemon, `window.luau` in each window.

## What it does

**Upload prompt after tests.** When a test command finishes in a Qualflare project and has written new reports to `qualflare-results/` or `.qualflare/results/`, at the project's root or in one of its packages, Tern types `qf <identifier> collect <reports>` at your prompt, with the identifier of the package that holds them. Press Enter to upload, or clear it. Nothing runs on its own. After a `cd` in the command (`cd packages/web && npm test`) the paths are typed in full. New reports in more than one package (`pnpm -r test`) are typed as one `qf <identifier> collect …` per package, joined by `&&`, each under its own package's identifier; the chain stops at the first upload that fails and is typed whole however many reports there are. `&&` needs a POSIX-style shell: fish before 3.0, nushell and Windows PowerShell 5 do not parse it. A test run that writes no report file (a plain `go test ./...`) doesn't trigger it; use a Qualflare reporter, `--junitxml`, or Playwright's JSON reporter. File names with control characters, bidi or zero-width format characters, or bytes that aren't valid UTF-8 are left out.

**Native `qf` output.**
- `qf <id> collect …` shows a result card: uploaded, not logged in, plan limit, retry. It also shows skipped attachments and an *Open launches* button. A chain of them, as typed for reports in several packages, shows qf's plain output instead: Tern makes no card for a line of several commands.
- `qf <id> launches list`, `clusters list` and `defects list` show a table instead of JSON. Double-click a row, or press its open button, to see it on the website. The *Raw* toggle shows the JSON.

**Qualflare pane.** *Qualflare: Show launches* opens a Qualflare pane beside the focused one, for that pane's project:
- one line on the latest run (`✗ 8 of 120 failing · main · Staging · 12 min ago`), what changed since the last run on the same branch and environment (`+2 tests · 8 more failing than #41`), or a reminder when the last run is over a week old;
- the pass rate of the last 20 runs as bars, red where a run failed;
- the recent launches and, for the selected one, Qualflare's AI summary (risk, failing areas, recommendations);
- when the latest run failed, *Where to look*: up to three failure clusters seen since that run started.

*Open on website* shows the launch's test results on the website. *Fix with omp* starts omp on a failed launch; it needs the Qualflare plugin in omp, installed with `omp plugin marketplace add Qualflare/qualflare-ai`, then `omp plugin install qualflare@qualflare`. *Upload* types `qf <id> collect …` into a terminal of the project. A menu at the top switches between the projects you're logged in to (`qf projects`). With no projects, the pane shows qf's own line (not signed in: run `qf login <identifier>`, then press `r` or *Retry* to load the list). The pane refreshes every minute, and at once when `qf <id> collect` finishes in any terminal, selecting the new launch and marking it *new*.

Keys: `↑`/`↓` select, `⏎` open on website, `r` refresh, `d` dashboard, `u` upload, `p` project.

**Qualflare dashboard.** *Qualflare: Show dashboard* (or *Dashboard* in the Qualflare pane) opens the project's Overview beside the focused pane, as the website shows it: success rate, flake rate, launch p90, automation, defects opened and launches. Each card shows the latest number, green or red against the project's target, its change against the previous period, and a daily line. Switch between the last 7 and 28 days. Opening a view a project already has open focuses that pane. It needs a `qf` with `qf <id> overview`; an older one gets an "Update qf" message. Keys: `w` window, `r` refresh, `l` launches, `p` project, `⏎` open on website.

Clicking a website launch link (`https://app.qualflare.com/project/<slug>/launches?…p.seq=<n>`, or the same path on your `app_url`) in a terminal opens the Qualflare pane on that launch, when you're logged in to that project. Turn this off with *Qualflare: Toggle opening Qualflare links in Tern*.

**Palette commands.**

| Command | What it does |
|---|---|
| *Qualflare: Show launches* | Opens the Qualflare pane beside the focused pane, for its project |
| *Qualflare: Upload test results* | Types one `qf <id> collect <report files>` per package that holds reports (the reports newer than the project's last test run, or all of them when none are newer), joined by `&&`, into a terminal of the project that is at its prompt |
| *Qualflare: Show dashboard* | Opens the Qualflare dashboard beside the focused pane, for its project |
| *Qualflare: Open website* | Opens the project in the browser |
| *Qualflare: Fix failing tests with omp* | Starts an omp agent on `/skill:qf-fix` (needs the Qualflare plugin in omp, installed with `omp plugin marketplace add Qualflare/qualflare-ai`, then `omp plugin install qualflare@qualflare`) |
| *Qualflare: Toggle upload prompt after tests* | Turns the upload prompt on or off |
| *Qualflare: Toggle opening Qualflare links in Tern* | Dashboard launch links open in the Qualflare pane, or in the browser |

**Status widget.** *Qualflare upload* shows the last `qf collect` result. After a chain it names every project in it (`acme-web, demo-app: Not logged in`), since the chain has one exit status. Add it from the palette with *Edit widgets…*.

**Carly.** Carly can call `plugins.qualflare.launches()`, `clusters()` and `project()`, and knows which Qualflare project the focused pane is in. Ask it "what failed in the last launch?". Each export waits up to 35 seconds for qf.

## Settings

Settings live in the plugin's `kv.json` (`<state>/plugin-data/qualflare/`):

| Key | Default | Meaning |
|---|---|---|
| `app_url` | `https://app.qualflare.com` | The website the plugin opens, when you use another Qualflare (`https://stage.example.com`). While it is unset or not an http(s) URL and `QF_API_URL` points elsewhere, the first website open says so (the endpoint is shown without any `user:password@`) |
| `auto_prompt` | `true` | The upload prompt after test runs |
| `qf_path` | searched (see below) | The `qf` executable |
| `report_dirs` | `[]` | More report folders to watch, relative to each package |
| `slugs` | `{}` | Dashboard slug per `qf` identifier, when they differ (`{"web": "acme-web"}`) |
| `route_links` | `true` | Open website launch links clicked in terminals in the Qualflare pane |

The plugin looks for `qf` on every call, in this order: the `qf_path` setting, the `QF_BIN` environment variable, each folder on `PATH`, then `/opt/homebrew/bin`, `/usr/local/bin`, `/home/linuxbrew/.linuxbrew/bin`, `~/.local/bin` and `~/go/bin`, and finally plain `qf`. Nothing is remembered, so installing qf or changing `qf_path` works without restarting Tern.

Every `qf` call gets 15 seconds to answer (`QF_TIMEOUT=15s`), after which qf gives up on its own; Tern stops any call still running at 30 seconds, which with the 15 seconds only happens if qf hangs. A `QF_TIMEOUT` exported in the environment Tern starts with wins over the 15 seconds (Tern still stops it at 30 seconds).

## Development

```sh
tern plugin link .            # load it from this folder; saving reloads it
tern plugin types .           # regenerate tern.d.luau after upgrading Tern
scripts/check.sh              # analyzer, tests, then the CI workflow check (or: scripts/check.sh analyze|test|workflow)
```

`scripts/check.sh` needs `luau` and `luau-lsp` on PATH (or `LUAU_LSP` pointing at luau-lsp) and fails on any analyzer diagnostic, failed test or workflow check; CI runs the same script on every push to main and every pull request. CI pins `actions/checkout` to a commit SHA and checks the luau and luau-lsp downloads against SHA-256 sums in `ci.yml`; when you change a version, change its sum too. `scripts/check.sh workflow` fails on an unpinned action, a missing `timeout-minutes` or an unverified download. The tests run the plugin's handlers against a stand-in `tern` API (`tests/stub.luau`). `tests/bundle.py` puts everything in one chunk because the Luau CLI gives modules read-only globals. `tests/fixtures/contract/` holds copies of qf's contract fixtures (qualflare-cli `cmd/testdata/contract/`, source commit in `SOURCE`), so the views are tested against what qf really prints. Plugin logs: start Tern with `STENCIL_LOG=warn,stencil=info,tern::plugin=debug`.

## License

Apache-2.0
