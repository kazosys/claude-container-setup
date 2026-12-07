#!/usr/bin/env bash
# codex/codex.sh(ログインを引き継ぐラッパー)のテスト。偽の auth.json と偽の codex で、手元・共有フォルダ・
# 環境変数 CODEX_AUTH_JSON の突き合わせを確かめる。本物の codex もネットワークも使わない。
#
#   bash codex/test.sh
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
work="$(mktemp -d)"
trap 'rm -rf -- "$work"' EXIT

# 偽の codex: 環境に CODEX_AUTH_JSON か AGY_OAUTH_TOKEN が見えたら記録し、LC_ALL を記録し、FAKE_REFRESH があれば token を更新し、FAKE_LOGOUT があれば手元を消す
cat > "$work/fake-codex" << 'EOF'
#!/usr/bin/env bash
if [ -n "${CODEX_AUTH_JSON:-}${AGY_OAUTH_TOKEN:-}" ]; then echo leaked > "$FAKE_LEAK"; fi
echo "${LC_ALL-unset}" > "$FAKE_LEAK.lc_all"
if [ -n "${FAKE_REFRESH:-}" ]; then
  jq --arg t "$FAKE_REFRESH" '.last_refresh = $t | .tokens.refresh_token = "rt-refreshed"' "$CODEX_HOME/auth.json" > "$CODEX_HOME/auth.tmp"
  mv "$CODEX_HOME/auth.tmp" "$CODEX_HOME/auth.json"
fi
if [ -n "${FAKE_LOGOUT:-}" ]; then rm -f "$CODEX_HOME/auth.json"; fi
exit 3
EOF
chmod 755 "$work/fake-codex"
REAL_LINE="$(printf 'real=%q' "$work/fake-codex")" \
  awk '$0 == "real=\"@@CODEX_REAL_BIN@@\"" { print ENVIRON["REAL_LINE"]; next } { print }' "$here/codex.sh" > "$work/codex"
chmod 755 "$work/codex"

export CODEX_HOME="$work/home" CODEX_AUTH_STORE="$work/project/.codex-auth" FAKE_LEAK="$work/leak"
local_auth="$CODEX_HOME/auth.json"
store_auth="$CODEX_AUTH_STORE/auth.json"

failures=0
check() {
  if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: 期待 [$3] / 実際 [$2]"; failures=$((failures + 1)); fi
}
auth() { jq -n --arg t "$1" --arg rt "$2" '{auth_mode: "chatgpt", OPENAI_API_KEY: null, tokens: {id_token: "i", access_token: "a", refresh_token: $rt, account_id: "acc"}, last_refresh: $t}'; }
seed() { auth "$1" "$2" | base64 | tr -d '\n'; }
rt() { jq -r '.tokens.refresh_token' "$1" 2> /dev/null || echo none; }
mode() { stat -c %a "$1" 2> /dev/null || stat -f %Lp "$1"; }
leftovers() { find "$CODEX_HOME" "$work/project" -name '*.??????' 2> /dev/null | wc -l | tr -d '[:space:]'; }
case_no=0
# 前のケースが一時ファイルを残していないかを確かめてから、手元と共有フォルダを空にする
fresh() {
  if [ "$case_no" -gt 0 ]; then check "ケース ${case_no} で一時ファイルを残さない" "$(leftovers)" 0; fi
  case_no=$((case_no + 1))
  rm -rf -- "$CODEX_HOME" "$work/project" "$FAKE_LEAK" "$FAKE_LEAK.lc_all"
  mkdir -p "$work/project"
}
run() { "$work/codex" exec test > /dev/null 2> "$work/stderr" || true; }

fresh
LC_ALL=C.UTF-8 AGY_OAUTH_TOKEN=agy-secret CODEX_AUTH_JSON="$(seed 2026-12-01T00:00:00.123456Z rt-seed)" run
check "種だけのとき手元に置く" "$(rt "$local_auth")" rt-seed
check "種だけのとき共有フォルダに置く" "$(rt "$store_auth")" rt-seed
check "手元の auth.json は 600" "$(mode "$local_auth")" 600
check "共有フォルダの auth.json は 600" "$(mode "$store_auth")" 600
check "config.toml でファイルに置かせる" "$(head -1 "$CODEX_HOME/config.toml")" 'cli_auth_credentials_store = "file"'
check "本物の codex に CODEX_AUTH_JSON と AGY_OAUTH_TOKEN を渡さない" "$([ -e "$FAKE_LEAK" ] && echo leaked || echo clean)" clean
check "本物の codex の LC_ALL を変えない" "$(cat "$FAKE_LEAK.lc_all")" C.UTF-8
check "codex の終了コードを返す" "$(CODEX_AUTH_JSON='' "$work/codex" > /dev/null 2>&1; echo $?)" 3

FAKE_REFRESH=2026-12-09T00:00:00.5Z CODEX_AUTH_JSON="$(seed 2026-12-01T00:00:00.123456Z rt-seed)" run
check "実行中の更新を共有フォルダに書き戻す" "$(rt "$store_auth")" rt-refreshed

rm -f "$local_auth"
CODEX_AUTH_JSON="$(seed 2026-12-01T00:00:00.123456Z rt-seed)" run
check "新しいコンテナでは古い種より共有フォルダを使う" "$(rt "$local_auth")" rt-refreshed

CODEX_AUTH_JSON="$(seed 2026-12-20T00:00:00Z rt-relogin)" run
check "ログインし直した種は共有フォルダより優先する" "$(rt "$store_auth")" rt-relogin

CODEX_AUTH_JSON='not base64!!' run
check "壊れた種は無視して手元を残す" "$(rt "$local_auth")" rt-relogin
check "壊れた種はエラーを出す" "$(grep -c CODEX_AUTH_JSON "$work/stderr")" 1

fresh
mkdir -p "$CODEX_HOME"; auth 2026-12-05T10:00:00Z rt-local > "$local_auth"
mkdir -p "$CODEX_AUTH_STORE"; auth 2026-12-05T10:00:00.5Z rt-store > "$store_auth"
CODEX_AUTH_JSON='' run
check "小数秒の桁が違っても新しいほうを選ぶ" "$(rt "$local_auth")" rt-store

fresh
mkdir -p "$CODEX_AUTH_STORE"; auth 2026-12-05T10:00:00Z rt-store > "$store_auth"
jq '.last_refresh = true' "$store_auth" > "$work/bad" && mkdir -p "$CODEX_HOME" && cp "$work/bad" "$local_auth"
CODEX_AUTH_JSON='' run
check "last_refresh が壊れた手元は共有フォルダで直す" "$(rt "$local_auth")" rt-store
check "壊れた手元で共有フォルダを上書きしない" "$(rt "$store_auth")" rt-store

fresh
mkdir -p "$CODEX_AUTH_STORE"; auth 2026-12-05T10:00:00Z rt-store > "$store_auth"
auth "$(printf '2026-12-05T10:00:00Z\n2099')" rt-newline > "$work/bad"
CODEX_AUTH_JSON="$(base64 < "$work/bad" | tr -d '\n')" run
check "改行の入った last_refresh の種は使わない" "$(rt "$local_auth")" rt-store

fresh
mkdir -p "$CODEX_HOME"; echo '{"OPENAI_API_KEY":"sk-test","tokens":null}' > "$local_auth"
CODEX_AUTH_JSON="$(seed 2026-12-30T00:00:00Z rt-seed)" run
check "API キーのログインは触らない" "$(jq -r .OPENAI_API_KEY "$local_auth")" sk-test

fresh
mkdir -p "$CODEX_HOME"; echo '{"tokens": {"refresh_' > "$local_auth"
CODEX_AUTH_JSON="$(seed 2026-12-01T00:00:00Z rt-seed)" run
check "途中で切れた手元は種で直す" "$(rt "$local_auth")" rt-seed

fresh
mkdir -p "$CODEX_HOME"; printf '[profiles.x]\nmodel = "y"\n' > "$CODEX_HOME/config.toml"
CODEX_AUTH_JSON='' run
check "表のある config.toml では先頭にキーを足す" "$(sed -n 1,2p "$CODEX_HOME/config.toml" | tr '\n' '|')" 'cli_auth_credentials_store = "file"|[profiles.x]|'

fresh
CODEX_AUTH_JSON="$(seed 2026-12-01T00:00:00Z rt-seed)" run
FAKE_LOGOUT=1 CODEX_AUTH_JSON='' run
check "codex logout の後に手元へ戻さない" "$([ -e "$local_auth" ] && echo restored || echo gone)" gone

fresh
CODEX_AUTH_STORE="$work/missing/.codex-auth" CODEX_AUTH_JSON="$(seed 2026-12-01T00:00:00Z rt-seed)" run
check "共有フォルダの無い所では手元だけ" "$(rt "$local_auth"),$([ -e "$work/missing" ] && echo made || echo none)" rt-seed,none

check "ケース ${case_no} で一時ファイルを残さない" "$(leftovers)" 0

if [ "$failures" -gt 0 ]; then
  echo "${failures} 件が失敗しました" >&2
  exit 1
fi
echo "すべて通りました"
