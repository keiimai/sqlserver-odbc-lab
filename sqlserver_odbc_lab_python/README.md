# SQL Server ODBC Lab（Python）

Python の Docker イメージで、SQL Server への ODBC 接続とデータの取得・検証を確かめます。

## 見本データで動作を確かめる

### 準備

Mac で Docker Desktop を起動し、ターミナルで `lab` があるフォルダを開きます。`mkdir -p images` を実行し、Python 用の `.tar` を `images/` に置きます。`./lab` で始まる操作はすべて `lab` があるフォルダで実行します。`LAB_ACCEPT_EULA=Y` は、SQL Server と Microsoft ODBC Driver の使用条件に同意した場合に指定します。[イメージの置き方](../README.md#受け取るイメージ)

### 通しの確認

```bash
LAB_ACCEPT_EULA=Y ./lab python verify
```

既定の接続先で `LAB VERIFY PASS` が出れば、見本データの取得から集計までの検査が通っています。

### ノートブック

```bash
LAB_ACCEPT_EULA=Y ./lab python notebook
```

`notebooks/odbc-flow.qmd` が、見本データの型、取得結果、集計を HTML にまとめます。見本検査に使う SQL は [configs/odbc-flow.yaml](configs/odbc-flow.yaml) の `extract.query` に指定します。`data.mode` は実行記録に残す区分です。値を変えても入力先は変わりません。

自分の登録用・切り出し用 SQL を試す場合は、[利用者が作った SQL を検査する手順](../README.md#利用者が作った-sql-を検査する)に進みます。

## 使い方

SQL Server と Microsoft ODBC Driver の使用条件に同意したら、ラボのルートで次を実行します。

```bash
LAB_ACCEPT_EULA=Y ./lab python start
```

Mac で `http://127.0.0.1:18888/lab` を開きます。既定ではログインの入力は不要です。`LAB_JUPYTER_TOKEN` を指定して起動した場合は、設定したトークンでログインします。

見本データを使うときは、起動後に `./lab python db-load-fixture` を実行します。使い捨ての SQL Server のパスワードはラボが自動で用意するので、登録時の入力も不要です。データを残す場合や、外部の SQL Server に SQL Server 認証で接続する場合は、起動時に `LAB_SQL_PASSWORD` を指定します。

使い終わったら `./lab python stop` で JupyterLab を止めます。ラボの SQL Server も止める場合は `./lab python db-stop` を実行します。

## 実データを取得する

1. Mac のターミナルで接続先と SQL Server の認証を設定し、`./lab python start` を実行します。 [接続の設定と起動コマンド](../README.md#既にある-sql-server-を使う)
2. ブラウザで `http://127.0.0.1:18888/lab` を開きます。最初に表示されるフォルダで Python のノートブックを作り、下のコードをセルに貼り付けて実行します。`dbo.Measurements` を実際のテーブルかビューの名前に置き換えます。

```python
from pathlib import Path

import repro
from odbc import odbc_query
from odbc_output import odbc_write_table

sql_file = None
sql = "SELECT TOP (10) * FROM dbo.Measurements"
cfg = repro.config_defaults()
cfg["experiment_name"] = "measurements"
cfg["data"]["mode"] = "real"
state = repro.run(cfg, inputs=sql_file)
try:
    if sql_file is not None:
        sql = Path(sql_file).read_text(encoding="utf-8")
    columns, rows = odbc_query(sql)
    print(len(rows))
    path = odbc_write_table(state.root, state.run_id, "measurements.csv", columns, rows)
    state.artifacts.append(path)
except Exception:
    repro.fail(state, "取得または保存に失敗しました。")
    raise
else:
    repro.finish(state)
```

セルの下に取得した行数と実行 ID が表示されます。結果は `outputs/tables/<run_id>/measurements.csv` に残ります。この例では最大10行を取得します。

同じ SQL を繰り返し使う場合は、この README があるフォルダに UTF-8 の `queries/select-measurements.sql` を作り、`sql_file = "queries/select-measurements.sql"` に変えます。使用したファイルのパスと SHA-256 が実行記録に載ります。

## 結果の確認

- `outputs/tables/lab-results.csv` で検査の成否と実行 ID を確認します。`operation:` の行の `file` にある `operation.json` を開くと、結果の場所が分かります。
- Quarto の報告書は `outputs/reports/<run_id>/` にあります。見本データの検査は `odbc-flow.html`、利用者の SQL の検査は `user-sql-check.html` を開きます。
- ラボのルートで `./lab sqlcmd python` を実行したときのファイルごとの判定は、このプロジェクトの `outputs/tables/<run_id>/sqlcmd-checks.csv` にあります。
- どのファイルを使ったかは `outputs/repro/<run_id>/<run_id>_run.json` の `inputs` を見ます。ブラウザで実行した解析は、使用した SQL と取得日時を結果と一緒に控えます。

接続できないときは `./lab python diagnose` を実行します。 [結果の保存先](../README.md#結果の確認)

## テスト

```bash
LAB_ACCEPT_EULA=Y ./lab python test
```

結果は `outputs/tables/<run_id>/tests.csv` に残ります。
