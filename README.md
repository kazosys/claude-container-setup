# claude-container-setup

Claude Projects の各スレッドが使うコンテナに `agy` CLI と `codex` CLI を導入し、環境変数から自動でログイン復元を行うための共通セットアップスクリプト集です。

## 含まれる機能

- **`agy` CLI の導入と自動ログイン復元** ([`agy/install.sh`](agy/install.sh) / [`agy/agy.sh`](agy/agy.sh)):
  公式インストーラで `~/.local/share/agy-cli/agy` を入れ、初回起動時に環境変数 `AGY_OAUTH_TOKEN`（`~/.gemini/antigravity-cli/antigravity-oauth-token` の base64）からログイン情報を復元するラッパーを `~/.local/bin/agy` に配置します。種は本体起動前に `unset` して渡しません。
- **`codex` CLI の導入と自動ログイン引き継ぎ** ([`codex/install.sh`](codex/install.sh) / [`codex/codex.sh`](codex/codex.sh)):
  `@openai/codex`（既定 `0.174.0`、`CODEX_CLI_VERSION` で変更可）を `~/.local/share/codex-cli` に入れ、起動前後で手元（`${CODEX_HOME:-~/.codex}/auth.json`）・共有フォルダ（`${CODEX_AUTH_STORE:-/mnt/project-files/.codex-auth}/auth.json`）・種（`CODEX_AUTH_JSON`）の `last_refresh` を比較して最新のものを同期するラッパーを `~/.local/bin/codex` に配置します。
- **`PATH` と Node.js の設定** ([`setup.sh`](setup.sh)):
  `~/.local/bin` を `~/.profile`（Claude のコマンド実行が読むログインシェル）と `~/.bashrc` の先頭に足します。チェックアウト先に `.nvmrc` がある場合は `/opt/node<メジャー>/bin` を先頭に置き、`corepack enable` を実行します。

## Claude Projects の Environment 設定手順

**Environment はプロジェクトごとに作成し、Setup Script だけ全プロジェクトで共通のものを使います。**

### 1. Setup Script

各プロジェクトの Environment の **Setup Script** に以下を設定します（`v1.0.0` の部分はリリースしたタグに合わせてください。タグを切らない運用の場合は `refs/heads/main` も使えます）。

```bash
set -uo pipefail
unset AGY_OAUTH_TOKEN CODEX_AUTH_JSON GEMINI_API_KEY OPENAI_API_KEY

# 1. 共通ツール(agy / codex + 自動ログインラッパー)の導入
tmp="$(mktemp -d)"
if curl -fsSL https://codeload.github.com/kazosys/claude-container-setup/tar.gz/refs/tags/v1.0.0 \
  | tar -xz -C "$tmp" --strip-components=1; then
  bash "$tmp/setup.sh" || true
else
  echo "共通セットアップの取得に失敗しました(codeload.github.com の接続許可を確認してください)" >&2
fi
rm -rf "$tmp"

# 共通セットアップが決めた PATH(Node メジャー切替・~/.local/bin)をこのシェルにも反映
[ -f "$HOME/.config/claude-container-setup/env.sh" ] && . "$HOME/.config/claude-container-setup/env.sh"

# 2. リポジトリ固有のセットアップがあれば実行
if [ -f scripts/container/setup.sh ]; then
  bash scripts/container/setup.sh || true
fi
```

### 2. Network Access

**Network Access** を **Limited**（パッケージマネージャ許可 ON）にし、以下のホストを追加許可します。

- 共通スクリプト取得: `codeload.github.com`
- `agy` 用: `antigravity.google`、`antigravity-cli-auto-updater-974169037036.us-central1.run.app`、`storage.googleapis.com`
- `codex` 用: `chatgpt.com`、`auth.openai.com`

### 3. Environment Variables（種の作り方）

#### `AGY_OAUTH_TOKEN`（全プロジェクトで同じ値を使い回し可能）

Google OAuth の `refresh_token` はリフレッシュしても入れ替わらないため、同じ値を全プロジェクトの Environment に貼れます。Mac で `agy` にログインしたあと、以下でクリップボードにコピーします。

```sh
base64 < ~/.gemini/antigravity-cli/antigravity-oauth-token | tr -d '\n' | pbcopy
```

#### `CODEX_AUTH_JSON`（必ずプロジェクトごとに別の種を発行する）

ChatGPT ログインの `refresh_token` は使うたびにローテーションし、更新前のトークンは失効します。ラッパーが更新後の `auth.json` を書き戻す `/mnt/project-files/.codex-auth/auth.json` は **同じ Claude Project 内のスレッド間でのみ共有** されるため、同じ `CODEX_AUTH_JSON` を複数プロジェクトで共有すると片方が更新した瞬間に他方が失効します。

**プロジェクトごとに毎回 1 回**、一時 `CODEX_HOME` で独立したセッションを発行して貼ってください。

```sh
export CODEX_HOME="$(mktemp -d)"
printf 'cli_auth_credentials_store = "file"\n' > "$CODEX_HOME/config.toml"
npx -y @openai/codex@0.174.0 login
base64 < "$CODEX_HOME/auth.json" | tr -d '\n' | pbcopy
rm -rf "$CODEX_HOME"; unset CODEX_HOME
```

## リポジトリ固有のセットアップとの連携

リポジトリ側に `scripts/container/setup.sh` があると、共通セットアップの後に続けて実行されます。依存のインストール（`pnpm install --frozen-lockfile`）や Playwright の Chromium 導入など、プロジェクト固有の処理はそちらに置いてください。

## テストとキャッシュの更新

- ローカルでラッパーと `setup.sh` の単体テストを実行する（ネットワーク不要）:
  ```sh
  bash test.sh
  ```
- Claude の環境は約 7 日間コンテナのスナップショットをキャッシュします。このリポジトリを更新したあと新しいスレッドにすぐ反映したい場合は、新しいタグ（例: `v1.0.1`）を切って Setup Script 内の URL を書き換えてください。
