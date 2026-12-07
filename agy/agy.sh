#!/usr/bin/env bash
# agy-login-wrapper: Antigravity CLI(agy)のラッパー。agy/install.sh が agy という名前で PATH に置く。
# agy-multi-project-wrapper
# 手元にログインの情報が無い・壊れているときは、環境変数 AGY_OAUTH_TOKEN(ログイン済みの agy の
# ~/.gemini/antigravity-cli/antigravity-oauth-token を base64 にしたもの)から書き戻してから、本物の agy を起動する。
# Google の refresh token は使っても入れ替わらないので、Codex のような共有フォルダへの書き戻しは要らない。値はログに出さない。
# AGY_LOGIN_RESTORE_ONLY=1 でこのファイルを直接流すと、書き戻しだけを行う(本物の agy は起動しない)。
# そのときは書き戻せなかったら 1 で終わる。agy を直接起動したときは、手で入り直せるよう本物の agy を起動する。
{ set +x; } 2> /dev/null
set -uo pipefail

real="@@AGY_REAL_BIN@@"
token_file="${HOME}/.gemini/antigravity-cli/antigravity-oauth-token"

# 種は export しない変数に移し、この後のどのコマンドにも環境として渡さない。
# 呼び出し元が同じ名前の変数を export していると、代入しても export が残るので先に消す
unset -v seed decoded tmp restore_only _v
seed="${AGY_OAUTH_TOKEN:-}"
restore_only="${AGY_LOGIN_RESTORE_ONLY:-}"
unset AGY_OAUTH_TOKEN AGY_LOGIN_RESTORE_ONLY CODEX_PROJECT_KEY
for _v in $(compgen -v CODEX_AUTH_JSON || true); do
  case "$_v" in
    CODEX_AUTH_JSON | CODEX_AUTH_JSON_*) unset -v "$_v" ;;
  esac
done
unset -v _v

# ログインの情報として読めるか(JSON のオブジェクトがちょうど 1 つで、refresh token がある)
valid_token() {
  [ -f "$1" ] && [ -s "$1" ] \
    && jq -se 'length == 1 and (.[0] | type) == "object"
      and (.[0].token.refresh_token | type) == "string" and (.[0].token.refresh_token | length) > 0' "$1" > /dev/null 2>&1
}

write_error() {
  echo "agy: ログインの情報を ${token_file} に書けませんでした。そのフォルダに書けるか、ディスクに空きがあるかを確かめてください。" >&2
}

restore_token() {
  [ -n "$seed" ] || return 0
  if ! command -v jq > /dev/null; then
    echo "agy: jq が無いので、AGY_OAUTH_TOKEN からログインを戻せません。apt-get install -y jq などで入れてください。" >&2
    return 1
  fi
  valid_token "$token_file" && return 0
  if [ -d "$token_file" ]; then
    echo "agy: ${token_file} がフォルダになっているので、ログインを戻せません。消してから流し直してください。" >&2
    return 1
  fi
  (
    umask 077
    tmp=""
    trap 'rm -f "$tmp"' EXIT
    trap 'exit 130' INT TERM HUP
    mkdir -p "$(dirname "$token_file")" || { write_error; exit 1; }
    tmp="$(mktemp "${token_file}.XXXXXX")" || { write_error; exit 1; }
    if ! decoded="$(printf '%s' "$seed" | tr -d '[:space:]' | base64 -d 2> /dev/null)" || [ -z "$decoded" ]; then
      echo "agy: AGY_OAUTH_TOKEN を読めませんでした(base64 になっていません)。README の手順で値を作り直して貼ってください。" >&2
      exit 1
    fi
    printf '%s\n' "$decoded" > "$tmp" || { write_error; exit 1; }
    if ! valid_token "$tmp"; then
      echo "agy: AGY_OAUTH_TOKEN を読めませんでした(ログイン済みの agy のトークンではありません)。README の手順で値を作り直して貼ってください。" >&2
      exit 1
    fi
    mv -f "$tmp" "$token_file" || { write_error; exit 1; }
  )
}

if [ "$restore_only" = 1 ]; then
  restore_token
  exit
fi
restore_token

exec "$real" ${1+"$@"}
