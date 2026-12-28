#!/usr/bin/env bash
# Waits until Greptile has reviewed the PR's latest commit. Asks for a review only if none starts on its own.
# Run it inside the repo: wait-for-review.sh <PR number>
PR=${1:?usage: wait-for-review.sh <PR number>}
# Finish before the 10-minute limit many agents put on one command.
STOP_AT=$(($(date +%s) + 510))

# Read with GraphQL, because gh prints a long tip to agents every time they read a PR another way.
latest_commit() {
  gh api graphql -F owner='{owner}' -F name='{repo}' -F number="$PR" --jq .data.repository.pullRequest.headRefOid -f query='
    query($owner: String!, $name: String!, $number: Int!) { repository(owner: $owner, name: $name) { pullRequest(number: $number) { headRefOid } } }'
}

# Posts at most one request per commit, however often this script runs. Each request names its commit in a hidden
# marker, and nothing is posted when that marker is already on the PR or the PR can't be read.
ask_once() {
  local sha comments lock
  sha=$(latest_commit) || return
  # Copies running at the same moment would not see each other's comment yet, so only the first one gets past here.
  lock="${TMPDIR:-/tmp}/greploop-asked-$sha"
  if ! mkdir "$lock" 2>/dev/null && [ -d "$lock" ]; then
    echo "A review of this commit was already requested, so I did not ask again."
    return
  fi
  comments=$(gh api --paginate "repos/{owner}/{repo}/issues/$PR/comments?per_page=100" --jq '.[].body') || { rmdir "$lock" 2>/dev/null; return; }
  case $comments in
    *"greploop asked for $sha"*) echo "A review of this commit was already requested, so I did not ask again." ;;
    *) gh pr comment "$PR" --body "@greptile review

<!-- greploop asked for $sha -->" >/dev/null && echo "No review started on its own, so I asked for one." || rmdir "$lock" 2>/dev/null ;;
  esac
}

review_state() {
  local sha state
  sha=$(latest_commit) || { echo unknown; return; }
  # Greptile's security and TREX checks are separate and can finish later, so match the review check by name.
  state=$(gh api "repos/{owner}/{repo}/commits/$sha/check-runs?check_name=Greptile%20Review" --jq \
    '[.check_runs[].status] | if length == 0 then "none" elif all(. == "completed") then "finished" else "running" end') || state=unknown
  # Some repos turn that check off. There, Greptile's summary names this commit once the review is finished,
  # and its 👀 on the PR, or on the comment that asked for a review, means one is still running.
  if [ "$state" = none ]; then
    if gh api --paginate "repos/{owner}/{repo}/issues/$PR/comments?per_page=100" \
      --jq '.[] | select(.user.type == "Bot" and (.user.login | startswith("greptile"))) | .body' | grep -q "/commit/$sha"; then
      sleep 15 # inline comments land just after the summary
      state=finished
    elif { gh api "repos/{owner}/{repo}/issues/$PR/reactions?content=eyes" --jq '.[].user.login'
      gh api --paginate "repos/{owner}/{repo}/issues/$PR/comments?per_page=100" \
        --jq '.[] | select(.reactions.eyes > 0) | .body' | tr -d @; } | grep -qi '^greptile'; then
      state=running
    fi
  fi
  echo "$state"
}

# A review that starts on push shows up within about 15 seconds, so give it 30.
for _ in 1 2 3 4; do
  state=$(review_state)
  case $state in running | finished) break ;; esac
  sleep 10
done

[ "$state" = none ] && ask_once

while :; do
  state=$(review_state)
  if [ "$state" = finished ]; then
    echo "DONE: Greptile has reviewed the latest commit. Its security and TREX checks can still add comments, so run wait-for-checks.sh before you stop."
    exit 0
  fi
  [ "$(date +%s)" -lt "$STOP_AT" ] || break
  sleep 10
done
if [ "$state" = none ]; then
  echo "STOP: Greptile has not started a review after about 9 minutes. Report that."
else
  echo "RUN AGAIN: Greptile is still working after about 9 minutes, and big PRs can take 15. If you get this line twice for one commit, stop and report it."
fi
exit 1
