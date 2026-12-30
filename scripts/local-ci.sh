#!/usr/bin/env bash
# Local CI for LukeHolmes/LukeHolmes.github.io (Coldforge portfolio, GitHub Pages from main).
# The repo has no .github/workflows, no package.json and no build step, so there are no workflow
# commands to mirror. This script runs basic static-site integrity checks instead:
#   - required files exist and are non-empty (index.html, CNAME, gxplearn.html)
#   - every local src/href reference in the HTML files resolves to a file in the repo
#   - HTML files parse (python3 html.parser)
# Every step runs even if an earlier one fails; each result is recorded. Exit 0 only if every
# non-skipped step passed. Usage: bash scripts/local-ci.sh
set -uo pipefail
# Use the checkout the script is run from (so the branch copy can test a main checkout); fall back to the script's repo.
ROOT=$(git rev-parse --show-toplevel 2>/dev/null || true)
if [ -z "$ROOT" ]; then ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd); fi
cd "$ROOT"

REPO="LukeHolmes/LukeHolmes.github.io"
REPO_SHORT="LukeHolmes.github.io"
NOTE="no workflows or package.json in repo; static integrity checks only"
START=$(date +%s)
declare -a NAMES=() RESULTS=()
FAILED=0

record() { NAMES+=("$1"); RESULTS+=("$2"); }

run_step() {
  local name="$1"; shift
  echo ""
  echo "=== [$name] $* ==="
  if "$@"; then
    record "$name" "pass"; echo "--- [$name] PASS"
  else
    local code=$?
    record "$name" "fail (exit $code)"; FAILED=1; echo "--- [$name] FAIL (exit $code)"
  fi
}

skip_step() {
  record "$1" "skipped: $2"
  echo ""
  echo "=== [$1] SKIPPED: $2 ==="
}

# Result log (LOCAL_CI_STANDARD.md section 2). Override the file with CI_RESULTS_FILE.
# Default: /workspace/bot-lab/ci-results/<repo>.jsonl if that directory exists, else the line is printed.
write_result() {
  local line
  line=$(node -e '
    const [repo, branch, sha, result, steps, dur, note] = process.argv.slice(1);
    const ts = new Date(Date.now() - new Date().getTimezoneOffset() * 60000).toISOString().replace(/\.\d{3}Z$/, "") +
      (() => { const o = -new Date().getTimezoneOffset(); const s = o >= 0 ? "+" : "-"; const a = Math.abs(o); return s + String(Math.floor(a/60)).padStart(2,"0") + ":" + String(a%60).padStart(2,"0"); })();
    process.stdout.write(JSON.stringify({ ts, repo, branch, sha, bot: "Coldforge Dev", result, steps: JSON.parse(steps), duration_s: Number(dur), note }));
  ' "$REPO" "$BRANCH" "$SHA" "$RESULT" "$STEPS_JSON" "$DUR" "$NOTE")
  local target="${CI_RESULTS_FILE:-}"
  if [ -z "$target" ] && [ -d /workspace/bot-lab/ci-results ]; then
    target="/workspace/bot-lab/ci-results/$REPO_SHORT.jsonl"
  fi
  if [ -n "$target" ]; then
    mkdir -p "$(dirname "$target")"
    printf '%s\n' "$line" >> "$target"
    echo "result logged to $target"
  else
    echo "result (no ci-results dir; set CI_RESULTS_FILE to log):"
  fi
  printf '%s\n' "$line"
}

git_info() {
  SHA=$(git rev-parse HEAD)
  BRANCH=$(git branch --show-current || true)
  if [ -z "$BRANCH" ]; then
    BRANCH="detached@$(git rev-parse --short HEAD)"
    if [ "$(git rev-parse HEAD)" = "$(git rev-parse -q --verify origin/main 2>/dev/null || echo none)" ]; then BRANCH="main"; fi
  fi
  if [ -n "$(git status --porcelain --untracked-files=no)" ]; then NOTE="$NOTE; working tree has uncommitted changes"; fi
}

git_info

required_files() {
  local rc=0 f
  for f in index.html CNAME gxplearn.html; do
    if [ -s "$f" ]; then echo "ok: $f"; else echo "missing or empty: $f"; rc=1; fi
  done
  return $rc
}

local_refs() {
  python3 - <<'PY'
import os, re, sys, urllib.parse
bad = 0; checked = 0
for dirpath, dirs, files in os.walk("."):
    dirs[:] = [d for d in dirs if d not in (".git", "node_modules")]
    for fn in files:
        if not fn.endswith(".html"): continue
        p = os.path.join(dirpath, fn)
        html = open(p, encoding="utf-8", errors="replace").read()
        for m in re.finditer(r"""(?:src|href)\s*=\s*["']([^"']+)["']""", html):
            ref = m.group(1).strip()
            if not ref or ref.startswith(("#", "mailto:", "tel:", "data:", "javascript:")): continue
            if re.match(r"^[a-zA-Z][a-zA-Z0-9+.-]*:", ref) or ref.startswith("//"): continue
            path = urllib.parse.unquote(ref.split("#")[0].split("?")[0])
            if not path: continue
            target = os.path.join(".", path.lstrip("/")) if path.startswith("/") else os.path.join(dirpath, path)
            if path.endswith("/"): target = os.path.join(target, "index.html")
            checked += 1
            if not os.path.exists(target) and not os.path.exists(os.path.join(target, "index.html")):
                print(f"broken: {p} -> {ref}"); bad += 1
print(f"checked {checked} local references, {bad} broken")
sys.exit(1 if bad else 0)
PY
}

html_parse() {
  python3 - <<'PY'
import os, sys
from html.parser import HTMLParser
rc = 0
for dirpath, dirs, files in os.walk("."):
    dirs[:] = [d for d in dirs if d not in (".git", "node_modules")]
    for fn in files:
        if fn.endswith(".html"):
            p = os.path.join(dirpath, fn)
            try:
                HTMLParser().feed(open(p, encoding="utf-8").read())
                print(f"parsed: {p}")
            except Exception as e:
                print(f"parse error: {p}: {e}"); rc = 1
sys.exit(rc)
PY
}

run_step required-files required_files
run_step local-refs local_refs
run_step html-parse html_parse
skip_step workflows "repo has no .github/workflows, so there are no CI commands to mirror"
skip_step build "static GitHub Pages site with no build step"

if [ "$FAILED" -eq 0 ]; then RESULT=pass; else RESULT=fail; fi
DUR=$(( $(date +%s) - START ))

STEPS_JSON=$(for i in "${!NAMES[@]}"; do printf '%s\t%s\n' "${NAMES[$i]}" "${RESULTS[$i]}"; done | node -e '
  const o = {};
  for (const l of require("fs").readFileSync(0, "utf8").split("\n")) {
    if (!l) continue; const t = l.indexOf("\t"); o[l.slice(0, t)] = l.slice(t + 1);
  }
  process.stdout.write(JSON.stringify(o));
')

echo ""
echo "=== local CI summary ($REPO $BRANCH $SHA) ==="
for i in "${!NAMES[@]}"; do printf '  %-22s %s\n' "${NAMES[$i]}" "${RESULTS[$i]}"; done
echo "  result: $RESULT  duration: ${DUR}s"
write_result

[ "$RESULT" = pass ]
