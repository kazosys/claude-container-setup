#!/usr/bin/env bash
# Antigravity CLI(agy)の Gemini に、読み取りだけを許してリポジトリを読ませる。run.sh が共通の役割の表に従って呼ぶ。
#
#   bash agy.sh <モデル> <プロンプトのファイル> <回答を書くファイル>
#
# 終了コードは、0 が回答を書けたとき、3 が利用枠を使い切ったとき(run.sh が控えのモデルに回す)、それ以外は失敗。
# agy は共通セットアップ(setup.sh)が ~/.local/bin に置いたラッパーを使う。無ければ、コンテナに控えてある
# agy/install.sh で入れる。認証は Google アカウント(先に agy にログインしておく)。
{ set +x; } 2> /dev/null
set -euo pipefail

[ $# -eq 3 ] || { echo "使い方: bash agy.sh <モデル> <プロンプトのファイル> <回答を書くファイル>" >&2; exit 2; }
MODEL="$1"
prompt="$(cat -- "$2")"
out="$3"
MODEL_TIMEOUT="${MODEL_TIMEOUT:-30m}"
here="$(cd "$(dirname "$0")" && pwd)"
repo="$(git rev-parse --show-toplevel)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

if ! command -v jq > /dev/null; then
  echo "jq が要ります。apt-get install -y jq などで入れてから流してください。" >&2
  exit 1
fi

# Codex CLI のログインの種(無印の CODEX_AUTH_JSON とプロジェクト別の CODEX_AUTH_JSON_*)は、agy にもインストーラにも渡さない
for _v in $(compgen -v CODEX_AUTH_JSON || true); do unset -v "$_v"; done
unset -v _v
# Search Console の OAuth(seo:gsc だけが使う)と Bing Webmaster の API キー(seo:bing だけが使う)も、agy にもインストーラにも渡さない
for _v in $(compgen -v GSC_OAUTH_ || true); do unset -v "$_v"; done
unset -v _v BING_WEBMASTER_API_KEY

# agy を用意する。共通セットアップ(kazosys/claude-container-setup)がログインを書き戻すラッパーを ~/.local/bin/agy に置く。
# 無ければ、コンテナに控えてある共通セットアップの agy/install.sh で、公式のインストーラ(最新版を入れ、配布物の SHA-512 を照合する。
# 版の固定はできない)とラッパーを入れる。インストーラには agy のログインの種と API キーを渡さない
bin_dir="${AGY_CLI_BIN_DIR:-${HOME}/.local/bin}"
bin_dir="${bin_dir%/}"
bin_dir="${bin_dir:-/}"
agy_installer="${HOME}/.local/share/claude-container-setup/agy/install.sh"
# PATH の先に本物の agy があっても、ログインを書き戻せる共通セットアップのラッパーを先に使う
is_wrapper() { [ -f "$1" ] && [ -x "$1" ] && grep -qF '# agy-login-wrapper:' "$1" 2> /dev/null; }
agy_bin=""
if is_wrapper "${bin_dir}/agy"; then
  agy_bin="${bin_dir}/agy"
else
  agy_bin="$(command -v agy || true)"
  if [ -z "$agy_bin" ] && [ -f "${bin_dir}/agy" ] && [ -x "${bin_dir}/agy" ]; then
    agy_bin="${bin_dir}/agy"
  fi
fi
if [ -z "$agy_bin" ]; then
  if [ ! -f "$agy_installer" ]; then
    echo "agy がありません。共通セットアップ(claude-container-setup)を流して agy を入れてから流し直してください。" >&2
    exit 1
  fi
  echo "agy が無いので入れます" >&2
  env -u AGY_OAUTH_TOKEN -u GEMINI_API_KEY bash "$agy_installer" >&2 || exit 1
  agy_bin="${bin_dir}/agy"
fi

# Google アカウントのログインは、環境変数 AGY_OAUTH_TOKEN(ログイン済みの agy の
# ~/.gemini/antigravity-cli/antigravity-oauth-token を base64 にしたもの)があれば、まだログインしていない・壊れているときに
# agy のラッパーに書き戻させる(AGY_LOGIN_RESTORE_ONLY=1 なら書き戻すだけで本物の agy は起動しない)。値はログに出さない。
# 環境変数は、この後のどのプロセスにも渡さない。
if [ -n "${AGY_OAUTH_TOKEN:-}" ]; then
  # ラッパーでない agy(本物を直接入れたもの)には種を渡さない
  if is_wrapper "$agy_bin"; then
    AGY_LOGIN_RESTORE_ONLY=1 "$agy_bin" < /dev/null
  else
    echo "${agy_bin} は共通セットアップのラッパーではないので、AGY_OAUTH_TOKEN からログインを戻しません。claude-container-setup を流すと置き直せます。" >&2
  fi
fi
unset AGY_OAUTH_TOKEN

# agy の設定は --settings でこの実行だけに渡し、保存されている設定は書き換えない。
# agentMode を既定("")、toolPermission を request-review にすると、headless では確認の要るツール
# (書き込み・コマンド・Web・MCP)が自動で拒否される。さらに deny で明示的に禁じ、ファイルの読み取りだけを残す。秘密のファイルは読み取りも禁じる。
. "${here}/lib/secrets.sh"
secret_rules="$(secret_paths "$repo" | jq -Rc '[inputs] | map("read_file(\(.))")' -n)"
settings="$(jq -cn --argjson secrets "$secret_rules" '{
  agentMode: "",
  toolPermission: "request-review",
  enableTerminalSandbox: true,
  permissions: {
    deny: (["command(*)", "write_file(*)", "read_url(*)", "execute_url(*)", "mcp(*)"] + $secrets)
  }
}')"

cd "$repo"
# 認証は Google アカウントだけなので、API キーが環境にあっても agy には渡さない
unset GEMINI_API_KEY OPENAI_API_KEY
# 標準入力は閉じておく(開いたままだと入力を待って止まることがある)
if ! "$agy_bin" --model "$MODEL" \
  --settings "$settings" \
  --output-format json \
  --print-timeout "$MODEL_TIMEOUT" \
  --disable-slash-commands \
  --prompt "$prompt" \
  < /dev/null > "$work/out.json" 2> "$work/err.txt"; then
  # agy の診断は標準エラーに出る。利用枠の判定のため一度ファイルに受けてから見せる
  cat "$work/err.txt" >&2
  # 利用枠を使い切ったとき(429)は、流し直しても数時間は戻らない。ログインやモデル名の案内は出さずに止める
  quota_re='RESOURCE_EXHAUSTED|\b429\b|quota|spending cap'
  if grep -Eqi "$quota_re" "$work/err.txt" \
    || jq -e --arg re "$quota_re" '(.error // "") | test($re; "i")' "$work/out.json" > /dev/null 2>&1; then
    reset="$(grep -Eo 'Resets in [0-9hms]+' "$work/err.txt" | head -n 1 || true)"
    echo "agy の利用枠を使い切りました(429)。${reset:+枠が戻るまで: ${reset#Resets in }。}" >&2
    exit 3
  fi
  echo "agy が失敗しました。ログインしていないときは、端末で agy を起動して Google アカウントでログインするか、AGY_OAUTH_TOKEN を環境に入れてから流し直してください。" >&2
  echo "モデル名が合わないときは、次の一覧の ID を共通の役割の表(claude-container-setup の models/roles.json)に書いてください。" >&2
  "$agy_bin" --settings "$settings" models < /dev/null >&2 || true
  exit 1
fi

status="$(jq -r '.status // empty' "$work/out.json")"
# 空の回答は書かない(jq -r は空の文字列でも改行を書くので、下の「空でないか」の確かめをすり抜ける)
jq -r '.response // empty | select(length > 0)' "$work/out.json" > "$out"
if [ "$status" != "SUCCESS" ] || [ ! -s "$out" ]; then
  echo "agy の回答が終わりませんでした(status: ${status:-不明})" >&2
  exit 1
fi
