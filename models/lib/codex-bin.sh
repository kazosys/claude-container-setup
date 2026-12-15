# Codex CLI を探して codex_bin に置く。codex.sh と implement.sh が source する。
# PATH の先に本物の codex があっても、ログインを引き継ぐ共通セットアップのラッパーを先に使う。
# Codex の種(CODEX_AUTH_JSON_*)は、プロジェクトごとに選んで本物の codex には渡さない共通セットアップのラッパーにだけ渡す。
# ほかの codex(本物を直接入れたもの・古いラッパー)には、どのプロジェクトの種も渡さない。
# agy のログインの種・Gemini の API キーと、Search Console の OAuth(seo:gsc だけが使う)・Bing Webmaster の API キー(seo:bing だけが使う)は、
# どの codex にも渡さない。

unset AGY_OAUTH_TOKEN GEMINI_API_KEY BING_WEBMASTER_API_KEY
for _v in $(compgen -v GSC_OAUTH_ || true); do unset -v "$_v"; done
unset -v _v

codex_marker='# codex-multi-project-wrapper'
codex_bin="${CODEX_CLI_BIN_DIR:-${HOME}/.local/bin}/codex"
if ! { [ -f "$codex_bin" ] && [ -x "$codex_bin" ] && grep -qF "$codex_marker" "$codex_bin" 2> /dev/null; }; then
  codex_bin="$(type -P codex || true)"
fi
if [ -z "$codex_bin" ]; then
  echo "codex がありません。claude-container-setup で共通セットアップを流して入れてから、流し直してください。" >&2
  exit 1
fi
if ! grep -qF "$codex_marker" "$codex_bin" 2> /dev/null; then
  seeds="$(compgen -v CODEX_AUTH_JSON || true)"
  for _v in $seeds; do unset -v "$_v"; done
  unset -v _v
  if [ -n "$seeds" ]; then
    echo "${codex_bin} は共通セットアップのラッパーではないので、CODEX_AUTH_JSON_* の種からログインを戻しません。claude-container-setup を流すと置き直せます。" >&2
  fi
  unset -v seeds
fi

# codex exec --json が失敗したとき、原因の当たりを標準エラーに出し、終了コードを返す。実行の記録(指示やモデルの出力が入る)は見せず、
# codex 自身のエラーの知らせ(イベントの error と turn.failed)だけを見る。利用枠を使い切ったときは 3(run.sh が控えのモデルに回す)
codex_failure() {
  local events="$1" model="$2" status="$3" errors final
  errors="$(jq -r 'select(.type == "error") .message // empty, select(.type == "turn.failed") .error.message // empty' "$events" 2> /dev/null \
    | sort -u || true)"
  # 原因は最後の turn.failed で決める(途中の error は再試行で消えることがある)。無ければ最後の error
  final="$(jq -r 'select(.type == "turn.failed") .error.message // empty' "$events" 2> /dev/null | tail -n 1 || true)"
  [ -n "$final" ] || final="$(jq -r 'select(.type == "error") .message // empty' "$events" 2> /dev/null | tail -n 1 || true)"
  echo "codex(${model})が失敗しました(終了コード ${status})。" >&2
  if [ -n "$errors" ]; then printf '%s\n' "$errors" >&2; fi
  if [ "$status" = 124 ]; then
    echo "時間内に終わりませんでした(MODEL_TIMEOUT)。読ませる範囲を絞って 1 回だけ流し直してください。" >&2
    return 1
  fi
  if grep -qF 'not supported when using Codex with a ChatGPT account' <<< "$final"; then
    echo "この Codex CLI($("$codex_bin" --version 2> /dev/null || echo 版不明))は ${model} を知らないか、ChatGPT のプランで使えません。gpt-6.3-astra には Codex CLI 0.177 以降が要ります。新しいコンテナで流し直してください(共通セットアップのラッパーが最初の実行で最新版にそろえます)。" >&2
    return 1
  fi
  if grep -Eqi 'usage limit|rate limit|\b429\b' <<< "$final"; then
    echo "Codex の利用枠を使い切りました。" >&2
    return 3
  fi
  echo "上限やログインを確かめるときは、codex exec に短い問いを渡して流してください。" >&2
  return 1
}
