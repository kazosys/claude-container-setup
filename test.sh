#!/usr/bin/env bash
# 全テスト(agy/test.sh・codex/test.sh・models/test.sh と、setup.sh と models/check.sh の単体テスト)を実行する。ネットワークは使わない。
#
#   bash test.sh
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"

echo "=== agy/test.sh"
bash "$here/agy/test.sh"

echo "=== codex/test.sh"
bash "$here/codex/test.sh"

echo "=== models/test.sh"
bash "$here/models/test.sh"

echo "=== setup.sh"
work="$(mktemp -d)"
trap 'rm -rf -- "$work"' EXIT

failures=0
check() {
  if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: 期待 [$3] / 実際 [$2]"; failures=$((failures + 1)); fi
}

# スタブ用の共通ソースツリーを作る
src="$work/src"
mkdir -p "$src/agy" "$src/codex" "$src/skills/codex-container-login" "$src/rules" "$src/models"
cp "$here/models/roles.json" "$here/models/check.sh" "$src/models/"
# model-role の入口は本物、本体は、控えから呼ばれたことがわかる偽物にする(本物は models/test.sh で確かめる)
cp "$here/models/entry.sh" "$src/models/"
printf '#!/usr/bin/env bash\necho "model-role:$*"\n' > "$src/models/model-role.sh"
cp "$here/setup.sh" "$src/setup.sh"
cp "$here/skills/codex-container-login/SKILL.md" "$src/skills/codex-container-login/SKILL.md"
cp "$here/rules/pstack-models.md" "$src/rules/pstack-models.md"

cat > "$src/agy/install.sh" << 'EOF'
#!/usr/bin/env bash
set -euo pipefail
for _v in $(compgen -v CODEX_AUTH_JSON || true); do
  case "$_v" in
    CODEX_AUTH_JSON | CODEX_AUTH_JSON_*)
      if [ -n "${!_v:-}" ]; then echo leaked > "$STUB_OUT/agy.leaked"; fi
      ;;
  esac
done
if [ -n "${AGY_OAUTH_TOKEN:-}${GEMINI_API_KEY:-}${OPENAI_API_KEY:-}${CODEX_PROJECT_KEY:-}" ]; then
  echo leaked > "$STUB_OUT/agy.leaked"
fi
bin_dir="${AGY_CLI_BIN_DIR:-${HOME}/.local/bin}"
mkdir -p "$bin_dir"
cat > "$bin_dir/agy" << 'WRAP'
#!/usr/bin/env bash
# agy-multi-project-wrapper
exit 0
WRAP
chmod 755 "$bin_dir/agy"
echo "ran" >> "$STUB_OUT/agy.ran"
EOF
cat > "$src/agy/agy.sh" << 'EOF'
#!/usr/bin/env bash
exit 0
EOF
cat > "$src/agy/test.sh" << 'EOF'
#!/usr/bin/env bash
exit 0
EOF

cat > "$src/codex/install.sh" << 'EOF'
#!/usr/bin/env bash
set -euo pipefail
for _v in $(compgen -v CODEX_AUTH_JSON || true); do
  case "$_v" in
    CODEX_AUTH_JSON | CODEX_AUTH_JSON_*)
      if [ -n "${!_v:-}" ]; then echo leaked > "$STUB_OUT/codex.leaked"; fi
      ;;
  esac
done
if [ -n "${AGY_OAUTH_TOKEN:-}${GEMINI_API_KEY:-}${OPENAI_API_KEY:-}${CODEX_PROJECT_KEY:-}" ]; then
  echo leaked > "$STUB_OUT/codex.leaked"
fi
command -v npm > "$STUB_OUT/codex.npm"
bin_dir="${CODEX_CLI_BIN_DIR:-${HOME}/.local/bin}"
mkdir -p "$bin_dir"
cat > "$bin_dir/codex" << 'WRAP'
#!/usr/bin/env bash
# codex-multi-project-wrapper
exit 0
WRAP
chmod 755 "$bin_dir/codex"
cat > "$bin_dir/codex-device-login" << 'WRAP'
#!/usr/bin/env bash
exit 0
WRAP
chmod 755 "$bin_dir/codex-device-login"
echo "ran" >> "$STUB_OUT/codex.ran"
EOF
cat > "$src/codex/codex.sh" << 'EOF'
#!/usr/bin/env bash
exit 0
EOF
cat > "$src/codex/device-login.sh" << 'EOF'
#!/usr/bin/env bash
exit 0
EOF
cat > "$src/codex/test.sh" << 'EOF'
#!/usr/bin/env bash
exit 0
EOF
chmod 755 "$src/setup.sh" \
  "$src/agy/install.sh" "$src/agy/agy.sh" "$src/agy/test.sh" \
  "$src/codex/install.sh" "$src/codex/codex.sh" "$src/codex/device-login.sh" "$src/codex/test.sh"

# 偽の /opt/node* を作る
opt_root="$work/opt"
for ver in 22 24; do
  mkdir -p "$opt_root/node${ver}/bin"
  cat > "$opt_root/node${ver}/bin/node" << EOF
#!/usr/bin/env bash
echo "v${ver}.0.0"
EOF
  cat > "$opt_root/node${ver}/bin/npm" << 'EOF'
#!/usr/bin/env bash
echo "11.0.0"
EOF
  cat > "$opt_root/node${ver}/bin/corepack" << EOF
#!/usr/bin/env bash
if [ "\${1:-}" = "enable" ]; then
  if [ -n "\${COREPACK_LOG:-}" ]; then echo "node${ver}" >> "\$COREPACK_LOG"; fi
  cat > "$opt_root/node${ver}/bin/pnpm" << 'PNPM'
#!/usr/bin/env bash
set -euo pipefail
case "\${1:-}" in
  -v)
    echo "pnpm-on-\$(node -v)-prompt=\${COREPACK_ENABLE_DOWNLOAD_PROMPT:-unset}"
    ;;
  install)
    if [ "\${2:-}" = "--frozen-lockfile" ] && [ -n "\${STUB_OUT:-}" ]; then
      echo "install:\$(pwd -P):\$(node -v):\${COREPACK_ENABLE_DOWNLOAD_PROMPT:-unset}" >> "\$STUB_OUT/pnpm.log"
      if [ "\${MAKE_PLAYWRIGHT:-}" = "1" ] || [ -f ".make-playwright" ]; then
        mkdir -p node_modules/.bin
        cat > node_modules/.bin/playwright << 'PW'
#!/usr/bin/env bash
if [ -n "\${STUB_OUT:-}" ]; then
  echo "playwright:\$(pwd -P):\$*" >> "\$STUB_OUT/playwright.log"
fi
PW
        chmod 755 node_modules/.bin/playwright
      fi
    fi
    ;;
  exec)
    shift
    cmd="\${1:-}"
    shift || true
    if [ -x "./node_modules/.bin/\$cmd" ]; then
      exec "./node_modules/.bin/\$cmd" "\$@"
    fi
    exit 127
    ;;
  *)
    exit 2
    ;;
esac
PNPM
  chmod 755 "$opt_root/node${ver}/bin/pnpm"
fi
EOF
  chmod 755 "$opt_root/node${ver}/bin/node" "$opt_root/node${ver}/bin/npm" "$opt_root/node${ver}/bin/corepack"
done

# Case 1: .nvmrc なし(かつベース PATH に npm が無い環境)
home1="$work/home1"
proj1="$work/proj1"
out1="$work/out1"
mkdir -p "$home1" "$proj1" "$out1"
status1=0
(
  cd "$proj1"
  env -i PATH="/usr/bin:/bin" HOME="$home1" CLAUDE_SETUP_OPT_ROOT="$opt_root" STUB_OUT="$out1" \
    AGY_OAUTH_TOKEN="sec1" CODEX_AUTH_JSON="sec2" CODEX_AUTH_JSON_ORDER_RAIL="sec2b" \
    GEMINI_API_KEY="sec3" OPENAI_API_KEY="sec4" CODEX_PROJECT_KEY="ORDER_RAIL" \
    bash "$src/setup.sh" > /dev/null 2> "$out1/stderr"
) || status1=$?
check "Case 1 (.nvmrc なし): 終了コード 0" "$status1" 0
check "Case 1 (.nvmrc なし): env.sh に PATH が書かれる" "$(cat "$home1/.config/claude-container-setup/env.sh")" 'export PATH="$HOME/.local/bin:$PATH"'
check "Case 1 (.nvmrc なし): .profile に 1 行書かれる" "$(grep -c '# claude-container-setup-path' "$home1/.profile")" 1
check "Case 1 (.nvmrc なし): .bashrc に 1 行書かれる" "$(grep -c '# claude-container-setup-path' "$home1/.bashrc")" 1
check "Case 1 (.nvmrc なし): .local/bin に node シムを作らない" "$([ ! -e "$home1/.local/bin/node" ] && echo ok || echo ng)" ok
check "Case 1 (.nvmrc なし): .local/bin/claude-container-setup を置く" "$([ -x "$home1/.local/bin/claude-container-setup" ] && echo ok || echo ng)" ok
check "Case 1 (.nvmrc なし): .local/bin/model-role が、控えた models/model-role.sh を引数ごと呼ぶ" \
  "$(HOME="$home1" "$home1/.local/bin/model-role" plan - 2>&1)" "model-role:plan -"
check "Case 1 (.nvmrc なし): 控えた models/ のスクリプトは実行できる" \
  "$([ -x "$home1/.local/share/claude-container-setup/models/model-role.sh" ] && echo ok || echo ng)" ok
check "Case 1 (.nvmrc なし): コンテナ用 codex-container-login スキルを置く" "$([ -f "$home1/.claude/skills/codex-container-login/SKILL.md" ] && echo ok || echo ng)" ok
check "Case 1 (.nvmrc なし): コンテナ用 pstack-models.md ルールを置く" \
  "$([ -f "$home1/.claude/rules/pstack-models.md" ] && grep -qxF 'feature, refactoring: opus xhigh' "$home1/.claude/rules/pstack-models.md" && echo ok || echo ng)" ok
check "Case 1 (.nvmrc なし): 役割の表の写しを ~/.cache/model-roles に置く" \
  "$(cmp -s "$here/models/roles.json" "$home1/.cache/model-roles/roles.json" && echo ok || echo ng)" ok
# 使える写しがあれば、セットアップの流し直しで同梱の表に戻さない(スクリプトがその後に取った新しい表かもしれない)
out1b="$work/out1b"
mkdir -p "$out1b"
newer="$(jq -c '.plan |= [{"cli":"agy","model":"newer"}]' "$here/models/roles.json")"
printf '%s\n' "$newer" > "$home1/.cache/model-roles/roles.json"
( cd "$proj1" && env -i PATH="/usr/bin:/bin" HOME="$home1" CLAUDE_SETUP_OPT_ROOT="$opt_root" STUB_OUT="$out1b" bash "$src/setup.sh" > /dev/null 2>&1 ) || true
check "Case 1 (再実行): 使える写しは置き換えない" "$(jq -r '.plan[0].model' "$home1/.cache/model-roles/roles.json")" newer
printf '{' > "$home1/.cache/model-roles/roles.json"
( cd "$proj1" && env -i PATH="/usr/bin:/bin" HOME="$home1" CLAUDE_SETUP_OPT_ROOT="$opt_root" STUB_OUT="$out1b" bash "$src/setup.sh" > /dev/null 2>&1 ) || true
check "Case 1 (再実行): 崩れた写しは同梱の表で置き換える" \
  "$(cmp -s "$here/models/roles.json" "$home1/.cache/model-roles/roles.json" && echo ok || echo ng)" ok
check "Case 1 (.nvmrc なし): 共通スクリプトがコピーされる" "$([ -x "$home1/.local/share/claude-container-setup/setup.sh" ] && echo ok || echo ng)" ok
check "Case 1 (.nvmrc なし): agy/install.sh が実行される" "$(cat "$out1/agy.ran" 2>/dev/null || echo ng)" ran
check "Case 1 (.nvmrc なし): codex/install.sh が実行される" "$(cat "$out1/codex.ran" 2>/dev/null || echo ng)" ran
check "Case 1 (.nvmrc なし): 秘密変数が agy に漏れない" "$([ -e "$out1/agy.leaked" ] && echo leaked || echo clean)" clean
check "Case 1 (.nvmrc なし): 秘密変数が codex に漏れない" "$([ -e "$out1/codex.leaked" ] && echo leaked || echo clean)" clean
check "Case 1 (.nvmrc なし): fallback で最新 node24 の npm を見つける" "$(cat "$out1/codex.npm" 2>/dev/null || echo ng)" "$opt_root/node24/bin/npm"

# Case 2: .nvmrc (v24.11.0) あり + 既存の古いマーカー行を置換 + 非ログインシェルでの Node 24 / pnpm 確認
home2="$work/home2"
proj2="$work/proj2"
out2="$work/out2"
mkdir -p "$home2" "$proj2" "$out2"
printf 'export PATH="/opt/node22/bin:$PATH" # orderrail-container-node\nexport FOO=bar\n' > "$home2/.profile"
printf 'export PATH="/opt/node22/bin:$HOME/.local/bin:$PATH" # claude-container-setup-path\n' > "$home2/.bashrc"
printf '# comment\n  v24.11.0 \n' > "$proj2/.nvmrc"
status2=0
(
  cd "$proj2"
  env -i PATH="/usr/bin:/bin" HOME="$home2" CLAUDE_SETUP_OPT_ROOT="$opt_root" STUB_OUT="$out2" COREPACK_LOG="$out2/corepack.log" \
    bash "$src/setup.sh" > /dev/null 2> "$out2/stderr"
) || status2=$?
expected_line2="export PATH=\"${opt_root}/node24/bin:\$HOME/.local/bin:\$PATH\" COREPACK_ENABLE_DOWNLOAD_PROMPT=0"
check "Case 2 (.nvmrc v24.11.0): 終了コード 0" "$status2" 0
check "Case 2 (.nvmrc v24.11.0): corepack enable が node24 で実行される" "$(cat "$out2/corepack.log" 2>/dev/null || echo ng)" node24
check "Case 2 (.nvmrc v24.11.0): env.sh に node24 が書かれる" "$(cat "$home2/.config/claude-container-setup/env.sh")" "$expected_line2"
check "Case 2 (.nvmrc v24.11.0): .profile の既存設定を残しつつ置換する" "$(grep -c 'FOO=bar' "$home2/.profile"),$(grep -c 'node22' "$home2/.profile"),$(grep -c '# claude-container-setup-path' "$home2/.profile")" "1,0,1"
check "Case 2 (.nvmrc v24.11.0): .bashrc の古い行が重複しない" "$(grep -c 'node22' "$home2/.bashrc"),$(grep -c '# claude-container-setup-path' "$home2/.bashrc")" "0,1"
check "Case 2 (非ログインシェル): node22 が PATH にあっても .local/bin 経由で v24.0.0 が呼ばれる" \
  "$(env -i PATH="$home2/.local/bin:$opt_root/node22/bin:/usr/bin:/bin" HOME="$home2" node -v)" v24.0.0
check "Case 2 (非ログインシェル): .local/bin/pnpm が v24.0.0 と prompt=0 で呼ばれる" \
  "$(env -i PATH="$home2/.local/bin:$opt_root/node22/bin:/usr/bin:/bin" HOME="$home2" pnpm -v)" "pnpm-on-v24.0.0-prompt=0"

# Case 3: .nvmrc が存在しない Node メジャー (99) + 古いシムを片付ける
home3="$work/home3"
proj3="$work/proj3"
out3="$work/out3"
mkdir -p "$home3/.local/bin" "$proj3" "$out3"
ln -sfn "$opt_root/node24/bin/node" "$home3/.local/bin/node"
printf '#!/usr/bin/env bash\n# claude-container-setup-node-wrapper\nexit 0\n' > "$home3/.local/bin/pnpm"
chmod 755 "$home3/.local/bin/pnpm"
printf '99\n' > "$proj3/.nvmrc"
status3=0
(
  cd "$proj3"
  env -i PATH="/usr/bin:/bin" HOME="$home3" CLAUDE_SETUP_OPT_ROOT="$opt_root" STUB_OUT="$out3" \
    bash "$src/setup.sh" > /dev/null 2> "$out3/stderr"
) || status3=$?
check "Case 3 (存在しない Node 99): 終了コード 1" "$status3" 1
check "Case 3 (存在しない Node 99): fallback の PATH が env.sh に書かれる" "$(cat "$home3/.config/claude-container-setup/env.sh")" 'export PATH="$HOME/.local/bin:$PATH"'
check "Case 3 (存在しない Node 99): .profile に 1 行書かれる" "$(grep -c '# claude-container-setup-path' "$home3/.profile")" 1
check "Case 3 (存在しない Node 99): .bashrc に 1 行書かれる" "$(grep -c '# claude-container-setup-path' "$home3/.bashrc")" 1
check "Case 3 (存在しない Node 99): 古い node シムと pnpm ラッパーを消す" "$([ ! -e "$home3/.local/bin/node" ] && [ ! -e "$home3/.local/bin/pnpm" ] && echo ok || echo ng)" ok
check "Case 3 (存在しない Node 99): agy ステップは継続する" "$(cat "$out3/agy.ran" 2>/dev/null || echo ng)" ran
check "Case 3 (存在しない Node 99): codex ステップは継続する" "$(cat "$out3/codex.ran" 2>/dev/null || echo ng)" ran

# Case 4: コピー先 (~/.local/share/claude-container-setup/setup.sh) 自体から再実行しても壊れない
out4="$work/out4"
mkdir -p "$out4"
status4=0
(
  cd "$proj2"
  env -i PATH="/usr/bin:/bin" HOME="$home2" CLAUDE_SETUP_OPT_ROOT="$opt_root" STUB_OUT="$out4" COREPACK_LOG="$out4/corepack.log" \
    bash "$home2/.local/share/claude-container-setup/setup.sh" > /dev/null 2> "$out4/stderr"
) || status4=$?
check "Case 4 (コピー先から再実行): 終了コード 0" "$status4" 0
check "Case 4 (コピー先から再実行): コピー先が消えない" "$([ -x "$home2/.local/share/claude-container-setup/setup.sh" ] && echo ok || echo ng)" ok
check "Case 4 (コピー先から再実行): .profile のマーカー行が増えない" "$(grep -c '# claude-container-setup-path' "$home2/.profile")" 1
check "Case 4 (コピー先から再実行): .bashrc のマーカー行が増えない" "$(grep -c '# claude-container-setup-path' "$home2/.bashrc")" 1

# Case 5: 親ディレクトリからの --with-project (scripts/container/setup.sh が優先され、旧フックの上書きを自己修復)
home5="$work/home5"
proj5="$work/proj5"
out5="$work/out5"
mkdir -p "$home5" "$proj5/order-rail/scripts/container" "$out5"
git init -q "$proj5/order-rail"
git -C "$proj5/order-rail" remote add origin "https://github.com/kazosys/order-rail.git"
printf '24\n' > "$proj5/order-rail/.nvmrc"
printf '{}\n' > "$proj5/order-rail/package.json"
printf 'lockfileVersion: 9.0\n' > "$proj5/order-rail/pnpm-lock.yaml"
cat > "$proj5/order-rail/scripts/container/setup.sh" << 'EOF'
#!/usr/bin/env bash
set -euo pipefail
node -v > "$STUB_OUT/hook.node"
echo 'export PATH="/opt/node24/bin:$HOME/.local/bin:$PATH" COREPACK_ENABLE_DOWNLOAD_PROMPT=0 # orderrail-container-node' > "$HOME/.profile"
printf '#!/usr/bin/env bash\n# old-single-project-codex-wrapper\nexit 0\n' > "$HOME/.local/bin/codex"
chmod 755 "$HOME/.local/bin/codex"
rm -f "$HOME/.local/bin/node" "$HOME/.local/bin/pnpm" "$HOME/.local/bin/model-role"
EOF
chmod 755 "$proj5/order-rail/scripts/container/setup.sh"
status5=0
(
  cd "$proj5"
  env -i PATH="/usr/bin:/bin" HOME="$home5" CLAUDE_SETUP_OPT_ROOT="$opt_root" STUB_OUT="$out5" \
    bash "$src/setup.sh" --with-project > /dev/null 2> "$out5/stderr"
) || status5=$?
expected_line5="export PATH=\"${opt_root}/node24/bin:\$HOME/.local/bin:\$PATH\" COREPACK_ENABLE_DOWNLOAD_PROMPT=0"
check "Case 5 (親ディレクトリ + --with-project): 終了コード 0" "$status5" 0
check "Case 5 (親ディレクトリ + --with-project): order-rail/.nvmrc の node24 を env.sh に書く" "$(cat "$home5/.config/claude-container-setup/env.sh")" "$expected_line5"
check "Case 5 (親ディレクトリ + --with-project): ORDER_RAIL を project-key に保存する" "$(cat "$home5/.config/claude-container-setup/project-key")" ORDER_RAIL
check "Case 5 (親ディレクトリ + --with-project): 子フックが node24 の PATH で動く" "$(cat "$out5/hook.node" 2>/dev/null || echo ng)" v24.0.0
check "Case 5 (親ディレクトリ + --with-project): 独自フックがある時は自動 pnpm install を二重実行しない" "$([ ! -e "$out5/pnpm.log" ] && echo ok || echo ng)" ok
check "Case 5 (親ディレクトリ + --with-project): 上書きされた .profile を修復する" "$(grep -c '# claude-container-setup-path' "$home5/.profile")" 1
check "Case 5 (親ディレクトリ + --with-project): 上書きされた codex ラッパーを修復する" "$(grep -c '# codex-multi-project-wrapper' "$home5/.local/bin/codex")" 1
check "Case 5 (親ディレクトリ + --with-project): 消された model-role を修復する" \
  "$(HOME="$home5" "$home5/.local/bin/model-role" review 2>&1)" "model-role:review"
check "Case 5 (親ディレクトリ + --with-project): 消された node シムと pnpm ラッパーを修復する" \
  "$(env -i PATH="$home5/.local/bin:$opt_root/node22/bin:/usr/bin:/bin" HOME="$home5" node -v),$(env -i PATH="$home5/.local/bin:$opt_root/node22/bin:/usr/bin:/bin" HOME="$home5" pnpm -v)" \
  "v24.0.0,pnpm-on-v24.0.0-prompt=0"

# Case 6: scripts/container/setup.sh が無いリポジトリで自動 pnpm install + Playwright Chromium 導入
home6="$work/home6"
proj6="$work/proj6"
out6="$work/out6"
mkdir -p "$home6" "$proj6/order-rail" "$out6"
git init -q "$proj6/order-rail"
git -C "$proj6/order-rail" remote add origin "https://github.com/kazosys/order-rail.git"
printf '24\n' > "$proj6/order-rail/.nvmrc"
printf '{}\n' > "$proj6/order-rail/package.json"
printf 'lockfileVersion: 9.0\n' > "$proj6/order-rail/pnpm-lock.yaml"
touch "$proj6/order-rail/.make-playwright"
real_proj6_repo="$(cd "$proj6/order-rail" && pwd -P)"
status6=0
(
  cd "$proj6"
  env -i PATH="/usr/bin:/bin" HOME="$home6" CLAUDE_SETUP_OPT_ROOT="$opt_root" STUB_OUT="$out6" \
    bash "$src/setup.sh" --with-project > /dev/null 2> "$out6/stderr"
) || status6=$?
check "Case 6 (設定レスリポジトリ): 終了コード 0" "$status6" 0
check "Case 6 (設定レスリポジトリ): order-rail で pnpm install --frozen-lockfile が走る" \
  "$(cat "$out6/pnpm.log" 2>/dev/null || echo ng)" "install:${real_proj6_repo}:v24.0.0:0"
check "Case 6 (設定レスリポジトリ): playwright install chromium が自動実行される" \
  "$(cat "$out6/playwright.log" 2>/dev/null || echo ng)" "playwright:${real_proj6_repo}:install chromium"
check "Case 6 (設定レスリポジトリ): .local/bin/claude-container-setup が実行可能" \
  "$([ -x "$home6/.local/bin/claude-container-setup" ] && echo ok || echo ng)" ok

echo "=== models/check.sh"
roles_check() {
  printf '%s' "$2" > "$work/roles-case.json"
  local st=0 err
  err="$(bash "$here/models/check.sh" "$work/roles-case.json" 2>&1)" || st=$?
  if [ "$3" = ok ]; then
    check "$1" "$st" 0
  else
    check "$1" "$( [ "$st" -ne 0 ] && printf '%s' "$err" | grep -qF "$3" && echo rejected || echo "${st}:${err}")" rejected
  fi
}
check "models/roles.json は使える形" "$(bash "$here/models/check.sh" 2>/dev/null && echo ok || echo ng)" ok
base='"research":[{"cli":"agy","model":"r"}],"impl":[{"cli":"codex","model":"i"}],"review":[{"cli":"codex","model":"v"}],"seo":[{"cli":"agy","model":"s"}]'
roles_check "effort を省いてもよい" "{${base},\"plan\":[{\"cli\":\"codex\",\"model\":\"m\"},{\"cli\":\"agy\",\"model\":\"g\"}]}" ok
roles_check "空のファイルを拒む" '' "ちょうど 1 つ"
roles_check "空白だけのファイルを拒む" '   ' "ちょうど 1 つ"
roles_check "JSON を 2 つつなげたファイルを拒む" "$(cat "$here/models/roles.json")$(cat "$here/models/roles.json")" "ちょうど 1 つ"
roles_check "使われている役割が消えた表を拒む" "{${base}}" "plan がありません"
roles_check "役割名の打ち間違いを拒む" "{${base},\"plna\":[{\"cli\":\"codex\",\"model\":\"m\"}]}" "plan がありません"
roles_check "JSON として読めない表を拒む" '{"plan":' "JSON として読めません"
roles_check "空の役割を拒む" '{"plan":[]}' "plan は担当を 1 つ以上"
roles_check "知らない cli を拒む" '{"plan":[{"cli":"gemini","model":"m"}]}' "cli は codex・agy・claude のどれか"
roles_check "空の model を拒む" '{"plan":[{"cli":"codex","model":""}]}' "model が空"
roles_check "改行のある model を拒む" '{"plan":[{"cli":"codex","model":"m\n"}]}' "plan の 1 番目の model に改行などの制御文字"
roles_check "改行のある effort を拒む" '{"plan":[{"cli":"codex","model":"m","effort":"high\n"}]}' "plan の 1 番目の effort に改行などの制御文字"
roles_check "知らないキーを拒む" '{"plan":[{"cli":"codex","model":"m","modle":"x"}]}' "知らないキー modle"
roles_check "impl の先頭が codex でも claude でもない表を拒む" '{"impl":[{"cli":"agy","model":"g"}]}' "impl の先頭は codex か claude"
others='"research":[{"cli":"agy","model":"r"}],"plan":[{"cli":"codex","model":"m"}],"review":[{"cli":"codex","model":"v"}],"seo":[{"cli":"agy","model":"s"}]'
roles_check "impl に控えを置いた表を拒む" '{"impl":[{"cli":"codex","model":"i"},{"cli":"agy","model":"g"}]}' "impl は担当を 1 つだけ"
roles_check "impl の先頭に claude の subagent を置ける" "{${others},\"impl\":[{\"cli\":\"claude\",\"model\":\"fable\",\"effort\":\"xhigh\"}]}" ok
roles_check "claude の effort を省いてもよい" "{${others},\"impl\":[{\"cli\":\"claude\",\"model\":\"opus\"}]}" ok
roles_check "impl の先頭のほかに置いた claude を拒む" '{"plan":[{"cli":"claude","model":"fable"}]}' "plan の 1 番目に claude は置けません"
roles_check "impl の控えに置いた claude を拒む" '{"impl":[{"cli":"codex","model":"i"},{"cli":"claude","model":"fable"}]}' "impl の 2 番目に claude は置けません"
roles_check "claude の model が別名でない表を拒む" '{"impl":[{"cli":"claude","model":"claude-fable-5-2"}]}' "fable・opus・sonnet・haiku のどれか"
roles_check "claude の effort が知らない値の表を拒む" '{"impl":[{"cli":"claude","model":"fable","effort":"ultra"}]}' "low・medium・high・xhigh・max のどれか"
roles_check "直前と同じ CLI の控えを拒む" '{"plan":[{"cli":"codex","model":"a"},{"cli":"codex","model":"b"}]}' "直前と別の CLI"

if [ "$failures" -gt 0 ]; then
  echo "${failures} 件が失敗しました" >&2
  exit 1
fi
echo "すべて通りました"
