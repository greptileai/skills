#!/usr/bin/env bash
# Waits until Greptile has reviewed the PR's latest commit. Asks for a review only if none starts on its own.
# Run it inside the repo: wait-for-review.sh <PR number>
PR=${1:?usage: wait-for-review.sh <PR number>}
START=$(date +%s)
# Finish before the 10-minute limit many agents put on one command.
STOP_AT=$((START + 510))
# Anyone can pick a login that starts with "greptile", but only an app is a bot.
BY_GREPTILE='select(.user.type == "Bot" and (.user.login | startswith("greptile")))'
ASKED=

pull_request() {
  gh api graphql --paginate -F owner='{owner}' -F name='{repo}' -F number="$PR" "$@"
}

# Sets SHA, URL and STATE: none, running, finished, or unknown when GitHub doesn't answer.
look() {
  local pr id
  STATE=unknown
  # Read with GraphQL, because gh prints a long tip to agents every time they read a PR another way.
  pr=$(pull_request --jq '.data.repository.pullRequest | "\(.headRefOid) \(.url)"' -f query='
    query($owner: String!, $name: String!, $number: Int!) { repository(owner: $owner, name: $name) { pullRequest(number: $number) { headRefOid url } } }') || return
  SHA=${pr%% *} URL=${pr#* }
  # Greptile's security and TREX checks are separate and can finish later, so match the review check by name.
  STATE=$(gh api "repos/{owner}/{repo}/commits/$SHA/check-runs?check_name=Greptile%20Review" --jq \
    '[.check_runs[].status] | if length == 0 then "none" elif all(. == "completed") then "finished" else "running" end') || { STATE=unknown; return; }
  [ "$STATE" = none ] || return
  # Some repos turn that check off. There, Greptile's summary names this commit once the review is finished,
  # and its 👀 on the PR, or on the comment that asked for a review, means one is still running.
  if gh api --paginate "repos/{owner}/{repo}/issues/$PR/comments?per_page=100" --jq ".[] | $BY_GREPTILE | .body" | grep -q "/commit/$SHA"; then
    sleep 15 # inline comments land just after the summary
    STATE=finished
  elif {
    gh api --paginate "repos/{owner}/{repo}/issues/$PR/reactions?content=eyes&per_page=100" --jq ".[] | $BY_GREPTILE | .content"
    for id in $(gh api --paginate "repos/{owner}/{repo}/issues/$PR/comments?per_page=100" --jq '.[] | select(.reactions.eyes > 0) | .id'); do
      gh api --paginate "repos/{owner}/{repo}/issues/comments/$id/reactions?content=eyes&per_page=100" --jq ".[] | $BY_GREPTILE | .content"
    done
  } | grep -q eyes; then
    STATE=running
  fi
}

# Posts at most one request per commit, however often it is called, because every request restarts the review. Each
# request names its commit in a hidden marker, and nothing is posted when the PR's comments can't be read.
ask_once() {
  local comments lock
  # Outsiders' comments don't count, or a stranger could block the review with a fake marker.
  comments=$(pull_request --jq '.data.repository.pullRequest.comments.nodes[]
    | select(.viewerDidAuthor or (.authorAssociation | IN("OWNER", "MEMBER", "COLLABORATOR"))) | .body' -f query='
    query($owner: String!, $name: String!, $number: Int!, $endCursor: String) { repository(owner: $owner, name: $name) { pullRequest(number: $number) {
      comments(first: 100, after: $endCursor) { pageInfo { hasNextPage endCursor } nodes { body viewerDidAuthor authorAssociation } } } } }') || return
  case $comments in *"greploop asked for $SHA"*) ASKED=yes && return ;; esac
  # Copies running at the same moment can't see each other's comment yet, so only one of them posts. A lock left behind
  # by a run that was cut off is dropped after a minute or two.
  lock="${TMPDIR:-/tmp}/greploop-$(printf '%s' "$URL-$SHA" | tr -c 'A-Za-z0-9' -)"
  find "$lock" -maxdepth 0 -mmin +1 -exec rmdir {} \; 2>/dev/null
  mkdir "$lock" 2>/dev/null || { [ -d "$lock" ] && return; }
  gh pr comment "$PR" --body "@greptile review

<!-- greploop asked for $SHA -->" >/dev/null && ASKED=yes && echo "No review started on its own, so I asked for one."
}

while :; do
  look
  if [ "$STATE" = finished ]; then
    echo "DONE: Greptile has reviewed the latest commit. Its security and TREX checks can still add comments, so run wait-for-checks.sh before you stop."
    exit 0
  fi
  # A review that starts on push shows up within about 15 seconds, so give it 30.
  if [ "$STATE" = none ] && [ -z "$ASKED" ] && [ $(($(date +%s) - START)) -ge 30 ]; then ask_once; fi
  [ "$(date +%s)" -lt "$STOP_AT" ] || break
  sleep 10
done
if [ "$STATE" = none ]; then
  echo "STOP: Greptile has not started a review after about 9 minutes. Report that."
else
  echo "RUN AGAIN: Greptile is still working after about 9 minutes, and big PRs can take 15. If you get this line twice for one commit, stop and report it."
fi
exit 1
