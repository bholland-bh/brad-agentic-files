#!/usr/bin/env bash
# Checks for the generated agent specs in agents/*.json. Prints one PASS or FAIL line per check
# and exits non-zero when any check fails. Requires bash and jq 1.6 or later.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
cd "$ROOT" || exit 1

# MCP servers whose entry must be byte-identical in every agent that lists it.
SHARED_SERVERS="atlassian github aws-knowledge"

# MCP env values that are public, non-secret settings. Every other env value must be secret://.
PUBLIC_ENV='[
  "CODECOV_BASE_URL=https://codecov.io",
  "SUMO_API_BASE_URL=https://api.sumologic.com/api"
]'

failures=0

pass() { echo "PASS: $1"; }
fail() {
  echo "FAIL: $1"
  [ -z "${2:-}" ] || printf '%s\n' "$2" | sed 's/^/  /'
  failures=$((failures + 1))
}

if ! command -v jq >/dev/null 2>&1; then
  fail "jq is installed" "jq 1.6 or later is required"
  exit 1
fi

shopt -s nullglob
agents=(agents/*.json)
if [ "${#agents[@]}" -eq 0 ]; then
  fail "agents/*.json exist" "no agent specs found in $ROOT/agents"
  exit 1
fi

# (a) agents/*.json match what agents/build.sh generates from agents/src/.
if output="$(agents/build.sh --check 2>&1)"; then
  pass "agents/*.json match agents/build.sh output"
else
  fail "agents/*.json match agents/build.sh output" "$output"
fi

# (b) Every agent spec is valid JSON.
invalid=""
for file in "${agents[@]}"; do
  if ! err="$(jq empty "$file" 2>&1)"; then
    invalid+="$file: $err"$'\n'
  fi
done
if [ -z "$invalid" ]; then
  pass "every agents/*.json is valid JSON"
else
  fail "every agents/*.json is valid JSON" "${invalid%$'\n'}"
fi

# (c) Shared MCP entries have exactly one distinct value across the agents that list them.
for server in $SHARED_SERVERS; do
  values="$(jq -c --arg s "$server" '.mcpServers[$s] // empty' "${agents[@]}" 2>/dev/null | LC_ALL=C sort | uniq -c)"
  count="$(printf '%s' "$values" | grep -c . || true)"
  if [ "$count" -eq 1 ]; then
    pass "mcpServers.$server is identical in every agent that lists it"
  elif [ "$count" -eq 0 ]; then
    fail "mcpServers.$server is identical in every agent that lists it" "no agent lists $server"
  else
    fail "mcpServers.$server is identical in every agent that lists it" "$count distinct values:"$'\n'"$values"
  fi
done

# (d) Every MCP env value is a secret:// reference, apart from the public settings above.
literal="$(jq -r --argjson public "$PUBLIC_ENV" '
  (.mcpServers // {}) | to_entries[] | .key as $server
  | (.value.env // {}) | to_entries[]
  | select((.value | tostring | startswith("secret://")) | not)
  | select("\(.key)=\(.value)" as $pair | $public | any(. == $pair) | not)
  | "\(input_filename): mcpServers.\($server).env.\(.key) is not a secret:// reference"
' "${agents[@]}" 2>&1)"
if [ -z "$literal" ]; then
  pass "every MCP env value is secret:// or a listed public setting"
else
  fail "every MCP env value is secret:// or a listed public setting" "$literal"
fi

# (e) Every literal V2 shell command (no regex metacharacters) is also a V3 shell allow match.
missing="$(jq -r '
  ([.permissions.rules[]? | select(.capability == "shell" and .effect == "allow") | .match[]?]) as $v3
  | (.toolsSettings.shell.allowedCommands // [])[]
  | select(test("[][\\\\.()*+?|^${}]") | not)
  | select(. as $c | $v3 | index($c) | not)
  | "\(input_filename): V2 allowedCommands entry \"\(.)\" is not a V3 shell allow match"
' "${agents[@]}" 2>&1)"
if [ -z "$missing" ]; then
  pass "every literal V2 shell command is a V3 shell allow match"
else
  fail "every literal V2 shell command is a V3 shell allow match" "$missing"
fi

# (f) The publisher's gh pr create and gh pr edit rules accept the exact forms and nothing else.
# V2: the command must fully match one allowedCommands regex. V3: it must match an allow glob and no
# deny rule, where a deny rule fires when the command matches one of its globs and none of its
# `exclude` globs. That includes the catch-all deny, so an allow form missing from its `exclude`
# list fails here. V3 `*` matches any characters, spaces included.
PUBLISHER=agents/blue-kc-publisher.json
ALLOW_CASES='[
  "gh pr create --base main --head BLUE-12-add-thing --fill-first --body-file /tmp/pr-repo-BLUE-12-add-thing.md",
  "gh pr create --base main --head BLUE-12-add-thing --draft --fill-first --body-file /tmp/pr-repo-BLUE-12-add-thing.md",
  "gh pr create --base main --head BLUE-9-a/b.c --fill-first --body-file /tmp/pr-a_b.1-2.md",
  "gh pr edit 31 --body-file /tmp/pr-repo-BLUE-12-add-thing.md"
]'
DENY_CASES='[
  "gh pr create --base main --head BLUE-12-add-thing --title x --fill-first --body-file /tmp/pr-a.md",
  "gh pr create --base main --head BLUE-12-add-thing --fill-first --title x --body-file /tmp/pr-a.md",
  "gh pr create --base main --head BLUE-12-add-thing --fill-first --body x",
  "gh pr create --base main --head BLUE-12-add-thing --fill-first --web",
  "gh pr create --base main --head BLUE-12-add-thing --fill-first -F /tmp/pr-a.md",
  "gh pr create --base main --head BLUE-12-add-thing --fill-first --body-file /etc/passwd",
  "gh pr create --base main --head BLUE-12-add-thing --fill-first --body-file /tmp/other.md",
  "gh pr create --base main --head BLUE-12-add-thing --fill-first --body-file /tmp/pr-../etc/x.md",
  "gh pr create --base main --head BLUE-12-add-thing --fill-first --body-file /tmp/pr-a/b.md",
  "gh pr create --base main --head BLUE-12-add-thing --fill-first --body-file ~/pr-a.md",
  "gh pr create --base main --head BLUE-12-add-thing --fill-first --body-file /tmp/pr-a.txt",
  "gh pr create --base main --head BLUE-12-add-thing --fill-first --body-file \"/tmp/pr-a.md\"",
  "gh pr create --base main --head feature --fill-first --body-file /tmp/pr-a.md",
  "gh pr create --base develop --head BLUE-12-add-thing --fill-first --body-file /tmp/pr-a.md",
  "gh pr create --base main --head BLUE-12-add-thing --fill --body-file /tmp/pr-a.md",
  "gh pr create --base main --head BLUE-12-add-thing --fill-first --body-file /tmp/pr-a.md --draft",
  "gh pr create --base main --head BLUE-12-add-thing --fill-first --body-file /tmp/pr-a.md; ls",
  "gh pr edit 31 --title x --body-file /tmp/pr-a.md",
  "gh pr edit 31 --body x",
  "gh pr edit 31 --body-file /tmp/other.md",
  "gh pr edit 31 --body-file /tmp/pr-../x.md",
  "gh pr edit abc --body-file /tmp/pr-a.md",
  "gh pr edit --body-file /tmp/pr-a.md",
  "gh pr create --base main --head BLUE-12-x -R other/repo --fill-first --body-file /tmp/pr-a.md",
  "gh pr create --base main --head BLUE-12-x --repo other/repo --fill-first --body-file /tmp/pr-a.md",
  "gh pr create --base main --head BLUE-12-x -B develop --fill-first --body-file /tmp/pr-a.md",
  "gh pr create --base main --head BLUE-12-x -H other --fill-first --body-file /tmp/pr-a.md",
  "gh pr create --base main --head BLUE-12-x --base=develop --fill-first --body-file /tmp/pr-a.md",
  "gh pr create --base main --head BLUE-12-x --head=other --fill-first --body-file /tmp/pr-a.md",
  "gh pr create --base main --head BLUE-12-x --recover /tmp/pr-a.md --fill-first --body-file /tmp/pr-a.md",
  "gh pr create --base main --head BLUE-12-x --template t --fill-first --body-file /tmp/pr-a.md",
  "gh pr create --base main --head BLUE-12-x -T t --fill-first --body-file /tmp/pr-a.md",
  "gh pr create --base main --head BLUE-12-x --reviewer someone --fill-first --body-file /tmp/pr-a.md",
  "gh pr create --base main --head BLUE-12-x --label bug --fill-first --body-file /tmp/pr-a.md",
  "gh pr create --base main --head BLUE-12-x --assignee someone --fill-first --body-file /tmp/pr-a.md",
  "gh pr create --base main --head BLUE-12-x --fill-first --body-file /tmp/pr-a --body-file README.md",
  "gh pr create --base main --head BLUE-12-x --draft --fill-first --body-file /tmp/pr-a --body-file README.md",
  "gh pr create --base main --head BLUE-12-x --draft --label bug --fill-first --body-file /tmp/pr-a.md",
  "gh pr edit 31 --base develop --body-file /tmp/pr-a.md",
  "gh pr edit 31 -R o/r --body-file /tmp/pr-a.md",
  "gh pr edit 31 --add-reviewer x --body-file /tmp/pr-a.md",
  "gh pr edit 31 --add-label x --body-file /tmp/pr-a.md",
  "gh pr edit 31 --remove-label x --body-file /tmp/pr-a.md",
  "gh pr edit 31 --milestone x --body-file /tmp/pr-a.md",
  "gh pr edit 31 -m x --body-file /tmp/pr-a.md",
  "gh pr edit 31 --body-file /tmp/pr-a --body-file README.md",
  "gh pr merge 31",
  "gh pr close 31",
  "gh pr ready 31",
  "gh api repos/o/r"
]'
# check_shell_rules <spec> <allow cases JSON> <deny cases JSON> <label>: apply the V2 and V3 rules
# described above to each case, and print one PASS or FAIL line.
check_shell_rules() {
  local spec="$1" allow="$2" deny="$3" label="$4" allow_count deny_count rule_failures
  allow_count="$(jq -n --argjson c "$allow" '$c | length')"
  deny_count="$(jq -n --argjson c "$deny" '$c | length')"
  rule_failures="$(jq -r --argjson allow "$allow" --argjson deny "$deny" '
    def glob2re: gsub("(?<c>[][\\\\.()+?|^${}])"; "\\\(.c)") | gsub("\\*"; ".*") | "^" + . + "$";
    . as $spec
    | def rules($effect): [$spec.permissions.rules[] | select(.capability == "shell" and .effect == $effect)];
    def hits($c; $globs): [($globs // [])[] | glob2re | select(. as $g | $c | test($g))] | length > 0;
    def v2($c): [$spec.toolsSettings.shell.allowedCommands[] | select(. as $r | $c | test("^(" + $r + ")$"))] | length > 0;
    def v3($c): ([rules("allow")[] | select(hits($c; .match) and (hits($c; .exclude) | not))] | length > 0)
      and ([rules("deny")[] | select(hits($c; .match) and (hits($c; .exclude) | not))] | length == 0);
    ($allow[] | select(v2(.) | not) | "V2 should allow: \(.)"),
    ($allow[] | select(v3(.) | not) | "V3 should allow: \(.)"),
    ($deny[] | select(v2(.)) | "V2 should deny: \(.)"),
    ($deny[] | select(v3(.)) | "V3 should deny: \(.)")
  ' "$spec" 2>&1)"
  if [ -z "$rule_failures" ]; then
    pass "$label (V2 and V3): $allow_count allowed and $deny_count denied commands checked"
  else
    fail "$label (V2 and V3)" "$rule_failures"
  fi
}

check_shell_rules "$PUBLISHER" "$ALLOW_CASES" "$DENY_CASES" "publisher allows only the exact gh pr create and gh pr edit forms"

# (g) The flaky triage agent runs only the flaky-tests script, with a restricted argument charset.
# The same V2 and V3 evaluation as (f) applies.
FLAKY=agents/blue-kc-flaky-triage.json
FLAKY_SCRIPT="/usr/bin/python3 ~/.agents/skills/flaky-tests/scripts/flaky_tests.py"
FLAKY_ALLOW_CASES="$(jq -n --arg s "$FLAKY_SCRIPT" '[
  $s,
  ($s + " --owner o --days 14 --top 10 --format json"),
  ($s + " --check-auth --owner o"),
  ($s + " --owner o --repos a,b-c.d --max-commits 50 --min-always-fail 3 --format markdown")
]')"
FLAKY_DENY_CASES="$(jq -n --arg s "$FLAKY_SCRIPT" '[
  "python3 ~/.agents/skills/flaky-tests/scripts/flaky_tests.py --owner o",
  "/usr/bin/python3 -c x",
  "/usr/bin/python3 /tmp/x.py",
  "/usr/bin/python3 -m http.server",
  "/usr/bin/python3 ~/.agents/skills/flaky-tests/scripts/other.py --owner o",
  "/usr/bin/python3 ~/.agents/skills/flaky-tests/scripts/flaky_tests.py.bak --owner o",
  ($s + " --owner o; ls"),
  ($s + " --owner o | cat"),
  ($s + " --owner $(id)"),
  ($s + " --owner `id`"),
  ($s + " --owner o > /tmp/x"),
  ($s + " --owner o < /tmp/x"),
  ($s + " --owner o & ls"),
  ($s + " --owner \"o\""),
  ($s + " --owner \u0027o\u0027"),
  ($s + " --repos ../x/y"),
  ($s + " --repos /etc/passwd"),
  "git status",
  "gh pr list"
]')"
check_shell_rules "$FLAKY" "$FLAKY_ALLOW_CASES" "$FLAKY_DENY_CASES" "flaky triage agent runs only the flaky-tests script"

# V3 globs can't whitelist flags, so unknown flags and extra words are denied by the V2 regex only.
v2_leaks="$(jq -r --arg s "$FLAKY_SCRIPT" '
  [($s + " --unknown x"), ($s + " extra"), ($s + " --owner o extra")] as $cases
  | (.toolsSettings.shell.allowedCommands) as $rules
  | $cases[] | . as $c | select([$rules[] | select(. as $r | $c | test("^(" + $r + ")$"))] | length > 0)
  | "V2 should deny: \(.)"
' "$FLAKY" 2>&1)"
if [ -z "$v2_leaks" ]; then
  pass "flaky triage agent V2 regex denies unknown flags and extra words"
else
  fail "flaky triage agent V2 regex denies unknown flags and extra words" "$v2_leaks"
fi

if [ "$failures" -gt 0 ]; then
  echo "$failures check(s) failed"
  exit 1
fi
