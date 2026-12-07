#!/usr/bin/env bash
# claude-container-seed スキルを Antigravity(~/.gemini/config/skills) と Claude Code(~/.claude/skills) にインストールする。
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
skill_src="${here}/skills/claude-container-seed"
seed_src="${here}/issue-seed.sh"

agy_skills="${AGY_GLOBAL_SKILLS_DIR:-${HOME}/.gemini/config/skills}"
claude_skills="${CLAUDE_GLOBAL_SKILLS_DIR:-${HOME}/.claude/skills}"

install_to() {
  local root="$1" target="${1}/claude-container-seed"
  mkdir -p "${target}/scripts"
  cp "${skill_src}/SKILL.md" "${target}/SKILL.md"
  cp "$seed_src" "${target}/scripts/issue-seed.sh"
  chmod 755 "${target}/scripts/issue-seed.sh"
  echo "インストール済み: ${target}"
}

install_to "$agy_skills"
install_to "$claude_skills"
