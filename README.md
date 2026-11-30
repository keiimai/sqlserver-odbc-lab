# SQL Server ODBC Lab

受け取った R・Python の Docker イメージで、SQL Server への ODBC 接続とデータの取得を確かめるラボです。

Mac で Docker Desktop を起動し、ターミナルで `lab` があるこのフォルダ（ラボのルート）を開きます。`./lab` で始まる操作はすべてここで実行します。R・Python・Quarto はコンテナ内で動きます。

1. [見本データで動作を確かめる](#見本データで動作を確かめる)
2. [自分で書いた SQL を検査する](#利用者が作った-sql-を検査する)
3. [既存の SQL Server から実データを取得する](#既にある-sql-server-を使う)

[R の実行手順](sqlserver_odbc_lab_r/README.md) · [Python の実行手順](sqlserver_odbc_lab_python/README.md)

## 見本データで動作を確かめる

### 受け取るイメージ

ラボのルートで `mkdir -p images` を実行します。`images/` には `.tar` と `.sif` のイメージ本体だけを置きます。Docker で動かす場合は、使う言語ごとに `docker save --platform` で保存した単一プラットフォームの `.tar` を1個置きます。`.sif` は受け取った場合に同じ場所に置けます。

### 送り手の記録

通常はイメージ本体を置くだけで実行できます。送り手から照合記録（`.tsv`・`.json`）も受け取った場合は、ラボのルートに `image-records/` を作り、そこに置きます。`.tar` の照合記録が無いときは `WARN` を残して続けます。`.tar` の照合記録を必須にする場合は `LAB_REQUIRE_RECORD=1` を指定します。[Container Dependency Audit](https://github.com/keiimai/docker-container-audit)

### 確認

SQL Server と Microsoft ODBC Driver の使用条件に同意したら、使う言語の行を実行します。

```bash
LAB_ACCEPT_EULA=Y ./lab r verify
LAB_ACCEPT_EULA=Y ./lab python verify
```

既定の `verify` は、イメージとドライバーの事前検査から、SQL Server への接続、見本データの取得・検証・集計までを確かめます。成功すると端末に `LAB VERIFY PASS` が出ます。検査用の SQL Server の起動・停止やパスワードの用意はラボが行います。

### ノートブック

使う言語の行を実行すると、見本データでの型の確認、取得、検証、集計を `notebooks/odbc-flow.qmd` で行い、HTML にまとめます。

```bash
LAB_ACCEPT_EULA=Y ./lab r notebook
LAB_ACCEPT_EULA=Y ./lab python notebook
```

使う言語のフォルダにある `configs/verify.yaml` と `configs/odbc-flow.yaml` が、それぞれ `verify` と `notebook` の設定です。`extract.query` は読む SQL ファイルのパス、`extract.params` は SQL の `?` に順番に渡す値です。値が1つでも `[1]` のように配列で書きます。相対パスは各言語のフォルダから指定します。

`data.mode` は実行記録に残す区分です。例えば、記録機能を使う独自の解析の設定に `data: {mode: real}` と書くと `real` が記録されます。入力先は変わりません。見本用の Quarto を実データに合わせて作る場合は、データを読む SQL に加え、型の確認・検証条件・集計と期待値の比較も見直します。

`verify` と `notebook` で SQL Server を起動したままにするには `--keep` を付けます。停止後にもデータを残すには `LAB_SQL_STORAGE=persistent` を使います。どちらの場合も、先に `LAB_SQL_PASSWORD` を設定し、次回も同じ値を渡します。[SQL Server の保存設定](sqlserver/README.md#データを残す)

## 利用者が作った SQL を検査する

登録用と切り出し用の SQL が動くかを、使い捨ての SQL Server で確かめます。既存の SQL Server から実データを取得する場合は、次の節に進みます。

| 置き場所                                                        | 入れるファイル                                                                                                          |
| --------------------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------- |
| [`sqlserver/user-sql/register/`](sqlserver/user-sql/register/) | 登録用の T-SQL。少なくとも1本。データベースを作り、`USE` で登録先を選びます。`GO` で区切れます。                    |
| [`sqlserver/user-sql/extract/`](sqlserver/user-sql/extract/)   | 切り出し用の T-SQL。少なくとも1本。Quarto で使う場合は、1ファイルに結果を返す `SELECT` を1つ書き、`GO` を省きます。 |

ファイルの拡張子は `.sql`、文字コードは UTF-8 にします。`register/`、`extract/` の順で実行し、各フォルダ内ではファイル名順に進みます。順番がある場合は `01-`、`02-` のように名前の先頭に番号を付けます。登録先が `OdbcLab` 以外なら `LAB_SQL_DATABASE` にデータベース名を指定します。CSV などのファイルは自動で取り込みません。

登録後、対象のデータベースを読み取り専用に切り替えます。抽出専用ユーザーには、登録したテーブルやビューへの `SELECT` 権限を渡します。登録用と抽出用のパスワードはラボが別々に用意します。

### Quarto で一括検査する

SQL Server と Microsoft ODBC Driver の使用条件に同意したら、ルートで使う言語の行を実行します。

```bash
LAB_ACCEPT_EULA=Y ./lab sql-check r
LAB_ACCEPT_EULA=Y ./lab sql-check python
```

`PASS` は、登録用 SQL が正常に終わり、切り出し用 SQL の結果を ODBC で読み取れたことを示します。取得行数は `extract-checks.csv`、報告書は `user-sql-check.html` で確認します。登録に失敗した場合は、端末に表示される `register.log` を開きます。[結果の保存先](#結果の確認)

### sqlcmd で取得した値を見る

```bash
LAB_ACCEPT_EULA=Y ./lab sqlcmd r
LAB_ACCEPT_EULA=Y ./lab sqlcmd python
```

同じ配置の SQL を、使い捨ての SQL Server で `sqlcmd` により実行します。末尾の `r` または `python` で結果を保存するプロジェクトを選びます。省略した場合は R 側に保存します。切り出し用の SQL は `GO` でバッチを区切れます。`GO` 以外の `sqlcmd` コマンドと `SELECT INTO` は使えません。各ファイルが返した値は端末で確認でき、失敗があれば終了コードは非ゼロになります。ファイルごとの判定は、選んだプロジェクトの `outputs/tables/<run_id>/sqlcmd-checks.csv` に残ります。

### 見本の SQL で試す

別のフォルダにある SQL を試すには、`register/` と `extract/` が入ったフォルダを `LAB_USER_SQL_DIR` に指定します。相対パスはラボのルートから指定します。以下は [`sqlserver/examples/`](sqlserver/examples/) の見本を使う例です。

```bash
LAB_ACCEPT_EULA=Y LAB_USER_SQL_DIR=sqlserver/examples ./lab sql-check r
LAB_ACCEPT_EULA=Y LAB_USER_SQL_DIR=sqlserver/examples ./lab sql-check python
LAB_ACCEPT_EULA=Y LAB_USER_SQL_DIR=sqlserver/examples ./lab sqlcmd r
LAB_ACCEPT_EULA=Y LAB_USER_SQL_DIR=sqlserver/examples ./lab sqlcmd python
```

## 既にある SQL Server を使う

実データは、解析コンテナから接続できる SQL Server のテーブルかビューに用意します。サーバー名とポート、データベース名、対象のテーブルかビューの名前、読み取り権限のあるアカウントを確認します。

SQL Server 認証の例です。ラボのルートを開いた Mac のターミナル（zsh）で、最初の3行を実際の接続先に合わせ、以下を実行します。案内が出たら SQL Server のパスワードを入力して Return を押します。入力した文字は画面に表示されません。

```zsh
export LAB_SQL_SERVER='tcp:db.example.org,1433'
export LAB_SQL_DATABASE='ResearchDB'
export LAB_SQL_USER='research_reader'
read -rs 'LAB_SQL_PASSWORD?SQL Server のパスワードを入力してください。 '
printf '\n'
export LAB_SQL_PASSWORD
```

使用条件に同意してから、同じターミナルで使う言語の行を実行します。

```bash
LAB_ACCEPT_EULA=Y ./lab r start
LAB_ACCEPT_EULA=Y ./lab python start
```

ブラウザで作業画面を開き、対象テーブルに `SELECT` を実行して取得結果を確認します。[R で取得して保存する](sqlserver_odbc_lab_r/README.md#実データを取得する) · [Python で取得して保存する](sqlserver_odbc_lab_python/README.md#実データを取得する)

既存サーバーに対して `verify` を実行すると、`master` で `SELECT 1` が通ることを確認し、データの取得・検証・集計は `SKIP` と記録します。対象テーブルを読めたかは、上の `SELECT` の結果で確かめます。

同じターミナルで見本データの検査に戻るときは、`unset LAB_SQL_SERVER LAB_SQL_DATABASE LAB_SQL_USER LAB_SQL_PASSWORD` で上の接続設定を解除します。

Windows 認証を使う場合は、Kerberos の設定ファイルとチケットをラボのルート以下に置き、`LAB_KRB5_CONF`・`LAB_KRB5_CCACHE` で指定します。接続には `LAB_ODBC_EXTRA=Trusted_Connection=yes` を設定します。[接続設定の既定値](contract/connection.yaml)

## 結果の確認

`./lab r`、`./lab python`、`./lab sql-check`、`./lab sqlcmd` では、開始時に端末に出る `実行 ID` から結果をたどれます。R の結果は `sqlserver_odbc_lab_r/outputs/`、Python の結果は `sqlserver_odbc_lab_python/outputs/` に残ります。各プロジェクトの `outputs/tables/lab-results.csv` の `operation:` で始まる行には、操作全体の判定、実行 ID、記録の場所が載ります。

`outputs/repro/<run_id>/operation.json` には、成否、終了コード、実行した段、結果へのパスを残します。失敗した段は `failed_stage` で確認できます。Quarto は描画用の実行 ID も発行します。`operation.json` の `notebook_run_id` と `paths` から、同じ操作の HTML、CSV、実行記録を開けます。

| 見たいもの                         | 場所                                                                                     |
| ---------------------------------- | ---------------------------------------------------------------------------------------- |
| 操作ごとの判定と結果ファイルの場所 | `outputs/tables/lab-results.csv`                                                       |
| イメージやドライバーの事前検査     | `outputs/tables/<run_id>/preflight.csv`                                                   |
| 接続・権限・型の個別検査           | `outputs/tables/<run_id>/` の `check.csv`、`diagnose.csv`、`readonly-check.csv`、`types-check.csv` |
| 通しの判定と補足                   | `outputs/tables/<run_id>/` の `verify-checks.csv` または `notebook-checks.csv`     |
| SQL ファイルごとの判定と取得行数   | `outputs/tables/<run_id>/extract-checks.csv`                                           |
| `sqlcmd` のファイルごとの判定       | `outputs/tables/<run_id>/sqlcmd-checks.csv`                                             |
| Quarto の HTML                     | `outputs/reports/<run_id>/` の `odbc-flow.html` または `user-sql-check.html`       |
| 実行記録と設定の控え               | `outputs/repro/<run_id>/<run_id>_run.json` と、同じフォルダの `<run_id>.config.yaml` |
| 描画に失敗したときの途中成果物     | `outputs/repro/<run_id>/partial/`                                                      |
| 単体テストの結果                   | `outputs/tables/<run_id>/tests.csv`                                                       |
| イメージのファイル名と SHA-256     | `outputs/repro/<run_id>/image.json`                                                       |
| ラボが新しく用意したドライバー・Quarto の記録 | `outputs/repro/<run_id>/` の `driver.json` または `quarto.json` と、`outputs/tables/<run_id>/` の `driver-build.csv` または `quarto-build.csv` |
| ドライバー・Quarto の作成ログ | `outputs/repro/<run_id>/` の `driver-build.log` または `quarto-build.log` |
| SQL の登録ログと使用した SQL       | `outputs/repro/<run_id>/` の `register.log` と `inputs.sha256`                              |

イメージの取り込みや差し込みで止まったら、事前検査の CSV を見ます。接続に失敗したら、同じ言語で `diagnose` を実行します。`WARN`・`SKIP` は表に記録された理由を確認します。

検査・実行のコンテナ自体を起動できなかった場合は、実行 ID を発行する前に止まります。端末の表示を確認してください。以前に作った時刻付きの CSV も、従来の場所から確認できます。

実行記録の `inputs` には、検査に渡した設定や SQL などのファイル名と SHA-256（内容を照合するための値）が残ります。SQL の検査では、作業用フォルダにコピーした SQL のパスが載ります。どの取得処理まで実行したかは、各段の判定で確認します。通しの検査と見本データのノートブックには、イメージ、ドライバー、SQL Server、認証方式も記録します。接続先の名前と資格情報は記録から除きます。

ブラウザで実データを解析したときは、結果を解析コードから保存し、使った SQL、データベースとテーブル、取得日時も記録してください。検査の記録で照合できるのは渡したファイルの内容です。データベースにあるデータの版を追う場合は、その版も解析側で控えます。

## 使い方

`./lab r <操作>` または `./lab python <操作>` で、必要な操作だけを実行できます。

| したいこと                           | 操作                                           |
| ------------------------------------ | ---------------------------------------------- |
| 接続を確認・診断する                 | `check`・`diagnose`                        |
| 読み取り権限・型を確認する           | `readonly-check`・`types-check`            |
| 単体テストを走らせる                 | `test`                                       |
| ブラウザ用の解析環境を起こす・止める | `start`・`stop`                            |
| ラボの SQL Server を操作する         | `db-start`・`db-load-fixture`・`db-stop` |

### ブラウザで RStudio Server・JupyterLab を使う

SQL Server と Microsoft ODBC Driver の使用条件に同意したら、ルートで使う言語の行を実行します。

```bash
LAB_ACCEPT_EULA=Y ./lab r start
LAB_ACCEPT_EULA=Y ./lab python start
```

Mac で RStudio Server は `http://127.0.0.1:18787`、JupyterLab は `http://127.0.0.1:18888/lab` を開きます。既定ではログインの入力は不要です。`LAB_RSTUDIO_PASSWORD` または `LAB_JUPYTER_TOKEN` を指定して起動すると、対応する画面でログインを求められます。

使い捨ての SQL Server のパスワードはラボが自動で用意します。見本データを使うときは、起動後に `./lab r db-load-fixture` または `./lab python db-load-fixture` を実行します。R と Python は同じ SQL Server を使うので、登録は一度で済みます。データを残す設定では、起動時に `LAB_SQL_PASSWORD` を指定します。[R の手順](sqlserver_odbc_lab_r/README.md#使い方)・[Python の手順](sqlserver_odbc_lab_python/README.md#使い方)

R のプロジェクトを作業フォルダにして起動するときの設定は、R 側の [`.Rprofile`](sqlserver_odbc_lab_r/.Rprofile) で管理しています。

### 差し込むもの

ドライバーや Quarto を持ち込む場合は、ラボのルート以下の一式を `LAB_ODBC_DRIVER_DIR`・`LAB_QUARTO_DIR` で指定します。指定がなければ、必要なときに各言語のプロジェクトの `_tmp/mounts/` に用意します。作成時の検査結果とログは同じプロジェクトの `outputs/` に残ります。Quarto は `notebook` の描画で使います。

一式を手動で用意する場合は、ルートで `./lab shell` を実行してから、検査・実行のコンテナ内で次のコマンドを使います。以下は R の `linux/arm64` の例です。Python 用は `language=python` にします。

```bash
language=r
dest="sqlserver_odbc_lab_${language}/_tmp/mounts"
LAB_ACCEPT_EULA=Y bash mounts/build-odbc-driver.sh linux/arm64 "$dest/odbc-driver/linux-arm64"
bash mounts/build-quarto.sh linux/arm64 "$dest/quarto/linux-arm64"
```

`linux/amd64` 用には、引数のプラットフォームと出力先をその環境に合わせます。出力先には、一式に加えて出どころの JSON と `build-checks.csv` を残します。

### 検査・実行のコンテナ

`./lab up` で起動し、`./lab status` で稼働状況を確認します。`./lab shell` はコンテナの中でシェルを開き、`./lab down` はコンテナを止めます。`./lab reset` は内部 Docker のイメージやボリュームも削除するので、次の実行では tar を読み込み直します。

イメージの取り込み、SQL Server の起動、各検査はこのコンテナの中で行います。R・Python の解析コンテナにもラボのフォルダが共有されます。`LAB_*` にファイルやフォルダの絶対パスを指定するときは、ラボのルート以下を指定します。この README の起動手順は Mac の Docker Desktop 用です。

### 描画が止まったとき

Dropbox の同期中に `resource busy` で止まった場合は、同期が落ち着いてから、該当する言語の `notebooks/` に残った途中の生成物（`odbc-flow.html`・`odbc-flow_files/`・`.quarto/`）を片付けて描き直します。

変更の記録は [CHANGELOG.md](CHANGELOG.md) にあります。

### コミット前の検査

ルートの `bash .githooks/pre-commit` は、コミットに含める変更を、R・Python それぞれのプロジェクトの検査に渡します。追跡中の全ファイルを検査するときは `--all` を付けます。

## ライセンスと引用

- コードは [MIT](https://opensource.org/license/mit)（`LICENSE`）です。
- この環境を引用するときは、`CITATION.cff` の情報を使ってください。作者への問い合わせ先も、`CITATION.cff` にあります。

## AI の使用

コードと文書は、AI のコーディング支援を道具として使って書いた。Anthropic の [Claude Opus 5.5](https://www.anthropic.com/claude/opus)（[Claude Code](https://code.claude.com/docs/en/overview) で使った）とOpenAI の [GPT-6.2 Sol](https://developers.openai.com/api/docs/models/gpt-6.2-sol)（[Codex](https://openai.com/codex/) で使った）で開発した。
