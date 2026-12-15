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
# コンテナを起動して最初の実行で、main の最新版にそろえる。環境のスナップショットは数日使い回されるので、
# セットアップ時に入れたままだと、直したスクリプトが新しいスレッドに届かない。そろえたら起動の ID(boot_id)を印に残し、
# 同じコンテナでは 24 時間ごとにしか確かめない。取れない・壊れているときは、入っているもののまま続ける。
# MODEL_SCRIPTS_AUTO_UPDATE=0 で止める。
#
# 取り直した版は ~/.local/state/claude-container-setup/models/v.* に置き、current のリンクを 1 回の rename で切り替える
# (入口が無い瞬間を作らず、途中で止まっても前の版が残る)。動き始めた model-role は、そのとき選んだ版のフォルダを最後まで使う。
# セットアップが控えた版(~/.local/share/claude-container-setup/models)は書き換えない。
# そろえるのは、控えた版か取り直した版から動いているときだけで、リポジトリの作業ツリーから流したときは何もしない。
#
# 全体を { } で囲むのは、bash がファイルを読み切ってから動くようにするため。
{
  { set +x; } 2> /dev/null
  set -euo pipefail
  unset CDPATH

  here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
  installed="${HOME}/.local/share/claude-container-setup/models"
  state_dir="${CLAUDE_SETUP_STATE_DIR:-${HOME}/.local/state/claude-container-setup}"
  store="${state_dir}/models"

  # 取り直したフォルダを使ってよいか。スクリプトとプロンプトがそろっていて空でなく、どのスクリプトも構文が通ること。
  # (役割の表 roles.json は見ない。表は実行のたびに別に取り、直接 commit で崩れていてもスクリプトの直しを止めないため)
  valid_models_dir() {
    local f
    for f in model-role.sh run.sh implement.sh codex.sh agy.sh check.sh \
      lib/roles.sh lib/prompts.sh lib/codex-bin.sh lib/secrets.sh \
      prompts/research.md prompts/plan.md prompts/review.md prompts/impl.md prompts/common.md prompts/output-review.md; do
      [ -f "$1/$f" ] && [ ! -L "$1/$f" ] && [ -s "$1/$f" ] || return 1
    done
    for f in "$1"/*.sh "$1"/lib/*.sh; do
      bash -n "$f" 2> /dev/null || return 1
    done
  }

  # 確かめる番でなければ 1 を返す。確かめたら(そろえられなくても)0 を返す
  update_models() {
    local stamp="${state_dir}/models-update" boot
    boot="$(head -n 1 "${CLAUDE_SETUP_BOOT_ID_FILE:-/proc/sys/kernel/random/boot_id}" 2> /dev/null || true)"
    boot="${boot:-unknown}"
    checked() { [ "$(head -n 1 "$stamp" 2> /dev/null || true)" = "$boot" ] && [ -n "$(find "$stamp" -mmin -1440 2> /dev/null)" ]; }
    checked && return 1
    command -v curl > /dev/null && command -v tar > /dev/null || return 1
    mkdir -p "$store" 2> /dev/null || return 1
    (
      # 同時に流れた model-role どうしで取り直しが重ならないようにする
      if command -v flock > /dev/null; then flock -w 60 9 || exit 0; fi
      checked && exit 0
      # 取りに行くプロセスには、ログインの種も API キーも渡さない
      unset AGY_OAUTH_TOKEN GEMINI_API_KEY OPENAI_API_KEY CODEX_PROJECT_KEY BING_WEBMASTER_API_KEY
      for _v in $(compgen -v CODEX_AUTH_JSON || true) $(compgen -v GSC_OAUTH_ || true); do unset -v "$_v"; done
      tmp="$(mktemp -d "${store}/new.XXXXXX")" || exit 0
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
      if ! diff -rq -- "$tmp/models" "$here" > /dev/null 2>&1; then
        chmod 755 "$tmp"/models/*.sh 2> /dev/null || true
        prev="$(readlink "${store}/current" 2> /dev/null || true)"
        ver="v.$(date +%Y%m%d%H%M%S).$$"
        if ! { mv -- "$tmp/models" "${store}/${ver}" && ln -s -- "$ver" "$tmp/current" && mv -T -- "$tmp/current" "${store}/current"; }; then
          echo "model-role: 共通のスクリプトを切り替えられませんでした。入っているもののまま続けます。" >&2
          exit 0
        fi
        # 直前まで選ばれていた版は、動いている最中の model-role が使っているかもしれないので、いまから 1 日は残す
        [ -z "$prev" ] || touch -c -- "${store}/${prev}" 2> /dev/null || true
      fi
      # 1 日たった古い版と、途中で止まった取り直しの残りを片付ける
      cur="$(readlink "${store}/current" 2> /dev/null || true)"
      find "$store" -mindepth 1 -maxdepth 1 \( -name 'v.*' -o -name 'new.*' \) -mmin +1440 \
        ! -name "${cur:-current}" ! -name "${tmp##*/}" -exec rm -rf -- {} + 2> /dev/null || true
      printf '%s\n' "$boot" > "$stamp"
    ) 9> "${state_dir}/models-update.lock"
    return 0
  }

  if [ -z "${MODEL_ROLE_UPDATED:-}" ] && [ "${MODEL_SCRIPTS_AUTO_UPDATE:-1}" != 0 ] \
    && { [ "$here" -ef "$installed" ] || [ "$(dirname "$here")" -ef "$store" ]; }; then
    # 確かめた後は、切り替わっていてもいなくても、いま選ばれている版から動き直す(同時に流れた別の model-role が切り替えた場合も含む)
    if update_models; then
      next="${store}/current/model-role.sh"
      [ -f "$next" ] || next="${installed}/model-role.sh"
      if [ -f "$next" ]; then
        MODEL_ROLE_UPDATED=1 exec bash "$next" "$@"
      fi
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
