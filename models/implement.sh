#!/usr/bin/env bash
# 高難度の実装を、共通の役割の表の impl の先頭の担当に任せる(先頭の 1 つだけを使い、控えには回さない)。
# エージェントが設計を確かめた後、難しい実装だと判断したときに流す。結果の差分はエージェントが読んで確かめ、検証を流す。
# model-role(model-role.sh)が impl で呼ぶ。対象はカレントディレクトリのリポジトリ。
#
#   model-role impl <指示のファイル>   # ファイルの代わりに - で標準入力から読む
#
# 担当が codex のとき: Codex CLI が作業ツリーを書き換え、最後の報告を標準出力に書く。
#   この実行だけの権限のプロファイル model_role_impl で、書き込みを作業ツリーの中だけに絞り(:workspace を継ぐ)、ネットワークを切り、
#   秘密のファイルとログインのトークンのフォルダは読み取りも禁じる(codex.sh と同じ一覧。lib/secrets.sh の codex_secret_denies)。
#   --sandbox を渡すとプロファイルが無視されるので渡さない。commit と push はさせない。
#   実行の記録は残さない(--ephemeral)。指示やモデルの出力の全文をログに出さないため。
# 担当が claude のとき: 何も書き換えず、エージェントへの引き継ぎ(Agent ツールに渡す model・effort・プロンプト)を標準出力に書く。
#   クラウドのコンテナの claude CLI はログインしていないので、ここからは起動しない。エージェントが subagent を起動する。
# どちらの担当にも同じ決まりを渡す。決まりは、プロジェクトの scripts/models/prompt-impl.md があればそれ、無ければ prompts/impl.md(lib/prompts.sh)。
{ set +x; } 2> /dev/null
set -euo pipefail
# CDPATH があると cd が移った先を標準出力に書き、here や指示のファイルのパスに混ざる
unset CDPATH

if [ $# -ne 1 ]; then
  echo "使い方: model-role impl <指示のファイル|->" >&2
  exit 2
fi

here="$(cd "$(dirname "$0")" && pwd)"
repo="$(git rev-parse --show-toplevel)"
# 実装担当の決まり。読めないときは、どの担当にも任せない(禁じることが欠けたまま起動させないため)
. "${here}/lib/prompts.sh"
rules_file="$(resolve_prompt_file "$repo" "$here" impl)" || rules_file=""
rules=""
[ -z "$rules_file" ] || rules="$(cat -- "$rules_file" 2> /dev/null)" || rules=""
if [ -z "$rules" ]; then
  echo "実装担当の決まり(${rules_file:-${repo}/scripts/models/prompt-impl.md か ${here}/prompts/impl.md})を読めません。ファイルを戻してから流し直してください。" >&2
  exit 1
fi
. "${here}/lib/roles.sh"
roles="$(load_model_roles)" || exit 1
# 1 行に 1 つずつ読む(タブ区切りだと、空の項目が詰まって次の項目とずれる)
{
  IFS= read -r cli
  IFS= read -r MODEL
  IFS= read -r EFFORT
} < <(jq -r '.impl[0] // {} | .cli // "", .model // "", .effort // "high"' <<< "$roles")
if { [ "$cli" != codex ] && [ "$cli" != claude ]; } || [ -z "$MODEL" ]; then
  echo "共通の役割の表(${model_roles_source})の impl の先頭は codex か claude のモデルにしてください(作業ツリーを書き換えられるのは Codex と Claude の subagent だけです)。" >&2
  exit 1
fi

if [ "$cli" = claude ]; then
  if [ "$1" = "-" ]; then
    # 指示の全文は標準出力に出さない。読み捨てるのは、パイプで渡した側を書き込みの途中で止めないため
    cat > /dev/null
    task="次の指示のとおりに実装してください。(この後に、標準入力で渡した指示をそのまま続けて書く)"
  else
    if [ ! -f "$1" ] || [ ! -r "$1" ]; then
      echo "指示のファイル ${1} を読めません。パスを確かめて流し直してください。" >&2
      exit 1
    fi
    task="$(cd -- "$(dirname -- "$1")" && pwd -P)/$(basename -- "$1") の指示のとおりに実装してください。"
  fi
  cat << EOF
高難度の実装の担当は Claude の subagent です(${model_roles_source} の impl の先頭)。作業ツリーはまだ何も書き換えていません。
エージェントが Agent ツールで subagent を次のとおり起動してください。

- model: ${MODEL}
- effort: ${EFFORT}
- prompt: ${rules_file} を読んで決まりに従い、${repo} の作業ツリーで、${task}

subagent が報告を返したら、差分をエージェントが読んで確かめ、検証を流します。
EOF
  exit 0
fi

# codex_bin と codex_failure を用意する。agy のログインの種と Search Console の OAuth はここで消す
. "${here}/lib/codex-bin.sh"
. "${here}/lib/secrets.sh"

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

if [ "$1" = "-" ]; then cat > "$work/task.md"; else cat -- "$1" > "$work/task.md"; fi

task="$(cat "$work/task.md")"
prompt="${rules}"$'\n\n'"## 指示"$'\n\n'"${task}"

cd "$repo"
# 禁じる一覧は cd の後で作る(相対パスの CODEX_HOME などを、codex のラッパーと同じ場所に解くため)
denies="$(codex_secret_denies "$repo")" || {
  echo "読み取りを禁じる秘密のファイルを調べきれなかったので、codex を起動しません。" >&2
  exit 1
}
permissions="permissions={model_role_impl={extends=\":workspace\",filesystem={${denies}},network={enabled=false}}}"
# 許可の要る操作は尋ねずに拒ませる。標準入力は閉じておく(開いたままだと入力を待って止まることがある)
"$codex_bin" exec \
  -m "$MODEL" \
  -c "model_reasoning_effort=\"${EFFORT}\"" \
  -c "$permissions" \
  -c 'default_permissions="model_role_impl"' \
  -c 'approval_policy="never"' \
  --ephemeral \
  --json \
  -C "$repo" \
  -o "$work/last.md" \
  "$prompt" < /dev/null > "$work/events.jsonl" 2> /dev/null || {
  status=$?
  codex_failure "$work/events.jsonl" "$MODEL" "$status" || exit $?
}
cat "$work/last.md"
