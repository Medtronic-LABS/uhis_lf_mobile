#!/usr/bin/env bash
# Print a Markdown list of what a build contains: one line per change merged
# into the branch since the previous build, with its date, PR number and any
# Jira keys. Used by .github/workflows/develop-build.yml for the release notes.
#
# Usage:
#   scripts/release_notes.sh [<previous-sha> [<head-ref>]]
#
# <previous-sha> is the commit of the previous build. If it is empty, unknown
# or not an ancestor of <head-ref> (first build, force-push), the last
# FALLBACK_COUNT changes are listed instead. <head-ref> defaults to HEAD.
#
# Environment:
#   JIRA_BASE_URL   Jira browse URL, default https://mdtlabs.atlassian.net/browse
#   JIRA_PROJECTS   Jira project keys, "|"-separated, default LEAP. Restricted
#                   on purpose: bare matches would pick up SHA-256, ISO-8601.
#   REPO_URL        GitHub repo URL, adds PR links when set
#   FALLBACK_COUNT  Changes listed when there is no usable previous build, default 20
set -euo pipefail

cd "$(dirname "$0")/.."

PREVIOUS="${1:-}"
HEAD_REF="${2:-HEAD}"
JIRA_BASE_URL="${JIRA_BASE_URL:-https://mdtlabs.atlassian.net/browse}"
JIRA_PROJECTS="${JIRA_PROJECTS:-LEAP}"
REPO_URL="${REPO_URL:-}"
FALLBACK_COUNT="${FALLBACK_COUNT:-20}"

if [[ -n "$PREVIOUS" ]] \
  && git cat-file -e "${PREVIOUS}^{commit}" 2>/dev/null \
  && git merge-base --is-ancestor "$PREVIOUS" "$HEAD_REF"; then
  RANGE=("${PREVIOUS}..${HEAD_REF}")
else
  RANGE=(-n "$FALLBACK_COUNT" "$HEAD_REF")
fi

# Jira keys in the text on stdin, unique, in order of appearance.
jira_keys() {
  grep -oE "\b(${JIRA_PROJECTS})-[0-9]+\b" | awk '!seen[$0]++' || true
}

while read -r sha; do
  date=$(git show -s --format=%cs "$sha")
  subject=$(git show -s --format=%s "$sha")
  pr=$(grep -oE '#[0-9]+' <<<"$subject" | head -1 || true)

  if [[ $(git show -s --format=%P "$sha" | wc -w) -ge 2 ]]; then
    # Merge commit: the title is the first line of its body, the Jira keys can
    # be in the branch name (subject) or in the commits the branch brought in.
    title=$(git show -s --format=%b "$sha" | awk 'NF{print; exit}')
    keys=$({ echo "$subject"; git log --format='%s%n%b' "${sha}^1..${sha}^2"; } | jira_keys)
  else
    # Squash merge or direct commit.
    title="$subject"
    keys=$({ echo "$subject"; git show -s --format=%b "$sha"; } | jira_keys)
  fi
  : "${title:=$subject}"

  line="- ${date}"
  if [[ -n "$pr" ]]; then
    if [[ -n "$REPO_URL" ]]; then
      line+="  [${pr}](${REPO_URL}/pull/${pr#\#})"
    else
      line+="  ${pr}"
    fi
  fi
  line+="  ${title}"
  if [[ -n "$keys" ]]; then
    links=()
    while read -r key; do
      links+=("[${key}](${JIRA_BASE_URL}/${key})")
    done <<<"$keys"
    line+="  (${links[*]})"
  fi
  echo "$line"
done < <(git rev-list --first-parent "${RANGE[@]}")
