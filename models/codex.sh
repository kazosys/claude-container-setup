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

# この実行だけの権限のプロファイルで、読み取りだけを許し(書き込みとネットワークを禁じる)、秘密のファイルは読み取りも禁じる。
# 禁じるのは、作業ツリーの秘密のファイルと、ログインのトークンを置くフォルダごと(codex のラッパーが起動の後に書き戻す auth.json も
# 含めるため)。sandbox(bubblewrap)は無いパスとリンクを通るパスを禁じられない(親のフォルダを作ろうとして失敗する)ので、
# Codex のフォルダは先に作り、在るものだけをリンクを解いて渡す。どれかを調べきれなければ起動しない(set -e で止まる)。
# --sandbox を渡すとプロファイルが無視されるので渡さない
deny_paths=()
files="$(repo_secret_files "$repo")"
while IFS= read -r f; do
  [ -n "$f" ] || continue
  p="$(realpath -- "$f")"
  deny_paths+=("$p")
done <<< "$files"
for dir in "${codex_auth_dirs[@]}" "$(dirname "$agy_token_file")"; do
  [ -n "$dir" ] || continue
  case "$dir" in /*) ;; *) dir="${PWD}/${dir}" ;; esac
  if [ "$dir" != "$(dirname "$agy_token_file")" ] && [ ! -e "$dir" ] && [ -d "$(dirname "$dir")" ]; then mkdir -m 700 -- "$dir"; fi
  if [ -d "$dir" ]; then
    p="$(realpath -- "$dir")"
    deny_paths+=("$p")
  fi
done
denies="$(printf '%s\n' "${deny_paths[@]}" | jq -Rrn '[inputs | select(length > 0)] | unique | map("\(tojson)=\"deny\"") | join(",")')"
permissions="permissions={model_role_read={extends=\":read-only\",filesystem={${denies}},network={enabled=false}}}"

cd "$repo"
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
