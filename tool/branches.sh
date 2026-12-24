#!/usr/bin/env bash
# 只清理已经从远端删除、提交完全进入 origin/main 且没有工作区在用的任务分支。
set -euo pipefail
case "${1:-}" in
  '') ;;
  --apply) git fetch --prune origin ;;
  *) echo '用法：bash tool/branches.sh [--apply]' >&2; exit 2 ;;
esac
base=$(git rev-parse --verify 'refs/remotes/origin/main^{commit}')
format='%(refname:strip=2)%09%(objectname)%09%(if)%(worktreepath)%(then)busy%(else)free%(end)%09%(upstream)'
listing=$(git for-each-ref --merged="$base" --format="$format" refs/heads)
candidates=()
refs=()
while IFS=$'\t' read -r branch oid usage upstream; do
  case "$branch" in
    feat/*|fix/*|docs/*|ci/*|test/*|chore/*|refactor/*|perf/*) ;;
    *) continue ;;
  esac
  [[ "$usage" == free && ( -z "$upstream" || "$upstream" == "refs/remotes/origin/$branch" ) ]] || continue
  if git show-ref --verify --quiet "refs/remotes/origin/$branch"; then continue; fi
  printf '  %s  %s\n' "$oid" "$branch"
  candidates+=("$branch")
  refs+=("refs/heads/$branch")
done <<< "$listing"
echo "可清理 ${#candidates[@]} 条本地分支"
if [[ "${1:-}" != --apply || ${#candidates[@]} -eq 0 ]]; then exit 0; fi

# -d 会以 HEAD 作为无上游分支的合入依据，先确认 HEAD 正是检查过的主线。
if [[ $(git rev-parse HEAD) != "$base" ]]; then
  echo '请从已同步到 origin/main 的工作区执行 --apply' >&2
  exit 1
fi
backup=$(mktemp -d "$(git rev-parse --git-common-dir)/branches-XXXXXXXX")
git bundle create "$backup/branches.bundle" "${refs[@]}"
git bundle verify "$backup/branches.bundle" >/dev/null
echo "备份：$backup/branches.bundle"
git branch -d -- "${candidates[@]}"
