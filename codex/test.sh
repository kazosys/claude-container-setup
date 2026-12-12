#!/usr/bin/env bash
# codex/codex.sh(ログインを引き継ぐラッパー)のテスト。偽の auth.json と偽の codex で、手元・共有フォルダ・
# 環境変数 CODEX_AUTH_JSON / CODEX_AUTH_JSON_<PROJECT_KEY> の突き合わせを確かめる。本物の codex もネットワークも使わない。
#
#   bash codex/test.sh
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
work="$(mktemp -d)"
trap 'rm -rf -- "$work"' EXIT

# テストの外の値を使わない。最新版へのそろえ込みは、最後のケースでだけ偽の npm で確かめる
unset AGY_OAUTH_TOKEN CODEX_PROJECT_KEY CODEX_CLI_VERSION
export CODEX_CLI_AUTO_UPDATE=0
for _v in $(compgen -v CODEX_AUTH_JSON || true); do
  case "$_v" in
    CODEX_AUTH_JSON | CODEX_AUTH_JSON_*) unset -v "$_v" ;;
  esac
done
unset -v _v

# 偽の codex: 環境に CODEX_AUTH_JSON*・AGY_OAUTH_TOKEN・CODEX_PROJECT_KEY・内部変数が見えたら記録し、LC_ALL を記録し、FAKE_REFRESH があれば token を更新し、FAKE_LOGOUT があれば手元を消す
cat > "$work/fake-codex" << 'EOF'
#!/usr/bin/env bash
for _v in $(compgen -v CODEX_AUTH_JSON || true); do
  case "$_v" in
    CODEX_AUTH_JSON | CODEX_AUTH_JSON_*)
      if [ -n "${!_v:-}" ]; then echo leaked > "$FAKE_LEAK"; fi
      ;;
  esac
done
if [ -n "${AGY_OAUTH_TOKEN:-}${CODEX_PROJECT_KEY:-}${seed_val:-}${seed_var:-}${project_key:-}" ]; then echo leaked > "$FAKE_LEAK"; fi
echo "${LC_ALL-unset}" > "$FAKE_LEAK.lc_all"
echo "$*" >> "$FAKE_LEAK.calls"
if [ "${1:-}" = "--version" ] && [ -n "${FAKE_VERSION_FILE:-}" ]; then
  echo "codex-cli $(cat "$FAKE_VERSION_FILE")"
  exit 0
fi
if [ "${1:-}" = "login" ] && [ "${2:-}" = "--device-auth" ]; then
  echo "ran" >> "$FAKE_LEAK.device_runs"
  echo "Visit https://auth.openai.com/codex/device and enter code ABCD-1234"
  if [ -z "${FAKE_DEVICE_FAIL:-}" ]; then
    mkdir -p "$CODEX_HOME"
    (
      umask 077
      jq -n --arg t "${FAKE_DEVICE_TIME:-2026-12-08T00:00:00Z}" --arg rt "${FAKE_DEVICE_RT:-rt-device-1}" \
        '{auth_mode: "chatgpt", OPENAI_API_KEY: null, tokens: {id_token: "i", access_token: "a", refresh_token: $rt, account_id: "acc"}, last_refresh: $t}' > "$CODEX_HOME/auth.json"
    )
    exit 0
  fi
  exit 1
fi
if [ "${1:-}" = "login" ] && [ "${2:-}" = "status" ]; then
  [ -s "$CODEX_HOME/auth.json" ] && exit 0
  exit 1
fi
if [ -n "${FAKE_REFRESH:-}" ]; then
  jq --arg t "$FAKE_REFRESH" '.last_refresh = $t | .tokens.refresh_token = "rt-refreshed"' "$CODEX_HOME/auth.json" > "$CODEX_HOME/auth.tmp"
  mv "$CODEX_HOME/auth.tmp" "$CODEX_HOME/auth.json"
fi
if [ -n "${FAKE_LOGOUT:-}" ]; then rm -f "$CODEX_HOME/auth.json"; fi
exit 3
EOF
chmod 755 "$work/fake-codex"
REAL_LINE="$(printf 'real=%q' "$work/fake-codex")" \
  awk '$0 == "real=\"@@CODEX_REAL_BIN@@\"" { print ENVIRON["REAL_LINE"]; next } { print }' "$here/codex.sh" > "$work/codex"
chmod 755 "$work/codex"
WRAPPER_LINE="$(printf 'codex_bin=%q' "$work/codex")" \
  awk '$0 == "codex_bin=\"@@CODEX_WRAPPER_BIN@@\"" { print ENVIRON["WRAPPER_LINE"]; next } { print }' "$here/device-login.sh" > "$work/codex-device-login"
chmod 755 "$work/codex-device-login"

export CODEX_HOME="$work/home" CODEX_AUTH_STORE="$work/project/.codex-auth" CLAUDE_SETUP_CONFIG_DIR="$work/config" FAKE_LEAK="$work/leak"
local_auth="$CODEX_HOME/auth.json"
store_auth="$CODEX_AUTH_STORE/auth.json"

failures=0
check() {
  if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: 期待 [$3] / 実際 [$2]"; failures=$((failures + 1)); fi
}
auth() { jq -n --arg t "$1" --arg rt "$2" '{auth_mode: "chatgpt", OPENAI_API_KEY: null, tokens: {id_token: "i", access_token: "a", refresh_token: $rt, account_id: "acc"}, last_refresh: $t}'; }
seed() { auth "$1" "$2" | base64 | tr -d '\n'; }
rt() { jq -r '.tokens.refresh_token' "$1" 2> /dev/null || echo none; }
mode() { stat -c %a "$1" 2> /dev/null || stat -f %Lp "$1"; }
leftovers() { find "$CODEX_HOME" "$work/project" -name '*.??????' 2> /dev/null | wc -l | tr -d '[:space:]'; }
case_no=0
# 前のケースが一時ファイルを残していないかを確かめてから、手元・共有フォルダ・設定を空にする
fresh() {
  if [ "$case_no" -gt 0 ]; then check "ケース ${case_no} で一時ファイルを残さない" "$(leftovers)" 0; fi
  case_no=$((case_no + 1))
  rm -rf -- "$CODEX_HOME" "$work/project" "$CLAUDE_SETUP_CONFIG_DIR" "$work/cwd" "$FAKE_LEAK" "$FAKE_LEAK.lc_all" "$FAKE_LEAK.device_runs"
  mkdir -p "$work/project" "$work/cwd"
  cd "$work/cwd"
}
run() { "$work/codex" exec test > /dev/null 2> "$work/stderr" || true; }

fresh
LC_ALL=C.UTF-8 AGY_OAUTH_TOKEN=agy-secret CODEX_AUTH_JSON="$(seed 2026-12-01T00:00:00.123456Z rt-seed)" run
check "種だけのとき手元に置く" "$(rt "$local_auth")" rt-seed
check "種だけのとき共有フォルダに置く" "$(rt "$store_auth")" rt-seed
check "手元の auth.json は 600" "$(mode "$local_auth")" 600
check "共有フォルダの auth.json は 600" "$(mode "$store_auth")" 600
check "config.toml でファイルに置かせる" "$(head -1 "$CODEX_HOME/config.toml")" 'cli_auth_credentials_store = "file"'
check "本物の codex に CODEX_AUTH_JSON と AGY_OAUTH_TOKEN を渡さない" "$([ -e "$FAKE_LEAK" ] && echo leaked || echo clean)" clean
check "本物の codex の LC_ALL を変えない" "$(cat "$FAKE_LEAK.lc_all")" C.UTF-8
check "codex の終了コードを返す" "$(CODEX_AUTH_JSON='' "$work/codex" > /dev/null 2>&1; echo $?)" 3

FAKE_REFRESH=2026-12-09T00:00:00.5Z CODEX_AUTH_JSON="$(seed 2026-12-01T00:00:00.123456Z rt-seed)" run
check "実行中の更新を共有フォルダに書き戻す" "$(rt "$store_auth")" rt-refreshed

rm -f "$local_auth"
CODEX_AUTH_JSON="$(seed 2026-12-01T00:00:00.123456Z rt-seed)" run
check "新しいコンテナでは古い種より共有フォルダを使う" "$(rt "$local_auth")" rt-refreshed

CODEX_AUTH_JSON="$(seed 2026-12-20T00:00:00Z rt-relogin)" run
check "ログインし直した種は共有フォルダより優先する" "$(rt "$store_auth")" rt-relogin

CODEX_AUTH_JSON='not base64!!' run
check "壊れた種は無視して手元を残す" "$(rt "$local_auth")" rt-relogin
check "壊れた種はエラーを出す" "$(grep -c CODEX_AUTH_JSON "$work/stderr")" 1

fresh
mkdir -p "$CODEX_HOME"; auth 2026-12-05T10:00:00Z rt-local > "$local_auth"
mkdir -p "$CODEX_AUTH_STORE"; auth 2026-12-05T10:00:00.5Z rt-store > "$store_auth"
CODEX_AUTH_JSON='' run
check "小数秒の桁が違っても新しいほうを選ぶ" "$(rt "$local_auth")" rt-store

fresh
mkdir -p "$CODEX_AUTH_STORE"; auth 2026-12-05T10:00:00Z rt-store > "$store_auth"
jq '.last_refresh = true' "$store_auth" > "$work/bad" && mkdir -p "$CODEX_HOME" && cp "$work/bad" "$local_auth"
CODEX_AUTH_JSON='' run
check "last_refresh が壊れた手元は共有フォルダで直す" "$(rt "$local_auth")" rt-store
check "壊れた手元で共有フォルダを上書きしない" "$(rt "$store_auth")" rt-store

fresh
mkdir -p "$CODEX_AUTH_STORE"; auth 2026-12-05T10:00:00Z rt-store > "$store_auth"
auth "$(printf '2026-12-05T10:00:00Z\n2099')" rt-newline > "$work/bad"
CODEX_AUTH_JSON="$(base64 < "$work/bad" | tr -d '\n')" run
check "改行の入った last_refresh の種は使わない" "$(rt "$local_auth")" rt-store

fresh
mkdir -p "$CODEX_HOME"; echo '{"OPENAI_API_KEY":"sk-test","tokens":null}' > "$local_auth"
CODEX_AUTH_JSON="$(seed 2026-12-30T00:00:00Z rt-seed)" run
check "API キーのログインは触らない" "$(jq -r .OPENAI_API_KEY "$local_auth")" sk-test

fresh
mkdir -p "$CODEX_HOME"; echo '{"tokens": {"refresh_' > "$local_auth"
CODEX_AUTH_JSON="$(seed 2026-12-01T00:00:00Z rt-seed)" run
check "途中で切れた手元は種で直す" "$(rt "$local_auth")" rt-seed

fresh
mkdir -p "$CODEX_HOME"; printf '[profiles.x]\nmodel = "y"\n' > "$CODEX_HOME/config.toml"
CODEX_AUTH_JSON='' run
check "表のある config.toml では先頭にキーを足す" "$(sed -n 1,2p "$CODEX_HOME/config.toml" | tr '\n' '|')" 'cli_auth_credentials_store = "file"|[profiles.x]|'

fresh
CODEX_AUTH_JSON="$(seed 2026-12-01T00:00:00Z rt-seed)" run
FAKE_LOGOUT=1 CODEX_AUTH_JSON='' run
check "codex logout の後に手元へ戻さない" "$([ -e "$local_auth" ] && echo restored || echo gone)" gone

fresh
CODEX_AUTH_STORE="$work/missing/.codex-auth" CODEX_AUTH_JSON="$(seed 2026-12-01T00:00:00Z rt-seed)" run
check "共有フォルダの無い所では手元だけ" "$(rt "$local_auth"),$([ -e "$work/missing" ] && echo made || echo none)" rt-seed,none

# パターン B: git リポジトリ内・親ディレクトリ・project-key ファイル・プロジェクト間分離・xtrace
fresh
git init -q "$work/cwd/repo"
git -C "$work/cwd/repo" remote add origin "https://github.com/kazosys/order-rail.git"
cd "$work/cwd/repo"
CODEX_AUTH_JSON_ORDER_RAIL="$(seed 2026-12-02T00:00:00Z rt-order-rail)" \
  CODEX_AUTH_JSON_ESTI_RAIL="$(seed 2026-12-03T00:00:00Z rt-esti-rail)" \
  run
check "パターン B (git リポジトリ内): ORDER_RAIL の種を選ぶ" "$(rt "$local_auth")" rt-order-rail
check "パターン B (git リポジトリ内): 本物の codex に種やプロジェクトキーを渡さない" "$([ -e "$FAKE_LEAK" ] && echo leaked || echo clean)" clean

fresh
git init -q "$work/cwd/esti-rail"
git -C "$work/cwd/esti-rail" remote add origin "git@github.com:kazosys/esti-rail.git"
cd "$work/cwd"
CODEX_AUTH_JSON_ORDER_RAIL="$(seed 2026-12-02T00:00:00Z rt-order-rail)" \
  CODEX_AUTH_JSON_ESTI_RAIL="$(seed 2026-12-03T00:00:00Z rt-esti-rail)" \
  run
check "パターン B (親ディレクトリで単一子リポジトリ): ESTI_RAIL の種を選ぶ" "$(rt "$local_auth")" rt-esti-rail

fresh
mkdir -p "$CLAUDE_SETUP_CONFIG_DIR"
printf 'shift-rail\n' > "$CLAUDE_SETUP_CONFIG_DIR/project-key"
CODEX_AUTH_JSON_SHIFT_RAIL="$(seed 2026-12-02T00:00:00Z rt-shift-rail)" run
check "パターン B (config project-key): SHIFT_RAIL の種を選ぶ" "$(rt "$local_auth")" rt-shift-rail

fresh
git init -q "$work/cwd/repo"
git -C "$work/cwd/repo" remote add origin "https://github.com/kazosys/order-rail.git"
cd "$work/cwd/repo"
mkdir -p "$CODEX_AUTH_STORE"
printf 'kazo-system\n' > "$CODEX_AUTH_STORE/project-key"
CODEX_AUTH_JSON_ORDER_RAIL="$(seed 2026-12-02T00:00:00Z rt-order-rail)" \
  CODEX_AUTH_JSON_KAZO_SYSTEM="$(seed 2026-12-03T00:00:00Z rt-kazo)" \
  run
check "パターン B (共有 project-key がリポジトリより優先): KAZO_SYSTEM の種を選ぶ" "$(rt "$local_auth")" rt-kazo

fresh
git init -q "$work/cwd/stock-rail"
git -C "$work/cwd/stock-rail" remote add origin "https://github.com/kazosys/stock-rail.git"
cd "$work/cwd/stock-rail"
CODEX_AUTH_JSON_ORDER_RAIL="$(seed 2026-12-02T00:00:00Z rt-order-rail)" \
  CODEX_AUTH_JSON="$(seed 2026-12-03T00:00:00Z rt-plain)" \
  "$work/codex" --version > /dev/null 2> "$work/stderr" || true
check "パターン B (分離): --version では未設定の案内を出さない" "$(grep -c CODEX_AUTH_JSON_STOCK_RAIL "$work/stderr" || true)" 0
CODEX_AUTH_JSON_ORDER_RAIL="$(seed 2026-12-02T00:00:00Z rt-order-rail)" \
  CODEX_AUTH_JSON="$(seed 2026-12-03T00:00:00Z rt-plain)" \
  run
check "パターン B (分離): 他プロジェクトや無印の種を書かない" "$(rt "$local_auth")" none
check "パターン B (分離): 足りない変数名を案内する" "$(grep -c CODEX_AUTH_JSON_STOCK_RAIL "$work/stderr" || true)" 1

fresh
git init -q "$work/cwd/repo"
git -C "$work/cwd/repo" remote add origin "https://github.com/kazosys/order-rail.git"
cd "$work/cwd/repo"
traced_seed="$(seed 2026-12-02T00:00:00Z rt-traced)"
env SHELLOPTS=xtrace CODEX_AUTH_JSON_ORDER_RAIL="$traced_seed" "$work/codex" exec test > /dev/null 2> "$work/stderr" || true
check "パターン B (xtrace): トレースが有効でも種をログに出さない" "$(grep -c "${traced_seed:0:24}" "$work/stderr" || true)" 0
check "パターン B (xtrace): トレースが有効でも書き戻す" "$(rt "$local_auth")" rt-traced

# デバイスコード認証補助 (codex-device-login) と login サブコマンド
fresh
git init -q "$work/cwd/stock-rail"
git -C "$work/cwd/stock-rail" remote add origin "https://github.com/kazosys/stock-rail.git"
cd "$work/cwd/stock-rail"
CODEX_AUTH_JSON_ORDER_RAIL="$(seed 2026-12-02T00:00:00Z rt-order-rail)" \
  "$work/codex" login status > /dev/null 2> "$work/stderr" || true
check "login サブコマンドでは CODEX_AUTH_JSON_<KEY> 未設定の案内を出さない" "$(grep -c CODEX_AUTH_JSON_STOCK_RAIL "$work/stderr" || true)" 0

dl_status=0
CODEX_AUTH_JSON_ORDER_RAIL="$(seed 2026-12-02T00:00:00Z rt-order-rail)" \
  "$work/codex-device-login" check > "$work/dl_out" 2> "$work/dl_err" || dl_status=$?
check "codex-device-login check (未ログイン): 終了コード 1" "$dl_status" 1

CODEX_AUTH_JSON_ORDER_RAIL="$(seed 2026-12-02T00:00:00Z rt-order-rail)" \
  "$work/codex-device-login" run > "$work/dl_out" 2> "$work/dl_err"
check "codex-device-login run: URL とワンタイムコードを出力する" "$(grep -c 'ABCD-1234' "$work/dl_out")" 1
check "codex-device-login run: 手元に auth.json (600) を保存する" "$(rt "$local_auth"),$(mode "$local_auth")" "rt-device-1,600"
check "codex-device-login run: 共有フォルダに auth.json (600) を書き戻す" "$(rt "$store_auth"),$(mode "$store_auth")" "rt-device-1,600"
check "codex-device-login run: トークン値を stdout/stderr に出さない" "$(grep -Ec 'rt-device-1' "$work/dl_out" "$work/dl_err" | awk -F: '{s+=$2} END{print s+0}')" 0

# 別スレッド(ローカルのみ空)でも check が共有フォルダから同期して 0 を返す
rm -f "$local_auth"
CODEX_AUTH_JSON_ORDER_RAIL="$(seed 2026-12-02T00:00:00Z rt-order-rail)" \
  "$work/codex-device-login" check > "$work/dl_out" 2> "$work/dl_err"
check "codex-device-login check (共有フォルダ同期): 終了コード 0 で手元に戻る" "$(rt "$local_auth")" rt-device-1

# ログイン済みなら run はスキップ、--force なら再ログインして共有フォルダを更新
"$work/codex-device-login" run > /dev/null 2> /dev/null
check "codex-device-login run (ログイン済み): login --device-auth を再実行しない" "$(wc -l < "$FAKE_LEAK.device_runs" | tr -d '[:space:]')" 1

FAKE_DEVICE_RT="rt-device-2" FAKE_DEVICE_TIME="2026-12-09T00:00:00Z" \
  "$work/codex-device-login" run --force > /dev/null 2> /dev/null
check "codex-device-login run --force: 再ログインして共有フォルダを更新する" "$(wc -l < "$FAKE_LEAK.device_runs" | tr -d '[:space:]'),$(rt "$store_auth")" "2,rt-device-2"

check "ケース ${case_no} で一時ファイルを残さない" "$(leftovers)" 0

# 最新版へのそろえ込み: 偽の npm(view で FAKE_NPM_LATEST を返し、install で偽の codex の版を書き換える)で確かめる
mkdir -p "$work/prefix/bin" "$work/npm-bin"
cp "$work/fake-codex" "$work/prefix/bin/codex"
REAL_LINE="$(printf 'real=%q' "$work/prefix/bin/codex")" \
  awk '$0 == "real=\"@@CODEX_REAL_BIN@@\"" { print ENVIRON["REAL_LINE"]; next } { print }' "$here/codex.sh" > "$work/codex-u"
chmod 755 "$work/codex-u"
cat > "$work/npm-bin/npm" << 'NPM'
#!/usr/bin/env bash
if [ -n "${AGY_OAUTH_TOKEN:-}${CODEX_AUTH_JSON:-}${CODEX_AUTH_JSON_ORDER_RAIL:-}${CODEX_PROJECT_KEY:-}${seed_val:-}" ]; then echo leaked > "$FAKE_LEAK"; fi
echo "$*" >> "$FAKE_NPM_LOG"
case "$1" in
  view) [ -n "${FAKE_NPM_LATEST:-}" ] || exit 1; echo "$FAKE_NPM_LATEST" ;;
  install)
    [ -z "${FAKE_NPM_INSTALL_FAIL:-}" ] || exit 1
    for a in "$@"; do case "$a" in @openai/codex@*) echo "${a#@openai/codex@}" > "$FAKE_VERSION_FILE" ;; esac; done ;;
esac
NPM
chmod 755 "$work/npm-bin/npm"
export FAKE_VERSION_FILE="$work/prefix/version" FAKE_NPM_LOG="$work/npm.log" \
  CLAUDE_SETUP_STATE_DIR="$work/state" CLAUDE_SETUP_BOOT_ID_FILE="$work/boot_id"
installs() { grep -c '^install' "$FAKE_NPM_LOG" 2> /dev/null || true; }
views() { grep -c '^view' "$FAKE_NPM_LOG" 2> /dev/null || true; }
run_u() { PATH="$work/npm-bin:$PATH" CODEX_CLI_AUTO_UPDATE=1 "$work/codex-u" exec test > "$work/stdout" 2> "$work/stderr" || true; }
fresh
echo 0.174.0 > "$FAKE_VERSION_FILE"
echo boot-1 > "$CLAUDE_SETUP_BOOT_ID_FILE"

FAKE_NPM_LATEST=0.177.3 CODEX_AUTH_JSON_ORDER_RAIL="$(seed 2026-12-02T00:00:00Z rt-u)" AGY_OAUTH_TOKEN=x run_u
check "起動して最初の実行で最新版に入れ替える" "$(cat "$FAKE_VERSION_FILE")" 0.177.3
check "入れ替えは codex の本体と同じフォルダに入れる" "$(grep -c -- "--prefix $work/prefix " "$FAKE_NPM_LOG")" 1
check "入れ替えたことを標準エラーに出す" "$(grep -c '0.177.3 に更新します(入っていた版: 0.174.0)$' "$work/stderr")" 1
check "入れ替えの後で codex を流す" "$(tail -n 1 "$FAKE_LEAK.calls")" "exec test"
check "npm にも codex にも種を渡さない" "$([ -e "$FAKE_LEAK" ] && echo leaked || echo clean)" clean

FAKE_NPM_LATEST=0.177.4 run_u
check "同じコンテナでは 2 回目から確かめない" "$(views),$(installs)" "1,1"

echo boot-2 > "$CLAUDE_SETUP_BOOT_ID_FILE"
FAKE_NPM_LATEST=0.177.3 run_u
check "別のコンテナでは確かめ直し、最新なら入れ直さない" "$(views),$(installs)" "2,1"

touch -d '2 days ago' "$CLAUDE_SETUP_STATE_DIR/codex-update"
FAKE_NPM_LATEST=0.177.3 run_u
check "同じコンテナでも 24 時間たったら確かめ直す" "$(views)" 3

echo boot-3 > "$CLAUDE_SETUP_BOOT_ID_FILE"
FAKE_NPM_LATEST='' run_u
check "最新版を確かめられなくても codex を流す" "$(tail -n 1 "$FAKE_LEAK.calls"),$(cat "$FAKE_VERSION_FILE")" "exec test,0.177.3"
check "最新版を確かめられないときは案内を出す" "$(grep -c '最新版を確かめられませんでした' "$work/stderr")" 1
FAKE_NPM_LATEST=0.178.0 FAKE_NPM_INSTALL_FAIL=1 run_u
check "確かめられなかった次の実行で確かめ直す" "$(views)" 5
check "入れられなくても codex を流し、入っている版のまま続ける" "$(tail -n 1 "$FAKE_LEAK.calls"),$(cat "$FAKE_VERSION_FILE")" "exec test,0.177.3"
check "入れられないときは案内を出す" "$(grep -c '入れられませんでした' "$work/stderr")" 1

echo boot-4 > "$CLAUDE_SETUP_BOOT_ID_FILE"
CODEX_CLI_VERSION=0.176.0 FAKE_NPM_LATEST=0.178.0 run_u
check "CODEX_CLI_VERSION があればその版にそろえ、最新版は見に行かない" "$(cat "$FAKE_VERSION_FILE"),$(views)" "0.176.0,5"

echo boot-5 > "$CLAUDE_SETUP_BOOT_ID_FILE"
PATH="$work/npm-bin:$PATH" FAKE_NPM_LATEST=0.178.0 CODEX_CLI_AUTO_UPDATE=0 "$work/codex-u" exec test > /dev/null 2>&1 || true
check "CODEX_CLI_AUTO_UPDATE=0 なら確かめない" "$(views),$(cat "$FAKE_VERSION_FILE")" "5,0.176.0"
check "ケース ${case_no} で一時ファイルを残さない" "$(leftovers)" 0

if [ "$failures" -gt 0 ]; then
  echo "${failures} 件が失敗しました" >&2
  exit 1
fi
echo "すべて通りました"
