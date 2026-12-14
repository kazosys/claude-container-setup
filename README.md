# claude-container-setup

Claude Projects の各スレッドが使うコンテナに `agy` CLI と `codex` CLI を導入し、環境変数から自動でログイン復元を行うための共通セットアップスクリプト集です。
**クラウド環境は `Default` 1 つだけを全プロジェクトで共有** し、プロジェクトごとの設定切り替えだけで運用できます。

## 含まれる機能

- **`agy` CLI の導入と自動ログイン復元** ([`agy/install.sh`](agy/install.sh) / [`agy/agy.sh`](agy/agy.sh)):
  公式インストーラで `~/.local/share/agy-cli/agy` を入れ、初回起動時に環境変数 `AGY_OAUTH_TOKEN`（`~/.gemini/antigravity-cli/antigravity-oauth-token` の base64）からログイン情報を復元するラッパーを `~/.local/bin/agy` に配置します。種は本体起動前に `unset` して渡しません。ラッパーはコンテナ起動後の最初の実行で `agy update` を流して最新版にそろえます（[最新版へのそろえ込み](#最新版へのそろえ込み)）。
- **`codex` CLI の導入とプロジェクト別自動同期** ([`codex/install.sh`](codex/install.sh) / [`codex/codex.sh`](codex/codex.sh) / [`codex/device-login.sh`](codex/device-login.sh)):
  `@openai/codex` の最新版（`CODEX_CLI_VERSION` を置くとその版に固定）を `~/.local/share/codex-cli` に入れ、起動前後で手元（`${CODEX_HOME:-~/.codex}/auth.json`）・共有フォルダ（`${CODEX_AUTH_STORE:-/mnt/project-files/.codex-auth}/auth.json`）・プロジェクト別種（`CODEX_AUTH_JSON_<PROJECT_KEY>`）の `last_refresh` を比較して最新のものを同期するラッパー `~/.local/bin/codex` と、クラウド内でデバイスコード認証を行う `~/.local/bin/codex-device-login` を配置します。ラッパーはコンテナ起動後の最初の実行で npm の最新版と照らし、古ければ入れ替えてから動きます（[最新版へのそろえ込み](#最新版へのそろえ込み)）。
- **ほかのモデルに役割を頼むコマンド `model-role`** ([`models/`](models)):
  調査・設計・俯瞰レビュー・高難度の実装を、どのプロジェクトのコンテナでも同じコマンドで頼めます。スクリプトはこのリポジトリに 1 つだけ置き、`~/.local/bin/model-role` から呼びます。使い方は [ほかのモデルに頼む](#ほかのモデルに頼むmodel-role) にあります。
- **全プロジェクト共通の役割の表** ([`models/roles.json`](models/roles.json) / [`models/check.sh`](models/check.sh)):
  `model-role` が、役割ごとの担当と控えをこの 1 つの表から実行のたびに読みます。直し方は [役割の表を直す](#役割の表を直す) にあります。
- **`PATH`・Node.js・スキル/ルール・リポジトリ依存の自動導入** ([`setup.sh`](setup.sh)):
  `~/.local/bin` を `~/.profile`（ログインシェル）と `~/.bashrc` の先頭に足し、手で再実行するための `claude-container-setup` コマンド、コンテナ用スキル [`codex-container-login`](skills/codex-container-login/SKILL.md)、全プロジェクト共通の pstack モデル割り当てルール [`pstack-models.md`](rules/pstack-models.md)（`~/.claude/rules/pstack-models.md` に配置。リポジトリ側に `.claude/rules/pstack-models.md` がある場合はそちらが優先）を配置します。チェックアウト先に `.nvmrc` がある場合は `/opt/node<メジャー>/bin` と `corepack enable` を有効にし、非ログインシェル（Claude の Bash ツール）でも優先されるよう `~/.local/bin` にも `node` / `npm` / `npx` / `corepack` / `pnpm` 等のシムを配置します。`--with-project` を付けると、リポジトリに `scripts/container/setup.sh` がある場合はそれを実行し、無い場合はロックファイルに応じた依存インストール（`pnpm install --frozen-lockfile` / `npm ci` / `yarn install`）と、Playwright が入っていれば `playwright install chromium` まで自動実行します。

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

- 共通スクリプト取得(セットアップと、`model-role` の最新版へのそろえ込み): `codeload.github.com`
- 役割の表の取得: `raw.githubusercontent.com`
- `agy` 用: `antigravity.google`、`antigravity-cli-auto-updater-974169037036.us-central1.run.app`、`storage.googleapis.com`
- `codex` 用: `chatgpt.com`、`auth.openai.com`
- Playwright を使うプロジェクトがある場合: `cdn.playwright.dev`

### 3. Environment Variables と Codex の初回ログイン

#### `AGY_OAUTH_TOKEN`（全プロジェクト共通で 1 つ）

Google OAuth の `refresh_token` はリフレッシュしても入れ替わらないため、`AGY_OAUTH_TOKEN` 1 つを全プロジェクトで共有できます。Mac で `agy` にログインしたあと、以下でクリップボードにコピーして `Default` 環境の環境変数に貼ります。

```sh
base64 < ~/.gemini/antigravity-cli/antigravity-oauth-token | tr -d '\n' | pbcopy
```

#### Codex CLI のログイン（プロジェクトごとにスレッド内で 1 回だけ）

ChatGPT ログインの `refresh_token` は使うたびにローテーションし、更新前のトークンは失効するため、プロジェクトごとに独立したログインを使います。環境変数の追加は不要です。

1. 事前にブラウザ版の ChatGPT でデバイスコード認証（Device code authentication）を有効にしておきます。
2. 新しいプロジェクトのスレッドを 1 つ開いて **「Codex にログインして」** と送ると、コンテナに自動配置された [`codex-container-login`](skills/codex-container-login/SKILL.md) スキルが `codex-device-login run` を起動し、`https://auth.openai.com/codex/device` とワンタイムコードを表示します。
3. ブラウザで承認すると `/mnt/project-files/.codex-auth/auth.json` に保存され、同じプロジェクト内の以降のスレッドにも自動で引き継がれます。

> 任意で `CODEX_AUTH_JSON_<PROJECT_KEY>`（例: `CODEX_AUTH_JSON_ORDER_RAIL`）からの初期復元にも対応しています。無印の `CODEX_AUTH_JSON` を残すと他プロジェクトと混線するため置かないでください。

- **GitHub リポジトリを紐づけていないプロジェクトで Codex を使う場合**:
  同じくスレッド内で **「Codex にログインして」** を 1 回実行するだけで `/mnt/project-files/.codex-auth/auth.json` に保存・引き継ぎされます（`CODEX_AUTH_JSON_<KEY>` を使う場合のみ `/mnt/project-files/.codex-auth/project-key` にキー名を置きます）。

## ほかのモデルに頼む(model-role)

セットアップが `~/.local/bin/model-role` を置きます。リポジトリの中で流すと、そのリポジトリをほかのモデルに読ませ、結果の Markdown を標準出力に書きます。どの役割をどのモデルが受け持つかは [役割の表](#役割の表を直す) で決まります。

```sh
model-role research <調べてほしいことのファイル>   # リポジトリの事実を調べさせる
model-role plan <依頼と仕様のファイル>           # 仕様から設計を書かせる
model-role review [設計のファイル]                # 既定のブランチから分かれた所からの差分を俯瞰させる
model-role impl <指示のファイル>                  # 高難度の実装を任せる
```

- ファイルの代わりに `-` を渡すと標準入力から読みます。`research`・`plan`・`review` は読み取りだけで、`impl` だけが作業ツリーを書き換えます（担当が Claude の subagent のときは、引き継ぎだけを出します）。
- 担当が利用枠を使い切ったら、同じ材料で次の控えに頼みます。全員が使い切ったら終了コード 3 で止まります。
- `review` の比べる起点は、`REVIEW_BASE` があればそれ、無ければ `origin/HEAD` が指す既定のブランチ（それも無ければ `origin/main`）です。
- **新しいプロジェクトで使う**: プロジェクト側に置くものはありません。共通のプロンプト（[`models/prompts/`](models/prompts)）で、そのまま 4 つの役割を頼めます。`package.json` などから呼ぶときは `"plan": "model-role plan"` のように書きます。
- **プロンプトをプロジェクトに合わせる**: リポジトリに `scripts/models/prompt-<名前>.md` を置くと、その名前だけ共通のプロンプトの代わりに使います。名前は役割（`research`・`plan`・`review`・`impl`）と、読み取りだけの役割に続ける `common`、`review` に続けるレビューの形の `output-review` です。読み取りだけの役割では、材料のファイルの場所が `{{INPUT}}` と書いた所に入ります。`impl` は決まりのファイル（`impl`）だけを使い、`common` は続けず、`{{INPUT}}` も置き換えません。プロンプトはリポジトリの中の通常のファイルにします（リンクは、リポジトリの外の中身をモデルに送りうるので受け付けません）。
- **役割を足す**: 役割の表にその役割を足し、プロジェクトに `scripts/models/prompt-<役割>.md` を置くと、`model-role <役割> <材料のファイル>` で頼めます（OrderRail の `seo`）。材料はそのまま渡します。
- **スクリプトを直す**: [`models/`](models) を PR で直します。`model-role` は、コンテナを起動して最初の実行で main の `models/` を取り直すので（[最新版へのそろえ込み](#最新版へのそろえ込み)）、マージの後に起動したコンテナから効きます。テストは `bash models/test.sh` です。

## 役割の表を直す

[`models/roles.json`](models/roles.json) は、ほかのモデルに頼む役割ごとに、先頭を担当、2 つ目からを控えとして `cli`（`codex`・`agy`・`claude`）・`model`・`effort`（Codex の reasoning effort か、Claude の subagent の effort。省略可）を並べた表です。担当が利用枠を使い切ると、スクリプトは次の控えに同じ材料で頼みます。作業ツリーを書き換える `impl` だけは担当を 1 つにし、控えには回しません。

- **直し方**: このファイルだけは **PR を作らずに main へ直接 commit してよい** ことにしています。GitHub の画面でファイルを開いて鉛筆のボタンから直すか、Claude のスレッドで「plan の担当を〇〇に替えて、main に直接」と頼みます。ほかのファイルは今までどおり PR で直します。
- **効くまで**: `model-role` は実行のたびに `https://raw.githubusercontent.com/kazosys/claude-container-setup/main/models/roles.json` を取り直すので、PR のマージもコンテナの作り直しも要りません。raw.githubusercontent.com の配信のキャッシュがあるため、commit から数分かかることがあります。
- **Claude に任せる**: `cli` を `claude` にした担当は、CLI を起動しません（コンテナの中の `claude` CLI はログインしていません）。スクリプトは引き継ぎだけを出し、作業を進めているエージェントが Agent ツールの subagent を、表の `model`（Agent ツールが選べる別名の `fable`・`opus`・`sonnet`・`haiku`）と `effort`（`low`・`medium`・`high`・`xhigh`・`max`）で起動します。置けるのは作業ツリーを書き換える `impl` の先頭だけです。表に新しい種類の担当を足すときは、先に [`models/`](models) のスクリプトを対応させます（知らない `cli` のある表は、崩れているとみなして使いません）。
- **検査**: push のたびに GitHub Actions（[`check-roles.yml`](.github/workflows/check-roles.yml)）が [`models/check.sh`](models/check.sh) で形と方針（`impl` は `codex` か `claude` の担当を 1 つだけ、`claude` を置けるのは `impl` の先頭だけ、控えは直前と別の CLI）を確かめ、崩れていればジョブが失敗して通知が届きます。`model-role` も実行のたびに同じ `check.sh` を通し、通らない表は使いません。直す前に手元で確かめるときは `bash models/check.sh` を流します。
- **取れないとき・崩れているとき**: `model-role` は表を使わず、前回取れた写し（`~/.cache/model-roles/roles.json`）で動き、その旨を標準エラーに出します。コンテナではセットアップ時にこの写しを置くので、初回から取れなくても動きます。
- **手元で試す**: commit する前に新しい表で動かしたいときは、`MODEL_ROLES_FILE=<表のファイル>` を付けて `model-role` を流します。

## 最新版へのそろえ込み

Claude の環境はセットアップ後のコンテナのスナップショットを約 7 日間使い回すため、セットアップ時に入れた版のままだと新しいスレッドでも古い CLI が動きます。そこで `codex` と `agy` のラッパーと `model-role` は、コンテナを起動して最初の実行で次を行います。

- `codex`: `npm view @openai/codex@latest version` で最新版を確かめ、入っている版と違えば `npm install -g` で入れ替えてから本体を流します（数秒かかります）。環境変数 `CODEX_CLI_VERSION` があれば、最新版ではなくその版にそろえます。
- `agy`: `agy update` を流してから本体を流します。更新の出力は標準エラーに出すので、`agy -p` の出力を読むスクリプトには混ざりません。
- `model-role`: このリポジトリの main の tar.gz を `codeload.github.com` から取り、`models/` のスクリプトとプロンプトがそろっていて構文が通ることを確かめます。入っている版と違えば `~/.local/state/claude-container-setup/models/` に版ごとのフォルダで置き、`current` のリンクを切り替えてから動きます（セットアップが控えた `~/.local/share/claude-container-setup/models/` は書き換えません。動いている最中の `model-role` は、始めに選んだ版を最後まで使います）。

確かめた印はコンテナの起動 ID（`/proc/sys/kernel/random/boot_id`）と一緒に `~/.local/state/claude-container-setup/` に残し、同じコンテナでは 24 時間に 1 回しか確かめません。確かめられない・入れられないときは案内を標準エラーに出し、入っている版のまま動きます。止めたいときは `CODEX_CLI_AUTO_UPDATE=0` / `AGY_CLI_AUTO_UPDATE=0` / `MODEL_SCRIPTS_AUTO_UPDATE=0` を置きます。

## テストとキャッシュの更新

- **リポジトリ側に独自ファイルは不要**: 標準の `pnpm-lock.yaml` / `package-lock.json` / `yarn.lock` と Playwright だけであれば、各リポジトリに `scripts/container/setup.sh` を置く必要はありません（特殊な初期化が必要なリポジトリだけ任意で `scripts/container/setup.sh` を置けます）。
- **手動での再実行**: スレッド内から設定や依存を入れ直したいときは `claude-container-setup` を実行します。
- ローカルでラッパーと `setup.sh` の単体テストを実行する（ネットワーク不要）:
  ```sh
  bash test.sh
  ```
- Claude の環境は約 7 日間コンテナのスナップショットをキャッシュします。`git push` した内容を直後の新しいスレッドへ即座に反映したいときは、Setup Script 末尾の `# cache: 1` の数字を書き換えて保存してください。
