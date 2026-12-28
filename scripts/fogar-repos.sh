#!/usr/bin/env bash
# Standard settings for the fogarhome repos. The Free plan has no org-wide rulesets, so they are applied repo by repo.
#
#   scripts/fogar-repos.sh check [repo...]   read-only: lists what drifts from the standard; exits 1 if anything does
#   scripts/fogar-repos.sh apply [repo...]   applies the main ruleset, code security, immutable releases, the release environment and team access; idempotent
#
# Needs `jq` and `gh` authenticated with admin rights on fogarhome. With no repos, it runs on every repo in org/repos.json.
# Files that live in each repo (CODEOWNERS, dependabot.yml, release.yml, the `test` job) are only checked:
# they go in through a PR, never through this script.
set -euo pipefail

ORG=fogarhome
ROOT=$(cd "$(dirname "$0")/.." && pwd)
CONF="$ROOT/org/repos.json"
RULESET="$ROOT/org/ruleset-main.json"
TAG_RULESET="$ROOT/org/ruleset-tags.json"

mode=${1:-}
[[ $mode == check || $mode == apply ]] || { sed -n '4,5p' "$0"; exit 2; }
shift
if (($#)); then repos=("$@"); else mapfile -t repos < <(jq -r '.repos | keys[]' "$CONF"); fi
team=$(jq -r '.team' "$CONF")
owners=$(gh api "orgs/$ORG/members?role=admin&per_page=100" --jq '[.[].login]')

drift=0
say() { printf '  %s\n' "$*"; }
bad() { printf '  ✗ %s\n' "$*"; drift=1; }

# Wanted ruleset for a repo: the template, without the release bot bypass where the bot does not push to main,
# plus the required `test` check once the repo has that job.
desired_ruleset() {  # $1 = ci, $2 = bot_push
  local base
  if [[ $2 == true ]]; then base=$(cat "$RULESET")
  else base=$(jq '.bypass_actors |= map(select(.actor_type != "Integration"))' "$RULESET"); fi
  if [[ $1 == test ]]; then
    jq '.rules += [{type: "required_status_checks", parameters: {
          strict_required_status_checks_policy: true, do_not_enforce_on_create: false,
          required_status_checks: [{context: "test"}]}}]' <<<"$base"
  else
    printf '%s\n' "$base"
  fi
}

# Compares only what the template sets: GitHub adds default fields we don't manage.
# Rules and bypass actors are sorted so that order is not drift.
same_ruleset() {
  jq -n --argjson want "$1" --argjson have "$2" '
    def norm: {
      name: (.name | ascii_downcase), target, enforcement,
      include: (.conditions.ref_name.include | sort),
      exclude: (.conditions.ref_name.exclude | sort),
      # GitHub returns actor_id null for OrganizationAdmin even though it is created with 1.
      bypass: ([.bypass_actors[] | {actor_id: (if .actor_type == "OrganizationAdmin" then null else .actor_id end),
                                    actor_type, bypass_mode}] | sort_by(.actor_type)),
      rules: ([.rules[] | {type, parameters}] | sort_by(.type))
    };
    ($want | norm) as $w | ($have | norm) as $h
    | $w.name == $h.name and $w.target == $h.target and $w.enforcement == $h.enforcement
      and $w.include == $h.include and $w.exclude == $h.exclude and $w.bypass == $h.bypass
      and ($w.rules | map(.type)) == ($h.rules | map(.type))
      and ([$w.rules, $h.rules] | transpose | all(.[0].parameters as $p | .[1].parameters as $q
            # A template rule without parameters must not have any enabled on GitHub either
            # (e.g. update_allows_fetch_and_merge: true would weaken "Restrict updates").
            | if $p == null then ($q == null or ($q | to_entries | all(.value == false or .value == null)))
              else ($p | to_entries | all(. as $e | $q[$e.key] == $e.value)) end))
  ' | grep -qx true
}

has_file() { gh api "repos/$ORG/$1/contents/$2" --silent 2>/dev/null; }

for repo in "${repos[@]}"; do
  echo "== $repo"
  cfg=$(jq -c --arg r "$repo" '.repos[$r] // empty' "$CONF")
  [[ -n $cfg ]] || { bad "not in org/repos.json"; continue; }
  ci=$(jq -r '.ci' <<<"$cfg"); release=$(jq -r '.release' <<<"$cfg")
  perm=$(jq -r '.team' <<<"$cfg"); team_only=$(jq -r '.team_only // false' <<<"$cfg")
  # has(), not //: jq would take an explicit false as missing.
  bot_push=$(jq -r 'if has("bot_push") then .bot_push else .release end' <<<"$cfg")

  # Team: exact permission on every listed repo. Only a 404 means "not created yet"; other errors are reported.
  if team_err=$(gh api "orgs/$ORG/teams/$team" --silent 2>&1); then
    have=$(gh api "orgs/$ORG/teams/$team/repos/$ORG/$repo" -H 'Accept: application/vnd.github.v3.repository+json' \
             --jq '.role_name // empty' 2>/dev/null) || have=""
    want=$([[ $perm == push ]] && echo write || echo read)
    if [[ $have != "$want" ]]; then
      if [[ $mode == check ]]; then bad "team $team: has '${have:-none}', should have '$want'"
      elif gh api -X PUT "orgs/$ORG/teams/$team/repos/$ORG/$repo" -f permission="$perm" --silent; then say "team $team: $want"
      else bad "team $team: could not set '$want'"; fi
    fi
  elif [[ $team_err == *"HTTP 404"* ]]; then
    say "· team '$team' does not exist yet (created once, by hand)"
  else bad "could not read team '$team': $team_err"; fi

  # Fork model: only owners write. Any other team, or a direct collaborator who is not an owner, with push,
  # maintain or admin is drift. Report only: apply does not change it.
  if rteams=$(gh api "repos/$ORG/$repo/teams?per_page=100" 2>/dev/null) &&
     collabs=$(gh api "repos/$ORG/$repo/collaborators?affiliation=direct&per_page=100" 2>/dev/null); then
    writers=$(jq -rn --argjson t "$rteams" --argjson c "$collabs" --argjson o "$owners" --arg team "$team" '
      [($t[] | select(.slug != $team and .permissions.push) | "team \(.slug) (\(.permission))"),
       ($c[] | select(.permissions.push and (.login | IN($o[]) | not)) | "user \(.login) (\(.role_name))")] | join(", ")')
    [[ -z $writers ]] || bad "write access outside the fork model (change by hand): $writers"
  else bad "could not list the teams and collaborators of the repo"; fi
  [[ $team_only == true ]] && continue

  # The release environment allows the branch "main" by name; the ruleset protects the default branch.
  # They only match while the default branch is main.
  default=$(gh api "repos/$ORG/$repo" --jq .default_branch)
  [[ $default == main ]] || bad "default branch is '$default', not 'main': the ruleset and the release environment would not match"

  # Code security (free on public repos).
  sec=$(gh api "repos/$ORG/$repo" --jq '[.security_and_analysis.secret_scanning.status,
          .security_and_analysis.secret_scanning_push_protection.status,
          .security_and_analysis.dependabot_security_updates.status] | join(" ")')
  if [[ $sec != "enabled enabled enabled" ]]; then
    if [[ $mode == check ]]; then bad "security (secret scanning, push protection, Dependabot updates): $sec"
    elif gh api -X PUT "repos/$ORG/$repo/vulnerability-alerts" --silent &&
         gh api -X PUT "repos/$ORG/$repo/automated-security-fixes" --silent &&
         gh api -X PATCH "repos/$ORG/$repo" --silent --input - <<<'{"security_and_analysis": {
           "secret_scanning": {"status": "enabled"},
           "secret_scanning_push_protection": {"status": "enabled"}}}'; then
      say "security: secret scanning, push protection and Dependabot enabled"
    else bad "security: could not enable"; fi
  fi

  # Managed rulesets: "main" everywhere, "tags" (every tag: only the release bot and owners) where the repo releases.
  # Names are case-insensitive on GitHub, so an older "Main" ruleset is adopted and brought to the standard.
  managed=(main); [[ $release == true ]] && managed+=(tags)
  for name in "${managed[@]}"; do
    if [[ $name == main ]]; then want_rs=$(desired_ruleset "$ci" "$bot_push"); else want_rs=$(cat "$TAG_RULESET"); fi
    rs_id=$(gh api "repos/$ORG/$repo/rulesets" --jq ".[] | select(.name | ascii_downcase == \"$name\") | .id" 2>/dev/null) || rs_id=""
    if [[ -z $rs_id ]]; then
      if [[ $mode == check ]]; then bad "$name ruleset: missing"
      elif gh api -X POST "repos/$ORG/$repo/rulesets" --input - --silent <<<"$want_rs"; then say "$name ruleset: created"
      else bad "$name ruleset: could not create"; fi
    elif ! same_ruleset "$want_rs" "$(gh api "repos/$ORG/$repo/rulesets/$rs_id")"; then
      if [[ $mode == check ]]; then bad "$name ruleset: differs from the template"
      elif gh api -X PUT "repos/$ORG/$repo/rulesets/$rs_id" --input - --silent <<<"$want_rs"; then say "$name ruleset: updated"
      else bad "$name ruleset: could not update"; fi
    fi
  done
  others=$(gh api "repos/$ORG/$repo/rulesets" \
             --jq '[.[] | select(.name | ascii_downcase | IN("main", "tags") | not) | .name] | join(", ")' 2>/dev/null) \
    || others="(could not list rulesets)"
  [[ -z $others ]] || bad "other rulesets in the repo (review and remove by hand): $others"

  # Immutable releases: once published, nobody (the bot included) changes a release's files or its tag.
  # GitHub answers enabled:false, or 404, while they are off.
  if [[ $release == true && $(gh api "repos/$ORG/$repo/immutable-releases" --jq .enabled 2>/dev/null) != true ]]; then
    if [[ $mode == check ]]; then bad "immutable releases: off"
    elif gh api -X PUT "repos/$ORG/$repo/immutable-releases" --silent; then say "immutable releases: on"
    else bad "immutable releases: could not enable"; fi
  fi

  # Release environment: the release bot key can only be used from main.
  if [[ $release == true ]]; then
    # On failure gh prints the error body to stdout: discard it and use the default.
    env_ok=$(gh api "repos/$ORG/$repo/environments/release" \
               --jq '.deployment_branch_policy.custom_branch_policies == true' 2>/dev/null) || env_ok=false
    # Policies are compared as type:name, so a tag called "main" is not taken for the main branch.
    branches=""
    if [[ $env_ok == true ]]; then
      branches=$(gh api "repos/$ORG/$repo/environments/release/deployment-branch-policies" \
                   --jq '[.branch_policies[] | "\(.type // "branch"):\(.name)"] | join(",")' 2>/dev/null) || branches=""
    fi
    if [[ $env_ok != true || $branches != branch:main ]]; then
      if [[ $mode == check ]]; then bad "release environment: missing or not limited to main"
      elif gh api -X PUT "repos/$ORG/$repo/environments/release" --silent --input - <<<'{"deployment_branch_policy":
             {"protected_branches": false, "custom_branch_policies": true}}' &&
           { [[ ,$branches, == *,branch:main,* ]] || gh api -X POST "repos/$ORG/$repo/environments/release/deployment-branch-policies" \
               -f name=main -f type=branch --silent; }; then
        say "release environment: main only"
        [[ -z $branches || $branches == branch:main ]] || bad "release environment: other refs allowed ($branches), remove them by hand"
      else bad "release environment: could not configure"; fi
    fi
    if env_secrets=$(gh api "repos/$ORG/$repo/environments/release/secrets" --jq '[.secrets[].name] | sort | join(",")' 2>/dev/null); then
      [[ $env_secrets == *APP_ID*APP_PRIVATE_KEY* ]] || say "· release environment has no APP_ID/APP_PRIVATE_KEY yet (an org owner adds them)"
    else bad "could not list the release environment secrets"; fi
    # The key must not be reachable from any branch: repo, org (as seen by the repo) or Dependabot secrets.
    for where in actions/secrets actions/organization-secrets dependabot/secrets; do
      if found=$(gh api "repos/$ORG/$repo/$where" \
                   --jq '[.secrets[].name | select(. == "APP_ID" or . == "APP_PRIVATE_KEY")] | join(",")' 2>/dev/null); then
        [[ -z $found ]] || bad "release bot key outside the release environment ($where: $found)"
      else bad "could not list $where: cannot confirm the release bot key is only in the environment"; fi
    done
  fi

  # Files that go in through a PR: report only.
  has_file "$repo" .github/CODEOWNERS || bad "missing .github/CODEOWNERS"
  [[ $ci == no ]] || has_file "$repo" .github/dependabot.yml || bad "missing .github/dependabot.yml"
  # The `ci` flag in repos.json is checked against the checks that really ran on main's HEAD,
  # skipping release commits (`chore(release): … [skip ci]`), on which CI never runs.
  if [[ $ci != no ]]; then
    sha=$(gh api "repos/$ORG/$repo/commits?per_page=10" \
            --jq '[.[] | select(.commit.message | test("\\[skip ci\\]") | not)][0].sha // "HEAD"' 2>/dev/null) || sha=HEAD
    has_test=$(gh api "repos/$ORG/$repo/commits/$sha/check-runs?per_page=100" \
                 --jq '[.check_runs[].name] | index("test") != null' 2>/dev/null) || has_test=unknown
    if [[ $ci == pending ]]; then
      if [[ $has_test == true ]]; then bad "CI: main already runs a 'test' job; set ci to 'test' in repos.json"
      else bad "CI: missing the aggregate 'test' job (the ruleset has no required check until it exists)"; fi
    elif [[ $has_test != true ]]; then
      bad "CI: ci='test' in repos.json but no 'test' check ran on main's HEAD ($has_test); PRs would wait forever"
    fi
  fi
  [[ $release != true ]] || has_file "$repo" .github/workflows/release.yml || bad "missing .github/workflows/release.yml"
done

exit $drift
