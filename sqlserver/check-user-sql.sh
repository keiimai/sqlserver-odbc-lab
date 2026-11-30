#!/usr/bin/env bash
# --- 使い捨ての SQL Server で利用者の SQL を検査する（../README.md「利用者が作った SQL を検査する」）---
set -euo pipefail
shopt -s nullglob nocaseglob
export LC_COLLATE=C

mode="${1:-}"
case "$mode" in
  r) tool=(Rscript tools/lab.R); service=rstudio; mount=/home/rstudio/sqlserver_odbc_lab ;;
  python) tool=(python3 tools/lab.py); service=jupyter; mount=/home/lab/sqlserver_odbc_lab ;;
  sqlcmd) ;;
  *) exit 2 ;;
esac

if [[ ${LAB_RUNNER:-} != 1 || ${LAB_ACCEPT_EULA:-} != Y ]]; then
  printf '%s\n' '使用条件に同意してから、ラボのルートで LAB_ACCEPT_EULA=Y を指定して実行してください。' >&2
  exit 2
fi

root="$PWD"
operation_dir="${LAB_OPERATION_DIR:?./lab から実行してください。}"
register_log="$operation_dir/register.log"
printf '%s\n' input > "$operation_dir/stage.txt"
input_dir="${LAB_USER_SQL_DIR:-$root/sqlserver/user-sql}"
register_files=("$input_dir"/register/*.sql)
extract_files=("$input_dir"/extract/*.sql)
if [[ ${#register_files[@]} -eq 0 || ${#extract_files[@]} -eq 0 ]]; then
  printf '%s の register/ と extract/ に .sql ファイルを1本以上置いてください。\n' "${input_dir#"$root/"}" >&2
  exit 2
fi
for file in "${register_files[@]}" "${extract_files[@]}"; do
  if [[ ! -f "$file" || ! -s "$file" ]]; then
    printf '入力ファイルがありません、または空です。%s\n' "$file" >&2
    exit 2
  fi
done

# --- 検査用の SQL Server と入力の一時コピーを片付ける（../README.md「利用者が作った SQL を検査する」）---
cleanup() {
  if [[ -n $server ]]; then
    docker rm -f -v "$server" >/dev/null 2>&1 || true
  fi
  rm -rf -- "$run_dir"
}

# --- SQL を検査用の場所に写し、抽出の事前検査を行う（../README.md「利用者が作った SQL を検査する」）---
mkdir -p "$root/_tmp"
run_dir="$(mktemp -d "$root/_tmp/user-sql-check.XXXXXXXX")"
server=""
trap cleanup EXIT
mkdir "$run_dir/register" "$run_dir/extract" "$run_dir/runner-temp"
cp -- "${register_files[@]}" "$run_dir/register/"
cp -- "${extract_files[@]}" "$run_dir/extract/"
(cd "$run_dir" && sha256sum -- register/*.sql extract/*.sql) > "$operation_dir/inputs.sha256"
chmod a+rx "$run_dir"
chmod -R a+rX "$run_dir/register" "$run_dir/extract"
python3 sqlserver/user-sql-policy.py "$mode" "$run_dir"
export TMPDIR="$run_dir/runner-temp"

network=sqlserver-odbc-lab
database="${LAB_SQL_DATABASE:-OdbcLab}"
reader=lab_user_sql_reader

# --- 登録と抽出に使うパスワードをその場で作る（../README.md「利用者が作った SQL を検査する」）---
random_password() {
  printf 'Aa1!%s' "$(od -An -N24 -tx1 /dev/urandom | tr -d ' \n')"
}

# --- 検査ごとに使い捨ての SQL Server を起こし、終了時に片付ける（../README.md「利用者が作った SQL を検査する」）---
printf '%s\n' server > "$operation_dir/stage.txt"
export LAB_SQL_PASSWORD="$(random_password)"
server_compose=(docker compose -f sqlserver/compose.yaml)
docker network inspect "$network" >/dev/null 2>&1 ||
  docker network create "$network" >/dev/null ||
  docker network inspect "$network" >/dev/null
docker image inspect sqlserver-odbc-lab-sqlserver:local >/dev/null 2>&1 ||
  "${server_compose[@]}" build sqlserver
server="sqlserver-odbc-lab-${run_dir##*/}"
"${server_compose[@]}" run --no-deps --detach --name "$server" \
  -v "$run_dir:/lab/user-sql:ro" sqlserver >/dev/null
unset LAB_SQL_PASSWORD

for ((attempt = 0; attempt < 150; attempt++)); do
  status="$(docker inspect -f '{{.State.Status}} {{.State.Health.Status}}' "$server")"
  case "$status" in
    'running healthy') break ;;
    'running starting') sleep 2 ;;
    *) break ;;
  esac
done
if [[ $status != 'running healthy' ]]; then
  printf '%s\n' '検査用 SQL Server が起動しませんでした。' >&2
  exit 1
fi

# --- 管理者として登録と抽出ユーザーの準備を行う（../README.md「利用者が作った SQL を検査する」）---
run_admin_sqlcmd() {
  docker exec -i "$server" sh -c '
    SQLCMDPASSWORD="$MSSQL_SA_PASSWORD" exec /opt/mssql-tools18/bin/sqlcmd \
      -S localhost -U sa -C -b -X1 -f 65001 "$@"
  ' sqlcmd "$@"
}

# --- 切り出し用 SQL を専用ユーザーで実行する（../README.md「sqlcmd で直接確認する」）---
run_reader_sqlcmd() {
  SQLCMDPASSWORD="$reader_password" docker exec -e SQLCMDPASSWORD "$server" \
    env -u MSSQL_SA_PASSWORD /opt/mssql-tools18/bin/sqlcmd -S localhost -U "$reader" -d "$database" \
    -C -b -I -X1 -x -f 65001 "$@"
}

# --- 登録後に抽出専用ユーザーを作り、対象データベースを読み取り専用にする（../README.md「利用者が作った SQL を検査する」）---
register_args=()
for file in "${register_files[@]}"; do
  register_args+=(-i "/lab/user-sql/register/${file##*/}")
done
reader_password="$(random_password)"
export LAB_USER_SQL_STATUS=FAIL
printf '%s\n' register > "$operation_dir/stage.txt"
if run_admin_sqlcmd "${register_args[@]}" > "$register_log" 2>&1; then
  LAB_USER_SQL_STATUS=PASS
  printf '%s\n' PASS > "$operation_dir/register-status.txt"
  printf '%s\n' reader > "$operation_dir/stage.txt"
  if ! {
    printf "CREATE LOGIN [%s] WITH PASSWORD = N'%s', CHECK_POLICY = ON;\nGO\n" "$reader" "$reader_password"
    cat sqlserver/sql/user-sql-reader.sql
  } | run_admin_sqlcmd -d "$database" -x >/dev/null 2>&1; then
    printf '%s\n' '抽出専用ユーザーを作成できませんでした。対象のデータベース名と登録用 SQL を確認してください。' >&2
    exit 1
  fi
else
  printf '%s\n' FAIL > "$operation_dir/register-status.txt"
  printf '登録用 SQL が失敗しました。ログは %s です。\n' "${register_log#"$root/"}" >&2
fi

# --- sqlcmd の検査結果をファイル名とともに残す（../README.md「結果の確認」）---
record_sqlcmd() {
  local file="$2"
  printf '"%s","%s","%s"\n' "$1" "${file//\"/\"\"}" "$3" >> "$checks"
}

if [[ $mode == sqlcmd ]]; then
  table_dir="${LAB_OPERATION_TABLES:?./lab から実行してください。}"
  mkdir -p "$table_dir"
  checks="$table_dir/sqlcmd-checks.csv"
  printf '\357\273\277"stage","file","status"\n' > "$checks"
  record_sqlcmd register '' "$LAB_USER_SQL_STATUS"
  cat "$register_log"
  [[ $LAB_USER_SQL_STATUS == PASS ]] || exit 1
  printf '%s\n' extract > "$operation_dir/stage.txt"
  result=0
  for file in "${extract_files[@]}"; do
    printf '\n%s\n' "${file##*/}"
    if [[ -f "$run_dir/rejected/${file##*/}" ]]; then
      cat -- "$run_dir/rejected/${file##*/}" >&2
      record_sqlcmd extract "${file##*/}" FAIL
      result=1
    elif run_reader_sqlcmd -i "/lab/user-sql/extract/${file##*/}"; then
      record_sqlcmd extract "${file##*/}" PASS
    else
      record_sqlcmd extract "${file##*/}" FAIL
      result=1
    fi
  done
  exit "$result"
fi

# --- 抽出用の接続設定を渡して Quarto を描画する（../README.md「Quarto で一括検査する」）---
mkdir "$run_dir/render-temp"
export LAB_USER_SQL_TMPDIR="$mount/_tmp/${run_dir##*/}/render-temp"
export LAB_USER_SQL_COMPOSE="$run_dir/render-compose.yaml"
cat > "$LAB_USER_SQL_COMPOSE" <<EOF
services:
  $service:
    tmpfs:
      - $LAB_USER_SQL_TMPDIR:rw,exec,mode=1777
EOF
cat > "$run_dir/render.sh" <<'SH'
set -eu
export REPRO_ROOT="$PWD"
render_dir="$TMPDIR/notebooks"
mkdir "$render_dir"
cp notebooks/user-sql-check.qmd notebooks/_metadata.yml notebooks/_project_author.yml \
  notebooks/styles.css "$render_dir/"
exec "$@" "$render_dir/user-sql-check.qmd"
SH
chmod a+r "$run_dir/render.sh"

unset LAB_ODBC_EXTRA LAB_KRB5_CONF LAB_KRB5_CCACHE
export LAB_SQL_SERVER="tcp:$server,1433" LAB_SQL_USER="$reader" LAB_TRUST_SERVER_CERTIFICATE=yes
export LAB_SQL_DATABASE="$database" LAB_SQL_PASSWORD="$reader_password"
export LAB_USER_SQL_INPUTS="../_tmp/${run_dir##*/}"
cd "$root/sqlserver_odbc_lab_$mode"
"${tool[@]}" notebook
