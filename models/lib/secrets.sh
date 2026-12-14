# ほかのモデルに読み取りを禁じるパスを、1 行に 1 つずつ書く。agy.sh と codex.sh が source する。
# 作業ツリーの秘密のファイル(.dev.vars・.env の類。見本の .example は除く)と、agy と Codex CLI のログインのトークン。

agy_token_file="${HOME}/.gemini/antigravity-cli/antigravity-oauth-token"
# Codex CLI のログインを置くフォルダ(共通セットアップの codex ラッパーが手元と共有フォルダに置く)。既定の場所と、環境変数で替えた場所
codex_auth_dirs=("${HOME}/.codex" "${CODEX_HOME:-}" /mnt/project-files/.codex-auth "${CODEX_AUTH_STORE:-}")

repo_secret_files() {
  find "$1" \( -name node_modules -o -name .git -o -name .next -o -name .open-next \
    -o -name .wrangler -o -name .pnpm-store \) -prune -o \
    \( -name '.dev.vars*' -o -name '.env*' \) ! -name '*.example' -print
}

# 作業ツリーの秘密のファイルと、ログインのトークンのファイル。フォルダがあれば、リンクを解いたパスと、リンクのままのパスの両方を書く。
# 作業ツリーを調べきれなかったときは失敗を返す(禁じる一覧が欠けたままモデルを起動しないため)
secret_paths() {
  local dir files
  files="$(repo_secret_files "$1")" || return 1
  {
    [ -z "$files" ] || printf '%s\n' "$files"
    echo "$agy_token_file"
    for dir in "${codex_auth_dirs[@]}"; do
      [ -n "$dir" ] || continue
      case "$dir" in /*) ;; *) dir="${PWD}/${dir}" ;; esac
      if [ -d "$dir" ]; then
        (CDPATH='' cd -- "$dir" > /dev/null && echo "$(pwd -P)/auth.json" && echo "$(pwd -L)/auth.json")
      else
        echo "$(printf '%s' "$dir" | tr -s /)/auth.json" | sed 's|//auth.json$|/auth.json|'
      fi
    done
  } | sort -u
}
