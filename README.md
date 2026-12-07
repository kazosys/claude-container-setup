# claude-container-setup

Claude Projects の各スレッドが使うコンテナに `agy` CLI と `codex` CLI を導入し、環境変数から自動でログイン復元を行うための共通セットアップスクリプト集です。
**クラウド環境は `Default` 1 つだけを全プロジェクトで共有** し、プロジェクトごとの設定切り替えだけで運用できます。

## 含まれる機能

- **`agy` CLI の導入と自動ログイン復元** ([`agy/install.sh`](agy/install.sh) / [`agy/agy.sh`](agy/agy.sh)):
  公式インストーラで `~/.local/share/agy-cli/agy` を入れ、初回起動時に環境変数 `AGY_OAUTH_TOKEN`（`~/.gemini/antigravity-cli/antigravity-oauth-token` の base64）からログイン情報を復元するラッパーを `~/.local/bin/agy` に配置します。種は本体起動前に `unset` して渡しません。
- **`codex` CLI の導入とプロジェクト別自動同期** ([`codex/install.sh`](codex/install.sh) / [`codex/codex.sh`](codex/codex.sh) / [`codex/device-login.sh`](codex/device-login.sh)):
  `@openai/codex`（既定 `0.174.0`、`CODEX_CLI_VERSION` で変更可）を `~/.local/share/codex-cli` に入れ、起動前後で手元（`${CODEX_HOME:-~/.codex}/auth.json`）・共有フォルダ（`${CODEX_AUTH_STORE:-/mnt/project-files/.codex-auth}/auth.json`）・プロジェクト別種（`CODEX_AUTH_JSON_<PROJECT_KEY>`）の `last_refresh` を比較して最新のものを同期するラッパー `~/.local/bin/codex` と、クラウド内でデバイスコード認証を行う `~/.local/bin/codex-device-login` を配置します。
- **`PATH`・Node.js・スキル・リポジトリ依存の自動導入** ([`setup.sh`](setup.sh)):
  `~/.local/bin` を `~/.profile`（ログインシェル）と `~/.bashrc` の先頭に足し、手で再実行するための `claude-container-setup` コマンドとコンテナ用スキル [`codex-container-login`](skills/codex-container-login/SKILL.md) を配置します。チェックアウト先に `.nvmrc` がある場合は `/opt/node<メジャー>/bin` と `corepack enable` を有効にし、非ログインシェル（Claude の Bash ツール）でも優先されるよう `~/.local/bin` にも `node` / `npm` / `npx` / `corepack` / `pnpm` 等のシムを配置します。`--with-project` を付けると、リポジトリに `scripts/container/setup.sh` がある場合はそれを実行し、無い場合はロックファイルに応じた依存インストール（`pnpm install --frozen-lockfile` / `npm ci` / `yarn install`）と、Playwright が入っていれば `playwright install chromium` まで自動実行します。

## Claude Projects の `Default` 環境設定手順

**クラウド環境は `Default` 1 つだけに設定** すれば、すべてのプロジェクトからそのまま利用できます。

### 1. Setup Script（`Default` 環境に 1 回だけ設定）

`Default` 環境の **セットアップスクリプト** に以下を設定します（`refs/heads/main` を使うと、リポジトリ更新時の URL 書き換えが不要になります）。

```bash
set -uo pipefail
unset AGY_OAUTH_TOKEN GEMINI_API_KEY OPENAI_API_KEY CODEX_PROJECT_KEY
for _v in $(compgen -v CODEX_AUTH_JSON || true); do case "$_v" in CODEX_AUTH_JSON|CODEX_AUTH_JSON_*) unset -v "$_v" ;; esac; done

tmp="$(mktemp -d)"
if curl -fsSL https://codeload.github.com/kazosys/claude-container-setup/tar.gz/refs/heads/main \
  | tar -xz -C "$tmp" --strip-components=1; then
  bash "$tmp/setup.sh" --with-project || true
else
  echo "共通セットアップの取得に失敗しました(codeload.github.com の接続許可を確認してください)" >&2
fi
rm -rf "$tmp"
# cache: 1
```

### 2. Network Access（`Default` 環境に 1 回だけ設定）

**Network Access** を **Limited**（パッケージマネージャ許可 ON）にし、以下のホストを追加許可します。

- 共通スクリプト取得: `codeload.github.com`
- `agy` 用: `antigravity.google`、`antigravity-cli-auto-updater-974169037036.us-central1.run.app`、`storage.googleapis.com`
- `codex` 用: `chatgpt.com`、`auth.openai.com`
- Playwright を使うプロジェクトがある場合: `cdn.playwright.dev`

### 3. Environment Variables（`Default` 環境に集約）

#### 1 コマンドで発行する（[`issue-seed.sh`](issue-seed.sh) / グローバルスキル [`claude-container-seed`](skills/claude-container-seed/SKILL.md)）

Mac で以下を 1 回実行してグローバルスキルを入れておくと、どのワークスペースからでも AI（Antigravity / Claude Code）に「`EstiRail 用の Codex の種を発行して`」と頼むだけでブラウザログインからクリップボードへのコピーまで行えます。

```sh
bash install-skill.sh
```

端末から直接 1 コマンドで発行する場合は以下を実行します。

```sh
# Codex 用（引数に応じて CODEX_AUTH_JSON_ESTI_RAIL 等をクリップボードへコピー）
bash issue-seed.sh codex esti-rail

# agy 用（全プロジェクト共通の AGY_OAUTH_TOKEN をクリップボードへコピー）
bash issue-seed.sh agy
```

#### `AGY_OAUTH_TOKEN`（全プロジェクト共通で 1 つ）

Google OAuth の `refresh_token` はリフレッシュしても入れ替わらないため、`AGY_OAUTH_TOKEN` 1 つを全プロジェクトで共有できます。Mac で `agy` にログインしたあと、`bash issue-seed.sh agy` でクリップボードにコピーして貼ります。

#### `CODEX_AUTH`（方法 A: クラウド内で直接ログイン / 方法 B: 環境変数に種を設定）

ChatGPT ログインの `refresh_token` は使うたびにローテーションし、更新前のトークンは失効するため、プロジェクトごとに独立したログインを使います。

- **方法 A（一番手軽・環境変数の追加不要）: Claude Projects のスレッド内でログインする**
  1. 事前に ChatGPT の **Settings → Security** で Codex の **Device code authentication** を ON にしておきます。
  2. 新しいプロジェクトのスレッドで **「Codex にログインして」** と頼むと、コンテナに自動配置された [`codex-container-login`](skills/codex-container-login/SKILL.md) スキルが `codex-device-login run` を起動して `https://auth.openai.com/codex/device` とワンタイムコードを表示します。
  3. ブラウザで承認すると `/mnt/project-files/.codex-auth/auth.json` に保存され、同じプロジェクト内の以降のスレッドにも自動で引き継がれます。

- **方法 B: Mac で種（`CODEX_AUTH_JSON_<PROJECT_KEY>`）を発行して `Default` 環境変数に置く**
  `codex` ラッパーはリポジトリ名（大文字スネークケース）から自動で自分の種だけを選びます。`bash issue-seed.sh codex <repo>`（またはローカルの [`claude-container-seed`](skills/claude-container-seed/SKILL.md) スキル）で発行して `Default` 環境変数に追加してください。

| リポジトリ | 環境変数名（方法 B を使う場合） |
|---|---|
| `kazosys/order-rail` | `CODEX_AUTH_JSON_ORDER_RAIL` |
| `kazosys/esti-rail` | `CODEX_AUTH_JSON_ESTI_RAIL` |
| `kazosys/shift-rail` | `CODEX_AUTH_JSON_SHIFT_RAIL` |

> **重要（無印の `CODEX_AUTH_JSON` は残さない）**:
> 既に OrderRail で無印の `CODEX_AUTH_JSON` を設定済みの場合は、**同じ値のまま変数名だけを `CODEX_AUTH_JSON_ORDER_RAIL` に変更** してください（再ログイン不要）。無印の `CODEX_AUTH_JSON` を残すと混線の原因になるため削除してください。

- **GitHub リポジトリを紐づけていないプロジェクトで Codex を使う場合**:
  スレッド内で 1 回 `codex login` を実行するか、そのプロジェクトの共有フォルダ `/mnt/project-files/.codex-auth/project-key` にキー名（例: `KAZO_SYSTEM`）を置いたうえで `Default` 環境に `CODEX_AUTH_JSON_KAZO_SYSTEM` を追加してください。

## テストとキャッシュの更新

- **リポジトリ側に独自ファイルは不要**: 標準の `pnpm-lock.yaml` / `package-lock.json` / `yarn.lock` と Playwright だけであれば、各リポジトリに `scripts/container/setup.sh` を置く必要はありません（特殊な初期化が必要なリポジトリだけ任意で `scripts/container/setup.sh` を置けます）。
- **手動での再実行**: スレッド内から設定や依存を入れ直したいときは `claude-container-setup` を実行します。
- ローカルでラッパーと `setup.sh` の単体テストを実行する（ネットワーク不要）:
  ```sh
  bash test.sh
  ```
- Claude の環境は約 7 日間コンテナのスナップショットをキャッシュします。`git push` した内容を直後の新しいスレッドへ即座に反映したいときは、Setup Script 末尾の `# cache: 1` の数字を書き換えて保存してください。
