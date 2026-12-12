#!/usr/bin/env bash
# Antigravity CLI(agy)を公式のインストーラで入れ、ログインを書き戻すラッパー(agy/agy.sh)を agy として PATH に置く。
# setup.sh から流す。入っていれば入れ直さず、最後に流すラッパーが agy update で最新版にそろえる(スナップショットから起動したコンテナでも、最初の実行で同じようにそろえる)。
set -euo pipefail
# ログインの種(agy と Codex の)はインストーラに渡さない(agy の種は最初の agy の実行でラッパーが読む)
unset AGY_OAUTH_TOKEN GEMINI_API_KEY OPENAI_API_KEY CODEX_PROJECT_KEY
for _v in $(compgen -v CODEX_AUTH_JSON || true); do
  case "$_v" in
    CODEX_AUTH_JSON | CODEX_AUTH_JSON_*) unset -v "$_v" ;;
  esac
done
unset -v _v

PREFIX="${AGY_CLI_PREFIX:-${HOME}/.local/share/agy-cli}"
BIN_DIR="${AGY_CLI_BIN_DIR:-${HOME}/.local/bin}"
PREFIX="${PREFIX%/}"; PREFIX="${PREFIX:-/}"
BIN_DIR="${BIN_DIR%/}"; BIN_DIR="${BIN_DIR:-/}"
case "$PREFIX" in /*) ;; *) echo "AGY_CLI_PREFIX は絶対パスにしてください" >&2; exit 2 ;; esac
case "$BIN_DIR" in /*) ;; *) echo "AGY_CLI_BIN_DIR は絶対パスにしてください" >&2; exit 2 ;; esac

here="$(cd "$(dirname "$0")" && pwd)"
real="${PREFIX}/agy"
wrapper="${BIN_DIR}/agy"
marker="# agy-login-wrapper:"

mkdir -p "$PREFIX" "$BIN_DIR"
if [ "$BIN_DIR" -ef "$PREFIX" ]; then
  echo "AGY_CLI_BIN_DIR と AGY_CLI_PREFIX を別のフォルダにしてください(ラッパーが本物の agy を上書きします)" >&2
  exit 2
fi

is_exe() { [ -f "$1" ] && [ -x "$1" ]; }
for path in "$real" "$wrapper"; do
  if [ -d "$path" ]; then
    echo "${path} がフォルダになっています。消してから流し直してください。" >&2
    exit 1
  fi
done

# 前の手順で BIN_DIR に本物の agy を直接入れていたら、PREFIX へ移す(入れ直さずに済む)。リンクは移さない
if ! is_exe "$real" && is_exe "$wrapper" && [ ! -L "$wrapper" ] && ! grep -qF "$marker" "$wrapper"; then
  mv -f "$wrapper" "$real"
fi

# 一時ファイルとフォルダは、途中で止めても残さない
setup_home=""
tmp=""
trap '[ -z "$setup_home" ] || rm -rf -- "$setup_home"; [ -z "$tmp" ] || rm -f -- "$tmp"' EXIT
trap 'exit 130' INT TERM HUP

if ! is_exe "$real"; then
  echo "agy を公式のインストーラで入れます" >&2
  # インストーラは最後に、入れたフォルダを PATH の先頭に足す行をシェルの設定(~/.bashrc など)に書く。
  # そのままだと本物の agy がラッパーより先に見つかるので、使い捨ての HOME で流して設定を書き換えさせない
  setup_home="$(mktemp -d)"
  if ! curl -fsSL https://antigravity.google/cli/install.sh | HOME="$setup_home" bash -s -- --dir "$PREFIX" >&2 || ! is_exe "$real"; then
    echo "agy を入れられませんでした。ネットワークの設定で antigravity.google と配布元(インストーラが取りに行くホスト)への接続が許されているか確かめてください。" >&2
    exit 1
  fi
fi

tmp="$(mktemp "${BIN_DIR}/agy.XXXXXX")"
# 本物の agy のパスは、シェルの引用で埋め込む(パスに記号があっても壊れない)
real_line="$(printf 'real=%q' "$real")"
REAL_LINE="$real_line" awk '$0 == "real=\"@@AGY_REAL_BIN@@\"" { print ENVIRON["REAL_LINE"]; next } { print }' \
  "${here}/agy.sh" > "$tmp"
if ! grep -qxF "$real_line" "$tmp"; then
  echo "agy/agy.sh に本物の agy のパスを埋め込めませんでした" >&2
  exit 1
fi
chmod 755 "$tmp"
mv -f "$tmp" "$wrapper"
tmp=""

"$wrapper" --version
case ":${PATH}:" in
  *":${BIN_DIR}:"*) ;;
  *) echo "agy: ${BIN_DIR} が PATH にないので、agy とだけ打っても見つかりません。シェルの設定で PATH に足してください。" >&2 ;;
esac
