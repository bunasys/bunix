#!/usr/bin/env bash
# Opens or updates the pull request of the daily dependency check
# (docs/dependencies.md), in .github/workflows/dependencies.yml:
#
#   tools/deps-pr.sh security|maintenance <plan> <result>
#
# <plan> is what `tools/deps.py check` found.  <result> is written with what
# `tools/deps.py apply` did, also when there is no pull request to open.
#
# The branch, <kind>/dependencies, is made anew from main each time, in a
# work tree of its own.  It is the workflow's only until a person commits to
# it: from then on, while its pull request is open, it is left as it is.
#
# Needs gh with GH_TOKEN, and GITHUB_REPOSITORY.
set -euo pipefail

kind=$1
plan=$(realpath "$2")
result=$3
repo=$(cd "$(dirname "$0")/.." && pwd)
branch=$kind/dependencies
bot="github-actions[bot]"
bot_email="41898282+github-actions[bot]@users.noreply.github.com"
case $kind in
security) title="Security updates from the dependency check" ;;
maintenance) title="Maintenance updates from the dependency check" ;;
*) echo "deps-pr.sh: $kind is neither security nor maintenance" >&2; exit 1 ;;
esac

git -C "$repo" fetch -q origin main
scratch=$(mktemp -d)
trap 'git -C "$repo" worktree remove --force "$scratch/tree"; rm -rf "$scratch"' EXIT
git -C "$repo" worktree add -q --detach "$scratch/tree" origin/main
tree=$scratch/tree

python3 -I "$tree/tools/deps.py" apply "$kind" "$plan" > "$result"
if [ "$(jq '.written | length' "$result")" -eq 0 ]; then
    echo "$kind: nothing to take"
    jq '{left, unfixed}' "$result"
    exit 0
fi

# by its owner too: a fork may have a branch of the same name
pull=$(gh api "repos/$GITHUB_REPOSITORY/pulls?state=open&head=${GITHUB_REPOSITORY%/*}:$branch" \
    --jq '.[0].number // empty')

# What the branch is now, empty when there is none
pushed=$(git -C "$repo" ls-remote origin "refs/heads/$branch" | cut -f1)
if [ -n "$pushed" ]; then
    git -C "$repo" fetch -q origin "$pushed"
fi
if [ -n "$pushed" ] && [ -n "$pull" ]; then
    others=$(git -C "$repo" log --format=%ae "origin/main..$pushed" | grep -vxF "$bot_email" || true)
    if [ -n "$others" ]; then
        echo "::warning::$branch has a person's commits: pull request #$pull is left as it is"
        exit 0
    fi
fi

git -C "$tree" add nix
git -C "$tree" -c user.name="$bot" -c user.email="$bot_email" commit -q -m "$title"
commit=$(git -C "$tree" rev-parse HEAD)
# The same content is not pushed again: a person may be testing that commit
if [ -z "$pushed" ] || ! git -C "$repo" diff --quiet "$pushed" "$commit"; then
    git -C "$repo" push -q --force-with-lease="refs/heads/$branch:$pushed" \
        origin "$commit:refs/heads/$branch"
fi

{
    printf 'This is a **%s** update, bunix `%s`.\n\n' "$kind" "$(jq -r .version "$result")"
    printf 'A person builds, signs, tests, and publishes it (docs/release.md).  '
    printf 'Once a person commits to this branch, the daily check leaves it alone.\n\n'
    printf 'Pins:\n\n'
    jq -r '.written[] | "- `\(.source)` `\(.from)` → `\(.to)`"
        + (if .ids then ": " + (.ids | join(", ")) else "" end)' "$result"
    if [ "$(jq '.left | length' "$result")" -gt 0 ]; then
        printf '\nLeft to a person:\n\n'
        jq -r '.left[] | "- `\(.source)` → `\(.to)`: \(.why)"' "$result"
    fi
} > "$scratch/body.md"

if [ -n "$pull" ]; then
    gh api -X PATCH "repos/$GITHUB_REPOSITORY/pulls/$pull" \
        -f title="$title" -F body=@"$scratch/body.md" --jq .html_url
else
    gh api "repos/$GITHUB_REPOSITORY/pulls" -f title="$title" -f head="$branch" -f base=main \
        -F body=@"$scratch/body.md" --jq .html_url
fi
