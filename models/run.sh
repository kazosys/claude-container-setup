#!/usr/bin/env bash
# ほかのモデルにリポジトリを読ませ、結果の Markdown を標準出力に書く。どの役割も読み取りだけを許す。
# model-role(model-role.sh)が impl のほかの役割で呼ぶ。対象はカレントディレクトリのリポジトリ。
#
#   model-role research <調べてほしいことのファイル>  # リポジトリの事実を調べさせる
#   model-role plan <依頼と仕様のファイル>          # 仕様から設計を書かせる
#   model-role review [設計のファイル]               # 既定のブランチから分かれた所から作業ツリーまでの差分を、設計と照らして俯瞰させる
#   model-role <役割> <材料のファイル>               # プロジェクトが足した役割(表にその役割があり、プロジェクトにプロンプトがあるとき)
#
# ファイルの代わりに - を渡すと標準入力から読む。
# プロンプトは、プロジェクトの scripts/models/prompt-<名前>.md があればそれを、無ければ prompts/<名前>.md を使う(lib/prompts.sh)。
# 役割ごとの担当は全プロジェクト共通の役割の表(roles.json。lib/roles.sh が実行のたびに main から取る)に、
# 先頭を担当、2 つ目からを控えとして並べる。担当が利用枠を使い切ったら(agy.sh・codex.sh の
# 終了コード 3)、次の控えに同じ材料で頼む。全員が使い切ったら終了コード 3 で止め、その役割はエージェントが受け持つ。
# 利用枠のほかの失敗(ログイン・モデル名・時間切れ)では控えに回さずに止める。
{ set +x; } 2> /dev/null
set -euo pipefail
unset CDPATH

usage() {
  echo "使い方: model-role <research|plan|役割> <ファイル|->、model-role review [設計のファイル|-]、model-role impl <指示のファイル|->" >&2
  exit 2
}

mode="${1:-}"
case "$mode" in
  review) [ $# -le 2 ] || usage ;;
  # impl は作業ツリーを書き換えるので、ここ(読み取りだけ)では受けない。model-role が implement.sh に回す
  impl) usage ;;
  *) { [[ "$mode" =~ ^[a-z0-9][a-z0-9_-]*$ ]] && [ $# -eq 2 ]; } || usage ;;
esac
src="${2:-}"

# 差分がこれより大きいときは切り詰める(入力トークンと費用の上限の目安。約 10 万トークン)
MAX_DIFF_BYTES="${MAX_DIFF_BYTES:-400000}"

here="$(cd "$(dirname "$0")" && pwd)"
repo="$(git rev-parse --show-toplevel)"

. "${here}/lib/prompts.sh"
# research・plan・review のほかは、プロジェクトがプロンプトを置いた役割だけを受け付ける
case "$mode" in
  research | plan | review) ;;
  *)
    found=0
    project_prompt_file "$repo" "$mode" > /dev/null || found=$?
    if [ "$found" -eq 1 ]; then
      echo "${mode} のプロンプト(${repo}/scripts/models/prompt-${mode}.md)がありません。" >&2
      usage
    fi
    [ "$found" -eq 0 ] || exit 1
    ;;
esac

. "${here}/lib/roles.sh"
roles="$(load_model_roles)" || exit 1
# 担当と控えを 1 行に 1 人ずつ「cli<TAB>モデル<TAB>effort」で読む
chain="$(jq -er --arg m "$mode" '.[$m] // [] | select(length > 0) | .[] | [.cli, .model, (.effort // "")] | @tsv' <<< "$roles")" || {
  echo "共通の役割の表(${model_roles_source})に ${mode} の担当がありません。" >&2
  case "$mode" in research | plan | review) exit 1 ;; *) usage ;; esac
}

# プロンプトは、役割のものに、全役割で守ることを続ける。research・plan と足した役割は出力の形をプロンプトの中に持つ。review はレビューの形を続ける
prompt_names=("$mode" common)
[ "$mode" != review ] || prompt_names+=(output-review)
prompt_files=()
for name in "${prompt_names[@]}"; do
  found=0
  file="$(resolve_prompt_file "$repo" "$here" "$name")" || found=$?
  if [ "$found" -eq 1 ]; then
    echo "${name} のプロンプトがありません(${repo}/scripts/models/prompt-${name}.md にも ${here}/prompts/${name}.md にも無い)。" >&2
  fi
  [ "$found" -eq 0 ] || exit 1
  prompt_files+=("$file")
done

# 同じ作業ツリーで同時に流しても混ざらないよう、回ごとのフォルダに置く
mkdir -p "${repo}/.model-input"
input_dir="$(mktemp -d "${repo}/.model-input/run.XXXXXX")"
trap 'rm -rf "$input_dir"; rmdir "${repo}/.model-input" 2>/dev/null || true' EXIT

read_src() {
  if [ "$1" = "-" ]; then cat; else cat -- "$1"; fi
}

if [ "$mode" = research ]; then
  {
    echo "## 調べてほしいこと"
    echo
    read_src "$src"
  } > "$input_dir/input.md"
elif [ "$mode" = plan ]; then
  {
    echo "## 依頼と仕様"
    echo
    read_src "$src"
  } > "$input_dir/input.md"
elif [ "$mode" != review ]; then
  read_src "$src" > "$input_dir/input.md"
else
  # 比べる起点は REVIEW_BASE、無ければ origin の既定のブランチ(origin/HEAD が指す先。それも無ければ origin/main)。
  # 起点を自分で選んだときは、取り直してから比べる
  BASE="${REVIEW_BASE:-}"
  if [ -z "$BASE" ]; then
    BASE="$(git -C "$repo" symbolic-ref --quiet --short refs/remotes/origin/HEAD 2> /dev/null || true)"
    BASE="${BASE:-origin/main}"
    git -C "$repo" fetch -q origin "${BASE#origin/}" 2> /dev/null || true
  fi
  if ! base_sha="$(git -C "$repo" merge-base "$BASE" HEAD 2>/dev/null)"; then
    echo "${BASE} との分岐点が見つかりません。git fetch origin ${BASE#origin/} を流すか、REVIEW_BASE に比べる起点を置いてください。" >&2
    exit 1
  fi
  # 秘密のファイル(.dev.vars・.env の類。見本の .example は除く)は、追跡されていても差分の中身を渡さない
  # (モデルに読み取りを禁じているものを、材料として渡さないため。消したファイルも含めるので、名前は差分から拾う)
  excludes=(':(exclude)pnpm-lock.yaml')
  secrets=0
  while IFS= read -r -d '' f; do
    case "${f##*/}" in
      *.example) ;;
      .dev.vars* | .env*)
        excludes+=(":(exclude,top,literal)${f}")
        secrets=$((secrets + 1))
        ;;
    esac
  done < <(git -C "$repo" diff --name-only -z "$base_sha" --)
  git -C "$repo" diff --no-color --no-ext-diff "$base_sha" -- . "${excludes[@]}" > "$input_dir/pr.diff"
  {
    if [ -n "$src" ]; then
      echo "## 設計"
      echo
      read_src "$src"
      echo
    fi
    echo "## 変わったファイル"
    echo
    git -C "$repo" diff --name-status "$base_sha" -- . ':(exclude)pnpm-lock.yaml' | sed 's/^/- /'
    echo
    echo "## 差分(${BASE} から分かれた ${base_sha:0:7} から作業ツリーまで)"
    echo
    [ "$secrets" -eq 0 ] || echo "(秘密のファイル ${secrets} 件は、変わっていても中身を入れていない)"
    echo '```diff'
    if [ "$(wc -c < "$input_dir/pr.diff")" -gt "$MAX_DIFF_BYTES" ]; then
      head -c "$MAX_DIFF_BYTES" "$input_dir/pr.diff"
      echo
      echo "(差分が ${MAX_DIFF_BYTES} バイトを超えたので、ここで切り詰めた。残りのファイルは作業ツリーから読める)"
    else
      cat "$input_dir/pr.diff"
    fi
    echo '```'
    echo
    echo "## 追跡していない新しいファイル"
    echo
    git -C "$repo" ls-files --others --exclude-standard -- . ':(exclude).model-input' | sed 's/^/- /'
  } > "$input_dir/input.md"
  rm -f "$input_dir/pr.diff"
fi

rel_input="${input_dir#"$repo"/}/input.md"
prompt="$(cat -- "${prompt_files[@]}")"
prompt="${prompt//\{\{INPUT\}\}/$rel_input}"

printf '%s' "$prompt" > "$input_dir/prompt.md"

# 担当から順に頼む。利用枠を使い切ったときだけ次の控えに回す
cd "$repo"
tried=""
while IFS=$'\t' read -r cli model effort; do
  [ -z "$tried" ] || echo "${tried} の利用枠が切れているので、控えの ${cli} ${model} に頼みます。" >&2
  status=0
  case "$cli" in
    codex) bash "${here}/codex.sh" "$model" "${effort:-medium}" "$input_dir/prompt.md" "$input_dir/answer.md" < /dev/null || status=$? ;;
    agy) bash "${here}/agy.sh" "$model" "$input_dir/prompt.md" "$input_dir/answer.md" < /dev/null || status=$? ;;
    *)
      echo "共通の役割の表(${model_roles_source})の cli は codex か agy にしてください(${cli})。" >&2
      exit 1
      ;;
  esac
  if [ "$status" -eq 0 ]; then
    cat "$input_dir/answer.md"
    exit 0
  fi
  [ "$status" -eq 3 ] || exit "$status"
  tried="${cli} ${model}"
done <<< "$chain"
echo "担当と控えのすべてが利用枠を使い切りました。流し直さず、枠が戻るまでこの役割はエージェントが受け持ってください。" >&2
exit 3
