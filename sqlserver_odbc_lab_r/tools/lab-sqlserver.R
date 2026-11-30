# --- SQL Server の接続先を確かめ、起動・登録・停止を行う（対：tools/lab_sqlserver.py、README.md「確認」）---

#: ラボの SQL Server で readonly-check に使う、読み取り専用の利用者（../sqlserver/sql/readonly-login.sql）。
LAB_READONLY_USER <- "lab_reader"

# --- SQL Server と解析環境の外部ネットワークを用意する（README.md「使い方」）---
lab_network <- function() {
  lab_runner_check()
  found <- system2("docker", c("network", "inspect", LAB_NETWORK), stdout = FALSE, stderr = FALSE)
  if (!identical(as.integer(found), 0L) &&
        !identical(as.integer(system2("docker", c("network", "create", LAB_NETWORK))), 0L)) {
    stop("docker network create ", LAB_NETWORK, " が失敗しました。", call. = FALSE)
  }
  invisible(TRUE)
}

# --- ラボの SQL Server を起こす（../sqlserver/README.md）---
lab_db_start <- function() {
  lab_eula_check()
  if (!nzchar(Sys.getenv("LAB_SQL_PASSWORD"))) {
    stop("LAB_SQL_PASSWORD を設定してください（SQL Server の sa のパスワードになる）。", call. = FALSE)
  }
  lab_network()
  lab_compose(c("up", "-d", "--wait", "--wait-timeout", "300"), db = TRUE)
}

# --- ラボの SQL Server に自作データを登録する（../sqlserver/README.md）---
lab_db_load_fixture <- function() {
  lab_compose(c("exec", "-T", "sqlserver", "lab-load-fixture"), db = TRUE)
}

# --- ラボの SQL Server を止める（../sqlserver/README.md「データを残す」）---
lab_db_stop <- function() lab_compose("down", db = TRUE)

# --- 読み取り専用の利用者を作り、接続に使う（../sqlserver/README.md）---
lab_readonly_login <- function() {
  Sys.setenv(LAB_SQL_READONLY_PASSWORD = lab_random_password())
  lab_compose(c("exec", "-T", "-e", "LAB_SQL_READONLY_PASSWORD", "sqlserver", "lab-readonly-login"),
              db = TRUE)
  Sys.setenv(LAB_SQL_USER = LAB_READONLY_USER,
             LAB_SQL_PASSWORD = Sys.getenv("LAB_SQL_READONLY_PASSWORD"))
  invisible(TRUE)
}

# --- SQL Server 用の一時パスワードを作る（README.md「確認」）---
lab_random_password <- function() {
  random <- file("/dev/urandom", "rb", raw = TRUE)
  on.exit(close(random), add = TRUE)
  paste0("Aa1!", paste(as.character(readBin(random, "raw", 16L)), collapse = ""))
}

# --- パスワードが指定されていなければ用意する（README.md「確認」）---
lab_password <- function() {
  if (!nzchar(Sys.getenv("LAB_SQL_PASSWORD"))) Sys.setenv(LAB_SQL_PASSWORD = lab_random_password())
  invisible(TRUE)
}

# --- 起動済みのラボの SQL Server から接続用のパスワードを引き継ぐ（README.md「使い方」）---
lab_reuse_sql_password <- function() {
  if (lab_existing_server() || nzchar(Sys.getenv("LAB_SQL_PASSWORD"))) return(invisible(NULL))
  password <- tryCatch(
    lab_compose(c("exec", "-T", "sqlserver", "printenv", "MSSQL_SA_PASSWORD"),
                db = TRUE, capture = TRUE),
    error = function(e) character()
  )
  if (is.character(password) && length(password) == 1L && nzchar(password)) {
    Sys.setenv(LAB_SQL_PASSWORD = password)
  }
  invisible(NULL)
}

# --- SQL Server の接続に必要な設定を確かめる（README.md「確認」）---
lab_server_check <- function(keep = FALSE) {
  existing <- lab_existing_server()
  if (!existing) {
    lab_eula_check()
    if ((keep || identical(Sys.getenv("LAB_SQL_STORAGE"), "persistent")) &&
        !nzchar(Sys.getenv("LAB_SQL_PASSWORD"))) {
      stop("データを残す設定（LAB_SQL_STORAGE=persistent）か --keep で、ラボの SQL Server を使うときは、",
           "LAB_SQL_PASSWORD を設定してください。", call. = FALSE)
    }
  }
  if (existing && !lab_trusted() && !nzchar(Sys.getenv("LAB_SQL_PASSWORD"))) {
    stop("既にある SQL Server に繋ぐので、LAB_SQL_PASSWORD を設定してください。", call. = FALSE)
  }
  Sys.setenv(LAB_SQL_KIND = if (existing) "existing" else "lab")
  existing
}

# --- 接続先に応じて SQL Server の準備手順を組む（README.md「確認」）---
lab_server_stages <- function(existing, started) {
  if (existing) return(list(network = lab_network))
  list(password = lab_password,
       `db-start` = function() {
         started()
         lab_db_start()
       },
       `db-load-fixture` = lab_db_load_fixture)
}

# --- SQL Server を用意して処理を走らせ、必要に応じて停止する（README.md「確認」）---
lab_run_with_server <- function(kind, existing, container, keep) {
  started <- FALSE
  if (!keep) on.exit(if (started) try(lab_db_stop(), silent = TRUE), add = TRUE)
  stages <- lab_server_stages(existing, function() started <<- TRUE)
  stages$container <- container
  lab_run_stages(kind, stages)
}
