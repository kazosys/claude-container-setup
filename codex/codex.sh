#!/usr/bin/env bash
# codex-multi-project-wrapper
# Codex CLI のラッパー。codex/install.sh が codex という名前で PATH に置く。
# 本物の codex を流す前と後に、ChatGPT ログインの auth.json を次の 3 か所で突き合わせ、
# last_refresh がいちばん新しいものを手元とプロジェクトの共有フォルダに置く。
#
#   手元     ${CODEX_HOME:-~/.codex}/auth.json
#   共有     ${CODEX_AUTH_STORE:-/mnt/project-files/.codex-auth}/auth.json(プロジェクトのスレッドどうしで引き継ぐ)
#   種       環境変数 CODEX_AUTH_JSON_<PROJECT_KEY> または CODEX_AUTH_JSON
#            (ログイン済みの auth.json を base64 にしたもの。最初の 1 回と、ログインし直したとき)
#
# ChatGPT ログインの refresh token は使うたびに入れ替わる。Codex が更新した後の auth.json を共有に書き戻さないと、
# 次のコンテナは使い終わった古い token で更新しようとして失敗する。値はログに出さない。
{ set +x; } 2> /dev/null
set -uo pipefail

real="@@CODEX_REAL_BIN@@"
codex_home="${CODEX_HOME:-${HOME}/.codex}"
local_auth="${codex_home}/auth.json"
store_dir="${CODEX_AUTH_STORE:-/mnt/project-files/.codex-auth}"
store_auth="${store_dir}/auth.json"
config_dir="${CLAUDE_SETUP_CONFIG_DIR:-${HOME}/.config/claude-container-setup}"
project_key_file="${config_dir}/project-key"

normalize_key() {
  printf '%s' "$1" \
    | tr '[:lower:]' '[:upper:]' \
    | sed -E 's/[^A-Z0-9]+/_/g; s/^_+//; s/_+$//'
}

repo_name_from_dir() {
  local dir="$1" url="" top=""
  url="$(git -C "$dir" config --get remote.origin.url 2>/dev/null || true)"
  if [ -n "$url" ]; then
    url="${url%/}"
    url="${url%.git}"
    url="${url##*/}"
    url="${url##*:}"
    if [ -n "$url" ]; then
      printf '%s' "$url"
      return 0
    fi
  fi
  top="$(git -C "$dir" rev-parse --show-toplevel 2>/dev/null || true)"
  if [ -n "$top" ]; then
    basename "$top"
    return 0
  fi
  return 1
}

resolve_project_key() {
  local raw="" d="" found="" count=0
  if [ -n "${CODEX_PROJECT_KEY:-}" ]; then
    normalize_key "$CODEX_PROJECT_KEY"
    return 0
  fi
  if [ -f "${store_dir}/project-key" ]; then
    raw="$(head -n 1 "${store_dir}/project-key" 2>/dev/null || true)"
    raw="$(normalize_key "$raw")"
    if [ -n "$raw" ]; then printf '%s' "$raw"; return 0; fi
  fi
  if raw="$(repo_name_from_dir "." 2>/dev/null)"; then
    raw="$(normalize_key "$raw")"
    if [ -n "$raw" ]; then printf '%s' "$raw"; return 0; fi
  fi
  for d in ./*/.git; do
    [ -e "$d" ] || continue
    count=$((count + 1))
    found="${d%/.git}"
  done
  if [ "$count" -eq 1 ] && raw="$(repo_name_from_dir "$found" 2>/dev/null)"; then
    raw="$(normalize_key "$raw")"
    if [ -n "$raw" ]; then printf '%s' "$raw"; return 0; fi
  fi
  if [ -f "$project_key_file" ]; then
    raw="$(head -n 1 "$project_key_file" 2>/dev/null || true)"
    raw="$(normalize_key "$raw")"
    if [ -n "$raw" ]; then printf '%s' "$raw"; return 0; fi
  fi
  return 0
}

# 種と関連変数は export しない変数に移し、本物の codex には渡さない
unset -v seed_var seed_val has_scoped_seeds project_key missing_scoped_var is_meta_cmd _v
has_scoped_seeds=""
for _v in $(compgen -v CODEX_AUTH_JSON_ || true); do
  if [ -n "${!_v:-}" ]; then
    has_scoped_seeds=1
    break
  fi
done

project_key="$(resolve_project_key)"
seed_var=""
seed_val=""
missing_scoped_var=""

if [ -n "$project_key" ]; then
  _v="CODEX_AUTH_JSON_${project_key}"
  if [ -n "${!_v:-}" ]; then
    seed_var="$_v"
    seed_val="${!_v}"
  elif [ -n "$has_scoped_seeds" ]; then
    missing_scoped_var="$_v"
  elif [ -n "${CODEX_AUTH_JSON:-}" ]; then
    seed_var="CODEX_AUTH_JSON"
    seed_val="${CODEX_AUTH_JSON}"
  fi
else
  if [ -n "$has_scoped_seeds" ]; then
    missing_scoped_var="UNKNOWN_PROJECT"
  elif [ -n "${CODEX_AUTH_JSON:-}" ]; then
    seed_var="CODEX_AUTH_JSON"
    seed_val="${CODEX_AUTH_JSON}"
  fi
fi

is_meta_cmd=""
case "${1:-}" in
  --version | -V | --help | -h | login | logout) is_meta_cmd=1 ;;
esac

unset AGY_OAUTH_TOKEN CODEX_PROJECT_KEY
for _v in $(compgen -v CODEX_AUTH_JSON || true); do
  case "$_v" in
    CODEX_AUTH_JSON | CODEX_AUTH_JSON_*) unset -v "$_v" ;;
  esac
done
unset -v _v

# コンテナを起動して最初の実行で、Codex CLI を最新版(CODEX_CLI_VERSION があればその版)にそろえる。
# 環境のスナップショットは数日使い回されるので、セットアップ時に入れた版のままだと古くなる。
# 確かめたら起動の ID(boot_id)を印に残し、同じコンテナでは 24 時間ごとにしか確かめない。
# 確かめられない・入れられないときは、入っている版のまま続ける。CODEX_CLI_AUTO_UPDATE=0 で止める。
update_cli() {
  [ "${CODEX_CLI_AUTO_UPDATE:-1}" != 0 ] || return 0
  local prefix="${real%/bin/codex}"
  [ "$prefix" != "$real" ] || return 0
  local state_dir="${CLAUDE_SETUP_STATE_DIR:-${HOME}/.local/state/claude-container-setup}"
  local stamp="${state_dir}/codex-update" boot npm_bin
  boot="$(head -n 1 "${CLAUDE_SETUP_BOOT_ID_FILE:-/proc/sys/kernel/random/boot_id}" 2> /dev/null || true)"
  boot="${boot:-unknown}"
  checked() { [ "$(head -n 1 "$stamp" 2> /dev/null || true)" = "$boot" ] && [ -n "$(find "$stamp" -mmin -1440 2> /dev/null)" ]; }
  checked && return 0
  npm_bin="$(command -v npm 2> /dev/null)" || return 0
  mkdir -p "$state_dir" 2> /dev/null || return 0
  (
    # 同時に流れた codex どうしで入れ直しが重ならないようにする
    if command -v flock > /dev/null; then flock -w 600 9 || exit 0; fi
    checked && exit 0
    want="${CODEX_CLI_VERSION:-latest}"
    if [ "$want" = latest ]; then
      want="$(timeout 30 "$npm_bin" view @openai/codex@latest version 2> /dev/null | tail -n 1 || true)"
      if [[ ! "$want" =~ ^[0-9]+\.[0-9]+\.[0-9]+([-.+][0-9A-Za-z.-]+)?$ ]]; then
        echo "codex: Codex CLI の最新版を確かめられませんでした。入っている版のまま続けます(npm のレジストリにつながるか確かめてください)。" >&2
        exit 0
      fi
    fi
    have="$("$real" --version 2> /dev/null || true)"
    if [ "$have" != "codex-cli ${want}" ]; then
      had="${have#codex-cli }"
      echo "codex: Codex CLI を ${want} に更新します(入っていた版: ${had:-なし})" >&2
      if ! timeout 600 "$npm_bin" install -g --prefix "$prefix" --no-fund --no-audit "@openai/codex@${want}" > /dev/null 2>&1; then
        echo "codex: Codex CLI ${want} を入れられませんでした。入っている版のまま続けます(npm のレジストリにつながるか確かめてください)。" >&2
        exit 0
      fi
    fi
    printf '%s\n' "$boot" > "$stamp"
  ) 9> "${state_dir}/codex-update.lock"
}
update_cli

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
    if [ "$phase" = before ] && [ -n "${seed_val:-}" ]; then
      seed="$(mktemp "${codex_home}/seed.XXXXXX")" || exit 0
      if printf '%s' "$seed_val" | tr -d '[:space:]' | base64 -d > "$seed" 2> /dev/null; then
        seed_at="$(refreshed_at "$seed")"
      fi
      if [ -z "$seed_at" ]; then
        echo "codex: ${seed_var} を読めませんでした(ログイン済みの auth.json を base64 にした値ではありません)。README の手順で値を作り直して貼ってください。" >&2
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
    if [ -z "$best_at" ]; then
      if [ "$phase" = before ] && [ -z "$is_meta_cmd" ] && [ -n "$missing_scoped_var" ]; then
        if [ "$missing_scoped_var" = "UNKNOWN_PROJECT" ]; then
          echo "codex: プロジェクトを識別できませんでした(${store_dir}/project-key にキー名を置いて対応する CODEX_AUTH_JSON_<KEY> を設定するか、codex login を実行してください)。" >&2
        else
          echo "codex: このプロジェクト用の ${missing_scoped_var} が未設定です(環境変数に追加するか、codex login を実行してください)。" >&2
        fi
      fi
      exit 0
    fi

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
# Ctrl-C で本物の codex が終わっても、書き戻しまで流す(trap した signal は子では既定に戻る)
trap ':' INT TERM
"$real" ${1+"$@"}
status=$?
# codex logout などで手元のログインが消えたときは、共有フォルダから戻さない
if [ -z "$had_local" ] || [ -s "$local_auth" ]; then sync_auth after; fi
exit "$status"
