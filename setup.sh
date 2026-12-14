#!/usr/bin/env bash
# Claude Projects の各スレッドのコンテナに共通ツール(agy / Codex CLI と自動ログインラッパー)を入れる。
# カレントディレクトリまたは直下サブディレクトリに .nvmrc があれば、そのメジャーの Node と Corepack も有効にする。
# --with-project を渡すと、各リポジトリの scripts/container/setup.sh または標準の依存導入・Playwright Chromium 導入を続けて実行し、ラッパーと PATH を保護する。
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
local_bin="${CLAUDE_SETUP_BIN_DIR:-${HOME}/.local/bin}"
install_copy="${HOME}/.local/share/claude-container-setup"
config_dir="${CLAUDE_SETUP_CONFIG_DIR:-${HOME}/.config/claude-container-setup}"
container_skills_dir="${CLAUDE_CONTAINER_SKILLS_DIR:-${HOME}/.claude/skills}"
container_rules_dir="${CLAUDE_CONTAINER_RULES_DIR:-${HOME}/.claude/rules}"
model_roles_cache="${MODEL_ROLES_CACHE:-${XDG_CACHE_HOME:-${HOME}/.cache}/model-roles/roles.json}"
env_file="${config_dir}/env.sh"
project_key_file="${config_dir}/project-key"
marker="# claude-container-setup-path"
node_wrapper_marker="# claude-container-setup-node-wrapper"
selected_node_bin=""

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
  if [ -d "${here}/skills" ]; then
    cp -R "${here}/skills" "$tmp_copy/" || { rm -rf "$tmp_copy"; return 1; }
  fi
  if [ -d "${here}/rules" ]; then
    cp -R "${here}/rules" "$tmp_copy/" || { rm -rf "$tmp_copy"; return 1; }
  fi
  if [ -d "${here}/models" ]; then
    cp -R "${here}/models" "$tmp_copy/" || { rm -rf "$tmp_copy"; return 1; }
  fi
  chmod 755 "$tmp_copy/setup.sh" \
    "$tmp_copy/agy/install.sh" "$tmp_copy/agy/agy.sh" "$tmp_copy/agy/test.sh" \
    "$tmp_copy/codex/install.sh" "$tmp_copy/codex/codex.sh" "$tmp_copy/codex/device-login.sh" "$tmp_copy/codex/test.sh" \
    "$tmp_copy"/models/*.sh 2>/dev/null || true
  rm -rf "$install_copy"
  mv "$tmp_copy" "$install_copy"
}
step "共通スクリプトの配置" sync_toolkit

install_cli_entrypoint() {
  local tmp
  mkdir -p "$local_bin" || return 1
  tmp="$(mktemp "${local_bin}/claude-container-setup.XXXXXX")" || return 1
  if ! {
    printf '#!/usr/bin/env bash\n'
    printf 'exec bash "${HOME}/.local/share/claude-container-setup/setup.sh" --with-project "$@"\n'
  } > "$tmp"; then
    rm -f "$tmp"
    return 1
  fi
  chmod 755 "$tmp" && mv -f "$tmp" "${local_bin}/claude-container-setup" || { rm -f "$tmp"; return 1; }
}
step "CLI エントリポイント" install_cli_entrypoint

# ほかのモデルに役割を頼むコマンド model-role を置く。入口(models/entry.sh)は、最新版へのそろえ込みが取り直した版があればそれを、
# 無ければ控えた models/model-role.sh を呼ぶ。セットアップを流したら、取り直した版の選択と確かめた印を消し、
# いま控えた版から動かして、次の実行で main と確かめ直させる(古い取り直しが、新しく控えた版より先に使われないように)。
model_role_marker="# model-role-entrypoint"
install_model_role_cli() {
  local tmp state_dir="${CLAUDE_SETUP_STATE_DIR:-${HOME}/.local/state/claude-container-setup}"
  [ -f "${here}/models/entry.sh" ] || return 0
  mkdir -p "$local_bin" || return 1
  tmp="$(mktemp "${local_bin}/model-role.XXXXXX")" || return 1
  if ! cp "${here}/models/entry.sh" "$tmp"; then
    rm -f "$tmp"
    return 1
  fi
  chmod 755 "$tmp" && mv -f "$tmp" "${local_bin}/model-role" || { rm -f "$tmp"; return 1; }
  rm -f "${state_dir}/models/current" "${state_dir}/models-update"
}
step "model-role コマンド" install_model_role_cli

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

clear_node_shims() {
  local tool dst target
  for tool in node npm npx corepack pnpm pnpx yarn yarnpkg; do
    dst="${local_bin}/${tool}"
    if [ -L "$dst" ]; then
      target="$(readlink "$dst" 2>/dev/null || true)"
      case "$target" in
        "${opt_root}/node"*) rm -f "$dst" ;;
      esac
    elif [ -f "$dst" ] && grep -qF "$node_wrapper_marker" "$dst" 2>/dev/null; then
      rm -f "$dst"
    fi
  done
}

install_node_shims() {
  local node_bin="$1" tool q_bin q_tool tmp
  mkdir -p "$local_bin" || return 1
  clear_node_shims || return 1
  for tool in node npm npx; do
    if [ -x "${node_bin}/${tool}" ] || [ -L "${node_bin}/${tool}" ]; then
      ln -sfn "${node_bin}/${tool}" "${local_bin}/${tool}" || return 1
    fi
  done
  q_bin="$(printf '%q' "$node_bin")"
  for tool in corepack pnpm pnpx yarn yarnpkg; do
    if [ -x "${node_bin}/${tool}" ] || [ -L "${node_bin}/${tool}" ]; then
      q_tool="$(printf '%q' "${node_bin}/${tool}")"
      tmp="$(mktemp "${local_bin}/${tool}.XXXXXX")" || return 1
      if ! {
        printf '#!/usr/bin/env bash\n'
        printf '%s\n' "$node_wrapper_marker"
        printf 'export COREPACK_ENABLE_DOWNLOAD_PROMPT="${COREPACK_ENABLE_DOWNLOAD_PROMPT:-0}"\n'
        printf 'PATH=%s:"$PATH" exec %s ${1+"$@"}\n' "$q_bin" "$q_tool"
      } > "$tmp"; then
        rm -f "$tmp"
        return 1
      fi
      chmod 755 "$tmp" && mv -f "$tmp" "${local_bin}/${tool}" || { rm -f "$tmp"; return 1; }
    fi
  done
}

setup_path_and_node() {
  local default_line='export PATH="$HOME/.local/bin:$PATH"'
  local nvmrc_files=() f="" raw_nvmrc="" ver="" node_major=""
  local max_major="" distinct_count=0 seen_majors=" "
  local node_bin="" path_line=""
  selected_node_bin=""

  if [ -f "${project_dir}/.nvmrc" ]; then
    nvmrc_files+=("${project_dir}/.nvmrc")
  else
    for f in "${project_dir}"/*/.nvmrc; do
      [ -f "$f" ] && nvmrc_files+=("$f")
    done
  fi

  if [ "${#nvmrc_files[@]}" -eq 0 ]; then
    clear_node_shims || true
    write_path_config "$default_line"
    return $?
  fi

  for f in "${nvmrc_files[@]}"; do
    raw_nvmrc="$(sed -e 's/#.*//' -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' "$f" | grep -m1 . || true)"
    ver="${raw_nvmrc#[vV]}"
    node_major="${ver%%.*}"
    if [[ ! "$node_major" =~ ^[0-9]+$ ]]; then
      clear_node_shims || true
      write_path_config "$default_line" || true
      echo "${f}(${raw_nvmrc})から Node のメジャー番号を読めませんでした。" >&2
      return 1
    fi
    if [ ! -x "${opt_root}/node${node_major}/bin/node" ]; then
      clear_node_shims || true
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
    clear_node_shims || true
    write_path_config "$default_line" || true
    return 1
  fi

  if ! install_node_shims "$node_bin"; then
    clear_node_shims || true
    write_path_config "$default_line" || true
    return 1
  fi
  selected_node_bin="$node_bin"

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

install_container_skills() {
  local src_skill="${here}/skills/codex-container-login/SKILL.md"
  local dst_dir="${container_skills_dir}/codex-container-login"
  [ -f "$src_skill" ] || return 0
  mkdir -p "$dst_dir" || return 1
  cp "$src_skill" "${dst_dir}/SKILL.md"
}
step "コンテナ用スキル" install_container_skills

install_container_rules() {
  local src_rule="${here}/rules/pstack-models.md"
  [ -f "$src_rule" ] || return 0
  mkdir -p "$container_rules_dir" || return 1
  cp "$src_rule" "${container_rules_dir}/pstack-models.md"
}
step "コンテナ用ルール" install_container_rules

# 役割の表(models/roles.json)の写しを、model-role のスクリプトが前回取れた写しとして読む場所に置く。
# スクリプトは実行のたびに main の表を取りに行き、取れないときだけこの写しで動く。
# 使える写しがすでにあれば、スクリプトがその後に取った新しい表かもしれないので置き換えない。
install_model_roles() {
  local src="${here}/models/roles.json" tmp
  [ -f "$src" ] || return 0
  if [ -f "$model_roles_cache" ] && bash "${here}/models/check.sh" "$model_roles_cache" 2>/dev/null; then
    return 0
  fi
  bash "${here}/models/check.sh" "$src" || { echo "同梱の models/roles.json を使えないので、写しを置きません" >&2; return 1; }
  mkdir -p "$(dirname "$model_roles_cache")" || return 1
  tmp="$(mktemp "${model_roles_cache}.XXXXXX")" || return 1
  cp "$src" "$tmp" && mv "$tmp" "$model_roles_cache" || { rm -f "$tmp"; return 1; }
}
step "役割の表の写し" install_model_roles

setup_repo_dir() {
  local repo_dir="$1" label="$2" hook="${1}/scripts/container/setup.sh"
  if [ -f "$hook" ] && [ ! "$hook" -ef "${BASH_SOURCE[0]}" ]; then
    step "プロジェクト固有${label}" bash "$hook"
    return
  fi

  if [ -f "${repo_dir}/pnpm-lock.yaml" ]; then
    if ! command -v pnpm > /dev/null 2>&1 && command -v corepack > /dev/null 2>&1; then
      COREPACK_ENABLE_DOWNLOAD_PROMPT=0 corepack enable 2>/dev/null || true
    fi
    step "依存${label}" bash -c 'cd "$1" && COREPACK_ENABLE_DOWNLOAD_PROMPT=0 pnpm install --frozen-lockfile' _ "$repo_dir"
  elif [ -f "${repo_dir}/package-lock.json" ]; then
    step "依存${label}" bash -c 'cd "$1" && npm ci' _ "$repo_dir"
  elif [ -f "${repo_dir}/yarn.lock" ]; then
    step "依存${label}" bash -c 'cd "$1" && COREPACK_ENABLE_DOWNLOAD_PROMPT=0 yarn install --immutable || COREPACK_ENABLE_DOWNLOAD_PROMPT=0 yarn install --frozen-lockfile' _ "$repo_dir"
  fi

  if [ -x "${repo_dir}/node_modules/.bin/playwright" ]; then
    if [ -f "${repo_dir}/pnpm-lock.yaml" ]; then
      step "Playwright の Chromium${label}" bash -c 'cd "$1" && COREPACK_ENABLE_DOWNLOAD_PROMPT=0 pnpm exec playwright install chromium' _ "$repo_dir"
    else
      step "Playwright の Chromium${label}" bash -c 'cd "$1" && ./node_modules/.bin/playwright install chromium' _ "$repo_dir"
    fi
  fi
}

if [ "$run_project_hooks" -eq 1 ]; then
  if [ -f "${project_dir}/package.json" ] \
    || { [ -f "${project_dir}/scripts/container/setup.sh" ] && [ ! "${project_dir}/scripts/container/setup.sh" -ef "${BASH_SOURCE[0]}" ]; } \
    || [ -e "${project_dir}/.git" ]; then
    setup_repo_dir "$project_dir" ""
  else
    for sub in "${project_dir}"/*; do
      [ -d "$sub" ] || continue
      if [ -e "${sub}/.git" ] || [ -f "${sub}/package.json" ] || [ -f "${sub}/scripts/container/setup.sh" ]; then
        setup_repo_dir "$sub" " ($(basename "$sub"))"
      fi
    done
  fi

  ag_bin="${AGY_CLI_BIN_DIR:-${HOME}/.local/bin}/agy"
  cx_bin="${CODEX_CLI_BIN_DIR:-${HOME}/.local/bin}/codex"
  cx_dl_bin="${CODEX_CLI_BIN_DIR:-${HOME}/.local/bin}/codex-device-login"
  if ! grep -qF "$marker" "${HOME}/.profile" 2>/dev/null || ! grep -qF "$marker" "${HOME}/.bashrc" 2>/dev/null; then
    step "PATH の再反映" setup_path_and_node
  fi
  if [ -n "$selected_node_bin" ]; then
    if [ ! -L "${local_bin}/node" ] \
      || [ "$(readlink "${local_bin}/node" 2>/dev/null || true)" != "${selected_node_bin}/node" ] \
      || { [ -x "${selected_node_bin}/pnpm" ] && ! grep -qF "$node_wrapper_marker" "${local_bin}/pnpm" 2>/dev/null; }; then
      step "Node シムの再反映" install_node_shims "$selected_node_bin"
    fi
  fi
  if [ ! -x "$ag_bin" ] || ! grep -qF '# agy-multi-project-wrapper' "$ag_bin" 2>/dev/null; then
    step "agy ラッパーの再反映" bash "${here}/agy/install.sh"
  fi
  if [ ! -x "$cx_bin" ] || ! grep -qF '# codex-multi-project-wrapper' "$cx_bin" 2>/dev/null || [ ! -x "$cx_dl_bin" ]; then
    step "Codex ラッパーの再反映" bash "${here}/codex/install.sh"
  fi
  if [ -f "${here}/skills/codex-container-login/SKILL.md" ] && [ ! -f "${container_skills_dir}/codex-container-login/SKILL.md" ]; then
    step "コンテナ用スキルの再反映" install_container_skills
  fi
  if [ -f "${here}/rules/pstack-models.md" ] && [ ! -f "${container_rules_dir}/pstack-models.md" ]; then
    step "コンテナ用ルールの再反映" install_container_rules
  fi
  if [ -f "${here}/models/roles.json" ] && [ ! -f "$model_roles_cache" ]; then
    step "役割の表の写しの再反映" install_model_roles
  fi
  if [ -f "${here}/models/entry.sh" ] \
    && { [ ! -x "${local_bin}/model-role" ] || ! grep -qF "$model_role_marker" "${local_bin}/model-role" 2>/dev/null; }; then
    step "model-role コマンドの再反映" install_model_role_cli
  fi
fi

if [ "${#failed[@]}" -gt 0 ]; then
  echo "共通セットアップで失敗したもの: ${failed[*]}" >&2
  exit 1
fi
echo "共通セットアップが済みました(agy / codex)" >&2
