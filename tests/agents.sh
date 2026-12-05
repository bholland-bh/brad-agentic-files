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

if [ "$failures" -gt 0 ]; then
  echo "$failures check(s) failed"
  exit 1
fi
