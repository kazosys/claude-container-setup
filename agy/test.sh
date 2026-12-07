#!/usr/bin/env bash
# agy/agy.sh(ログインを書き戻すラッパー)のテスト。偽のトークンと偽の agy で確かめる。本物の agy もネットワークも使わない。
#
#   bash agy/test.sh
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
work="$(mktemp -d)"
trap 'rm -rf -- "$work"' EXIT

# 偽の agy: 環境に AGY_OAUTH_TOKEN・CODEX_AUTH_JSON*・CODEX_PROJECT_KEY・AGY_LOGIN_RESTORE_ONLY やラッパーの中の変数が見えたら記録し、引数の数を書く
cat > "$work/fake-agy" << 'EOF'
#!/usr/bin/env bash
if [ -n "${AGY_OAUTH_TOKEN:-}${CODEX_AUTH_JSON:-}${CODEX_AUTH_JSON_ORDER_RAIL:-}${CODEX_PROJECT_KEY:-}${AGY_LOGIN_RESTORE_ONLY:-}${seed:-}${decoded:-}" ]; then echo leaked > "$FAKE_LEAK"; fi
echo "$#" > "$FAKE_LEAK.argc"
exit 4
EOF
chmod 755 "$work/fake-agy"
REAL_LINE="$(printf 'real=%q' "$work/fake-agy")" \
  awk '$0 == "real=\"@@AGY_REAL_BIN@@\"" { print ENVIRON["REAL_LINE"]; next } { print }' "$here/agy.sh" > "$work/agy"
chmod 755 "$work/agy"

export HOME="$work/home" FAKE_LEAK="$work/leak"
# テストの外の値を使わない
unset AGY_OAUTH_TOKEN AGY_LOGIN_RESTORE_ONLY CODEX_PROJECT_KEY
for _v in $(compgen -v CODEX_AUTH_JSON || true); do
  case "$_v" in
    CODEX_AUTH_JSON | CODEX_AUTH_JSON_*) unset -v "$_v" ;;
  esac
done
unset -v _v
token_file="$HOME/.gemini/antigravity-cli/antigravity-oauth-token"

failures=0
check() {
  if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: 期待 [$3] / 実際 [$2]"; failures=$((failures + 1)); fi
}
token() { jq -n --arg rt "$1" '{token: {access_token: "a", token_type: "Bearer", refresh_token: $rt, expiry: "2026-12-04T15:00:00Z"}, auth_method: "oauth"}'; }
seed() { token "$1" | base64 | tr -d '\n'; }
rt() { jq -r '.token.refresh_token' "$token_file" 2> /dev/null || echo none; }
exists() { if [ -e "$token_file" ]; then echo written; else echo none; fi; }
mode() { stat -c %a "$1" 2> /dev/null || stat -f %Lp "$1"; }
leftovers() { find "$HOME" -name 'antigravity-oauth-token.??????' 2> /dev/null | wc -l | tr -d '[:space:]'; }
errors() { grep -c "$1" "$work/stderr" || true; }
case_no=0
# 前のケースが一時ファイルを残していないかを確かめてから、HOME を空にする
fresh() {
  if [ "$case_no" -gt 0 ]; then check "ケース ${case_no} で一時ファイルを残さない" "$(leftovers)" 0; fi
  case_no=$((case_no + 1))
  rm -rf -- "$HOME" "$FAKE_LEAK" "$FAKE_LEAK.argc"
  mkdir -p "$HOME"
}
run() {
  local status=0
  "$work/agy" "$@" > /dev/null 2> "$work/stderr" || status=$?
  echo "$status" > "$work/status"
}

fresh
AGY_OAUTH_TOKEN="$(seed rt-seed)" CODEX_AUTH_JSON=x CODEX_AUTH_JSON_ORDER_RAIL=x CODEX_PROJECT_KEY=ORDER_RAIL run --version
check "ログインが無ければ種から書き戻す" "$(rt)" rt-seed
check "トークンは 600" "$(mode "$token_file")" 600
check "本物の agy に AGY_OAUTH_TOKEN と CODEX_* を渡さない" "$([ -e "$FAKE_LEAK" ] && echo leaked || echo clean)" clean
check "本物の agy の終了コードを返す" "$(cat "$work/status")" 4
check "引数をそのまま渡す" "$(cat "$FAKE_LEAK.argc")" 1

AGY_OAUTH_TOKEN="$(seed rt-other)" run
check "ログイン済みなら種で上書きしない" "$(rt)" rt-seed
check "引数なしでも動く" "$(cat "$FAKE_LEAK.argc")" 0

fresh
# 呼び出し元が同じ名前の変数を export していても、種を本物の agy に渡さない
seed=inherited decoded=inherited AGY_OAUTH_TOKEN="$(seed rt-exported)" run
check "export された同名の変数があっても書き戻す" "$(rt)" rt-exported
check "export された同名の変数があっても本物の agy に渡さない" "$([ -e "$FAKE_LEAK" ] && echo leaked || echo clean)" clean

fresh
mkdir -p "$(dirname "$token_file")"; echo '{"token": {"refresh_' > "$token_file"
AGY_OAUTH_TOKEN="$(seed rt-seed)" run
check "壊れたトークンは種で直す" "$(rt)" rt-seed

fresh
AGY_OAUTH_TOKEN='not base64!!' run
check "base64 でない種は書かない" "$(exists)" none
check "base64 でない種はエラーを出す" "$(errors AGY_OAUTH_TOKEN)" 1

fresh
AGY_OAUTH_TOKEN="$(echo '{}' | base64)" run
check "トークンでない JSON の種は書かない" "$(exists)" none
check "トークンでない JSON の種はエラーを出す" "$(errors AGY_OAUTH_TOKEN)" 1

fresh
AGY_OAUTH_TOKEN="$({ token rt-a; token rt-b; } | base64 | tr -d '\n')" run
check "JSON が 2 つ並んだ種は書かない" "$(exists)" none

fresh
mkdir -p "$token_file"
AGY_OAUTH_TOKEN="$(seed rt-seed)" run
check "トークンの場所がフォルダなら中に書かない" "$(find "$token_file" -type f | wc -l | tr -d '[:space:]')" 0
check "トークンの場所がフォルダならエラーを出す" "$(errors フォルダ)" 1

fresh
# SHELLOPTS は環境から渡すと、子の bash で set -x が有効になる
env SHELLOPTS=xtrace AGY_OAUTH_TOKEN="$(seed rt-traced)" "$work/agy" > /dev/null 2> "$work/stderr" || true
check "トレースが有効でも種をログに出さない" "$(grep -c "$(seed rt-traced | cut -c1-24)" "$work/stderr" || true)" 0
check "トレースが有効でも書き戻す" "$(rt)" rt-traced

fresh
AGY_LOGIN_RESTORE_ONLY=1 AGY_OAUTH_TOKEN="$(seed rt-restore)" run
check "書き戻しだけのときは本物の agy を起動しない" "$([ -e "$FAKE_LEAK.argc" ] && echo started || echo skipped)" skipped
check "書き戻しだけのときも書き戻す" "$(rt)" rt-restore
check "書き戻しだけのときは書き戻せたら 0 で終わる" "$(cat "$work/status")" 0

fresh
AGY_LOGIN_RESTORE_ONLY=1 AGY_OAUTH_TOKEN="not base64" run
check "書き戻しだけのときは書き戻せなかったら 1 で終わる" "$(cat "$work/status")" 1
check "書き戻しだけのときは書き戻せなくても本物の agy を起動しない" "$([ -e "$FAKE_LEAK.argc" ] && echo started || echo skipped)" skipped

fresh
AGY_OAUTH_TOKEN="not base64" run
check "直接起動したときは書き戻せなくても本物の agy を起動する" "$(cat "$work/status")" 4

fresh
run
check "種が無ければ何もしない" "$(exists)" none
check "ケース ${case_no} で一時ファイルを残さない" "$(leftovers)" 0

if [ "$failures" -gt 0 ]; then
  echo "${failures} 件が失敗しました" >&2
  exit 1
fi
echo "すべて通りました"
