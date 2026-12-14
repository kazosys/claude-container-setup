# 役割の表(役割ごとの担当と控え)を読む。run.sh と implement.sh が source する。
# 表の正本は全プロジェクト共通の kazosys/claude-container-setup の models/roles.json にあり、実行のたびに main から取る。
# 取れた表は形を確かめて手元に写しを残す。取れないとき・形が崩れているときは、前回取れた写しで動く
# (コンテナではセットアップ時に claude-container-setup が写しを置く)。
#
#   MODEL_ROLES_FILE   取りに行かずに使う表のファイル(commit する前に手元で試すときとテスト)
#   MODEL_ROLES_URL    取りに行く先(既定は claude-container-setup の main の models/roles.json)
#   MODEL_ROLES_CACHE  前回取れた写しの置き場所(既定は ~/.cache/model-roles/roles.json)

model_roles_source="claude-container-setup の models/roles.json"
model_roles_url="${MODEL_ROLES_URL:-https://raw.githubusercontent.com/kazosys/claude-container-setup/main/models/roles.json}"
model_roles_cache="${MODEL_ROLES_CACHE:-${XDG_CACHE_HOME:-${HOME}/.cache}/model-roles/roles.json}"

# ファイルの表が使える形なら、その表を 1 行の JSON で標準出力に書く(検査した内容をそのまま使うため、読むのは 1 回だけ)。
# JSON はちょうど 1 つで、役割名をキーにしたオブジェクト。
# 各役割は空でない配列で、各要素は cli(codex・agy・claude)・model(空でない文字列)・effort(任意の空でない文字列)だけを持つ。
# model と effort に改行などの制御文字は許さない(スクリプトが 1 行に 1 つずつ読むので、項目がずれる)。
# claude は CLI の起動ではなく、エージェントが Agent ツールで起動する subagent を指す。引き継ぎを出せるのは implement.sh だけなので、
# impl の先頭のほかに claude を置いた表は使わない。
read_model_roles() {
  [ -f "$1" ] && jq -esc '
    def text: type == "string" and length > 0 and (test("[[:cntrl:]]") | not);
    def entry: type == "object" and (keys - ["cli", "model", "effort"] | length == 0)
      and (.cli == "codex" or .cli == "agy" or .cli == "claude") and (.model | text) and ((has("effort") | not) or (.effort | text));
    def shape: type == "object" and length > 0 and all(.[]; type == "array" and length > 0 and all(.[]; entry));
    def claude_only_heads_impl: all(to_entries[]; .key as $role
      | all(.value | to_entries[]; .value.cli != "claude" or ($role == "impl" and .key == 0)));
    if length == 1 and (.[0] | if shape then claude_only_heads_impl else false end) then .[0] else false end
  ' -- "$1" 2> /dev/null
}

# 使える表を標準出力に書く。使える表が 1 つも無ければ、理由と直し方を標準エラーに出して 1 を返す。
load_model_roles() {
  if ! command -v jq > /dev/null; then
    echo "jq が要ります。apt-get install -y jq などで入れてから流してください。" >&2
    return 1
  fi

  if [ -n "${MODEL_ROLES_FILE:-}" ]; then
    read_model_roles "$MODEL_ROLES_FILE" && return 0
    echo "MODEL_ROLES_FILE に指定した ${MODEL_ROLES_FILE} を、役割の表として読めません。cli・model・effort の形を直してください。" >&2
    return 1
  fi

  # 取った表は検査を通るまで一時ファイルに置き、通ったら写しと置き換える(同時に流しても書きかけの写しを読ませない)
  local tmp="" reason="を取れません"
  if mkdir -p "$(dirname "$model_roles_cache")" 2> /dev/null; then
    tmp="$(mktemp "${model_roles_cache}.XXXXXX" 2> /dev/null)" || tmp=""
  fi
  [ -n "$tmp" ] || tmp="$(mktemp)"
  local roles=""
  if curl -fsSL --connect-timeout 3 --max-time 5 -o "$tmp" -- "$model_roles_url" 2> /dev/null; then
    if roles="$(read_model_roles "$tmp")"; then
      printf '%s\n' "$roles"
      if [ "$(dirname "$tmp")" -ef "$(dirname "$model_roles_cache")" ] && [ ! -d "$model_roles_cache" ] \
        && mv -f -- "$tmp" "$model_roles_cache" 2> /dev/null; then
        return 0
      fi
      rm -f -- "$tmp"
      echo "共通の役割の表を手元の写し(${model_roles_cache})に残せませんでした。今回は取れた表で動きます。" >&2
      return 0
    fi
    reason="の形が崩れています"
  fi
  rm -f -- "$tmp"

  if roles="$(read_model_roles "$model_roles_cache")"; then
    echo "共通の役割の表(${model_roles_source})${reason}。前回取れた写し(${model_roles_cache})で動きます。" >&2
    printf '%s\n' "$roles"
    return 0
  fi
  local where="raw.githubusercontent.com"
  [ -z "${MODEL_ROLES_URL:-}" ] || where="MODEL_ROLES_URL の取得先"
  echo "共通の役割の表(${model_roles_source})${reason}。前回取れた写しもありません。${where} に届くか確かめるか、MODEL_ROLES_FILE に表のファイルを指定して流し直してください。" >&2
  return 1
}
