#!/usr/bin/env bash
# Claude Projects の各スレッドのコンテナに共通ツール(agy / Codex CLI と自動ログインラッパー)を入れる。
# カレントディレクトリ(チェックアウトされたリポジトリ)に .nvmrc があれば、そのメジャーの Node と Corepack も有効にする。
set -uo pipefail
unset AGY_OAUTH_TOKEN CODEX_AUTH_JSON GEMINI_API_KEY OPENAI_API_KEY

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
project_dir="$PWD"
opt_root="${CLAUDE_SETUP_OPT_ROOT:-/opt}"
install_copy="${HOME}/.local/share/claude-container-setup"
env_file="${HOME}/.config/claude-container-setup/env.sh"
marker="# claude-container-setup-path"

failed=()
step() {
  local name="$1"
  shift
  echo "== ${name}" >&2
  "$@" || failed+=("$name")
}

# コンテナ内から後で手で流し直せるよう、スクリプト一式を控えておく
sync_toolkit() {
  if [ -d "$install_copy" ] && [ "$here" -ef "$install_copy" ]; then
    return 0
  fi
  local parent tmp_copy
  parent="$(dirname "$install_copy")"
  mkdir -p "$parent" || return 1
  tmp_copy="$(mktemp -d "${parent}/claude-container-setup.XXXXXX")" || return 1
  if ! cp -R "${here}/setup.sh" "${here}/agy" "${here}/codex" "$tmp_copy/"; then
    rm -rf "$tmp_copy"
    return 1
  fi
  chmod 755 "$tmp_copy/setup.sh" \
    "$tmp_copy/agy/install.sh" "$tmp_copy/agy/agy.sh" "$tmp_copy/agy/test.sh" \
    "$tmp_copy/codex/install.sh" "$tmp_copy/codex/codex.sh" "$tmp_copy/codex/test.sh" 2>/dev/null || true
  rm -rf "$install_copy"
  mv "$tmp_copy" "$install_copy"
}
step "共通スクリプトの配置" sync_toolkit

put_path_line() {
  local file="$1" line="$2" kept
  kept="$(mktemp)" || return 1
  if [ -f "$file" ]; then
    grep -v -e "$marker" -e '# .*-container-node$' \
      -e '^export PATH="/opt/node[0-9]*/bin:\$PATH" COREPACK_ENABLE_DOWNLOAD_PROMPT=0$' \
      "$file" > "$kept" || true
  fi
  printf '%s %s\n' "$line" "$marker" >> "$kept"
  cat "$kept" > "$file" && rm -f "$kept"
}

write_path_config() {
  local line="$1"
  mkdir -p "$(dirname "$env_file")" || return 1
  printf '%s\n' "$line" > "$env_file" || return 1
  put_path_line "${HOME}/.profile" "$line" && put_path_line "${HOME}/.bashrc" "$line"
}

setup_path_and_node() {
  local default_line='export PATH="$HOME/.local/bin:$PATH"'
  local raw_nvmrc="" ver="" node_major="" node_bin="" path_line=""

  if [ ! -f "${project_dir}/.nvmrc" ]; then
    write_path_config "$default_line"
    return $?
  fi

  raw_nvmrc="$(sed -e 's/#.*//' -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' "${project_dir}/.nvmrc" | grep -m1 . || true)"
  ver="${raw_nvmrc#[vV]}"
  node_major="${ver%%.*}"
  if [[ ! "$node_major" =~ ^[0-9]+$ ]]; then
    write_path_config "$default_line" || true
    echo ".nvmrc(${raw_nvmrc})から Node のメジャー番号を読めませんでした。" >&2
    return 1
  fi

  node_bin="${opt_root}/node${node_major}/bin"
  if [ ! -x "${node_bin}/node" ]; then
    write_path_config "$default_line" || true
    echo "${node_bin}/node がありません。コンテナの Node の配置を確認してください。" >&2
    return 1
  fi

  if ! PATH="${node_bin}:${PATH}" corepack enable; then
    write_path_config "$default_line" || true
    return 1
  fi

  path_line="export PATH=\"${node_bin}:\$HOME/.local/bin:\$PATH\" COREPACK_ENABLE_DOWNLOAD_PROMPT=0"
  write_path_config "$path_line"
}
step "PATH と Node" setup_path_and_node

# このプロセス自身にも同じ PATH を反映する(.nvmrc が無く npm が見当たらない場合は opt_root/node* の最新版を補う)
# shellcheck disable=SC1090
[ -f "$env_file" ] && . "$env_file"
if ! command -v npm > /dev/null 2>&1; then
  fallback_node="$(ls -d "${opt_root}"/node*/bin 2>/dev/null | sort -V | tail -n 1 || true)"
  [ -n "$fallback_node" ] && export PATH="${fallback_node}:${PATH}"
fi

step "agy" bash "${here}/agy/install.sh"
step "Codex" bash "${here}/codex/install.sh"

if [ "${#failed[@]}" -gt 0 ]; then
  echo "共通セットアップで失敗したもの: ${failed[*]}" >&2
  exit 1
fi
echo "共通セットアップが済みました(agy / codex)" >&2
