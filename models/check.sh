#!/usr/bin/env bash
# 全プロジェクト共通の役割の表(models/roles.json)の形と方針を確かめる。main へ直接 commit したあとに GitHub Actions が流し、
# 手元では `bash models/check.sh [表のファイル]` で流す。model-role も実行のたびにこの検査を通し(lib/roles.sh)、
# 通らない表は使わずに前回取れた写しで動く。
#
# 形: 役割名をキーにしたオブジェクト。各役割は空でない配列で、先頭が担当、2 つ目からが控え。
#     各要素は cli(codex・agy・claude)・model(空でない文字列)・effort(任意。Codex の reasoning effort か、Claude の subagent の effort)だけを持つ。
#     model と effort に改行などの制御文字は書けない。
#     claude は CLI の起動ではなく、作業を進めているエージェントが Agent ツールで起動する subagent を指す。
# 方針: research・plan・impl・review・seo は使うプロジェクトがあるので消さない(消すとその役割のスクリプトが止まる)。
#       impl の先頭は codex か claude(作業ツリーを書き換えられるのは Codex と Claude の subagent だけ)。
#       impl の担当は 1 つだけ(スクリプトは先頭しか使わず、控えには回さない)。
#       claude を置けるのは impl の先頭だけ(ほかの役割のスクリプトは回答を標準出力に返すので、subagent に引き継げない)。
#       claude の model は Agent ツールが選べる別名(fable・opus・sonnet・haiku)、effort は low・medium・high・xhigh・max。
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
      (if (.cli == "codex" or .cli == "agy" or .cli == "claude") | not then "\($role) の \($i + 1) 番目の cli は codex・agy・claude のどれかにしてください" else empty end),
      (if (.model | type) != "string" or .model == "" then "\($role) の \($i + 1) 番目の model が空です" else empty end),
      (if has("effort") and ((.effort | type) != "string" or .effort == "") then "\($role) の \($i + 1) 番目の effort は空でない文字列にするか、消してください" else empty end),
      ((["model", "effort"][]) as $k | if (.[$k] | type) == "string" and (.[$k] | test("[[:cntrl:]]"))
        then "\($role) の \($i + 1) 番目の \($k) に改行などの制御文字があります(スクリプトが 1 行に 1 つずつ読むので、項目がずれます)" else empty end),
      (if .cli != "claude" then empty else
        (if $role != "impl" or $i != 0 then "\($role) の \($i + 1) 番目に claude は置けません(Claude の subagent に任せられるのは impl の先頭だけです)" else empty end),
        (if (.model | type) == "string" and .model != "" and (.model as $m | ["fable", "opus", "sonnet", "haiku"] | index($m) | not)
          then "\($role) の \($i + 1) 番目の claude の model は fable・opus・sonnet・haiku のどれかにしてください(Agent ツールは別名でしか選べません)" else empty end),
        (if (.effort | type) == "string" and .effort != "" and (.effort as $e | ["low", "medium", "high", "xhigh", "max"] | index($e) | not)
          then "\($role) の \($i + 1) 番目の claude の effort は low・medium・high・xhigh・max のどれかにしてください" else empty end)
      end)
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
      (if $role == "impl" and $chain[0].cli != "codex" and $chain[0].cli != "claude" then "impl の先頭は codex か claude にしてください(作業ツリーを書き換えられるのは Codex と Claude の subagent だけです)" else empty end),
      (if $role == "impl" and ($chain | length) > 1 then "impl は担当を 1 つだけにしてください(スクリプトは先頭しか使わず、控えには回しません)" else empty end),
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
