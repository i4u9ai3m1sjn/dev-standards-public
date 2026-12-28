#!/bin/bash
# dev-standards: 製品リポジトリに Spec Kit・Allure・release-please の雛形を入れる。何度実行しても壊れない。
# 既にあるファイルは上書きしない。--update では、CI のファイルのうち手を入れていないものだけを新しい版に置き換える（bootstrap/ci_files.py）。
#
#   bash bootstrap/bootstrap.sh [--update] [--with-playwright] <製品リポジトリのパス>
#
#   --update           .specify/ を Spec Kit の固定版で入れ直して preset を当て直し、CI のファイルを新しい版に置き換える
#   --with-playwright  画面のある E2E 用に playwright.config.ts を置く（Node のリポジトリでは既定で置く）
#
# 依存の追加（pip / npm）やテスト実行コマンドの変更は行わず、最後に「残りの手順」として表示する。
set -euo pipefail

ds="$(cd "$(dirname "$0")/.." && pwd)"
update=0
with_pw=0
target=""
for a in "$@"; do
  case "$a" in
    --update) update=1 ;;
    --with-playwright) with_pw=1 ;;
    -h|--help) sed -n 2,10p "$0"; exit 0 ;;
    *) target="$a" ;;
  esac
done
[[ -n "$target" ]] || { echo "使い方: bash $0 [--update] [--with-playwright] <製品リポジトリのパス>" >&2; exit 2; }
target="$(cd "$target" && pwd)"
version="$(cat "$ds/VERSION")"
speckit_version="$(cat "$ds/speckit/VERSION")"
repo_name="$(basename "$target")"
todo=()
log() { echo "[bootstrap] $*"; }

# 雛形を、無いときだけコピーする
place() {
  local src="$1" dst="$target/$2"
  if [[ -e "$dst" ]]; then
    log "そのまま: $2（既にある）"
  else
    mkdir -p "$(dirname "$dst")"
    cp "$src" "$dst"
    log "置いた: $2"
  fi
}

# 言語の判定
lang=""
[[ -f "$target/pyproject.toml" || -f "$target/requirements.txt" || -f "$target/setup.py" ]] && lang="python"
[[ -f "$target/package.json" ]] && lang="${lang:+$lang+}node"
[[ "$lang" == *node* ]] && with_pw=1
log "対象: $target（言語: ${lang:-不明}）"

# 1. Spec Kit
if [[ ! -d "$target/.specify" || $update -eq 1 ]]; then
  if command -v specify >/dev/null 2>&1; then
    have="$(specify --version 2>/dev/null | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -1 || true)"
    [[ "v$have" == "$speckit_version" ]] || log "注意: specify の版が ${have:-不明} です（固定版は $speckit_version）"
    (cd "$target" && specify init --here --integration claude --script sh --force --ignore-agent-tools)
    log "Spec Kit を入れた（.specify/ と .claude/skills/speckit-*）"
  else
    log "注意: specify がありません。クラウド環境のセットアップスクリプト（setup/setup.sh）を確認してください"
    todo+=("specify ${speckit_version} を入れてから bootstrap.sh を再実行する")
  fi
fi
if [[ -d "$target/.specify" ]] && command -v specify >/dev/null 2>&1; then
  if [[ $update -eq 1 || ! -d "$target/.specify/presets/project-rules" ]]; then
    (cd "$target" && { [[ -d .specify/presets/project-rules ]] && specify preset remove project-rules >/dev/null; true; } \
      && specify preset add --dev "$ds/speckit/presets/project-rules") && log "preset project-rules を当てた"
  else
    log "そのまま: preset project-rules（既に入っている）"
  fi
fi

# 2. Allure の設定
if [[ ! -e "$target/allurerc.mjs" ]]; then
  sed "s/__REPO_NAME__/$repo_name/" "$ds/templates/allurerc.mjs" > "$target/allurerc.mjs"
  log "置いた: allurerc.mjs"
else
  log "そのまま: allurerc.mjs（既にある）"
fi

# 3. 言語ごとの雛形
if [[ "$lang" == *python* ]]; then
  mkdir -p "$target/tests"
  conftest="$target/tests/conftest.py"
  want=()
  grep -qs "tests.allure_support" "$conftest" || want+=('"tests.allure_support"')
  grep -qs "tests.levels" "$conftest" || want+=('"tests.levels"')
  if [[ ${#want[@]} -gt 0 ]]; then
    plugins="$(printf '%s, ' "${want[@]}")"; plugins="${plugins%, }"
    if grep -qs "^pytest_plugins" "$conftest"; then
      todo+=("tests/conftest.py の pytest_plugins に ${plugins} を足す（既に pytest_plugins があるため自動では書き換えていない）")
    else
      [[ -f "$target/tests/__init__.py" ]] || : > "$target/tests/__init__.py"
      { [[ -s "$conftest" ]] && echo; echo '# dev-standards: Allure の表示名（allure_support）と、置き場所からの依存レベル付け（levels）'; echo "pytest_plugins = [${plugins}]"; } >> "$conftest"
      log "追記: tests/conftest.py（pytest_plugins）"
    fi
  fi
  todo+=("開発用の依存に allure-pytest を足す（例: pyproject.toml の dev に \"allure-pytest>=2.16\"）")
  todo+=("pytest の実行に --alluredir=out/allure-results --junitxml=out/junit.xml を足す（Docker で動かすなら out/ をホストに出す）")
  grep -qs '^\[tool.mutmut\]' "$target/pyproject.toml" \
    || todo+=("pyproject.toml に [tool.mutmut]（source_paths = [\"src/\"]、pytest_add_cli_args = [\"-m\", \"not l3 and not l4\"]）と、[tool.pytest.ini_options] の testpaths = [\"tests\"] を足す（ミューテーションテスト。.claude/rules/testing.md §10）")
fi
if [[ "$lang" == *node* ]]; then
  place "$ds/templates/node/vitest.config.ts" "vitest.config.ts"
  todo+=("npm i -D vitest allure-vitest allure-js-commons")
  # ミューテーションテスト（testing.md §10）
  place "$ds/templates/node/stryker.config.json" "stryker.config.json"
  place "$ds/templates/node/vitest.mutation.config.ts" "vitest.mutation.config.ts"
  todo+=("npm i -D @stryker-mutator/core@10.1.1 @stryker-mutator/vitest-runner@10.1.1（ミューテーションテスト。stryker.config.json の mutate を製品のコードの置き場所に合わせる）")
fi
if [[ $with_pw -eq 1 ]]; then
  place "$ds/templates/node/playwright.config.ts" "playwright.config.ts"
  todo+=("npm i -D @playwright/test@1.64.1 allure-playwright（画面のある E2E 用）")
fi

# 4. CI（テストのワークフロー。L0〜L2 は test-report.yml、L3 は test-l3.yml。testing.md §6.4）
wf_dir="$target/.github/workflows"

# Python の依存の入れ方を、リポジトリにあるファイルから決める（dev-standards.config.json の python-install の初期値）
py_install=""
py_guessed=0
if [[ "$lang" == *python* ]]; then
  if [[ -f "$target/pyproject.toml" ]] && python3 - "$target/pyproject.toml" <<'PY_DEV'
import sys
try:
    import tomllib
except ImportError:
    sys.exit(1)
with open(sys.argv[1], "rb") as f:
    sys.exit(0 if "dev" in tomllib.load(f).get("project", {}).get("optional-dependencies", {}) else 1)
PY_DEV
  then
    py_install='pip install -e ".[dev]" allure-pytest'
  else
    py_guessed=1
    if [[ -f "$target/requirements-dev.txt" ]]; then
      py_install="pip install$([[ -f "$target/requirements.txt" ]] && echo ' -r requirements.txt') -r requirements-dev.txt pytest allure-pytest"
    elif [[ -f "$target/requirements.txt" ]]; then
      py_install='pip install -r requirements.txt pytest allure-pytest'
    else
      py_install='pip install -e . pytest allure-pytest'
    fi
  fi
fi

# リポジトリごとの値（dev-standards.config.json）と、CI のファイル・CI が使うスクリプトを置く。--update なら新しい版に置き換える
had_config=0; [[ -e "$target/dev-standards.config.json" ]] && had_config=1
had_report=0; [[ -e "$wf_dir/test-report.yml" ]] && had_report=1
had_release=0; [[ -e "$wf_dir/release-please.yml" ]] && had_release=1
ci_args=("$target" --lang "$lang" --python-install "$py_install")
[[ $update -eq 0 ]] || ci_args+=(--update)
ci_out="$(python3 "$ds/bootstrap/ci_files.py" "${ci_args[@]}")"
while IFS=$'\t' read -r kind msg; do
  case "$kind" in
    LOG) log "$msg" ;;
    TODO) todo+=("$msg") ;;
  esac
done <<<"$ci_out"

tpl_hint="$ds/templates/github/workflows/ の test-report.${lang/+/-}.yml と test-l3.${lang/+/-}.yml"
if [[ -e "$wf_dir/test-report.yml" ]]; then
  grep -qs "fr_trace.py" "$wf_dir/test-report.yml" \
    || todo+=("test-report.yml に「FR・受け入れシナリオごとのテストの有無」（python3 tools/fr_trace.py --summary \"\$GITHUB_STEP_SUMMARY\"）のジョブを足す（.claude/rules/testing.md §8。雛形: $tpl_hint の fr-trace ジョブ）")
  [[ -e "$wf_dir/test-l3.yml" ]] \
    || todo+=("test-report.yml を L0〜L2 だけにし、L3 を test-l3.yml に分ける（.claude/rules/testing.md §6.4。雛形: $tpl_hint）")
  for wf in test-report.yml test-l3.yml; do
    [[ -e "$wf_dir/$wf" ]] && ! grep -qs "actions/download-artifact" "$wf_dir/$wf" \
      && todo+=("$wf のテストの実行と Allure レポートを別のジョブに分ける（test が out/allure-results/ を artifact で渡し、report が受け取って作る。雛形: $tpl_hint）")
  done
elif [[ -n "$lang" ]] && ! grep -qs '"\.github/workflows/test-report\.yml"' "$target/dev-standards.config.json"; then
  todo+=("既存の CI のテストジョブの最後で out/allure-results/ を artifact「allure-results」として上げ、$ds/templates/github/allure-report-job.yml の report ジョブを足す（CI が既にあるので新しい workflow は置いていない。テストのジョブ名が test でなければ needs を合わせる）")
  todo+=("既存の CI の L0〜L2 のワークフローに「FR・受け入れシナリオごとのテストの有無」（python3 tools/fr_trace.py --summary \"\$GITHUB_STEP_SUMMARY\"）のジョブを足す（.claude/rules/testing.md §8。雛形: $tpl_hint の fr-trace ジョブ）")
  todo+=("既存の CI のテストを L0〜L2 だけにし、L3 は別のワークフローにする（.claude/rules/testing.md §6.4。雛形: $tpl_hint）")
fi
if [[ -n "$lang" && $had_config -eq 0 && $had_report -eq 0 && -e "$wf_dir/test-report.yml" ]]; then
  [[ $py_guessed -eq 0 ]] \
    || todo+=("dev-standards.config.json の python-install（${py_install}）がリポジトリに合っているか確かめる（pyproject.toml の optional-dependencies に dev が無いので推測した）。直したら bootstrap.sh --update を流す")
  todo+=("dev-standards.config.json の l3-paths を docs/testing/strategy.md の対応表と共通のコードに合わせ、L3 が使う secrets の名前を l3-secrets に書いて Settings に登録する。直したら bootstrap.sh --update を流す")
fi

# 5. コミット・PR の書き方（.claude/rules/git.md）
place "$ds/templates/github/pull_request_template.md" ".github/pull_request_template.md"

# 6. GitHub Actions の固定（actions.lock）
place "$ds/templates/github/dependabot.yml" ".github/dependabot.yml"

# 6b. 版（.claude/rules/versioning.md）：CHANGELOG は人が書き、版は release-please が上げる（版だけ。skip-changelog）
if [[ -e "$target/CHANGELOG.md" ]]; then
  log "そのまま: CHANGELOG.md（既にある）"
  grep -qs '^## \[Unreleased\]' "$target/CHANGELOG.md" \
    || todo+=("CHANGELOG.md を Keep a Changelog の形にする（先頭に ## [Unreleased]、版は ## [X.Y.Z] - YYYY-MM-DD。.claude/rules/versioning.md §2。雛形: $ds/templates/release-please/CHANGELOG.md）")
else
  place "$ds/templates/release-please/CHANGELOG.md" "CHANGELOG.md"
fi
if [[ -e "$target/release-please-config.json" || -e "$target/.release-please-manifest.json" ]]; then
  log "そのまま: release-please-config.json・.release-please-manifest.json（既にある）"
else
  # 言語の版のファイルから release-type と今の版を決める（Python は pyproject.toml、Node は package.json、他は VERSION）
  rp="$(python3 - "$target" "$lang" "$ds/templates/release-please/release-please-config.json" <<'PY_RP'
import json, os, re, subprocess, sys
target, lang, tpl = sys.argv[1:]
def py_version():
    try:
        import tomllib
        with open(os.path.join(target, "pyproject.toml"), "rb") as f:
            d = tomllib.load(f)
    except Exception:
        return None
    p = d.get("project", {})
    if "version" in p and "version" not in p.get("dynamic", []):
        return str(p["version"])
    return d.get("tool", {}).get("poetry", {}).get("version")
def node_version():
    try:
        with open(os.path.join(target, "package.json"), encoding="utf-8") as f:
            return json.load(f).get("version")
    except Exception:
        return None
pyv = py_version() if "python" in lang else None
nodev = node_version() if "node" in lang else None
cfg = json.load(open(tpl, encoding="utf-8"))
pkg = cfg["packages"]["."]
note = ""
if pyv:
    kind, ver = "python", pyv
    if nodev:
        pkg["extra-files"] = [{"type": "json", "path": "package.json", "jsonpath": "$.version"}]
        if nodev != pyv:
            note = f"package.json の version（{nodev}）が pyproject.toml（{pyv}）と違う"
elif nodev:
    kind, ver = "node", nodev
else:
    kind = "simple"
    pkg["version-file"] = "VERSION"
    vf = os.path.join(target, "VERSION")
    ver = open(vf, encoding="utf-8").read().strip() if os.path.exists(vf) else None
pkg["release-type"] = kind
semver = re.fullmatch(r"(\d+)\.(\d+)\.(\d+)", ver or "")
if not semver:
    if ver:
        note = f"今の版 {ver} が MAJOR.MINOR.PATCH の形でない"
    ver = "0.0.0"
init = ""
tag = subprocess.run(["git", "-C", target, "tag", "-l", f"v{ver}"], capture_output=True, text=True).stdout.strip() if ver != "0.0.0" else ""
if not tag:
    # 前のリリース（タグ v<版>）が見つからないと、release-please は initial-version（既定 1.0.0）を出す
    init = "0.1.0" if ver == "0.0.0" else f"{semver[1]}.{int(semver[2]) + 1}.0"
    pkg["initial-version"] = init
json.dump(cfg, open(os.path.join(target, "release-please-config.json"), "w", encoding="utf-8"), ensure_ascii=False, indent=2)
open(os.path.join(target, "release-please-config.json"), "a", encoding="utf-8").write("\n")
with open(os.path.join(target, ".release-please-manifest.json"), "w", encoding="utf-8") as f:
    f.write(json.dumps({".": ver}) + "\n")
print("\x1f".join([kind, ver, init, note]))
PY_RP
)"
  IFS=$'\x1f' read -r rp_type rp_ver rp_init rp_note <<<"$rp"
  log "置いた: release-please-config.json（release-type: $rp_type）・.release-please-manifest.json（$rp_ver）"
  if [[ "$rp_type" == simple && ! -e "$target/VERSION" ]]; then
    echo "$rp_ver" > "$target/VERSION"
    log "置いた: VERSION（$rp_ver。版の正本）"
  fi
  if [[ -n "$rp_init" ]]; then
    if [[ "$rp_ver" == 0.0.0 ]]; then
      todo+=("最初のリリースの版は release-please-config.json の initial-version（$rp_init）になる。違う版にしたいなら書き換える")
    else
      todo+=("タグ v$rp_ver が無いので、最初のリリースの版は release-please-config.json の initial-version（$rp_init）になる。$rp_ver を既に出しているなら、そのコミットにタグ v$rp_ver を付けて initial-version を消す")
    fi
  fi
  todo+=("版を出さないリポジトリ（デプロイで区切るサービスなど）なら、release-please-config.json・.release-please-manifest.json・.github/workflows/release-please.yml を消し、dev-standards.config.json の skip に .github/workflows/release-please.yml を足して、理由を README に書く（.claude/rules/versioning.md §3）")
  [[ -z "$rp_note" ]] || todo+=("${rp_note}。手でそろえる（以後は release-please が pyproject.toml の版に合わせて package.json も書き換える）")
  [[ "$rp_type" != simple || "$lang" == "" ]] \
    || todo+=("版の正本は VERSION にした（pyproject.toml・package.json に固定の version が無いため）。他のファイルに版の写しがあれば、release-please-config.json の extra-files に挙げ、写しの行に x-release-please-version を書く（.claude/rules/versioning.md §3）")
fi
if [[ $had_release -eq 0 && -e "$wf_dir/release-please.yml" ]]; then
  todo+=("Settings > Actions > General の「Allow GitHub Actions to create and approve pull requests」を有効にする（release-please がリリース PR を作るため）")
fi
# GitHub Actions の固定は、ワークフローを置き終えてから見る（6）
if [[ ! -f "$target/.github/workflows/actions.lock" ]] || [[ -n "$(cd "$target" && git status --porcelain -- .github/workflows 2>/dev/null)" ]]; then
  todo+=("gh actions-lock を実行して .github/workflows/actions.lock を作り直し、同じ PR でコミットする（gh extension install github/gh-actions-lock）")
fi

# 7. .gitignore と版の記録
if ! grep -qsxE '/?out/?' "$target/.gitignore"; then
  { [[ -s "$target/.gitignore" ]] && echo; echo '# dev-standards: テスト結果（Allure・JUnit）'; echo 'out/'; } >> "$target/.gitignore"
  log "追記: .gitignore（out/）"
fi
if [[ "$lang" == *python* ]] && ! grep -qsxE '/?mutants/?' "$target/.gitignore"; then
  { echo; echo '# dev-standards: mutmut の作業場所（ミューテーションテスト）'; echo 'mutants/'; } >> "$target/.gitignore"
  log "追記: .gitignore（mutants/）"
fi
if ! compgen -G "$target/tests/l[0-4]" >/dev/null || [[ ! -f "$target/docs/testing/strategy.md" ]]; then
  todo+=("テストを tests/l0〜l4 に置き、機能ごとの対応表を docs/testing/strategy.md に書く（.claude/rules/testing.md §6）")
fi
log "書いた: .dev-standards（$version）"

echo
echo "== 残りの手順 =="
if [[ ${#todo[@]} -eq 0 ]]; then
  echo "なし"
else
  for t in "${todo[@]}"; do echo "- $t"; done
fi
echo "- 変更をブランチにコミットして PR にする"
