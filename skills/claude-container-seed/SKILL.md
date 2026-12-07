---
name: claude-container-seed
description: >-
  Claude Projects のクラウド環境(Default)に設定する Codex CLI 用の種(CODEX_AUTH_JSON_<PROJECT_KEY>)
  または Antigravity CLI 用の種(AGY_OAUTH_TOKEN)を発行してクリップボードにコピーする。
  ユーザーが「〇〇用の Codex の種を発行して」「CODEX_AUTH_JSON を取得して」「agy のトークンをコピーして」
  などと依頼したときに使う。
---

# Claude Container Seed 発行スキル

Claude Projects の `Default` クラウド環境に設定するシード値を、対話端末やログに秘匿情報を一切出さずにクリップボードへコピーします。

## 実行手順

同梱の [issue-seed.sh](./scripts/issue-seed.sh) を使います。

1. **Codex の種（`CODEX_AUTH_JSON_<PROJECT_KEY>`）を発行するとき**
   - ユーザーが指定したプロジェクト名（GitHub リポジトリがある場合はリポジトリ名、例: `esti-rail`、`kazosys/shift-rail`、`EstiRail`）を引数に渡して実行します。
   ```bash
   bash scripts/issue-seed.sh codex <repo-or-project-name>
   ```
   - `codex login` はローカルブラウザを開き、完了後に `pbcopy` でクリップボードへ書き込むため、サンドボックス外で実行します（ユーザーのブラウザ承認を待つ）。
   - リポジトリ名が不明な場合は、現在の作業ディレクトリ名や `git remote` ではなく、どのプロジェクト向けかをユーザーに確認するか指定された名前をそのまま渡します。

2. **agy の種（`AGY_OAUTH_TOKEN`）をコピーするとき**
   ```bash
   bash scripts/issue-seed.sh agy
   ```
   - `AGY_OAUTH_TOKEN` は全プロジェクト共通で 1 つ使い回せます。ローカルで未ログインのエラーが出た場合は、端末で `agy` を起動して Google ログインするよう案内します。

## 厳守事項（セキュリティ）

- **`pbpaste` を実行しない**。クリップボードの中身・`auth.json`・`antigravity-oauth-token` を絶対に読み取らない。
- トークンの値をチャットやログに出力しない。
- 実行後は、スクリプトが出力した **`環境変数名`**（例: `CODEX_AUTH_JSON_ESTI_RAIL`）と「クリップボードにコピー済みなので、Claude の `Default` クラウド環境の環境変数に追加してペーストしてください」という案内だけをユーザーに伝える。
