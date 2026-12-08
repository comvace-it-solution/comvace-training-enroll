#!/usr/bin/env bash
#
# 払い出し済みの研修リポジトリに、レビュー担当チームの権限をまとめて付与する。
#
# 新規の払い出しはワークフローが付与するので、これは
#   - チームを導入する前に作られた既存リポジトリ
#   - ワークフローでの付与に失敗したリポジトリ
# の後追い用。何度実行しても結果は同じ（既に付与済みなら同じ権限で上書きするだけ）。
#
# 既定は確認のみ（dry-run）。--apply を付けたときだけ実際に付与する。
# 実行者の gh 認証（org Owner）で動く。App のトークンは使わない。
#
#   使い方: ./scripts/grant-team-access.sh [--apply] [--team TEAM] [--permission PERM]
#   例:     ./scripts/grant-team-access.sh                 # 対象と現状を一覧するだけ
#           ./scripts/grant-team-access.sh --apply         # courses.json の設定で付与
#
# 対象は courses.json の repoPrefix に一致するリポジトリ。
# GitHub Classroom 時代の綴り違い（traning）も LEGACY_PREFIXES で拾う。

set -euo pipefail

cd "$(dirname "$0")/.."

ORG="${ORG:-comvace-it-solution}"
COURSE="${COURSE:-frontend-basic}"
LEGACY_PREFIXES="${LEGACY_PREFIXES:-comvace-frontend-traning}"
APPLY=false
TEAM="$(jq -r --arg c "$COURSE" '.[$c].instructorTeam // ""' courses.json)"
PERMISSION="$(jq -r --arg c "$COURSE" '.[$c].instructorPermission // "pull"' courses.json)"
PREFIX="$(jq -r --arg c "$COURSE" '.[$c].repoPrefix' courses.json)"

while [ $# -gt 0 ]; do
  case "$1" in
    --apply) APPLY=true ;;
    --team) TEAM="$2"; shift ;;
    --permission) PERMISSION="$2"; shift ;;
    -h|--help) sed -n '2,18p' "$0"; exit 0 ;;
    *) echo "不明な引数: $1" >&2; exit 2 ;;
  esac
  shift
done

case "$PERMISSION" in
  pull|triage|push|maintain|admin) ;;
  *) echo "permission は pull / triage / push / maintain / admin のいずれかです: $PERMISSION" >&2; exit 2 ;;
esac

if [ -z "$TEAM" ]; then
  echo "courses.json の $COURSE に instructorTeam がありません。--team で指定してください。" >&2
  exit 2
fi

if ! gh api "orgs/$ORG/teams/$TEAM" --silent 2>/dev/null; then
  echo "チーム $ORG/$TEAM が存在しません。先に作成してください:" >&2
  echo "  gh api -X POST orgs/$ORG/teams -f name=$TEAM -f privacy=closed" >&2
  exit 1
fi

# macOS 標準の bash 3.2 でも動くよう、配列や連想配列は使わずファイルで受け渡す
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

# 対象リポジトリ（接頭辞 + "-"。テンプレートなどは接頭辞が違うので含まれない）
gh repo list "$ORG" --limit 1000 --json name --jq '.[].name' \
  | grep -E "^(${PREFIX}|${LEGACY_PREFIXES//,/|})-" | sort > "$tmp/repos" || true

# チームが既に持っている権限（repo 名 TAB role_name）
gh api "orgs/$ORG/teams/$TEAM/repos?per_page=100" --paginate \
  --jq '.[] | [.name, .role_name] | @tsv' > "$tmp/current"

# role_name は read/triage/write/maintain/admin、API の指定は pull/triage/push/...
case "$PERMISSION" in pull) want=read ;; push) want=write ;; *) want="$PERMISSION" ;; esac
total="$(wc -l < "$tmp/repos" | tr -d ' ')"

echo "チーム: $ORG/$TEAM  付与する権限: $PERMISSION  対象: ${total} 件  モード: $([ "$APPLY" = true ] && echo 付与 || echo 確認のみ)"
echo

changed=0 skipped=0 failed=0
while IFS= read -r repo; do
  have="$(awk -F'\t' -v r="$repo" '$1 == r { print $2 }' "$tmp/current")"
  have="${have:-なし}"
  if [ "$have" = "$want" ]; then
    printf '  済   %-55s %s\n' "$repo" "$have"
    skipped=$((skipped + 1))
    continue
  fi
  if [ "$APPLY" = true ]; then
    if gh api -X PUT "orgs/$ORG/teams/$TEAM/repos/$ORG/$repo" -f permission="$PERMISSION" --silent < /dev/null; then
      printf '  付与 %-55s %s → %s\n' "$repo" "$have" "$want"
      changed=$((changed + 1))
    else
      printf '  失敗 %-55s\n' "$repo"
      failed=$((failed + 1))
    fi
  else
    printf '  予定 %-55s %s → %s\n' "$repo" "$have" "$want"
    changed=$((changed + 1))
  fi
done < "$tmp/repos"

echo
if [ "$APPLY" = true ]; then
  echo "付与 ${changed} 件 / 付与済み ${skipped} 件 / 失敗 ${failed} 件"
else
  echo "付与予定 ${changed} 件 / 付与済み ${skipped} 件。実行するには --apply を付けてください。"
fi
[ "$failed" -eq 0 ]
