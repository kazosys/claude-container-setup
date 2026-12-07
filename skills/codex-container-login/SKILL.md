---
name: codex-container-login
description: >-
  クラウドのコンテナ(Claude Projects のスレッド)内で Codex CLI に ChatGPT アカウントでログインし、
  プロジェクト共有フォルダ(/mnt/project-files/.codex-auth/auth.json)へ保存して全スレッドへ引き継ぐ。
  ユーザーが「Codex にログインして」「このプロジェクトで Codex を使えるようにして」「Codex に再ログインして」
  と依頼したとき、または codex 実行時に未ログインだったときに使う。
---

# Codex コンテナ内ログインスキル

Claude Projects のスレッド内でデバイスコード認証（`--device-auth`）を使って Codex CLI にログインし、プロジェクト共有フォルダ `/mnt/project-files/.codex-auth/auth.json` に保存して以降のスレッドへ自動引き継ぎさせます。

## 手順

1. **既存ログインの確認**（ユーザーが「再ログイン」を求めている場合はスキップ）
   ```bash
   codex-device-login check
   ```
   終了コードが `0` の場合は既にログイン済み・同期済みのため、出力内容をそのままユーザーに伝えて完了します。

2. **デバイスコード認証をバックグラウンドで起動**
   `codex-device-login run`（再ログイン時は `codex-device-login run --force`）を **必ず Bash ツールの `run_in_background: true`** で起動します（URL とワンタイムコードを表示したあと、ブラウザで承認されるまで待機するため、フォアグラウンド実行するとタイムアウトします）。

3. **URL とワンタイムコードの読み取り・案内**
   起動後 3 秒ほど待ってから、バックグラウンドタスクの出力（`block: false`）を確認します。
   - すでにエラーで終了している場合は、ChatGPT の **Settings → Security** で Codex の **Device code authentication** が有効になっているか確認するようユーザーに案内します。
   - 認証 URL（`https://auth.openai.com/codex/device`）とワンタイムコードが表示されていたら、そのままユーザーに見やすく伝え、「ブラウザでコードを入力して承認したら教えてください」と案内します。

4. **承認後の完了確認**
   ユーザーから承認完了の連絡を受けたら、バックグラウンドタスクの終了状態または `codex-device-login check` を実行して `/mnt/project-files/.codex-auth/auth.json` への保存・同期が完了したことを確かめて報告します。

## 厳守事項（セキュリティ）

- `~/.codex/auth.json` や `/mnt/project-files/.codex-auth/auth.json` の中身は絶対に読み取ったり、チャット・ログに出力したりしない。
