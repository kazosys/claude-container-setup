#!/usr/bin/env bash
# model-role-entrypoint
# ~/.local/bin/model-role に置く入口(setup.sh が写す)。最新版へのそろえ込みが取り直した版(current)があればそれを、
# 無ければセットアップが控えた版を呼ぶ。入口はセットアップでしか入れ替わらないので、ここは場所を選ぶだけにする
c="${CLAUDE_SETUP_STATE_DIR:-${HOME}/.local/state/claude-container-setup}/models/current/model-role.sh"
[ -f "$c" ] || c="${HOME}/.local/share/claude-container-setup/models/model-role.sh"
exec bash "$c" "$@"
