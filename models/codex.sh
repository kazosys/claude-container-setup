#!/usr/bin/env bash
# Codex CLI の GPT に、読み取りだけを許してリポジトリを読ませる。run.sh が共通の役割の表に従って呼ぶ。
#
#   bash codex.sh <モデル> <reasoning effort> <プロンプトのファイル> <回答を書くファイル>
#
# 終了コードは、0 が回答を書けたとき、3 が利用枠を使い切ったとき(run.sh が控えのモデルに回す)、それ以外は失敗。
# 実行の記録は残さない(--ephemeral)。指示やモデルの出力の全文をログに出さないため。
{ set +x; } 2> /dev/null
set -euo pipefail

[ $# -eq 4 ] || { echo "使い方: bash codex.sh <モデル> <reasoning effort> <プロンプトのファイル> <回答を書くファイル>" >&2; exit 2; }
MODEL="$1"
EFFORT="$2"
prompt="$(cat -- "$3")"
out="$4"
MODEL_TIMEOUT="${MODEL_TIMEOUT:-30m}"
here="$(cd "$(dirname "$0")" && pwd)"
repo="$(git rev-parse --show-toplevel)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

if ! command -v jq > /dev/null; then
  echo "jq が要ります。apt-get install -y jq などで入れてから流してください。" >&2
  exit 1
fi
# codex_bin と codex_failure を用意する。agy のログインの種と Search Console の OAuth はここで消す
. "${here}/lib/codex-bin.sh"
. "${here}/lib/secrets.sh"

cd "$repo"
# この実行だけの権限のプロファイルで、読み取りだけを許し(書き込みとネットワークを禁じる)、秘密のファイルとログインのトークンの
# フォルダは読み取りも禁じる(lib/secrets.sh の codex_secret_denies。相対パスの CODEX_HOME などを codex と同じ場所に解くため、
# cd の後で作る)。--sandbox を渡すとプロファイルが無視されるので渡さない
denies="$(codex_secret_denies "$repo")" || {
  echo "読み取りを禁じる秘密のファイルを調べきれなかったので、codex を起動しません。" >&2
  exit 1
}
permissions="permissions={model_role_read={extends=\":read-only\",filesystem={${denies}},network={enabled=false}}}"

# 許可の要る操作は尋ねずに拒ませる。標準入力は閉じておく(開いたままだと入力を待って止まることがある)
timeout "$MODEL_TIMEOUT" "$codex_bin" exec \
  -m "$MODEL" \
  -c "model_reasoning_effort=\"${EFFORT}\"" \
  -c "$permissions" \
  -c 'default_permissions="model_role_read"' \
  -c 'approval_policy="never"' \
  --ephemeral \
  --json \
  -C "$repo" \
  -o "$out" \
  "$prompt" < /dev/null > "$work/events.jsonl" 2> /dev/null || {
  status=$?
  codex_failure "$work/events.jsonl" "$MODEL" "$status" || exit $?
}
if [ ! -s "$out" ]; then
  echo "codex(${MODEL})の回答が空でした。" >&2
  exit 1
fi
