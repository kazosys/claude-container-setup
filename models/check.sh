#!/usr/bin/env bash
# 全プロジェクト共通の役割の表(models/roles.json)の形と方針を確かめる。main へ直接 commit したあとに GitHub Actions が流し、
# 手元では `bash models/check.sh [表のファイル]` で流す。各プロジェクトのスクリプトも実行時に同じ形を検査し、
# 崩れた表は使わずに前回取れた写しで動く。
#
# 形: 役割名をキーにしたオブジェクト。各役割は空でない配列で、先頭が担当、2 つ目からが控え。
#     各要素は cli(codex か agy)・model(空でない文字列)・effort(任意。Codex の reasoning effort)だけを持つ。
# 方針: research・plan・impl・review・seo は使うプロジェクトがあるので消さない(消すとその役割のスクリプトが止まる)。
#       impl の先頭は codex(作業ツリーを書き換えられるのは Codex だけ)。
#       控えは直前と別の CLI(同じ CLI の別モデルは利用枠を分け合うので、控えにならない)。
set -euo pipefail

file="${1:-$(cd "$(dirname "$0")" && pwd)/roles.json}"

if ! command -v jq > /dev/null; then
  echo "jq が要ります。" >&2
  exit 1
fi

# 崩れている所を 1 行に 1 つずつ書く。何も出なければ通る
problems="$(jq -rs '
  def entry_problems($role; $i):
    if type != "object" then "\($role) の \($i + 1) 番目がオブジェクトではありません"
    else
      ((keys - ["cli", "model", "effort"])[] | "\($role) の \($i + 1) 番目に知らないキー \(.) があります"),
      (if (.cli == "codex" or .cli == "agy") | not then "\($role) の \($i + 1) 番目の cli は codex か agy にしてください" else empty end),
      (if (.model | type) != "string" or .model == "" then "\($role) の \($i + 1) 番目の model が空です" else empty end),
      (if has("effort") and ((.effort | type) != "string" or .effort == "") then "\($role) の \($i + 1) 番目の effort は空でない文字列にするか、消してください" else empty end)
    end;
  if length != 1 then "JSON をちょうど 1 つだけ書いてください(空のファイルや、2 つ以上つなげたものは使えません)"
  else .[0] |
  if type != "object" or length == 0 then "表は役割名をキーにしたオブジェクトにしてください"
  else
    (["research", "plan", "impl", "review", "seo"] - keys | .[] | "\(.) がありません(使うプロジェクトがあるので消さないでください)"),
    (to_entries[] | .key as $role | .value as $chain |
    if ($chain | type) != "array" or ($chain | length) == 0 then "\($role) は担当を 1 つ以上並べた配列にしてください"
    else
      ($chain | to_entries[] | .key as $i | .value | entry_problems($role; $i)),
      (if $role == "impl" and $chain[0].cli != "codex" then "impl の先頭は codex にしてください(作業ツリーを書き換えられるのは Codex だけです)" else empty end),
      (range(1; $chain | length) as $i |
        if $chain[$i].cli == $chain[$i - 1].cli then "\($role) の \($i + 1) 番目は直前と別の CLI にしてください(同じ CLI は利用枠を分け合います)" else empty end)
    end)
  end
  end
' "$file" 2>&1)" || {
  echo "${file} を JSON として読めません: ${problems}" >&2
  exit 1
}

if [ -n "$problems" ]; then
  echo "${file} を直してください:" >&2
  printf '%s\n' "$problems" | sed 's/^/- /' >&2
  exit 1
fi
echo "${file} は使える形です。" >&2
