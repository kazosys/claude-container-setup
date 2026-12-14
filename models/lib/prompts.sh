# 役割のプロンプトを選ぶ。run.sh と implement.sh が source する。
# プロジェクトの scripts/models/prompt-<名前>.md があればそれを使い、無ければ共通の prompts/<名前>.md を使う。
# 名前は役割(research・plan・review・impl と、プロジェクトが足した役割)と、読み取りだけの役割に続ける common・レビューの形の output-review。

# プロジェクトのプロンプトの絶対パスを標準出力に書く。無ければ 1、在るが使えなければ理由を標準エラーに出して 2 を返す。
# 使うのは、リポジトリの scripts/models の中に実体がある通常のファイルだけ。リンクは、ファイルでも途中のフォルダでも使わない
# (リンク先がリポジトリの外のログインのトークンや秘密のファイルだと、その中身を、モデルの読み取りの制限が効く前に
# プロンプトとして送ってしまう)。
#   project_prompt_file <リポジトリ> <名前>
project_prompt_file() {
  local dir="$1/scripts/models" file="$1/scripts/models/prompt-$2.md" real root
  [ -e "$file" ] || [ -L "$file" ] || return 1
  real="$(CDPATH='' cd -- "$dir" 2> /dev/null && pwd -P)" || real=""
  root="$(CDPATH='' cd -- "$1" 2> /dev/null && pwd -P)" || root=""
  if [ -L "$file" ] || [ ! -f "$file" ] || [ -z "$root" ] || [ "$real" != "${root}/scripts/models" ]; then
    echo "${file} は、リポジトリの中の通常のファイルではないので使いません(リンクは、リポジトリの外の中身をモデルに送りうるので受け付けません)。" >&2
    return 2
  fi
  printf '%s/prompt-%s.md\n' "$real" "$2"
}

# 選んだプロンプトの絶対パスを標準出力に書く。どちらにも無ければ 1、プロジェクトのものが在るのに使えなければ 2 を返す。
#   resolve_prompt_file <リポジトリ> <共通のスクリプトのフォルダ> <名前>
resolve_prompt_file() {
  local status=0
  project_prompt_file "$1" "$3" || status=$?
  [ "$status" -eq 1 ] || return "$status"
  [ -f "$2/prompts/$3.md" ] || return 1
  printf '%s/%s.md\n' "$(CDPATH='' cd -- "$2/prompts" && pwd -P)" "$3"
}
