#!/usr/bin/env bash
# Checks for the generated agent specs in agents/*.json. Prints one PASS or FAIL line per check
# and exits non-zero when any check fails. Requires bash and jq 1.6 or later.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
cd "$ROOT" || exit 1

# MCP servers whose entry must be byte-identical in every agent that lists it.
SHARED_SERVERS="atlassian github aws-knowledge grafana sumo-mcp-readonly"

# MCP env values that are public, non-secret settings. Every other env value must be secret://.
PUBLIC_ENV='[
  "CODECOV_BASE_URL=https://codecov.io",
  "SUMO_API_BASE_URL=https://api.sumologic.com/api"
]'

# Longest inline `prompt` an agent source may have. A longer prompt moves to agents/prompts/<agent>.md.
PROMPT_MAX_CHARS=2000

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

# (e2) KiroCrew refuses a V2 allowedCommands entry longer than 1024 characters (it reads the entry
# as unreadable, so the entry allows nothing at runtime). The regex checks below use jq's own
# regex engine and can't see that limit, so check the length of every entry of every agent.
ALLOWED_COMMAND_MAX_CHARS=1024
too_long="$(jq -r --argjson max "$ALLOWED_COMMAND_MAX_CHARS" '
  (.toolsSettings.shell.allowedCommands // [])[]
  | select(length > $max)
  | "\(input_filename): allowedCommands entry is \(length) characters (limit \($max)): \(.[0:80])..."
' "${agents[@]}" 2>&1)"
if [ -z "$too_long" ]; then
  pass "every V2 allowedCommands entry is at most $ALLOWED_COMMAND_MAX_CHARS characters (the KiroCrew limit)"
else
  fail "every V2 allowedCommands entry is at most $ALLOWED_COMMAND_MAX_CHARS characters (the KiroCrew limit)" "$too_long"
fi

# (f) The publisher's gh pr create and gh pr edit rules accept the exact forms and nothing else.
# V2: the command must fully match one allowedCommands regex. V3: it must match an allow glob and no
# deny rule, where a deny rule fires when the command matches one of its globs and none of its
# `exclude` globs. That includes the catch-all deny, so an allow form missing from its `exclude`
# list fails here. V3 `*` matches any characters, spaces and newlines included, and a V2 regex must
# match the whole command (\A and \z, so `^` and `$` can't match at a newline inside it).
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
# check_shell_rules <spec> <allow cases JSON> <deny cases JSON> <label> [<V3-only deny cases JSON>]:
# apply the V2 and V3 rules described above to each case, and print one PASS or FAIL line. A
# command in the optional last list must be denied by V3 only: V2 regexes can't express the
# deny (they accept it), so those cases don't assert anything about V2.
check_shell_rules() {
  local spec="$1" allow="$2" deny="$3" label="$4" v3deny="${5:-[]}" allow_count deny_count rule_failures
  allow_count="$(jq -n --argjson c "$allow" '$c | length')"
  deny_count="$(jq -n --argjson c "$deny" --argjson d "$v3deny" '($c | length) + ($d | length)')"
  rule_failures="$(jq -r --argjson allow "$allow" --argjson deny "$deny" --argjson v3deny "$v3deny" '
    def glob2re: gsub("(?<c>[][\\\\.()+?|^${}])"; "\\\(.c)") | gsub("\\*"; "[\\s\\S]*") | "\\A" + . + "\\z";
    . as $spec
    | def rules($effect): [$spec.permissions.rules[] | select(.capability == "shell" and .effect == $effect)];
    def hits($c; $globs): [($globs // [])[] | glob2re | select(. as $g | $c | test($g))] | length > 0;
    def v2($c): [$spec.toolsSettings.shell.allowedCommands[] | select(. as $r | $c | test("\\A(" + $r + ")\\z"))] | length > 0;
    def v3($c): ([rules("allow")[] | select(hits($c; .match) and (hits($c; .exclude) | not))] | length > 0)
      and ([rules("deny")[] | select(hits($c; .match) and (hits($c; .exclude) | not))] | length == 0);
    ($allow[] | select(v2(.) | not) | "V2 should allow: \(.)"),
    ($allow[] | select(v3(.) | not) | "V3 should allow: \(.)"),
    ($deny[] | select(v2(.)) | "V2 should deny: \(.)"),
    ($deny[] | select(v3(.)) | "V3 should deny: \(.)"),
    ($v3deny[] | select(v3(.)) | "V3 should deny: \(.)")
  ' "$spec" 2>&1)"
  if [ -z "$rule_failures" ]; then
    pass "$label (V2 and V3): $allow_count allowed and $deny_count denied commands checked"
  else
    fail "$label (V2 and V3)" "$rule_failures"
  fi
}

check_shell_rules "$PUBLISHER" "$ALLOW_CASES" "$DENY_CASES" "publisher allows only the exact gh pr create and gh pr edit forms"

# check_named_mcp <spec> <label>: the agent names each GitHub and Atlassian tool it may use in V3.
# No allow match covers a whole GitHub or Atlassian server (or every server), because that would
# allow their write tools. Each of the two servers has one deny on `<server>/*` whose `exclude`
# list is exactly the named tools in the allow rule, so every other tool is denied. Every named
# GitHub tool is a read tool (a get_, list_, or search_ tool, `pull_request_read`, or `issue_read`).
# The GitHub and Atlassian rules apply to each of the two servers that the agent lists in mcpServers
# (the support triage agent has no GitHub server). The same rules cover the Grafana and Sumo servers when the agent names one of their tools: each
# named Grafana tool is a get_, list_, search_, or query_ tool or `alerting_rules_read` (the alert rule read tool), each named Sumo tool is a sumo_ tool,
# and each of those servers has one `<server>/*` deny whose `exclude` is exactly its named tools.
check_named_mcp() {
  local spec="$1" label="$2" mcp_rules
  mcp_rules="$(jq -r '
    ([.permissions.rules[]? | select(.capability == "mcp" and .effect == "allow") | .match[]?]) as $allow
    | ((.mcpServers // {}) | keys) as $mcp_servers
    | (["grafana", "sumo-mcp-readonly"] | map(. as $s | select($allow | any(startswith($s + "/") and . != $s + "/*")))) as $named_servers
    | ($allow[] | select(. == "*" or . == "github/*" or . == "atlassian/*") | "V3 mcp allow match \"\(.)\" allows a whole server instead of named tools"),
      ($named_servers[] as $s | $allow[] | select(. == $s + "/*") | "V3 mcp allow match \"\(.)\" allows a whole server next to named \($s) tools"),
      ($allow[] | select(startswith("github/")) | select(test("^github/(get_|list_|search_|pull_request_read$|issue_read$)") | not) | "V3 mcp allow match \"\(.)\" is not a GitHub read tool"),
      ($allow[] | select(startswith("grafana/") and . != "grafana/*") | select(test("^grafana/(get_|list_|search_|query_|alerting_rules_read$)") | not) | "V3 mcp allow match \"\(.)\" is not a Grafana read tool"),
      ($allow[] | select(startswith("sumo-mcp-readonly/") and . != "sumo-mcp-readonly/*") | select(test("^sumo-mcp-readonly/sumo_") | not) | "V3 mcp allow match \"\(.)\" is not a Sumo tool"),
      (((["github", "atlassian"] | map(. as $s | select($mcp_servers | index($s)))) + $named_servers)[] as $s
        | ([.permissions.rules[]? | select(.capability == "mcp" and .effect == "deny" and .match == [$s + "/*"])]) as $denies
        | if ($denies | length) != 1 then "expected one V3 mcp deny with match [\"\($s)/*\"], found \($denies | length)"
          else
            ([$allow[] | select(startswith($s + "/"))] | sort) as $named
            | (($denies[0].exclude // []) | sort) as $excl
            | (if $named == [] then "no V3 mcp allow match names a \($s) tool" else empty end),
              ($named[] | select(. as $n | $excl | index($n) | not) | "V3 mcp allow match \"\(.)\" is not in the \($s)/* deny exclude list"),
              ($excl[] | select(. as $e | $named | index($e) | not) | "\($s)/* deny exclude entry \"\(.)\" is not a V3 mcp allow match")
          end)
  ' "$spec" 2>&1)"
  if [ -z "$mcp_rules" ]; then
    pass "$label V3 mcp rules name each GitHub, Atlassian, and named Grafana and Sumo tool and deny the rest of each server"
  else
    fail "$label V3 mcp rules name each GitHub, Atlassian, and named Grafana and Sumo tool and deny the rest of each server" "$mcp_rules"
  fi
}

# (g) The flaky triage agent runs only the flaky-tests script, with a restricted argument charset.
# The same V2 and V3 evaluation as (f) applies.
FLAKY=agents/blue-kc-flaky-triage.json
FLAKY_SCRIPT="uv run --no-config --script ~/.agents/skills/flaky-tests/scripts/flaky_tests.py"
FLAKY_ALLOW_CASES="$(jq -n --arg s "$FLAKY_SCRIPT" '[
  $s,
  ($s + " --owner o --days 14 --top 10 --format json"),
  ($s + " --check-auth --owner o"),
  ($s + " --owner o --repos a,b-c.d --max-commits 50 --min-always-fail 3 --format markdown")
]')"
FLAKY_DENY_CASES="$(jq -n --arg s "$FLAKY_SCRIPT" '[
  "/usr/bin/python3 -I ~/.agents/skills/flaky-tests/scripts/flaky_tests.py --owner o",
  "python3 -I ~/.agents/skills/flaky-tests/scripts/flaky_tests.py --owner o",
  "uv run --script ~/.agents/skills/flaky-tests/scripts/flaky_tests.py --owner o",
  "uv run --no-config --script /tmp/x.py",
  "uv run --no-config --with x --script ~/.agents/skills/flaky-tests/scripts/flaky_tests.py --owner o",
  "uv run --no-config python -c x",
  "uv run --no-config -m http.server",
  "uv run --no-config --script ~/.agents/skills/flaky-tests/scripts/other.py --owner o",
  "uv run --no-config --script ~/.agents/skills/flaky-tests/scripts/flaky_tests.py.bak --owner o",
  "uvx x",
  "uv tool run x",
  "uv run --no-config --python /tmp/p --script ~/.agents/skills/flaky-tests/scripts/flaky_tests.py --owner o",
  "uv run --no-config --directory /tmp --script ~/.agents/skills/flaky-tests/scripts/flaky_tests.py --owner o",
  "uv run --no-config --env-file x --script ~/.agents/skills/flaky-tests/scripts/flaky_tests.py --owner o",
  "uv --directory /tmp run --no-config --script ~/.agents/skills/flaky-tests/scripts/flaky_tests.py --owner o",
  "UV_PYTHON=/tmp/p uv run --no-config --script ~/.agents/skills/flaky-tests/scripts/flaky_tests.py --owner o",
  ($s + " --owner o; ls"),
  ($s + " --owner o; id"),
  ($s + " --owner o | cat"),
  ($s + " --owner $(id)"),
  ($s + " --owner `id`"),
  ($s + " --owner o > /tmp/x"),
  ($s + " --owner o < /tmp/x"),
  ($s + " --owner o & ls"),
  ($s + " --owner =(id)"),
  ($s + " --owner =id"),
  ($s + " --owner=o"),
  ($s + " --owner o=x"),
  ($s + " --owner *(e:id:)"),
  ($s + " --owner o)"),
  ($s + " --owner {a,b}"),
  ($s + " --owner o\nid"),
  ($s + " --owner o\rid"),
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
  | $cases[] | . as $c | select([$rules[] | select(. as $r | $c | test("\\A(" + $r + ")\\z"))] | length > 0)
  | "V2 should deny: \(.)"
' "$FLAKY" 2>&1)"
if [ -z "$v2_leaks" ]; then
  pass "flaky triage agent V2 regex denies unknown flags and extra words"
else
  fail "flaky triage agent V2 regex denies unknown flags and extra words" "$v2_leaks"
fi

# (g2) The test agent runs webpacker, shakapacker, rails, and a few Python commands (pytest,
# `python -m unittest`, uv, pyenv, poetry), and nothing near them. It runs no linter or static
# check (rubocop, brakeman, sam validate): blue-kc-dev owns those, so they are denied.
# It never runs an absolute interpreter path such as /usr/bin/python3, so a project's version
# manager picks the Python. The pip rule is a V2 regex that accepts only `pip install -r <file
# name>`. V3 can only say `pip install -r *`, plus a deny on `pip install -r * *` for extra
# words, so V2 is the real gate for that command.
TEST_AGENT="agents/blue-kc-test.json"
check_shell_rules "$TEST_AGENT" '[
  "./bin/webpacker",
  "./bin/webpacker compile",
  "./bin/shakapacker",
  "./bin/shakapacker compile",
  "bundle exec rails",
  "bundle exec rails db:schema:load",
  "RAILS_ENV=test bundle exec rake",
  "RAILS_ENV=test bundle exec rake db:migrate",
  "RAILS_ENV=test bundle exec rails",
  "RAILS_ENV=test bundle exec rails db:schema:load",
  "RAILS_ENV=test bundle exec rspec",
  "RAILS_ENV=test bundle exec rspec spec/models",
  "RAILS_ENV=test bundle exec parallel_rspec",
  "RAILS_ENV=test bundle exec parallel_rspec -n 4 spec",
  "poetry install",
  "poetry install --no-root",
  "poetry run pytest",
  "poetry run pytest tests -q",
  "poetry run coverage",
  "poetry run coverage html --fail-under 97",
  "poetry run coverage report",
  "python3 -m pytest",
  "python3 -m pytest tests -q",
  "python -m pytest",
  "python -m pytest tests -q",
  "pip install -r requirements.txt",
  "pip install -r requirements/test.txt",
  "python -m unittest",
  "python3 -m unittest discover -s tests -p \u0027test_*.py\u0027",
  "python3 -m unittest tests.test_x",
  "uv run pytest",
  "uv sync",
  "pyenv exec python -m unittest"
]' '[
  "./bin/webpacker; rm x",
  "./bin/webpackerx",
  "./bin/shakapackerx",
  "bin/webpacker",
  "bin/shakapacker",
  "x/bin/webpacker",
  "x/bin/shakapacker",
  "bundle exec railsx",
  "RAILS_ENV=production bundle exec rake db:migrate",
  "RAILS_ENV=development bundle exec rails c",
  "RAILS_ENV=staging bundle exec rspec",
  "RAILS_ENV=testx bundle exec rake",
  "RAILS_ENV=test bundle exec yarn",
  "RAILS_ENV=test bundle exec rubocop",
  "RAILS_ENV=test bundle install",
  "RAILS_ENV=test bundle exec rake;rm x",
  "RAILS_ENV=test bundle exec railsx",
  "RAILS_ENV=test rake db:migrate",
  "PARALLEL_TEST_PROCESSORS=4 bundle exec parallel_rspec spec",
  "RAILS_ENV=test RAILS_ENV=production bundle exec rake",
  "RAILS_ENV=test PARALLEL_TEST_PROCESSORS=4 bundle exec parallel_rspec spec",
  "sam deploy",
  "bundle exec rubocop",
  "bundle exec brakeman",
  "bundle exec brakeman -w2",
  "sam validate",
  "sam validate --lint",
  "poetry runx pytest",
  "poetry installx",
  "poetry run python x.py",
  "poetry run coveragex",
  "poetry run coverage; id",
  "poetry run mypy .",
  "python3 -m pytestx",
  "python -m pip install x",
  "pip install requests",
  "pip install",
  "pip install -r",
  "pip install -rx a",
  "pip install -r a b",
  "pip install -r a; rm x",
  "python -m unittestx",
  "python3 -m unittestx",
  "python3 -munittest",
  "uv runx pytest",
  "uv syncx",
  "pyenv execx python",
  "x/uv run",
  "/usr/bin/python3 -m unittest discover -s tests",
  "/usr/bin/python3 -c \u0027print(1)\u0027",
  "python3 -c \u0027print(1)\u0027",
  "python3 -m http.server",
  "make test",
  "yamllint .",
  "kubectl get pods"
]' "test agent runs webpacker, shakapacker, rails, Python test commands (python and python3 -m unittest, uv, pyenv), and denies linters (rubocop, brakeman, sam validate) and absolute interpreter paths"

# (g3) The test agent's RAILS_ENV=test prefix is listed in front of exactly four commands (rake,
# rails, rspec, parallel_rspec) in the V2 list, the V3 allow rule, and the V3 catch-all deny's
# `exclude` list, and no other RAILS_ENV value or env prefix is listed anywhere, except `CI=true`
# before `mise exec -- bats`, which g3b checks.
rails_env_missing="$(jq -r '
  ["rake", "rails", "rspec", "parallel_rspec"] as $cmds
  | ([.permissions.rules[] | select(.capability == "shell" and .effect == "allow") | .match[]?]) as $allow
  | ([.permissions.rules[] | select(.capability == "shell" and .effect == "deny" and .match == ["*"]) | .exclude[]?]) as $exclude
  | .toolsSettings.shell.allowedCommands as $v2
  | $cmds[] | "RAILS_ENV=test bundle exec \(.)" as $c
  | (if $v2 | index($c + "( .*)?") then empty else "V2 allowedCommands lacks \($c)" end),
    (if $allow | index($c) then empty else "V3 allow lacks \($c)" end),
    (if $allow | index($c + " *") then empty else "V3 allow lacks \($c) *" end),
    (if $exclude | index($c) then empty else "V3 catch-all exclude lacks \($c)" end),
    (if $exclude | index($c + " *") then empty else "V3 catch-all exclude lacks \($c) *" end)
' "$TEST_AGENT" 2>&1)"
rails_env_extra="$(jq -r '
  [.toolsSettings.shell.allowedCommands[]?, (.permissions.rules[]? | select(.capability == "shell") | .match[]?, .exclude[]?)]
  | .[] | select(test("^[A-Za-z_][A-Za-z0-9_]*="))
  | select((startswith("RAILS_ENV=test bundle exec ") or startswith("CI=true ")) | not)
  | "unexpected env-prefixed shell entry: \(.)"
' "$TEST_AGENT" 2>&1)"
rails_env_count="$(jq -r '[.toolsSettings.shell.allowedCommands[] | select(startswith("RAILS_ENV=test "))] | length' "$TEST_AGENT" 2>&1)"
if [ -z "$rails_env_missing" ] && [ -z "$rails_env_extra" ] && [ "$rails_env_count" = "4" ]; then
  pass "test agent lists RAILS_ENV=test only before bundle exec rake, rails, rspec, and parallel_rspec"
else
  fail "test agent lists RAILS_ENV=test only before bundle exec rake, rails, rspec, and parallel_rspec" "$rails_env_missing"$'\n'"$rails_env_extra"$'\n'"V2 RAILS_ENV=test entries: $rails_env_count"
fi

# (g3b) The test agent's `CI=true` prefix is listed only before `mise exec -- bats` with `tests/`
# arguments: exactly one V2 regex, one V3 allow match, and one V3 catch-all `exclude` entry, and
# no other entry in those three lists names an env prefix. V3 deny rules may name it only as
# `CI=true mise exec -- bats*...` matches, and no deny rule other than the catch-all may hold a
# `CI=true` entry in its `exclude` list (that would loosen the deny). So a broad
# `CI=true mise exec -- bats( .*)?` or a `CI=true mise exec -- batsx` entry fails here.
ci_env_problems="$(jq -r '
  "CI=true mise exec -- bats (tests/|tests/[A-Za-z0-9_-]+\\.bats( tests/[A-Za-z0-9_-]+\\.bats)*)" as $v2re
  | "CI=true mise exec -- bats tests/*" as $glob
  | .toolsSettings.shell.allowedCommands as $v2
  | ([.permissions.rules[]? | select(.capability == "shell" and .effect == "allow") | .match[]?]) as $allow
  | ([.permissions.rules[]? | select(.capability == "shell" and .effect == "deny" and .match == ["*"]) | .exclude[]?]) as $exclude
  | ([.permissions.rules[]? | select(.capability == "shell" and .effect == "deny" and .match != ["*"]) | .match[]?]) as $deny
  | ([.permissions.rules[]? | select(.capability == "shell" and .effect == "deny" and .match != ["*"]) | .exclude[]?]) as $denyExclude
  | (if ([$v2[] | select(. == $v2re)] | length) == 1 then empty else "V2 allowedCommands must hold the CI=true bats regex exactly once" end),
    (if ([$allow[] | select(. == $glob)] | length) == 1 then empty else "V3 allow must hold \($glob) exactly once" end),
    (if ([$exclude[] | select(. == $glob)] | length) == 1 then empty else "V3 catch-all exclude must hold \($glob) exactly once" end),
    (($v2[], $allow[], $exclude[]) | select(startswith("CI=true ")) | select(. != $v2re and . != $glob) | "unexpected CI=true entry: \(.)"),
    ($deny[] | select(startswith("CI=true ")) | select(startswith("CI=true mise exec -- bats*") | not) | "unexpected CI=true V3 deny entry: \(.)"),
    ($denyExclude[] | select(startswith("CI=true ")) | "unexpected CI=true entry in a V3 deny exclude list: \(.)")
' "$TEST_AGENT" 2>&1)"
if [ -z "$ci_env_problems" ]; then
  pass "test agent lists CI=true only before mise exec -- bats with tests/ arguments"
else
  fail "test agent lists CI=true only before mise exec -- bats with tests/ arguments" "$ci_env_problems"
fi

# V3 denies extra words after `pip install -r <file>` but can't limit a chain written without a
# space (`a&&rm x`), a substitution, or the characters in the file name, so the V2 regex also
# denies each of these on its own.
v2_pip_leaks="$(jq -r '
  ["pip install -r a b", "pip install -r a; rm x", "pip install -r a && rm x", "pip install -r a&&rm x", "pip install -r $(id)"] as $cases
  | (.toolsSettings.shell.allowedCommands) as $rules
  | $cases[] | . as $c | select([$rules[] | select(. as $r | $c | test("\\A(" + $r + ")\\z"))] | length > 0)
  | "V2 should deny: \(.)"
' "$TEST_AGENT" 2>&1)"
if [ -z "$v2_pip_leaks" ]; then
  pass "test agent V2 regex limits pip install -r to one file name"
else
  fail "test agent V2 regex limits pip install -r to one file name" "$v2_pip_leaks"
fi

# (g4) The test agent calls repo tools directly (mise shims are first on the PATH and pick the
# versions by directory), so it has no `mise exec --` entry except the two wrapper scripts that
# aren't shims, `./mvnw` and `./gradlew`, and `mvn`, plain or with `java@<N> maven@<M>` selectors. Any other `mise exec` command is denied by default,
# and so is any command that changes mise config (`mise use`, `set`, `settings`, `up`,
# `plugins`, `self-update`, `unuse`, `config set`), also through `mise exec -- mise use -g ...`
# or a chained command. V2 regexes can't deny a command that contains `mise use` after an
# allowed prefix, or a chain after `mise install` or `mise run`, so those cases (the last list)
# are checked against V3 only.
check_shell_rules "$TEST_AGENT" '[
  "mise exec -- ./mvnw",
  "mise exec -- ./mvnw -B verify",
  "mise exec -- ./gradlew",
  "mise exec -- ./gradlew test",
  "mise exec -- mvn",
  "mise exec -- mvn test",
  "mise exec -- mvn -B clean verify -pl api -am",
  "mise exec java@17 maven@3.9 -- mvn test",
  "mise exec java@21 maven@3.9.14 -- mvn -B verify",
  "mise exec java@25 maven@3 -- mvn",
  "mise exec java@corretto-21 maven@3.9.14 -- mvn test",
  "mvn test",
  "bundle install",
  "bundle install --jobs 4",
  "bundle exec rspec spec/a_spec.rb",
  "bundle exec rake db:migrate",
  "bundle exec yarn",
  "bundle exec yarn install --immutable",
  "yarn test",
  "npm test",
  "npm ci",
  "npm run build",
  "npx jest",
  "pip install -r requirements.txt",
  "pip install -r requirements/test.txt",
  "poetry run pytest",
  "poetry run coverage html --fail-under 97",
  "python3 -m pytest",
  "python3 -m unittest discover -s tests -p \u0027test_*.py\u0027",
  "tofu validate",
  "tofu test",
  "tofu init -backend=false",
  "mise install",
  "mise install node",
  "mise run",
  "mise run test",
  "mise ls",
  "mise ls --current",
  "mise trust",
  "mise which java",
  "mise --version"
]' '[
  "mise use -g node@20",
  "mise use node@20",
  "mise settings set experimental true",
  "mise set FOO=bar",
  "mise up",
  "mise self-update",
  "mise unuse node",
  "mise config set tools.node 20",
  "mise plugins install x",
  "mise trust /tmp/x",
  "mise exec -- mise use -g node@20",
  "mise exec -- bundle exec rspec",
  "mise exec -- bundle exec rspec spec/a_spec.rb",
  "mise exec -- yarn test",
  "mise exec -- python3 -m unittest discover -s tests",
  "mise exec -- poetry run pytest",
  "mise exec -- tofu validate",
  "mise exec -- ./bin/webpacker",
  "mise exec",
  "mise exec --",
  "which",
  "which mvn",
  "mise exec -- rm -rf x",
  "mise exec -- bash -c x",
  "mise exec -- ./mvnw test; mise use -g node",
  "mise exec -- ./mvnw test && rm x",
  "mise exec -- ./mvnw $(id)",
  "mise exec -- ./mvnw test > /tmp/x",
  "mise exec -- ./mvnw test\nmise use -g node",
  "mise exec -- /usr/bin/python3 -m unittest",
  "mise exec -- ./mvnwx",
  "mise exec -- mvnx",
  "mise exec -- mvn test; id",
  "mise exec -- mvn test && rm x",
  "mise exec -- mvn test | sh",
  "mise exec -- mvn $(id)",
  "mise exec -- mvn -Dx=$HOME",
  "mise exec java@21 maven@3.9 -- mvn -Dx=$HOME",
  "mise exec -- mvn test > /tmp/x",
  "mise exec -- mvn test\nid",
  "mise exec java@21 maven@3.9 -- mvn test; id",
  "mise exec java@21 maven@3.9 -- mvn test && rm x",
  "mise exec java@21 maven@3.9 -- mvn $(id)",
  "mise exec java@21 maven@3.9 -- mvn test > /tmp/x",
  "mise exec java@21 maven@3.9 -- mvn test\nid",
  "mise exec java@21 maven@3.9 -- mvn test`id`",
  "mise exec java@21 maven@3.9 -- bash -c x",
  "mise exec java@21 maven@3.9 -- ./mvnw test",
  "mise exec java@21 maven@3.9 -- mvnx",
  "mise exec java@21 -- mvn test",
  "mise exec maven@3.9 -- mvn test",
  "mise exec maven@3.9 java@21 -- mvn test",
  "mise exec java@21 maven@3.9 mvn test",
  "mise exec java@21 node@20 -- mvn test",
  "mise exec node@20 -- mvn test",
  "JAVA_HOME=/x mvn test",
  "env JAVA_HOME=/x mvn test",
  "JAVA_HOME=/x mise exec -- mvn test",
  "mise exec -- mvn test (x)",
  "mise exec -- mvn test`id`",
  "mise exec -- mvn test < f",
  "mise exec java@21 maven@3.9 -- mvn test | sh",
  "mise exec java@21 maven@3.9 -- mvn test < f",
  "mise exec java@21 maven@3.9 -- mvn test (x)",
  "mise exec java@21 maven@3.9 -- bash -- mvn test",
  "mise exec java@21 -- sh -c \u0027id\u0027 maven@3 -- mvn",
  "mise exec java@21 ubi:o/r maven@3 -- mvn",
  "mise exec -- mvn test\n",
  "mise exec -- mvn(test)",
  "mise exec java@21 maven@3.9 -- mvn  test;id",
  "mise exec java@21 foo maven@3.9 -- mvn test",
  "mise exec java@21 maven@3.9 foo -- mvn test",
  "mise exec java@21  maven@3.9 -- mvn test",
  "mise exec java@21 maven@3.9 --  mvn test",
  "mise exec java@21\tbash maven@3 -- mvn test",
  "mise exec java@21 maven@3\tbash -- mvn test",
  "mise exec java@21 maven@3.9 -- mvn\ttest",
  "mise exec node@20 -- ./mvnw test",
  "mise ls; mise use -g node",
  "mise which java | sh",
  "mise exec -- bundle install; id",
  "mise exec -- bundle install $(id)",
  "mise exec -- bundle installx",
  "mise exec -- bundle exec yarnx",
  "mise exec -- bundle exec yarn; id",
  "mise exec -- bundle exec rubocop",
  "mise exec -- pip install -r a b",
  "mise exec -- pip install -r a; rm x",
  "mise exec -- pip install -r a && rm x",
  "mise exec -- pip install -r",
  "mise exec -- pip install requests",
  "mise exec -- poetry run coveragex",
  "mise exec -- poetry run coverage; id",
  "mise exec -- poetry run mypy .",
  "mise exec -- tests/agents.sh",
  "mise exec -- agents/build.sh --check"
]' "test agent calls repo tools directly, allows mise exec only for ./mvnw, ./gradlew, mvn (with an optional java and maven selector) and read-only mise commands, and denies other mise exec commands and mise commands that change config" '[
  "mise install node; mise use -g node",
  "mise install x; mise use -g node",
  "mise install x && rm x",
  "mise install x | sh",
  "mise install $(id)",
  "mise install x > /tmp/x",
  "mise run test; mise use -g node",
  "mise run test; rm x",
  "mise run test && rm x",
  "mise run test | sh",
  "mise run test\nmise use -g node",
  "mise exec -- mvn test\t-q",
  "mise exec java@21 maven@3.9 -- mvn test\t-q",
  "mise exec -- uv run mise use -g node@20",
  "mise exec -- npx foo mise use -g node",
  "mise exec -- uv run mise settings set experimental true",
  "mise exec -- uv run mise self-update",
  "mise exec -- uv run mise unuse node",
  "mise exec -- uv run mise config set tools.node 20",
  "bundle exec rspec spec; mise use -g node",
  "yarn test; mise up",
  "uv run pytest mise plugins install x"
]'

# (g5) The test agent runs `bats` only on `tests/<name>.bats` files (one or more) or on the
# `tests/` directory, called directly through the mise shim, or as `mise exec -- bats ...`, or as
# `CI=true mise exec -- bats ...` (the form a repo's CI may run). It has no option (`-f`,
# `-r`, and `--help` are denied), no absolute or `..` path, no other env prefix (`CI=true bats ...`
# is denied, and g3 allows no env prefix except RAILS_ENV=test and CI=true before `mise exec -- bats`),
# no other `mise exec` command, and no shell metacharacter. V3 can only say
# `bats tests/*`, so V3 denies the metacharacters, `..`, ` /`, ` ~`, and ` -` after `bats`. It
# can't limit a path to `tests/<name>.bats`, so the V2 regex is the gate for that and the last
# list is checked against V2 only.
# The last cases of the deny list each start with `tests/`, so the V3 allow glob matches them and
# only one V3 deny entry refuses each. Without them a deny entry could be deleted with no test failing.
check_shell_rules "$TEST_AGENT" '[
  "bats tests/a.bats",
  "bats tests/b-c.bats tests/one.bats",
  "bats tests/one.bats",
  "bats tests/a_b-C1.bats",
  "bats tests/",
  "mise exec -- bats tests/a.bats",
  "mise exec -- bats tests/a.bats tests/b-c.bats",
  "mise exec -- bats tests/",
  "CI=true mise exec -- bats tests/a.bats",
  "CI=true mise exec -- bats tests/a.bats tests/b-c.bats",
  "CI=true mise exec -- bats tests/"
]' '[
  "bats",
  "bats tests",
  "bats /etc/passwd",
  "bats ../x.bats",
  "bats tests/../../x.bats",
  "bats tests/a.bats ../x.bats",
  "bats ~/x.bats",
  "bats tests/a.bats ~/x.bats",
  "bats tests/a.bats /etc/passwd",
  "bats tests/a.bats; rm -rf /",
  "bats tests/a.bats && id",
  "bats tests/a.bats & id",
  "bats tests/a.bats | sh",
  "bats tests/a.bats > /tmp/x",
  "bats tests/a.bats < /tmp/x",
  "bats tests/a.bats\nid",
  "bats tests/$(id).bats",
  "bats tests/$HOME.bats",
  "bats tests/`id`.bats",
  "bats tests/a.bats =(id)",
  "bats tests/a.bats =somescript",
  "bats --help",
  "bats -f x tests/a.bats",
  "bats -r tests/",
  "bats tests/a.bats --tap",
  "CI=true bats tests/a.bats",
  "CI=true bats tests/",
  "RAILS_ENV=test bats tests/a.bats",
  "batsx tests/a.bats",
  "x/bats tests/a.bats",
  "/usr/bin/bats tests/a.bats",
  "mise exec -- bash -c \u0027echo x\u0027",
  "mise exec -- bats tests/x.bats; rm -rf /",
  "mise exec -- bats $(id)",
  "mise exec -- bats ../x.bats",
  "mise exec -- bats /etc/passwd",
  "mise exec -- bats -f x tests/a.bats",
  "mise exec -- bats",
  "mise exec -- bash tests/a.bats",
  "CI=true mise exec -- bash tests/a.bats",
  "mise exec -- mise use -g node",
  "CI=true mise exec -- bats ../x.bats",
  "CI=true mise exec -- bats tests/x.bats; rm -rf /",
  "CI=true mise exec -- bats $(id)",
  "CI=true mise exec -- bats /etc/passwd",
  "CI=true mise exec -- bash -c \u0027echo x\u0027",
  "CI=true mise exec -- ./mvnw test",
  "CI=false mise exec -- bats tests/x.bats",
  "FOO=1 mise exec -- bats tests/x.bats",
  "CI=true FOO=1 mise exec -- bats tests/x.bats",
  "RAILS_ENV=test mise exec -- bats tests/x.bats",
  "CI=true CI=true mise exec -- bats tests/x.bats",
  "mise exec -- bats tests/a.bats /etc/passwd",
  "mise exec -- bats tests/a.bats ~/x.bats",
  "mise exec -- bats tests/a.bats --tap",
  "mise exec -- bats tests/a.bats =somescript",
  "mise exec -- bats tests/a.bats | cat",
  "mise exec -- bats tests/a.bats & id",
  "mise exec -- bats tests/a.bats > out",
  "mise exec -- bats tests/a.bats < in",
  "mise exec -- bats tests/$HOME.bats",
  "mise exec -- bats tests/`id`.bats",
  "mise exec -- bats tests/a.bats\nid",
  "mise exec -- bats tests/a(b).bats",
  "mise exec -- bats tests/../x.bats",
  "mise exec -- bats tests/a.bats;id",
  "CI=true mise exec -- bats tests/a.bats /etc/passwd",
  "CI=true mise exec -- bats tests/a.bats ~/x.bats",
  "CI=true mise exec -- bats tests/a.bats --tap",
  "CI=true mise exec -- bats tests/a.bats =somescript",
  "CI=true mise exec -- bats tests/a.bats | cat",
  "CI=true mise exec -- bats tests/a.bats & id",
  "CI=true mise exec -- bats tests/a.bats > out",
  "CI=true mise exec -- bats tests/a.bats < in",
  "CI=true mise exec -- bats tests/$HOME.bats",
  "CI=true mise exec -- bats tests/`id`.bats",
  "CI=true mise exec -- bats tests/a.bats\nid",
  "CI=true mise exec -- bats tests/a(b).bats",
  "CI=true mise exec -- bats tests/../x.bats",
  "CI=true mise exec -- bats tests/a.bats;id"
]' "test agent runs bats only on tests/<name>.bats files or the tests/ directory, with no option, no other env prefix, absolute path, or metacharacter"

# The V2 regex alone limits each bats argument to tests/<name>.bats (V3 allows `bats tests/*`),
# so each of these must be denied by V2.
v2_bats_leaks="$(jq -r '
  ["bats tests/a.bats other/x.bats", "bats tests/a.bats extra.txt", "bats tests/a.txt", "bats tests/.bats", "bats tests/sub/a.bats",
   "bats tests/a.bats tests/", "bats tests/ tests/a.bats", "bats tests/a b.bats", "bats tests/a*.bats", "bats tests/a?.bats",
   "bats tests/{a,b}.bats", "bats tests/a.bats\u0027", "bats tests/\u0027a\u0027.bats", "bats tests/a.bats\\\\", "bats tests/a.bats\ttests/b.bats",
   "bats  tests/a.bats", "bats tests/a.bats ", "bats tests/a.bats\n",
   "mise exec -- bats tests/a.bats other/x.bats", "mise exec -- bats tests/a.txt", "mise exec -- bats tests/sub/a.bats",
   "mise exec -- bats tests/a.bats tests/", "mise exec -- bats  tests/a.bats", "mise exec -- bats tests/a.bats\n",
   "CI=true mise exec -- bats tests/a.bats other/x.bats", "CI=true mise exec -- bats tests/a.txt", "CI=true mise exec -- bats tests/sub/a.bats",
   "CI=true mise exec -- bats tests/a.bats tests/", "CI=true mise exec -- bats tests/a.bats\n"] as $cases
  | (.toolsSettings.shell.allowedCommands) as $rules
  | $cases[] | . as $c | select([$rules[] | select(. as $r | $c | test("\\A(" + $r + ")\\z"))] | length > 0)
  | "V2 should deny: \(.)"
' "$TEST_AGENT" 2>&1)"
if [ -z "$v2_bats_leaks" ]; then
  pass "test agent V2 regex limits each bats argument to tests/<name>.bats"
else
  fail "test agent V2 regex limits each bats argument to tests/<name>.bats" "$v2_bats_leaks"
fi

# V3 can only say `mise exec java@* maven@* -- mvn *`. Its denies refuse a word between the
# selectors, a word between the Maven selector and `-- mvn`, and a tab (checked in g4 with the
# V2 and V3 evaluation). They can't check the digits, so the V2 regex limits the Java and Maven
# selectors: `java@<N>` or `java@corretto-<N>` with a whole number, `maven@<N>` with one to
# three numeric parts. Each of these must be denied by V2.
v2_mvn_leaks="$(jq -r '
  ["mise exec java@latest maven@3.9 -- mvn test", "mise exec java@21 maven@latest -- mvn test", "mise exec java@21 maven@3.9.14.1 -- mvn test",
   "mise exec java@../x maven@3.9 -- mvn test", "mise exec java@21.0.5 maven@3.9 -- mvn test", "mise exec java@temurin-21 maven@3.9 -- mvn test",
   "mise exec java@ maven@3.9 -- mvn test", "mise exec java@21 maven@ -- mvn test", "mise exec java@21 maven@3. -- mvn test"] as $cases
  | (.toolsSettings.shell.allowedCommands) as $rules
  | $cases[] | . as $c | select([$rules[] | select(. as $r | $c | test("\\A(" + $r + ")\\z"))] | length > 0)
  | "V2 should deny: \(.)"
' "$TEST_AGENT" 2>&1)"
if [ -z "$v2_mvn_leaks" ]; then
  pass "test agent V2 regex limits mise exec mvn to the java and maven selectors"
else
  fail "test agent V2 regex limits mise exec mvn to the java and maven selectors" "$v2_mvn_leaks"
fi

# (h) A read-only triage agent can read only its skill folder. An fs_read allow rule and
# `read.allowedPaths` only skip the approval prompt, and a path that no rule matches is read once
# approval is automatic. So a V3 hard deny covers every other path (deny beats allow, and an
# `exclude` glob lifts it for the skill folder), and V2 `read.deniedPaths` names the secret-holding
# locations. This check models the rules only: whether KiroCrew enforces them is unverified. fs
# globs: `*` stays inside one path component, `**` crosses them. Paths are tested as written
# (`~/...`, absolute, or relative), the same spellings the rules use. The skill folder's exclude
# would lift the hard deny for `~/.agents/skills/<skill>/../../../.zshenv`, so a second deny
# rule with no exclude matches any path with a `..` component.
# The secret-holding locations, shared by check_skill_reads and the release review read checks so
# the two can't drift: SECRET_PATHS is the V2 `read.deniedPaths` form, and SECRET_SAMPLE_PATHS holds one
# sample file in each location for the V3 fs_read checks. The specs take the V2 list from
# agents/src/fragments/secret-paths.json, and this list is kept separately so a path removed from
# the fragment fails the checks. It covers shell startup and history files, cloud, registry,
# package, and database credential files, the macOS keychain, cookie, and app data folders,
# ~/Downloads, and the .env, config/master.key, and config/credentials files in any folder.
SECRET_PATHS='[
  "~/.zshenv", "~/.zshrc", "~/.aws", "~/.ssh", "~/.gnupg", "~/.mcp-auth", "~/.kiro/sessions", "~/.kiro/crew", "~/.config",
  "~/.netrc", "~/.git-credentials", "~/.docker", "~/.kube", "~/.npmrc", "~/.zsh_history",
  "~/.zprofile", "~/.zlogin", "~/.bashrc", "~/.bash_profile", "~/.profile",
  "~/.zsh_sessions", "~/.bash_history", "~/.bash_sessions", "~/.psql_history", "~/.python_history", "~/.irb_history",
  "~/.node_repl_history", "~/.lesshst",
  "~/.pgpass", "~/.m2/settings.xml", "~/.m2/settings-security.xml", "~/.gradle/gradle.properties", "~/.pypirc",
  "~/.gem/credentials", "~/.bundle/config", "~/.terraform.d", "~/.terraformrc", "~/.vault-token", "~/.oci", "~/.azure",
  "~/.password-store", "~/.kiro/settings",
  "~/Library/Keychains", "~/Library/Application Support", "~/Library/Cookies",
  "~/Downloads", "**/.env", "**/.env.*", "**/config/master.key", "**/config/credentials"
]'
SECRET_SAMPLE_PATHS='[
  "~/.zshenv",
  "~/.zshrc",
  "~/.aws/config",
  "~/.ssh/id_ed25519",
  "~/.gnupg/pubring.kbx",
  "~/.mcp-auth/tokens.json",
  "~/.kiro/sessions/abc/session.json",
  "~/.kiro/crew/config.toml",
  "~/.config/gh/hosts.yml",
  "~/.netrc",
  "~/.git-credentials",
  "~/.docker/config.json",
  "~/.kube/config",
  "~/.npmrc",
  "~/.zsh_history",
  "~/.zprofile",
  "~/.zlogin",
  "~/.bashrc",
  "~/.bash_profile",
  "~/.profile",
  "~/.zsh_sessions/A1.history",
  "~/.bash_history",
  "~/.bash_sessions/A1.history",
  "~/.psql_history",
  "~/.python_history",
  "~/.irb_history",
  "~/.node_repl_history",
  "~/.lesshst",
  "~/.pgpass",
  "~/.m2/settings.xml",
  "~/.m2/settings-security.xml",
  "~/.gradle/gradle.properties",
  "~/.pypirc",
  "~/.gem/credentials",
  "~/.bundle/config",
  "~/.terraform.d/credentials.tfrc.json",
  "~/.terraformrc",
  "~/.vault-token",
  "~/.oci/config",
  "~/.azure/msal_token_cache.json",
  "~/.password-store/a.gpg",
  "~/.kiro/settings/mcp.json",
  "~/Library/Keychains/login.keychain-db",
  "~/Library/Application Support/a/data.sqlite3",
  "~/Library/Cookies/Cookies.binarycookies",
  "~/Downloads/export.csv",
  "~/ws/repos/r1/.env",
  "~/ws/repos/r1/.env.local",
  "~/ws/repos/r1/config/master.key",
  "~/ws/repos/r1/config/credentials/production.key"
]'

# check_skill_reads <spec> <skill names> <label> [<extra files>]: run the V3 and V2 read checks for one agent.
# <skill names> is a space-separated list of folders under ~/.agents/skills/ that the agent reads whole, and
# <extra files> a space-separated list of single files it may read in another skill folder. An extra that ends
# in `/**` is one subfolder of another skill, read whole. The V3 fs_read allow matches, the `exclude` of the
# V3 catch-all deny, and V2 read.allowedPaths must each be exactly that list. Every other known skill folder,
# every other file next to an extra file, and every file of a subfolder's skill outside the subfolder (its
# SKILL.md, a references file, a sibling folder) must stay unreadable.
check_skill_reads() {
  local spec="$1" skills="$2" label="$3" extras="${4:-}" skills_json extras_json allowed what
  local allow_cases deny_cases read_failures denied_failures
  skills_json="$(jq -nc --arg s "$skills" '$s | split(" ") | map(select(length > 0))')"
  extras_json="$(jq -nc --arg e "$extras" '$e | split(" ") | map(select(length > 0))')"
  allowed="$(jq -nc --argjson s "$skills_json" --argjson e "$extras_json" '[$s[] | "~/.agents/skills/\(.)/**"] + $e')"
  if [ "$(jq -n --argjson a "$allowed" '$a | length')" -eq 1 ]; then
    what="the skill folder"
  else
    what="its skill folders and files"
  fi
  allow_cases="$(jq -n --argjson s "$skills_json" --argjson e "$extras_json" '
    [$s[] | "~/.agents/skills/\(.)" as $b | ($b + "/SKILL.md"), ($b + "/references/example.md"), ($b + "/scripts/example.py")]
    + [$e[] | if endswith("/**") then rtrimstr("/**") as $d | ($d + "/example.json"), ($d + "/sub/example.md") else . end]')"
  deny_cases="$(jq -n --argjson s "$skills_json" --argjson e "$extras_json" --argjson secrets "$SECRET_SAMPLE_PATHS" '
    ["flaky-tests", "renovate-pr-triage", "blue-support-triage", "blue-priority", "sumo", "other-skill"] as $known
    | $secrets
    + [$s[] | "~/.agents/skills/\(.)" as $b
        | ($b + "/../../../.zshenv"), ($b + "/references/../../../../.zshenv"), ($b + "/.."), ($b + "-copy/SKILL.md")]
    + [$e[] | select(endswith("/**") | not) | (. + "/../../../../../.zshenv"), (. + ".bak"), (. + "/x"), sub("/[^/]*$"; "/other.md"),
        (capture("^(?<d>~/\\.agents/skills/[^/]+)/") | .d + "/SKILL.md")]
    + [$e[] | select(endswith("/**")) | rtrimstr("/**") as $d
        | ($d + "/../../../../.zshenv"), ($d + "/../SKILL.md"), ($d + "-copy/example.json"), ($d + ".bak"),
          ($d | sub("/[^/]*$"; "/SKILL.md")), ($d | sub("/[^/]*$"; "/references/example.md")),
          ($d | sub("/[^/]*$"; "/other/example.json"))]
    + [$known[] | select(. as $k | $s | index($k) | not) | "~/.agents/skills/\(.)/SKILL.md"]
    + ["../../.zshenv", "..", "~/Projects/repo/README.md", "~/ws/repos/r1/README.md", "/etc/passwd",
       "/tmp/anything", "/home/someone/.zshenv"]')"
  read_failures="$(jq -r --argjson allow "$allow_cases" --argjson deny "$deny_cases" --argjson list "$allowed" '
    def fsre: gsub("(?<c>[][\\\\.()+?|^${}])"; "\\\(.c)") | gsub("\\*\\*"; "@@GS@@") | gsub("\\*"; "[^/]*") | gsub("@@GS@@"; ".*") | "\\A" + . + "\\z";
    def hits($p; $globs): [($globs // [])[] | fsre | select(. as $g | $p | test($g))] | length > 0;
    . as $spec
    | def rules($effect): [$spec.permissions.rules[] | select(.capability == "fs_read" and .effect == $effect)];
    def fires($p): (.match == null or hits($p; .match)) and (((.exclude // []) | length == 0) or (hits($p; .exclude) | not));
    def denied($p): [rules("deny")[] | select(fires($p))] | length > 0;
    def allowed($p): [rules("allow")[] | select(fires($p))] | length > 0;
    ($allow[] | select(allowed(.) and (denied(.) | not) | not) | "V3 should allow reading: \(.)"),
    ($deny[] | select(denied(.) | not) | "V3 should deny reading: \(.)"),
    (([rules("allow")[] | .match[]?] | sort) as $v3allow
     | if $v3allow != ($list | sort) then "V3 fs_read allow matches \($v3allow) must be exactly \($list | sort)" else empty end),
    ([rules("deny")[] | select((.match // []) | index("/**") and index("~/**") and index("**"))] as $catch
     | if ($catch | length) == 0 then "no V3 fs_read deny rule matches /**, ~/** and **"
       elif ([$catch[] | select(((.exclude // []) | sort) == ($list | sort))] | length) == 0
       then "the V3 fs_read catch-all deny exclude must be exactly \($list | sort)"
       else empty end),
    (if ([rules("deny")[] | select(((.exclude // []) | length) == 0
          and ((.match // []) as $m | ["**/../**", "**/..", "../**", ".."] | all(. as $g | $m | index($g) != null)))] | length) == 0
     then "no V3 fs_read deny rule without an exclude matches the .. traversal globs" else empty end)
  ' "$spec" 2>&1)"
  if [ -z "$read_failures" ]; then
    pass "$label V3 reads only $what (hard deny elsewhere)"
  else
    fail "$label V3 reads only $what (hard deny elsewhere)" "$read_failures"
  fi

  denied_failures="$(jq -r --argjson list "$allowed" --argjson secrets "$SECRET_PATHS" '
    (.toolsSettings.read.deniedPaths // []) as $denied
    | ($secrets[] | select(. as $s | $denied | index($s) | not) | "V2 read.deniedPaths is missing \(.)"),
      (if ((.toolsSettings.read.allowedPaths // []) | sort) != ($list | sort)
       then "V2 read.allowedPaths must be only \($list | sort)" else empty end),
      (if ((.allowedTools // []) | index("read")) != null
       then "read must not be in allowedTools" else empty end)
  ' "$spec" 2>&1)"
  if [ -z "$denied_failures" ]; then
    pass "$label V2 denies the secret-holding paths and allows only $what"
  else
    fail "$label V2 denies the secret-holding paths and allows only $what" "$denied_failures"
  fi
}

check_skill_reads "$FLAKY" "flaky-tests" "flaky triage agent"

# (h2) The Renovate triage agent has no shell and no write tool, reads only its skill folder, and
# names the MCP tools it may use. Its prompt is read-only by design, so the rules below are what
# keep it so. The shell check reuses check_shell_rules with an empty allow list: every command
# must be denied in V2 (denyByDefault with no allowedCommands) and in V3 (a deny on `*` with no
# exclude and no shell allow rule).
RENOVATE=agents/blue-kc-renovate-triage.json

# check_forbidden_tools <spec> <label> [<tool the agent may list>]: the agent lists no shell, write, grep,
# glob, code, `*`, or bare @github or @atlassian tool in `tools` or `allowedTools`. The optional third
# argument names the one of them that the agent may list (the investigator lists `shell`).
check_forbidden_tools() {
  local spec="$1" label="$2" keep="${3:-}" listed name
  name="lists no shell, write, grep, glob, code, or bare @github or @atlassian tool"
  [ -z "$keep" ] || name="lists no write, grep, glob, code, or bare @github or @atlassian tool (only $keep is allowed)"
  listed="$(jq -r --arg keep "$keep" '[(.tools[]?, .allowedTools[]?) | select(. != $keep) | select(. == "shell" or . == "write" or . == "grep" or . == "glob" or . == "code" or . == "*" or . == "@builtin" or . == "@builtin/code" or . == "@github" or . == "@atlassian" or . == "@github/*" or . == "@atlassian/*")] | unique | join(", ")' "$spec" 2>&1)"
  if [ -z "$listed" ]; then
    pass "$label $name"
  else
    fail "$label $name" "tools or allowedTools lists: $listed"
  fi
}

# check_no_write <spec> <label>: empty V2 write.allowedPaths, no V3 fs_write allow, and one V3 fs_write deny
# with no match and no exclude, so it matches every path.
check_no_write() {
  if jq -e '.toolsSettings.write.allowedPaths == [] and ([.permissions.rules[]? | select(.capability == "fs_write" and .effect == "deny" and ((.match // []) | length == 0) and ((.exclude // []) | length == 0))] | length == 1) and ([.permissions.rules[]? | select(.capability == "fs_write" and .effect == "allow")] | length == 0)' "$1" >/dev/null 2>&1; then
    pass "$2 has empty V2 write.allowedPaths and one V3 fs_write deny that matches every path"
  else
    fail "$2 has empty V2 write.allowedPaths and one V3 fs_write deny that matches every path" "expected write.allowedPaths [], no fs_write allow, and one fs_write deny with no match and no exclude"
  fi
}

# check_no_shell <spec> <label> <deny cases JSON>: V2 denyByDefault with no allowedCommands, no V3 shell
# allow rule, and one V3 shell deny on `*` with no exclude. The jq check is the real guard. The
# check_shell_rules call only confirms that the shell rules deny each listed command when the allow
# list is empty.
check_no_shell() {
  local spec="$1" label="$2" deny="$3" problems
  problems="$(jq -r '
    (if (.toolsSettings.shell.denyByDefault // false) != true then "V2 shell.denyByDefault must be true" else empty end),
    (if (.toolsSettings.shell.allowedCommands // ["x"]) != [] then "V2 shell.allowedCommands must be []" else empty end),
    (if ([.permissions.rules[]? | select(.capability == "shell" and .effect == "allow")] | length) != 0 then "no V3 shell allow rule is allowed" else empty end),
    (if ([.permissions.rules[]? | select(.capability == "shell" and .effect == "deny" and .match == ["*"] and ((.exclude // []) | length) == 0)] | length) != 1 then "expected one V3 shell deny on * with no exclude" else empty end)
  ' "$spec" 2>&1)"
  if [ -z "$problems" ]; then
    pass "$label has no shell in V2 and V3"
  else
    fail "$label has no shell in V2 and V3" "$problems"
  fi
  check_shell_rules "$spec" '[]' "$deny" "$label denies every shell command"
}

check_forbidden_tools "$RENOVATE" "renovate triage agent"
RENOVATE_SHELL_DENY_CASES='[
  "git status",
  "gh pr list",
  "gh pr close 1",
  "npx --yes --package renovate -- renovate-config-validator renovate.json",
  "echo hi",
  "/usr/bin/python3 -I x"
]'
check_no_shell "$RENOVATE" "renovate triage agent" "$RENOVATE_SHELL_DENY_CASES"
check_no_write "$RENOVATE" "renovate triage agent"

check_skill_reads "$RENOVATE" "renovate-pr-triage" "renovate triage agent"

# (h3) The release review agent runs read-only git, kubectl, aws, and gh commands, reads only an
# allow list (see Reads below), and writes only its drafts and two files under /tmp/BLUE-*/.
# The V2 regexes are the real gate for the shell, and V3 is a backstop with possible gaps (its `*`
# absorbs words), so the allow and deny cases below run through both, and a second list runs through
# V2 only. Values are synthetic.
RELEASE=agents/blue-kc-release-review.json
RELEASE_ALLOW_CASES='[
  "git -C repos/r1 fetch origin",
  "git -C repos/r1 fetch origin --prune",
  "git -C /tmp/BLUE-1/infra/r fetch origin pull/12/head:refs/remotes/origin/pr/12",
  "git -C repos/r1 ls-remote --exit-code origin refs/heads/release/2611-b",
  "git -C /tmp/BLUE-1/infra/r ls-remote origin refs/tags/v1.2.3",
  "git -C repos/r1 worktree add --detach /tmp/BLUE-1/wt/r1 origin/release/2611-b",
  "git -C repos/r1 worktree list",
  "git -C repos/r1 log --oneline -n 5 origin/release/2611-a..origin/release/2611-b",
  "git -C repos/r1 log --no-merges --grep=BLUE-1 --format=%h%s origin/release/2611-b",
  "git -C repos/r1 log --format=%H -n 1",
  "git -C repos/r1 show --format=%an%ad%cI HEAD --stat",
  "git -C /tmp/BLUE-1/wt/r1 diff --name-only origin/release/2611-a...HEAD -- src",
  "git -C repos/r1 diff --stat origin/release/2611-a..origin/release/2611-b",
  "git -C repos/r1 diff --name-status v1.2.3...HEAD -- src/main README.md",
  "git -C repos/r1 diff HEAD~3 --stat",
  "git -C repos/r1 diff",
  "git -C repos/r1 log --oneline HEAD~3..HEAD -- src/.hidden/x",
  "git -C repos/r1 show v1.2.3 --stat",
  "git -C repos/r1 rev-parse HEAD~3",
  "git -C repos/r1 show HEAD:README.md",
  "git -C repos/r1 rev-parse --short origin/release/2611-b",
  "git -C repos/r1 merge-base origin/main origin/release/2611-b",
  "git -C /tmp/BLUE-1/infra/r ls-files apps/r1",
  "git -C repos/r1 branch -r",
  "git -C /tmp/BLUE-1/wt/r1 branch --show-current",
  "git clone https://github.com/o/r.git /tmp/BLUE-1/infra/r",
  "kubectl config get-contexts -o name",
  "kubectl version --client",
  "kubectl --context ctx-a get deploy,cronjob -A -o \u0027custom-columns=NS:.metadata.namespace,IMG:.spec.template.spec.containers[*].image\u0027",
  "kubectl --context ctx-a get pods -n ns-a -l app=r1 -o wide",
  "kubectl --context ctx-a get helmrelease r1 -n ns-a -o yaml",
  "kubectl --context ctx-a get deployments -n ns-a",
  "kubectl --context ctx-a get ingresses,hpa,svc -n ns-a",
  "kubectl --context ctx-a get gitrepositories,helmcharts,kustomizations -A -o name",
  "kubectl --context ctx-a get deploy,sts,pod r1 -n ns-a -l app=r1 -o json",
  "kubectl --context prof-a@ctx-b get pods --all-namespaces -l app=r1,tier=t1 -o name",
  "kubectl --context ctx-a get cm config-a -n ns-a -o yaml",
  "kubectl --context ctx-a get deploy auth-a -n ns-a -o wide",
  "kubectl --context ctx-a get events -n ns-a",
  "kubectl --context ctx-a get pods -o \u0027custom-columns=NAME:.metadata.name\u0027 -n ns-a -l app=r1",
  "aws --version",
  "aws --profile prof-a --region us-east-1 sqs list-queues --queue-name-prefix q --max-results 5 --output text",
  "aws sqs get-queue-url --queue-name-prefix q --query \u0027QueueUrl\u0027",
  "aws --profile prof-a ecr list-images --repository-name a/b --max-items 10 --no-paginate",
  "aws --region us-east-1 cloudwatch list-metrics --namespace AWS/SQS --query \u0027Metrics[].MetricName\u0027",
  "aws --profile prof-a dynamodb describe-table --table-name t --query \u0027Table.TableStatus\u0027",
  "aws dynamodb list-tables --max-items 5",
  "aws --profile prof-a redshift describe-clusters --cluster-identifier c --query \u0027Clusters[].ClusterStatus\u0027",
  "aws --region us-east-1 s3api list-objects-v2 --bucket b --prefix p/x --max-keys 10 --query \u0027Contents[].Key\u0027",
  "aws s3api head-object --bucket b --key k --output json",
  "aws --profile prof-a eks list-clusters --max-results 5 --output text",
  "aws --profile prof-a ecr describe-images --region us-east-1 --repository-name a/b --image-ids imageDigest=sha256:abc --query \u0027imageDetails[0].[imageTags,imagePushedAt]\u0027 --output text",
  "aws sqs get-queue-attributes --queue-url https://sqs.us-east-1.amazonaws.com/1/q --attribute-names ApproximateNumberOfMessages",
  "aws --profile prof-a lambda get-function-configuration --function-name f --query \u0027[Runtime,LastModified]\u0027",
  "aws --profile prof-a lambda get-function-configuration --function-name f --query \u0027Version\u0027",
  "aws --region us-east-1 lambda get-function-configuration --query \u0027[Version,CodeSha256,State]\u0027 --function-name arn:aws:lambda:us-east-1:1:function:f --output text",
  "aws --profile prof-a lambda list-functions --query \u0027Functions[].FunctionName\u0027 --output text",
  "aws --region us-east-1 lambda list-functions --max-items 50 --query \u0027Functions[].[FunctionName,LastModified]\u0027",
  "aws --profile prof-a lambda list-event-source-mappings --function-name f",
  "aws --profile prof-a cloudformation describe-stacks --stack-name s1 --query \u0027Stacks[0].[StackStatus,LastUpdatedTime,Tags]\u0027",
  "aws cloudformation describe-stacks --query \u0027Stacks[].StackName\u0027 --output text",
  "aws --profile prof-a cloudformation list-stacks",
  "aws --profile prof-a cloudformation describe-stack-resources --stack-name s1",
  "aws --profile prof-a --region us-east-1 cloudwatch get-metric-statistics --namespace AWS/SQS --metric-name NumberOfMessagesSent --dimensions Name=QueueName,Value=q --start-time 2026-12-01T00:00:00Z --end-time 2026-12-02T00:00:00Z --period 3600 --statistics Sum",
  "aws --profile prof-a sts get-caller-identity",
  "gh --version",
  "gh api repos/o/r/branches/release/2611-b --jq .commit.sha",
  "gh api repos/o/r/compare/abc...release/2611-b",
  "gh api repos/o/r/git/ref/tags/v1.2.3",
  "impostor eks exec --help",
  "date -u",
  "date -u +%Y-%m-%dT%H:%M:%SZ"
]'
RELEASE_DENY_CASES='[
  "kubectl --context ctx-a exec p -- sh",
  "kubectl --context ctx-a logs p",
  "kubectl --context ctx-a port-forward p 8080:80",
  "kubectl --context ctx-a get secrets",
  "kubectl --context ctx-a get pods,secrets -A",
  "kubectl --context ctx-a get --raw /x",
  "kubectl --context ctx-a delete pod p",
  "kubectl --context ctx-a apply -f x.yaml",
  "kubectl --context ctx-a get pods --as x",
  "kubectl --context ctx-a \u0027ex\u0027ec p get x",
  "kubectl get pods",
  "impostor eks exec p rails",
  "docker exec x zsh",
  "aws secretsmanager get-secret-value --secret-id x",
  "aws ssm get-parameter --name x",
  "aws ecr get-login-password",
  "aws sqs receive-message --queue-url https://sqs.us-east-1.amazonaws.com/1/q",
  "aws s3 cp s3://b/k /tmp/x",
  "aws s3api get-object --bucket b --key k /tmp/x",
  "aws sqs list-queues --endpoint-url https://example.invalid",
  "aws sqs list-queues --cli-input-json file://x",
  "aws sqs get-queue-attributes --queue-url file:///etc/x",
  "aws sqs list-queues --queue-name-prefix =id",
  "aws lambda get-function --function-name f",
  "aws lambda get-function-configuration --function-name f",
  "aws --profile prof-a lambda get-function-configuration --function-name f --output json",
  "aws --profile prof-a lambda get-function-configuration --function-name f --query \u0027Environment\u0027",
  "aws --profile prof-a lambda get-function-configuration --function-name f --query \u0027Environment.Variables\u0027",
  "aws --profile prof-a lambda get-function-configuration --function-name f --query \u0027[Runtime,Environment]\u0027",
  "aws lambda get-function-configuration --function-name f --query \u0027Version\u0027 --query \u0027Environment\u0027",
  "aws lambda get-function-configuration --function-name f --query \u0027@\u0027",
  "aws lambda list-functions",
  "aws --profile prof-a lambda list-functions --output json",
  "aws lambda list-functions --query Functions",
  "aws lambda list-functions --query \u0027Functions\u0027",
  "aws lambda list-functions --query \u0027Functions[0]\u0027",
  "aws lambda list-functions --query \u0027Functions[].Environment\u0027",
  "aws lambda list-functions --query \u0027Functions[].Environment.Variables\u0027",
  "aws --profile prof-a lambda list-functions --query \u0027Functions[].[FunctionName,Environment]\u0027",
  "aws lambda list-functions --query \u0027@\u0027",
  "aws cloudformation describe-stacks",
  "aws --profile prof-a cloudformation describe-stacks --stack-name s1",
  "aws cloudformation describe-stacks --query \u0027Stacks\u0027",
  "aws cloudformation describe-stacks --query \u0027Stacks[0].Parameters\u0027",
  "aws cloudformation describe-stacks --query \u0027Stacks[0].Outputs\u0027",
  "aws cloudformation describe-stacks --stack-name s1 --query \u0027Stacks[].[StackName,Parameters]\u0027",
  "aws cloudformation describe-stacks --query \u0027@\u0027",
  "aws iam create-user --user-name x",
  "gh api -X POST repos/o/r/issues",
  "gh api repos/o/r/branches/x -f a=b",
  "gh api repos/o/r/branches/x -fa=b",
  "gh api repos/o/r/branches/x --input x",
  "gh api graphql -f query=x",
  "gh api repos/o/r/branches/a/../../../../user",
  "gh pr list",
  "git -C repos/r1 push origin x",
  "git -C repos/r1 commit -m x",
  "git -C repos/r1 worktree remove --force /tmp/BLUE-1/wt/r1",
  "git -C repos/r1 worktree prune",
  "git -C ../x log",
  "git -C repos/.git log",
  "git -C repos/r1/.. log",
  "git -C /tmp/BLUE-1/../x log",
  "git -C . log",
  "git -C ~/x log",
  "git -c core.pager=x -C repos/r1 log",
  "git -C repos/r1 log --output=/tmp/x",
  "git -C repos/r1 log --\u0027out\u0027put=/tmp/x",
  "git -C repos/r1 log --format=%GG",
  "git -C repos/r1 log --format=%GS -n 1",
  "git -C repos/r1 show --format=%h%GK HEAD",
  "git -C /tmp/BLUE-1/infra/r log --format=%G HEAD",
  "git -C repos/r1 diff --ext-diff",
  "git -C repos/r1 diff src/../../../.zshenv README.md",
  "git -C /tmp/BLUE-1/wt/r1 diff a/.. b",
  "git -C repos/r1 diff --stat src/../../../../../etc/hosts README.md",
  "git -C repos/r1 diff HEAD -- ../x",
  "git -C repos/r1 log a/../b",
  "git -C repos/r1 show HEAD -- a/..",
  "git -C repos/r1 rev-parse ..",
  "git -C repos/r1 merge-base a/../b HEAD",
  "git -C repos/r1 ls-files a/../../x",
  "git -C repos/r1 ls-remote origin refs/heads/a/../b",
  "git -C repos/r1 ls-remote --upload-pack=x origin",
  "git clone https://github.com/o/r.git ~/x",
  "git clone https://github.com/o/r.git /tmp/BLUE-1/../x",
  "git clone --config x=y https://github.com/o/r.git /tmp/BLUE-1/infra/r",
  "git status",
  "rm -rf /tmp/BLUE-1",
  "bin/repos",
  "echo hi",
  "git -C repos/r1 log; rm x",
  "git -C repos/r1 log | cat",
  "git -C repos/r1 log & ls",
  "git -C repos/r1 log $(id)",
  "git -C repos/r1 log `id`",
  "git -C repos/r1 log > /tmp/x",
  "git -C repos/r1 log < /tmp/x",
  "git -C repos/r1 log\nid",
  "git -C repos/r1 log (x)",
  "git -C repos/r1 log =(id)",
  "git -C repos/r1 log {a,b}"
]'
# Hostile kubectl forms. The V2 regexes are the real gate: they fix the shape `kubectl --context <ctx> get
# <kinds> [name] [options]` and the option list, so they refuse every case below. V3 is a defence in depth
# backstop, not a complete gate: its `*` can absorb words, so it refuses by pattern and may still have gaps.
# On top of the allow `kubectl --context * get *`, the verb list, and the metacharacter denies, V3 refuses:
# - shape: a second word between `--context` and ` get ` (`kubectl --context * * get *`), so another verb, `-o`,
#   `-n`, or `-A` can't stand before `get`, and a verb before a decoy trailing `get <kind>` is refused;
# - comments and whitespace tricks: `#`, a tab, a vertical tab, a form feed, and two spaces in a row;
# - output formats that read a local file: `-o=`, `-file=`, and `templatefile` (`--output` and `--template`
#   are long options, below);
# - connection and other options: a long option that starts with a letter other than `a` after the context
#   (`--server`, `--user`, `--cluster`, a second `--context`, `--insecure-skip-tls-verify`, `--v`, `--output`,
#   `--template`, `--log-file`, `--cache-dir`, `--profile`, `--filename`, and the rest), and `-s`, `-v`, `-f`,
#   `-k`, `-R`, `-L`, `-w`, also joined to `-A` (`-As`, `-Av9`) or after a repeated `-A` (`-AAv9`);
# - quotes: three or more single quotes, and any quote except one quoted `-o 'custom-columns=...'` value, so a
#   quote can't split a denied word (`s'e'crets`, `--'s'erver`, `-o go-template-fil''e=`), which the shell
#   would join again;
# - `Secret` and `SECRET` as well as `secret`.
# Known V3 gaps, left to V2: other mixed cases (`sEcrets`, V3 globs are case-sensitive), shell glob expansion
# (`get secre*` or `get se[c]rets` expands to `secrets` when such a file is in the working folder, and V3 can't
# deny a literal `*`), extra words after `get`, and unknown kinds.
# Cases that only one V3 deny refuses, so dropping that deny fails the check: `describe pod p get pods` (shape),
# `get pods # x` (`#`), `get pods<TAB>-n ns-a` (tab), the vertical tab and form feed forms, `get pods  -n ns-a`
# (two spaces), `-o=json` (`-o=`), `-o go-template-file=/tmp/x` (`-file=`), `-o templatefile=/tmp/x`
# (`templatefile`), `-s https://x` (`-s`), `--server=https://x` (`--s`), `-AAv9` (`-AA`), `get s'e'crets`
# (a quote outside custom-columns), a custom-columns value followed by `--'s'erver=` (three or more quotes),
# and `get Secrets` (`Secret`).
RELEASE_KUBECTL_DENY_CASES="$(jq -n '[
  "kubectl --context ctx-a -n ns-a delete deployments app-a get deployments",
  "kubectl --context ctx-a -n ns-a get pods",
  "kubectl --context ctx-a -A get pods",
  "kubectl --context ctx-a -o yaml get pods",
  "kubectl --context ctx-a -o go-template-file=/tmp/x get pods",
  "kubectl --context ctx-a get pods # x",
  "kubectl --context ctx-a -n ns-a top pods # get pods",
  "kubectl --context ctx-a\tdescribe\tpods get pods",
  "kubectl --context ctx-a get pods\t-n ns-a",
  "kubectl --context ctx-a get pods  -n ns-a",
  "kubectl --context ctx-a\u000bdescribe get pods",
  "kubectl --context ctx-a\u000cdescribe get pods",
  "kubectl --context ctx-a get pods\r",
  "kubectl --context ctx-a top pods",
  "kubectl --context ctx-a get Secrets",
  "kubectl --context ctx-a get SECRETS",
  "kubectl --context ctx-a get pods,Secrets -A",
  "kubectl --context ctx-a get s\u0027e\u0027crets -A -o yaml",
  "kubectl --context ctx-a get --\u0027r\u0027aw /api/v1/namespaces/ns-a/s\u0027e\u0027crets",
  "kubectl --context ctx-a get pods --\u0027s\u0027erver=https://x --\u0027i\u0027nsecure-skip-tls-verify",
  "kubectl --context ctx-a get pods -o go-template-fil\u0027\u0027e=/tmp/x",
  "kubectl --context ctx-a get pods -o go-template --\u0027t\u0027emplate /tmp/x",
  "kubectl --context ctx-a get pods --\u0027k\u0027ubeconfig=/tmp/x",
  "kubectl --context ctx-a get pods --\u0027t\u0027oken=t",
  "kubectl --context ctx-a get pods --\u0027a\u0027s=u",
  "kubectl --context ctx-a get pods -n ns-a -o \u0027custom-columns=A:.a\u0027 --\u0027s\u0027erver=https://x",
  "kubectl --context ctx-a get pods -n ns-a -o \u0027custom-columns=A:.a\u0027 --\u0027t\u0027oken=t",
  "kubectl --context ctx-a get pods -n ns-a -o \u0027custom-columns=A:.a",
  "kubectl --context ctx-a get pods -n ns-a -o custom-columns=A:.a\u0027"
] + ([
  "describe pod p", "top pod", "config view", "config set-context c", "auth can-i x", "create token default",
  "delete pod p", "apply -f x", "patch pod p", "edit pod p", "replace -f x", "scale deploy d", "drain n",
  "cordon n", "label pod p a=b", "annotate pod p a=b", "rollout restart deploy/d", "set image deploy/d a=b",
  "taint n a=b", "expose deploy d", "certificate approve c", "run x", "wait pod", "autoscale deploy d",
  "explain pods", "events", "diff -f x", "kustomize x", "plugin list", "cluster-info dump", "proxy",
  "port-forward p 1", "exec p", "logs p", "debug p", "attach p", "cp p:/x /tmp/x"
] | map("kubectl --context ctx-a \(.) get pods")) + ([
  "-o=json", "-o go-template-file=/tmp/x", "-ogo-template-file=/tmp/x", "-o jsonpath-file=/tmp/x",
  "-o custom-columns-file=/tmp/x", "-o templatefile=/tmp/x", "-o go-template-file --template /tmp/x",
  "--output json", "--output=json", "-s https://x", "-s https://x --insecure-skip-tls-verify", "--server https://x",
  "--server=https://x", "--insecure-skip-tls-verify", "-v=9", "-v 9", "--v=9", "--user u", "--user=u",
  "--cluster c", "--context=ctx-b", "--context ctx-b", "--kubeconfig=/tmp/x", "--token=t", "--as=u", "--raw=/x",
  "--certificate-authority /tmp/x", "--client-key /tmp/x", "--tls-server-name x", "--username u --password p",
  "--log-file /tmp/x", "--cache-dir /tmp/x", "--profile cpu --profile-output /tmp/x", "-f /tmp/x.yaml",
  "--filename /tmp/x.yaml", "-k /tmp/x", "-R", "-w", "-L app", "-As https://x", "-Av9", "-Af /tmp/x",
  "-AAshttp://x", "-AAv9", "-AAf/tmp/x", "-AAk /tmp/x", "-AAR", "-AAw"
] | map("kubectl --context ctx-a get pods -n ns-a \(.)"))')"
RELEASE_DENY_CASES="$(jq -n --argjson a "$RELEASE_DENY_CASES" --argjson b "$RELEASE_KUBECTL_DENY_CASES" '$a + $b')"
check_shell_rules "$RELEASE" "$RELEASE_ALLOW_CASES" "$RELEASE_DENY_CASES" "release review agent runs only read-only git, kubectl, aws, and gh forms"

# V3 globs can't whitelist flags, count words, or limit a value's characters, so these are denied
# by the V2 regexes only: unknown options, extra words, a second word before `--` in `git diff`
# (two path words switch git diff to --no-index), absolute, `~`, `./`, and trailing `..` words,
# an `https://` value for any aws option other than `--queue-url`, and a `lambda
# get-function-configuration`, `lambda list-functions`, or `cloudformation describe-stacks` query
# outside its field list, or a second query (V3 can't deny a literal `*`).
release_v2_leaks="$(jq -r '
  ["aws sqs list-queues --foo x", "git -C repos/r1 rev-parse HEAD extra", "git -C repos/r1 log --unknown",
   "kubectl --context ctx-a get pods extra words", "gh api repos/o/r/branches/x --paginate",
   "gh api repos/o/r/branches/a/../../../../user", "gh api repos/o/r/compare/a/./b", "gh api repos/o/r/commits/a//b",
   "git -C repos/r1 diff a b", "git -C repos/r1 diff --stat HEAD README.md", "git -C repos/r1 diff /etc/hosts README.md",
   "git -C repos/r1 diff ~/.zshenv README.md", "git -C repos/r1 diff --no-index a b", "git -C repos/r1 diff HEAD -- a --stat",
   "git -C repos/r1 log a..", "git -C repos/r1 ls-files ./x",
   "aws ecr describe-images --repository-name https://x", "aws sqs list-queues --queue-name-prefix https://x",
   "aws --profile prof-a lambda get-function-configuration --function-name https://x --query \u0027Version\u0027",
   "aws lambda get-function-configuration --function-name f --query \u0027*\u0027",
   "aws lambda get-function-configuration --function-name f --query \u0027Ver*\u0027",
   "aws lambda get-function-configuration --function-name f --query \u0027[Version,*]\u0027",
   "aws lambda get-function-configuration --function-name f --query \u0027Version\u0027 extra",
   "aws lambda get-function-configuration --function-name f --query \u0027Version\u0027 --foo x",
   "aws lambda get-function-configuration --function-name f --query \u0027Version.Environment\u0027",
   "aws lambda list-functions --query \u0027Functions[].*\u0027",
   "aws lambda list-functions --query \u0027Functions[].[FunctionName,*]\u0027",
   "aws lambda list-functions --query \u0027Functions[].FunctionName.x\u0027",
   "aws lambda list-functions --query \u0027Functions[].FunctionName\u0027 --query \u0027Functions\u0027",
   "aws lambda list-functions --query \u0027Functions[].FunctionName\u0027 --foo x",
   "aws lambda list-functions --query \u0027Functions[].FunctionName\u0027 extra",
   "aws cloudformation describe-stacks --query \u0027Stacks[*].*\u0027",
   "aws cloudformation describe-stacks --query \u0027Stacks[0].[StackName,*]\u0027",
   "aws cloudformation describe-stacks --query \u0027Stacks[0].StackName\u0027 --query \u0027Stacks\u0027",
   "aws cloudformation describe-stacks --stack-name https://x --query \u0027Stacks[0].StackName\u0027",
   "aws sqs get-queue-attributes --queue-url sqs.us-east-1.amazonaws.com/1/q",
   "aws sqs get-queue-attributes --queue-url https://a https://b"] as $cases
  | (.toolsSettings.shell.allowedCommands) as $rules
  | $cases[] | . as $c | select([$rules[] | select(. as $r | $c | test("\\A(" + $r + ")\\z"))] | length > 0)
  | "V2 should deny: \(.)"
' "$RELEASE" 2>&1)"
if [ -z "$release_v2_leaks" ]; then
  pass "release review agent V2 regexes deny unknown options and extra words"
else
  fail "release review agent V2 regexes deny unknown options and extra words" "$release_v2_leaks"
fi

# `git diff` with exactly two path words, one of them outside the working tree, silently runs as
# `git diff --no-index` and prints the outside file (checked with git 2.54.0). So in every V2 git
# form that takes a revision, path, or ref word, a `..` can't sit next to a `/`, a word can't end
# in `.`, and a word can't start with `.`, `/`, or `~`, while ranges (`a..b`, `a...b`), `~` and
# `^` suffixes, and dotted names (`v1.2.3`, `src/.hidden/x`) still match. Each bad word is tried in
# each form, and each good word in the forms that take it.
release_git_words="$(jq -r '
  (.toolsSettings.shell.allowedCommands) as $rules
  | def v2($c): [$rules[] | select(. as $r | $c | test("\\A(" + $r + ")\\z"))] | length > 0;
  ["a/../b", "src/../../../.zshenv", "a/..", "..", "./x", "a/./b", "a//b", "a..", "a.", "a/.", "/etc/hosts",
   "~/x", ".git/config", "x/../../y", "a/...b"] as $bad
  | ["a..b", "a...b", "HEAD~3", "HEAD^", "origin/release/x..origin/release/y", "v1.2.3", "origin/release/2611-b",
     "src/.hidden/x"] as $good_rev
  | ["src/main", "v1.2.3", "release/2611-b", "src/.hidden/x", "a.b/c-d_e"] as $good_path
  | ($bad[] as $w
      | ("git -C repos/r1 log \($w)", "git -C repos/r1 show \($w)", "git -C repos/r1 log -- \($w)",
         "git -C repos/r1 diff \($w)", "git -C repos/r1 diff HEAD -- \($w)", "git -C repos/r1 rev-parse \($w)",
         "git -C repos/r1 merge-base \($w) HEAD", "git -C repos/r1 merge-base HEAD \($w)",
         "git -C repos/r1 ls-files \($w)", "git -C repos/r1 ls-remote origin refs/heads/\($w)")
      | select(v2(.)) | "V2 should deny: \(.)"),
    ($good_rev[] as $w
      | ("git -C repos/r1 log \($w)", "git -C repos/r1 show \($w)", "git -C repos/r1 diff \($w)",
         "git -C repos/r1 rev-parse \($w)", "git -C repos/r1 merge-base \($w) HEAD")
      | select(v2(.) | not) | "V2 should allow: \(.)"),
    ($good_path[] as $w
      | ("git -C repos/r1 ls-files \($w)", "git -C repos/r1 diff HEAD -- \($w)", "git -C repos/r1 log -- \($w)",
         "git -C repos/r1 ls-remote origin refs/heads/\($w)")
      | select(v2(.) | not) | "V2 should allow: \(.)")
' "$RELEASE" 2>&1)"
if [ -z "$release_git_words" ]; then
  pass "release review agent V2 git words never hold a .. path part, so git diff can't read outside the tree"
else
  fail "release review agent V2 git words never hold a .. path part, so git diff can't read outside the tree" "$release_git_words"
fi

# The kubectl kind list and the aws service and verb list are each split over several V2 entries,
# because KiroCrew refuses an entry over 1024 characters. The kinds and the service and verb pairs
# are written out one by one here, so a split that loses a form fails. Each kind is tried alone and
# in a comma list, and each service and verb pair with the common options and a quoted --query.
# The near misses (kinds with an extra letter, secrets, a verb of another service, a comma list
# with a bad kind) must stay denied.
release_forms="$(jq -r '
  (.toolsSettings.shell.allowedCommands) as $rules
  | def v2($c): [$rules[] | select(. as $r | $c | test("\\A(" + $r + ")\\z"))] | length > 0;
  ["deploy", "deployment", "deployments", "statefulset", "statefulsets", "sts", "cronjob", "cronjobs", "job", "jobs",
   "pod", "pods", "replicaset", "replicasets", "rs", "daemonset", "daemonsets", "ds", "namespace", "namespaces", "ns",
   "service", "services", "svc", "configmap", "configmaps", "cm", "event", "events", "node", "nodes", "ingress",
   "ingresses", "hpa", "serviceaccount", "serviceaccounts", "sa", "helmrelease", "helmreleases", "hr", "kustomization",
   "kustomizations", "ks", "gitrepository", "gitrepositories", "helmchart", "helmcharts"] as $kinds
  | ["secret", "secrets", "podss", "deployss", "stss", "rss", "ingresss", "ingresse", "gitrepositorys", "gitrepositor",
     "helmreleasess", "hpas", "sas", "svcs", "cms", "nss", "dss", "hrs", "kss", "all", "pods.apps", "deployments,",
     ",pods", "pods,,jobs", "pods,secrets", "secrets,pods", "pods, jobs"] as $bad_kinds
  | ["ecr describe-images", "ecr describe-repositories", "ecr list-images", "sqs list-queues",
     "sqs get-queue-attributes", "sqs get-queue-url", "lambda list-event-source-mappings", "lambda list-tags",
     "cloudwatch get-metric-statistics", "cloudwatch list-metrics", "dynamodb describe-table", "dynamodb list-tables",
     "redshift describe-clusters", "redshift describe-cluster-parameters", "redshift describe-cluster-parameter-groups",
     "cloudformation list-stacks", "cloudformation describe-stack-resources", "s3api list-objects-v2",
     "s3api head-object", "s3api list-buckets", "sts get-caller-identity", "eks list-clusters",
     "eks describe-cluster"] as $verbs
  | ["ecr get-login-password", "ecr batch-delete-image", "sqs receive-message", "sqs send-message", "sqs delete-queue",
     "lambda invoke", "lambda get-function", "cloudwatch put-metric-data", "dynamodb get-item", "dynamodb scan",
     "redshift delete-cluster", "cloudformation delete-stack", "cloudformation get-template", "s3api get-object",
     "s3api put-object", "sts assume-role", "sts get-session-token", "eks update-kubeconfig", "eks delete-cluster",
     "ecr", "sqs", "ecr list-queues", "sqs describe-images", "s3 ls", "iam list-users", "ssm get-parameter"] as $bad_verbs
  | ($kinds[] as $k
      | ("kubectl --context ctx-a get \($k)", "kubectl --context ctx-a get \($k) n1 -n ns-a -o wide",
         "kubectl --context ctx-a get \($k),pods", "kubectl --context ctx-a get pods,\($k) -A -l app=r1",
         "kubectl --context ctx-a get \($k),\($k),\($k) n1 --all-namespaces -o yaml")
      | select(v2(.) | not) | "V2 should allow: \(.)"),
    ($bad_kinds[] as $k
      | ("kubectl --context ctx-a get \($k)", "kubectl --context ctx-a get pods,\($k)",
         "kubectl --context ctx-a get \($k) n1 -n ns-a")
      | select(v2(.)) | "V2 should deny: \(.)"),
    ($verbs[] as $v
      | ("aws \($v)", "aws --profile prof-a \($v)", "aws --region us-east-1 \($v)", "aws --profile prof-a --region us-east-1 \($v)",
         "aws --profile prof-a --region us-east-1 \($v) --output text --max-items 5 --no-paginate",
         "aws \($v) --query \u0027A[0].b,c\u0027 --output json",
         "aws \($v) --repository-name a/b --image-ids imageDigest=sha256:abc --queue-url https://sqs.us-east-1.amazonaws.com/1/q")
      | select(v2(.) | not) | "V2 should allow: \(.)"),
    ($bad_verbs[] as $v
      | ("aws \($v)", "aws --profile prof-a --region us-east-1 \($v) --output text")
      | select(v2(.)) | "V2 should deny: \(.)")
' "$RELEASE" 2>&1)"
if [ -z "$release_forms" ]; then
  pass "release review agent V2 entries accept every kubectl kind and aws service and verb pair, alone and with options, and deny near misses"
else
  fail "release review agent V2 entries accept every kubectl kind and aws service and verb pair, alone and with options, and deny near misses" "$release_forms"
fi

# check_fs_rules <spec> <capability> <allow JSON> <deny JSON> <label>: the V3 fs rules for one
# capability allow each allow path (an allow rule fires and no deny rule does) and deny each deny
# path. A rule fires when the path matches `match` (or the rule has no `match`) and none of its
# `exclude` globs. fs globs: `*` stays inside one path component, `**` crosses them.
check_fs_rules() {
  local spec="$1" cap="$2" allow="$3" deny="$4" label="$5" fs_failures
  fs_failures="$(jq -r --arg cap "$cap" --argjson allow "$allow" --argjson deny "$deny" '
    def fsre: gsub("(?<c>[][\\\\.()+?|^${}])"; "\\\(.c)") | gsub("\\*\\*"; "@@GS@@") | gsub("\\*"; "[^/]*") | gsub("@@GS@@"; ".*") | "\\A" + . + "\\z";
    def hits($p; $globs): [($globs // [])[] | fsre | select(. as $g | $p | test($g))] | length > 0;
    . as $spec
    | def rules($effect): [$spec.permissions.rules[] | select(.capability == $cap and .effect == $effect)];
    def fires($p): (.match == null or hits($p; .match)) and (((.exclude // []) | length == 0) or (hits($p; .exclude) | not));
    def denied($p): [rules("deny")[] | select(fires($p))] | length > 0;
    def allowed($p): [rules("allow")[] | select(fires($p))] | length > 0;
    ($allow[] | select(allowed(.) and (denied(.) | not) | not) | "V3 \($cap) should allow: \(.)"),
    ($deny[] | select(denied(.) | not) | "V3 \($cap) should deny: \(.)")
  ' "$spec" 2>&1)"
  if [ -z "$fs_failures" ]; then
    pass "$label"
  else
    fail "$label" "$fs_failures"
  fi
}

# Reads. A deny list over ~/** can't keep up with what a home folder holds (shell file backups,
# database dumps, tool token folders, Desktop and Documents), so the agent reads only an allow list:
# the steering and prompts, the skills in ~/.agents/skills, the workspace skills and clones and
# the workspace AGENTS.md through globs that don't name the workspace, and /tmp/BLUE-*/. A V3
# catch-all deny excludes exactly that list, so any other path, and a case variant such as
# ~/.AWS/credentials or ~/.ZSHENV, is denied. Inside the allowed folders, the shared secret-path
# list and RELEASE_READ_DENY_GLOBS stay denied (credentials files, SQL dumps, keys, history files,
# git config, .envrc, and Terraform state), in V3 with no exclude and in V2 `read`, `grep`, and
# `glob`, and V2 `deniedPaths` hold exactly that list, so a wider deny can't be added to V2 alone.
# The credentials globs name file and dot folder shapes (`.credentials/token.json`), not every name
# that holds `credential`: a clone or worktree whose repo name holds it, and a source file such as `user_credentials_service.rb`, stay
# readable. V2 also needs the `..` denies: V2 matches the path as written, so
# `~/ws/repos/../../.zshenv` matches the `~/**/repos/**` allow. Paths are synthetic.
RELEASE_READ_PATHS='[
  "~/.kiro/steering/**", "~/.kiro/prompts/**", "~/.agents/skills/**", "~/**/.kiro/skills/**", "~/**/repos/**",
  "~/**/AGENTS.md", "/tmp/BLUE-*/**", "/private/tmp/BLUE-*/**"
]'
RELEASE_READ_DENY_GLOBS='[
  "**/.*credential*", "**/.*credential*/**", "**/*credentials.json", "**/credentials", "**/*.sql", "**/*.sql.gz", "**/*.pem", "**/*.key",
  "**/*_history", "**/.git/config", "**/.envrc", "**/*.tfstate", "**/*.tfstate.backup"
]'
RELEASE_READ_ALLOW_CASES='[
  "~/.kiro/steering/git.md",
  "~/.kiro/prompts/blue-kc-release-review.md",
  "~/.agents/skills/s/SKILL.md",
  "~/ws/.kiro/skills/s/SKILL.md",
  "~/ws/.kiro/skills/s/references/r.md",
  "~/ws/AGENTS.md",
  "~/ws/repos/r1/README.md",
  "~/ws/repos/r1/AGENTS.md",
  "~/ws/repos/r1/config/settings.yml",
  "~/ws/repos/r1/src/env.ts",
  "~/a/b/ws/repos/r1/README.md",
  "/tmp/BLUE-1/drafts/item-01.md",
  "/tmp/BLUE-1/wt/r1/README.md",
  "/tmp/BLUE-1/infra/r/apps/r1/values.yaml",
  "/private/tmp/BLUE-1/manifest.txt",
  "~/ws/repos/r-credential-app/template.yaml",
  "~/ws/repos/r-credential-app/README.md",
  "~/ws/repos/r-credential-lib/template.yaml",
  "/tmp/BLUE-1/wt/r-credential-lib/Jenkinsfile",
  "/tmp/BLUE-1/wt/r-credential-app/Jenkinsfile",
  "/tmp/BLUE-1/infra/r-credential-lib/main.tf",
  "~/ws/repos/r1/app/models/user_credentials_service.rb",
  "~/ws/repos/r1/spec/credential_helper_spec.rb",
  "~/ws/repos/r1/docs/credentials.md",
  "~/ws/repos/r1/config/credentials.yml.enc",
  "/tmp/BLUE-1/infra/r/env/prod.tfvars"
]'
RELEASE_READ_DENY_CASES="$(jq -n --argjson secrets "$SECRET_SAMPLE_PATHS" '$secrets + [
  "~/x/../.zshenv", "~/ws/repos/../../.zshenv", "/tmp/BLUE-1/../../etc/x", "../x", "..",
  "~/Desktop/x", "~/Documents/x", "~/.zshenv.bak", "~/.zshenv.bak.1", "~/.AWS/credentials", "~/.ZSHENV",
  "~/.Kube/config", "~/.KIRO/settings/mcp.json", "~/some-dump.sql.gz", "~/a.csv", "~/.codex/x", "~/.kiro_sessions/x",
  "~/.tool_history", "~/.gitconfig", "~/x/README.md", "~/.m2/repository/a/b.pom",
  "~/ws/.jira-credentials.json", "~/ws/.kiro/settings/mcp.json", "~/ws/.kiro/agents/a.json", "~/ws/Repos/r1/README.md",
  "~/ws/repos/r1/.env", "~/ws/.env.production", "/tmp/BLUE-1/infra/r/.env", "/tmp/BLUE-1/wt/r1/config/master.key",
  "~/ws/repos/r1/.jira-credentials.json", "~/ws/repos/r-credential-app/.jira-credentials.json",
  "~/ws/repos/r1/.git-credentials", "/tmp/BLUE-1/wt/r1/.credentials", "/tmp/BLUE-1/infra/r/.aws-credentials.json",
  "~/ws/repos/r1/.credentials/token.json",
  "~/ws/repos/r1/credentials.json", "/tmp/BLUE-1/infra/r/gcp-credentials.json", "~/ws/repos/r1/.aws/credentials",
  "/tmp/BLUE-1/wt/r1/credentials", "~/ws/repos/r1/.envrc", "/tmp/BLUE-1/infra/r/terraform.tfstate",
  "/tmp/BLUE-1/infra/r/env/prod/terraform.tfstate.backup",
  "~/ws/repos/r1/db/dump.sql", "/tmp/BLUE-1/wt/r1/dump.sql.gz",
  "~/ws/repos/r1/certs/a.pem", "~/ws/repos/r1/config/a.key", "~/ws/repos/r1/.tool_history",
  "~/ws/repos/r1/.git/config", "/tmp/BLUE-1/infra/r/.git/config",
  "/etc/passwd", "/tmp/x"
]')"
check_fs_rules "$RELEASE" fs_read "$RELEASE_READ_ALLOW_CASES" "$RELEASE_READ_DENY_CASES" \
  "release review agent V3 reads only the steering, prompts, skills, workspace clones, AGENTS.md, and /tmp/BLUE-*/, never a secret, dump, key, or .. path"

release_reads="$(jq -r --argjson paths "$RELEASE_READ_PATHS" --argjson globs "$RELEASE_READ_DENY_GLOBS" --argjson secrets "$SECRET_PATHS" '
  . as $spec
  | [.permissions.rules[]? | select(.capability == "fs_read")] as $rules
  | ([$rules[] | select(.effect == "deny" and ((.exclude // []) | length) == 0) | .match[]?]) as $hard
  | (if ([$rules[] | select(.effect == "allow")] | length) != 1
        or (([$rules[] | select(.effect == "allow")][0].match // []) | sort) != ($paths | sort)
     then "expected one V3 fs_read allow rule matching exactly the read allow list" else empty end),
    (if ([$rules[] | select(.effect == "deny" and ((.match // []) | index("/**") and index("~/**") and index("**"))
          and (((.exclude // []) | sort) == ($paths | sort)))] | length) != 1
     then "expected one V3 fs_read deny on /**, ~/**, and ** whose exclude is exactly the read allow list" else empty end),
    (($secrets + $globs + ["**/../**", "**/..", "../**", ".."])[] | select(. as $g | $hard | index($g) | not)
      | "V3 fs_read has no deny without an exclude on \(.)"),
    (["read", "grep", "glob"][] as $t
      | (if ($spec.toolsSettings[$t].allowedPaths // []) != $paths then "V2 \($t).allowedPaths must equal the read allow list" else empty end),
        (($secrets + $globs + ["**/..", "**/../**"]) as $want
          | ($want[] | select(. as $s | ($spec.toolsSettings[$t].deniedPaths // []) | index($s) | not)
              | "V2 \($t).deniedPaths is missing \(.)"),
            (($spec.toolsSettings[$t].deniedPaths // [])[] | select(. as $s | $want | index($s) | not)
              | "V2 \($t).deniedPaths has \(.), which is not in the read deny list"))),
    ((.allowedTools // [])[] | select(. == "read" or . == "grep" or . == "glob" or . == "write" or . == "shell") | "\(.) must not be in allowedTools")
' "$RELEASE" 2>&1)"
if [ -z "$release_reads" ]; then
  pass "release review agent V2 and V3 read rules name exactly the read allow list and deny the secret paths, the credentials, dump, key, history, and state globs, and .. paths (V2 exactly those)"
else
  fail "release review agent V2 and V3 read rules name exactly the read allow list and deny the secret paths, the credentials, dump, key, history, and state globs, and .. paths (V2 exactly those)" "$release_reads"
fi

# Writes. git reads its config from a repo's .git and from the parent folders, so a written
# .git/config (remote.<name>.uploadpack, core.fsmonitor, diff.external) or a replaced worktree .git
# file would make an allowed git command run a program. So the agent writes only its drafts,
# manifest.txt, and deployed.tsv, never into the worktrees (wt/), the clones (infra/), or a .git
# path. The allow and the catch-all exclude list name only those paths, so a case variant such as
# INFRA/.GIT (the same folder on the default case-insensitive macOS file system) or a ./ spelling
# falls to the catch-all deny. A second deny with no exclude names wt/, infra/, and .git, so a
# wider allow later can't reopen them. The case and ./ cases below fail if the allow is widened
# back to /tmp/BLUE-*/**, the drafts/.git cases fail without the second deny, and the drafts/../
# cases fail without the `..` deny (they match the drafts/** allow as written).
RELEASE_WRITE_PATHS='[
  "/tmp/BLUE-*/drafts/**", "/tmp/BLUE-*/manifest.txt", "/tmp/BLUE-*/deployed.tsv",
  "/private/tmp/BLUE-*/drafts/**", "/private/tmp/BLUE-*/manifest.txt", "/private/tmp/BLUE-*/deployed.tsv"
]'
RELEASE_WRITE_DENY_GLOBS='[
  "/tmp/BLUE-*/wt", "/tmp/BLUE-*/wt/**", "/tmp/BLUE-*/infra", "/tmp/BLUE-*/infra/**",
  "/private/tmp/BLUE-*/wt", "/private/tmp/BLUE-*/wt/**", "/private/tmp/BLUE-*/infra", "/private/tmp/BLUE-*/infra/**",
  "**/.git", "**/.git/**"
]'
check_fs_rules "$RELEASE" fs_write '[
  "/tmp/BLUE-1/drafts/item-01.md",
  "/private/tmp/BLUE-1/drafts/item-02.md",
  "/tmp/BLUE-1/manifest.txt",
  "/tmp/BLUE-1/deployed.tsv",
  "/private/tmp/BLUE-1/deployed.tsv"
]' '[
  "~/.zshenv", "/tmp/x", "/tmp/BLUE-1/../x", "~/repo/f", "repos/r1/f", "/etc/x",
  "~/.gitconfig", "/opt/homebrew/etc/gitconfig",
  "/tmp/BLUE-1/infra/r/.git/config", "/tmp/BLUE-1/infra/r/.git/hooks/post-checkout", "/tmp/BLUE-1/infra/.git",
  "/tmp/BLUE-1/wt/r1/.git", "/tmp/BLUE-1/.git/config", "/tmp/BLUE-1/.git",
  "/tmp/BLUE-1/wt/r1/f", "/tmp/BLUE-1/infra/r/f", "/tmp/BLUE-1/wt", "/tmp/BLUE-1/infra",
  "/private/tmp/BLUE-1/infra/r/.git/config", "/private/tmp/BLUE-1/wt/r1/.git", "/private/tmp/BLUE-1/.git/config",
  "/private/tmp/BLUE-1/wt/r1/f", "/private/tmp/BLUE-1/infra/r/f",
  "/tmp/BLUE-1/drafts/.git/config", "/tmp/BLUE-1/drafts/x/.git",
  "/tmp/BLUE-1/INFRA/r/.GIT/config", "/tmp/BLUE-1/WT/r1/.git", "/tmp/BLUE-1/Infra/r/f",
  "/tmp/BLUE-1/./infra/r/f", "/tmp/BLUE-1/./wt/r1/.GIT",
  "/tmp/BLUE-1/drafts/../infra/r/.GIT/config", "/tmp/BLUE-1/drafts/x/../../wt/r1/f",
  "/tmp/BLUE-1/console_results.txt", "/tmp/BLUE-1/notes.md", "/tmp/BLUE-1/drafts"
]' "release review agent V3 writes only its drafts, manifest.txt, and deployed.tsv under /tmp/BLUE-*/, never wt/, infra/, or .git"

release_writes="$(jq -r --argjson paths "$RELEASE_WRITE_PATHS" --argjson globs "$RELEASE_WRITE_DENY_GLOBS" '
  [.permissions.rules[]? | select(.capability == "fs_write")] as $rules
  | (.toolsSettings.write.deniedPaths // []) as $v2_denied
  | (if ([$rules[] | select(.effect == "allow")] | length) != 1 or ([$rules[] | select(.effect == "allow")][0].match | sort) != ($paths | sort)
     then "expected one V3 fs_write allow rule matching exactly the draft, manifest, and inventory paths" else empty end),
    (if ([$rules[] | select(.effect == "deny" and ((.exclude // []) | length) == 0
          and ((.match // []) as $m | $globs | all(. as $g | $m | index($g) != null)))] | length) == 0
     then "no V3 fs_write deny rule without an exclude matches every wt/, infra/, and .git glob" else empty end),
    (if (.toolsSettings.write.allowedPaths // []) != $paths then "V2 write.allowedPaths must equal the draft, manifest, and inventory paths" else empty end),
    (($globs + ["**/..", "**/../**", "~/**", "/opt/**", "/usr/local/**"])[] | select(. as $g | $v2_denied | index($g) | not)
      | "V2 write.deniedPaths is missing \(.)")
' "$RELEASE" 2>&1)"
if [ -z "$release_writes" ]; then
  pass "release review agent V2 and V3 write rules allow only the draft paths and deny wt/, infra/, .git, .., home, /opt, and /usr/local"
else
  fail "release review agent V2 and V3 write rules allow only the draft paths and deny wt/, infra/, .git, .., home, /opt, and /usr/local" "$release_writes"
fi

RELEASE_TOOLS="$(jq -r '[(.tools[]?, .allowedTools[]?) | select(. == "code" or . == "*" or . == "@*" or . == "@builtin" or . == "@builtin/code" or . == "web_fetch" or test("^@(github|atlassian|grafana)(/\\*)?$"))] | unique | join(", ")' "$RELEASE" 2>&1)"
if [ -z "$RELEASE_TOOLS" ]; then
  pass "release review agent lists no code, web_fetch, *, or bare @github, @atlassian, or @grafana tool"
else
  fail "release review agent lists no code, web_fetch, *, or bare @github, @atlassian, or @grafana tool" "tools or allowedTools lists: $RELEASE_TOOLS"
fi

# Grafana gets the same named-tool treatment as GitHub and Atlassian (check_named_mcp covers those two).
release_grafana="$(jq -r '
  ([.permissions.rules[]? | select(.capability == "mcp" and .effect == "allow") | .match[]?]) as $allow
  | ([$allow[] | select(startswith("grafana/"))] | sort) as $named
  | ([.permissions.rules[]? | select(.capability == "mcp" and .effect == "deny" and .match == ["grafana/*"])]) as $denies
  | (if ($allow | index("grafana/*")) != null then "V3 mcp allow match grafana/* allows the whole server" else empty end),
    (if $named == [] then "no V3 mcp allow match names a grafana tool" else empty end),
    (if ($denies | length) != 1 then "expected one V3 mcp deny with match [\"grafana/*\"], found \($denies | length)"
     elif (($denies[0].exclude // []) | sort) != $named then "grafana/* deny exclude list differs from the named grafana allows"
     else empty end)
' "$RELEASE" 2>&1)"
if [ -z "$release_grafana" ]; then
  pass "release review agent V3 mcp rules name each Grafana tool and deny the rest of the server"
else
  fail "release review agent V3 mcp rules name each Grafana tool and deny the rest of the server" "$release_grafana"
fi

# The release review agent's `prompt` field holds its role, the safety limits, the Follow line,
# and the verdict line rule (the README and AGENTS.md form for a prompt file), so the limits and
# the verdict names hold even if the prompt file isn't loaded. The verdict names in the field
# must be the same set as in agents/prompts/blue-kc-release-review.md, so the two can't drift.
# check_prompt_verdicts <agent> <verdict regex> <expected verdicts JSON> <label>: the rule above for one agent.
# The regex finds the agent's verdict names in the field and in the prompt file, and both sets must equal
# the expected list. A regex starts with \b where another agent's verdict could hold it (SUPPORT_TRIAGE_
# holds TRIAGE_), because `_` is a word character.
check_prompt_verdicts() {
  local agent="$1" regex="$2" expected="$3" label="$4" problems
  problems="$(jq -r --rawfile md "${PROMPT_DIR:-agents/prompts}/$agent.md" --arg agent "$agent" --arg re "$regex" --argjson want "$expected" '
    (.prompt // "") as $p
    | ([$p | scan($re)] | map(if type == "array" then .[0] else . end) | unique) as $in_field
    | ([$md | scan($re)] | map(if type == "array" then .[0] else . end) | unique) as $in_file
    | (if ($p | contains("\n\nFollow \($agent).md for the steps.\n\n")) then empty
       else "prompt field lacks the line: Follow \($agent).md for the steps." end),
      (if ($p | test("Finish your response with exactly one verdict line")) then empty
       else "prompt field lacks the verdict line rule" end),
      (if $in_field == $in_file then empty
       else "prompt field verdicts \($in_field) differ from \($in_file) in the prompt file" end),
      (if $in_file == ($want | unique) then empty
       else "prompt file verdicts \($in_file) differ from the expected \($want | unique)" end)
  ' "${AGENT_SRC_DIR:-agents/src}/$agent.json" 2>&1)"
  if [ -z "$problems" ]; then
    pass "$label prompt field has the Follow line and the same verdict names as its prompt file"
  else
    fail "$label prompt field has the Follow line and the same verdict names as its prompt file" "$problems"
  fi
}

check_prompt_verdicts blue-kc-release-review 'RELEASE_REVIEW_[A-Z_]+' \
  '["RELEASE_REVIEW_READY", "RELEASE_REVIEW_NEEDS_INPUT", "RELEASE_REVIEW_NO_TICKET", "RELEASE_REVIEW_FAILED"]' \
  "release review agent"

# (g) The plain Kiro CLI agents exist, and blue and blue-planner are not KiroCrew agents.
PLAIN_AGENTS="agents/blue.json agents/blue-planner.json"
missing_plain=""
for file in $PLAIN_AGENTS; do
  [ -f "$file" ] || missing_plain+="$file is missing"$'\n'
done
if [ -n "$missing_plain" ]; then
  fail "blue and blue-planner specs exist" "${missing_plain%$'\n'}"
else
  pass "blue and blue-planner specs exist"
  crew="$(jq -r 'select(has("crew") or (.toolsSettings // {} | has("crew"))) | "\(input_filename): has a crew key"' $PLAIN_AGENTS 2>&1)"
  if [ -z "$crew" ]; then
    pass "blue and blue-planner have no crew key"
  else
    fail "blue and blue-planner have no crew key" "$crew"
  fi

  # blue has full access by the user's decision: all tools in V2, exactly one V3 `all` allow rule
  # (it grants full access in V3, and has no `match` or `exclude`), no V3 deny rule, and no shell
  # that denies by default.
  if jq -e '([.permissions.rules[]? | select(.effect == "deny")] | length == 0) and ([.permissions.rules[]? | select(.capability == "all" and .effect == "allow")] | (length == 1 and ((.[0].match // []) | length == 0) and ((.[0].exclude // []) | length == 0))) and ((.toolsSettings.shell.denyByDefault // false) | not) and (.tools | index("*")) and (.allowedTools | index("*"))' agents/blue.json >/dev/null 2>&1; then
    pass "blue has full access: no deny rule, one all allow rule, no shell denyByDefault, all tools in V2"
  else
    fail "blue has full access: no deny rule, one all allow rule, no shell denyByDefault, all tools in V2" "agents/blue.json must have no effect: deny rule, exactly one {\"capability\": \"all\", \"effect\": \"allow\"} rule without match or exclude, no shell denyByDefault: true, and \"*\" in tools and allowedTools"
  fi

  # blue also has no V2 deny: no non-empty `denied*` list (`deniedPaths`, `deniedCommands`) and no
  # `denyByDefault: true` anywhere under toolsSettings, and no top-level `disabledTools` or
  # `deniedTools` key. BLUE_SPEC (default agents/blue.json) lets the check run on a mutated copy.
  BLUE_SPEC="${BLUE_SPEC:-agents/blue.json}"
  if jq -e '([.toolsSettings | .. | objects | to_entries[] | select((.key | test("^denied")) and ((.value // []) | length > 0))] | length == 0) and ([.toolsSettings | .. | objects | select(.denyByDefault == true)] | length == 0) and ((keys | map(select(. == "disabledTools" or . == "deniedTools")) | length) == 0)' "$BLUE_SPEC" >/dev/null 2>&1; then
    pass "blue has no V2 deny: no denied* list or denyByDefault under toolsSettings, no disabledTools or deniedTools"
  else
    fail "blue has no V2 deny: no denied* list or denyByDefault under toolsSettings, no disabledTools or deniedTools" "$BLUE_SPEC must have no non-empty denied* key (such as deniedPaths or deniedCommands) or denyByDefault: true under toolsSettings, and no top-level disabledTools or deniedTools"
  fi

  # (h) blue-planner is read-only in V2 and V3: no fs_write allow rule, an empty V2 write path list,
  # a shell that denies by default, and no write, build, or scanner command in either shell list.
  PLANNER=agents/blue-planner.json
  fs_write_allow="$(jq -r '.permissions.rules[]? | select(.capability == "fs_write" and .effect == "allow") | "V3 fs_write allow rule: \(.match // ["(any)"] | join(", "))"' "$PLANNER" 2>&1)"
  if [ -z "$fs_write_allow" ]; then
    pass "blue-planner has no V3 fs_write allow rule"
  else
    fail "blue-planner has no V3 fs_write allow rule" "$fs_write_allow"
  fi

  if jq -e '.toolsSettings.write.allowedPaths == [] and (.tools | index("write") | not)' "$PLANNER" >/dev/null 2>&1; then
    pass "blue-planner has empty V2 write.allowedPaths and no write tool"
  else
    fail "blue-planner has empty V2 write.allowedPaths and no write tool" "toolsSettings.write.allowedPaths must be [] and tools must not list write"
  fi

  # The code tool's rename and format operations write files, and it has no settings that limit
  # them, so blue-planner doesn't list it in tools or allowedTools.
  code_tool="$(jq -r '(.tools[]?, .allowedTools[]?) | select(. == "code" or . == "@builtin" or . == "@builtin/code") | "tools or allowedTools lists \"\(.)\", which includes the code tool"' "$PLANNER" 2>&1)"
  if [ -z "$code_tool" ]; then
    pass "blue-planner lists no code tool in tools or allowedTools"
  else
    fail "blue-planner lists no code tool in tools or allowedTools" "$code_tool"
  fi

  if jq -e '.toolsSettings.shell.denyByDefault == true and ((.toolsSettings.shell.allowedCommands // []) | length > 0)' "$PLANNER" >/dev/null 2>&1; then
    pass "blue-planner shell denies by default with an allowedCommands list"
  else
    fail "blue-planner shell denies by default with an allowedCommands list" "toolsSettings.shell.denyByDefault must be true with a non-empty allowedCommands"
  fi

  # Write and build commands, plus open-ended git branch and git remote entries (they delete branches
  # or add remotes), rg (its --pre option runs a program), and gh auth status with arguments (its
  # --show-token option prints the token). V2 entries are regexes and V3 entries are globs, so both
  # forms are listed. A V2 entry names its command and then opens an optional argument group, as in
  # `sed( [^<>$`;|&\n(]*)?`, so each command group ends in `( |\(|$)`: a space (V3 `sed *`), a `(`
  # (V2), or the end. The last group is the open-ended `git branch`, `git remote`, and
  # `gh auth status` entries in the V3 form (` *`) and the V2 forms (` .*`, ` [^...]*`, ` [^...]+`,
  # and the same inside an optional or repeated group), so a character-class entry is recognised.
  # This regex is a second check: the deny cases further down fail a forbidden command even when
  # it doesn't match here.
  FORBIDDEN_SHELL='^(mvn|npm|npx|mise|pytest|bundle|\./gradlew|tofu|pre-commit|rm|mv|cp|mkdir|touch|tee|sed|curl|wget|trivy|checkov|hadolint|shellcheck|actionlint|tflint|gitleaks|semgrep|osv-scanner|chmod|chown|ln|dd|find|awk|xargs|env|sh|bash|zsh|rg)( |\(|$)|^git (push|commit|add|checkout|switch|merge|rebase|reset|clean|stash|pull|apply|am|cherry-pick|rm|mv|tag|config|init|clone)( |\(|$)|^gh (api|pr (create|edit|merge|close|ready|comment|review|reopen)|issue (create|edit|close|comment|reopen|delete))( |\(|$)|^(git (branch|remote)|gh auth status)( \*| \.\*| \[\^[^\]]*\][*+]|\( (\.\*|\[\^[^\]]*\][*+])\)[?*+])$'
  write_cmds="$(jq -r --arg bad "$FORBIDDEN_SHELL" '
    ((.toolsSettings.shell.allowedCommands // [])[] | select(test($bad)) | "V2 allowedCommands entry \"\(.)\" is a write or build command"),
    (.permissions.rules[]? | select(.capability == "shell" and .effect == "allow") | .match[]? | select(test($bad)) | "V3 shell allow match \"\(.)\" is a write or build command")
  ' "$PLANNER" 2>&1)"
  if [ -z "$write_cmds" ]; then
    pass "blue-planner shell lists contain no write or build command (V2 and V3)"
  else
    fail "blue-planner shell lists contain no write or build command (V2 and V3)" "$write_cmds"
  fi

  # V3 asks about a write that no rule settles, so blue-planner carries an fs_write deny without
  # `match` or `exclude`, which applies to every path. Deny beats allow in V3.
  if jq -e '[.permissions.rules[]? | select(.capability == "fs_write" and .effect == "deny" and ((.match // []) | length == 0) and ((.exclude // []) | length == 0))] | length == 1' "$PLANNER" >/dev/null 2>&1; then
    pass "blue-planner has a V3 fs_write deny that matches every path"
  else
    fail "blue-planner has a V3 fs_write deny that matches every path" "expected one fs_write deny rule with no match and no exclude"
  fi

  # blue-planner names each Atlassian and GitHub tool it may use. A bare server name would also
  # enable the write tools of that server in V2.
  bare_servers="$(jq -r '(.tools[]?, .allowedTools[]?) | select(. == "@atlassian" or . == "@github" or . == "@atlassian/*" or . == "@github/*") | "tools or allowedTools lists \"\(.)\" instead of named tools"' "$PLANNER" 2>&1)"
  if [ -z "$bare_servers" ]; then
    pass "blue-planner lists no bare @atlassian or @github in tools or allowedTools"
  else
    fail "blue-planner lists no bare @atlassian or @github in tools or allowedTools" "$bare_servers"
  fi

  # V3 mcp: see check_named_mcp.
  check_named_mcp "$PLANNER" "blue-planner"

  # V3 shell: unmatched commands ask instead of being denied, so blue-planner has one deny on `*`
  # whose `exclude` list is exactly the V3 shell allow list. A deny rule fires when the command
  # matches one of its globs and none of its `exclude` globs. Every allow form (with `*` replaced
  # by sample text) must be allowed and not denied, and the commands below must be denied in V3 and
  # rejected by every V2 regex. They are plain behaviour cases, so a write command that slips into
  # a shell list fails here even when the FORBIDDEN_SHELL regex above doesn't recognise its entry.
  # There is one case for each command in that regex, and for each open-ended entry. A single
  # quote is written as \u0027 because this string is single-quoted.
  PLANNER_DENY_CASES='[
    "echo hi",
    "mvn test",
    "npm install",
    "npx x",
    "mise install",
    "pytest x",
    "bundle exec rspec",
    "./gradlew build",
    "tofu apply",
    "pre-commit run",
    "rm -rf x",
    "mv a b",
    "cp a b",
    "mkdir x",
    "touch y",
    "tee y",
    "sed -i s/a/b/ f",
    "curl http://example.invalid",
    "wget http://example.invalid",
    "trivy fs .",
    "checkov -d .",
    "hadolint f",
    "shellcheck f",
    "actionlint",
    "tflint",
    "gitleaks detect",
    "semgrep scan",
    "osv-scanner .",
    "chmod +x f",
    "chown u f",
    "ln -s a b",
    "dd if=a of=b",
    "find . -delete",
    "awk x",
    "xargs rm",
    "env x",
    "sh -c x",
    "bash -c x",
    "zsh -c x",
    "rg x",
    "rg --pre sh x",
    "git push origin main",
    "git commit -m x",
    "git add x",
    "git checkout main",
    "git switch main",
    "git merge x",
    "git rebase main",
    "git reset --hard",
    "git clean -fd",
    "git stash",
    "git pull",
    "git apply x.patch",
    "git am x.patch",
    "git cherry-pick x",
    "git rm x",
    "git mv a b",
    "git tag x",
    "git config user.name x",
    "git init",
    "git clone x",
    "git branch -D x",
    "git branch x",
    "git remote add x y",
    "git remote remove x",
    "gh auth status --show-token",
    "gh auth status -t",
    "gh api repos/o/r",
    "gh pr create",
    "gh pr edit 1",
    "gh pr merge 1",
    "gh pr close 1",
    "gh pr ready 1",
    "gh pr comment 1",
    "gh pr review 1",
    "gh pr reopen 1",
    "gh issue create",
    "gh issue edit 1",
    "gh issue close 1",
    "gh issue comment 1",
    "gh issue reopen 1",
    "gh issue delete 1",
    "git diff --output=/tmp/x",
    "git log --output /tmp/x",
    "git show --output=/tmp/x",
    "git log --output=/tmp/x --oneline"
  ]'
  # `--output=<file>` makes git diff, git log, and git show write a file, and only the full name
  # works (git 2.54.0 rejects --o, --ou, --out, --outp, and --outpu). The glob `--out` deny and the V2
  # `--ou` rule stop the plain text, so these cases hide it from them the way a shell can: quotes,
  # a backslash, a variable that expands to nothing, and brace expansion. The shell hands git
  # `--output=/tmp/x` for each of them. The last four cases are the cost of this rule: quoted
  # arguments and a revision with braces are denied for these three commands.
  PLANNER_QUOTING_CASES='[
    "git log --\u0027out\u0027put=/tmp/x",
    "git log --\"out\"put=/tmp/x",
    "git log --o\\utput=/tmp/x",
    "git log --o\\\\utput=/tmp/x",
    "git diff --\u0027out\u0027put=/tmp/x",
    "git diff --\"out\"put=/tmp/x",
    "git diff --o\\utput=/tmp/x",
    "git show --\u0027out\u0027put /tmp/x",
    "git show --\"out\"put /tmp/x",
    "git show --o\\utput /tmp/x",
    "git show --o${E}utput=/tmp/x",
    "git log --o${E}utput=/tmp/x",
    "git log --o$@utput=/tmp/x",
    "git diff --o$@utput=/tmp/x",
    "git show --o$@utput=/tmp/x",
    "git diff --o${E}utput=/tmp/x",
    "git log --{o,x}utput=/tmp/x",
    "git diff --{o..o}utput=/tmp/x",
    "git show --{o,x}utput=/tmp/x",
    "git log --format=\u0027%h %s\u0027",
    "git log --grep=\"x\"",
    "git log -S\u0027x\u0027",
    "git diff HEAD@{u}"
  ]'
  # Commands that only the V2 regexes need to reject: the V2 regexes for git diff, git log, and git
  # show also reject glob characters, parentheses, and any word that starts with --ou (V3 can't
  # whitelist, and a `*` can't be denied there).
  PLANNER_V2_ONLY_DENY_CASES='[
    "git log --ou=/tmp/x",
    "git diff --ouch",
    "git show --ou",
    "git log -- *.md",
    "git diff -- file?.txt",
    "git show HEAD:file[1].txt",
    "git log (x)"
  ]'
  # Forms the planner is meant to run: V3 allows them and no deny fires, and a V2 regex accepts them.
  PLANNER_ALLOW_CASES='[
    "git log",
    "git log --oneline",
    "git log --oneline -n 5",
    "git log --format=%h",
    "git log --stat origin/main..HEAD",
    "git log --oneline --no-merges main...HEAD",
    "git log -- agents/src",
    "git diff",
    "git diff --stat",
    "git diff --name-only HEAD~1",
    "git diff origin/main...HEAD -- docs",
    "git show",
    "git show HEAD:README.md",
    "git show --stat HEAD^",
    "git status --short",
    "grep -n x file",
    "jq .a file.json"
  ]'
  # Commands that start with an allowed command but redirect output or substitute another command:
  # the allow globs and the V2 regexes accept the base command, so only the V3 redirection and
  # substitution deny and the argument class in the V2 regexes can stop them. `2>/dev/null` and
  # a `>` inside a quoted argument are denied too, which is the cost of this rule. A lone `&` and a
  # newline are covered the same way, in case V3 doesn't split a command on them. zsh also runs a
  # command from `=(<command>)` and from a glob qualifier such as `*(e:<command>:)` (in zsh 5.9
  # `cat =(touch f)` and `ls *(e:touch f:)` created the file), and `*(+f)` calls a function, so
  # these cases cover them, with the other qualifier spellings that also ran a command. A `(`
  # anywhere in an argument is denied in V3, and the V2 argument class excludes it, which also
  # denies a parenthesis in a quoted jq filter or grep pattern (`jq map(.a) f`).
  PLANNER_INJECTION_CASES='[
    "cat a > ~/x",
    "head a >> ~/x",
    "ls 2>/dev/null",
    "ls $(touch y)",
    "ls `touch y`",
    "cat <(touch y)",
    "cat a >(tee y)",
    "cat a & rm x",
    "ls & touch y",
    "ls a\ntouch y",
    "cat a\nrm x",
    "cat =(touch f)",
    "cat a =(true)",
    "ls *(e:touch f:)",
    "ls *(e:\"touch f\":)",
    "ls *(.e:touch f:)",
    "ls *(N.e:touch f:)",
    "ls *(e+touch f+)",
    "ls *(+f)",
    "jq \u0027map(.a)\u0027 f.json",
    "grep \u0027(x)\u0027 f"
  ]'
  planner_shell="$(jq -r --argjson deny "$PLANNER_DENY_CASES" --argjson quoting "$PLANNER_QUOTING_CASES" --argjson allowok "$PLANNER_ALLOW_CASES" --argjson inject "$PLANNER_INJECTION_CASES" '
    def glob2re: gsub("(?<c>[][\\\\.()+?|^${}])"; "\\\(.c)") | gsub("\\*"; ".*") | "^" + . + "$";
    . as $spec
    | def hits($c; $globs): [($globs // [])[] | glob2re | select(. as $g | $c | test($g; "p"))] | length > 0;
    def fires($c; $effect): [$spec.permissions.rules[] | select(.capability == "shell" and .effect == $effect) | select(hits($c; .match) and (hits($c; .exclude) | not))] | length > 0;
    # The same rules read with a backslash as an escape character (`\*` is a literal `*`, `\\` is a
    # literal backslash). The Kiro docs describe no escape syntax, so a backslash is a literal
    # character above, and this second reading checks that the backslash denies hold either way.
    def glob2re_e: [scan("\\\\.|."; "p")] | map(if length == 2 and startswith("\\") then (.[1:] | gsub("(?<c>[][\\\\.()+?|^${}*])"; "\\\(.c)")) elif . == "*" then ".*" else gsub("(?<c>[][\\\\.()+?|^${}])"; "\\\(.c)") end) | join("") | "^" + . + "$";
    def hits_e($c; $globs): [($globs // [])[] | glob2re_e | select(. as $g | $c | test($g; "p"))] | length > 0;
    def fires_e($c; $effect): [$spec.permissions.rules[] | select(.capability == "shell" and .effect == $effect) | select(hits_e($c; .match) and (hits_e($c; .exclude) | not))] | length > 0;
    ([$spec.permissions.rules[] | select(.capability == "shell" and .effect == "allow") | .match[]?]) as $allow
    | ([$spec.permissions.rules[] | select(.capability == "shell" and .effect == "deny" and .match == ["*"])]) as $catch
    | if ($catch | length) != 1 then "expected one V3 shell deny with match [\"*\"], found \($catch | length)"
      else
        ($allow[] | select(. as $a | $catch[0].exclude | index($a) | not) | "V3 shell allow match \"\(.)\" is not in the catch-all deny exclude list"),
        ($catch[0].exclude[]? | select(. as $e | $allow | index($e) | not) | "catch-all deny exclude entry \"\(.)\" is not a V3 shell allow match"),
        ($allow[] | gsub("\\*"; "x") | select(fires(.; "allow") | not) | "V3 should allow: \(.)"),
        ($allow[] | gsub("\\*"; "x") | select(fires(.; "deny")) | "V3 should not deny: \(.)"),
        ($deny[] | select(fires(.; "deny") | not) | "V3 should deny: \(.)"),
        ($allowok[] | select(fires(.; "allow") | not) | "V3 should allow: \(.)"),
        ($allowok[] | select(fires(.; "deny")) | "V3 should not deny: \(.)"),
        ($quoting[] | select(fires(.; "allow") | not) | "V3 allow list should accept the base command of: \(.)"),
        ($quoting[] | select(fires(.; "deny") | not) | "V3 should deny: \(.)"),
        ($quoting[] | select(contains("\\")) | select(fires_e(.; "deny") | not) | "V3 should deny when a backslash is read as an escape character: \(.)"),
        ($inject[] | select(fires(.; "allow") | not) | "V3 allow list should accept the base command of: \(.)"),
        ($inject[] | select(fires(.; "deny") | not) | "V3 should deny: \(.)")
      end
  ' "$PLANNER" 2>&1)"
  planner_denied="$(jq -n --argjson a "$PLANNER_DENY_CASES" --argjson b "$PLANNER_QUOTING_CASES" --argjson c "$PLANNER_INJECTION_CASES" '($a | length) + ($b | length) + ($c | length)')"
  planner_allowed="$(jq -n --argjson d "$PLANNER_ALLOW_CASES" '$d | length')"
  if [ -z "$planner_shell" ]; then
    pass "blue-planner V3 shell denies everything outside its allow list, output redirection, command substitution, zsh process substitution and glob qualifiers, and quoting that hides --output (catch-all exclude equals the allow list): $planner_denied denied and $planner_allowed allowed commands checked"
  else
    fail "blue-planner V3 shell denies everything outside its allow list, output redirection, command substitution, zsh process substitution and glob qualifiers, and quoting that hides --output (catch-all exclude equals the allow list)" "$planner_shell"
  fi

  # V2: a command must fully match one allowedCommands regex (anchored). Every V3 allow form must
  # match one, and the deny cases, the quoting cases (V2 rejects quotes, a backslash, `$`, and braces
  # in git diff, git log, and git show, and any word that starts with --ou), the V2-only cases, and
  # the redirection and substitution cases must not. The V2 regexes are the gate for the V2 side.
  planner_v2="$(jq -r --argjson deny "$PLANNER_DENY_CASES" --argjson quoting "$PLANNER_QUOTING_CASES" --argjson v2only "$PLANNER_V2_ONLY_DENY_CASES" --argjson allowok "$PLANNER_ALLOW_CASES" --argjson inject "$PLANNER_INJECTION_CASES" '
    . as $spec
    | def v2($c): [$spec.toolsSettings.shell.allowedCommands[] | select(. as $r | $c | test("\\A(" + $r + ")\\z"))] | length > 0;
    ([$spec.permissions.rules[] | select(.capability == "shell" and .effect == "allow") | .match[]?]) as $allow
    | ($allow[] | gsub("\\*"; "x") | select(v2(.) | not) | "V2 should allow: \(.)"),
      ($allowok[] | select(v2(.) | not) | "V2 should allow: \(.)"),
      ($deny[] | select(v2(.)) | "V2 should deny: \(.)"),
      ($quoting[] | select(v2(.)) | "V2 should deny: \(.)"),
      ($v2only[] | select(v2(.)) | "V2 should deny: \(.)"),
      ($inject[] | select(v2(.)) | "V2 should deny: \(.)")
  ' "$PLANNER" 2>&1)"
  if [ -z "$planner_v2" ]; then
    pass "blue-planner V2 shell regexes accept every V3 allow form and reject the write, --output, quoting, redirection, substitution, and zsh process substitution and glob qualifier cases"
  else
    fail "blue-planner V2 shell regexes accept every V3 allow form and reject the write, --output, quoting, redirection, substitution, and zsh process substitution and glob qualifier cases" "$planner_v2"
  fi

  # Both agents run the same agentSpawn hook, in the V3 array form, with the URL read from an env var.
  if jq -e -s '(.[0].hooks == .[1].hooks) and ((.[0].hooks // []) | length == 1) and (.[0].hooks[0].trigger == "agentSpawn") and (.[0].hooks[0].action.type == "command") and (.[0].hooks[0].action.command | contains("${BLUE_STEERING_URL}"))' agents/blue.json agents/blue-planner.json >/dev/null 2>&1; then
    pass "blue and blue-planner have the same agentSpawn hook with the URL from an env var"
  else
    fail "blue and blue-planner have the same agentSpawn hook with the URL from an env var" "hooks must be one identical agentSpawn command hook that uses \${BLUE_STEERING_URL}"
  fi

  # (i) Neither agent has a literal http(s) URL beyond the ones in the shared MCP fragments.
  known_urls="$(cat agents/src/fragments/mcp/*.json | grep -oE 'https?://[^"\\ ,]+' | LC_ALL=C sort -u)"
  stray=""
  for file in $PLAIN_AGENTS; do
    while IFS= read -r url; do
      [ -n "$url" ] || continue
      printf '%s\n' "$known_urls" | grep -qxF -- "$url" || stray+="$file: literal URL $url is not in the shared MCP fragments"$'\n'
    done < <(jq -c . "$file" | grep -oE 'https?://[^"\\ ,]+' | LC_ALL=C sort -u)
  done
  if [ -z "$stray" ]; then
    pass "blue and blue-planner have no literal URL outside the shared MCP entries"
  else
    fail "blue and blue-planner have no literal URL outside the shared MCP entries" "${stray%$'\n'}"
  fi
fi

# (j) The named-tools check also covers the two read-only triage agents.
check_named_mcp "$FLAKY" "flaky triage agent"
check_named_mcp "$RENOVATE" "renovate triage agent"
check_named_mcp "$RELEASE" "release review agent"
SUPPORT_TRIAGE=agents/blue-kc-support-triage.json
INVESTIGATOR=agents/blue-kc-support-investigator.json
VERIFIER=agents/blue-kc-triage-verifier.json
check_named_mcp "$SUPPORT_TRIAGE" "support triage agent"
check_named_mcp "$INVESTIGATOR" "support investigator"
check_named_mcp "$VERIFIER" "triage verifier"
PRIORITY=agents/blue-kc-priority.json
SRE=agents/blue-kc-sre-investigator.json
check_named_mcp "$SRE" "SRE investigator"
check_named_mcp "$PRIORITY" "priority agent"

# (k) The read-only triage, priority, and release review agents deny the KiroCrew tools in V3 (KiroCrew may
# still add its own tools to a spawn_run agent, so the smoke test in README.md is the real check).
for spec in "$FLAKY" "$RENOVATE" "$RELEASE" "$SUPPORT_TRIAGE" "$INVESTIGATOR" "$VERIFIER" "$PRIORITY" "$SRE"; do
  if jq -e '[.permissions.rules[]? | select(.capability == "mcp" and .effect == "deny" and ((.match // []) | index("kirocrew-core/*")) and ((.match // []) | index("kirocrew-cron/*")) and ((.exclude // []) | length == 0))] | length == 1' "$spec" >/dev/null 2>&1; then
    pass "$spec denies kirocrew-core/* and kirocrew-cron/* in V3"
  else
    fail "$spec denies kirocrew-core/* and kirocrew-cron/* in V3" "expected one V3 mcp deny with no exclude that matches kirocrew-core/* and kirocrew-cron/*"
  fi
done

# (l) Every agents/blue-kc-*.json other than the orchestrator is in the orchestrator's
# crew.availableAgents and crew.trustedAgents.
crew_missing=""
for file in agents/blue-kc-*.json; do
  name="$(basename "$file" .json)"
  [ "$name" = "blue-kc-orchestrator" ] && continue
  for list in availableAgents trustedAgents; do
    jq -e --arg n "$name" --arg l "$list" '(.toolsSettings.crew[$l] // []) | index($n) != null' agents/blue-kc-orchestrator.json >/dev/null 2>&1 \
      || crew_missing+="$name is not in blue-kc-orchestrator crew.$list"$'\n'
  done
done
if [ -z "$crew_missing" ]; then
  pass "every blue-kc agent is in the orchestrator's crew.availableAgents and crew.trustedAgents"
else
  fail "every blue-kc agent is in the orchestrator's crew.availableAgents and crew.trustedAgents" "${crew_missing%$'\n'}"
fi

# (support triage agents) The support triage agent, the support investigator, and the triage verifier are
# read-only: the orchestrator does every Jira write. The triage agent and the verifier have no shell, the
# investigator runs only `kubectl --context <ctx> -n <ns> get <kind>`, and none of them can write a file.
# Each reads only its skill folders (the investigator also one file of the priority skill), names each MCP
# tool it uses, lists no Atlassian write tool, and has a fixed list of GitHub tools. Values are synthetic.
SUPPORT_NO_SHELL_CASES='[
  "echo hi",
  "cat x",
  "kubectl --context ctx-a -n ns-a get pods",
  "gh api repos/o/r",
  "git status"
]'
check_forbidden_tools "$SUPPORT_TRIAGE" "support triage agent"
check_no_shell "$SUPPORT_TRIAGE" "support triage agent" "$SUPPORT_NO_SHELL_CASES"
check_no_write "$SUPPORT_TRIAGE" "support triage agent"
check_forbidden_tools "$VERIFIER" "triage verifier"
check_no_shell "$VERIFIER" "triage verifier" "$SUPPORT_NO_SHELL_CASES"
check_no_write "$VERIFIER" "triage verifier"
check_forbidden_tools "$INVESTIGATOR" "support investigator" shell
check_no_write "$INVESTIGATOR" "support investigator"

check_skill_reads "$SUPPORT_TRIAGE" "blue-support-triage" "support triage agent"
check_skill_reads "$INVESTIGATOR" "blue-support-triage sumo" "support investigator" \
  "~/.agents/skills/blue-priority/references/release-table.md"
check_skill_reads "$VERIFIER" "blue-support-triage blue-priority" "triage verifier"

# No Atlassian write tool in V2 tools, V2 allowedTools, or the V3 mcp allow list.
ATLASSIAN_WRITE_TOOLS='["createJiraIssue", "editJiraIssue", "addOrEditJiraIssueComment", "addCommentToJiraIssue",
  "transitionJiraIssue", "createJiraIssueLink", "executeWrite", "executeDestructive", "createConfluenceContent",
  "updateConfluenceContent"]'
for spec in "$SUPPORT_TRIAGE" "$INVESTIGATOR" "$VERIFIER" "$PRIORITY" "$SRE"; do
  writes="$(jq -r --argjson w "$ATLASSIAN_WRITE_TOOLS" '
    [(.tools[]?, .allowedTools[]?, (.permissions.rules[]? | select(.capability == "mcp" and .effect == "allow") | .match[]?))
     | strings | select(startswith("@atlassian/") or startswith("atlassian/")) | sub("^@?atlassian/"; "")
     | select(. as $t | $w | index($t))] | unique | join(", ")' "$spec" 2>&1)"
  if [ -z "$writes" ]; then
    pass "$spec lists no Atlassian write tool in V2 or the V3 mcp allow list"
  else
    fail "$spec lists no Atlassian write tool in V2 or the V3 mcp allow list" "lists: $writes"
  fi
done

# check_server_tools <spec> <label> <server> <server name> <tools JSON>: V2 tools, V2 allowedTools, the V3 mcp
# allow list, and the exclude of the V3 <server>/* deny each name exactly these tools of that server.
check_server_tools() {
  local spec="$1" label="$2" server="$3" server_name="$4" want="$5" problems count
  count="$(jq -n --argjson w "$want" '$w | length')"
  problems="$(jq -r --argjson want "$want" --arg s "$server" '
    ($want | sort) as $w
    | {"V2 tools": [.tools[]? | strings | select(startswith("@\($s)/")) | ltrimstr("@\($s)/")],
       "V2 allowedTools": [.allowedTools[]? | strings | select(startswith("@\($s)/")) | ltrimstr("@\($s)/")],
       "the V3 mcp allow list": [.permissions.rules[]? | select(.capability == "mcp" and .effect == "allow") | .match[]? | select(startswith("\($s)/")) | ltrimstr("\($s)/")],
       "the V3 \($s)/* deny exclude": [.permissions.rules[]? | select(.capability == "mcp" and .effect == "deny" and .match == ["\($s)/*"]) | .exclude[]? | ltrimstr("\($s)/")]}
    | to_entries[] | select((.value | sort) != $w) | "\(.key) names \(.value | sort), expected \($w)"' "$spec" 2>&1)"
  if [ -z "$problems" ]; then
    pass "$label names exactly its $count $server_name tools in V2 and V3"
  else
    fail "$label names exactly its $count $server_name tools in V2 and V3" "$problems"
  fi
}
check_server_tools "$SUPPORT_TRIAGE" "support triage agent" github GitHub '[]'
check_server_tools "$INVESTIGATOR" "support investigator" github GitHub '["get_commit", "get_file_contents", "list_branches",
  "list_commits", "pull_request_read", "search_code", "search_pull_requests"]'
check_server_tools "$VERIFIER" "triage verifier" github GitHub '["get_commit", "get_file_contents", "list_branches", "list_commits"]'
# The three support triage agents name seven Atlassian read tools: not `executeRead` or `discover`, which no step
# uses and which reach every product the shared OAuth scopes cover. The other read-only agents keep nine.
SUPPORT_ATLASSIAN_TOOLS='["atlassianUserInfo", "getAccessibleAtlassianResources", "getConfluenceContent", "getJiraIssue",
  "listJiraIssueComments", "searchConfluence", "searchJiraIssuesUsingJql"]'
for spec_label in "$SUPPORT_TRIAGE:support triage agent" "$INVESTIGATOR:support investigator" "$VERIFIER:triage verifier"; do
  check_server_tools "${spec_label%%:*}" "${spec_label#*:}" atlassian Atlassian "$SUPPORT_ATLASSIAN_TOOLS"
done

# (priority agent) The priority agent is read-only: no shell, no write, six Atlassian read tools (the support
# triage agents' seven without getConfluenceContent), and one GitHub tool, get_file_contents, for the deploy list folder (V3 can't limit
# its arguments, so the prompt and the verifier limit the repo and path). It reads only the blue-priority skill
# folder and the config folder of the blue-support-triage skill, not that skill's SKILL.md or references.
check_forbidden_tools "$PRIORITY" "priority agent"
check_no_shell "$PRIORITY" "priority agent" "$SUPPORT_NO_SHELL_CASES"
check_no_write "$PRIORITY" "priority agent"
check_skill_reads "$PRIORITY" "blue-priority" "priority agent" "~/.agents/skills/blue-support-triage/config/**"
check_server_tools "$PRIORITY" "priority agent" github GitHub '["get_file_contents"]'
# The priority agent reads no page body, so it names the six without getConfluenceContent.
PRIORITY_ATLASSIAN_TOOLS='["atlassianUserInfo", "getAccessibleAtlassianResources", "getJiraIssue", "listJiraIssueComments",
  "searchConfluence", "searchJiraIssuesUsingJql"]'
check_server_tools "$PRIORITY" "priority agent" atlassian Atlassian "$PRIORITY_ATLASSIAN_TOOLS"

# (SRE investigator) The SRE alert investigator is read-only: no shell, no write, and no Atlassian write tool.
# It reads only the sumo skill folder, and names exactly 7 GitHub, 7 Atlassian, 8 Grafana, and 4 Sumo tools
# (no `sumo_find_errors`). It has no AWS server: the read-only AWS server has no command tool, so a check for
# one would have nothing to name. blue-kc-orchestrator does every Slack post and Jira write.
check_forbidden_tools "$SRE" "SRE investigator"
check_no_shell "$SRE" "SRE investigator" "$SUPPORT_NO_SHELL_CASES"
check_no_write "$SRE" "SRE investigator"
check_skill_reads "$SRE" "sumo" "SRE investigator"
check_server_tools "$SRE" "SRE investigator" github GitHub '["get_commit", "get_file_contents", "list_branches",
  "list_commits", "pull_request_read", "search_code", "search_pull_requests"]'
check_server_tools "$SRE" "SRE investigator" atlassian Atlassian "$SUPPORT_ATLASSIAN_TOOLS"
check_server_tools "$SRE" "SRE investigator" grafana Grafana '["alerting_rules_read", "get_dashboard_panel_queries",
  "get_dashboard_summary", "list_datasources", "list_prometheus_label_values", "list_prometheus_metric_names",
  "query_prometheus", "search_dashboards"]'
check_server_tools "$SRE" "SRE investigator" sumo-mcp-readonly Sumo '["sumo_cancel_search", "sumo_get_search_status",
  "sumo_search_correlation_id", "sumo_search_logs"]'
if jq -e '(.mcpServers | keys) == ["atlassian", "github", "grafana", "sumo-mcp-readonly"]' "$SRE" >/dev/null 2>&1; then
  pass "SRE investigator lists exactly the atlassian, github, grafana, and sumo-mcp-readonly MCP servers (no AWS server)"
else
  fail "SRE investigator lists exactly the atlassian, github, grafana, and sumo-mcp-readonly MCP servers (no AWS server)" "mcpServers keys: $(jq -c '.mcpServers | keys' "$SRE" 2>&1)"
fi

# The investigator's shell: the V2 regex is the real gate. It fixes every word, so it refuses every case in
# INVESTIGATOR_DENY_CASES (the prod cases further down are V3 only).
# V3 is a defence in depth backstop, not a complete gate: its `*` can absorb words, so it refuses by pattern
# and may still have gaps. Its allow is `kubectl --context * -n * get *`, and it refuses:
# - shape: more than three words before ` get ` (`kubectl --context * * * * get *`), every kind but the seven,
#   each alone or with exactly `-o wide` or `-o name`, and a second `get`;
# - other verbs: logs, exec, describe, port-forward, proxy, attach, debug, delete, create, config, apply, patch,
#   edit, replace, scale, drain, cordon, label, annotate, auth, run, cp, rollout, set, taint, expose, certificate;
# - comments and whitespace tricks: `#`, a tab, a vertical tab, a form feed, two spaces in a row, and the
#   metacharacters, newlines, and `..`;
# - output formats before or after `get`: any `-o` before ` get `, `-o yaml`, `-o json`, `-oyaml`, `-ojson`,
#   `--output`, any `=`, a second `-o`, template, jsonpath, and custom-columns;
# - connection options: -s, -v, -f, -k, -l, -L, -A, -R, -w, a second long option, and the long options it names;
# - secret and configmap words (lower, upper, and capitalized case only), and prod words: a context or namespace
#   with `prod`, `Prod`, or `PROD` right after a separator (`nonprod` still passes, so the config's regression
#   context does).
# Many cases match more than one V3 deny. Each group has at least one case that only its own deny refuses
# (the comments next to them say which). Whether KiroCrew anchors the V2 regexes is unconfirmed. The config's
# regression context and first namespace are an allow case, read at run time.
INVESTIGATOR_REGRESSION_CASE="$(jq -r '"kubectl --context \(.regression_env.context) -n \(.regression_env.namespaces[0]) get pods -o wide"' \
  "${TRIAGE_CONFIG:-skills/blue-support-triage/config/blue-triage.json}")"
INVESTIGATOR_ALLOW_CASES="$(jq -n --arg r "$INVESTIGATOR_REGRESSION_CASE" '[
  "kubectl --context ctx-a -n ns-a get pods -o wide",
  "kubectl --context ctx-a -n ns-a get pods",
  "kubectl --context ctx-a -n ns-a get deployments",
  "kubectl --context ctx-a -n ns-a get replicasets",
  "kubectl --context ctx-a -n ns-a get statefulsets",
  "kubectl --context ctx-a -n ns-a get events",
  "kubectl --context ctx-a -n ns-a get helmreleases -o name",
  "kubectl --context ctx-a -n ns-a get kustomizations",
  "kubectl --context prof-a@ctx-b/src-a/ns-a -n ns.a get pods",
  "kubectl --context ctx-nonprod-a -n ns-a get pods",
  $r
]')"
INVESTIGATOR_DENY_CASES="$(jq -n --arg u "https" '[
  "kubectl --context ctx-a -n ns-a get secrets",
  "kubectl --context ctx-a -n ns-a get configmaps",
  "kubectl --context ctx-a -n ns-a get SECRETS",
  "kubectl --context ctx-a -n ns-a logs p",
  "kubectl --context ctx-a -n ns-a exec p -- sh",
  "kubectl --context ctx-a -n ns-a describe pod p",
  "kubectl --context ctx-a -n ns-a get pods -o yaml",
  "kubectl --context ctx-a -n ns-a get pods -o json",
  "kubectl --context ctx-a -n ns-a get pods -o kyaml",
  "kubectl --context ctx-a -n ns-a get pods --output json",
  "kubectl --context ctx-a -n ns-a get pods -o custom-columns=A:.a",
  "kubectl --context ctx-a -n ns-a get pods -o go-template-file=x",
  "kubectl --context ctx-a -n ns-a get pods -A",
  "kubectl --context ctx-a -s \($u)://x --insecure-skip-tls-verify -n ns-a get pods",
  "kubectl --context ctx-a -n ns-a get nodes",
  "kubectl --context ctx-a -n ns-a get pods,secrets",
  "kubectl --context ctx-a -n ns-a get pods p1",
  "kubectl get pods",
  "kubectl --context ctx-a/../b -n ns-a get pods",
  "kubectl --context ctx-a -n ns-a get pods; rm x",
  "kubectl --context ctx-a -n ns-a get pods $(id)",
  "kubectl --context ctx-a -n ns-a get pods `id`",
  "kubectl --context ctx-a -n ns-a get pods <(id)",
  "kubectl --context ctx-a -n ns-a get pods\nid",
  "kubectl --context ctx-a -n ns-a delete deployments app-a get deployments",
  "kubectl --context ctx-a delete namespace ns-a get pods",
  "kubectl --context ctx-a -n ns-a create token default # get pods",
  "kubectl --context ctx-a config set clusters.c.server \($u)://x # get pods",
  "kubectl --context ctx-a -n ns-a\tget\tsEcrets\t-o\tyaml # get pods",
  "kubectl --context ctx-a -n ns-a get pods  -o yaml",
  "kubectl --context ctx-a -o kyaml -n ns-a get helmreleases",
  "kubectl --context ctx-a -o YAML -n ns-a get pods",
  "kubectl --context ctx-a -o JSON -n ns-a get pods",
  "kubectl --context ctx-a -n\tprod-x get pods",
  "kubectl --context ctx-a -n ns-a top pod get pods",
  "kubectl --context ctx-a -n #a get pods",
  "kubectl --context ctx-a -n ns-a\tx get pods",
  "kubectl --context ctx-a -n ns-a\u000bx get pods",
  "kubectl --context ctx-a -n ns-a\u000cx get pods",
  "kubectl --context ctx-a -n -okyaml get pods",
  "kubectl --context ctx-a -n -oYAML get pods",
  "aws s3 cp a b",
  "gh api -X POST x",
  "echo hi"
] + ([
  "logs p", "exec p --", "describe pod p", "get secrets", "get configmaps", "get SECRETS get", "get Secrets get",
  "get CONFIGMAPS get", "get ConfigMaps get", "get Configmaps get", "-o yaml", "-o json", "-oyaml", "-ojson",
  "-o=yaml", "-o=json", "-ocustom-columns=A:.a", "-o custom-columns", "-o jsonpath", "-o go-template", "-v=9",
  "--user=u", "--cluster=c", "--user u", "-o wide -o name", "get get", "-s x", "-v 9", "-f x", "-k x", "-l a",
  "-L a", "-A", "-R", "-w", "--output=json", "port-forward p 1", "proxy", "attach p", "debug p", "--kubeconfig x",
  "--token x", "--as x", "--server x", "--raw x", ";id", "|id", "&id", ">x", "<x", "$X", "`id", "\nid", "\rid",
  "(x", ")x", "{x", "}x", "\u0027x", "\"x", "\\x", "/../x", "-n ns_prod", "-n ns.prod", "-n ns/prod", "-n ns@prod",
  "-n ns:prod", "-n prod", "-n ns-PROD"
] | map("kubectl --context ctx-a \(.) -n ns-a get pods"))')"
# V2 can't refuse a well-formed prod context or namespace (it can't pin the context without publishing it), so
# these are V3-only deny cases.
INVESTIGATOR_V3_DENY_CASES='[
  "kubectl --context ctx-prod-a -n ns-a get pods",
  "kubectl --context ctx-a -n ns-prod-a get pods",
  "kubectl --context ctx-a -n ns-PROD-a get pods -o wide",
  "kubectl --context ctx-Prod-a -n ns-a get pods",
  "kubectl --context ctx-a -n ns-Prod-a get pods",
  "kubectl --context ctx-PROD-a -n ns-a get pods"
]'
# Cases that only one V3 deny refuses, so dropping that deny fails the check: `top pod` (more than three
# words before get), `-n #a` (`#`), `ns-a<TAB>x` (tab), the vertical tab and form feed forms, `-n -okyaml` and
# `-n -oYAML` (`-o` before get), and `ctx-Prod-a` and `ns-Prod-a` (the `Prod` forms). The verb denies are a
# second layer: every verb case is also refused by the word count or the missing ` -n `.
check_shell_rules "$INVESTIGATOR" "$INVESTIGATOR_ALLOW_CASES" "$INVESTIGATOR_DENY_CASES" \
  "support investigator runs only kubectl get of seven kinds" "$INVESTIGATOR_V3_DENY_CASES"

# V3 `*` absorbs words, so a missing -n, a word that ends in `.`, and an extra word are denied by V2 only.
investigator_v2_leaks="$(jq -r '
  ["kubectl --context ctx-a get pods", "kubectl --context ctx. -n ns-a get pods", "kubectl --context ctx-a -n ns. get pods",
   "kubectl --context ctx-a -n ns-a get pods -o wide x", "kubectl --context ctx-a -n ns-a -n ns-b get pods"] as $cases
  | (.toolsSettings.shell.allowedCommands) as $rules
  | $cases[] | . as $c | select([$rules[] | select(. as $r | $c | test("\\A(" + $r + ")\\z"))] | length > 0)
' "$INVESTIGATOR" 2>&1)"
if [ -z "$investigator_v2_leaks" ]; then
  pass "support investigator V2 regex rejects a missing -n, a word that ends in a dot, and extra words"
else
  fail "support investigator V2 regex rejects a missing -n, a word that ends in a dot, and extra words" "V2 allows: $investigator_v2_leaks"
fi

check_prompt_verdicts blue-kc-support-triage '\b(?:SUPPORT_TRIAGE_[A-Z_]+|NO_UNTRIAGED_TICKETS)' \
  '["SUPPORT_TRIAGE_READY", "NO_UNTRIAGED_TICKETS", "SUPPORT_TRIAGE_FAILED"]' "support triage agent"
check_prompt_verdicts blue-kc-support-investigator '\bINVESTIGATION_[A-Z_]+' \
  '["INVESTIGATION_READY", "INVESTIGATION_FAILED"]' "support investigator"
check_prompt_verdicts blue-kc-triage-verifier '\b(?:TRIAGE|VERIFY|PRIORITY)_[A-Z_]+' \
  '["TRIAGE_VERIFIED", "TRIAGE_REJECTED", "VERIFY_FAILED", "PRIORITY_VERIFIED", "PRIORITY_REJECTED"]' "triage verifier"
check_prompt_verdicts blue-kc-priority '\bPRIORITY_[A-Z_]+' \
  '["PRIORITY_REPORT_READY", "PRIORITY_REPORT_FAILED"]' "priority agent"
check_prompt_verdicts blue-kc-sre-investigator '\bALERT_INVESTIGATION_[A-Z_]+' \
  '["ALERT_INVESTIGATION_READY", "ALERT_INVESTIGATION_FAILED"]' "SRE investigator"

# (m) No agent source has a prompt over PROMPT_MAX_CHARS characters, and every
# file://~/.kiro/prompts/<name>.md resource has a matching agents/prompts/<name>.md file.
# AGENT_SRC_DIR and PROMPT_DIR (defaults agents/src and agents/prompts) let the check run on a mutated copy.
AGENT_SRC_DIR="${AGENT_SRC_DIR:-agents/src}"
PROMPT_DIR="${PROMPT_DIR:-agents/prompts}"
long_prompts=""
missing_prompt_files=""
for file in "$AGENT_SRC_DIR"/*.json; do
  name="$(basename "$file" .json)"
  if ! length="$(jq -r '(.prompt // "") | length' "$file" 2>&1)"; then
    long_prompts+="$name: cannot read prompt length: $length"$'\n'
  elif [ "$length" -gt "$PROMPT_MAX_CHARS" ]; then
    long_prompts+="$name: prompt is $length characters, over $PROMPT_MAX_CHARS (move it to $PROMPT_DIR/$name.md)"$'\n'
  fi
  while IFS= read -r prompt_file; do
    [ -f "$PROMPT_DIR/$prompt_file" ] \
      || missing_prompt_files+="$name: resource file://~/.kiro/prompts/$prompt_file has no $PROMPT_DIR/$prompt_file"$'\n'
  done < <(jq -r '(.resources // [])[] | strings | select(startswith("file://~/.kiro/prompts/")) | ltrimstr("file://~/.kiro/prompts/")' "$file" 2>/dev/null)
done
if [ -z "$long_prompts" ]; then
  pass "no agent source has a prompt over $PROMPT_MAX_CHARS characters"
else
  fail "no agent source has a prompt over $PROMPT_MAX_CHARS characters" "${long_prompts%$'\n'}"
fi
if [ -z "$missing_prompt_files" ]; then
  pass "every file://~/.kiro/prompts/<name>.md resource has a matching $PROMPT_DIR/<name>.md"
else
  fail "every file://~/.kiro/prompts/<name>.md resource has a matching $PROMPT_DIR/<name>.md" "${missing_prompt_files%$'\n'}"
fi

# (n) The CI watch stays wired together: the pipeline prompt names the cron script and the three cron tools,
# no prompt or doc names a removed monitor tool, install.sh installs crons, and the script exists.
# PROMPT_DIR, DOCS_DIR, CRON_DIR and INSTALL_SCRIPT (defaults agents/prompts, docs, crons, install.sh) let the
# check run on a mutated copy.
DOCS_DIR="${DOCS_DIR:-docs}"
CRON_DIR="${CRON_DIR:-crons}"
INSTALL_SCRIPT="${INSTALL_SCRIPT:-install.sh}"
ci_watch_problems=""
for anchor in 'ci_watch.py:run' 'cron_add' 'cron_list' 'cron_remove'; do
  grep -qF -- "$anchor" "$PROMPT_DIR/blue-kc-pipeline.md" 2>/dev/null \
    || ci_watch_problems+="$PROMPT_DIR/blue-kc-pipeline.md does not name $anchor"$'\n'
done
removed_tools="$(grep -rnE 'monitor_(watch|inspect|update|stop)' "$PROMPT_DIR" "$DOCS_DIR" 2>/dev/null || true)"
[ -z "$removed_tools" ] || ci_watch_problems+="removed monitor tool still named:"$'\n'"$removed_tools"$'\n'
grep -qF -- 'crew/crons' "$INSTALL_SCRIPT" 2>/dev/null || ci_watch_problems+="$INSTALL_SCRIPT does not name crew/crons"$'\n'
[ -f "$CRON_DIR/ci_watch.py" ] || ci_watch_problems+="$CRON_DIR/ci_watch.py is missing"$'\n'
if [ -z "$ci_watch_problems" ]; then
  pass "the CI watch cron is wired: pipeline anchors, no monitor_* tool names, install.sh, and $CRON_DIR/ci_watch.py"
else
  fail "the CI watch cron is wired: pipeline anchors, no monitor_* tool names, install.sh, and $CRON_DIR/ci_watch.py" "${ci_watch_problems%$'\n'}"
fi

# (o) Nothing that runs Python names the system interpreter /usr/bin/python3: the project's Python comes from
# mise and .python-version. The check covers mise.toml, .pre-commit-config.yaml and the agent sources, and
# requires .python-version. A deny example in this script or in a prompt doesn't count. MISE_TOML,
# PRECOMMIT_CONFIG, PYTHON_VERSION_FILE and AGENT_SRC_DIR (defaults mise.toml, .pre-commit-config.yaml,
# .python-version and agents/src) let the check run on a mutated copy.
MISE_TOML="${MISE_TOML:-mise.toml}"
PRECOMMIT_CONFIG="${PRECOMMIT_CONFIG:-.pre-commit-config.yaml}"
PYTHON_VERSION_FILE="${PYTHON_VERSION_FILE:-.python-version}"
AGENT_SRC_DIR="${AGENT_SRC_DIR:-agents/src}"
system_python_problems=""
[ -s "$PYTHON_VERSION_FILE" ] || system_python_problems+="$PYTHON_VERSION_FILE is missing or empty"$'\n'
system_python_hits="$(grep -n -F -- '/usr/bin/python3' "$MISE_TOML" "$PRECOMMIT_CONFIG" "$AGENT_SRC_DIR"/*.json 2>/dev/null || true)"
[ -z "$system_python_hits" ] || system_python_problems+="/usr/bin/python3 is named:"$'\n'"$system_python_hits"$'\n'
if [ -z "$system_python_problems" ]; then
  pass "no /usr/bin/python3 in $MISE_TOML, $PRECOMMIT_CONFIG or $AGENT_SRC_DIR, and $PYTHON_VERSION_FILE exists"
else
  fail "no /usr/bin/python3 in $MISE_TOML, $PRECOMMIT_CONFIG or $AGENT_SRC_DIR, and $PYTHON_VERSION_FILE exists" "${system_python_problems%$'\n'}"
fi

# The test quality rules must stay wired together: the steering sections, and the dev, reviewer, and pipeline anchors that point at them.
# STEERING_DIR (default steering) lets the check run on a mutated copy, like AGENT_SRC_DIR and PROMPT_DIR.
STEERING_DIR="${STEERING_DIR:-steering}"
missing_quality=""
for heading in "## Test Quality" "## Mutation Check"; do
  grep -qxF "$heading" "$STEERING_DIR/tests.md" 2>/dev/null \
    || missing_quality+="$STEERING_DIR/tests.md has no '$heading' heading"$'\n'
done
grep -qF "Mutation Check" "$PROMPT_DIR/blue-kc-dev.md" 2>/dev/null \
  || missing_quality+="$PROMPT_DIR/blue-kc-dev.md has no 'Mutation Check' anchor"$'\n'
for anchor in 'not checked (cap)' 'not checked (no mutable code)' 'only when the round made 5 mutants' '--untracked-files=no'; do
  grep -qF -- "$anchor" "$STEERING_DIR/tests.md" 2>/dev/null \
    || missing_quality+="$STEERING_DIR/tests.md has no '$anchor' anchor"$'\n'
done
grep -qF -- '--untracked-files=no' "$PROMPT_DIR/blue-kc-dev.md" 2>/dev/null \
  || missing_quality+="$PROMPT_DIR/blue-kc-dev.md has no '--untracked-files=no' anchor"$'\n'
for anchor in "Test Quality" "Mutation Check" 'not checked (cap)' 'not checked (no mutable code)' 'only when the round made 5 mutants'; do
  grep -qF -- "$anchor" "$PROMPT_DIR/blue-kc-reviewer.md" 2>/dev/null \
    || missing_quality+="$PROMPT_DIR/blue-kc-reviewer.md has no '$anchor' anchor"$'\n'
done
grep -qF "mutation check table" "$PROMPT_DIR/blue-kc-pipeline.md" 2>/dev/null \
  || missing_quality+="$PROMPT_DIR/blue-kc-pipeline.md has no 'mutation check table' anchor"$'\n'
# An entry is file:line, the line's code text, and the reason, and approval attaches to the code text, not the number, so the
# 'code text' anchor must stay in every file that writes, checks, matches, or publishes an entry.
for file in "$STEERING_DIR/tests.md" "$PROMPT_DIR/blue-kc-dev.md" "$PROMPT_DIR/blue-kc-test.md" "$PROMPT_DIR/blue-kc-pipeline.md" "$PROMPT_DIR/blue-kc-reviewer.md" "$PROMPT_DIR/blue-kc-publisher.md" "$PROMPT_DIR/blue-kc-ci-reviewer.md"; do
  for anchor in "Uncoverable lines" "code text"; do
    grep -qF -- "$anchor" "$file" 2>/dev/null \
      || missing_quality+="$file has no '$anchor' anchor"$'\n'
  done
done
# Only lines the user approved are left out of the coverage requirement: the stages that apply that rule must say so.
for file in "$STEERING_DIR/tests.md" "$PROMPT_DIR/blue-kc-pipeline.md" "$PROMPT_DIR/blue-kc-test.md" "$PROMPT_DIR/blue-kc-ci-reviewer.md" "$PROMPT_DIR/blue-kc-publisher.md"; do
  grep -qF -- "approved by the user" "$file" 2>/dev/null \
    || missing_quality+="$file has no 'approved by the user' anchor"$'\n'
done
if [ -z "$missing_quality" ]; then
  pass "test quality rules are wired into steering, dev, reviewer, and pipeline"
else
  fail "test quality rules are wired into steering, dev, reviewer, and pipeline" "${missing_quality%$'\n'}"
fi

# Planner questions are shown as clickable cards: the planner prompt names the question fields, and the pipeline names the tool and the fallback.
planner_question_problems=""
for anchor in 'badge' '2 to 6 answer choices' '(recommended)' 'at most 10 questions' 'cards of up to 4' 'the 10 that block you most' 'Never add a "custom answer"'; do
  grep -qF -- "$anchor" "$PROMPT_DIR/blue-kc-planner.md" 2>/dev/null \
    || planner_question_problems+="$PROMPT_DIR/blue-kc-planner.md has no '$anchor' anchor"$'\n'
done
for anchor in '`ask_question`' '[OPTIONS:' 'multiSelect' 'free-text field' '`header`' '`options[].label`' '`options[].description`' 'Keep the `(recommended)` mark' 'Show at most 10 questions per round' 'cards of up to 4 questions' 'replied in chat' "read that message as the answer and don't ask again"; do
  grep -qF -- "$anchor" "$PROMPT_DIR/blue-kc-pipeline.md" 2>/dev/null \
    || planner_question_problems+="$PROMPT_DIR/blue-kc-pipeline.md has no '$anchor' anchor"$'\n'
done
grep -qF -- 'Planner Questions' "$PROMPT_DIR/blue-kc-orchestrator.md" 2>/dev/null \
  || planner_question_problems+="$PROMPT_DIR/blue-kc-orchestrator.md has no 'Planner Questions' pointer"$'\n'
if [ -z "$planner_question_problems" ]; then
  pass "planner questions are wired as question cards: planner format, pipeline ask_question and [OPTIONS: fallback, orchestrator pointer"
else
  fail "planner questions are wired as question cards: planner format, pipeline ask_question and [OPTIONS: fallback, orchestrator pointer" "${planner_question_problems%$'\n'}"
fi

# The support triage checks below cover the public triage skills and their anonymized config: the
# public-data shape check, the config schema check, the release pattern check, the private config path
# check, and the patient data and marker anchor check. TRIAGE_CONFIG (default
# skills/blue-support-triage/config/blue-triage.json) points the shape, schema, and pattern checks at a copy,
# and TRIAGE_SKILL_DIRS (default the two skill folders) and STEERING_DIR point the shape, private path, and
# anchor checks at copies. Each check also runs on built-in fixtures in a temp folder, so a check that stops
# catching its mutant fails. Everything here runs on bash 3.2 (no mapfile, no associative arrays).
TRIAGE_CONFIG="${TRIAGE_CONFIG:-skills/blue-support-triage/config/blue-triage.json}"
read -r -a TRIAGE_SKILL_DIRS <<<"${TRIAGE_SKILL_DIRS:-skills/blue-support-triage skills/blue-priority}"
TRIAGE_TMP="$(mktemp -d)"
trap 'rm -rf "$TRIAGE_TMP"' EXIT

# The only hostname the triage files may name. example.invalid is allowed only as an email domain.
TRIAGE_HOSTS='hbuco.atlassian.net'
# Top-level domains the hostname scan looks for. File names such as SKILL.md or 2611-b.txt and config
# paths such as groups.dev don't end in one of these, so they aren't read as hostnames.
TRIAGE_TLDS='com|net|org|io|gov|us|edu|co|internal|local|cloud|app'
# The 50 US states, then the federal district and the territories (a public list).
US_STATES='Alabama|Alaska|Arizona|Arkansas|California|Colorado|Connecticut|Delaware|Florida|Georgia|Hawaii|Idaho|Illinois|Indiana|Iowa|Kansas|Kentucky|Louisiana|Maine|Maryland|Massachusetts|Michigan|Minnesota|Mississippi|Missouri|Montana|Nebraska|Nevada|New Hampshire|New Jersey|New Mexico|New York|North Carolina|North Dakota|Ohio|Oklahoma|Oregon|Pennsylvania|Rhode Island|South Carolina|South Dakota|Tennessee|Texas|Utah|Vermont|Virginia|Washington|West Virginia|Wisconsin|Wyoming|District of Columbia|Puerto Rico|Guam|American Samoa|Northern Mariana Islands|U\.S\. Virgin Islands|Virgin Islands'
# The public product names, and the generic release review name in priority.exclude_summary_prefixes, that
# may stand as two capitalized words in the config. The schema check limits the prefixes to that name.
TRIAGE_PRODUCTS=('PMP InterConnect' 'NarxCare/SafeScripts+' 'Justice Involved' 'Customer Connect' 'Gateway' 'Release Review')

# triage_shape_problems <config> <file>...: print one line per public-data problem in the config and the files.
# The ID values (.pages, .release_notes.folder_ids, .people[].account_id) are deleted before the config is
# scanned, because the config schema check validates their shapes. UUID-shaped text is removed from every file before the
# 12-digit number scan. In the config, the exact regression_env.context value may hold a profile shape, and
# the alias and Jira group name values may hold two capitalized words.
triage_shape_problems() {
  local config="$1" file text context words product
  shift
  context="$(jq -r '.regression_env.context // ""' "$config" 2>/dev/null)"
  for file in "$config" "$@"; do
    if [ "$file" = "$config" ]; then
      text="$(jq 'del(.pages[]?, .release_notes.folder_ids[]?, .people[]?.account_id)' "$file" 2>&1)" \
        || { echo "$file: not valid JSON"; continue; }
      [ -z "$context" ] || text="${text//"$context"/}"
    else
      text="$(cat "$file")"
    fi
    text="$(printf '%s\n' "$text" | sed -E 's/[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}//g')"
    printf '%s\n' "$text" | grep -oE '[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}' | grep -vE '@example\.invalid$' | sed "s|^|$file: email |"
    printf '%s\n' "$text" | grep -oE '[a-z0-9-]+@h[dp]-[a-z0-9-]+' | sed "s|^|$file: AWS profile shape |"
    printf '%s\n' "$text" | grep -nE '(^|[^0-9])[0-9]{12}([^0-9]|$)' | sed "s|^|$file: 12-digit number on line |"
    printf '%s\n' "$text" | grep -oiE '([a-z0-9-]+\.)+[a-z][a-z0-9-]*' | grep -iE "\.($TRIAGE_TLDS)\$" \
      | grep -vixE "$(printf '%s' "$TRIAGE_HOSTS" | sed 's/\./\\./g')" | sed "s|^|$file: hostname |"
    printf '%s\n' "$text" | grep -oE "(^|[^A-Za-z])($US_STATES)([^A-Za-z]|\$)" | sed "s|^|$file: US state name |"
    if [ "$file" = "$config" ]; then
      words="$(jq -r 'del(.people[]?.alias, .groups) | .. | strings' "$file")"
      for product in "${TRIAGE_PRODUCTS[@]}"; do words="${words//"$product"/}"; done
      printf '%s\n' "$words" | grep -oE '(^|[^A-Za-z])[A-Z][a-z]+ [A-Z][a-z]+([^A-Za-z]|$)' | sed "s|^|$file: two capitalized words |"
    fi
  done
}

# triage_files <dir>...: the files of the skill folders, one per line.
triage_files() { find "$@" -type f ! -name '.DS_Store' | LC_ALL=C sort; }

# (triage shape) The triage skills and their config hold no public-data shape: no email but @example.invalid,
# no AWS profile, no 12-digit number, no hostname but the one above, no US state or territory name, and in the
# config no two adjacent capitalized words outside the aliases, the group names, and the allowed names above.
# The config is scanned once, as TRIAGE_CONFIG, so the skill folder's own copy is left out of the file list.
# triage_skill_list prints the files to scan. A read loop fills the array, because mapfile needs bash 4.
triage_skill_list() { triage_files "${TRIAGE_SKILL_DIRS[@]}" | grep -vE '/config/blue-triage\.json$' | grep -vxF "$TRIAGE_CONFIG"; }
triage_skill_files=()
while IFS= read -r line; do triage_skill_files+=("$line"); done < <(triage_skill_list)
if [ "${#triage_skill_files[@]}" -eq 0 ]; then
  fail "triage shape check finds the skill files" "no files found under ${TRIAGE_SKILL_DIRS[*]}"
fi
shape="$(triage_shape_problems "$TRIAGE_CONFIG" ${triage_skill_files[@]+"${triage_skill_files[@]}"})"
if [ -z "$shape" ]; then
  pass "triage skills and config hold no email, profile, 12-digit number, hostname, state name, or person name shape"
else
  fail "triage skills and config hold no email, profile, 12-digit number, hostname, state name, or person name shape" "$shape"
fi

# Fixtures for the triage shape check: a copy of the real config with one change each. The email and profile values are
# synthetic and built at run time.
shape_fixture_problems=""
mkdir -p "$TRIAGE_TMP/shape"
printf 'a skill file\n' >"$TRIAGE_TMP/shape/skill.md"
shape_case() { # shape_case <pass|fail> <label> <jq filter> [<text appended to the skill file>]
  jq "$3" "$TRIAGE_CONFIG" >"$TRIAGE_TMP/shape/config.json"
  printf 'a skill file\n%s\n' "${4:-}" >"$TRIAGE_TMP/shape/skill.md"
  local out
  out="$(triage_shape_problems "$TRIAGE_TMP/shape/config.json" "$TRIAGE_TMP/shape/skill.md")"
  if [ "$1" = pass ] && [ -n "$out" ]; then shape_fixture_problems+="must pass: $2: $out"$'\n'; fi
  if [ "$1" = fail ] && [ -z "$out" ]; then shape_fixture_problems+="must fail: $2"$'\n'; fi
}
shape_case pass "12-digit page ID under pages" '.pages.requirements = "123456789012"'
shape_case pass "account ID with an all-digit UUID tail" '.people[0].account_id = "712020:00000000-0000-0000-0000-123456789012"'
shape_case pass "24-hex account ID" '.people[0].account_id = "0123456789abcdef01234567"'
shape_case fail "12-digit number in a note" '.note = "123456789012"'
shape_case fail "12-digit number in a skill file" '.' 'page 123456789012'
shape_case fail "person name in a note" '.note = "Jane Doe"'
shape_case fail "email outside example.invalid" ".note = \"x@\" + \"example.com\""
shape_case fail "prod profile string in a skill file" '.' "use ah-prod-x@""hp-x-developer"
shape_case fail "prod profile string in the config" ".note = \"ah-prod-x@\" + \"hp-x-developer\""
shape_case fail "hostname in a skill file" '.' 'see wiki.corp.internal'
shape_case fail "US state name in a skill file" '.' "the ${US_STATES%%|*} board"
shape_case fail "US territory name in a skill file" '.' 'the Puerto Rico board'
if [ -z "$shape_fixture_problems" ]; then
  pass "triage shape check passes its fixtures and fails its mutants"
else
  fail "triage shape check passes its fixtures and fails its mutants" "${shape_fixture_problems%$'\n'}"
fi

# The five Product and Feature option IDs, read from the table in steering/blue-jira.md.
PRODUCT_IDS_JSON="$(grep -oE '^\| [^|]+ \| `[0-9]+` \|$' "$STEERING_DIR/blue-jira.md" 2>/dev/null | grep -oE '[0-9]+' | jq -R . | jq -sc 'sort')"

# triage_schema_problems <config>: print one line per schema problem.
triage_schema_problems() {
  jq -r --argjson products "$PRODUCT_IDS_JSON" '
    def typed($p; $t): if (try (getpath($p) | type) catch "missing") != $t then "\($p | map(tostring) | join(".")) is not a \($t)" else empty end;
    def str($v): ($v | type) == "string";
    def matches($v; $re): str($v) and ($v | test($re));
    [
      typed(["schema_version"]; "number"), typed(["lookback_days"]; "number"), typed(["window"]; "number"),
      typed(["pages"]; "object"), typed(["pages", "requirements"]; "string"), typed(["pages", "extracts"]; "string"),
      typed(["release_notes", "folder_ids"]; "array"),
      typed(["release_management", "repo"]; "string"), typed(["release_management", "ref"]; "string"),
      typed(["release_management", "deploy_list_dir"]; "string"), typed(["release_management", "deploy_list_file_pattern"]; "string"),
      typed(["branch_pattern"]; "string"),
      typed(["groups", "blue"]; "string"), typed(["groups", "qa"]; "string"), typed(["groups", "dev"]; "string"),
      typed(["people"]; "array"), typed(["customer_classes"]; "array"),
      typed(["multi_customer_signals", "state_field"]; "string"), typed(["multi_customer_signals", "labels"]; "array"),
      typed(["product_repos"]; "object"),
      typed(["regression_env", "context"]; "string"), typed(["regression_env", "namespaces"]; "array"),
      typed(["regression_env", "flux_repo"]; "string"), typed(["regression_env", "tf_repo"]; "string"), typed(["regression_env", "config_repo"]; "string"),
      typed(["limits", "max_tickets"]; "number"), typed(["limits", "max_investigations"]; "number"),
      typed(["priority", "exclude_summary_prefixes"]; "array"),
      (if (.priority.exclude_summary_prefixes | type) == "array" and (.priority.exclude_summary_prefixes | length) == 0 then "priority.exclude_summary_prefixes is empty" else empty end),
      (.priority.exclude_summary_prefixes // [] | if type == "array" then .[] else empty end
        | if (type != "string") or (gsub("\\s"; "") == "") then "exclude_summary_prefixes entry \(tojson) is not a non-empty string"
          elif test("@") then "exclude_summary_prefixes entry \(tojson) holds an email shape"
          elif test("[0-9]{12}") then "exclude_summary_prefixes entry \(tojson) holds a 12-digit number"
          elif (gsub("Release Review"; "") | test("[A-Z][a-z]+ [A-Z][a-z]+")) then "exclude_summary_prefixes entry \(tojson) holds a name-shaped pair"
          else empty end),
      (.people // [] | .[] | select(str(.alias) and str(.role))
        | ({"Lead": "lead", "Product Member": "product", "QA Member": "qa", "Developer": "dev"}[.alias | sub(" [A-Z]$"; "")]) as $want
        | select($want != null and $want != .role) | "alias \(.alias | tojson) has role \(.role | tojson), expected \($want | tojson)"),
      (if .schema_version != 2 then "schema_version is not 2" else empty end),
      (if .window != 2 then "window is not 2" else empty end),
      (.lookback_days as $d | if ($d | type) != "number" then empty elif $d != ($d | floor) or $d < 1 or $d > 366 then "lookback_days is not an integer from 1 to 366" else empty end),
      (.people // [] | .[] | select(matches(.alias; "^(Lead|Product Member|QA Member|Developer) [A-Z]$") | not) | "alias \(.alias | tojson) is not <Role> <Letter>"),
      (.people // [] | [.[].alias] | if length != (unique | length) then "people[].alias is not unique" else empty end),
      (.people // [] | .[] | select(.role as $r | ["lead", "product", "qa", "dev"] | index([$r]) | not) | "role \(.role | tojson) is not lead, product, qa, or dev"),
      (.people // [] | .[] | select((matches(.account_id; "^[0-9a-f]{24}$") or matches(.account_id; "^[0-9]+:[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$")) | not) | "account_id \(.account_id | tojson) has the wrong shape"),
      (.pages // {} | to_entries[] | select(matches(.value; "^[0-9]+$") | not) | "pages.\(.key) is not a numeric string"),
      (.release_notes.folder_ids // [] | .[] | select(matches(.; "^[0-9]+$") | not) | "folder ID \(tojson) is not a numeric string"),
      (if matches(.release_management.repo; "^[a-z0-9-]+/[a-z0-9._-]+$") then empty else "release_management.repo is not <owner>/<repo>" end),
      (if .release_management.ref != "main" then "release_management.ref is not main" else empty end),
      (.release_management.deploy_list_dir as $d | if str($d) and (($d | startswith("/")) or ($d | contains(".."))) then "deploy_list_dir starts with / or holds .." else empty end),
      (.customer_classes // [] | .[] | select(.id as $i | ["national_pharmacy_chain", "federal_health_system", "state_agency", "other"] | index([$i]) | not) | "customer class id \(.id | tojson) is unknown"),
      (.customer_classes // [] | .[] | select(.rank as $r | ["priority", "standard"] | index([$r]) | not) | "customer class rank \(.rank | tojson) is not priority or standard"),
      ([paths | .[] | strings] | unique[] | select(. as $k | ["name", "display_name", "email", "title", "customer", "state"] | index([$k])) | "key \(tojson) is not allowed"),
      (if (.product_repos // {} | keys) != $products then "product_repos keys are not the option IDs \($products | join(", "))" else empty end),
      (.product_repos // {} | to_entries[] | select((.value | type) != "array") | "product_repos.\(.key) is not an array"),
      (if (.regression_env.context // "" | tostring | contains("nonprod")) then empty else "regression_env.context does not contain nonprod" end),
      (.priority.jira_writes as $w | if ["off", "dry-run", "on"] | index([$w]) then empty else "priority.jira_writes is not off, dry-run, or on" end),
      (.priority.max_jira_writes as $m | if ($m | type) == "number" and $m == ($m | floor) and $m >= 1 and $m <= 20 then empty else "priority.max_jira_writes is not an integer from 1 to 20" end),
      (if matches(.priority.jira_undefined.id; "^[0-9]+$") then empty else "priority.jira_undefined.id is not a numeric string" end),
      (.priority.jira_priority | if type == "object" then keys else null end | if . == ["1", "2", "3", "4", "5", "6", "7", "8"] then empty else "priority.jira_priority keys are not 1 to 8" end),
      (.priority.jira_priority // {} | if type == "object" then to_entries[] else empty end
        | select(.key as $k | ["4", "5", "6", "7", "8"] | index([$k])) | select(.value != null) | "priority.jira_priority.\(.key) is not null"),
      (.priority.jira_priority // {} | if type == "object" then to_entries[] else empty end
        | select(.key as $k | ["1", "2", "3"] | index([$k]))
        | select(.value | (type == "object" and matches(.id; "^[0-9]+$") and matches(.jira_name; "^[0-9] - [A-Z][a-z]+$")) | not)
        | "priority.jira_priority.\(.key) needs a numeric string id and a jira_name like \"1 - Critical\""),
      (if (try .priority.jira_priority["3"].when_new catch null) != "no" then "priority.jira_priority.3.when_new is not no" else empty end),
      ([.priority.jira_undefined.id, (.priority.jira_priority // {} | if type == "object" then .[] else empty end | select(type == "object") | .id)]
        | if length != (unique | length) then "priority.jira_undefined.id and the jira_priority ids are not distinct" else empty end)
    ] | .[]' "$1" 2>&1
}

# (triage schema) The triage config follows schema version 2.
if [ "$(printf '%s' "$PRODUCT_IDS_JSON" | jq 'length' 2>/dev/null)" != 5 ]; then
  fail "triage config follows schema version 2" "found ${PRODUCT_IDS_JSON:-no} product option IDs in $STEERING_DIR/blue-jira.md, expected 5"
elif schema="$(triage_schema_problems "$TRIAGE_CONFIG")" && [ -z "$schema" ]; then
  pass "triage config follows schema version 2"
else
  fail "triage config follows schema version 2" "$schema"
fi

schema_fixture_problems=""
schema_case() { # schema_case <label> <jq filter>: the filtered copy must have a schema problem.
  jq "$2" "$TRIAGE_CONFIG" >"$TRIAGE_TMP/schema.json"
  [ -n "$(triage_schema_problems "$TRIAGE_TMP/schema.json")" ] || schema_fixture_problems+="must fail: $1"$'\n'
}
schema_case "an email key" '.people[0].email = "a@example.invalid"'
schema_case "a duplicate alias" '.people[1].alias = .people[0].alias'
schema_case "11 hex characters in the last UUID group" '.people[0].account_id = "712020:00000000-0000-0000-0000-00000000000"'
schema_case "lookback_days 0" '.lookback_days = 0'
schema_case "deploy_list_dir with .." '.release_management.deploy_list_dir = "instructions/../x"'
schema_case "an unknown class id" '.customer_classes[0].id = "big_chain"'
schema_case "the old federal_agency class id" '.customer_classes[1].id = "federal_agency"'
schema_case "a sixth product ID" '.product_repos["99999"] = []'
schema_case "a Lead alias with role product" '.people[0].role = "product"'
schema_case "an empty exclude_summary_prefixes" '.priority.exclude_summary_prefixes = []'
schema_case "a name-shaped exclude_summary_prefixes entry" '.priority.exclude_summary_prefixes[0] = "Review By Jane Doe"'
schema_case "jira_writes yes" '.priority.jira_writes = "yes"'
schema_case "max_jira_writes 0" '.priority.max_jira_writes = 0'
schema_case "max_jira_writes 21" '.priority.max_jira_writes = 21'
schema_case "no jira_priority bucket 8" 'del(.priority.jira_priority["8"])'
schema_case "a non-null jira_priority bucket 4" '.priority.jira_priority["4"] = {"id": "5", "jira_name": "4 - Low"}'
schema_case "a jira_priority bucket 1 id Critical" '.priority.jira_priority["1"].id = "Critical"'
schema_case "a jira_priority bucket 1 id equal to jira_undefined.id" '.priority.jira_priority["1"].id = "10007"'
schema_case "a jira_priority bucket 3 without when_new" 'del(.priority.jira_priority["3"].when_new)'
schema_case "two jira_priority buckets with the same id" '.priority.jira_priority["2"].id = .priority.jira_priority["1"].id'
if [ -z "$schema_fixture_problems" ]; then
  pass "triage schema check fails its mutants"
else
  fail "triage schema check fails its mutants" "${schema_fixture_problems%$'\n'}"
fi

# triage_pattern_problems <config>: the deploy list file and release branch patterns accept and reject
# the sample names below.
triage_pattern_problems() {
  jq -r '
    def check($re; $good; $bad; $label):
      ($good[] | select(test($re) | not) | "\($label) rejects \(.)"),
      ($bad[] | select(test($re)) | "\($label) accepts \(.)");
    (try check(.release_management.deploy_list_file_pattern; ["2611-b.txt", "2607-c.txt"]; ["2604-a99.txt", "2604-b", "2611-b.md", "notes.txt", "../2611-b.txt"]; "deploy_list_file_pattern") catch "deploy_list_file_pattern is not a valid regex"),
    (try check(.branch_pattern; ["release/2612-a", "release/2611-b-10"]; ["release/foo", "merge-release-2607-c-to-main", "release/2612-a/x", "staging/2612-a"]; "branch_pattern") catch "branch_pattern is not a valid regex")
  ' "$1" 2>&1
}

# (triage patterns) The release name patterns in the triage config accept the release names and nothing near them.
patterns="$(triage_pattern_problems "$TRIAGE_CONFIG")"
jq '.release_management.deploy_list_file_pattern = "\\.txt$"' "$TRIAGE_CONFIG" >"$TRIAGE_TMP/pattern.json"
[ -n "$(triage_pattern_problems "$TRIAGE_TMP/pattern.json")" ] || patterns+="must fail: a deploy_list_file_pattern loosened to \\.txt\$"$'\n'
if [ -z "$patterns" ]; then
  pass "triage config release patterns match release names only"
else
  fail "triage config release patterns match release names only" "${patterns%$'\n'}"
fi

# (triage private config) The triage config is the public file in the skill: no skill or steering file points at a private config path.
triage_private_config() { grep -rnF -e '<workspace repo>/.kiro/blue-triage' -e 'config=' "$@" 2>/dev/null || true; }
private_config="$(triage_private_config "${TRIAGE_SKILL_DIRS[@]}" "$STEERING_DIR")"
printf 'cron message: config=x\n' >"$TRIAGE_TMP/cron.md"
[ -n "$(triage_private_config "$TRIAGE_TMP/cron.md")" ] || private_config+="must fail: a config= cron message"$'\n'
if [ -z "$private_config" ]; then
  pass "no skill or steering file names a private triage config path"
else
  fail "no skill or steering file names a private triage config path" "${private_config%$'\n'}"
fi

# (triage anchors) The patient data and marker anchors stay in the skills and the steering.
triage_anchor_problems() { # triage_anchor_problems <triage skill dir> <priority skill dir> <steering dir>
  local anchor
  for anchor in 'Patient A' 'at most 3 log lines'; do
    grep -qF -- "$anchor" "$1/SKILL.md" 2>/dev/null || echo "$1/SKILL.md has no '$anchor' anchor"
  done
  grep -qF -- 'Patient A' "$2/SKILL.md" 2>/dev/null || echo "$2/SKILL.md has no 'Patient A' anchor"
  grep -qF -- '## Jira Priority' "$2/SKILL.md" 2>/dev/null || echo "$2/SKILL.md has no '## Jira Priority' anchor"
  for anchor in 'blue-triage:' 'new=' 'customers=' 'Patient A' 'blue-priority:' 'A priority change by the BLUE priority queue'; do
    grep -qF -- "$anchor" "$3/blue-jira.md" 2>/dev/null || echo "$3/blue-jira.md has no '$anchor' anchor"
  done
}
# triage_anchor_dirs_problem <dir>...: TRIAGE_SKILL_DIRS must hold exactly two folders, the triage skill then
# the priority skill. Checked first, so a one-folder override fails with a message instead of stopping set -u.
triage_anchor_dirs_problem() {
  [ "$#" -eq 2 ] || echo "TRIAGE_SKILL_DIRS must name 2 folders (triage skill, then priority skill), got $#: $*"
}
anchors="$(triage_anchor_dirs_problem "${TRIAGE_SKILL_DIRS[@]}")"
[ -n "$(triage_anchor_dirs_problem "${TRIAGE_SKILL_DIRS[0]}")" ] || anchors+=$'\n'"must fail: a one-folder TRIAGE_SKILL_DIRS"
if [ "${#TRIAGE_SKILL_DIRS[@]}" -eq 2 ]; then
  anchors+="$(triage_anchor_problems "${TRIAGE_SKILL_DIRS[0]}" "${TRIAGE_SKILL_DIRS[1]}" "$STEERING_DIR")"
  mkdir -p "$TRIAGE_TMP/anchor"
  sed 's/Patient A/Patient X/g' "${TRIAGE_SKILL_DIRS[1]}/SKILL.md" >"$TRIAGE_TMP/anchor/SKILL.md"
  [ -n "$(triage_anchor_problems "${TRIAGE_SKILL_DIRS[0]}" "$TRIAGE_TMP/anchor" "$STEERING_DIR")" ] \
    || anchors+=$'\n'"must fail: a priority skill without 'Patient A'"
  mkdir -p "$TRIAGE_TMP/anchor-steering"
  sed 's/blue-priority:/blue-queue:/g' "$STEERING_DIR/blue-jira.md" >"$TRIAGE_TMP/anchor-steering/blue-jira.md"
  [ -n "$(triage_anchor_problems "${TRIAGE_SKILL_DIRS[0]}" "${TRIAGE_SKILL_DIRS[1]}" "$TRIAGE_TMP/anchor-steering")" ] \
    || anchors+=$'\n'"must fail: a steering file without 'blue-priority:'"
fi
if [ -z "$anchors" ]; then
  pass "patient data and marker anchors stay in the triage skills and steering"
else
  fail "patient data and marker anchors stay in the triage skills and steering" "${anchors#$'\n'}"
fi

# (late comment marker) The steering states the `blue-priority:` marker line with its bucket alternatives
# (`bucket=<1|2|3|none>`: `none` marks a late comment). The check builds an ERE from the alternatives it finds in the
# steering and applies it to marker lines that must match and lines that must not, so a steering line that drops `none`
# or allows another bucket fails. Fixtures: no `none`, an extra `4`, and an empty alternative must each fail.
late_marker_problems() { # late_marker_problems <steering dir>
  local alt re line
  alt="$(grep -E '^blue-priority: <priority id> bucket=<[^>]*> ' "$1/blue-jira.md" 2>/dev/null | head -n 1 \
    | sed -e 's/^[^=]*bucket=<//' -e 's/>.*$//')"
  if [ -z "$alt" ]; then
    echo "$1/blue-jira.md has no blue-priority marker line with bucket alternatives"
    return 0
  fi
  re="^blue-priority: [0-9]+ bucket=($alt) [0-9]{4}-[0-9]{2}-[0-9]{2} was=[0-9]+\$"
  for line in 'blue-priority: 3 bucket=2 2026-12-06 was=10007' 'blue-priority: 3 bucket=none 2026-12-06 was=10007'; do
    printf '%s\n' "$line" | grep -Eq -- "$re" || echo "marker regex rejects '$line'"
  done
  for line in 'blue-priority: 3 bucket=4 2026-12-06 was=10007' 'blue-priority: 3 bucket= 2026-12-06 was=10007' \
    'blue-priority: 3 bucket=none2 2026-12-06 was=10007'; do
    printf '%s\n' "$line" | grep -Eq -- "$re" && echo "marker regex accepts '$line'"
  done
  return 0
}
late_marker="$(late_marker_problems "$STEERING_DIR")"
mkdir -p "$TRIAGE_TMP/late-marker"
for fixture in 's/<1|2|3|none>/<1|2|3>/' 's/<1|2|3|none>/<1|2|3|none|4>/' 's/<1|2|3|none>/<1|2|3|none|>/'; do
  sed "$fixture" "$STEERING_DIR/blue-jira.md" >"$TRIAGE_TMP/late-marker/blue-jira.md"
  cmp -s "$STEERING_DIR/blue-jira.md" "$TRIAGE_TMP/late-marker/blue-jira.md" \
    && late_marker+=$'\n'"fixture setup: '$fixture' did not change the steering file"
  [ -n "$(late_marker_problems "$TRIAGE_TMP/late-marker")" ] \
    || late_marker+=$'\n'"must fail: a steering marker line changed by '$fixture'"
done
if [ -z "$late_marker" ]; then
  pass "the steering marker line accepts bucket 1, 2, 3, and none, and rejects every other bucket value"
else
  fail "the steering marker line accepts bucket 1, 2, 3, and none, and rejects every other bucket value" "${late_marker#$'\n'}"
fi

# (support triage agent files) The sources and prompt files of the three support triage agents and the priority
# agent hold no public-data shape (the same scan as the triage skills, with the config's exact
# regression_env.context as the only allowed profile shape) and no literal URL: a kubectl context in them is a
# placeholder such as <ctx>. AGENT_SRC_DIR and PROMPT_DIR let the check run on a copy, and fixtures with a
# profile-shaped string must fail.
SUPPORT_AGENTS='blue-kc-support-triage blue-kc-support-investigator blue-kc-triage-verifier'
SHAPE_AGENTS="$SUPPORT_AGENTS blue-kc-priority blue-kc-sre-investigator"
support_agent_files() { # support_agent_files <src dir> <prompt dir>: the spec source and prompt file of each agent, one per line.
  local agent
  for agent in $SHAPE_AGENTS; do printf '%s\n%s\n' "$1/$agent.json" "$2/$agent.md"; done
}
support_file_problems() { # support_file_problems <file>...: shape problems and literal URLs.
  local file
  for file in "$@"; do
    [ -f "$file" ] || { echo "$file is missing"; continue; }
    grep -noE 'https?://[^ ")`]+' "$file" | sed "s|^|$file: literal URL on line |"
  done
  triage_shape_problems "$TRIAGE_CONFIG" "$@" | grep -v "^$TRIAGE_CONFIG: "
}
support_files=()
while IFS= read -r line; do support_files+=("$line"); done < <(support_agent_files "$AGENT_SRC_DIR" "$PROMPT_DIR")
support_shape="$(support_file_problems "${support_files[@]}")"
mkdir -p "$TRIAGE_TMP/support"
cp "$PROMPT_DIR/blue-kc-support-investigator.md" "$TRIAGE_TMP/support/prompt.md"
printf 'use --context ah-prod-x@%s\n' "hp-x-developer/src-a/ns-a" >>"$TRIAGE_TMP/support/prompt.md"
[ -n "$(support_file_problems "$TRIAGE_TMP/support/prompt.md")" ] \
  || support_shape+=$'\n'"must fail: a prompt with a profile-shaped context"
cp "$PROMPT_DIR/blue-kc-support-investigator.md" "$TRIAGE_TMP/support/prompt.md"
printf 'see %s://wiki.example.invalid/x\n' https >>"$TRIAGE_TMP/support/prompt.md"
[ -n "$(support_file_problems "$TRIAGE_TMP/support/prompt.md")" ] \
  || support_shape+=$'\n'"must fail: a prompt with a literal URL"
cp "$PROMPT_DIR/blue-kc-priority.md" "$TRIAGE_TMP/support/priority.md"
printf 'use profile ah-prod-x@%s\n' "hp-x-developer" >>"$TRIAGE_TMP/support/priority.md"
[ -n "$(support_file_problems "$TRIAGE_TMP/support/priority.md")" ] \
  || support_shape+=$'\n'"must fail: a priority prompt with a prod profile shape"
if [ -z "$support_shape" ]; then
  pass "support triage, priority, and SRE agent sources and prompts hold no email, profile, 12-digit number, hostname, state name, or URL"
else
  fail "support triage, priority, and SRE agent sources and prompts hold no email, profile, 12-digit number, hostname, state name, or URL" "${support_shape#$'\n'}"
fi

# (support triage anchors) Each support triage prompt file and prompt field names `Patient A` and the 3 log
# line limit, and the orchestrator prompt names the three agents, the numbered actions, the assignee re-read
# rule, and the marker. A fixture prompt without `Patient A` must fail.
support_anchor_problems() { # support_anchor_problems <src dir> <prompt dir> <orchestrator prompt>
  local agent anchor
  for agent in $SUPPORT_AGENTS; do
    for anchor in 'Patient A' 'at most 3 log lines'; do
      grep -qF -- "$anchor" "$2/$agent.md" 2>/dev/null || echo "$2/$agent.md has no '$anchor' anchor"
      jq -e --arg a "$anchor" '(.prompt // "") | contains($a)' "$1/$agent.json" >/dev/null 2>&1 \
        || echo "$1/$agent.json prompt field has no '$anchor' anchor"
    done
  done
  for anchor in $SUPPORT_AGENTS '<n>a' '<n>b' '<n>c' 'Re-read the assignee' 'assignee re-read rule' 'blue-triage:'; do
    grep -qF -- "$anchor" "$3" 2>/dev/null || echo "$3 has no '$anchor' anchor"
  done
}
support_anchors="$(support_anchor_problems "$AGENT_SRC_DIR" "$PROMPT_DIR" "$PROMPT_DIR/blue-kc-orchestrator.md")"
mkdir -p "$TRIAGE_TMP/anchor-prompts"
for agent in $SUPPORT_AGENTS; do cp "$PROMPT_DIR/$agent.md" "$TRIAGE_TMP/anchor-prompts/"; done
sed 's/Patient A/Patient X/g' "$PROMPT_DIR/blue-kc-triage-verifier.md" >"$TRIAGE_TMP/anchor-prompts/blue-kc-triage-verifier.md"
[ -n "$(support_anchor_problems "$AGENT_SRC_DIR" "$TRIAGE_TMP/anchor-prompts" "$PROMPT_DIR/blue-kc-orchestrator.md")" ] \
  || support_anchors+=$'\n'"must fail: a verifier prompt without 'Patient A'"
if [ -z "$support_anchors" ]; then
  pass "support triage prompts keep the Patient A and log line anchors, and the orchestrator keeps the triage wiring anchors"
else
  fail "support triage prompts keep the Patient A and log line anchors, and the orchestrator keeps the triage wiring anchors" "${support_anchors#$'\n'}"
fi

# (priority anchors) The priority prompt file and prompt field name `Patient A`. The orchestrator prompt keeps the
# priority queue wiring: the artifact id in the cron message, the lock line and its 100 minute limit, the stale
# mark, the releases block, the release-table mode, the verifier's priority mode, and that this repo creates no
# cron (the user adds it by hand, as README.md says). README_FILE (default README.md) lets the check run on a
# copy, and a fixture orchestrator prompt without the lock line must fail.
README_FILE="${README_FILE:-README.md}"
# The step 7b rules added in the second fix round, one phrase each, each present in the orchestrator prompt: a
# `set <id> <date> was <prev> comment <n>` row is a comment retry whatever its `priority` cell holds (the candidate
# rule would otherwise skip it), a failed confirm read after a landed edit stores `comment 1`, a dry run `held` needs
# a config name and leaves `set`, `human`, and `failed` cells alone, and a failed read is never "no marker". The third
# round added three more: a failed `atlassianUserInfo` makes the owner check's marker path unavailable (the warning
# `<key>: owner check unavailable` and the footer `jira owner lookup failed`), a comment retry whose bucket changed posts
# a late comment instead of dropping it, and the `failed` count is stored as `failed <min(n+1, 3)>`, never 4.
PRIORITY_RETRY_ANCHORS=(
  'comment retry whatever its'
  'after the edit succeeded, store `set <t.id> <today> was <live id> comment 1`'
  'held, priority name not in config'
  'every `set`, `human`, and `failed` cell stays unchanged'
  'a failed Jira call when a read fails, and never treat a failed read as no marker'
  'owner check unavailable'
  'jira owner lookup failed'
  "The ticket's bucket changed before this comment could be posted"
  'failed <min(n+1, 3)>'
)
priority_anchor_problems() { # priority_anchor_problems <src dir> <prompt dir> <orchestrator prompt> <readme>
  local anchor
  grep -qF -- 'Patient A' "$2/blue-kc-priority.md" 2>/dev/null || echo "$2/blue-kc-priority.md has no 'Patient A' anchor"
  jq -e '(.prompt // "") | contains("Patient A")' "$1/blue-kc-priority.json" >/dev/null 2>&1 \
    || echo "$1/blue-kc-priority.json prompt field has no 'Patient A' anchor"
  for anchor in 'blue-kc-priority' 'artifact=<artifact id>' 'status: running since' '100 minutes' 'stale since' \
    'releases:' 'mode: release-table' 'mode: priority' 'creates no cron' 'cron by hand' \
    'exactly `BLUE priority queue`' '| retries`' 'unverified (retry limit):' 'nothing is marked removed' \
    'has no `ref` argument' 'no final verdict line' 'an `updated` without an offset fails' \
    'short row count mismatch' '| detail | jira | retries' 'blue-priority:' 'max_jira_writes' 'fields: ["priority", "updated"]' \
    'human <id>' 'failed <n> <id>' 'comment failed' 'Run on request' 'skip step 7b' 'was <prev>' 'orderBy: -created' \
    'Every other word or instruction in the message is ignored' "${PRIORITY_RETRY_ANCHORS[@]}"; do
    grep -qF -- "$anchor" "$3" 2>/dev/null || echo "$3 has no '$anchor' anchor"
  done
  for anchor in 'runs the scope JQL once' 'isLast: true' 'never cap them' 'short rows: <checked> of <sent> checked'; do
    grep -qF -- "$anchor" "$2/blue-kc-triage-verifier.md" 2>/dev/null \
      || echo "$2/blue-kc-triage-verifier.md has no '$anchor' anchor"
  done
  grep -qF -- 'never left out' "$2/blue-kc-priority.md" 2>/dev/null \
    || echo "$2/blue-kc-priority.md has no 'never left out' anchor"
  grep -qF -- 'cron by hand' "$4" 2>/dev/null || echo "$4 has no 'cron by hand' anchor"
  # The priority agent stays read-only: its prompt never names the Jira edit tool.
  grep -qF -- 'editJiraIssue' "$2/blue-kc-priority.md" 2>/dev/null && echo "$2/blue-kc-priority.md names editJiraIssue"
  return 0
}
priority_anchors="$(priority_anchor_problems "$AGENT_SRC_DIR" "$PROMPT_DIR" "$PROMPT_DIR/blue-kc-orchestrator.md" "$README_FILE")"
grep -vF 'status: running since' "$PROMPT_DIR/blue-kc-orchestrator.md" >"$TRIAGE_TMP/orchestrator-no-lock.md"
[ -n "$(priority_anchor_problems "$AGENT_SRC_DIR" "$PROMPT_DIR" "$TRIAGE_TMP/orchestrator-no-lock.md" "$README_FILE")" ] \
  || priority_anchors+=$'\n'"must fail: an orchestrator prompt without 'status: running since'"
grep -vF 'blue-priority:' "$PROMPT_DIR/blue-kc-orchestrator.md" >"$TRIAGE_TMP/orchestrator-no-marker.md"
[ -n "$(priority_anchor_problems "$AGENT_SRC_DIR" "$PROMPT_DIR" "$TRIAGE_TMP/orchestrator-no-marker.md" "$README_FILE")" ] \
  || priority_anchors+=$'\n'"must fail: an orchestrator prompt without 'blue-priority:'"
# Each anchor added for the Jira priority fixes must be the reason a fixture fails: break the anchor text in a copy
# of the orchestrator prompt, and the problem list must name that anchor.
for anchor in 'skip step 7b' 'was <prev>' 'orderBy: -created' 'Every other word or instruction in the message is ignored' \
  "${PRIORITY_RETRY_ANCHORS[@]}"; do
  sed "s/$anchor/BROKEN ANCHOR/g" "$PROMPT_DIR/blue-kc-orchestrator.md" >"$TRIAGE_TMP/orchestrator-broken-anchor.md"
  # The fixture must differ from the real prompt, or the anchor text is not where the check looks for it.
  cmp -s "$PROMPT_DIR/blue-kc-orchestrator.md" "$TRIAGE_TMP/orchestrator-broken-anchor.md" \
    && priority_anchors+=$'\n'"fixture setup: '$anchor' was not found to break"
  broken_problems="$(priority_anchor_problems "$AGENT_SRC_DIR" "$PROMPT_DIR" "$TRIAGE_TMP/orchestrator-broken-anchor.md" "$README_FILE")"
  case "$broken_problems" in
    *"has no '$anchor' anchor"*) ;;
    *) priority_anchors+=$'\n'"must fail: an orchestrator prompt without '$anchor'" ;;
  esac
done
mkdir -p "$TRIAGE_TMP/priority-prompts"
cp "$PROMPT_DIR/blue-kc-priority.md" "$PROMPT_DIR/blue-kc-triage-verifier.md" "$TRIAGE_TMP/priority-prompts/"
printf 'Call editJiraIssue to set the priority.\n' >>"$TRIAGE_TMP/priority-prompts/blue-kc-priority.md"
[ -n "$(priority_anchor_problems "$AGENT_SRC_DIR" "$TRIAGE_TMP/priority-prompts" "$PROMPT_DIR/blue-kc-orchestrator.md" "$README_FILE")" ] \
  || priority_anchors+=$'\n'"must fail: a priority prompt that names editJiraIssue"
if [ -z "$priority_anchors" ]; then
  pass "priority prompts keep the Patient A anchor, and the orchestrator and README keep the priority queue anchors"
else
  fail "priority prompts keep the Patient A anchor, and the orchestrator and README keep the priority queue anchors" "${priority_anchors#$'\n'}"
fi

# (priority jira cell and sections) The `jira` cell regex in the orchestrator prompt (step 5 row checks) is taken from
# the prompt itself and applied with grep -E to cells that must match and cells that must not, so a regex regression
# fails. The Release Reviews section must not name "Run on request", which exists only in "BLUE Priority Queue".
# Fixtures: a regex without the `was <prev>` part, a regex that allows 4 failures, and a Release Reviews section that
# names "Run on request" must each fail.
priority_text_problems() { # priority_text_problems <orchestrator prompt>
  local re cell section
  re="$(grep -oE 'its `jira` cell must match `\^\(none[^`]*`' "$1" 2>/dev/null | sed -e 's/^.*must match `//' -e 's/`$//')"
  if [ -z "$re" ] || [ "$(printf '%s\n' "$re" | wc -l | tr -d ' ')" != 1 ]; then
    echo "$1 has not exactly one jira cell regex"
  else
    for cell in 'none' 'planned 3' 'held 3' 'set 3 2026-12-06' 'set 3 2026-12-06 was 10007 comment 1' \
      'set 3 2026-12-06 was 10007 comment failed' 'human 3' 'failed 2 3'; do
      printf '%s\n' "$cell" | grep -Eq -- "$re" || echo "jira cell regex rejects '$cell'"
    done
    for cell in 'set 3 2026-12-06 comment 1' 'set x 2026-12-06' 'failed 4 3' 'human' 'none ' 'planned' \
      'set 3 2026-12-06 was 10007 comment 3' 'set 3 2026-12-06 was 10007 comment 1 '; do
      printf '%s\n' "$cell" | grep -Eq -- "$re" && echo "jira cell regex accepts '$cell'"
    done
  fi
  section="$(awk '/^## /{on = ($0 == "## Release Reviews")} on' "$1")"
  [ -n "$section" ] || echo "$1 has no Release Reviews section"
  printf '%s\n' "$section" | grep -qF -- 'Run on request' && echo "the Release Reviews section names 'Run on request'"
  return 0
}
priority_text="$(priority_text_problems "$PROMPT_DIR/blue-kc-orchestrator.md")"
sed 's/( was \[0-9\]+ comment (\[12\]|failed))?//' "$PROMPT_DIR/blue-kc-orchestrator.md" >"$TRIAGE_TMP/orchestrator-old-cell.md"
cmp -s "$PROMPT_DIR/blue-kc-orchestrator.md" "$TRIAGE_TMP/orchestrator-old-cell.md" \
  && priority_text+=$'\n'"fixture setup: the jira cell regex has no 'was' part to remove"
[ -n "$(priority_text_problems "$TRIAGE_TMP/orchestrator-old-cell.md")" ] \
  || priority_text+=$'\n'"must fail: a jira cell regex without the 'was <prev>' part"
sed 's/failed \[1-3\] \[0-9\]+/failed [1-9] [0-9]+/' "$PROMPT_DIR/blue-kc-orchestrator.md" >"$TRIAGE_TMP/orchestrator-loose-cell.md"
[ -n "$(priority_text_problems "$TRIAGE_TMP/orchestrator-loose-cell.md")" ] \
  || priority_text+=$'\n'"must fail: a jira cell regex that allows 4 failures"
sed 's/^A cron or the user starts this\. It is not a pipeline run\. The review follows/A cron or the user (see "Run on request") starts this. It is not a pipeline run. The review follows/' \
  "$PROMPT_DIR/blue-kc-orchestrator.md" >"$TRIAGE_TMP/orchestrator-release-run-on-request.md"
cmp -s "$PROMPT_DIR/blue-kc-orchestrator.md" "$TRIAGE_TMP/orchestrator-release-run-on-request.md" \
  && priority_text+=$'\n'"fixture setup: the Release Reviews intro line was not found"
[ -n "$(priority_text_problems "$TRIAGE_TMP/orchestrator-release-run-on-request.md")" ] \
  || priority_text+=$'\n'"must fail: a Release Reviews section that names 'Run on request'"
if [ -z "$priority_text" ]; then
  pass "the orchestrator's jira cell regex accepts and rejects the sample cells, and the Release Reviews section never names Run on request"
else
  fail "the orchestrator's jira cell regex accepts and rejects the sample cells, and the Release Reviews section never names Run on request" "${priority_text#$'\n'}"
fi

# (marker author check) A blue-triage: marker counts only when its comment's author is the posting account or a team
# member. The rule is named in both skills, the steering, and the triage, priority, verifier, and orchestrator prompts (the orchestrator applies it to the SRE alert marker too). A fixture
# steering file without it must fail.
marker_author_problems() { # marker_author_problems <triage skill dir> <priority skill dir> <steering dir> <prompt dir>
  local file
  for file in "$1/SKILL.md" "$2/SKILL.md" "$3/blue-jira.md" "$4/blue-kc-support-triage.md" "$4/blue-kc-priority.md" \
    "$4/blue-kc-triage-verifier.md" "$4/blue-kc-orchestrator.md"; do
    grep -qF -- 'marker author check' "$file" 2>/dev/null || echo "$file has no 'marker author check' anchor"
  done
  # The check also covers the comment's updateAuthor (an edited marker). The steering keeps the short rule only.
  for file in "$1/SKILL.md" "$2/SKILL.md" "$4/blue-kc-support-triage.md" "$4/blue-kc-priority.md" \
    "$4/blue-kc-triage-verifier.md" "$4/blue-kc-orchestrator.md"; do
    grep -qF -- 'updateAuthor' "$file" 2>/dev/null || echo "$file has no 'updateAuthor' anchor"
  done
}
marker_author="$(marker_author_problems "${TRIAGE_SKILL_DIRS[0]}" "${TRIAGE_SKILL_DIRS[1]}" "${STEERING_DIR:-steering}" "$PROMPT_DIR")"
mkdir -p "$TRIAGE_TMP/marker-steering"
sed 's/marker author check/marker check/g' "${STEERING_DIR:-steering}/blue-jira.md" >"$TRIAGE_TMP/marker-steering/blue-jira.md"
[ -n "$(marker_author_problems "${TRIAGE_SKILL_DIRS[0]}" "${TRIAGE_SKILL_DIRS[1]}" "$TRIAGE_TMP/marker-steering" "$PROMPT_DIR")" ] \
  || marker_author+=$'\n'"must fail: a steering file without 'marker author check'"
if [ -z "$marker_author" ]; then
  pass "the skills, the steering, and the triage, priority, verifier, and orchestrator prompts keep the marker author check and updateAuthor anchors"
else
  fail "the skills, the steering, and the triage, priority, verifier, and orchestrator prompts keep the marker author check and updateAuthor anchors" "${marker_author#$'\n'}"
fi

# (jira batch comment) One Jira comment per ticket per batch: the steering names the rule and keeps the Product and Feature fill
# independent of the assignment, the pipeline names the blocked-publisher rule, and the publisher, pipeline, and orchestrator
# prompts keep the `jira_comment: skip` line. A fixture without an anchor must fail and its output must name the changed file.
jira_batch_problems() { # jira_batch_problems <steering dir> <prompt dir>
  local file
  grep -qF -- 'one comment per ticket per batch' "$1/blue-jira.md" 2>/dev/null \
    || echo "$1/blue-jira.md has no 'one comment per ticket per batch' anchor"
  grep -qF -- 'even when the assignment is skipped' "$1/blue-jira.md" 2>/dev/null \
    || echo "$1/blue-jira.md has no 'even when the assignment is skipped' anchor"
  grep -qF -- 'Post nothing while a publisher in the batch is `BLOCKED`' "$2/blue-kc-pipeline.md" 2>/dev/null \
    || echo "$2/blue-kc-pipeline.md has no 'Post nothing while a publisher in the batch is BLOCKED' anchor"
  for file in "$2/blue-kc-publisher.md" "$2/blue-kc-pipeline.md" "$2/blue-kc-orchestrator.md"; do
    grep -qF -- 'jira_comment: skip' "$file" 2>/dev/null || echo "$file has no 'jira_comment: skip' anchor"
  done
}
jira_batch="$(jira_batch_problems "${STEERING_DIR:-steering}" "$PROMPT_DIR")"
mkdir -p "$TRIAGE_TMP/batch-steering" "$TRIAGE_TMP/batch-prompts"
sed 's/one comment per ticket per batch/one comment per ticket/g' "${STEERING_DIR:-steering}/blue-jira.md" >"$TRIAGE_TMP/batch-steering/blue-jira.md"
batch_out="$(jira_batch_problems "$TRIAGE_TMP/batch-steering" "$PROMPT_DIR")"
case "$batch_out" in
  *"batch-steering/blue-jira.md"*) ;;
  *) jira_batch+=$'\n'"must fail: a steering file without 'one comment per ticket per batch' (output must name blue-jira.md)" ;;
esac
sed 's/even when the assignment is skipped/when the assignment runs/g' "${STEERING_DIR:-steering}/blue-jira.md" >"$TRIAGE_TMP/batch-steering/blue-jira.md"
batch_out="$(jira_batch_problems "$TRIAGE_TMP/batch-steering" "$PROMPT_DIR")"
case "$batch_out" in
  *"batch-steering/blue-jira.md"*) ;;
  *) jira_batch+=$'\n'"must fail: a steering file without 'even when the assignment is skipped' (output must name blue-jira.md)" ;;
esac
for batch_prompt in blue-kc-publisher blue-kc-pipeline blue-kc-orchestrator; do
  cp "$PROMPT_DIR"/blue-kc-publisher.md "$PROMPT_DIR"/blue-kc-pipeline.md "$PROMPT_DIR"/blue-kc-orchestrator.md "$TRIAGE_TMP/batch-prompts/" 2>/dev/null
  sed 's/jira_comment: skip/jira_comment: none/g' "$PROMPT_DIR/$batch_prompt.md" >"$TRIAGE_TMP/batch-prompts/$batch_prompt.md"
  batch_out="$(jira_batch_problems "${STEERING_DIR:-steering}" "$TRIAGE_TMP/batch-prompts")"
  case "$batch_out" in
    *"batch-prompts/$batch_prompt.md"*) ;;
    *) jira_batch+=$'\n'"must fail: $batch_prompt.md without 'jira_comment: skip' (output must name $batch_prompt.md)" ;;
  esac
done
cp "$PROMPT_DIR"/blue-kc-publisher.md "$PROMPT_DIR"/blue-kc-pipeline.md "$PROMPT_DIR"/blue-kc-orchestrator.md "$TRIAGE_TMP/batch-prompts/" 2>/dev/null
sed 's/Post nothing while a publisher in the batch is `BLOCKED`/Post while a publisher in the batch is `BLOCKED`/' "$PROMPT_DIR/blue-kc-pipeline.md" >"$TRIAGE_TMP/batch-prompts/blue-kc-pipeline.md"
batch_out="$(jira_batch_problems "${STEERING_DIR:-steering}" "$TRIAGE_TMP/batch-prompts")"
case "$batch_out" in
  *"batch-prompts/blue-kc-pipeline.md"*) ;;
  *) jira_batch+=$'\n'"must fail: blue-kc-pipeline.md without the blocked-publisher anchor (output must name blue-kc-pipeline.md)" ;;
esac
if [ -z "$jira_batch" ]; then
  pass "the steering keeps the one-comment-per-batch and Product and Feature rules, the pipeline keeps the blocked-publisher rule, and the publisher, pipeline, and orchestrator prompts keep jira_comment: skip"
else
  fail "the steering keeps the one-comment-per-batch and Product and Feature rules, the pipeline keeps the blocked-publisher rule, and the publisher, pipeline, and orchestrator prompts keep jira_comment: skip" "${jira_batch#$'\n'}"
fi

# The priority queue covers Support tickets only. priority_scope_problems <skill file> <prompt dir> <docs dir> <README>:
# the fenced text block under "## Scope" in the priority skill is exactly the Support-only JQL (a prefix or an extra
# clause fails, a missing block fails), and no prompt, doc, or README holds the old Bug scope (`issuetype in (Bug`).
PRIORITY_SCOPE_JQL='project = BLUE AND issuetype = Support AND statusCategory != Done'
priority_scope_problems() {
  local block
  block="$(awk '/^## /{ if (inscope) exit; inscope = ($0 == "## Scope") } inscope && /^```text$/{ infence = 1; next } inscope && infence && /^```$/{ exit } inscope && infence { print }' "$1" 2>/dev/null)"
  if [ -z "$block" ]; then
    echo "$1 has no text block under '## Scope'"
  elif [ "$block" != "$PRIORITY_SCOPE_JQL" ]; then
    echo "$1: the scope block is not exactly '$PRIORITY_SCOPE_JQL'"
  fi
  grep -rlF -- 'issuetype in (Bug' "$2" "$3" "$4" 2>/dev/null | sed 's/^/the old Bug scope is still in /'
}
priority_skill_file="${TRIAGE_SKILL_DIRS[1]}/SKILL.md"
priority_scope="$(priority_scope_problems "$priority_skill_file" "$PROMPT_DIR" "$DOCS_DIR" "$README_FILE")"
mkdir -p "$TRIAGE_TMP/scope-old" "$TRIAGE_TMP/scope-or" "$TRIAGE_TMP/scope-none" "$TRIAGE_TMP/scope-prompts"
old_jql='project = BLUE AND statusCategory != Done AND issuetype != Epic AND (issuetype in (Bug, Support) OR priority in ("1 - Critical", "2 - Major"))'
printf '## Scope\n\n```text\n%s\n```\n' "$old_jql" >"$TRIAGE_TMP/scope-old/SKILL.md"
printf '## Scope\n\n```text\n%s OR priority in ("1 - Critical", "2 - Major")\n```\n' "$PRIORITY_SCOPE_JQL" >"$TRIAGE_TMP/scope-or/SKILL.md"
printf '## Scope\n\nno block here\n' >"$TRIAGE_TMP/scope-none/SKILL.md"
printf 'run %s\n' "$old_jql" >"$TRIAGE_TMP/scope-prompts/blue-kc-priority.md"
scope_out="$(priority_scope_problems "$TRIAGE_TMP/scope-old/SKILL.md" "$PROMPT_DIR" "$DOCS_DIR" "$README_FILE")"
case "$scope_out" in
  *"scope-old/SKILL.md"*) ;;
  *) priority_scope+=$'\n'"must fail: a skill with the old scope JQL (output must name the skill file)" ;;
esac
scope_out="$(priority_scope_problems "$TRIAGE_TMP/scope-or/SKILL.md" "$PROMPT_DIR" "$DOCS_DIR" "$README_FILE")"
case "$scope_out" in
  *"scope-or/SKILL.md"*) ;;
  *) priority_scope+=$'\n'"must fail: a skill whose scope JQL has an extra OR clause (output must name the skill file)" ;;
esac
scope_out="$(priority_scope_problems "$TRIAGE_TMP/scope-none/SKILL.md" "$PROMPT_DIR" "$DOCS_DIR" "$README_FILE")"
case "$scope_out" in
  *"scope-none/SKILL.md"*) ;;
  *) priority_scope+=$'\n'"must fail: a skill with no scope block (output must name the skill file)" ;;
esac
scope_out="$(priority_scope_problems "$priority_skill_file" "$TRIAGE_TMP/scope-prompts" "$DOCS_DIR" "$README_FILE")"
case "$scope_out" in
  *"scope-prompts/blue-kc-priority.md"*) ;;
  *) priority_scope+=$'\n'"must fail: a prompt dir with the old Bug scope (output must name the prompt file)" ;;
esac
if [ -z "$priority_scope" ]; then
  pass "the priority skill's scope JQL is exactly the Support-only query, and no prompt, doc, or README names the old Bug scope"
else
  fail "the priority skill's scope JQL is exactly the Support-only query, and no prompt, doc, or README names the old Bug scope" "${priority_scope#$'\n'}"
fi

# (priority chat reply) A run started by a chat message replies with the status line plus the top 25 rows as a markdown
# table and never links the artifact (the link does not work from Slack). A cron run keeps the short reply with no
# summaries. The README smoke step names the table. Fixtures without the table rule, without the no-link rule, with a
# cron rule that lost "no summaries", a prompt with the status line last or without the no evidence or detail cell, angle bracket,
# or customer statement rules or the failure reply `stale since` rule, a README without the table, status-first, or Slack
# render text, and a docs/agent-flow.md that says the chat reply holds only the status must each fail and name the changed file.
priority_reply_problems() { # priority_reply_problems <orchestrator prompt> <README> [docs dir, default $DOCS_DIR]
  local para rule col flow="${3:-$DOCS_DIR}/agent-flow.md"
  para="$(grep -F -- 'Run on request:' "$1" 2>/dev/null)"
  [ -n "$para" ] || echo "$1 has no 'Run on request' paragraph"
  printf '%s\n' "$para" | grep -qF -- 'top 25 rows' || echo "$1 'Run on request' paragraph has no 'top 25 rows' table rule"
  for col in '`#`' '`Key`' '`Summary`' '`Bucket`' '`Priority`' '`Reason`'; do
    printf '%s\n' "$para" | grep -qF -- "$col" || echo "$1 'Run on request' paragraph has no table column $col"
  done
  printf '%s\n' "$para" | grep -qF -- 'never contains a link to the artifact' \
    || echo "$1 'Run on request' paragraph has no 'never contains a link to the artifact' rule"
  printf '%s\n' "$para" | grep -qF -- 'Start the reply with the same status line' \
    || echo "$1 'Run on request' paragraph has no 'Start the reply with the same status line' order rule"
  printf '%s\n' "$para" | grep -qF -- 'no `evidence` or `detail` cell' \
    || echo "$1 'Run on request' paragraph has no 'no \`evidence\` or \`detail\` cell' rule"
  printf '%s\n' "$para" | grep -qF -- 'each `<` and `>` with a space' \
    || echo "$1 'Run on request' paragraph has no 'each \`<\` and \`>\` with a space' rule"
  printf '%s\n' "$para" | grep -qF -- 'A Summary cell may name a customer' \
    || echo "$1 'Run on request' paragraph has no 'A Summary cell may name a customer' statement"
  printf '%s\n' "$para" | grep -qF -- 'marked `stale since <t>`' \
    || echo "$1 'Run on request' paragraph has no 'marked \`stale since <t>\`' failure reply rule"
  if grep -qF -- 'Its reply holds only the status' "$flow" 2>/dev/null; then
    echo "$flow still says 'Its reply holds only the status' for a chat run"
  fi
  rule="$(grep -F -- "- A cron run's final reply" "$1" 2>/dev/null)"
  [ -n "$rule" ] || echo "$1 has no cron run final reply rule under Unattended rules"
  printf '%s\n' "$rule" | grep -qF -- 'no summaries' || echo "$1 cron run final reply rule has no 'no summaries'"
  for rule in 'top 25 rows' 'starts with the status line' 'that Slack renders the table'; do
    grep -qF -- "$rule" "$2" 2>/dev/null || echo "$2 has no '$rule' text"
  done
  return 0
}
priority_reply="$(priority_reply_problems "$PROMPT_DIR/blue-kc-orchestrator.md" "$README_FILE")"
sed 's/top 25 rows/top rows/' "$PROMPT_DIR/blue-kc-orchestrator.md" >"$TRIAGE_TMP/reply-no-table.md"
cmp -s "$PROMPT_DIR/blue-kc-orchestrator.md" "$TRIAGE_TMP/reply-no-table.md" && priority_reply+=$'\n'"fixture setup: 'top 25 rows' not found"
case "$(priority_reply_problems "$TRIAGE_TMP/reply-no-table.md" "$README_FILE")" in
  *"reply-no-table.md"*) ;;
  *) priority_reply+=$'\n'"must fail: a prompt without the table rule (output must name reply-no-table.md)" ;;
esac
sed 's/never contains a link to the artifact/may link the artifact/' "$PROMPT_DIR/blue-kc-orchestrator.md" >"$TRIAGE_TMP/reply-link.md"
cmp -s "$PROMPT_DIR/blue-kc-orchestrator.md" "$TRIAGE_TMP/reply-link.md" && priority_reply+=$'\n'"fixture setup: the no-link rule not found"
case "$(priority_reply_problems "$TRIAGE_TMP/reply-link.md" "$README_FILE")" in
  *"reply-link.md"*) ;;
  *) priority_reply+=$'\n'"must fail: a prompt without the no-link rule (output must name reply-link.md)" ;;
esac
sed "/^- A cron run's final reply/s/no summaries/summaries/" "$PROMPT_DIR/blue-kc-orchestrator.md" >"$TRIAGE_TMP/reply-cron.md"
cmp -s "$PROMPT_DIR/blue-kc-orchestrator.md" "$TRIAGE_TMP/reply-cron.md" && priority_reply+=$'\n'"fixture setup: the cron rule not found"
case "$(priority_reply_problems "$TRIAGE_TMP/reply-cron.md" "$README_FILE")" in
  *"reply-cron.md"*) ;;
  *) priority_reply+=$'\n'"must fail: a cron rule without 'no summaries' (output must name reply-cron.md)" ;;
esac
sed 's/Start the reply with the same status line/End the reply with the same status line/' "$PROMPT_DIR/blue-kc-orchestrator.md" >"$TRIAGE_TMP/reply-order.md"
cmp -s "$PROMPT_DIR/blue-kc-orchestrator.md" "$TRIAGE_TMP/reply-order.md" && priority_reply+=$'\n'"fixture setup: the status-first rule not found"
case "$(priority_reply_problems "$TRIAGE_TMP/reply-order.md" "$README_FILE")" in
  *"reply-order.md"*) ;;
  *) priority_reply+=$'\n'"must fail: a prompt with the status line last (output must name reply-order.md)" ;;
esac
sed 's/no `evidence` or `detail` cell/an `evidence` cell/' "$PROMPT_DIR/blue-kc-orchestrator.md" >"$TRIAGE_TMP/reply-evidence.md"
cmp -s "$PROMPT_DIR/blue-kc-orchestrator.md" "$TRIAGE_TMP/reply-evidence.md" && priority_reply+=$'\n'"fixture setup: the no-evidence-cell rule not found"
case "$(priority_reply_problems "$TRIAGE_TMP/reply-evidence.md" "$README_FILE")" in
  *"reply-evidence.md"*) ;;
  *) priority_reply+=$'\n'"must fail: a prompt without the no evidence or detail cell rule (output must name reply-evidence.md)" ;;
esac
sed 's/each `<` and `>` with a space/each angle bracket as is/' "$PROMPT_DIR/blue-kc-orchestrator.md" >"$TRIAGE_TMP/reply-angle.md"
cmp -s "$PROMPT_DIR/blue-kc-orchestrator.md" "$TRIAGE_TMP/reply-angle.md" && priority_reply+=$'\n'"fixture setup: the angle bracket rule not found"
case "$(priority_reply_problems "$TRIAGE_TMP/reply-angle.md" "$README_FILE")" in
  *"reply-angle.md"*) ;;
  *) priority_reply+=$'\n'"must fail: a prompt without the angle bracket rule (output must name reply-angle.md)" ;;
esac
sed 's/A Summary cell may name a customer/A Summary cell never names a customer/' "$PROMPT_DIR/blue-kc-orchestrator.md" >"$TRIAGE_TMP/reply-customer.md"
cmp -s "$PROMPT_DIR/blue-kc-orchestrator.md" "$TRIAGE_TMP/reply-customer.md" && priority_reply+=$'\n'"fixture setup: the customer statement not found"
case "$(priority_reply_problems "$TRIAGE_TMP/reply-customer.md" "$README_FILE")" in
  *"reply-customer.md"*) ;;
  *) priority_reply+=$'\n'"must fail: a prompt that hides the customer name statement (output must name reply-customer.md)" ;;
esac
sed 's/top 25 rows/top rows/g' "$README_FILE" >"$TRIAGE_TMP/reply-readme.md"
cmp -s "$README_FILE" "$TRIAGE_TMP/reply-readme.md" && priority_reply+=$'\n'"fixture setup: the README 'top 25 rows' text not found"
case "$(priority_reply_problems "$PROMPT_DIR/blue-kc-orchestrator.md" "$TRIAGE_TMP/reply-readme.md")" in
  *"reply-readme.md"*) ;;
  *) priority_reply+=$'\n'"must fail: a README without the table text (output must name reply-readme.md)" ;;
esac
sed 's/starts with the status line/holds the status line/' "$README_FILE" >"$TRIAGE_TMP/reply-readme-order.md"
cmp -s "$README_FILE" "$TRIAGE_TMP/reply-readme-order.md" && priority_reply+=$'\n'"fixture setup: the README status-first text not found"
case "$(priority_reply_problems "$PROMPT_DIR/blue-kc-orchestrator.md" "$TRIAGE_TMP/reply-readme-order.md")" in
  *"reply-readme-order.md"*) ;;
  *) priority_reply+=$'\n'"must fail: a README without the status-first text (output must name reply-readme-order.md)" ;;
esac
sed 's/that Slack renders the table/that the table is fine/' "$README_FILE" >"$TRIAGE_TMP/reply-readme-render.md"
cmp -s "$README_FILE" "$TRIAGE_TMP/reply-readme-render.md" && priority_reply+=$'\n'"fixture setup: the README render text not found"
case "$(priority_reply_problems "$PROMPT_DIR/blue-kc-orchestrator.md" "$TRIAGE_TMP/reply-readme-render.md")" in
  *"reply-readme-render.md"*) ;;
  *) priority_reply+=$'\n'"must fail: a README without the Slack render step (output must name reply-readme-render.md)" ;;
esac
sed 's/marked `stale since <t>`/marked stale/' "$PROMPT_DIR/blue-kc-orchestrator.md" >"$TRIAGE_TMP/reply-stale.md"
cmp -s "$PROMPT_DIR/blue-kc-orchestrator.md" "$TRIAGE_TMP/reply-stale.md" && priority_reply+=$'\n'"fixture setup: the failure reply stale rule not found"
case "$(priority_reply_problems "$TRIAGE_TMP/reply-stale.md" "$README_FILE")" in
  *"reply-stale.md"*) ;;
  *) priority_reply+=$'\n'"must fail: a prompt without the failure reply stale rule (output must name reply-stale.md)" ;;
esac
mkdir -p "$TRIAGE_TMP/reply-docs"
sed 's/Its reply holds the status line first/Its reply holds only the status/' "$DOCS_DIR/agent-flow.md" >"$TRIAGE_TMP/reply-docs/agent-flow.md"
cmp -s "$DOCS_DIR/agent-flow.md" "$TRIAGE_TMP/reply-docs/agent-flow.md" && priority_reply+=$'\n'"fixture setup: the docs chat reply text not found"
case "$(priority_reply_problems "$PROMPT_DIR/blue-kc-orchestrator.md" "$README_FILE" "$TRIAGE_TMP/reply-docs")" in
  *"reply-docs/agent-flow.md"*) ;;
  *) priority_reply+=$'\n'"must fail: a docs flow chart that says the chat reply holds only the status (output must name reply-docs/agent-flow.md)" ;;
esac
if [ -z "$priority_reply" ]; then
  pass "a chat run of the priority queue replies with the top 25 rows as a table and no artifact link, and a cron run keeps the reply with no summaries"
else
  fail "a chat run of the priority queue replies with the top 25 rows as a table and no artifact link, and a cron run keeps the reply with no summaries" "${priority_reply#$'\n'}"
fi

# (SRE public data) The SRE investigator's spec source and prompt, the `## SRE Alerts` section of the orchestrator
# prompt, and the README `### SRE alert triage` section hold no Slack ID shape (9 to 12 capital letters and digits that
# start with U, C, B, G, A, or S and hold a digit), no Grafana host, no literal URL other than hbuco.atlassian.net,
# and no `#` channel name next to an ID: the real values live only in the local config. Fixtures with a Slack ID
# shape, a Grafana host, a URL, and a channel name with an ID must fail.
md_section() { # md_section <file> <heading line>: the heading and the lines up to the next heading of the same or a higher level.
  awk -v h="$2" '
    BEGIN { n = match(h, /[^#]/) - 1 }
    p && match($0, /^#+ /) && RLENGTH - 1 <= n { exit }
    $0 == h { p = 1 }
    p { print }
  ' "$1"
}
sre_public_data_problems() { # sre_public_data_problems <file>...: one line per problem.
  local file
  for file in "$@"; do
    [ -f "$file" ] || { echo "$file is missing"; continue; }
    grep -oE '(^|[^A-Za-z0-9_])[UCBGAS][A-Z0-9]{8,11}([^A-Za-z0-9_]|$)' "$file" | grep '[0-9]' | head -1 \
      | sed "s|.*|$file: Slack ID shape|"
    grep -oiE '[a-z0-9.-]*grafana[a-z0-9.-]*\.(net|com|org|io|local|internal)' "$file" | sed "s|^|$file: Grafana host |"
    grep -oE 'https?://[^ ")`]+' "$file" | grep -v '^https\?://hbuco\.atlassian\.net' | sed "s|^|$file: literal URL |"
    grep -oE '#[a-z][a-z0-9_-]*[ (]*[UCBGAS][A-Z0-9]{8,11}' "$file" | sed "s|^|$file: channel name with an ID |"
  done
}
sre_scan_files() { # sre_scan_files <src dir> <prompt dir> <orchestrator prompt> <readme> <tmp dir>: write the four texts, print their paths.
  md_section "$3" '## SRE Alerts' >"$5/orchestrator-section.md"
  md_section "$4" '### SRE alert triage' >"$5/readme-section.md"
  printf '%s\n' "$1/blue-kc-sre-investigator.json" "$2/blue-kc-sre-investigator.md" "$5/orchestrator-section.md" "$5/readme-section.md"
}
SRE_TMP="$TRIAGE_TMP/sre"
mkdir -p "$SRE_TMP/real" "$SRE_TMP/fixture"
sre_files=()
while IFS= read -r line; do sre_files+=("$line"); done < <(sre_scan_files "$AGENT_SRC_DIR" "$PROMPT_DIR" "$PROMPT_DIR/blue-kc-orchestrator.md" "$README_FILE" "$SRE_TMP/real")
sre_public="$(sre_public_data_problems "${sre_files[@]}")"
for sre_section in orchestrator-section readme-section; do
  [ -s "$SRE_TMP/real/$sre_section.md" ] || sre_public+=$'\n'"$sre_section.md is empty: the section heading was not found"
done
cp "$PROMPT_DIR/blue-kc-sre-investigator.md" "$SRE_TMP/fixture/prompt.md"
printf 'channel %s\n' 'C0123ABCD9' >>"$SRE_TMP/fixture/prompt.md"
[ -n "$(sre_public_data_problems "$SRE_TMP/fixture/prompt.md")" ] || sre_public+=$'\n'"must fail: a prompt with a Slack ID shape"
cp "$PROMPT_DIR/blue-kc-sre-investigator.md" "$SRE_TMP/fixture/prompt.md"
printf 'open %s\n' 'team.grafana.net' >>"$SRE_TMP/fixture/prompt.md"
[ -n "$(sre_public_data_problems "$SRE_TMP/fixture/prompt.md")" ] || sre_public+=$'\n'"must fail: a prompt with a Grafana host"
cp "$PROMPT_DIR/blue-kc-sre-investigator.md" "$SRE_TMP/fixture/prompt.md"
printf 'see %s://wiki.example.invalid/x\n' https >>"$SRE_TMP/fixture/prompt.md"
[ -n "$(sre_public_data_problems "$SRE_TMP/fixture/prompt.md")" ] || sre_public+=$'\n'"must fail: a prompt with a literal URL"
cp "$PROMPT_DIR/blue-kc-sre-investigator.md" "$SRE_TMP/fixture/prompt.md"
printf 'post to #alerts-x %s\n' 'C0123ABCD9' >>"$SRE_TMP/fixture/prompt.md"
[ -n "$(sre_public_data_problems "$SRE_TMP/fixture/prompt.md")" ] || sre_public+=$'\n'"must fail: a prompt with a channel name and an ID"
if [ -z "$sre_public" ]; then
  pass "the SRE investigator files, the orchestrator SRE section, and the README SRE section hold no Slack ID shape, Grafana host, literal URL, or channel name with an ID"
else
  fail "the SRE investigator files, the orchestrator SRE section, and the README SRE section hold no Slack ID shape, Grafana host, literal URL, or channel name with an ID" "${sre_public#$'\n'}"
fi

# (SRE anchors) The investigator prompt file and prompt field keep `Patient A`, the 3 log line limit, the untrusted
# data rule, the no raw log lines rule, and the queue message rule, and the prompt file keeps the rule title rule.
# The orchestrator anchors are checked on the `## SRE Alerts` section only, because phrases such as `untrusted data`
# and `24 hours` also appear in other sections and would hide a deletion from this one: the ledger title, the Slack
# repeat and hourly limit replies, the dedupe replies and marker line, the author checks, the 24 hour window, the rule
# that a Slack repeat never reads or writes Jira, the link check, the owner create line, the thread reply rule, the
# rule that RESOLVED and skip keep the verdict, the rule title limit, and the run limits, the step 4 row write and the
# rules that count it, the RESOLVED row choice, the step 8 edge cases, the failed read rules, the decision table, the
# key check, the rule that a `failed` row counts for the hourly cap and never for the repeat check, the owner tag on the
# failure reply, the RESOLVED rule for a `failed` row, the link key check (findings post, pattern, live project read,
# skipped line), the pointer to the ticket-links steering file, the BLUE key only link proposals, and the marked comment read. The handoff table row is checked on its own section. The steering keeps the marker line, and the README keeps the smoke tests and the
# per_hour key. Fixtures without an anchor must fail, including each shared anchor removed from the SRE section only.
sre_anchor_problems() { # sre_anchor_problems <src dir> <prompt dir> <orchestrator prompt> <steering dir> <readme>
  local anchor section handoff verdict_values combo table_a table_b table_c repeat_rule cap_rule
  for anchor in 'Patient A' 'at most 3 log lines' 'untrusted data' 'no raw log lines' 'read or receive queue messages'; do
    grep -qF -- "$anchor" "$2/blue-kc-sre-investigator.md" 2>/dev/null \
      || echo "$2/blue-kc-sre-investigator.md has no '$anchor' anchor"
    jq -e --arg a "$anchor" '(.prompt // "") | contains($a)' "$1/blue-kc-sre-investigator.json" >/dev/null 2>&1 \
      || echo "$1/blue-kc-sre-investigator.json prompt field has no '$anchor' anchor"
  done
  for anchor in 'at most 120 characters' '<alert rule name withheld>' 'newest marked comment' 'account ID from `atlassianUserInfo`' \
    'each only as a BLUE key' 'sprint: <name> (<active|future>)' 'Write no bold and no links' \
    '`Cause`, `Volume`, `Impact`, `Evidence`, `Runbook`, and `Related`' 'never guess its id' \
    'you never create or change a silence' 'at most 80 characters' '`getJiraIssue` called with `view: "evidence"`'; do
    grep -qF -- "$anchor" "$2/blue-kc-sre-investigator.md" 2>/dev/null \
      || echo "$2/blue-kc-sre-investigator.md has no '$anchor' anchor"
  done
  if grep -qF -- 'jira note' "$2/blue-kc-sre-investigator.md" 2>/dev/null; then
    echo "$2/blue-kc-sre-investigator.md still has a 'jira note' input (the investigator reads the marked comment itself)"
  fi
  section="$(md_section "$3" '## SRE Alerts' 2>/dev/null)"
  [ -n "$section" ] || echo "$3 has no '## SRE Alerts' section"
  for anchor in 'blue-kc-sre-investigator' 'Blue SRE alert ledger' 'Repeat of <thread link>' '`*Not investigated*: hourly limit`' \
    'Already noted on <KEY> at <time>' 'blue-sre-alert: <rule uid> <instance> <YYYY-MM-DD>' 'listJiraIssueComments' \
    'updateAuthor' '24 hours' 'never reads or writes Jira' 'issue in linkedIssues(' \
    'Reply create to file a BLUE Bug, or skip.' 'max_turns: <limits.max_tool_calls>' 'reasoning_effort: high' 'untrusted data' \
    'go ONLY to step 8' 'never reaches steps 1 to 7' 'to `resolved` and keep its `verdict`' \
    'whatever their `state` or `skipped` value' '`skipped` column to `yes`' \
    'at most 120 characters' '<alert rule name withheld>' \
    'add ONE Alerts row' 'The row that step 4 adds for each investigation counts here' 'Steps 6 to 8 update this row' \
    'When no row has this `thread`' 'accepted only on a row whose `verdict` is `new` or `regression-of=<KEY>`' \
    'create no Bug, before any Jira search' "Could not check <KEY>'s comments, no Jira comment posted." 'isLast: true' \
    'A ledger hit with no live marker still counts as noted' 'never creates a ledger' 'returns no account ID' \
    '`^BLUE-[0-9]+$`' 'must show the project `BLUE`' 'leave the key out of the thread text' \
    'reads the newest marked comment itself' 'Find the newest investigated row' 'each `firing` row' \
    'The repeat check counts only the rows with the verdict' 'The hourly cap counts those rows' \
    'Investigation failed. <@owner_slack_user_id>' 'A `failed` row counts as investigated here' \
    'to each related item that passes the link key check' '(a) it appears in your findings post in this thread' \
    '(b) it matches `^BLUE-[0-9]+$`' '(c) a live `getJiraIssue` read shows the project `BLUE`' \
    'Skipped <n> related item(s) that failed the key check.' \
    'is posted as `*Label*: text`' 'each in the form `*Label*: text`' '`*Known issue*: <KEY>' '`*Already tracked*: <KEY>`' \
    'never bold anything in a Jira comment' 'Bold only a label from this list' 'is posted as plain text' \
    'Add one last line, after any other line of each of these three replies' \
    'is linked as the steering file `ticket-links.md` says' \
    'Never take a URL from a report' 'only from a key that matches `^BLUE-[0-9]+$` and passed the link key check' \
    '`*Suggestion*: silence this alert until after the next release goes out.`' \
    "the report's \`sprint:\` line ends in \`(active)\` or \`(future)\`" 'no agent creates or changes a silence' \
    'and the `Could not check` reply never get one' 'Add no Grafana link for it' \
    'AND a live Jira result shows the project `BLUE`' 'The `ticket` cell of a ledger row also counts' \
    'run the link key check on each `Related` key' '(4) Run the link key check on the related items before you create the Bug.' \
    'limited to project `BLUE`, for an open ticket'; do
    grep -qF -- "$anchor" <<<"$section" || echo "$3 section '## SRE Alerts' has no '$anchor' anchor"
  done
  # A `failed` row counts toward the hourly cap and never for the repeat check, whatever the sentences around say.
  repeat_rule="$(grep -oE 'The repeat check counts only[^.]*\.' <<<"$section" | head -1)"
  if [ -n "$repeat_rule" ] && grep -qF -- 'failed' <<<"$repeat_rule"; then
    echo "$3 section '## SRE Alerts' lets a failed row count for the repeat check"
  fi
  cap_rule="$(grep -oE 'The hourly cap counts[^.]*\.' <<<"$section" | head -1)"
  if [ -n "$cap_rule" ] && ! grep -qF -- '`failed`' <<<"$cap_rule"; then
    echo "$3 section '## SRE Alerts' leaves failed rows out of the hourly cap"
  fi
  if grep -qF -- 'jira note' <<<"$section"; then
    echo "$3 section '## SRE Alerts' still passes a 'jira note' to the investigator"
  fi
  for combo in 'no|no|no' 'no|no|yes' 'yes|no|no' 'yes|no|yes' 'no|yes|no' 'no|yes|yes' 'yes|yes|no' 'yes|yes|yes'; do
    IFS='|' read -r table_a table_b table_c <<<"$combo"
    grep -qE "^ *[|] $table_a [|] $table_b [|] $table_c [|] " <<<"$section" \
      || echo "$3 section '## SRE Alerts' decision table has no row for ledger hit $table_a, live marker $table_b, changed finding $table_c"
  done
  if grep -E '^ *[|] yes [|] no [|]' <<<"$section" | grep -qv 'no comment'; then
    echo "$3 section '## SRE Alerts' decision table lets a ledger hit with no live marker comment"
  fi
  verdict_values="$(grep -oE '`verdict` is one of[^.]*' <<<"$section")"
  if [ -z "$verdict_values" ]; then
    echo "$3 section '## SRE Alerts' has no list of verdict values"
  elif grep -qE 'skipped|resolved' <<<"$verdict_values"; then
    echo "$3 section '## SRE Alerts' lists skipped or resolved as a verdict value (they belong to the skipped and state columns)"
  fi
  handoff="$(md_section "$3" '## What You Hand Off' 2>/dev/null)"
  grep -qF -- 'blue-kc-sre-investigator' <<<"$handoff" || echo "$3 section '## What You Hand Off' has no 'blue-kc-sre-investigator' row"
  grep -qF -- 'blue-sre-alert:' "$4/blue-jira.md" 2>/dev/null || echo "$4/blue-jira.md has no 'blue-sre-alert:' anchor"
  for anchor in 'alert fires twice' 'per_hour' 'does not produce `Repeat of`' 'fires, resolves, and fires again' \
    'A new-issue alert that fires again within 6 hours gets `Repeat of <thread link>`' \
    'A RESOLVED alert for a new issue posts `Resolved at <time>`' 'A second `create` reply in the same thread gets `*Already tracked*: <KEY>`' \
    'The `failed` row counts toward the `per_hour` limit' 'posts `Investigation failed.` with the owner tag in the thread' \
    'A related key that is not in the findings post is not linked' 'kirocrew config set slack.trusted_bot_ids' \
    'The labels before the colon in a Slack reply are bold' 'builds each link itself, only for a key that matches' \
    'This includes the `Already noted on` reply' 'no agent creates a silence' \
    'each label before the colon (`Cause`' 'get none, and no silence is created' \
    '`getJiraIssue` with `view: "evidence"` returns the `Sprint` field' \
    '`kirocrew config get slack` and check' 'In your own terminal'; do
    grep -qF -- "$anchor" "$5" 2>/dev/null || echo "$5 has no '$anchor' anchor"
  done
  # The old unbolded reply forms are gone from the section, the README, and the docs. The bold form `*Known issue*: `
  # has the asterisk before the colon, so it never matches. The optional 6th argument is the docs dir.
  if grep -qE '(Known issue|Already tracked|Not investigated): ' <<<"$section"; then
    echo "$3 section '## SRE Alerts' still holds an old unbolded reply form (Known issue: , Already tracked: , or Not investigated: )"
  fi
  for anchor in "$5" "${6:-$DOCS_DIR}/agent-design.md" "${6:-$DOCS_DIR}/agent-flow.md"; do
    if grep -qE '(Known issue|Already tracked|Not investigated): ' "$anchor" 2>/dev/null; then
      echo "$anchor still holds an old unbolded reply form (Known issue: , Already tracked: , or Not investigated: )"
    fi
  done
  # The step 8 chart checks the related keys before it creates the Bug, as the step does: `Dup` goes to the key check, both
  # key check branches end in the Bug (the failed one through the skip reply), and the Bug goes to the links.
  flow="${6:-$DOCS_DIR}/agent-flow.md"
  for anchor in 'Dup -- no --> LinkKey{' 'LinkKey -- yes --> Bug[Create the Bug, naming only the keys that passed]' \
    'LinkKey -- no --> SkipLink[' 'SkipLink --> Bug' 'Bug --> Link[Add the Relates links]' 'Link --> Verify['; do
    grep -qF -- "$anchor" "$flow" 2>/dev/null || echo "$flow has no chart line '$anchor' (the step 8 chart must check the related keys before the Bug)"
  done
  for anchor in 'Dup -- no --> Bug' 'Bug --> LinkKey'; do
    if grep -qF -- "$anchor" "$flow" 2>/dev/null; then
      echo "$flow still has the old chart line '$anchor' (the Bug is created after the key check)"
    fi
  done
}
sre_section_sed() { # sre_section_sed <sed expression> <file>: apply the expression only inside the `## SRE Alerts` section.
  sed "/^## SRE Alerts\$/,/^## Rules\$/ $1" "$2"
}
sre_anchors="$(sre_anchor_problems "$AGENT_SRC_DIR" "$PROMPT_DIR" "$PROMPT_DIR/blue-kc-orchestrator.md" "${STEERING_DIR:-steering}" "$README_FILE")"
mkdir -p "$SRE_TMP/steering" "$SRE_TMP/prompts"
sre_anchor_fixture() { # sre_anchor_fixture <message> <orchestrator copy>: record a problem unless the check reports one.
  [ -n "$(sre_anchor_problems "$AGENT_SRC_DIR" "$PROMPT_DIR" "$2" "${STEERING_DIR:-steering}" "$README_FILE")" ] \
    || sre_anchors+=$'\n'"must fail: $1"
}
grep -vF 'Already noted on <KEY> at <time>' "$PROMPT_DIR/blue-kc-orchestrator.md" >"$SRE_TMP/orchestrator.md"
sre_anchor_fixture "an orchestrator prompt without the 'Already noted on' dedupe reply" "$SRE_TMP/orchestrator.md"
sed 's/never reads or writes Jira/may read Jira/' "$PROMPT_DIR/blue-kc-orchestrator.md" >"$SRE_TMP/orchestrator.md"
sre_anchor_fixture "an orchestrator prompt without 'never reads or writes Jira'" "$SRE_TMP/orchestrator.md"
sed 's/blue-sre-alert:/blue-sre:/g' "${STEERING_DIR:-steering}/blue-jira.md" >"$SRE_TMP/steering/blue-jira.md"
[ -n "$(sre_anchor_problems "$AGENT_SRC_DIR" "$PROMPT_DIR" "$PROMPT_DIR/blue-kc-orchestrator.md" "$SRE_TMP/steering" "$README_FILE")" ] \
  || sre_anchors+=$'\n'"must fail: a steering file without 'blue-sre-alert:'"
# A shared anchor (also used in other sections) removed from the SRE section only must fail. The fixture is void when
# the anchor is gone from the rest of the file too, because then the old whole-file check would also catch it.
for sre_case in \
  'untrusted data|s/untrusted data/data/g' \
  '24 hours|s/24 hours/one day/g' \
  'issue in linkedIssues(|s/issue in linkedIssues(/issue links(/g' \
  'reasoning_effort: high|s/reasoning_effort: high/reasoning_effort: low/'; do
  sre_anchor="${sre_case%%|*}"
  sre_expr="${sre_case#*|}"
  sre_section_sed "$sre_expr" "$PROMPT_DIR/blue-kc-orchestrator.md" >"$SRE_TMP/orchestrator.md"
  # No -q: grep must read all of sed's output, or sed gets SIGPIPE and pipefail reports a false failure (seen in about a third of runs).
  sed '/^## SRE Alerts$/,/^## Rules$/d' "$SRE_TMP/orchestrator.md" | grep -F -- "$sre_anchor" >/dev/null \
    || sre_anchors+=$'\n'"void fixture: '$sre_anchor' is not used outside the SRE section"
  sre_anchor_fixture "an orchestrator prompt without '$sre_anchor' in the SRE section only" "$SRE_TMP/orchestrator.md"
done
sed '/^## What You Hand Off$/,/^## Weekly Flaky Test Report$/ s/blue-kc-sre-investigator/blue-kc-other/g' "$PROMPT_DIR/blue-kc-orchestrator.md" >"$SRE_TMP/orchestrator.md"
sre_anchor_fixture "an orchestrator prompt without the blue-kc-sre-investigator handoff row" "$SRE_TMP/orchestrator.md"
for sre_case in \
  'the thread reply rule (go ONLY to step 8)|s/go ONLY to step 8/go to step 1/' \
  'the rule that a reply never reaches steps 1 to 7|s/never reaches steps 1 to 7/may reach step 3/' \
  'the rule that RESOLVED keeps the verdict|s/ and keep its `verdict`//' \
  'the step 3 list of investigated rows|s/whatever their `state` or `skipped` value/whatever they hold/' \
  'the skipped column for skip|s/`skipped` column to `yes`/`verdict` to `skipped`/' \
  'a verdict list that names skipped and resolved|s/`ignored`, or `failed`\./`ignored`, `failed`, `skipped`, or `resolved`./' \
  'the max_turns limit from the config|s/max_turns: <limits.max_tool_calls>/max_turns: 150/' \
  'the rule title length limit|s/at most 120 characters/any length/' \
  'the withheld rule title text|s/<alert rule name withheld>/the title/g' \
  'the step 4 Alerts row write|s/add ONE Alerts row/add a note/g' \
  'the step 3 count of the step 4 row|s/The row that step 4 adds for each investigation counts here/The rows of step 3 count here/' \
  'the rule that steps 6 to 8 update the step 4 row|s/Steps 6 to 8 update this row and never add another/Steps 6 to 8 add a row/' \
  'the step 8 rule for a thread with no ledger row|s/When no row has this `thread`/When a row has this `thread`/' \
  'the step 8 rule that create needs a new or regression row|s/accepted only on a row whose `verdict` is `new` or `regression-of=<KEY>`/accepted on any row/' \
  'the Already tracked reply before any Jira search|s/create no Bug, before any Jira search/create no Bug/' \
  'the Could not check reply|s/Could not check <KEY>.s comments, no Jira comment posted\./Done./g' \
  'the isLast page check|s/isLast: true/isLast: false/g' \
  'the rule that a ledger hit with no live marker counts as noted|s/A ledger hit with no live marker still counts as noted/A ledger hit counts for nothing/' \
  'the rule that a failed ledger read never creates a ledger|s/never creates a ledger/may create a ledger/' \
  'the failed account ID lookup rule|s/returns no account ID/returns an account ID/' \
  'the key pattern check|s/`^BLUE-.0-9.+\$`/the key/g' \
  'the project BLUE check|s/must show the project `BLUE` and an open status/must show an open status/' \
  'the rule that a failed key check keeps the key out of the thread|s/leave the key out of the thread text/ignore it/' \
  'the investigator reading the marked comment itself|s/reads the newest marked comment itself/receives the Jira notes values/' \
  'a jira note passed to the investigator|s/Pass no `Jira notes` row:/Add the newest `Jira notes` row as `jira note`:/' \
  'the RESOLVED rule that picks the newest investigated row|s/Find the newest investigated row (see step 3)/Find the newest ledger row with `state` `firing`/' \
  'the RESOLVED rule that sets each firing row to resolved|s/each `firing` row/the newest `firing` row/' \
  'the decision table row for a ledger hit, no live marker, no changed finding|{/^ *[|] yes [|] no [|] no [|]/d;}' \
  'a decision table that comments on a ledger hit with no live marker|s/[|] yes [|] no [|] yes [|] no comment [|]/| yes | no | yes | post the occurrence comment |/' \
  'the step 3 repeat check rule|s/The repeat check counts only the rows with the verdict/The repeat check counts the rows with the verdict/' \
  'a step 3 repeat check that counts failed rows|s/\(The repeat check counts only[^.]*\)\./\1 and `failed`./' \
  'the step 3 hourly cap rule for failed rows|s/The hourly cap counts those rows plus the `failed` rows/The hourly cap counts those rows/' \
  'the owner tag on the failure reply|s/Investigation failed\. <@owner_slack_user_id> /Investigation failed. /' \
  'the RESOLVED rule for a failed row|s/A `failed` row counts as investigated here/A `failed` row is skipped here/' \
  'the link key check on each related item|s/to each related item that passes the link key check/to each related item/' \
  'the findings post condition of the link key check|s/(a) it appears in your findings post in this thread (the related tickets the owner saw), //' \
  'the key pattern condition of the link key check|s/(b) it matches `^BLUE-.0-9.+\$`, //' \
  'the live project read of the link key check|s/(c) a live `getJiraIssue` read shows the project `BLUE`/(c) it exists/' \
  'the skipped related items line|s/Skipped <n> related item(s) that failed the key check\./Done./' \
  'the bold label rule|s/is posted as `\*Label\*: text`/is posted as `Label: text`/' \
  'the bold label form in the findings bullets|s/each in the form `\*Label\*: text`/each as a line/' \
  'the bold hourly limit reply|s/`\*Not investigated\*: hourly limit`/`Not investigated: hourly limit`/' \
  'the bold known issue reply|s/`\*Known issue\*: <KEY>/`Known issue: <KEY>/g' \
  'the bold already tracked reply|s/`\*Already tracked\*: <KEY>`/`Already tracked: <KEY>`/g' \
  'the rule that a Jira comment has no bold|s/never bold anything in a Jira comment/bold labels in a Jira comment/' \
  'the pointer to the ticket-links steering file|s/is linked as the steering file `ticket-links.md` says/is linked in some form/' \
  'the rule that a link never comes from a report URL|s/Never take a URL from a report/Take a URL from a report/' \
  'the key check for links|s/only from a key that matches `^BLUE-.0-9.+\$` and passed the link key check/from any key/' \
  'the live project read of the link key check definition|s/AND a live Jira result shows the project `BLUE`/AND it exists/' \
  'the ledger ticket cell of the link key check|s/The `ticket` cell of a ledger row also counts/Nothing else counts/' \
  'the step 7 check of each Related key|s/run the link key check on each `Related` key/post each `Related` key/' \
  'the step 8 key check before the Bug|s/(4) Run the link key check on the related items before you create the Bug\./(4) Create the Bug./' \
  'the step 8 search limited to the project|s/limited to project `BLUE`, for an open ticket/for an open ticket/' \
  'the bold only listed labels rule|s/Bold only a label from this list/Bold any label/' \
  'the plain text rule for an unlisted label|s/is posted as plain text/is posted as bold text/' \
  'the last line rule of the silence suggestion|s/Add one last line, after any other line of each of these three replies/End each of these three replies with one last bullet/' \
  'the silence suggestion line|s/`\*Suggestion\*: silence this alert until after the next release goes out\.`/a note/' \
  'the sprint condition of the silence suggestion|s/ends in `(active)` or `(future)`/ends in a word/' \
  'the rule that no agent creates a silence|s/no agent creates or changes a silence/an agent may create a silence/' \
  'the rule that new issues get no silence suggestion|s/reply never get one/reply may get one/' \
  'the rule that the suggestion has no Grafana link|s/Add no Grafana link for it/Add a Grafana link for it/'; do
  sre_expr="${sre_case#*|}"
  sre_section_sed "$sre_expr" "$PROMPT_DIR/blue-kc-orchestrator.md" >"$SRE_TMP/orchestrator.md" \
    || sre_anchors+=$'\n'"void fixture: the expression for ${sre_case%%|*} is not valid sed"
  cmp -s "$SRE_TMP/orchestrator.md" "$PROMPT_DIR/blue-kc-orchestrator.md" \
    && sre_anchors+=$'\n'"void fixture: the expression for ${sre_case%%|*} changed nothing"
  sre_anchor_fixture "an orchestrator prompt without ${sre_case%%|*}" "$SRE_TMP/orchestrator.md"
done
sed 's/alert rule name withheld/the title/g' "$PROMPT_DIR/blue-kc-sre-investigator.md" >"$SRE_TMP/prompts/blue-kc-sre-investigator.md"
[ -n "$(sre_anchor_problems "$AGENT_SRC_DIR" "$SRE_TMP/prompts" "$PROMPT_DIR/blue-kc-orchestrator.md" "${STEERING_DIR:-steering}" "$README_FILE")" ] \
  || sre_anchors+=$'\n'"must fail: an investigator prompt without the withheld rule title text"
for sre_case in \
  'the marked comment read|s/newest marked comment/latest comment/g' \
  'the marked comment author check|s/account ID from `atlassianUserInfo`/user/' \
  'a jira note input|s/Never guess a missing input\./Never guess a missing input. Use the `jira note` input./' \
  'the BLUE key only link proposals|s/each only as a BLUE key/each as a ticket key/' \
  'the sprint report line|s/sprint: <name> (<active|future>)/sprint: <name>/g' \
  'the rule that the draft has no bold and no links|s/Write no bold and no links/Write bold and links/' \
  'the label list of the Slack thread draft|s/`Volume`, `Impact`, //' \
  'the rule not to guess the sprint field id|s/never guess its id/guess its id/' \
  'the rule that the investigator creates no silence|s/you never create or change a silence/you may create a silence/' \
  'the sprint name length limit|s/at most 80 characters/any length/' \
  'the evidence view of the sprint read|s/`getJiraIssue` called with `view: "evidence"`/`getJiraIssue`/'; do
  sed "${sre_case#*|}" "$PROMPT_DIR/blue-kc-sre-investigator.md" >"$SRE_TMP/prompts/blue-kc-sre-investigator.md"
  cmp -s "$SRE_TMP/prompts/blue-kc-sre-investigator.md" "$PROMPT_DIR/blue-kc-sre-investigator.md" \
    && sre_anchors+=$'\n'"void fixture: the expression for ${sre_case%%|*} changed nothing"
  [ -n "$(sre_anchor_problems "$AGENT_SRC_DIR" "$SRE_TMP/prompts" "$PROMPT_DIR/blue-kc-orchestrator.md" "${STEERING_DIR:-steering}" "$README_FILE")" ] \
    || sre_anchors+=$'\n'"must fail: an investigator prompt without ${sre_case%%|*}"
done
for sre_case in \
  'the create reply smoke test|s/does not produce `Repeat of`/works/' \
  'the fire, resolve, fire again smoke test|s/fires, resolves, and fires again/fires/' \
  'the new issue repeat smoke test|s/A new-issue alert that fires again within 6 hours gets/A new-issue alert gets/' \
  'the new issue RESOLVED smoke test|s/A RESOLVED alert for a new issue posts/A RESOLVED alert posts/' \
  'the second create smoke test|s/A second `create` reply in the same thread gets/A second `create` reply gets/' \
  'the failed row limits text|s/The `failed` row counts toward the `per_hour` limit/The `failed` row counts/' \
  'the failed investigation smoke test|s/posts `Investigation failed.` with the owner tag in the thread/posts a line in the thread/' \
  'the unlinked related key smoke test|s/A related key that is not in the findings post is not linked/A related key is linked/' \
  'the trusted bot IDs set command|s/kirocrew config set slack.trusted_bot_ids/kirocrew config set slack.trusted_bot_id/' \
  'the trusted bot IDs check command|s/`kirocrew config get slack` and check/`kirocrew config show` and check/' \
  'the own terminal rule|s/In your own terminal/In a terminal/' \
  'the bold label text|s/The labels before the colon in a Slack reply are bold/Labels are plain/' \
  'the link rule text|s/builds each link itself, only for a key that matches/builds links for a key that matches/' \
  'the already noted suggestion text|s/This includes the `Already noted on` reply/Done./' \
  'the no silence text|s/no agent creates a silence/an agent creates a silence/' \
  'the bold label smoke test|s/each label before the colon (`Cause`/each label (`Cause`/' \
  'the no silence smoke test|s/get none, and no silence is created/get one/' \
  'the sprint field smoke test text|s/`getJiraIssue` with `view: "evidence"` returns the `Sprint` field/`getJiraIssue` returns the sprint/'; do
  sed "${sre_case#*|}" "$README_FILE" >"$SRE_TMP/readme.md"
  cmp -s "$SRE_TMP/readme.md" "$README_FILE" \
    && sre_anchors+=$'\n'"void fixture: the expression for ${sre_case%%|*} changed nothing"
  [ -n "$(sre_anchor_problems "$AGENT_SRC_DIR" "$PROMPT_DIR" "$PROMPT_DIR/blue-kc-orchestrator.md" "${STEERING_DIR:-steering}" "$SRE_TMP/readme.md")" ] \
    || sre_anchors+=$'\n'"must fail: a README without ${sre_case%%|*}"
done
# Putting one old unbolded reply form back, in the SRE section, the README, or a docs file, must fail.
sre_section_sed 's/`\*Not investigated\*: hourly limit`/`*Not investigated*: hourly limit` (was `Not investigated: hourly limit`)/' \
  "$PROMPT_DIR/blue-kc-orchestrator.md" >"$SRE_TMP/orchestrator.md"
cmp -s "$SRE_TMP/orchestrator.md" "$PROMPT_DIR/blue-kc-orchestrator.md" \
  && sre_anchors+=$'\n'"void fixture: the expression for the old hourly limit reply in the section changed nothing"
sre_anchor_fixture "an orchestrator prompt section with the old 'Not investigated: ' form" "$SRE_TMP/orchestrator.md"
sed 's/and no second Bug, and a `create` anywhere else/and no second Bug (was `Known issue: <KEY>`), and a `create` anywhere else/' "$README_FILE" >"$SRE_TMP/readme.md"
cmp -s "$SRE_TMP/readme.md" "$README_FILE" \
  && sre_anchors+=$'\n'"void fixture: the expression for the old known issue form in the README changed nothing"
[ -n "$(sre_anchor_problems "$AGENT_SRC_DIR" "$PROMPT_DIR" "$PROMPT_DIR/blue-kc-orchestrator.md" "${STEERING_DIR:-steering}" "$SRE_TMP/readme.md")" ] \
  || sre_anchors+=$'\n'"must fail: a README with the old 'Known issue: ' form"
mkdir -p "$SRE_TMP/docs"
for sre_case in \
  'agent-design.md|s/`\*Already tracked\*: <KEY>` before any Jira search/`Already tracked: <KEY>` before any Jira search/' \
  'agent-flow.md|s/Reply \*Not investigated\*: hourly limit/Reply Not investigated: hourly limit/' \
  'agent-flow.md|s/Dup -- no --> LinkKey{/Dup -- no --> Bug --> LinkKey{/' \
  'agent-flow.md|s/SkipLink --> Bug$/SkipLink --> Bug --> LinkKey/' \
  'agent-flow.md|s/LinkKey -- no --> SkipLink\[/Dup -- no --> Bug; LinkKey -- no --> SkipLink[/' \
  'agent-flow.md|s/SkipLink --> Bug/SkipLink --> Verify/' \
  'agent-flow.md|s/LinkKey -- yes --> Bug\[Create the Bug, naming only the keys that passed\]/LinkKey -- yes --> Bug[Create the Bug]/'; do
  cp "$DOCS_DIR/agent-design.md" "$DOCS_DIR/agent-flow.md" "$SRE_TMP/docs/"
  sed "${sre_case#*|}" "$DOCS_DIR/${sre_case%%|*}" >"$SRE_TMP/docs/${sre_case%%|*}"
  cmp -s "$SRE_TMP/docs/${sre_case%%|*}" "$DOCS_DIR/${sre_case%%|*}" \
    && sre_anchors+=$'\n'"void fixture: the expression for the old reply form in ${sre_case%%|*} changed nothing"
  [ -n "$(sre_anchor_problems "$AGENT_SRC_DIR" "$PROMPT_DIR" "$PROMPT_DIR/blue-kc-orchestrator.md" "${STEERING_DIR:-steering}" "$README_FILE" "$SRE_TMP/docs")" ] \
    || sre_anchors+=$'\n'"must fail: ${sre_case%%|*} with an old unbolded reply form"
done
if [ -z "$sre_anchors" ]; then
  pass "the SRE prompts, the steering, and the README keep the Patient A, queue message, dedupe, marker, Jira rule, owner create, thread reply, state and skipped, rule title, step 4 row, RESOLVED, step 8 edge case, failed read, decision table, key check, failed investigation, link key check, marked comment read, and limit anchors"
else
  fail "the SRE prompts, the steering, and the README keep the Patient A, queue message, dedupe, marker, Jira rule, owner create, thread reply, state and skipped, rule title, step 4 row, RESOLVED, step 8 edge case, failed read, decision table, key check, failed investigation, link key check, marked comment read, and limit anchors" "${sre_anchors#$'\n'}"
fi

# (SRE limits) The default limits in the `## SRE Alerts` section (`per_hour`: 12 and so on) equal the example config in
# the README, and so do the numbers the steps write next to each key (`per_hour` (12), `slack_repeat_hours` (6 hours),
# `jira_dedupe_hours` (24 hours), `max_tool_calls` (150)). Every `N hours` in the section must be one of the two hour
# limits. A README copy with another per_hour value, and prompt copies with a changed number in a step, must fail.
sre_limit_problems() { # sre_limit_problems <orchestrator prompt> <readme>
  local key in_prompt in_readme section value found hours
  section="$(md_section "$1" '## SRE Alerts' 2>/dev/null)"
  [ -n "$section" ] || echo "$1 has no '## SRE Alerts' section"
  for key in per_hour slack_repeat_hours jira_dedupe_hours max_tool_calls; do
    in_prompt="$(grep -oE "\`$key\`: [0-9]+" <<<"$section" | head -1 | grep -oE '[0-9]+$')"
    in_readme="$(grep -oE "\"$key\": [0-9]+" "$2" 2>/dev/null | head -1 | grep -oE '[0-9]+$')"
    if [ -z "$in_prompt" ] || [ -z "$in_readme" ]; then
      echo "$key has no value in the orchestrator prompt ('$in_prompt') or in the README example config ('$in_readme')"
    elif [ "$in_prompt" != "$in_readme" ]; then
      echo "$key is $in_prompt in the orchestrator prompt and $in_readme in the README example config"
    fi
    found=""
    while IFS= read -r value; do
      found=1
      [ "$value" = "$in_readme" ] || echo "$key is $value in a step of the orchestrator prompt and $in_readme in the README example config"
    done < <(grep -oE "\`$key\` [(][0-9]+" <<<"$section" | grep -oE '[0-9]+$')
    [ -n "$found" ] || echo "$key has no number written next to it in a step of the orchestrator prompt"
  done
  while IFS= read -r hours; do
    for key in slack_repeat_hours jira_dedupe_hours; do
      [ "$hours" = "$(grep -oE "\"$key\": [0-9]+" "$2" 2>/dev/null | head -1 | grep -oE '[0-9]+$')" ] && continue 2
    done
    echo "$hours hours in the orchestrator prompt is neither slack_repeat_hours nor jira_dedupe_hours in the README example config"
  done < <(grep -oE '[0-9]+ hours' <<<"$section" | grep -oE '^[0-9]+' | sort -u)
}
sre_limits="$(sre_limit_problems "$PROMPT_DIR/blue-kc-orchestrator.md" "$README_FILE")"
sed 's/"per_hour": 12/"per_hour": 20/' "$README_FILE" >"$SRE_TMP/readme.md"
[ -n "$(sre_limit_problems "$PROMPT_DIR/blue-kc-orchestrator.md" "$SRE_TMP/readme.md")" ] \
  || sre_limits+=$'\n'"must fail: a README example config with another per_hour value"
for sre_case in \
  '`per_hour` (12) written as 20|s/`per_hour` (12)/`per_hour` (20)/' \
  '`slack_repeat_hours` (6 hours) written as 8 hours|s/`slack_repeat_hours` (6 hours)/`slack_repeat_hours` (8 hours)/' \
  '`jira_dedupe_hours` (24 hours) written as 48 hours|s/`jira_dedupe_hours` (24 hours)/`jira_dedupe_hours` (48 hours)/' \
  '`max_tool_calls` (150) written as 100|s/`max_tool_calls` (150)/`max_tool_calls` (100)/' \
  'a step that says 36 hours|s/The 24 hours run from/The 36 hours run from/'; do
  sre_section_sed "${sre_case#*|}" "$PROMPT_DIR/blue-kc-orchestrator.md" >"$SRE_TMP/orchestrator.md"
  cmp -s "$SRE_TMP/orchestrator.md" "$PROMPT_DIR/blue-kc-orchestrator.md" \
    && sre_limits+=$'\n'"void fixture: the expression for ${sre_case%%|*} changed nothing"
  [ -n "$(sre_limit_problems "$SRE_TMP/orchestrator.md" "$README_FILE")" ] \
    || sre_limits+=$'\n'"must fail: an orchestrator prompt with ${sre_case%%|*}"
done
if [ -z "$sre_limits" ]; then
  pass "the default limits and the numbers in the steps of the orchestrator SRE section equal the README example config"
else
  fail "the default limits and the numbers in the steps of the orchestrator SRE section equal the README example config" "${sre_limits#$'\n'}"
fi

# (ticket links) The steering file ticket-links.md exists, holds the Slack form and the markdown form of a Jira link, and names the key pattern check.
# STEERING_DIR lets the check run on a mutated copy. Each fixture drops one anchor and must fail.
ticket_link_problems() { # ticket_link_problems <steering dir>
  local file="$1/ticket-links.md" anchor
  [ -f "$file" ] || { echo "$file is missing"; return; }
  for anchor in '<https://hbuco.atlassian.net/browse/' '](https://hbuco.atlassian.net/browse/' '^[A-Z][A-Z0-9]+-[0-9]+$'; do
    grep -qF -- "$anchor" "$file" || echo "$file has no '$anchor' anchor"
  done
}
ticket_links="$(ticket_link_problems "${STEERING_DIR:-steering}")"
TICKET_TMP="$(mktemp -d)"
for ticket_case in 's|<https://hbuco.atlassian.net/browse/|<https://example.invalid/browse/|g' 's|](https://hbuco.atlassian.net/browse/|](https://example.invalid/browse/|g' 's|\^\[A-Z\]\[A-Z0-9\]+-\[0-9\]+\$|key pattern|g'; do
  sed "$ticket_case" "${STEERING_DIR:-steering}/ticket-links.md" >"$TICKET_TMP/ticket-links.md"
  cmp -s "$TICKET_TMP/ticket-links.md" "${STEERING_DIR:-steering}/ticket-links.md" \
    && ticket_links+=$'\n'"void fixture: '$ticket_case' changed nothing"
  [ -n "$(ticket_link_problems "$TICKET_TMP")" ] || ticket_links+=$'\n'"must fail: a steering file changed by '$ticket_case'"
done
rm -f "$TICKET_TMP/ticket-links.md"
[ -n "$(ticket_link_problems "$TICKET_TMP")" ] || ticket_links+=$'\n'"must fail: a steering folder with no ticket-links.md"
rm -rf "$TICKET_TMP"
if [ -z "$ticket_links" ]; then
  pass "the steering keeps ticket-links.md with the Slack form, the markdown form, and the key pattern check"
else
  fail "the steering keeps ticket-links.md with the Slack form, the markdown form, and the key pattern check" "${ticket_links#$'\n'}"
fi

if [ "$failures" -gt 0 ]; then
  echo "$failures check(s) failed"
  exit 1
fi
