# sqlserver — 仮想の SQL Server

R と Python の解析環境が共通で使う、検証用の SQL Server 2022（Developer）です。解析の言語によらない部分だけを置きます。SQL Server は、検査・実行のコンテナ（[`../README.md`](../README.md)「検査・実行のコンテナ」）の中の Docker で動きます。Mac の Docker には作りません。

| ファイル | 役割 |
|---|---|
| `compose.yaml` | SQL Server のコンテナ（Compose のプロジェクト名 `sqlserver-odbc-lab-db`）。`${LAB_PUBLISH_ADDRESS:-127.0.0.1}:${LAB_SQL_PORT:-11434}` に出す（検査・実行のコンテナの中では `0.0.0.0` にし、コンテナが Mac の `127.0.0.1` へ中継する）。イメージ `sqlserver-odbc-lab-sqlserver:local` が無ければ、`Dockerfile` から自動で作る（`pull_policy: never`。取りに行くのはベースの SQL Server だけ）。イメージがあれば作り直さないので、`Dockerfile` や 2 つのスクリプトを直したときは、`./lab reset` で中の Docker ごと消してから起こす |
| `compose.persistent.yaml` | `LAB_SQL_STORAGE=persistent` のときに重ね、データを名前付きボリュームに残す |
| `Dockerfile` | SQL Server のイメージの作り方。ダイジェストで固定した SQL Server 2022 CU28 と、自作データを登録する入口 `lab-load-fixture`・読み取り専用の利用者を作る入口 `lab-readonly-login`。解析環境（R・Python）と違い、SQL Server はこのラボで作る |
| `load-fixture.sh` | `lab-load-fixture` の本体。コンテナの中の sqlcmd で `sql/setup-fixture.sql` を流す |
| `readonly-login.sh` | `lab-readonly-login` の本体。コンテナの中の sqlcmd で `sql/readonly-login.sql` を流す（パスワードは環境変数 `LAB_SQL_READONLY_PASSWORD` で受け取る） |
| `.dockerignore` | イメージを作るときに渡すものを、`Dockerfile` と 2 つのスクリプトだけに絞る（README・compose・`sql/` は渡さない） |
| `sql/readonly-login.sql` | 読み取り専用の利用者 `lab_reader` を作る（あればパスワードを替える）。許すのは `dbo.connection_fixture` の SELECT だけ。`readonly-check` が、ラボの SQL Server でこの利用者として検査する |
| `sql/setup-fixture.sql` | 自作データ。`OdbcLab.dbo.connection_fixture`（集計の試験の 3 行）と `dbo.type_fixture`（CSV の書き方の試験の 5 行。同じ値が `../contract/tests/types.json`）。流すたびに表を作り直し、同じ中身に戻る。日本語を含むので UTF-8 として流す |

- 解析環境とは、外部ネットワーク `sqlserver-odbc-lab` でつながります（コンテナの中からは `tcp:sqlserver,1433`）。どの Compose のプロジェクトも持たないので、`down` で消えません
- データの登録はこの入口だけで行います。解析環境（R・Python）は読むだけです
- SQL Server のイメージは x86-64 だけです。Apple Silicon の Mac ではエミュレーションで動きます
- 普段は、ラボの根の `./lab r <操作>`・`./lab python <操作>` から操作します（検査・実行のコンテナの中で `tools/lab.R`・`tools/lab.py` が動く）。直接操作するときのコマンドは [`../README.md`](../README.md) にあります
- `readonly-check` は、ラボの SQL Server で `LAB_SQL_USER` が渡されていなければ、`lab-readonly-login` で読み取り専用の利用者を作り（パスワードはその場で作り、表示も保存もしない）、その利用者で検査します。自作データを入れ直すと表が作り直されて許しが消えますが、`readonly-check` のたびに許し直します

## データを残す

既定（`LAB_SQL_STORAGE=ephemeral`）では、止める（`down`）とデータが消えます。`persistent` にすると、名前付きボリューム `sqlserver-odbc-lab-db_sqlserver-lab-data` に残り、`down` でも消えません（消すには `docker volume rm`）。起動・登録・停止で同じ保存設定を使ってください。ラボの `verify`・`notebook` は `persistent` か `--keep` のとき、先に `LAB_SQL_PASSWORD` の設定を確かめます。同じ SQL Server を次に使うときも同じパスワードを渡してください。使い捨てで `--keep` を付けなければ、その場でパスワードを作れます。

[SQL Server の公式コンテナ手順](https://learn.microsoft.com/en-us/sql/linux/quickstart-install-connect-docker)
