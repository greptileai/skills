#!/usr/bin/env bash
# Prints Greptile's unresolved inline comments, one JSON object per line. The id is what resolves the thread.
# Run it inside the repo: open-comments.sh <PR number>
PR=${1:?usage: open-comments.sh <PR number>}

comments=$(gh api graphql --paginate -F owner='{owner}' -F name='{repo}' -F number="$PR" -f query='
query($owner: String!, $name: String!, $number: Int!, $endCursor: String) {
  repository(owner: $owner, name: $name) {
    pullRequest(number: $number) {
      reviewThreads(first: 100, after: $endCursor) {
        pageInfo { hasNextPage endCursor }
        nodes { id isResolved path line comments(first: 1) { nodes { author { __typename login } body } } }
      }
    }
  }
}' --jq '.data.repository.pullRequest.reviewThreads.nodes[]
  | select((.isResolved | not) and (.comments.nodes[0].author | .__typename == "Bot" and (.login | startswith("greptile"))))
  | {id, path, line, body: .comments.nodes[0].body}') || { echo "Could not read the comments from GitHub. Run this again."; exit 1; }

echo "${comments:-none}"
