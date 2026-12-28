#!/usr/bin/env bash
# Waits for Greptile's security and TREX checks, then prints the unresolved comments, because both can add some after the review.
# Run it inside the repo: wait-for-checks.sh <PR number>
PR=${1:?usage: wait-for-checks.sh <PR number>}
# Finish before the 10-minute limit many agents put on one command.
STOP_AT=$(($(date +%s) + 510))

checks() {
  local sha name
  # Read with GraphQL, because gh prints a long tip to agents every time they read a PR another way.
  sha=$(gh api graphql -F owner='{owner}' -F name='{repo}' -F number="$PR" --jq .data.repository.pullRequest.headRefOid -f query='
    query($owner: String!, $name: String!, $number: Int!) { repository(owner: $owner, name: $name) { pullRequest(number: $number) { headRefOid } } }') || return 1
  for name in Security TREX; do
    gh api "repos/{owner}/{repo}/commits/$sha/check-runs?check_name=Greptile%20$name" \
      --jq '.check_runs[] | "\(.name): \(if .status == "completed" then "finished, " + (.output.title // .conclusion) else "still running" end)"' || return 1
  done
}

found="no answer from GitHub"
while :; do
  if now=$(checks); then
    found=${now:-"This commit has no Greptile security or TREX check, so there was nothing to wait for."}
    case $found in *"still running"*) ;; *) break ;; esac
  fi
  [ "$(date +%s)" -lt "$STOP_AT" ] || break
  sleep 20
done
echo "$found"
case $found in *"still running"* | "no answer"*) echo "Gave up after about 9 minutes. Say in the report that these checks did not finish." ;; esac
echo "Unresolved Greptile comments:"
exec bash "$(dirname "$0")/open-comments.sh" "$PR"
