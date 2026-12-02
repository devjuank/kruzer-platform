#!/usr/bin/env bash
# Protects the default branch of a repo with a GitHub ruleset (plan §10, D1). Idempotent:
# it creates the ruleset "main" or updates it in place, and sets the merge options.
#   - no deletion, no force push;
#   - changes only through a pull request (0 approvals: Juank merges his own PRs);
#   - the given CI checks must pass;
#   - squash merge only, and the branch is deleted on merge.
# Rulesets are free on public repos (the org is on the Free plan).
# Usage: protect-main.sh <owner/repo> ["<check name>" ...]
#   Without check names, it requires every job of the latest successful "ci" run of a
#   pull request (so the list follows the repo's CI, and jobs that only run on main, such
#   as publishing an image, are not required to merge).
# shellcheck source=scripts/lib.sh
source "$(dirname "$0")/lib.sh"
require_tools gh jq

[ $# -ge 1 ] || die "usage: $0 <owner/repo> [\"<required check>\" ...]"
SLUG=$1; shift
RULESET_NAME=main

if [ $# -eq 0 ]; then
  run="$(gh run list --repo "$SLUG" --workflow ci --event pull_request --status success --limit 1 --json databaseId --jq '.[0].databaseId // empty')"
  [ -n "$run" ] || die "no successful 'ci' run of a pull request on $SLUG: pass the check names explicitly"
  while IFS= read -r job; do set -- "$@" "$job"; done \
    < <(gh run view "$run" --repo "$SLUG" --json jobs --jq '.jobs[] | select(.conclusion == "success") | .name')
  [ $# -gt 0 ] || die "the latest 'ci' run on $SLUG has no jobs"
fi

[ "$(gh api "repos/$SLUG" --jq .visibility)" = public ] \
  || die "$SLUG is not public: rulesets need the Team plan on private repos (plan D1)"

checks="$(printf '%s\n' "$@" | jq -R '{context: .}' | jq -s .)"
body="$(jq -n --arg name "$RULESET_NAME" --argjson checks "$checks" '{
  name: $name,
  target: "branch",
  enforcement: "active",
  bypass_actors: [],
  conditions: { ref_name: { include: ["~DEFAULT_BRANCH"], exclude: [] } },
  rules: [
    { type: "deletion" },
    { type: "non_fast_forward" },
    { type: "pull_request", parameters: {
        required_approving_review_count: 0,
        dismiss_stale_reviews_on_push: false,
        require_code_owner_review: false,
        require_last_push_approval: false,
        required_review_thread_resolution: false,
        allowed_merge_methods: ["squash"] } },
    { type: "required_status_checks", parameters: {
        strict_required_status_checks_policy: false,
        required_status_checks: $checks } }
  ]
}')"

id="$(gh api "repos/$SLUG/rulesets" --jq ".[] | select(.name == \"$RULESET_NAME\") | .id")"
if [ -n "$id" ]; then
  log "Updating ruleset '$RULESET_NAME' on $SLUG"
  gh api -X PUT "repos/$SLUG/rulesets/$id" --input - <<<"$body" >/dev/null
else
  log "Creating ruleset '$RULESET_NAME' on $SLUG"
  gh api -X POST "repos/$SLUG/rulesets" --input - <<<"$body" >/dev/null
fi

log "Merge options on $SLUG: squash only, delete branch on merge"
gh api -X PATCH "repos/$SLUG" \
  -F allow_squash_merge=true -F allow_merge_commit=false -F allow_rebase_merge=false \
  -F delete_branch_on_merge=true \
  -f squash_merge_commit_title=PR_TITLE -f squash_merge_commit_message=COMMIT_MESSAGES >/dev/null

log "$SLUG: main protected (required checks: $*)"
