# 役割のプロンプトを選ぶ。run.sh と implement.sh が source する。
# プロジェクトの scripts/models/prompt-<名前>.md があればそれを使い、無ければ共通の prompts/<名前>.md を使う。
# 名前は役割(research・plan・review・impl と、プロジェクトが足した役割)と、全役割に付ける common・レビューの形の output-review。

# プロジェクトがその名前のプロンプトを持っていれば 0
has_project_prompt() {
  [ -f "$1/scripts/models/prompt-$2.md" ]
}

# 選んだプロンプトの絶対パスを標準出力に書く。どちらにも無ければ何も書かずに 1 を返す。
#   resolve_prompt_file <リポジトリ> <共通のスクリプトのフォルダ> <名前>
resolve_prompt_file() {
  local file
  for file in "$1/scripts/models/prompt-$3.md" "$2/prompts/$3.md"; do
    if [ -f "$file" ]; then
      printf '%s/%s\n' "$(CDPATH='' cd -- "$(dirname -- "$file")" && pwd -P)" "$(basename -- "$file")"
      return 0
    fi
  done
  return 1
}
