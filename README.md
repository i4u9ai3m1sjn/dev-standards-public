# dev-standards

複数の製品リポジトリで共通に使う、開発ルール・雛形・スクリプト。
前提にする外部のものは **Spec Kit**（版は `speckit/VERSION`）と **superpowers** だけです。

## 中身

| パス | 役割 | 届き方 |
|---|---|---|
| `CLAUDE.md`、`.claude/rules/` | 共通ルール（テストの書き方、コミット・PR の書き方など） | claude.ai のプロジェクトにこのリポジトリを紐付けると、全スレッドに読み込まれる |
| `setup/setup.sh` | クラウド環境の準備（Spec Kit CLI、`/speckit-*` スキル、Allure CLI の取得） | Project settings の Setup script に中身を貼る |
| `bootstrap/bootstrap.sh` | 製品リポジトリに一式を入れる（`--update` で、入れ済みの Spec Kit と CI を新しい版に置き換える。CI の分は `bootstrap/ci_files.py`） | スレッドで実行して、製品リポジトリに PR |
| `speckit/presets/project-rules/` | Spec Kit への追記（plan にテストのレベル、tasks に `US<n>/AC<m>` と `@AC`、converge に FR・受け入れシナリオごとのテストの有無） | setup.sh（スキル）と bootstrap.sh（`.specify/`）が当てる |
| `templates/` | bootstrap.sh がコピーする雛形（`templates/tools/fr_trace.py` は FR・受け入れシナリオごとのテストの有無の確認。testing.md §8。`templates/tools/mutation_gate.py` は変更したコードのミューテーションの生き残りの確認。testing.md §10） | — |
| `bootstrap/selftest.sh` | 試験用リポジトリに bootstrap.sh を流し、雛形と pytest の補助が決まりどおり動くかを確かめる | CI（`ci.yml`）と手元 |

## プロジェクトへの入れ方（最初に1回）

1. Project settings > Environment > Repositories：`dev-standards` と製品リポジトリを紐付ける。
2. Project settings > Environment > Setup script：`setup/setup.sh` の中身を貼る。
3. Project settings > Plugins：superpowers を入れる。
4. （画面のある E2E があるなら）ネットワーク許可に `cdn.playwright.dev` を足す。無いと Playwright のブラウザを取ってこられない（2026-10-31 確認）。
5. 新しいスレッドで、`/speckit-specify` などのスキルと共通ルールが見えるかを確かめる。

## 製品リポジトリを足すとき

スレッドで「このリポジトリに dev-standards を入れて」と頼む。Claude が次を実行して PR にします。

```bash
bash /home/user/dev-standards/bootstrap/bootstrap.sh <製品リポジトリのパス>
```

最後に表示される「残りの手順」（テストの依存・実行オプション・既存 CI への手順追加・release-please のための Settings の変更）も同じ PR で行います。
製品リポジトリにも release-please（版だけ）と Keep a Changelog の `CHANGELOG.md` が入ります（`.claude/rules/versioning.md` §3）。`release-type` は、`pyproject.toml` に固定の `version` があれば `python`、`package.json` に `version` があれば `node`、どちらも無ければ `simple`（`VERSION` を置く）。

## 入れ済みの CI を新しくする

製品リポジトリで `bootstrap.sh --update` を流すと、次のファイルが新しい版に置き換わる。変更は PR にし、`gh actions-lock` も同じ PR で流す。

- `.github/workflows/` の `test-report.yml`・`test-l3.yml`・`mutation.yml`・`pr-title.yml`・`verify-lockfile.yml`・`release-please.yml`
- CI が使う `tools/fr_trace.py`・`tools/mutation_gate.py`・`tests/allure_support.py`・`tests/levels.py`

リポジトリごとに違う値は、製品リポジトリの直下の `dev-standards.config.json` に書く。最初の1回だけ作り、以後は上書きしない。値を直したときも `bootstrap.sh --update` を流すと CI に入る。

| 項目 | 中身 |
|---|---|
| `python-install`・`node-install` | CI で依存を入れるコマンド（複数行は `\n` で区切る） |
| `python-version`・`node-version` | CI で使う言語の版 |
| `l3-paths` | PR で L3 のテストを流す条件のパス（testing.md §6.4） |
| `l3-secrets` | L3 のテストに環境変数で渡す secrets の**名前**（値は書かない） |
| `skip` | 置かない・置き換えないファイル（例 `.github/workflows/release-please.yml`） |

- 置いた後に手を入れたファイルは上書きせず、「残りの手順」に出す（置いたときのハッシュを `.dev-standards` に記録している）。アクションの版（`uses:`）は手を入れたとみなさず、Dependabot が上げた新しい方を残す。
- 0.6.0 までに入れたリポジトリには記録が無い。最初の `--update` は、今の CI から上の値を設定に写し、コミット済みのファイルだけを置き換える。独自に足した手順は消えるので、「残りの手順」のとおり `git diff` で確かめる。

## 変えるとき

| 変えるもの | 手順 | 効き始め |
|---|---|---|
| 共通ルール | PR → マージ | 次に始まるスレッドから |
| CI の雛形・CI が使うスクリプト | PR → マージ → リリース PR をマージ（下の「版を上げる」）→ 各リポジトリで `bootstrap.sh --update` を流して PR | 各リポジトリの PR をマージしたとき |
| ほかの雛形・bootstrap.sh | PR → マージ → リリース PR をマージ | 新しいリポジトリから（既にあるファイルは上書きしない） |
| Spec Kit の版・preset | `speckit/VERSION`・preset を変える → `bash setup/build.sh` → PR → マージ → リリース PR をマージ → Setup script を貼り直す → 各リポジトリで `--update` | Setup script を変えた後の新しいスレッドから |

`setup/setup.sh` は `setup/build.sh` が作るファイルです。直接は編集せず `setup/setup.template.sh` を直します（CI が食い違いを検出します）。

## 公開リポジトリ

このリポジトリは非公開のまま、中身だけを公開リポジトリ（Variables の `PUBLIC_REPO`）に出す。変更の履歴は出さない。
リリース PR をマージしてタグができると（タグ `v*` を手で push しても）、`publish-public` ワークフローが、そのタグの中身を1コミットにして公開側の `main` を force push で置き換える
（Actions の画面から手動実行もできる。選んだタグかブランチの中身を出す）。出さないファイルは `.gitattributes` の `export-ignore`（今は `.github/` と release-please の設定）。

最初に1回だけ用意する：

1. 公開リポジトリを空で作る（README などを付けない）。
2. 手元で鍵を作る：`ssh-keygen -t ed25519 -N '' -C publish-public -f publish_key`
3. 公開リポジトリの Settings > Deploy keys に `publish_key.pub` を足し、**Allow write access** にチェックする。
4. このリポジトリの Settings > Secrets and variables > Actions に、Secret `PUBLIC_DEPLOY_KEY`（`publish_key` の中身）と
   Variable `PUBLIC_REPO`（`<owner>/<公開リポジトリ名>`）を登録する。登録したら手元の `publish_key`・`publish_key.pub` は消す。
5. 最初の公開は、このワークフローが入った後の `main` を手動実行で出すか、次のタグで出す（ワークフローの無い古いタグは選べない）。

## 版を上げる

版は release-please が上げる（`.claude/rules/versioning.md` §3・§4、`.github/workflows/release-please.yml`）。正本は `VERSION`。
CLAUDE.md 冒頭・preset `project-rules` の `version`・`setup/setup.sh` は、行末の `x-release-please-version` を目印にリリース PR が書き換える。CHANGELOG は書かない（人が書く）。

最初に1回だけ用意する：Settings > Actions > General の **Allow GitHub Actions to create and approve pull requests** にチェックする（リリース PR を作るため）。

出すとき：

1. main に変更が入ると、release-please がリリース PR（`chore(main): release X.Y.Z`）を開く・更新する。
2. ふつうの PR で `CHANGELOG.md` の `[Unreleased]` を `## [X.Y.Z] - <マージする日>` に移してマージする。
3. リリース PR をマージする。タグ `vX.Y.Z` と GitHub Release ができ、続けて `publish-public` が公開リポジトリに出す。
4. preset か `setup/setup.template.sh` が変わった版なら、Project settings の Setup script に `setup/setup.sh` を貼り直す。

リリース PR は既定の `GITHUB_TOKEN` で作られるので、その PR では CI（`ci`・`pr-title`・`verify-lockfile`）が動かない（GitHub の仕様）。
中身は版の書き換えだけなので、そのままマージしてよい。Branch protection で必須のチェックを設けるときは、release-please に PAT か GitHub App のトークンを渡す。

## 未確認のこと（試しながら直す）
- `~/.claude/skills/` に入れた Spec Kit のスキルが、製品リポジトリの `.specify/` を使って analyze・converge まで動くか（specify→plan→tasks は 2026-10-31 に確認済み。実装は `/speckit-implement` ではなく flow.md のとおり writing-plans と subagent-driven-development で行う）。
- CI で保存した Allure の1ファイルを、ダウンロードしてそのまま開けるか（手元の `file://` では動画まで再生できた）。
