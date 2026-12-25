#!/usr/bin/env python3
"""Check the CI workflow against three hardening rules.

1. Every `uses:` is pinned to a 40-character commit SHA with a `# version`
   comment. A tag like `@v4` can be moved to other code after review; a SHA
   cannot. Local actions (`./...`) and `docker://` images are skipped.
2. Every job sets `timeout-minutes:`. Without it a hung step holds a runner
   for GitHub's default of six hours. A job that only calls another workflow
   (`uses:` on the job itself) is skipped: GitHub refuses the key there, and the
   called workflow sets its own limit.
3. Every `curl -o <file>` has a later `sha256sum -c` line naming that file,
   before the first line that unzips it, and every `*_SHA256:` value is 64
   lowercase hex characters. A download that is unpacked before it is checked,
   or never checked, runs whatever the release host serves.

The file is read line by line (stdlib only, no YAML library), so the rules
assume the plain block style ci.yml uses. Full-line `#` comments are ignored.

Usage: python3 tests/check_workflow.py [path]   (default .github/workflows/ci.yml)
Prints one line per violation and exits 1, or exits 0 when there are none.
"""
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
DEFAULT = ROOT / ".github" / "workflows" / "ci.yml"

USES = re.compile(r"^\s*(?:-\s+)?uses:\s*(\S+)(.*)$")
PINNED = re.compile(r"@[0-9a-f]{40}$")
VERSION_COMMENT = re.compile(r"^\s+# \S")
CURL_OUT = re.compile(r"(?:^|\s)(?:-[A-Za-z]*o|--output)(?:\s+|=)(\S+)")
SHA_ENV = re.compile(r"^\s*(\w+_SHA256):\s*(.*?)\s*$")
HEX64 = re.compile(r"^[0-9a-f]{64}$")


def unquote(value):
    if len(value) >= 2 and value[0] == value[-1] and value[0] in "\"'":
        return value[1:-1]
    return value


def indent(line):
    return len(line) - len(line.lstrip(" "))


def names(line, file):
    return re.search(r"(?<![\w./-])" + re.escape(file) + r"(?![\w./-])", line) is not None


def check_uses(lines):
    for n, line in lines:
        m = USES.match(line)
        if not m:
            continue
        value, rest = unquote(m.group(1)), m.group(2)
        if value.startswith("./") or value.startswith("docker://"):
            continue
        if not PINNED.search(value):
            yield n, f"uses: {value} is not pinned to a commit SHA"
        elif not VERSION_COMMENT.match(rest):
            yield n, f"uses: {value} has no # version comment"


def check_timeouts(lines):
    jobs_at = next((i for i, (_, line) in enumerate(lines) if re.match(r"^jobs:\s*$", line)), None)
    if jobs_at is None:
        return
    body = []
    for n, line in lines[jobs_at + 1:]:
        if indent(line) == 0:
            break
        body.append((n, line))
    if not body:
        return
    job_indent = indent(body[0][1])
    jobs = []
    for n, line in body:
        if indent(line) == job_indent:
            jobs.append((n, line.strip().rstrip(":"), []))
        elif jobs:
            jobs[-1][2].append(line)
    for n, name, block in jobs:
        keys = [line for line in block if indent(line) == indent(block[0])] if block else []
        if any(re.match(r"^\s*uses:", line) for line in keys):
            continue
        if not any(re.match(r"^\s*timeout-minutes:", line) for line in keys):
            yield n, f"job {name} has no timeout-minutes"


def check_downloads(lines):
    for i, (n, line) in enumerate(lines):
        if not re.search(r"(?:^|\s)curl\s", line):
            continue
        m = CURL_OUT.search(line)
        if not m:
            continue
        file = unquote(m.group(1))
        later = lines[i + 1:]
        check = next((k for k, (_, l) in enumerate(later) if "sha256sum -c" in l and names(l, file)), None)
        unzip = next((k for k, (_, l) in enumerate(later) if "unzip" in l and names(l, file)), None)
        if check is None:
            yield n, f"curl -o {file} has no sha256sum -c"
        elif unzip is not None and unzip < check:
            yield later[unzip][0], f"curl -o {file} is unzipped before its sha256sum -c"
    for n, line in lines:
        m = SHA_ENV.match(line)
        if m and not HEX64.match(unquote(re.sub(r"\s+#.*$", "", m.group(2)))):
            yield n, f"{m.group(1)} is not 64 lowercase hex characters"


def main(argv):
    shown = argv[1] if len(argv) > 1 else DEFAULT.relative_to(ROOT).as_posix()
    path = pathlib.Path(argv[1]) if len(argv) > 1 else DEFAULT
    lines = [(n, line) for n, line in enumerate(path.read_text().splitlines(), 1)
             if line.strip() and not line.lstrip().startswith("#")]
    problems = sorted([*check_uses(lines), *check_timeouts(lines), *check_downloads(lines)])
    for n, message in problems:
        print(f"{shown}:{n}: {message}")
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
