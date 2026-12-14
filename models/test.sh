#!/usr/bin/env bash
# model-role(models/ のスクリプト)のテスト。全プロジェクト共通の役割の表を取って担当から順に頼み、利用枠を使い切ったときだけ
# 控えに回すこと、表が取れない・崩れているときは前回取れた写しで動くこと、高難度の実装の担当が Claude の subagent のときは
# 何も起動せずに引き継ぎを出すこと、プロンプトの選び方、最新版へのそろえ込みを確かめる。
# codex と agy は偽のラッパーに替え、本物のモデルには頼まない。表とスクリプトの取得先は file:// で渡し、ネットワークには出ない。
#
#   bash models/test.sh
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd -P)"
work="$(cd "$(mktemp -d)" && pwd -P)"
trap 'rm -rf -- "$work"' EXIT

# テストの外の値を使わない
unset MODEL_ROLES_FILE MODEL_ROLES_URL MODEL_ROLES_CACHE MODEL_SCRIPTS_URL MODEL_SCRIPTS_AUTO_UPDATE REVIEW_BASE MAX_DIFF_BYTES CDPATH
unset CLAUDE_SETUP_STATE_DIR CLAUDE_SETUP_BOOT_ID_FILE CODEX_HOME XDG_CACHE_HOME

failures=0
check() {
  if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: 期待 [$3] / 実際 [$2]"; failures=$((failures + 1)); fi
}
has() {
  case "$2" in *"$3"*) echo "ok   $1" ;; *) echo "FAIL $1: [$3] を含まない / 実際 [$2]"; failures=$((failures + 1)) ;; esac
}
lacks() {
  case "$2" in *"$3"*) echo "FAIL $1: [$3] を含む / 実際 [$2]"; failures=$((failures + 1)) ;; *) echo "ok   $1" ;; esac
}

bin="$work/bin"
home="$work/home"
mkdir -p "$bin" "$home"

# 共通セットアップのラッパーの目印を持つ偽の codex。FAKE_CODEX で、成功・渡されたプロンプトの書き出し・プロンプトが指す材料の書き出し・
# 利用枠切れ・ほかの失敗を選ぶ。FAKE_ARGS があれば、渡された引数をそのファイルに書く
cat > "$bin/codex" << 'EOF'
#!/usr/bin/env bash
# codex-multi-project-wrapper (fake)
if [ -n "${FAKE_ARGS:-}" ]; then printf '%s\n' "$@" > "$FAKE_ARGS"; fi
out=""; model=""; prompt=""
while [ $# -gt 0 ]; do case "$1" in -o) out="$2"; shift 2 ;; -m) model="$2"; shift 2 ;; *) prompt="$1"; shift ;; esac; done
case "${FAKE_CODEX:-ok}" in
  ok) echo "codex:$model" > "$out"; echo '{"type":"turn.completed"}' ;;
  prompt) printf '%s\n' "$prompt" > "$out"; echo '{"type":"turn.completed"}' ;;
  input) cat -- "$(printf '%s' "$prompt" | grep -o '\.model-input/[^` ]*/input\.md' | head -n 1)" > "$out"; echo '{"type":"turn.completed"}' ;;
  quota) echo '{"type":"error","message":"You have hit your usage limit."}'; echo '{"type":"turn.failed","error":{"message":"You have hit your usage limit."}}'; exit 1 ;;
  retried) echo '{"type":"error","message":"429 Too Many Requests"}'; echo '{"type":"turn.failed","error":{"message":"stream disconnected"}}'; exit 1 ;;
esac
EOF
# 共通セットアップのラッパーの目印を持つ偽の agy。FAKE_AGY で成功・利用枠切れを選ぶ
cat > "$bin/agy" << 'EOF'
#!/usr/bin/env bash
# agy-login-wrapper: fake
[ -n "${AGY_LOGIN_RESTORE_ONLY:-}" ] && exit 0
model=""
while [ $# -gt 0 ]; do case "$1" in --model) model="$2"; shift 2 ;; *) shift ;; esac; done
case "${FAKE_AGY:-ok}" in
  ok) printf '{"status":"SUCCESS","response":"agy:%s"}\n' "$model" ;;
  quota) echo "RESOURCE_EXHAUSTED (429) Resets in 3h" >&2; exit 1 ;;
esac
EOF
chmod 755 "$bin/codex" "$bin/agy"

# 頼まれる側のプロジェクト(プロンプトを持たないリポジトリ)。origin/main に見立てた参照を置く
new_project() {
  local dir="$1"
  mkdir -p "$dir/docs"
  git -C "$dir" init -q -b main
  git -C "$dir" config user.email test@example.invalid
  git -C "$dir" config user.name test
  echo "# docs" > "$dir/docs/development.md"
  git -C "$dir" add -A
  git -C "$dir" commit -q -m first
  git -C "$dir" update-ref refs/remotes/origin/main HEAD
}
proj="$work/proj"
new_project "$proj"

# テスト用の表。実在しないモデル名にして、共通の表の中身に左右されないようにする
table_json='{"plan":[{"cli":"codex","model":"plan-head","effort":"high"},{"cli":"agy","model":"plan-backup"}],"review":[{"cli":"codex","model":"review-head","effort":"medium"}],"impl":[{"cli":"codex","model":"impl-head","effort":"high"}],"seo":[{"cli":"agy","model":"seo-head"}]}'
table_file() {
  local f
  f="$(mktemp "$work/roles.XXXXXX")"
  printf '%s' "$1" > "$f"
  printf '%s\n' "$f"
}
table="$(table_file "$table_json")"

# スクリプトをプロジェクトの中で流し、status・out・err に結果を置く。環境は ENV に「名前=値」で足す。標準入力は「依頼」
ENV=()
SCRIPT="$here/model-role.sh"
DIR="$proj"
run() {
  status=0
  (
    cd "$DIR"
    printf '依頼' | env HOME="$home" CODEX_CLI_BIN_DIR="$bin" AGY_CLI_BIN_DIR="$bin" CODEX_AUTH_STORE="$work/codex-auth" \
      ${ENV[@]+"${ENV[@]}"} bash "$SCRIPT" "$@" > "$work/out" 2> "$work/err"
  ) || status=$?
  out="$(cat "$work/out")"
  err="$(cat "$work/err")"
}

echo "=== 担当と控え"
ENV=(MODEL_ROLES_FILE="$table")
run plan -
check "担当が答えたら、その答えを返す" "$status:$out" "0:codex:plan-head"
[ ! -e "$proj/.model-input" ] && r=ok || r=残っている
check "材料のフォルダ(.model-input)を片付ける" "$r" ok

ENV=(MODEL_ROLES_FILE="$table" FAKE_CODEX=quota)
run plan -
check "担当が利用枠を使い切ったら、控えに同じ材料で頼む" "$status:$out" "0:agy:plan-backup"
has "控えに回したことを標準エラーに出す" "$err" "控えの agy plan-backup に頼みます"

ENV=(MODEL_ROLES_FILE="$table" FAKE_CODEX=quota FAKE_AGY=quota)
run plan -
check "担当と控えのすべてが利用枠を使い切ったら、終了コード 3 で止める" "$status:$out" "3:"
has "全員が使い切ったら、エージェントが受け持つよう案内する" "$err" "この役割はエージェントが受け持ってください"

ENV=(MODEL_ROLES_FILE="$table" FAKE_CODEX=retried)
run plan -
check "利用枠のほかの失敗では、途中に 429 があっても止める" "$status:$out" "1:"
lacks "利用枠のほかの失敗では控えに回さない" "$err" "控えの"

echo "=== 使い方と役割の名前"
ENV=(MODEL_ROLES_FILE="$table")
run
check "役割を渡さなければ使い方を出して止める" "$status:$out" "2:"
has "使い方に model-role を書く" "$err" "使い方: model-role"
run plan
check "材料のファイルを渡さなければ止める" "$status" 2
run ../plan -
check "役割の名前に使えない字があれば止める" "$status" 2

echo "=== プロンプトの選び方"
ENV=(MODEL_ROLES_FILE="$table" FAKE_CODEX=prompt)
run plan -
check "プロジェクトにプロンプトが無ければ共通のプロンプトを使う" "${out%%。*}" "あなたはこのリポジトリの設計担当です"
has "全役割で守ることを続ける" "$out" "## 守ること"
lacks "材料の置き場所を埋める" "$out" "{{INPUT}}"
has "材料はリポジトリの中の .model-input に置く" "$out" '`.model-input/run.'
lacks "plan にはレビューの形を付けない" "$out" "重要度は次の 4 段階"

own="$work/own"
new_project "$own"
mkdir -p "$own/scripts/models"
echo 'このプロジェクトの設計の決まり。材料は {{INPUT}}' > "$own/scripts/models/prompt-plan.md"
echo 'このプロジェクトで守ること' > "$own/scripts/models/prompt-common.md"
echo 'このプロジェクトの実装の決まり' > "$own/scripts/models/prompt-impl.md"
echo 'このプロジェクトの SEO の調べ方。材料は {{INPUT}}' > "$own/scripts/models/prompt-seo.md"
git -C "$own" add -A
git -C "$own" commit -q -m prompts
DIR="$own"
run plan -
has "プロジェクトの prompt-plan.md があればそれを使う" "$out" "このプロジェクトの設計の決まり。材料は .model-input/run."
has "プロジェクトの prompt-common.md があればそれを使う" "$out" "このプロジェクトで守ること"
lacks "プロジェクトのプロンプトがある名前では共通のものを使わない" "$out" "## 守ること"
ENV=(MODEL_ROLES_FILE="$table" FAKE_CODEX=prompt)
run review
has "プロジェクトに無い名前(review)は共通のプロンプトを使う" "$out" "あなたはこのリポジトリの俯瞰レビュアーです"
has "review にはレビューの形を続ける" "$out" "重要度は次の 4 段階"

echo "=== プロジェクトが足した役割"
ENV=(MODEL_ROLES_FILE="$table")
run seo -
check "表に役割があり、プロジェクトにプロンプトがあれば頼む" "$status:$out" "0:agy:seo-head"
# impl は表にもプロジェクトのプロンプトにもあるが、作業ツリーを書き換える役割なので、読み取りだけの run.sh では流さない
SCRIPT="$here/run.sh"
run impl -
check "run.sh は impl を受けない" "$status:$out" "2:"
SCRIPT="$here/model-role.sh"
DIR="$proj"
run seo -
check "プロジェクトにプロンプトが無い役割は止める" "$status:$out" "2:"
has "無いプロンプトの場所を知らせる" "$err" "scripts/models/prompt-seo.md)がありません"
DIR="$own"
ENV=(MODEL_ROLES_FILE="$(table_file '{"plan":[{"cli":"codex","model":"m"}]}')")
run seo -
check "表に無い役割は止める" "$status:$out" "2:"
has "表に担当が無いことを知らせる" "$err" "seo の担当がありません"
DIR="$proj"
run research -
check "research・plan・review が表に無ければ終了コード 1 で止める" "$status:$out" "1:"

echo "=== review の比べる起点"
rev="$work/rev"
new_project "$rev"
echo "changed" > "$rev/docs/development.md"
echo "new" > "$rev/docs/new.md"
DIR="$rev"
ENV=(MODEL_ROLES_FILE="$table" FAKE_CODEX=input)
run review
check "review は設計を省ける" "$status" 0
has "origin/HEAD が無ければ origin/main と比べる" "$out" "## 差分(origin/main から分かれた"
has "変わったファイルを材料に書く" "$out" "- M	docs/development.md"
has "追跡していない新しいファイルを材料に書く" "$out" "- docs/new.md"
lacks "材料のフォルダは新しいファイルに数えない" "$out" "- .model-input"
git -C "$rev" update-ref refs/remotes/origin/trunk HEAD
git -C "$rev" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/trunk
run review
has "origin/HEAD が指す既定のブランチと比べる" "$out" "## 差分(origin/trunk から分かれた"
ENV=(MODEL_ROLES_FILE="$table" FAKE_CODEX=input REVIEW_BASE=origin/main)
run review -
has "REVIEW_BASE があればそれと比べる" "$out" "## 差分(origin/main から分かれた"
has "標準入力で渡した設計を材料に書く" "$out" "## 設計"
ENV=(MODEL_ROLES_FILE="$table" REVIEW_BASE=origin/none)
run review
check "起点との分岐点が無ければ止める" "$status:$out" "1:"
has "見つからなかった起点を知らせる" "$err" "origin/none との分岐点が見つかりません"
DIR="$proj"

echo "=== 読み取りだけの権限"
echo "SECRET=1" > "$proj/.env"
echo "EXAMPLE=1" > "$proj/.env.example"
ENV=(MODEL_ROLES_FILE="$table" FAKE_ARGS="$work/args")
run plan -
args="$(cat "$work/args")"
has "codex には読み取りだけのプロファイルを渡す" "$args" 'default_permissions="model_role_read"'
has "秘密のファイルは読み取りも禁じる" "$args" "\"${proj}/.env\"=\"deny\""
lacks "見本(.example)は禁じない" "$args" ".env.example"
lacks "読み取りだけの役割には sandbox の指定を渡さない(プロファイルが無視されるため)" "$args" "--sandbox"
rm -f "$proj/.env" "$proj/.env.example"

echo "=== 高難度の実装(impl)"
ENV=(MODEL_ROLES_FILE="$table")
run impl -
check "表の impl の先頭のモデルに頼む" "$status:$out" "0:codex:impl-head"

ENV=(MODEL_ROLES_FILE="$table" FAKE_CODEX=prompt FAKE_ARGS="$work/args")
run impl -
rules="$(cat "$here/prompts/impl.md")"
has "共通の決まりは subagent の起動を禁じる" "$rules" "subagent も起動しません"
check "codex には、実装担当の決まりに続けて指示を渡す" "$status:$out" "0:${rules}

## 指示

依頼"
args="$(cat "$work/args")"
has "impl の codex には作業ツリーへの書き込みだけを許す" "$args" "workspace-write"
has "impl の codex のネットワークは切る" "$args" "sandbox_workspace_write.network_access=false"
DIR="$own"
run impl -
check "プロジェクトの prompt-impl.md があれば、その決まりを渡す" "$status:$out" "0:このプロジェクトの実装の決まり

## 指示

依頼"
DIR="$proj"

ENV=(MODEL_ROLES_FILE="$(table_file '{"impl":[{"cli":"agy","model":"x"}]}')")
run impl -
check "impl の先頭が codex でも claude でもなければ頼まずに止める" "$status:$out" "1:"
has "impl の先頭に置けるものを知らせる" "$err" "impl の先頭は codex か claude"

ENV=(MODEL_ROLES_FILE="$table" FAKE_CODEX=quota)
run impl -
check "impl は利用枠を使い切っても控えに回さず、終了コード 3 で止める" "$status" 3

# 決まりのファイルだけを欠いたスクリプトの写しを流す
copy="$work/models-without-rules"
mkdir -p "$copy"
cp -R "$here/model-role.sh" "$here/implement.sh" "$here/lib" "$copy/"
claude_table="$(table_file '{"impl":[{"cli":"claude","model":"impl-claude","effort":"xhigh"}]}')"
SCRIPT="$copy/model-role.sh"
for t in "$table" "$claude_table"; do
  ENV=(MODEL_ROLES_FILE="$t")
  run impl -
  check "実装担当の決まりを読めなければ、どの担当にも任せずに止める" "$status:$out" "1:"
  has "読めなかった決まりを知らせる" "$err" "実装担当の決まり"
done
SCRIPT="$here/model-role.sh"

echo "=== impl の先頭が Claude の subagent のとき"
task="$work/task.md"
printf '指示の本文' > "$task"
# codex を入れていない環境でも引き継げることを確かめるため、スクリプトが使う道具だけを置いた PATH で流す
tools="$work/tools-without-codex"
mkdir -p "$tools"
for name in bash jq git cat dirname basename env; do
  found="$(type -P "$name")" || { echo "${name} が PATH にありません" >&2; exit 1; }
  ln -s "$found" "$tools/$name"
done
no_codex=(CODEX_CLI_BIN_DIR="$work/no-codex" PATH="$tools")

ENV=(MODEL_ROLES_FILE="$claude_table" "${no_codex[@]}")
run impl "$task"
check "codex が無くても、何も起動せずに引き継ぎを出す" "$status:$err" "0:"
has "作業ツリーを書き換えていないことを書く" "$out" "作業ツリーはまだ何も書き換えていません"
has "引き継ぎに model を書く" "$out" "- model: impl-claude
"
has "引き継ぎに effort を書く" "$out" "- effort: xhigh
"
has "引き継ぎのプロンプトに、共通の決まり・作業ツリー・指示のファイルの絶対パスを書く" "$out" \
  "- prompt: ${here}/prompts/impl.md を読んで決まりに従い、${proj} の作業ツリーで、${task} の指示のとおりに実装してください。"
lacks "指示の本文は出さない" "$out" "指示の本文"

DIR="$own"
run impl "$task"
has "プロジェクトの prompt-impl.md があれば、引き継ぎにその絶対パスを書く" "$out" \
  "- prompt: ${own}/scripts/models/prompt-impl.md を読んで決まりに従い、${own} の作業ツリーで、"
DIR="$proj"

# CDPATH は . や / で始まらない相対パスにだけ効くので、リポジトリの中のファイルを指す
ENV=(MODEL_ROLES_FILE="$claude_table" "${no_codex[@]}" CDPATH=.)
run impl docs/development.md
has "指示のファイルを相対パスで渡しても、CDPATH があっても、引き継ぎには絶対パスを書く" "$status:$out" \
  "の作業ツリーで、${proj}/docs/development.md の指示のとおりに実装してください。"
check "CDPATH があっても成功する" "$status" 0

ENV=(MODEL_ROLES_FILE="$(table_file '{"impl":[{"cli":"claude","model":"impl-claude"}]}')" "${no_codex[@]}")
run impl "$task"
has "effort を省いた表では high を引き継ぐ" "$status:$out" "- effort: high
"

ENV=(MODEL_ROLES_FILE="$claude_table" "${no_codex[@]}")
run impl -
check "標準入力で渡しても引き継ぎを出す" "$status" 0
has "標準入力で渡した指示は、プロンプトに続けて書くよう案内する" "$out" "標準入力で渡した指示をそのまま続けて書く"
lacks "標準入力で渡した指示は出さない" "$out" "依頼"

run impl "$work/no-task.md"
check "指示のファイルを読めなければ、引き継ぎを出さずに止める" "$status:$out" "1:"
has "読めなかった指示のファイルを知らせる" "$err" "を読めません"

echo "=== 共通の役割の表の取得"
# ケースごとに取りに行く先(file:// の URL)と前回取れた写しの置き場所を分ける
place() {
  place_dir="$(mktemp -d "$work/fetch.XXXXXX")"
  cache="$place_dir/cache/roles.json"
  remote="$place_dir/remote.json"
}
# fetch_from <表の JSON|none> [足す環境...]: 取得先にその表を置いて(none なら消して)ENV を組む
fetch_from() {
  if [ "$1" = none ]; then rm -f "$remote"; else printf '%s' "$1" > "$remote"; fi
  shift
  ENV=(MODEL_ROLES_URL="file://${remote}" MODEL_ROLES_CACHE="$cache" "$@")
}
same_json() { [ "$(jq -cS . "$1" 2> /dev/null)" = "$(jq -cS . <<< "$2")" ] && echo 同じ || echo 違う; }
other_json='{"plan":[{"cli":"codex","model":"plan-new"}],"impl":[{"cli":"codex","model":"impl-new"}]}'

place
fetch_from "$table_json"
run plan -
check "取れた表で頼む" "$status:$out:$err" "0:codex:plan-head:"
check "取れた表を手元に写す" "$(same_json "$cache" "$table_json")" 同じ
fetch_from "$other_json"
run impl -
check "表を直すと次の実行から効く" "$status:$out" "0:codex:impl-new"
check "直した表を手元に写す" "$(same_json "$cache" "$other_json")" 同じ

place
with_claude='{"plan":[{"cli":"codex","model":"plan-head"}],"impl":[{"cli":"claude","model":"impl-claude","effort":"xhigh"}]}'
fetch_from "$with_claude"
run plan -
check "Claude の subagent(cli が claude)を持つ表も使える形として取る" "$status:$out:$err" "0:codex:plan-head:"
check "Claude の subagent を持つ表も写しに残す" "$(same_json "$cache" "$with_claude")" 同じ

place
fetch_from "$table_json"
run plan -
fetch_from none
run plan -
check "取れないときは前回取れた写しで動く" "$status:$out" "0:codex:plan-head"
has "写しで動いたことを標準エラーに出す" "$err" "を取れません。前回取れた写し"
check "取れないときは写しを書き換えない" "$(same_json "$cache" "$table_json")" 同じ

broken() {
  place
  fetch_from "$table_json"
  run plan -
  fetch_from "$2"
  run plan -
  check "崩れた表(${1})は使わず、前回取れた写しで動く" "$status:$out" "0:codex:plan-head"
  has "崩れた表(${1})を使わなかったことを標準エラーに出す" "$err" "の形が崩れています。前回取れた写し"
  check "崩れた表(${1})で写しを書き換えない" "$(same_json "$cache" "$table_json")" 同じ
}
broken "JSON として読めない" '{'
broken "空" ''
broken "JSON が 2 つ" "${table_json}${table_json}"
broken "役割が空の配列" '{"plan":[]}'
broken "知らない cli" '{"plan":[{"cli":"gemini","model":"m"}]}'
broken "impl のほかの役割に置いた claude" '{"plan":[{"cli":"claude","model":"m"}]}'
broken "impl の控えに置いた claude" '{"impl":[{"cli":"codex","model":"m"},{"cli":"claude","model":"m"}]}'
broken "空の model" '{"plan":[{"cli":"codex","model":""}]}'
broken "空の effort" '{"plan":[{"cli":"codex","model":"m","effort":""}]}'
broken "改行のある model" '{"plan":[{"cli":"codex","model":"m\n"}]}'
broken "改行のある effort" '{"plan":[{"cli":"codex","model":"m","effort":"high\n"}]}'
broken "null の effort" '{"plan":[{"cli":"codex","model":"m","effort":null}]}'
broken "知らないキー" '{"plan":[{"cli":"codex","model":"m","modle":"x"}]}'

place
fetch_from none
run plan -
check "取れず写しも無ければ、頼まずに終了コード 1 で止める" "$status:$out" "1:"
has "写しも無いことを知らせる" "$err" "前回取れた写しもありません"
has "取得先を替えているときは、その取得先を確かめるよう案内する" "$err" "MODEL_ROLES_URL の取得先"
lacks "取得先の URL は出さない" "$err" "file://"
[ ! -e "$cache" ] && r=無い || r=在る
check "取れなかったときは写しを作らない" "$r" 無い

place
fetch_from none
mkdir -p "$(dirname "$cache")"
printf '{' > "$cache"
run impl -
check "写しも崩れていれば止める" "$status:$out" "1:"

place
fetch_from "$table_json"
run plan -
fetch_from '{"plan":[{"cli":"codex","model":"plan-fetched"}]}' MODEL_ROLES_FILE="$(table_file "$other_json")"
run plan -
check "MODEL_ROLES_FILE があれば取りに行かない" "$status:$out" "0:codex:plan-new"
check "MODEL_ROLES_FILE があれば写しを書き換えない" "$(same_json "$cache" "$table_json")" 同じ

fetch_from "$table_json" MODEL_ROLES_FILE="$(table_file '{')"
run plan -
check "MODEL_ROLES_FILE の表が崩れていれば、写しがあっても止める" "$status" 1
has "崩れているのが MODEL_ROLES_FILE だと知らせる" "$err" "MODEL_ROLES_FILE"

place
blocked="$place_dir/blocked"
: > "$blocked"
fetch_from "$table_json"
ENV=(MODEL_ROLES_URL="file://${remote}" MODEL_ROLES_CACHE="$blocked/roles.json")
run plan -
check "写しを残せなくても、取れた表で動く" "$status:$out" "0:codex:plan-head"
has "写しを残せなかったことを標準エラーに出す" "$err" "残せませんでした"

place
folder="$place_dir/folder"
mkdir -p "$folder"
fetch_from "$table_json"
ENV=(MODEL_ROLES_URL="file://${remote}" MODEL_ROLES_CACHE="$folder")
run plan -
check "写しの置き場所がフォルダでも、取れた表で動く" "$status:$out" "0:codex:plan-head"
has "写しの置き場所がフォルダなら、残せなかったと知らせる" "$err" "残せませんでした"
check "写しの置き場所のフォルダには何も置かない" "$(ls -A "$folder")" ""

place
fetch_from '{"plan":[{"cli":"agy","model":"only"}]}'
run plan -
check "effort を省いた表も使える" "$status:$out" "0:agy:only"

echo "=== 最新版へのそろえ込み"
# コンテナに控えてある写し(~/.local/share/claude-container-setup/models)に見立てたフォルダから流す。
# 取り直す先(tar.gz)は、run.sh を目印の出力に替えた版にして、どの版が動いたかを見分ける
uhome="$work/uhome"
installed="$uhome/.local/share/claude-container-setup/models"
state="$uhome/.local/state/claude-container-setup"
mkdir -p "$(dirname "$installed")"
cp -R "$here" "$installed"
boot="$work/boot_id"
echo boot-1 > "$boot"
# release <名前> <run.sh の中身>: その版の tar.gz を作る(GitHub の tar.gz と同じく、先頭にリポジトリ名のフォルダが付く)
release() {
  local stage="$work/release-$1"
  mkdir -p "$stage/claude-container-setup-main"
  cp -R "$here" "$stage/claude-container-setup-main/models"
  printf '%s\n' "$2" > "$stage/claude-container-setup-main/models/run.sh"
  tar -czf "$work/release-$1.tar.gz" -C "$stage" claude-container-setup-main
}
release v2 'echo "v2:$*"'
release v3 'echo "v3:$*"'
release syntax 'if then'
update_env() {
  ENV=(HOME="$uhome" MODEL_ROLES_FILE="$table" CLAUDE_SETUP_BOOT_ID_FILE="$boot" MODEL_SCRIPTS_URL="file://$work/release-$1.tar.gz" "${@:2}")
}
SCRIPT="$installed/model-role.sh"

update_env none
run plan -
check "取れないときは、入っているスクリプトのまま動く" "$status:$out" "0:codex:plan-head"
has "取れなかったことを標準エラーに出す" "$err" "最新版を取れませんでした"
[ ! -e "$state/models-update" ] && r=無い || r=在る
check "取れなかったときは印を残さない(次の実行でまた確かめる)" "$r" 無い

update_env syntax
run plan -
check "取り直したスクリプトが壊れていれば、入っているもののまま動く" "$status:$out" "0:codex:plan-head"
has "壊れていたことを標準エラーに出す" "$err" "壊れているので使いません"
[ ! -e "$state/models-update" ] && r=無い || r=在る
check "壊れていたときは印を残さない" "$r" 無い

update_env v2 MODEL_SCRIPTS_AUTO_UPDATE=0
run plan -
check "MODEL_SCRIPTS_AUTO_UPDATE=0 なら取り直さない" "$status:$out" "0:codex:plan-head"

update_env v2
run plan -
check "コンテナを起動して最初の実行で最新版にそろえ、そろえた版で動く" "$status:$out:$err" "0:v2:plan -:"
check "そろえたら起動の ID を印に残す" "$(cat "$state/models-update")" boot-1
[ -x "$installed/model-role.sh" ] && r=実行できる || r=できない
check "そろえたスクリプトは実行できる" "$r" 実行できる
check "入れ替えの一時フォルダを残さない" "$(ls -A "$(dirname "$installed")")" models

update_env v3
run plan -
check "同じコンテナでは 24 時間たつまで確かめ直さない" "$status:$out" "0:v2:plan -"
touch -d '25 hours ago' "$state/models-update"
run plan -
check "24 時間たったら確かめ直す" "$status:$out" "0:v3:plan -"

echo boot-2 > "$boot"
update_env v2
run impl -
check "コンテナを起動し直したら確かめ直す(impl でも)" "$(cat "$state/models-update")" boot-2
check "impl は implement.sh に回す" "$status:$out" "0:codex:impl-head"
run plan -
check "起動し直した後にそろえた版で動く" "$status:$out" "0:v2:plan -"

# 作業ツリーから流したときは、控えてある写しがあっても書き換えない
echo boot-3 > "$boot"
update_env v3
SCRIPT="$here/model-role.sh"
run plan -
check "リポジトリの作業ツリーから流したときはそろえない" "$status:$out" "0:codex:plan-head"
check "作業ツリーから流したときは印を書き換えない" "$(cat "$state/models-update")" boot-2

if [ "$failures" -gt 0 ]; then
  echo "${failures} 件が失敗しました"
  exit 1
fi
echo "models/test.sh はすべて通りました"
