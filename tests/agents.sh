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
# deny glob (the catch-all deny with an exclude list is checked against the allow globs).
PUBLISHER=agents/blue-kc-publisher.json
ALLOW_CASES='[
  "gh pr create --base main --head BLUE-12-add-thing --fill-first --body-file /tmp/pr-repo-BLUE-12.md",
  "gh pr create --base main --head BLUE-12-add-thing --draft --fill-first --body-file /tmp/pr-repo-BLUE-12.md",
  "gh pr create --base main --head BLUE-9-a/b.c --fill-first --body-file /tmp/pr-a_b.1-2.md",
  "gh pr edit 31 --body-file /tmp/pr-repo-BLUE-12.md"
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
  "gh pr merge 31",
  "gh pr close 31",
  "gh pr ready 31",
  "gh api repos/o/r"
]'
rule_failures="$(jq -r --argjson allow "$ALLOW_CASES" --argjson deny "$DENY_CASES" '
  def glob2re: gsub("(?<c>[][\\\\.()+?|^${}])"; "\\\(.c)") | gsub("\\*"; ".*") | "^" + . + "$";
  . as $spec
  | def shell($effect): [$spec.permissions.rules[] | select(.capability == "shell" and .effect == $effect and ((.match // []) != ["*"])) | .match[] | glob2re];
  def v2($c): [$spec.toolsSettings.shell.allowedCommands[] | select(. as $r | $c | test("^(" + $r + ")$"))] | length > 0;
  def v3($c): ([shell("allow")[] | select(. as $g | $c | test($g))] | length > 0)
    and ([shell("deny")[] | select(. as $g | $c | test($g))] | length == 0);
  ($allow[] | select(v2(.) | not) | "V2 should allow: \(.)"),
  ($allow[] | select(v3(.) | not) | "V3 should allow: \(.)"),
  ($deny[] | select(v2(.)) | "V2 should deny: \(.)"),
  ($deny[] | select(v3(.)) | "V3 should deny: \(.)")
' "$PUBLISHER" 2>&1)"
if [ -z "$rule_failures" ]; then
  pass "publisher allows only the exact gh pr create and gh pr edit forms (V2 and V3)"
else
  fail "publisher allows only the exact gh pr create and gh pr edit forms (V2 and V3)" "$rule_failures"
fi

if [ "$failures" -gt 0 ]; then
  echo "$failures check(s) failed"
  exit 1
fi
