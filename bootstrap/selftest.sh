#!/bin/bash
# dev-standards: bootstrap.sh と雛形（levels.py・allure_support.py・テストのワークフロー）を、試験用リポジトリに入れて確かめる。
#
#   bash bootstrap/selftest.sh
#
# 要るもの: specify（speckit/VERSION の版）、git、python3 と pytest・allure-pytest・PyYAML が入った環境。
# CI（.github/workflows/ci.yml の bootstrap ジョブ）と手元のどちらでも動く。失敗したら exit 1。
set -euo pipefail

ds="$(cd "$(dirname "$0")/.." && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
fails=0
ok() { echo "ok   - $*"; }
ng() { echo "FAIL - $*"; fails=$((fails + 1)); }
check() { local desc="$1"; shift; if "$@" >/dev/null 2>&1; then ok "$desc"; else ng "$desc"; fi; }

new_repo() {
  local dir="$work/$1"
  mkdir -p "$dir" && git -C "$dir" init -q
  echo "$dir"
}

# 1. Python のリポジトリ（pyproject の optional-dependencies に dev がある）
py="$(new_repo py)"
cat >"$py/pyproject.toml" <<'EOF'
[project]
name = "sample"
version = "0.0.0"
[project.optional-dependencies]
dev = ["pytest"]
EOF
mkdir -p "$py/tests/l0" "$py/tests/l3" "$py/tests/old"
cat >"$py/tests/l0/test_policy_check.py" <<'EOF'
import pytest


def test_l0():
    """[001-x/FR-001] L0 のテスト"""


@pytest.mark.ac
def test_ac():
    """[001-x/FR-002] US1/AC1 受け入れシナリオ"""


@pytest.mark.manual
def test_manual():
    """[001-x/FR-003] 人が流すテスト"""
EOF
cat >"$py/tests/l3/test_policy_remote.py" <<'EOF'
def test_l3():
    """[001-x/FR-004] L3 のテスト"""
EOF
cat >"$py/tests/old/test_legacy.py" <<'EOF'
def test_old():
    pass
EOF

bash "$ds/bootstrap/bootstrap.sh" "$py" >"$work/py.log" 2>&1 || { cat "$work/py.log"; ng "bootstrap.sh（Python）が終了コード 0 で終わる"; }
for f in .specify .dev-standards allurerc.mjs tests/allure_support.py tests/levels.py tests/conftest.py tools/fr_trace.py \
  .github/workflows/test-report.yml .github/workflows/test-l3.yml .github/workflows/pr-title.yml \
  .github/workflows/verify-lockfile.yml .github/dependabot.yml .github/pull_request_template.md; do
  check "置かれる: $f" test -e "$py/$f"
done
check ".dev-standards に VERSION の版が書かれる" grep -qx "version: $(cat "$ds/VERSION")" "$py/.dev-standards"
check ".gitignore に out/ が入る" grep -qx "out/" "$py/.gitignore"
check "依存は .[dev] で入れる" grep -q 'pip install -e ".\[dev\]" allure-pytest' "$py/.github/workflows/test-report.yml"
check "ac marker の登録を残りの手順に出さない" bash -c "! grep -q 'markers に ac' '$work/py.log'"

# ワークフローが YAML として読め、§6.4 の形になっている
python3 - "$py/.github/workflows" <<'PY' && ok "test-report.yml・test-l3.yml が §6.4 の形" || ng "test-report.yml・test-l3.yml が §6.4 の形"
import sys, yaml
d = sys.argv[1]
r = yaml.safe_load(open(f"{d}/test-report.yml"))
l3 = yaml.safe_load(open(f"{d}/test-l3.yml"))
on_r, on_l3 = r[True], l3[True]  # YAML 1.1 では on: が True になる
run_r = "\n".join(s.get("run", "") for s in r["jobs"]["test"]["steps"])
job = l3["jobs"]["test"]
run_l3 = "\n".join(s.get("run", "") for s in job["steps"])
assert 'pytest -m "not l3 and not l4"' in run_r, "L0〜L2 だけ"
assert "schedule" not in on_r
assert on_l3["pull_request"]["paths"], "PR は paths で絞る"
assert on_l3["push"]["branches"] == ["main"]
assert on_l3["schedule"] and "workflow_dispatch" in on_l3
assert "dependabot[bot]" in job["if"] and "head.repo.full_name" in job["if"] and "event_name != 'pull_request'" in job["if"]
assert "pytest -m l3" in run_l3 and "[ $? -eq 5 ]" in run_l3, "テストが無くても緑"
assert "fr_trace.py" not in run_r, "fr_trace はテストのジョブに入れない"
assert "python3 tools/fr_trace.py" in "\n".join(s.get("run", "") for s in r["jobs"]["fr-trace"]["steps"]), "FR・受け入れシナリオごとのテストの有無（testing.md §8）"
# テストの実行と Allure レポートを別のジョブに分ける（test が artifact で渡し、report が受け取る）
for w in (r, l3):
    assert "allure generate" not in "\n".join(s.get("run", "") for s in w["jobs"]["test"]["steps"]), "テストのジョブでレポートを作らない"
    up = [s for s in w["jobs"]["test"]["steps"] if s.get("uses", "").startswith("actions/upload-artifact@")]
    assert up and up[0]["with"]["name"] == "allure-results" and up[0]["if"] == "always()"
    rep = w["jobs"]["report"]
    assert rep["needs"] == "test" and rep["if"] == "always() && needs.test.result != 'skipped'"
    steps = rep["steps"]
    dl = [s for s in steps if s.get("uses", "").startswith("actions/download-artifact@")]
    assert dl and dl[0]["with"]["name"] == "allure-results"
    assert any(s.get("with", {}).get("sparse-checkout") == "allurerc.mjs" for s in steps), "allurerc.mjs を読む"
    assert any("allure@" in s.get("run", "") and "generate" in s.get("run", "") for s in steps)
assert "__" not in open(f"{d}/test-report.yml").read() + open(f"{d}/test-l3.yml").read(), "置き換え漏れ"
PY

# pytest（levels.py・allure_support.py）
pytest_in() { (cd "$py" && python3 -m pytest -p no:cacheprovider "$@"); }
out="$(pytest_in -q -rs -m "not l3 and not l4" --strict-markers --alluredir=out/allure-results --junitxml=out/junit.xml 2>&1 || true)"
check "L0〜L2 の実行で L3 が外れ、置き場所未定のテストは流れる" grep -qE "3 passed, 1 skipped, 1 deselected" <<<"$out"
check "manual は理由付きで skip" grep -q "manual: RUN_MANUAL=1" <<<"$out"
check "--strict-markers でも ac で落ちない" bash -c "! grep -q \"'ac' not found\" <<<\"\$1\"" _ "$out"
check "JUnit XML に docstring 1行目の title が出る" grep -q 'name="title" value="\[001-x/FR-001\] L0 のテスト"' "$py/out/junit.xml"
check "Allure の結果が出る" compgen -G "$py/out/allure-results/*-result.json"

# FR・受け入れシナリオごとのテストの有無（tools/fr_trace.py。testing.md §8）
trace() { (cd "$py" && python3 -I tools/fr_trace.py "$@"); }
mkdir -p "$py/specs/001-x"
# spec_x <Status> <US1 のシナリオ数> <FR...>
spec_x() {
  printf '# x\n\n**Status**: %s\n\n### User Story 1 - x (Priority: P1)\n\n**Acceptance Scenarios**:\n\n' "$1"
  for ((i = 1; i <= $2; i++)); do echo "$i. **Given** x, **When** y, **Then** z"; done
  printf '\n---\n\n## Requirements\n\n'; shift 2; for fr in "$@"; do echo "- **$fr**: System MUST x"; done
}
spec_x Implemented 1 FR-001 FR-002 FR-003 FR-004 >"$py/specs/001-x/spec.md"
rc=0; trace >"$work/trace1.log" 2>&1 || rc=$?
check "fr_trace: すべての FR・AC にテストがあれば Implemented でも緑（manual・L3 も数える）" test "$rc" = 0
check "fr_trace: テストのあるレベルを出す" bash -c "grep -q '| FR-001 | ✅ あり | l0 |' '$work/trace1.log' && grep -q '| FR-004 | ✅ あり | l3 |' '$work/trace1.log' && grep -q '| US1/AC1 | ✅ あり | l0 |' '$work/trace1.log'"
spec_x Implemented 1 FR-001 FR-002 FR-003 FR-004 FR-005 >"$py/specs/001-x/spec.md"
rc=0; trace >"$work/trace2.log" 2>&1 || rc=$?
check "fr_trace: Implemented でテストの無い FR があると終了コード 1" bash -c "[[ $rc -eq 1 ]] && grep -q '| FR-005 | ❌ なし' '$work/trace2.log'"
spec_x Implemented 2 FR-001 FR-002 FR-003 FR-004 >"$py/specs/001-x/spec.md"
rc=0; trace >"$work/trace2b.log" 2>&1 || rc=$?
check "fr_trace: Implemented でテストの無い AC があると終了コード 1" bash -c "[[ $rc -eq 1 ]] && grep -q '| US1/AC2 | ❌ なし' '$work/trace2b.log'"
spec_x Draft 2 FR-001 FR-002 FR-003 FR-004 FR-005 >"$py/specs/001-x/spec.md"
rc=0; trace --summary "$work/summary.md" >/dev/null 2>&1 || rc=$?
check "fr_trace: Draft なら表に出すだけで緑（--summary に書く）" bash -c "[[ $rc -eq 0 ]] && grep -q 'FR・受け入れシナリオごとのテスト' '$work/summary.md'"
spec_x Implemented 1 FR-001 FR-002 FR-003 FR-004 >"$py/specs/001-x/spec.md"
printf 'def test_typo():\n    """[001-x/FR-099] 打ち間違い"""\n\ndef test_typo_ac():\n    """[001-x/FR-002] US1/AC9 打ち間違い"""\n' >"$py/tests/l0/test_typo.py"
rc=0; trace >"$work/trace3.log" 2>&1 || rc=$?
check "fr_trace: 存在しない FR・AC を指すタグで終了コード 1" bash -c "[[ $rc -eq 1 ]] && grep -q 'FR-099' '$work/trace3.log' && grep -q 'US1/AC9' '$work/trace3.log'"
rm -f "$py/tests/l0/test_typo.py"
out="$(RUN_MANUAL=1 pytest_in -q -m l0 2>&1 || true)"
check "RUN_MANUAL=1 で manual が動く" grep -q "3 passed" <<<"$out"
out="$(pytest_in -q -m l3 2>&1 || true)"
check "-m l3 で L3 だけ動く" grep -qE "1 passed, 4 deselected" <<<"$out"
rc=0; pytest_in -q --require-level >"$work/req.log" 2>&1 || rc=$?
check "--require-level で置き場所の外のテストが収集エラー" bash -c "[[ $rc -ne 0 ]] && grep -q 'tests/old/test_legacy.py' '$work/req.log'"

# --update をもう一度：上書きせず、preset の追記は1回だけ
cp "$py/.github/workflows/test-report.yml" "$work/before.yml"
bash "$ds/bootstrap/bootstrap.sh" --update "$py" >"$work/py2.log" 2>&1 || { cat "$work/py2.log"; ng "bootstrap.sh --update が終了コード 0 で終わる"; }
check "--update で test-report.yml を上書きしない" cmp -s "$work/before.yml" "$py/.github/workflows/test-report.yml"
n="$(grep -c "## 追加の規則：テストの置き場所" "$py/.claude/skills/speckit-tasks/SKILL.md" || true)"
check "preset の追記は1回だけ（$n 回）" test "$n" = 1
n="$(grep -c "tests.levels" "$py/tests/conftest.py" || true)"
check "conftest.py の追記は1回だけ（$n 回）" test "$n" = 1
n="$(grep -c "## 追加の規則：FR・受け入れシナリオごとのテスト" "$py/.claude/skills/speckit-converge/SKILL.md" || true)"
check "converge への preset の追記は1回だけ（$n 回）" test "$n" = 1

# ミューテーションテスト（testing.md §10）：mutation.yml・tools/mutation_gate.py
check "置かれる: tools/mutation_gate.py" test -e "$py/tools/mutation_gate.py"
check "置かれる: .github/workflows/mutation.yml" test -e "$py/.github/workflows/mutation.yml"
check ".gitignore に mutants/ が入る" grep -qx "mutants/" "$py/.gitignore"
check "[tool.mutmut] を足す手順を出す" grep -q "\[tool.mutmut\]" "$work/py.log"
python3 - "$py/.github/workflows/mutation.yml" <<'PY' && ok "mutation.yml が §10 の形" || ng "mutation.yml が §10 の形"
import sys, yaml
text = open(sys.argv[1]).read()
w = yaml.safe_load(text)
on = w[True]
assert "pull_request" in on and on["push"]["branches"] == ["main"] and on["schedule"] and "workflow_dispatch" in on
job = w["jobs"]["mutmut"]
runs = "\n".join(s.get("run", "") for s in job["steps"])
assert "mutmut run" in runs and "tools/mutation_gate.py --mutmut" in runs
assert "stryker" not in w["jobs"], "Python だけのリポジトリに Stryker は置かない"
restore = [s for s in job["steps"] if "cache/restore" in s.get("uses", "")][0]
assert "schedule" not in restore["if"] and "push" in restore["if"], "定期実行では前回の結果を戻さない"
assert "__" not in text, "置き換え漏れ"
PY

# 判定：変更したコードの生き残りだけで落とす（StrykerJS の JSON を模したもの）
gate="$(new_repo gate)"
mkdir -p "$gate/src" && printf 'a\nb\nc\nd\n' >"$gate/src/x.ts"
git -C "$gate" add -A && git -C "$gate" -c user.email=t@example.com -c user.name=t commit -qm base
gate_base="$(git -C "$gate" rev-parse --abbrev-ref HEAD)"
git -C "$gate" checkout -qb feat && printf 'a\nb\nC\nd\n' >"$gate/src/x.ts"
git -C "$gate" -c user.email=t@example.com -c user.name=t commit -qam change
python3 - "$gate/mutation.json" <<'PY'
import json, sys
def m(i, line, status, reason=None):
    d = {"id": str(i), "mutatorName": "ArithmeticOperator", "replacement": "a - 1", "status": status,
         "location": {"start": {"line": line, "column": 1}, "end": {"line": line, "column": 2}}}
    if reason:
        d["statusReason"] = reason
    return d
json.dump({"schemaVersion": "1.0", "thresholds": {"high": 80, "low": 60}, "files": {"src/x.ts": {"language": "typescript", "source": "",
  "mutants": [m(1, 1, "Survived"), m(2, 3, "Survived"), m(3, 3, "Killed"), m(4, 3, "Ignored", "等価")]}}}, open(sys.argv[1], "w"))
PY
rc=0; (cd "$gate" && python3 -I "$py/tools/mutation_gate.py" --stryker mutation.json --base "$gate_base" --summary "$work/msum.md") >"$work/gate1.log" 2>&1 || rc=$?
check "mutation_gate: 変更した行の生き残りで終了コード 1（変えていない行の生き残りは数えない）" \
  bash -c "[[ $rc -eq 1 ]] && grep -q '生き残り：1 件' '$work/gate1.log' && grep -q '| ❌ Survived | src/x.ts | 3 |' '$work/gate1.log' && ! grep -q '| src/x.ts | 1 |' '$work/gate1.log'"
check "mutation_gate: 除外は理由付きで表に出す" grep -q '| ⚪ 除外 | src/x.ts | 3 | ArithmeticOperator | 等価 |' "$work/msum.md"
rc=0; (cd "$gate" && python3 -I "$py/tools/mutation_gate.py" --stryker mutation.json --base "") >"$work/gate2.log" 2>&1 || rc=$?
check "mutation_gate: 比較元が無ければ全体の表だけで終了コード 0" bash -c "[[ $rc -eq 0 ]] && grep -q '| src/x.ts | 1 |' '$work/gate2.log'"

# mutmut を実際に流す（入っていれば。CI では入れる）
if command -v mutmut >/dev/null 2>&1; then
  mm="$(new_repo mm)"
  mkdir -p "$mm/src/calc" "$mm/tests/l0" "$mm/tests/l3"
  : >"$mm/src/calc/__init__.py"
  printf 'def double(x):\n    return x * 2\n\n\nclass Cart:\n    def count(self, items):\n        return len(items)\n' >"$mm/src/calc/core.py"
  printf 'from calc.core import double\n\n\ndef test_double():\n    """[001-x/FR-001] double"""\n    assert double(3) == 6\n' >"$mm/tests/l0/test_core.py"
  printf 'def test_ext():\n    assert False  # L3 は殺す側に入らない\n' >"$mm/tests/l3/test_ext.py"
  cp "$ds/templates/python/levels.py" "$mm/tests/" && : >"$mm/tests/__init__.py" && echo 'pytest_plugins = ["tests.levels"]' >"$mm/tests/conftest.py"
  cat >"$mm/pyproject.toml" <<'EOF'
[project]
name = "calc"
version = "0.0.0"
[tool.mutmut]
source_paths = ["src/"]
pytest_add_cli_args = ["-m", "not l3 and not l4"]
[tool.pytest.ini_options]
pythonpath = ["src", "."]
testpaths = ["tests"]
EOF
  printf 'mutants/\nout/\n__pycache__/\n' >"$mm/.gitignore"
  git -C "$mm" add -A && git -C "$mm" -c user.email=t@example.com -c user.name=t commit -qm base
  mm_base="$(git -C "$mm" rev-parse --abbrev-ref HEAD)"
  git -C "$mm" checkout -qb feat && sed -i 's/return len(items)/return len(items) + 0/' "$mm/src/calc/core.py"
  git -C "$mm" -c user.email=t@example.com -c user.name=t commit -qam change
  (cd "$mm" && mutmut run) >"$work/mutmut.log" 2>&1 || { tail -20 "$work/mutmut.log"; ng "mutmut run が終了コード 0 で終わる"; }
  rc=0; (cd "$mm" && python3 -I "$py/tools/mutation_gate.py" --mutmut --base "$mm_base") >"$work/gate3.log" 2>&1 || rc=$?
  check "mutation_gate（mutmut）: 変えたメソッドのテストの無いミュータントで終了コード 1、変えていない関数は数えない" \
    bash -c "[[ $rc -eq 1 ]] && grep -q 'xǁCartǁcount' '$work/gate3.log' && ! grep -q '❌.*x_double' '$work/gate3.log'"
  check "mutation_gate（mutmut）: 生き残りの差分と件数を out/mutation/ に出す" \
    bash -c "grep -q '^-' '$mm/out/mutation/survivors.md' && test -s '$mm/out/mutation/mutmut-cicd-stats.json'"
else
  echo "skip - mutmut が無いので mutmut を流す確認は省く（CI では入れる）"
fi

# 版（.claude/rules/versioning.md）：CHANGELOG と release-please の雛形
for f in CHANGELOG.md release-please-config.json .release-please-manifest.json .github/workflows/release-please.yml; do
  check "置かれる: $f" test -e "$py/$f"
done
python3 - "$py" <<'PY' && ok "release-please の設定が versioning.md §3 の形（Python は pyproject.toml、タグが無ければ initial-version）" || ng "release-please の設定が versioning.md §3 の形（Python は pyproject.toml、タグが無ければ initial-version）"
import json, sys, yaml
d = sys.argv[1]
c = json.load(open(f"{d}/release-please-config.json"))
p = c["packages"]["."]
assert c["include-component-in-tag"] is False
assert p["release-type"] == "python" and p["skip-changelog"] is True and p["bump-minor-pre-major"] is True
assert "version-file" not in p and "extra-files" not in p
assert p["initial-version"] == "0.1.0", "タグ v0.0.0 は探さず 0.1.0 から"
assert json.load(open(f"{d}/.release-please-manifest.json")) == {".": "0.0.0"}
w = yaml.safe_load(open(f"{d}/.github/workflows/release-please.yml"))
assert w[True]["push"]["branches"] == ["main"]
st = w["jobs"]["release-please"]["steps"][0]
assert st["uses"].startswith("googleapis/release-please-action@v") and st["with"]["manifest-file"] == ".release-please-manifest.json"
assert "## [Unreleased]" in open(f"{d}/CHANGELOG.md").read()
PY
check "Actions に PR の作成を許す手順を出す" grep -q "Allow GitHub Actions to create and approve pull requests" "$work/py.log"
check "--update で release-please の設定を上書きしない" grep -qx '{".": "0.0.0"}' "$py/.release-please-manifest.json"

# 版の決め方：package.json の版・付いているタグ・版のファイルが無いリポジトリ
nd="$(new_repo node)"
echo '{"name":"sample","private":true,"version":"1.4.2"}' >"$nd/package.json"
git -C "$nd" -c user.email=t@example.com -c user.name=t commit -q --allow-empty -m init && git -C "$nd" tag v1.4.2
bash "$ds/bootstrap/bootstrap.sh" "$nd" >"$work/nd.log" 2>&1 || { cat "$work/nd.log"; ng "bootstrap.sh（Node）が終了コード 0 で終わる"; }
python3 - "$nd" <<'PY' && ok "Node：release-type node、版は package.json、タグ v1.4.2 があれば initial-version を入れない" || ng "Node：release-type node、版は package.json、タグ v1.4.2 があれば initial-version を入れない"
import json, sys
d = sys.argv[1]
p = json.load(open(f"{d}/release-please-config.json"))["packages"]["."]
assert p["release-type"] == "node" and "initial-version" not in p
assert json.load(open(f"{d}/.release-please-manifest.json")) == {".": "1.4.2"}
PY
sx="$(new_repo simple)"
bash "$ds/bootstrap/bootstrap.sh" "$sx" >"$work/sx.log" 2>&1 || { cat "$work/sx.log"; ng "bootstrap.sh（言語なし）が終了コード 0 で終わる"; }
check "言語なし：release-type simple で VERSION を正本として置く" \
  bash -c "grep -q '\"release-type\": \"simple\"' '$sx/release-please-config.json' && grep -q '\"version-file\": \"VERSION\"' '$sx/release-please-config.json' && grep -qx 0.0.0 '$sx/VERSION'"
untag="$(new_repo untag)"
printf '[project]\nname = "u"\nversion = "0.3.0"\n' >"$untag/pyproject.toml"
bash "$ds/bootstrap/bootstrap.sh" "$untag" >"$work/untag.log" 2>&1 || { cat "$work/untag.log"; ng "bootstrap.sh（タグの無い版）が終了コード 0 で終わる"; }
check "タグの無い版：initial-version を次の MINOR（0.4.0）にし、手順を出す" \
  bash -c "grep -q '\"initial-version\": \"0.4.0\"' '$untag/release-please-config.json' && grep -q 'タグ v0.3.0 が無い' '$work/untag.log'"
oldcl="$(new_repo oldcl)"
printf '# 変更履歴\n\n## v0.1.0\n' >"$oldcl/CHANGELOG.md"
bash "$ds/bootstrap/bootstrap.sh" "$oldcl" >"$work/oldcl.log" 2>&1 || { cat "$work/oldcl.log"; ng "bootstrap.sh（既存の CHANGELOG）が終了コード 0 で終わる"; }
check "既存の CHANGELOG.md は上書きせず、Keep a Changelog にする手順を出す" \
  bash -c "grep -qx '## v0.1.0' '$oldcl/CHANGELOG.md' && grep -q 'CHANGELOG.md を Keep a Changelog の形にする' '$work/oldcl.log'"

# 2. requirements.txt だけの Python リポジトリ：依存の入れ方を合わせ、確かめる手順を出す
rq="$(new_repo req)"
echo "requests" >"$rq/requirements.txt"
bash "$ds/bootstrap/bootstrap.sh" "$rq" >"$work/rq.log" 2>&1 || { cat "$work/rq.log"; ng "bootstrap.sh（requirements.txt）が終了コード 0 で終わる"; }
check "requirements.txt から依存を入れる" grep -q "pip install -r requirements.txt pytest allure-pytest" "$rq/.github/workflows/test-report.yml"
check "依存の入れ方を確かめる手順を出す" grep -q "python-install（pip install -r requirements.txt" "$work/rq.log"

# 3. Python と Node が両方あるリポジトリ：pytest も CI に入る
both="$(new_repo both)"
cp "$py/pyproject.toml" "$both/"
echo '{"name":"sample","private":true}' >"$both/package.json"
bash "$ds/bootstrap/bootstrap.sh" "$both" >"$work/both.log" 2>&1 || { cat "$work/both.log"; ng "bootstrap.sh（Python＋Node）が終了コード 0 で終わる"; }
for wf in test-report test-l3; do
  check "Python＋Node の $wf.yml に pytest と Vitest が入る" \
    bash -c "grep -q 'pytest -m' '$both/.github/workflows/$wf.yml' && grep -q 'npx vitest run' '$both/.github/workflows/$wf.yml'"
done
check "Python＋Node の mutation.yml に mutmut と StrykerJS が入る" \
  bash -c "grep -q 'mutmut run' '$both/.github/workflows/mutation.yml' && grep -q 'npx stryker run' '$both/.github/workflows/mutation.yml'"
for f in stryker.config.json vitest.mutation.config.ts; do
  check "Node があれば置かれる: $f" test -e "$both/$f"
done

# 4. 既存の test-report.yml がある（0.1.0 で入れた）リポジトリ：L3 を分ける手順を出す
old="$(new_repo old)"
cp "$py/pyproject.toml" "$old/"
mkdir -p "$old/.github/workflows" && echo "name: test-report" >"$old/.github/workflows/test-report.yml"
bash "$ds/bootstrap/bootstrap.sh" "$old" >"$work/old.log" 2>&1 || { cat "$work/old.log"; ng "bootstrap.sh（既存の test-report.yml）が終了コード 0 で終わる"; }
check "既存の test-report.yml は上書きしない" grep -qx "name: test-report" "$old/.github/workflows/test-report.yml"
check "L3 を test-l3.yml に分ける手順を出す" grep -q "L3 を test-l3.yml に分ける" "$work/old.log"
check "既存の test-report.yml に FR ごとのテストの有無を足す手順を出す" grep -q "FR・受け入れシナリオごとのテストの有無" "$work/old.log"
check "既存の test-report.yml のテストとレポートを分ける手順を出す" grep -q "test-report.yml のテストの実行と Allure レポートを別のジョブに分ける" "$work/old.log"

# 5. --update で入れ済みの CI を新しい版に置き換える（bootstrap/ci_files.py）
commit_all() { git -C "$1" add -A && git -C "$1" -c user.email=t@example.com -c user.name=t commit -qm "${2:-c}"; }
wf=.github/workflows
# 新しい版の dev-standards を模す：雛形を1行変えた写し
dsn="$work/dsn" && mkdir "$dsn" && cp -r "$ds/bootstrap" "$ds/templates" "$ds/speckit" "$ds/VERSION" "$dsn/"
for f in test-report.python test-l3.python mutation.python pr-title release-please; do echo "# NEW" >>"$dsn/templates/github/workflows/$f.yml"; done
echo "# NEW" >>"$dsn/templates/tools/fr_trace.py"

up="$(new_repo up)"
cp "$py/pyproject.toml" "$up/"
bash "$ds/bootstrap/bootstrap.sh" "$up" >"$work/up1.log" 2>&1 || { cat "$work/up1.log"; ng "bootstrap.sh（置き換えの準備）が終了コード 0 で終わる"; }
check "設定ファイルに Python の値だけを書く" python3 -c 'import json,sys; assert list(json.load(open(sys.argv[1]))) == ["python-version","python-install","l3-paths","l3-secrets","skip"]' "$up/dev-standards.config.json"
# リポジトリごとの値を設定に書き、Dependabot がアクションの版を上げ、mutation.yml には手を入れ、release-please.yml は要らないので消す
python3 - "$up/dev-standards.config.json" <<'PY'
import json, sys
c = json.load(open(sys.argv[1]))
c.update({"python-version": "3.13", "python-install": "pip install uv\nuv sync --all-extras", "l3-paths": ["src/slack/**"],
          "l3-secrets": ["SLACK_TEST_TOKEN"], "skip": [".github/workflows/release-please.yml"]})
json.dump(c, open(sys.argv[1], "w"), ensure_ascii=False, indent=2)
PY
cp "$up/dev-standards.config.json" "$work/up-config.json"
sed -i 's/actions\/checkout@v[0-9.]*/actions\/checkout@v99.0.0/' "$up/$wf/test-report.yml"
echo "# 手を入れた" >>"$up/$wf/mutation.yml"
rm "$up/$wf/release-please.yml"
commit_all "$up"
bash "$dsn/bootstrap/bootstrap.sh" "$up" >"$work/up2.log" 2>&1 || ng "bootstrap.sh（--update なし）が終了コード 0 で終わる"
check "--update を付けなければ置き換えない" bash -c "! grep -rq '# NEW' '$up/$wf' '$up/tools'"
bash "$dsn/bootstrap/bootstrap.sh" --update "$up" >"$work/up3.log" 2>&1 || { cat "$work/up3.log"; ng "bootstrap.sh --update（新しい版）が終了コード 0 で終わる"; }
for f in $wf/test-report.yml $wf/test-l3.yml $wf/pr-title.yml tools/fr_trace.py; do
  check "--update で新しい版に置き換える: $f" grep -qx "# NEW" "$up/$f"
done
check "設定ファイルは上書きしない" cmp -s "$work/up-config.json" "$up/dev-standards.config.json"
python3 - "$up/$wf" <<'PY' && ok "置き換えても設定の値が入る（依存・版・L3 の paths と secrets）" || ng "置き換えても設定の値が入る（依存・版・L3 の paths と secrets）"
import sys, yaml
r, l3 = (yaml.safe_load(open(f"{sys.argv[1]}/{n}.yml")) for n in ("test-report", "test-l3"))
for w in (r, l3):
    steps = w["jobs"]["test"]["steps"]
    assert [s["run"] for s in steps if s.get("name") == "依存を入れる"] == ["pip install uv\nuv sync --all-extras\n"]
    assert [s["with"]["python-version"] for s in steps if "setup-python" in s.get("uses", "")] == ["3.13"]
assert l3[True]["pull_request"]["paths"] == ["src/slack/**"]
assert l3["jobs"]["test"]["env"] == {"SLACK_TEST_TOKEN": "${{ secrets.SLACK_TEST_TOKEN }}"}
PY
check "Dependabot が上げたアクションの版は戻さない" grep -q "actions/checkout@v99.0.0" "$up/$wf/test-report.yml"
check "手を入れたファイルは上書きせず、手順を出す" \
  bash -c "grep -qx '# 手を入れた' '$up/$wf/mutation.yml' && ! grep -qx '# NEW' '$up/$wf/mutation.yml' && grep -q 'mutation.yml は手を入れてある' '$work/up3.log'"
check "skip に書いたファイルは置き直さない" test ! -e "$up/$wf/release-please.yml"
commit_all "$up"
bash "$dsn/bootstrap/bootstrap.sh" --update "$up" >"$work/up4.log" 2>&1 || ng "bootstrap.sh --update（2回目）が終了コード 0 で終わる"
check "同じ版で --update をもう一度流しても CI は変わらない" test -z "$(git -C "$up" status --porcelain -- .github tools tests dev-standards.config.json .dev-standards)"

# 記録の無い版（0.6.0 まで）で入れたリポジトリ：今の CI の値を設定に写してから置き換える
v6="$(new_repo v6)"
cp "$py/pyproject.toml" "$v6/" && echo '{"name":"s","private":true}' >"$v6/package.json" && mkdir -p "$v6/$wf"
printf 'version: 0.6.0\nspeckit: x\n' >"$v6/.dev-standards"
cat >"$v6/$wf/test-report.yml" <<'EOF'
# dev-standards: 前の版
name: test-report
jobs:
  test:
    steps:
      - uses: actions/setup-python@v7.1.0
        with:
          python-version: "3.11"
      - uses: actions/setup-node@v7.1.0
        with:
          node-version: 20
      - name: 依存を入れる
        run: |
          pip install -r dev.txt
          npm ci --ignore-scripts
      - name: 独自の手順
        run: echo own
EOF
cat >"$v6/$wf/test-l3.yml" <<'EOF'
# dev-standards: 前の版
on:
  pull_request:
    paths:
      # 説明
      - "src/a/**"
      - ".github/workflows/test-l3.yml"
  push:
jobs:
  test:
    env:
      A_TOKEN: ${{ secrets.A_TOKEN }}
EOF
printf 'name: pr-title\n' >"$v6/$wf/pr-title.yml"
bash "$ds/bootstrap/bootstrap.sh" --update "$v6" >"$work/v6a.log" 2>&1 || { cat "$work/v6a.log"; ng "bootstrap.sh --update（0.6.0、未コミット）が終了コード 0 で終わる"; }
check "記録の無いファイルは、コミットしていなければ置き換えない" \
  bash -c "grep -q '独自の手順' '$v6/$wf/test-report.yml' && grep -q 'test-report.yml をコミットしてから' '$work/v6a.log'"
v6b="$work/v6b" && cp -r "$v6" "$v6b"
commit_all "$v6"
bash "$ds/bootstrap/bootstrap.sh" --update "$v6" >"$work/v6b.log" 2>&1 || { cat "$work/v6b.log"; ng "bootstrap.sh --update（0.6.0）が終了コード 0 で終わる"; }
check "記録の無いファイルも、コミット済みなら新しい版に置き換え、差分を確かめる手順を出す" \
  bash -c "grep -q 'fr-trace:' '$v6/$wf/test-report.yml' && grep -q '前の版の記録が無いまま置き換えた.*test-report.yml' '$work/v6b.log'"
check "dev-standards のものでないファイルは置き換えない" grep -qx "name: pr-title" "$v6/$wf/pr-title.yml"
python3 - "$v6" <<'PY' && ok "今の CI の値を設定に写す" || ng "今の CI の値を設定に写す"
import json, sys, yaml
c = json.load(open(f"{sys.argv[1]}/dev-standards.config.json"))
assert c == {"python-version": "3.11", "python-install": "pip install -r dev.txt", "node-version": "20", "node-install": "npm ci --ignore-scripts",
             "l3-paths": ["src/a/**", ".github/workflows/test-l3.yml"], "l3-secrets": ["A_TOKEN"], "skip": []}, c
for n in ("test-report", "test-l3", "mutation"):
    text = open(f"{sys.argv[1]}/.github/workflows/{n}.yml").read()
    yaml.safe_load(text)
    assert "pip install -r dev.txt" in text and "npm ci --ignore-scripts" in text and "__" not in text, n
PY
# 先に skip だけを書いておいても、ほかの値は今の CI のものを保つ
echo '{"skip": [".github/workflows/release-please.yml"]}' >"$v6b/dev-standards.config.json"
rm -f "$v6b/$wf/release-please.yml" && commit_all "$v6b"
python3 "$ds/bootstrap/ci_files.py" "$v6b" --lang python+node --python-install X --update >"$work/v6c.log" 2>&1 || ng "ci_files.py（skip だけの設定）が終了コード 0 で終わる"
check "設定に無い項目は、今の CI の値のままにする" \
  bash -c "grep -q 'pip install -r dev.txt' '$v6b/$wf/test-report.yml' && grep -q 'fr-trace:' '$v6b/$wf/test-report.yml' && grep -q 'src/a/' '$v6b/$wf/test-l3.yml' && [[ ! -e '$v6b/$wf/release-please.yml' ]]"
# 設定の打ち間違いは、黙って無視せず止める
for bad in '{"python-instal": "x"}' '{"l3-paths": "src/**"}' '{'; do
  echo "$bad" >"$up/dev-standards.config.json"
  rc=0; bash "$ds/bootstrap/bootstrap.sh" --update "$up" >"$work/bad.log" 2>&1 || rc=$?
  check "設定の誤りで止まる: $bad" bash -c "[[ $rc -ne 0 ]] && grep -q 'dev-standards.config.json' '$work/bad.log'"
done

echo
if [[ $fails -gt 0 ]]; then
  echo "失敗: $fails 件"
  exit 1
fi
echo "すべて通りました"
