# ほかのモデルに読み取りを禁じるパスを、1 行に 1 つずつ書く。agy.sh・codex.sh・implement.sh が source する。
# 作業ツリーの秘密のファイル(.dev.vars・.env の類。見本の .example は除く)と、agy と Codex CLI のログインのトークン。

agy_token_file="${HOME}/.gemini/antigravity-cli/antigravity-oauth-token"
# Codex CLI のログインを置くフォルダ(共通セットアップの codex ラッパーが手元と共有フォルダに置く)。既定の場所と、環境変数で替えた場所。
# 手元(codex_home_dirs)はラッパーが親ごと作る。共有(codex_store_dirs)は親があるときだけ使う
codex_home_dirs=("${HOME}/.codex" "${CODEX_HOME:-}")
codex_store_dirs=(/mnt/project-files/.codex-auth "${CODEX_AUTH_STORE:-}")
codex_auth_dirs=("${codex_home_dirs[@]}" "${codex_store_dirs[@]}")

# 2 つ目の引数に -print0 を渡すと NUL で区切る(名前に改行を含むファイルも 1 つとして扱うため)
repo_secret_files() {
  find "$1" \( -name node_modules -o -name .git -o -name .next -o -name .open-next \
    -o -name .wrangler -o -name .pnpm-store \) -prune -o \
    \( -name '.dev.vars*' -o -name '.env*' \) ! -name '*.example' "${2:--print}"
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

# Codex の権限のプロファイルの filesystem に書く、読み取りも禁じるパスの一覧(TOML のインラインテーブルの中身)を書く。
# codex.sh(読み取りだけ)と implement.sh(作業ツリーへの書き込み)が同じ一覧を使う。Codex を起動するフォルダ(リポジトリの
# ルート)で呼ぶ(相対パスの CODEX_HOME などを、codex のラッパーと同じ場所に解くため)。
# 禁じるのは、作業ツリーの秘密のファイルと、ログインのトークンを置くフォルダごと(codex のラッパーが起動の後に書き戻す auth.json も
# 含めるため)。sandbox(bubblewrap)は無いパスとリンクを通るパスを禁じられない(親のフォルダを作ろうとして失敗する)ので、
# Codex のフォルダは先に作り(手元は親ごと、共有は親があるときだけ。ラッパーと同じ)、リンクを解いて渡す。
# どれかを調べきれなければ失敗を返す(禁じる一覧が欠けたまま起動しないため)
codex_secret_denies() {
  local repo="$1" list f p dir agy_dir paths=()
  list="$(mktemp)" || return 1
  if ! repo_secret_files "$repo" -print0 > "$list"; then
    rm -f -- "$list"
    return 1
  fi
  while IFS= read -r -d '' f; do
    p="$(realpath -e -- "$f")" || { rm -f -- "$list"; return 1; }
    paths+=("$p")
  done < "$list"
  rm -f -- "$list"
  for dir in "${codex_home_dirs[@]}"; do
    [ -n "$dir" ] || continue
    mkdir -p -m 700 -- "$dir" || return 1
    p="$(realpath -e -- "$dir")" || return 1
    paths+=("$p")
  done
  for dir in "${codex_store_dirs[@]}"; do
    [ -n "$dir" ] || continue
    [ -d "$(dirname -- "$dir")" ] || continue
    mkdir -p -m 700 -- "$dir" || return 1
    p="$(realpath -e -- "$dir")" || return 1
    paths+=("$p")
  done
  agy_dir="$(dirname -- "$agy_token_file")"
  if [ -d "$agy_dir" ]; then
    p="$(realpath -e -- "$agy_dir")" || return 1
    paths+=("$p")
  fi
  [ "${#paths[@]}" -gt 0 ] || return 0
  jq -rn '$ARGS.positional | unique | map("\(tojson)=\"deny\"") | join(",")' --args "${paths[@]}"
}
