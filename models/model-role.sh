#!/usr/bin/env bash
# ほかのモデルに役割を頼むコマンド model-role の本体。setup.sh が ~/.local/bin/model-role から呼べるようにする。
# 対象はカレントディレクトリのリポジトリ。担当は全プロジェクト共通の役割の表(roles.json)で決まる。
#
#   model-role research <調べてほしいことのファイル|->
#   model-role plan <依頼と仕様のファイル|->
#   model-role review [設計のファイル|-]
#   model-role impl <指示のファイル|->
#   model-role <役割> <材料のファイル|->   # プロジェクトが足した役割
#
# impl は implement.sh、ほかは run.sh に回す。
#
# コンテナを起動して最初の実行で、このフォルダ(models/)を main の最新版にそろえる。環境のスナップショットは数日使い回されるので、
# セットアップ時に入れたままだと、直したスクリプトが新しいスレッドに届かない。そろえたら起動の ID(boot_id)を印に残し、
# 同じコンテナでは 24 時間ごとにしか確かめない。取れない・壊れているときは、入っているもののまま続ける。
# MODEL_SCRIPTS_AUTO_UPDATE=0 で止める。そろえるのは、コンテナに控えてある写し(~/.local/share/claude-container-setup/models)から
# 動いているときだけで、リポジトリの作業ツリーから流したときは何も書き換えない。
#
# 全体を { } で囲むのは、自分自身を入れ替えた後に bash が古いファイルの続きを読まないようにするため(読み切ってから動く)。
{
  { set +x; } 2> /dev/null
  set -euo pipefail
  unset CDPATH

  here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
  installed="${HOME}/.local/share/claude-container-setup/models"

  # 取り直したフォルダを使ってよいか。入口(model-role.sh)があり、どのスクリプトも構文が通ること
  valid_models_dir() {
    local f
    [ -s "$1/model-role.sh" ] || return 1
    for f in "$1"/*.sh "$1"/lib/*.sh; do
      [ -f "$f" ] || continue
      bash -n "$f" 2> /dev/null || return 1
    done
  }

  # 確かめる番でなければ 1 を返す。確かめたら(そろえられなくても)0 を返す
  update_models() {
    local state_dir="${CLAUDE_SETUP_STATE_DIR:-${HOME}/.local/state/claude-container-setup}"
    local stamp="${state_dir}/models-update" boot
    boot="$(head -n 1 "${CLAUDE_SETUP_BOOT_ID_FILE:-/proc/sys/kernel/random/boot_id}" 2> /dev/null || true)"
    boot="${boot:-unknown}"
    checked() { [ "$(head -n 1 "$stamp" 2> /dev/null || true)" = "$boot" ] && [ -n "$(find "$stamp" -mmin -1440 2> /dev/null)" ]; }
    checked && return 1
    command -v curl > /dev/null && command -v tar > /dev/null || return 1
    mkdir -p "$state_dir" 2> /dev/null || return 1
    (
      # 同時に流れた model-role どうしで入れ替えが重ならないようにする
      if command -v flock > /dev/null; then flock -w 60 9 || exit 0; fi
      checked && exit 0
      # 取りに行くプロセスには、ログインの種も API キーも渡さない
      unset AGY_OAUTH_TOKEN GEMINI_API_KEY OPENAI_API_KEY CODEX_PROJECT_KEY
      for _v in $(compgen -v CODEX_AUTH_JSON || true) $(compgen -v GSC_OAUTH_ || true); do unset -v "$_v"; done
      parent="$(dirname "$installed")"
      tmp="$(mktemp -d "${parent}/models.new.XXXXXX")" || exit 0
      trap 'rm -rf -- "$tmp"' EXIT
      # ファイルごとに取ると版がずれうるので、リポジトリの tar.gz を 1 回で取る
      url="${MODEL_SCRIPTS_URL:-https://codeload.github.com/kazosys/claude-container-setup/tar.gz/refs/heads/main}"
      if ! curl -fsSL --connect-timeout 5 --max-time 30 -- "$url" 2> /dev/null | tar -xz -C "$tmp" --strip-components=1 2> /dev/null; then
        echo "model-role: 共通のスクリプトの最新版を取れませんでした。入っているもののまま続けます(codeload.github.com につながるか確かめてください)。" >&2
        exit 0
      fi
      if ! valid_models_dir "$tmp/models"; then
        echo "model-role: 取り直した共通のスクリプトが壊れているので使いません。入っているもののまま続けます。" >&2
        exit 0
      fi
      if ! diff -rq -- "$tmp/models" "$installed" > /dev/null 2>&1; then
        chmod 755 "$tmp"/models/*.sh 2> /dev/null || true
        # 確かめ終えたフォルダと丸ごと入れ替える(書きかけのファイルを実行させない)。入れ替えられなければ元に戻す
        mkdir "$tmp/old" || exit 0
        if ! { mv -- "$installed" "$tmp/old/models" && mv -- "$tmp/models" "$installed"; }; then
          [ -d "$installed" ] || mv -- "$tmp/old/models" "$installed" || true
          echo "model-role: 共通のスクリプトを入れ替えられませんでした。入っているもののまま続けます。" >&2
          exit 0
        fi
      fi
      printf '%s\n' "$boot" > "$stamp"
    ) 9> "${state_dir}/models-update.lock"
    return 0
  }

  if [ -z "${MODEL_ROLE_UPDATED:-}" ] && [ "${MODEL_SCRIPTS_AUTO_UPDATE:-1}" != 0 ] \
    && [ -d "$installed" ] && [ "$here" -ef "$installed" ]; then
    # 確かめた後は、入れ替わっていてもいなくても、いま在る入口から動き直す(同時に流れた別の model-role が入れ替えた場合も含む)
    if update_models && [ -f "${installed}/model-role.sh" ]; then
      MODEL_ROLE_UPDATED=1 exec bash "${installed}/model-role.sh" "$@"
    fi
  fi
  unset MODEL_ROLE_UPDATED

  if [ "${1:-}" = impl ]; then
    shift
    exec bash "${here}/implement.sh" "$@"
  fi
  exec bash "${here}/run.sh" "$@"
  exit
}
