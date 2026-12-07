#!/usr/bin/env bash
# Codex CLI のラッパー。codex/install.sh が codex という名前で PATH に置く。
# 本物の codex を流す前と後に、ChatGPT ログインの auth.json を次の 3 か所で突き合わせ、
# last_refresh がいちばん新しいものを手元とプロジェクトの共有フォルダに置く。
#
#   手元     ${CODEX_HOME:-~/.codex}/auth.json
#   共有     ${CODEX_AUTH_STORE:-/mnt/project-files/.codex-auth}/auth.json(プロジェクトのスレッドどうしで引き継ぐ)
#   種       環境変数 CODEX_AUTH_JSON(ログイン済みの auth.json を base64 にしたもの。最初の 1 回と、ログインし直したとき)
#
# ChatGPT ログインの refresh token は使うたびに入れ替わる。Codex が更新した後の auth.json を共有に書き戻さないと、
# 次のコンテナは使い終わった古い token で更新しようとして失敗する。値はログに出さない。
set -uo pipefail

real="@@CODEX_REAL_BIN@@"
codex_home="${CODEX_HOME:-${HOME}/.codex}"
local_auth="${codex_home}/auth.json"
store_dir="${CODEX_AUTH_STORE:-/mnt/project-files/.codex-auth}"
store_auth="${store_dir}/auth.json"

# ChatGPT ログインの auth.json なら、last_refresh を小数秒 9 桁にそろえて返す(文字列の大小で新旧を比べるため)。
# refresh token が無い・last_refresh が UTC の RFC 3339 でない・JSON として読めないときは空を返す
refreshed_at() {
  [ -s "$1" ] || return 0
  jq -r '
    if (.tokens.refresh_token | type) == "string" and (.tokens.refresh_token | length) > 0
      and (.last_refresh | type) == "string"
    then (.last_refresh
      | capture("\\A(?<s>[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2})(?:\\.(?<f>[0-9]{1,9}))?(?:Z|\\+00:00)\\z")
      | "\(.s).\((.f // "") + "000000000" | .[0:9])Z") // ""
    else "" end' "$1" 2> /dev/null || true
}

# API キーなど ChatGPT 以外のログインか(読める JSON で、API キーがあり、refresh token が無い)
other_login() {
  [ -s "$1" ] && jq -e '
    ((.tokens.refresh_token | type) != "string" or (.tokens.refresh_token | length) == 0)
    and ((.auth_mode == "apikey") or ((.OPENAI_API_KEY | type) == "string" and (.OPENAI_API_KEY | length) > 0))' \
    "$1" > /dev/null 2>&1
}

# 一時ファイルに写してから置き換え、途中で失敗しても壊れたファイルを残さない。
# 一時ファイルの名前は pending に入れ、signal で止まったときも呼び出し元の trap が消す
pending=""
replace() {
  local src="$1" dst="$2"
  mkdir -p "$(dirname "$dst")" || return 1
  pending="$(mktemp "${dst}.XXXXXX")" || return 1
  if cp "$src" "$pending" && chmod 600 "$pending" && mv -f "$pending" "$dst"; then pending=""; return 0; fi
  rm -f "$pending"
  pending=""
  return 1
}

# 認証情報をファイルに置かせる(OS のキーチェーンには置かない)。表より前に置かないと表の中のキーになるので、先頭に足す
ensure_file_store() {
  local config="${codex_home}/config.toml"
  if [ -f "$config" ] && grep -Eq '^[[:space:]]*cli_auth_credentials_store[[:space:]]*=' "$config"; then return 0; fi
  pending="$(mktemp "${config}.XXXXXX")" || return 1
  if { echo 'cli_auth_credentials_store = "file"' && { [ ! -f "$config" ] || cat "$config"; }; } > "$pending" \
    && mv -f "$pending" "$config"; then pending=""; return 0; fi
  rm -f "$pending"
  pending=""
  return 1
}

sync_auth() {
  local phase="$1"
  if ! command -v jq > /dev/null; then
    echo "codex: jq が無いので、ログインの情報を引き継げません。apt-get install -y jq などで入れてください。" >&2
    return 0
  fi
  if other_login "$local_auth"; then return 0; fi

  (
    umask 077
    # 時刻の文字列を大小で比べるので、比べ方をロケールに左右させない(本物の codex には渡さない)
    export LC_ALL=C
    seed=""
    trap 'rm -f "$seed" "$pending"' EXIT
    trap 'exit 130' INT TERM HUP
    mkdir -p "$codex_home" || exit 0
    ensure_file_store || true

    seed_at=""
    if [ "$phase" = before ] && [ -n "${CODEX_AUTH_JSON:-}" ]; then
      seed="$(mktemp "${codex_home}/seed.XXXXXX")" || exit 0
      if printf '%s' "$CODEX_AUTH_JSON" | tr -d '[:space:]' | base64 -d > "$seed" 2> /dev/null; then
        seed_at="$(refreshed_at "$seed")"
      fi
      if [ -z "$seed_at" ]; then
        echo "codex: CODEX_AUTH_JSON を読めませんでした(ログイン済みの auth.json を base64 にした値ではありません)。README の手順で値を作り直して貼ってください。" >&2
      fi
    fi

    has_store=""
    if [ -d "$(dirname "$store_dir")" ]; then has_store=1; fi
    local_at="$(refreshed_at "$local_auth")"
    store_at=""
    if [ -n "$has_store" ]; then store_at="$(refreshed_at "$store_auth")"; fi

    best="$local_auth"
    best_at="$local_at"
    if [[ "$store_at" > "$best_at" ]]; then best="$store_auth"; best_at="$store_at"; fi
    if [[ "$seed_at" > "$best_at" ]]; then best="$seed"; best_at="$seed_at"; fi
    [ -n "$best_at" ] || exit 0

    if [ "$best" != "$local_auth" ]; then
      replace "$best" "$local_auth" \
        || echo "codex: ログインの情報を ${local_auth} に書けませんでした。そのフォルダに書けるか、ディスクに空きがあるかを確かめてください。" >&2
    fi
    if [ -n "$has_store" ] && [ "$best" != "$store_auth" ] && [[ "$best_at" > "$store_at" ]]; then
      replace "$best" "$store_auth" \
        || echo "codex: 更新したログインの情報を共有フォルダ(${store_dir})に書き戻せませんでした。次のスレッドではログインし直しが要ることがあります。" >&2
    fi
  )
}

sync_auth before
had_local=""
if [ -s "$local_auth" ]; then had_local=1; fi
# ログインの種(Codex と agy の)は本物の codex に渡さない。
# Ctrl-C で本物の codex が終わっても、書き戻しまで流す(trap した signal は子では既定に戻る)
trap ':' INT TERM
env -u CODEX_AUTH_JSON -u AGY_OAUTH_TOKEN "$real" ${1+"$@"}
status=$?
# codex logout などで手元のログインが消えたときは、共有フォルダから戻さない
if [ -z "$had_local" ] || [ -s "$local_auth" ]; then sync_auth after; fi
exit "$status"
