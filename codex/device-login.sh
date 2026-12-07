#!/usr/bin/env bash
# Claude Projects(クラウドのコンテナ)内で Codex CLI のデバイスコード認証を行い、
# プロジェクト共有フォルダ(/mnt/project-files/.codex-auth/auth.json)へ自動保存させる補助コマンド。
#
#   codex-device-login check          # ログイン済みか確かめる(同期も行う。ログイン済みなら 0、未ログインなら 1)
#   codex-device-login run [--force]  # デバイスコード認証を実行する(Claude Code では run_in_background: true で起動する)
{ set +x; } 2> /dev/null
set -uo pipefail

codex_bin="@@CODEX_WRAPPER_BIN@@"
codex_home="${CODEX_HOME:-${HOME}/.codex}"
local_auth="${codex_home}/auth.json"
store_dir="${CODEX_AUTH_STORE:-/mnt/project-files/.codex-auth}"
store_auth="${store_dir}/auth.json"

has_valid_auth() {
  [ -s "$1" ] && jq -e '
    ((.tokens.refresh_token | type) == "string" and (.tokens.refresh_token | length) > 0)
    or (.auth_mode == "apikey")
    or ((.OPENAI_API_KEY | type) == "string" and (.OPENAI_API_KEY | length) > 0)' "$1" > /dev/null 2>&1
}

sync_via_status() {
  "$codex_bin" login status < /dev/null > /dev/null 2>&1 || true
}

report_saved_where() {
  if [ -d "$(dirname "$store_dir")" ] && has_valid_auth "$store_auth"; then
    echo "Codex ログイン済み: プロジェクト共有フォルダ(${store_auth})に同期されているため、このプロジェクトの別スレッドにも自動で引き継がれます。"
  else
    echo "Codex ログイン済み: コンテナ内(${local_auth})に保存されています。"
  fi
}

cmd="${1:-}"
case "$cmd" in
  check)
    if [ "$#" -ne 1 ]; then
      echo "使い方: codex-device-login check" >&2
      exit 2
    fi
    sync_via_status
    if has_valid_auth "$local_auth"; then
      report_saved_where
      exit 0
    fi
    echo "Codex 未ログイン: codex-device-login run でデバイスコード認証を開始してください。"
    exit 1
    ;;

  run)
    shift
    force=0
    for arg in "$@"; do
      case "$arg" in
        --force) force=1 ;;
        *)
          echo "使い方: codex-device-login run [--force]" >&2
          exit 2
          ;;
      esac
    done

    if [ "$force" -eq 0 ]; then
      sync_via_status
      if has_valid_auth "$local_auth"; then
        report_saved_where
        exit 0
      fi
    fi

    # パイプのバッファリングで URL とワンタイムコードが詰まらないよう、フィルタを挟まず直接出力する
    "$codex_bin" login --device-auth < /dev/null
    status=$?
    if [ "$status" -ne 0 ]; then
      echo "codex-device-login: ログインに失敗しました(終了コード ${status})。ChatGPT の Settings → Security で Codex の Device code authentication が有効か確認してください。" >&2
      exit "$status"
    fi
    if ! has_valid_auth "$local_auth"; then
      echo "codex-device-login: ログイン後の認証情報(${local_auth})を確認できませんでした。" >&2
      exit 1
    fi
    report_saved_where
    ;;

  *)
    echo "使い方: codex-device-login <check|run [--force]>" >&2
    exit 2
    ;;
esac
