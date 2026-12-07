#!/usr/bin/env bash
# Claude Projects の Default クラウド環境に設定する種(CODEX_AUTH_JSON_<PROJECT_KEY> / AGY_OAUTH_TOKEN)を
# 1 コマンドで発行・検証し、クリップボードにコピーする。トークンの値は標準出力・標準エラーに出さない。
#
#   bash issue-seed.sh codex <project-or-repo> [--device-auth]
#   bash issue-seed.sh agy
{ set +x; } 2> /dev/null
set -euo pipefail

usage() {
  cat >&2 << 'EOF'
使い方:
  bash issue-seed.sh codex <プロジェクト名またはリポジトリ名> [--device-auth]
  bash issue-seed.sh agy
EOF
  exit 2
}

copy_to_clipboard() {
  if [ -n "${CLAUDE_SEED_CLIPBOARD_FILE:-}" ]; then
    (
      umask 077
      cat > "$CLAUDE_SEED_CLIPBOARD_FILE"
    )
    return
  fi
  if command -v pbcopy > /dev/null 2>&1; then
    pbcopy
    return
  fi
  if command -v wl-copy > /dev/null 2>&1; then
    wl-copy
    return
  fi
  if command -v xclip > /dev/null 2>&1; then
    xclip -selection clipboard
    return
  fi
  echo "クリップボードへのコピー手段(pbcopy / wl-copy / xclip)が見つかりませんでした。" >&2
  return 1
}

normalize_project_key() {
  local raw="$1" key=""
  raw="${raw%/}"
  raw="${raw%.git}"
  case "$raw" in
    */* | *:*)
      raw="${raw##*/}"
      raw="${raw##*:}"
      ;;
  esac
  key="$(printf '%s' "$raw" \
    | sed -E 's/([a-z0-9])([A-Z])/\1_\2/g' \
    | tr '[:lower:]' '[:upper:]' \
    | sed -E 's/[^A-Z0-9]+/_/g; s/^_+//; s/_+$//')"
  key="${key#CODEX_AUTH_JSON_}"
  printf '%s' "$key"
}

require_jq() {
  if ! command -v jq > /dev/null 2>&1; then
    echo "jq が必要です。brew install jq などで入れてから実行してください。" >&2
    exit 1
  fi
}

cmd="${1:-}"
[ -n "$cmd" ] || usage
shift

case "$cmd" in
  codex)
    target=""
    device_args=()
    for arg in "$@"; do
      case "$arg" in
        --device-auth) device_args+=("--device-auth") ;;
        -h | --help) usage ;;
        -*)
          echo "不明なオプションです: ${arg}" >&2
          usage
          ;;
        *)
          if [ -n "$target" ]; then usage; fi
          target="$arg"
          ;;
      esac
    done
    [ -n "$target" ] || usage

    key="$(normalize_project_key "$target")"
    [ -n "$key" ] || usage
    env_var="CODEX_AUTH_JSON_${key}"

    require_jq

    tmp_home=""
    cleanup() {
      if [ -n "${tmp_home:-}" ]; then
        rm -rf -- "$tmp_home"
      fi
    }
    trap cleanup EXIT
    trap 'exit 130' INT TERM HUP

    umask 077
    tmp_home="$(mktemp -d)"
    printf 'cli_auth_credentials_store = "file"\n' > "${tmp_home}/config.toml"

    echo "== ${env_var} 用の Codex ログインを開始します(ブラウザが開いたらログインを承認してください)" >&2
    if [ -n "${CLAUDE_SEED_CODEX_BIN:-}" ]; then
      CODEX_HOME="$tmp_home" "$CLAUDE_SEED_CODEX_BIN" login ${device_args[@]+"${device_args[@]}"} >&2
    elif command -v codex > /dev/null 2>&1; then
      CODEX_HOME="$tmp_home" codex login ${device_args[@]+"${device_args[@]}"} >&2
    else
      CODEX_HOME="$tmp_home" npx -y "@openai/codex@${CODEX_CLI_VERSION:-0.174.0}" login ${device_args[@]+"${device_args[@]}"} >&2
    fi

    auth_file="${tmp_home}/auth.json"
    if [ ! -s "$auth_file" ] || ! jq -e '
      (.tokens.refresh_token | type) == "string" and (.tokens.refresh_token | length) > 0
      and (.last_refresh | type) == "string" and (.last_refresh | length) > 0' "$auth_file" > /dev/null 2>&1; then
      echo "Codex のログイン結果(${auth_file})を確認できませんでした。API キーではなく ChatGPT アカウントでログインしてください。" >&2
      exit 1
    fi

    base64 < "$auth_file" | tr -d '[:space:]' | copy_to_clipboard
    rm -rf -- "$tmp_home"
    tmp_home=""

    printf '環境変数名: %s\n' "$env_var"
    printf 'コピー状態: クリップボードにコピー済み(トークン値は出力していません)\n'
    printf '次の手順: Claude の Default クラウド環境の環境変数に「%s」を追加してペーストしてください。\n' "$env_var"
    ;;

  agy)
    [ "$#" -eq 0 ] || usage
    require_jq

    token_file="${AGY_TOKEN_FILE:-${HOME}/.gemini/antigravity-cli/antigravity-oauth-token}"
    if [ ! -s "$token_file" ] || ! jq -se '
      length == 1 and (.[0] | type) == "object"
      and (.[0].token.refresh_token | type) == "string" and (.[0].token.refresh_token | length) > 0' "$token_file" > /dev/null 2>&1; then
      echo "agy のログイン情報(${token_file})が見つからないか壊れています。先にターミナルで agy を起動して Google OAuth ログインを済ませてください。" >&2
      exit 1
    fi

    base64 < "$token_file" | tr -d '[:space:]' | copy_to_clipboard

    printf '環境変数名: AGY_OAUTH_TOKEN\n'
    printf 'コピー状態: クリップボードにコピー済み(トークン値は出力していません)\n'
    printf '次の手順: Claude の Default クラウド環境の環境変数「AGY_OAUTH_TOKEN」にペーストしてください。\n'
    ;;

  *)
    usage
    ;;
esac
