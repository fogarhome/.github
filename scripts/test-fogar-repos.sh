#!/usr/bin/env bash
# Offline test for scripts/fogar-repos.sh `check`: a fake `gh` first in PATH answers from fixtures written here,
# logs every call and refuses anything that could write (-X, -f, -F, --input...). No network, no token, temporary HOME.
#
#   scripts/test-fogar-repos.sh
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
SCRIPT="$ROOT/scripts/fogar-repos.sh"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/bin" "$tmp/home"
FIX="$tmp/fix" LOG="$tmp/gh.log"

cat >"$tmp/bin/gh" <<'EOF'
#!/usr/bin/env bash
# Fake gh: only `gh api <path> [--jq X] [--silent] [-H X] [--paginate]`, answered from $FAKE_GH_FIX/<path>.json.
printf '%s\n' "$*" >>"$FAKE_GH_LOG"
deny() { printf 'FORBIDDEN %s\n' "$*" >>"$FAKE_GH_LOG"; echo "fake gh: refused: $*" >&2; exit 99; }
[[ ${1:-} == api ]] || deny "$@"
shift
path="" jqx="" silent=false
while (($#)); do
  case $1 in
    --jq) jqx=$2; shift 2 ;;
    --silent) silent=true; shift ;;
    -H) shift 2 ;;
    --paginate) shift ;;
    -X*|--method*|-f*|-F*|--field*|--raw-field*|--input*) deny "$@" ;;
    -*) deny "unknown flag $1" ;;
    *) [[ -z $path ]] || deny "second path $1"; path=$1; shift ;;
  esac
done
file="$FAKE_GH_FIX/$path.json"
if [[ ! -f $file ]]; then
  [[ $silent == true ]] || echo '{"message":"Not Found","status":"404"}'
  echo "gh: Not Found (HTTP 404)" >&2
  exit 1
fi
[[ $silent == true ]] && exit 0
if [[ -n $jqx ]]; then jq -r "$jqx" "$file"; else cat "$file"; fi
EOF
chmod +x "$tmp/bin/gh"

# fx <path> <json>: fixture for `gh api <path>`.
fx() { mkdir -p "$(dirname "$FIX/$1")"; printf '%s\n' "$2" >"$FIX/$1.json"; }

# The ruleset a repo should have, written here on its own (not taken from the script).
main_rs() {  # $1 = ci, $2 = bot_push
  local tpl
  if [[ $2 == true ]]; then tpl=$(cat "$ROOT/org/ruleset-main.json")
  else tpl=$(jq '.bypass_actors |= map(select(.actor_id != 3093708))' "$ROOT/org/ruleset-main.json"); fi
  if [[ $1 == test ]]; then
    jq '.rules += [{type: "required_status_checks", parameters: {strict_required_status_checks_policy: true,
          do_not_enforce_on_create: false, required_status_checks: [{context: "test"}]}}]' <<<"$tpl"
  else printf '%s\n' "$tpl"; fi
}

# perm <login|slug> <role>: a collaborator (or, with a third argument, a team) as GitHub lists it.
perm() {
  jq -nc --arg n "$1" --arg r "$2" --arg kind "${3:-user}" '
    {read: "pull", triage: "triage", write: "push", maintain: "maintain", admin: "admin"}[$r] as $p
    | (["pull", "triage", "push", "maintain", "admin"] | index($p)) as $i
    | {permissions: {pull: ($i >= 0), triage: ($i >= 1), push: ($i >= 2), maintain: ($i >= 3), admin: ($i >= 4)}}
    + if $kind == "team" then {slug: $n, permission: $p} else {login: $n, role_name: $r} end'
}

# baseline <repo> <ci> <release> [bot_push]: fixtures of a repo that follows the standard (bot_push defaults to release).
baseline() {
  local r=$1 ci=$2 release=$3 bot_push=${4:-$3} p="repos/fogarhome/$1"
  rm -rf "$FIX"; mkdir -p "$FIX"; : >"$LOG"
  fx "$p" '{"default_branch": "main", "security_and_analysis": {"secret_scanning": {"status": "enabled"},
           "secret_scanning_push_protection": {"status": "enabled"}, "dependabot_security_updates": {"status": "enabled"}}}'
  fx "$p/contents/.github/CODEOWNERS" '{}'
  fx "orgs/fogarhome/members?role=admin&per_page=100" '[{"login": "owner-a"}]'
  fx "$p/teams?per_page=100" '[]'
  fx "$p/collaborators?affiliation=direct&per_page=100" "[$(perm owner-a admin)]"
  fx "$p/rulesets/1" "$(main_rs "$ci" "$bot_push")"
  if [[ $release == true ]]; then
    fx "$p/rulesets" '[{"id": 1, "name": "main"}, {"id": 2, "name": "tags"}]'
    fx "$p/rulesets/2" "$(cat "$ROOT/org/ruleset-tags.json")"
    fx "$p/environments/release" '{"deployment_branch_policy": {"custom_branch_policies": true}}'
    fx "$p/environments/release/deployment-branch-policies" '{"branch_policies": [{"name": "main", "type": "branch"}]}'
    fx "$p/environments/release/secrets" '{"secrets": [{"name": "APP_ID"}, {"name": "APP_PRIVATE_KEY"}]}'
    for w in actions/secrets actions/organization-secrets dependabot/secrets; do fx "$p/$w" '{"secrets": []}'; done
    fx "$p/contents/.github/workflows/release.yml" '{}'
    fx "$p/immutable-releases" '{"enabled": true, "enforced_by_owner": false}'
  else
    fx "$p/rulesets" '[{"id": 1, "name": "main"}]'
  fi
  if [[ $ci != no ]]; then
    fx "$p/contents/.github/dependabot.yml" '{}'
    fx "$p/commits?per_page=10" '[{"sha": "abc123", "commit": {"message": "feat: x"}}]'
    fx "$p/commits/abc123/check-runs?per_page=100" '{"check_runs": [{"name": "test"}]}'
  fi
}

# Edits a fixture in place with a jq filter.
edit() { local f="$FIX/$1.json"; jq "$2" "$f" >"$f.new" && mv "$f.new" "$f"; }

fails=0 out="" code=0
run() {
  out=$(env -u GH_TOKEN -u GITHUB_TOKEN -u GH_ENTERPRISE_TOKEN -u GITHUB_ENTERPRISE_TOKEN \
          HOME="$tmp/home" XDG_CONFIG_HOME="$tmp/home/.config" GH_CONFIG_DIR="$tmp/home/.config/gh" \
          PATH="$tmp/bin:$PATH" FAKE_GH_FIX="$FIX" FAKE_GH_LOG="$LOG" \
          bash "$SCRIPT" check "$@" 2>&1) && code=0 || code=$?
  if grep -q '^FORBIDDEN' "$LOG"; then echo "FAIL: the script tried to write: $(grep '^FORBIDDEN' "$LOG")"; fails=$((fails + 1)); fi
}
ok() { echo "ok   - $1"; }
ko() { echo "FAIL - $1"; printf '%s\n' "$out" | sed 's/^/       /'; fails=$((fails + 1)); }
expect_clean() { if [[ $code == 0 && $out != *✗* ]]; then ok "$1"; else ko "$1 (exit $code)"; fi; }
expect_drift() {  # $1 = name, $2 = text that must be in a ✗ line
  if [[ $code == 1 ]] && grep -F '✗' <<<"$out" | grep -qF -- "$2"; then ok "$1"; else ko "$1 (exit $code, wanted: $2)"; fi
}
expect_no() {  # $1 = name, $2 = text that must not be in any ✗ line
  if ! grep -F '✗' <<<"$out" | grep -qF -- "$2"; then ok "$1"; else ko "$1 (unexpected: $2)"; fi
}

# The fake gh itself refuses writes.
: >"$LOG"
if FAKE_GH_FIX="$FIX" FAKE_GH_LOG="$LOG" "$tmp/bin/gh" api -X PUT repos/fogarhome/x/immutable-releases 2>/dev/null; then
  ko "fake gh refuses -X"
else ok "fake gh refuses -X"; fi
: >"$LOG"

# Baselines follow the standard: no drift.
baseline fogar-gateway test true; run fogar-gateway; expect_clean "fogar-gateway baseline"
baseline .github no false; run .github; expect_clean ".github baseline"

# Tags ruleset: every tag, not only v*.
baseline fogar-gateway test true
edit repos/fogarhome/fogar-gateway/rulesets/2 '.conditions.ref_name.include = ["refs/tags/v*"]'
run fogar-gateway; expect_drift "tags ruleset limited to v* is drift" "tags ruleset: differs from the template"

# Immutable releases where the repo releases: off (enabled:false or 404) is drift, on is not.
baseline fogar-gateway test true
fx repos/fogarhome/fogar-gateway/immutable-releases '{"enabled": false, "enforced_by_owner": false}'
run fogar-gateway; expect_drift "immutable releases enabled:false is drift" "immutable releases: off"
rm "$FIX/repos/fogarhome/fogar-gateway/immutable-releases.json"
run fogar-gateway; expect_drift "immutable releases 404 is drift" "immutable releases: off"
baseline .github no false; run .github
if grep -q immutable-releases "$LOG"; then ko "repo without releases: immutable releases not queried"
else ok "repo without releases: immutable releases not queried"; fi

# Release bot bypass on main: only where bot_push (default: release) is true; always kept on tags.
bot='{"actor_id": 3093708, "actor_type": "Integration", "bypass_mode": "always"}'
baseline fogar-skills test true false; run fogar-skills; expect_clean "fogar-skills (bot_push false) without the bot on main"
edit repos/fogarhome/fogar-skills/rulesets/1 ".bypass_actors += [$bot]"
run fogar-skills; expect_drift "fogar-skills (bot_push false) with the bot on main is drift" "main ruleset: differs from the template"
baseline fogar-skills test true false
edit repos/fogarhome/fogar-skills/rulesets/2 '.bypass_actors |= map(select(.actor_id != 3093708))'
run fogar-skills; expect_drift "fogar-skills keeps the bot on tags" "tags ruleset: differs from the template"
baseline fogar-gateway test true
edit repos/fogarhome/fogar-gateway/rulesets/1 '.bypass_actors |= map(select(.actor_id != 3093708))'
run fogar-gateway; expect_drift "fogar-gateway (release true) still wants the bot on main" "main ruleset: differs from the template"
for r in fogar-tv fogar-transcriber; do
  baseline $r test true false; run $r; expect_clean "$r (bot_push false) without the bot on main"
  edit repos/fogarhome/$r/rulesets/1 ".bypass_actors += [$bot]"
  run $r; expect_drift "$r (bot_push false) with the bot on main is drift" "main ruleset: differs from the template"
done
baseline .github no false
edit repos/fogarhome/.github/rulesets/1 ".bypass_actors += [$bot]"
run .github; expect_drift ".github (release false) with the bot on main is drift" "main ruleset: differs from the template"
for r in days jota-voice; do
  baseline $r pending true false; run $r  # ci pending always reports the missing test job, so only the ruleset is checked
  if ! grep -F '✗' <<<"$out" | grep -qF "main ruleset"; then ok "$r (bot_push false) without the bot on main"; else ko "$r (bot_push false) without the bot on main"; fi
  edit repos/fogarhome/$r/rulesets/1 ".bypass_actors += [$bot]"
  run $r; expect_drift "$r (bot_push false) with the bot on main is drift" "main ruleset: differs from the template"
done

# Writers outside the fork model: other teams or non-owner direct collaborators with write or more.
baseline fogar-gateway test true
fx "repos/fogarhome/fogar-gateway/teams?per_page=100" "[$(perm devs write team)]"
run fogar-gateway; expect_drift "team devs with push is drift" "write access outside the fork model (change by hand): team devs (push)"
fx "repos/fogarhome/fogar-gateway/teams?per_page=100" "[$(perm devs triage team), $(perm colaboradores read team)]"
run fogar-gateway; expect_clean "team devs with triage and the managed team with read are not"
fx "repos/fogarhome/fogar-gateway/collaborators?affiliation=direct&per_page=100" "[$(perm owner-a admin), $(perm dev-b write)]"
run fogar-gateway; expect_drift "non-owner collaborator with write is drift" "user dev-b (write)"
expect_no "owner with admin is not" "owner-a"
fx "repos/fogarhome/fogar-gateway/collaborators?affiliation=direct&per_page=100" "[$(perm owner-a admin), $(perm dev-b triage)]"
run fogar-gateway; expect_clean "non-owner collaborator with triage is not"
baseline .github no false
fx "repos/fogarhome/.github/teams?per_page=100" "[$(perm devs maintain team)]"
run .github; expect_drift "team devs with maintain on .github is drift" "team devs (maintain)"

# The managed team (colaboradores) is checked by the team control, not by the writers one.
baseline fogar-gateway test true
fx orgs/fogarhome/teams/colaboradores '{"slug": "colaboradores"}'
fx "repos/fogarhome/fogar-gateway/teams?per_page=100" "[$(perm colaboradores read team)]"
fx orgs/fogarhome/teams/colaboradores/repos/fogarhome/fogar-gateway '{"role_name": "read"}'
run fogar-gateway; expect_clean "managed team with read is not drift"
fx "repos/fogarhome/fogar-gateway/teams?per_page=100" "[$(perm colaboradores write team)]"
fx orgs/fogarhome/teams/colaboradores/repos/fogarhome/fogar-gateway '{"role_name": "write"}'
run fogar-gateway; expect_drift "managed team with push is drift (team control)" "team colaboradores: has 'write', should have 'read'"
expect_no "managed team is not reported twice (writers control)" "team colaboradores (push)"

# Listing errors are drift, never "no writers".
baseline fogar-gateway test true
rm "$FIX/repos/fogarhome/fogar-gateway/teams?per_page=100.json"
run fogar-gateway; expect_drift "teams cannot be listed" "could not list the teams and collaborators of the repo"
baseline fogar-gateway test true
rm "$FIX/repos/fogarhome/fogar-gateway/collaborators?affiliation=direct&per_page=100.json"
run fogar-gateway; expect_drift "collaborators cannot be listed" "could not list the teams and collaborators of the repo"

# team_only repo (fogar-brand): only team access and writers are checked.
baseline fogar-brand no false; run fogar-brand; expect_clean "fogar-brand (team_only) baseline"
if grep -qE 'rulesets|immutable-releases|environments' "$LOG"; then ko "fogar-brand (team_only): no rulesets, releases or environments queried"
else ok "fogar-brand (team_only): no rulesets, releases or environments queried"; fi
fx "repos/fogarhome/fogar-brand/teams?per_page=100" "[$(perm devs write team)]"
run fogar-brand; expect_drift "fogar-brand (team_only) with devs push is drift" "team devs (push)"

bash -n "$SCRIPT" && ok "bash -n fogar-repos.sh" || ko "bash -n fogar-repos.sh"

if ((fails)); then echo "$fails failed"; exit 1; fi
echo "all passed"
