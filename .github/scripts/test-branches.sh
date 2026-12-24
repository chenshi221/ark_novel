#!/usr/bin/env bash
set -euo pipefail
script="$(cd "$(dirname "$0")/../.." && pwd)/tool/branches.sh"
dir=$(mktemp -d)
trap 'rm -rf "$dir"' EXIT
cd "$dir"
git init -q -b main
git config user.name fixture
git config user.email fixture@example.invalid
git config commit.gpgsign false
git commit --allow-empty -qm base
git init -q --bare remote.git
git remote add origin "$dir/remote.git"
git branch docs/done
git branch fix/open
git branch personal
git branch feat/active
git worktree add -q active feat/active
git switch -qc ci/unique
git commit --allow-empty -qm unmerged
git switch -q main
git push -q origin main fix/open
git branch -q --track fix/tracking origin/main
git tag docs/done
bash "$script" | grep -F '可清理 1 条'
git show-ref --verify --quiet refs/heads/docs/done
bash "$script" --apply
if git show-ref --verify --quiet refs/heads/docs/done; then exit 1; fi
for b in main fix/open fix/tracking personal feat/active ci/unique; do
  git show-ref --verify --quiet "refs/heads/$b"
done
git bundle list-heads .git/branches-*/branches.bundle | grep -F 'refs/heads/docs/done'
