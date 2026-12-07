# pstack model configuration (Claude Code). One line per role. Delete a line to fall back to the skill default.
# `inherit-parent` or `auto`: the role runs on the parent chat model and never judges.
# defaults: 3
# budget: large (xhigh)
# 共通方針:
# - pstack は Claude 以外のモデルを選べない。Gemini はコンテナの agy CLI、OpenAI は codex CLI を使う(リポジトリの AGENTS.md 等に専用コマンドの指定があればそれに従う)。下の行は Claude が受け持つ役割(通常の実装は opus)。
# - 敵対レビュー(interrogate)は使わない。ルーティングで interrogate に当たる場面でも走らせない。
feature, refactoring: opus xhigh
bug-fix: opus xhigh
perf-issue: opus xhigh
hillclimb: opus xhigh
judgment and prose: opus xhigh
arena runners: fable high, opus high
arena cross-judge pool: inherit-parent
swarm workers: sonnet high
