#!/usr/bin/env python3
"""dev-standards: 製品リポジトリの CI のファイルを置き、--update では新しい版に置き換える（bootstrap.sh が呼ぶ）。

    python3 bootstrap/ci_files.py <製品リポジトリ> --lang <python|node|python+node|""> [--python-install <推測したコマンド>] [--update]

- リポジトリごとに違う値は dev-standards.config.json（製品リポジトリの直下）に分ける。無いときだけ作り、以後は書き換えない。
- 置いたファイルのハッシュを .dev-standards に記録する。--update では、記録と同じ（＝手を入れていない）ファイルだけを置き換える。
  手を入れたファイルと、dev-standards のものでないファイルは上書きしない。
- 記録の無い（0.6.0 までに置いた）ファイルは、git にコミット済みなら置き換え、差分を確かめる手順を出す。
- `uses:` の版は、Dependabot が製品リポジトリで上げるので、手を入れたとはみなさず、新しい方を残す。

標準ライブラリだけで動く（Python 3.9 以上）。標準出力の行頭が「LOG」ならログ、「TODO」なら残りの手順。
"""

from __future__ import annotations

import argparse
import hashlib
import json
import re
import subprocess
import sys
from pathlib import Path

DS = Path(__file__).resolve().parent.parent
WF = ".github/workflows/"
CONFIG = "dev-standards.config.json"
RECORD = ".dev-standards"
USES = re.compile(r"^(\s*(?:- )?uses:\s*)([\w./-]+)@(\S+)", re.M)
NODE_COMMAND = re.compile(r"(npm|npx|pnpm|yarn|corepack)\b")
DEFAULTS = {
    "python-version": "3.12",
    "python-install": "",
    "node-version": "22",
    "node-install": "npm ci",
    "l3-paths": ["tests/l3/**", WF + "test-l3.yml"],
    "l3-secrets": [],
    "skip": [],
}


def log(msg: str) -> None:
    print(f"LOG\t{msg}")


def todo(msg: str) -> None:
    print(f"TODO\t{msg}")


def read(path: Path) -> str:
    return path.read_bytes().decode("utf-8").replace("\r\n", "\n")


def digest(text: str) -> str:
    """手を入れたかを見るためのハッシュ。uses: の版は含めない。"""
    return hashlib.sha256(USES.sub(r"\1\2", text).encode()).hexdigest()


def version_key(ref: str) -> tuple[int, ...] | None:
    m = re.fullmatch(r"v?(\d+(?:\.\d+)*)", ref)
    return tuple(int(x) for x in m[1].split(".")) if m else None


def keep_newer_actions(new: str, current: str) -> str:
    """current の uses: の版の方が新しければ、それを残す。"""
    have: dict[str, str] = {}
    for _, name, ref in USES.findall(current):
        if version_key(ref) and (name not in have or version_key(ref) > version_key(have[name])):
            have[name] = ref

    def pick(m: re.Match[str]) -> str:
        old, ref = have.get(m[2]), m[3]
        newer = old and version_key(ref) and version_key(old) > version_key(ref)
        return f"{m[1]}{m[2]}@{old if newer else ref}"

    return USES.sub(pick, new)


def is_ours(text: str) -> bool:
    return "dev-standards:" in "\n".join(text.splitlines()[:3])


def install_commands(workflow: str) -> list[str]:
    """0.6.0 までの雛形の「依存を入れる」のコマンド。"""
    m = re.search(r"^ +- name: 依存を入れる\n +run: (.*)\n((?: {10,}.*\n)*)", workflow, re.M)
    if not m:
        return []
    return [x.strip() for x in m[2].splitlines()] if m[1].strip() == "|" else [m[1].strip()]


def values_in_use(target: Path) -> dict:
    """設定ファイルができる前に置いた CI に書かれている、リポジトリごとの値。"""
    found: dict = {}
    report, l3 = target / WF / "test-report.yml", target / WF / "test-l3.yml"
    if report.is_file() and is_ours(read(report)):
        text = read(report)
        commands = install_commands(text)
        for key, lines in (("python-install", [c for c in commands if not NODE_COMMAND.match(c)]),
                           ("node-install", [c for c in commands if NODE_COMMAND.match(c)])):
            if lines:
                found[key] = "\n".join(lines)
        for key in ("python-version", "node-version"):
            m = re.search(rf"^ +{key}: [\"']?([^\"'\s#]+)", text, re.M)
            if m:
                found[key] = m[1]
    if l3.is_file() and is_ours(read(l3)):
        text = read(l3)
        m = re.search(r"^    paths:\n((?: {6}.*\n)*)", text, re.M)
        paths = re.findall(r"^ +- [\"']?([^\"'\n]+?)[\"']?\s*(?:#.*)?$", m[1], re.M) if m else []
        if paths:
            found["l3-paths"] = paths
        secrets = re.findall(r"^ +(\w+): \$\{\{ secrets\.\1 \}\}", text, re.M)
        if secrets:
            found["l3-secrets"] = secrets
    return found


def load_config(target: Path, lang: str, guess: str) -> dict:
    path = target / CONFIG
    if path.is_file():
        try:
            config = json.loads(read(path))
        except json.JSONDecodeError as e:
            sys.exit(f"{CONFIG} が JSON として読めません: {e}")
        if not isinstance(config, dict):
            sys.exit(f"{CONFIG} は {{ }} の形にしてください")
        for key, value in config.items():
            if key not in DEFAULTS:
                sys.exit(f"{CONFIG} に知らない項目があります: {key}（使えるのは {', '.join(DEFAULTS)}）")
            want = DEFAULTS[key]
            if type(value) is not type(want) or (isinstance(want, list) and not all(isinstance(v, str) for v in value)):
                sys.exit(f"{CONFIG} の {key} は{'文字列の配列' if isinstance(want, list) else '文字列'}にしてください")
        log(f"そのまま: {CONFIG}（既にある）")
        # 設定に無い項目は、今の CI に書かれている値のままにする
        return {**DEFAULTS, "python-install": guess, **values_in_use(target), **config}
    used = values_in_use(target)
    config = {**DEFAULTS, "python-install": guess, **used}
    # 使わない言語の項目は書かない（言語が無ければ skip だけ）
    shown = {k: v for k, v in config.items() if k == "skip" or (k.startswith("l3-") and lang) or k.split("-")[0] in lang.split("+")}
    path.write_text(json.dumps(shown, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    log(f"置いた: {CONFIG}（リポジトリごとの値{'。今の CI から写した: ' + '、'.join(used) if used else ''}）")
    return config


def render(template: Path, config: dict) -> str:
    job = "\n".join(l for l in read(DS / "templates/github/allure-report-job.yml").splitlines() if not l.startswith("#"))
    secrets = config["l3-secrets"]
    env = ["env:"] + [f"  {s}: ${{{{ secrets.{s} }}}}" for s in secrets] if secrets else []
    blocks = {
        "__ALLURE_REPORT_JOB__": job.splitlines(),
        "__PY_INSTALL__": config["python-install"].splitlines(),
        "__NODE_INSTALL__": config["node-install"].splitlines(),
        "__L3_PATHS__": [f"- {json.dumps(p, ensure_ascii=False)}" for p in config["l3-paths"]],
        "__L3_ENV__": env,
    }
    out = []
    for line in read(template).splitlines():
        key = line.strip()
        if key in blocks:
            indent = line[: len(line) - len(line.lstrip())]
            out += [indent + x if x else "" for x in blocks[key]]
        else:
            out.append(line)
    text = "\n".join(out) + "\n"
    for key in ("python-version", "node-version"):
        text = text.replace(f"__{key.upper().replace('-', '_')}__", json.dumps(config[key]))
    return text


class Files:
    def __init__(self, target: Path, update: bool, skip: list[str]):
        self.target, self.update, self.skip = target, update, skip
        record = target / RECORD
        text = read(record) if record.is_file() else ""
        self.hashes = dict(re.findall(r"^  (\S+): ([0-9a-f]{64})$", text, re.M))
        self.replaced: list[str] = []

    def committed(self, rel: str) -> bool:
        def git(*args: str) -> subprocess.CompletedProcess:
            return subprocess.run(["git", "-C", str(self.target), *args, "--", rel], capture_output=True, text=True)
        return git("ls-files", "--error-unmatch").returncode == 0 and not git("status", "--porcelain").stdout.strip()

    def write(self, rel: str, text: str) -> None:
        path = self.target / rel
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(text.encode())
        self.hashes[rel] = digest(text)

    def apply(self, rel: str, new: str) -> None:
        path = self.target / rel
        if rel in self.skip:
            log(f"置かない: {rel}（{CONFIG} の skip）")
            self.hashes.pop(rel, None)
            return
        if not path.exists():
            self.write(rel, new)
            log(f"置いた: {rel}")
            return
        current = read(path)
        if digest(current) == digest(new):
            new = keep_newer_actions(new, current)
            if self.update and new != current:
                self.write(rel, new)
                log(f"置き換えた: {rel}（アクションの版だけ）")
            else:
                self.hashes[rel] = digest(current)
                log(f"そのまま: {rel}（既にある。今の版と同じ）")
        elif not self.update or not (rel in self.hashes or is_ours(current)):
            log(f"そのまま: {rel}（既にある）")
        elif rel in self.hashes and self.hashes[rel] != digest(current):
            log(f"そのまま: {rel}（置いた後に手を入れてある）")
            todo(f"{rel} は手を入れてあるので新しい版にしていない。変更を {CONFIG} に移せるなら移し、ファイルを消して bootstrap.sh --update を"
                 f"もう一度流す。自分で持ち続けるなら {CONFIG} の skip に {rel} を足す")
        elif rel not in self.hashes and not self.committed(rel):
            log(f"そのまま: {rel}（置いた版の記録が無く、コミットもされていない）")
            todo(f"{rel} をコミットしてから bootstrap.sh --update をもう一度流す（独自の変更を失わないよう、置き換えていない）")
        else:
            if rel not in self.hashes:
                self.replaced.append(rel)
            self.write(rel, keep_newer_actions(new, current))
            log(f"置き換えた: {rel}（新しい版）")

    def save(self) -> None:
        version, speckit = read(DS / "VERSION").strip(), read(DS / "speckit/VERSION").strip()
        lines = [f"version: {version}", f"speckit: {speckit}"]
        if self.hashes:
            lines += ["# bootstrap.sh が置いたファイルの記録（--update が、手を入れたファイルを上書きしないために使う。手で直さない）", "files:"]
            lines += [f"  {k}: {v}" for k, v in sorted(self.hashes.items())]
        (self.target / RECORD).write_text("\n".join(lines) + "\n", encoding="utf-8")


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("target", type=Path)
    ap.add_argument("--lang", default="")
    ap.add_argument("--python-install", default="")
    ap.add_argument("--update", action="store_true")
    args = ap.parse_args()
    target, lang, templates = args.target, args.lang, DS / "templates"

    config = load_config(target, lang, args.python_install)
    files = Files(target, args.update, config["skip"])
    if "python" in lang:
        for name in ("allure_support.py", "levels.py"):
            files.apply(f"tests/{name}", read(templates / "python" / name))
    for name in ("fr_trace.py", "mutation_gate.py"):
        files.apply(f"tools/{name}", read(templates / "tools" / name))

    def workflow(name: str, by_lang: bool = False) -> None:
        source = f"{name}.{lang.replace('+', '-')}.yml" if by_lang else f"{name}.yml"
        files.apply(f"{WF}{name}.yml", render(templates / "github/workflows" / source, config))

    # L0〜L2・L3 のテスト。別の CI が既にあるリポジトリには置かない（足す手順は bootstrap.sh が出す）
    wf_dir = target / WF
    own_ci = [p for p in wf_dir.glob("*.y*ml") if not is_ours(read(p))] if wf_dir.is_dir() else []
    report, l3 = wf_dir / "test-report.yml", wf_dir / "test-l3.yml"
    if lang:
        if report.exists() or not own_ci:
            workflow("test-report", by_lang=True)
        if l3.exists() or not own_ci:
            workflow("test-l3", by_lang=True)
        # 定期実行で全体をやり直すので別のワークフロー。既存の CI があっても置く
        workflow("mutation", by_lang=True)
    for name in ("pr-title", "verify-lockfile", "release-please"):
        workflow(name)
    if files.replaced:
        todo("次のファイルは前の版の記録が無いまま置き換えた。git diff で独自の変更が消えていないか確かめ、要るものは "
             f"{CONFIG} に移す（移せなければ元に戻す）: {'、'.join(files.replaced)}")
    files.save()


if __name__ == "__main__":
    main()
