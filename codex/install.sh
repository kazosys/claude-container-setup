#!/usr/bin/env bash
# Codex CLI の最新版(CODEX_CLI_VERSION があればその版)を入れ、ログインを引き継ぐラッパー(codex/codex.sh)を codex として PATH に置く。
# setup.sh から流す。入っている版が同じなら入れ直さない。スナップショットから起動したコンテナでは、ラッパーが最初の実行で最新版にそろえる。
set -euo pipefail
# ログインの種(Codex と agy の)は npm に渡さない(Codex の種は最初の codex の実行でラッパーが読む)
unset AGY_OAUTH_TOKEN GEMINI_API_KEY OPENAI_API_KEY CODEX_PROJECT_KEY
for _v in $(compgen -v CODEX_AUTH_JSON || true); do
  case "$_v" in
    CODEX_AUTH_JSON | CODEX_AUTH_JSON_*) unset -v "$_v" ;;
  esac
done
unset -v _v

VERSION="${CODEX_CLI_VERSION:-latest}"
PREFIX="${CODEX_CLI_PREFIX:-${HOME}/.local/share/codex-cli}"
BIN_DIR="${CODEX_CLI_BIN_DIR:-${HOME}/.local/bin}"

# 末尾の / を落とす(/ だけのときは残す)
PREFIX="${PREFIX%/}"; PREFIX="${PREFIX:-/}"
BIN_DIR="${BIN_DIR%/}"; BIN_DIR="${BIN_DIR:-/}"
case "$PREFIX" in /*) ;; *) echo "CODEX_CLI_PREFIX は絶対パスにしてください" >&2; exit 2 ;; esac
case "$BIN_DIR" in /*) ;; *) echo "CODEX_CLI_BIN_DIR は絶対パスにしてください" >&2; exit 2 ;; esac
if [ "$BIN_DIR" = "${PREFIX}/bin" ]; then
  echo "CODEX_CLI_BIN_DIR を CODEX_CLI_PREFIX/bin と別のフォルダにしてください(ラッパーが本物の codex を上書きします)" >&2
  exit 2
fi

here="$(cd "$(dirname "$0")" && pwd)"
real="${PREFIX}/bin/codex"

if ! command -v jq > /dev/null; then
  echo "jq が要ります。apt-get install -y jq などで入れてから流してください。" >&2
  exit 1
fi

if ! command -v npm > /dev/null; then
  echo "npm が見つかりません。Node.js を入れてから流してください。" >&2
  exit 1
fi
if [ "$VERSION" = latest ]; then
  if ! VERSION="$(timeout 30 npm view @openai/codex@latest version 2> /dev/null | tail -n 1)" \
    || [[ ! "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+([-.+][0-9A-Za-z.-]+)?$ ]]; then
    echo "Codex CLI の最新版を確かめられませんでした。npm のレジストリ(registry.npmjs.org)につながるか確かめてください。" >&2
    # 入っていればその版のまま続ける
    VERSION="$("$real" --version 2> /dev/null || true)"
    VERSION="${VERSION#codex-cli }"
    [ -n "$VERSION" ] || exit 1
  fi
fi

if [ "$("$real" --version 2> /dev/null || true)" != "codex-cli ${VERSION}" ]; then
  echo "Codex CLI ${VERSION} を入れます" >&2
  if ! npm install -g --prefix "$PREFIX" --no-fund --no-audit "@openai/codex@${VERSION}" >&2; then
    echo "Codex CLI を入れられませんでした。npm のレジストリ(registry.npmjs.org)につながるか確かめてください。" >&2
    exit 1
  fi
fi

mkdir -p "$BIN_DIR"
# 表記が違っても(.. やリンク)同じフォルダなら止める
if [ "$BIN_DIR" -ef "${PREFIX}/bin" ]; then
  echo "CODEX_CLI_BIN_DIR が CODEX_CLI_PREFIX/bin と同じフォルダです。別のフォルダにしてください" >&2
  exit 2
fi
tmp="$(mktemp "${BIN_DIR}/codex.XXXXXX")"
trap 'rm -f "$tmp"' EXIT
# 本物の codex のパスは、シェルの引用で埋め込む(パスに記号があっても壊れない)
real_line="$(printf 'real=%q' "$real")"
REAL_LINE="$real_line" awk '$0 == "real=\"@@CODEX_REAL_BIN@@\"" { print ENVIRON["REAL_LINE"]; next } { print }' \
  "${here}/codex.sh" > "$tmp"
if ! grep -qxF "$real_line" "$tmp"; then
  echo "codex/codex.sh に本物の codex のパスを埋め込めませんでした" >&2
  exit 1
fi
chmod 755 "$tmp"
mv -f "$tmp" "${BIN_DIR}/codex"
trap - EXIT

tmp_dl="$(mktemp "${BIN_DIR}/codex-device-login.XXXXXX")"
trap 'rm -f "$tmp_dl"' EXIT
wrapper_line="$(printf 'codex_bin=%q' "${BIN_DIR}/codex")"
WRAPPER_LINE="$wrapper_line" awk '$0 == "codex_bin=\"@@CODEX_WRAPPER_BIN@@\"" { print ENVIRON["WRAPPER_LINE"]; next } { print }' \
  "${here}/device-login.sh" > "$tmp_dl"
if ! grep -qxF "$wrapper_line" "$tmp_dl"; then
  echo "codex/device-login.sh にラッパーのパスを埋め込めませんでした" >&2
  exit 1
fi
chmod 755 "$tmp_dl"
mv -f "$tmp_dl" "${BIN_DIR}/codex-device-login"
trap - EXIT

"${BIN_DIR}/codex" --version
