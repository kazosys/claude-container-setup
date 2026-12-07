#!/usr/bin/env bash
# Claude Projects の各スレッドのコンテナに共通ツール(agy / Codex CLI と自動ログインラッパー)を入れる。
# カレントディレクトリまたは直下サブディレクトリに .nvmrc があれば、そのメジャーの Node と Corepack も有効にする。
# --with-project を渡すと、リポジトリ固有の scripts/container/setup.sh も続けて実行し、ラッパーと PATH を保護する。
set -uo pipefail

run_project_hooks=0
for arg in "$@"; do
  case "$arg" in
    --with-project) run_project_hooks=1 ;;
    *)
      echo "使い方: bash setup.sh [--with-project]" >&2
      exit 2
      ;;
  esac
done

unset AGY_OAUTH_TOKEN GEMINI_API_KEY OPENAI_API_KEY CODEX_PROJECT_KEY
for _v in $(compgen -v CODEX_AUTH_JSON || true); do
  case "$_v" in
    CODEX_AUTH_JSON | CODEX_AUTH_JSON_*) unset -v "$_v" ;;
  esac
done
unset -v _v

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
project_dir="$PWD"
opt_root="${CLAUDE_SETUP_OPT_ROOT:-/opt}"
install_copy="${HOME}/.local/share/claude-container-setup"
config_dir="${CLAUDE_SETUP_CONFIG_DIR:-${HOME}/.config/claude-container-setup}"
env_file="${config_dir}/env.sh"
project_key_file="${config_dir}/project-key"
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

normalize_key() {
  printf '%s' "$1" \
    | tr '[:lower:]' '[:upper:]' \
    | sed -E 's/[^A-Z0-9]+/_/g; s/^_+//; s/_+$//'
}

repo_name_from_dir() {
  local dir="$1" url="" top=""
  url="$(git -C "$dir" config --get remote.origin.url 2>/dev/null || true)"
  if [ -n "$url" ]; then
    url="${url%/}"
    url="${url%.git}"
    url="${url##*/}"
    url="${url##*:}"
    if [ -n "$url" ]; then
      printf '%s' "$url"
      return 0
    fi
  fi
  top="$(git -C "$dir" rev-parse --show-toplevel 2>/dev/null || true)"
  if [ -n "$top" ]; then
    basename "$top"
    return 0
  fi
  return 1
}

detect_project_key() {
  local target="" d="" count=0 raw="" key=""
  if [ -e "${project_dir}/.git" ]; then
    target="$project_dir"
  else
    for d in "${project_dir}"/*/.git; do
      [ -e "$d" ] || continue
      count=$((count + 1))
      target="${d%/.git}"
    done
    [ "$count" -eq 1 ] || target=""
  fi

  mkdir -p "$config_dir" || return 1
  if [ -n "$target" ] && raw="$(repo_name_from_dir "$target" 2>/dev/null)"; then
    key="$(normalize_key "$raw")"
    if [ -n "$key" ]; then
      printf '%s\n' "$key" > "$project_key_file" || return 1
      return 0
    fi
  fi
  rm -f "$project_key_file"
}
step "プロジェクト識別" detect_project_key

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
  mkdir -p "$config_dir" || return 1
  printf '%s\n' "$line" > "$env_file" || return 1
  put_path_line "${HOME}/.profile" "$line" && put_path_line "${HOME}/.bashrc" "$line"
}

setup_path_and_node() {
  local default_line='export PATH="$HOME/.local/bin:$PATH"'
  local nvmrc_files=() f="" raw_nvmrc="" ver="" node_major=""
  local max_major="" distinct_count=0 seen_majors=" "
  local node_bin="" path_line=""

  if [ -f "${project_dir}/.nvmrc" ]; then
    nvmrc_files+=("${project_dir}/.nvmrc")
  else
    for f in "${project_dir}"/*/.nvmrc; do
      [ -f "$f" ] && nvmrc_files+=("$f")
    done
  fi

  if [ "${#nvmrc_files[@]}" -eq 0 ]; then
    write_path_config "$default_line"
    return $?
  fi

  for f in "${nvmrc_files[@]}"; do
    raw_nvmrc="$(sed -e 's/#.*//' -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' "$f" | grep -m1 . || true)"
    ver="${raw_nvmrc#[vV]}"
    node_major="${ver%%.*}"
    if [[ ! "$node_major" =~ ^[0-9]+$ ]]; then
      write_path_config "$default_line" || true
      echo "${f}(${raw_nvmrc})から Node のメジャー番号を読めませんでした。" >&2
      return 1
    fi
    if [ ! -x "${opt_root}/node${node_major}/bin/node" ]; then
      write_path_config "$default_line" || true
      echo "${opt_root}/node${node_major}/bin/node がありません。コンテナの Node の配置を確認してください。" >&2
      return 1
    fi
    case "$seen_majors" in
      *" ${node_major} "*) ;;
      *)
        seen_majors="${seen_majors}${node_major} "
        distinct_count=$((distinct_count + 1))
        ;;
    esac
    if [ -z "$max_major" ] || [ "$node_major" -gt "$max_major" ]; then
      max_major="$node_major"
    fi
  done

  if [ "$distinct_count" -gt 1 ]; then
    echo "複数の .nvmrc が見つかったため、最大の Node ${max_major} を使います。" >&2
  fi

  node_bin="${opt_root}/node${max_major}/bin"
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

if [ "$run_project_hooks" -eq 1 ]; then
  hooks=()
  if [ -f "${project_dir}/scripts/container/setup.sh" ] && [ ! "${project_dir}/scripts/container/setup.sh" -ef "${BASH_SOURCE[0]}" ]; then
    hooks+=("${project_dir}/scripts/container/setup.sh")
  else
    for hook in "${project_dir}"/*/scripts/container/setup.sh; do
      if [ -f "$hook" ] && [ ! "$hook" -ef "${BASH_SOURCE[0]}" ]; then
        hooks+=("$hook")
      fi
    done
  fi

  for hook in "${hooks[@]}"; do
    hook_rel="${hook#"${project_dir}/"}"
    if [ "$hook_rel" = "scripts/container/setup.sh" ]; then
      step "プロジェクト固有" bash "$hook"
    else
      hook_name="${hook_rel%/scripts/container/setup.sh}"
      step "プロジェクト固有 (${hook_name})" bash "$hook"
    fi
  done

  ag_bin="${AGY_CLI_BIN_DIR:-${HOME}/.local/bin}/agy"
  cx_bin="${CODEX_CLI_BIN_DIR:-${HOME}/.local/bin}/codex"
  if ! grep -qF "$marker" "${HOME}/.profile" 2>/dev/null || ! grep -qF "$marker" "${HOME}/.bashrc" 2>/dev/null; then
    step "PATH の再反映" setup_path_and_node
  fi
  if [ ! -x "$ag_bin" ] || ! grep -qF '# agy-multi-project-wrapper' "$ag_bin" 2>/dev/null; then
    step "agy ラッパーの再反映" bash "${here}/agy/install.sh"
  fi
  if [ ! -x "$cx_bin" ] || ! grep -qF '# codex-multi-project-wrapper' "$cx_bin" 2>/dev/null; then
    step "Codex ラッパーの再反映" bash "${here}/codex/install.sh"
  fi
fi

if [ "${#failed[@]}" -gt 0 ]; then
  echo "共通セットアップで失敗したもの: ${failed[*]}" >&2
  exit 1
fi
echo "共通セットアップが済みました(agy / codex)" >&2
