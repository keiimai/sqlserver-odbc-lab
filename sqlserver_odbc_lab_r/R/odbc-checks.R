# --- SQL Server への接続・権限・型を検査する（対：src/odbc_checks.py、../README.md「使い方」）---

# --- 検査を走らせ、write = TRUE なら成否によらず結果を CSV に書いてから、失敗なら止める（繋がらなければ query の FAIL）（../README.md「使い方」）---
odbc_run_check <- function(name, rows, message_text, write) {
  table <- tryCatch(rows(), error = function(e) {
    if (write) {
      odbc_write_check(name, odbc_check_row("query", "FAIL",
                                            odbc_classify_error(conditionMessage(e))))
    }
    stop(e)
  })
  if (write) odbc_write_check(name, table)
  if (!all(table$status == "PASS")) stop(message_text, call. = FALSE)
  invisible(table)
}

#: 型の検査で流す SQL（自作データの dbo.type_fixture を id の順に取る）。
ODBC_TYPES_SQL <- paste("SELECT id, label, amount, ratio, flag, day, stamp, big",
                        "FROM dbo.type_fixture ORDER BY id")

#: 型の検査で見る列と、期待する種類（../contract/tests/types.json と同じ）。
ODBC_TYPE_COLUMNS <- c(id = "integer", label = "text", amount = "decimal", ratio = "float",
                       flag = "boolean", day = "date", stamp = "datetime", big = "bigint")

# --- 自作データ（dbo.type_fixture）の型と値の検査を、項目ごとの表にする（../contract/tests/types.json）---
odbc_type_checks <- function(x) {
  force(x)
  # --- 式が真か（形が違って止まるときは偽）（../contract/tests/types.json）---
  check <- function(expr) tryCatch(isTRUE(expr), error = function(e) FALSE)
  is_kind <- list(
    integer = function(v) is.integer(v), text = function(v) is.character(v),
    decimal = function(v) is.numeric(v), float = function(v) is.numeric(v),
    boolean = function(v) is.logical(v), date = function(v) inherits(v, "Date"),
    datetime = function(v) inherits(v, "POSIXct"), bigint = function(v) inherits(v, "integer64")
  )
  types <- vapply(names(ODBC_TYPE_COLUMNS), function(name) {
    check(is_kind[[ODBC_TYPE_COLUMNS[[name]]]](x[[name]]))
  }, logical(1))
  results <- c(
    columns = check(identical(names(x), names(ODBC_TYPE_COLUMNS))),
    rows = check(nrow(x) == 5L),
    stats::setNames(types, paste0(names(ODBC_TYPE_COLUMNS), ":type")),
    `big:exact` = check(inherits(x[["big"]], "integer64") &&
                          all(x[["big"]][c(1L, 5L)] == bit64::as.integer64(
                            c("9007199254740993", "-9007199254740993")))),
    nulls = check(nrow(x) >= 3L && all(c("amount", "day", "big") %in% names(x)) &&
                    is.na(x[["amount"]][3L]) && is.na(x[["day"]][3L]) && is.na(x[["big"]][3L])),
    `label:quote` = check(identical(x[["label"]][2L], 'カンマ,と"引用符"')),
    `amount:value` = check(is.numeric(x[["amount"]]) && x[["amount"]][1L] == 12.5)
  )
  details <- c(rep("", 2L), unname(ODBC_TYPE_COLUMNS), rep("", 4L))
  odbc_check_row(names(results), ifelse(results, "PASS", "FAIL"), details)
}

# --- 自作データの型と整数の精度を確かめる（既定で結果を CSV に書く。FALSE は記録をほかで残すとき）（../README.md「確認」）---
odbc_check_types <- function(write = TRUE) {
  odbc_run_check("types-check", function() odbc_type_checks(odbc_query(ODBC_TYPES_SQL)),
                 "自作データの ODBC 型または値が期待と違います。", write)
  cat("SQL SERVER TYPES OK\n")
  invisible(TRUE)
}

#: 読み取り専用の検査で見る権限と、許されていてよいか（SELECT だけ）。
ODBC_PERMISSIONS <- c(SELECT = 1L, INSERT = 0L, UPDATE = 0L, DELETE = 0L, ALTER = 0L,
                      CONTROL = 0L)

# --- 権限の問い合わせの結果を、権限ごとの表にする（形が違えば 1 行の FAIL）（../README.md「確認」）---
odbc_permission_checks <- function(value) {
  names_expected <- paste0("can_", tolower(names(ODBC_PERMISSIONS)))
  names_expected[1L] <- "can_read"
  if (identical(names(value), names_expected) && nrow(value) == 1L && !anyNA(value)) {
    allowed <- suppressWarnings(as.integer(unlist(value[1, ], use.names = FALSE)))
    if (length(allowed) == length(ODBC_PERMISSIONS) && !anyNA(allowed)) {
      return(odbc_check_row(names(ODBC_PERMISSIONS),
                            ifelse(allowed == ODBC_PERMISSIONS, "PASS", "FAIL"),
                            paste0("allowed=", allowed, " expected=", ODBC_PERMISSIONS)))
    }
  }
  odbc_check_row("permissions", "FAIL", "対象表の権限を確認できません")
}

# --- 対象表に対する今の権限が、読み取りだけかを調べる（データは変えない。既定で結果を CSV に書く）（../README.md「確認」）---
odbc_readonly_check <- function(table = "dbo.connection_fixture", write = TRUE) {
  sql <- paste0("SELECT ", paste0("HAS_PERMS_BY_NAME(?, 'OBJECT', '", names(ODBC_PERMISSIONS),
                                  "') AS ", c("can_read", paste0("can_", tolower(
                                    names(ODBC_PERMISSIONS)[-1L]))), collapse = ", "))
  odbc_run_check("readonly-check", function() {
    odbc_permission_checks(odbc_query(sql, params = rep(list(table), length(ODBC_PERMISSIONS))))
  }, "対象表の読み取り専用権限を確認できません。", write)
  cat("SQL SERVER READ-ONLY OK\n")
  invisible(TRUE)
}

# --- 接続の検査（master で SELECT 1。データの有無によらない。既定で結果を CSV に書く。FALSE は記録をほかで残すとき）（../README.md「使い方」）---
odbc_check <- function(write = TRUE) {
  odbc_run_check("check", function() {
    probe <- odbc_query("SELECT 1 AS ok", database = "master")
    ok <- identical(names(probe), "ok") && nrow(probe) == 1L && !is.na(probe$ok[1]) &&
      is.numeric(probe$ok) && probe$ok[1] == 1
    odbc_check_row("select_1", if (isTRUE(ok)) "PASS" else "FAIL")
  }, "SELECT 1 の結果が想定と違います。", write)
  cat("SQL SERVER ODBC OK\n")
  invisible(TRUE)
}

# --- 接続の失敗を、生のメッセージを出さずに分類する（../README.md「使い方」）---
odbc_classify_error <- function(message) {
  if (grepl("certificate|ssl|tls|証明書", message, ignore.case = TRUE)) {
    return("証明書または暗号化設定を確認")
  }
  if (grepl("login failed|authentication|28000|18456", message, ignore.case = TRUE)) {
    return("認証情報または利用者権限を確認")
  }
  "接続先・ドライバー・データベース設定を確認"
}

# --- 段階ごとの診断（接続先・パスワード・生のエラーは出さない。既定で結果を CSV に書く）（../README.md「使い方」）---
odbc_diagnose <- function(write = TRUE) {
  rows <- list()
  trusted <- tryCatch(odbc_trusted(), error = function(e) FALSE)
  password <- trusted || nzchar(Sys.getenv("LAB_SQL_PASSWORD"))
  rows[[length(rows) + 1L]] <- c("credentials", if (password) "PASS" else "FAIL",
      if (trusted) "パスワードを使わない認証" else if (password) "設定済み" else
        "LAB_SQL_PASSWORD が未設定")
  packages <- requireNamespace("DBI", quietly = TRUE) && requireNamespace("odbc", quietly = TRUE)
  rows[[length(rows) + 1L]] <- c("packages", if (packages) "PASS" else "FAIL", "DBI・odbc を確認")
  settings <- odbc_settings()
  drivers <- if (packages) {
    tryCatch(odbc::odbcListDrivers()$name, error = function(e) character())
  } else {
    character()
  }
  driver_ok <- settings$driver %in% drivers
  rows[[length(rows) + 1L]] <- c("driver",
      if (!packages) "SKIP" else if (driver_ok) "PASS" else "FAIL",
      if (!packages) "パッケージ未確認" else if (driver_ok) "ドライバーを確認" else "ODBC ドライバーを確認")
  parts <- regmatches(settings$server, regexec("^tcp:([^,]+),([0-9]+)$", settings$server))[[1L]]
  tcp <- length(parts) == 3L && as.numeric(parts[3L]) >= 1 && as.numeric(parts[3L]) <= 65535
  network <- FALSE
  if (tcp) {
    network <- tryCatch({
      con <- suppressWarnings(socketConnection(parts[2L], port = as.integer(parts[3L]),
                                               open = "r+", timeout = 2))
      close(con)
      TRUE
    }, error = function(e) FALSE)
    rows[[length(rows) + 1L]] <- c("network", if (network) "PASS" else "FAIL",
        if (network) "TCP 接続を確認" else "接続先・ポートを確認")
  } else {
    rows[[length(rows) + 1L]] <- c("network", "SKIP", "tcp:host,port 形式以外は未検査")
  }
  if (password && packages && driver_ok && (network || !tcp)) {
    error <- tryCatch({
      invisible(utils::capture.output(odbc_check(write = FALSE)))
      NULL
    }, error = function(e) conditionMessage(e))
    rows[[length(rows) + 1L]] <- c("connection", if (is.null(error)) "PASS" else "FAIL",
        if (is.null(error)) "ODBC 接続と SELECT 1 を確認" else odbc_classify_error(error))
  } else {
    rows[[length(rows) + 1L]] <- c("connection", "SKIP", "前段の検査を確認")
  }
  result <- as.data.frame(do.call(rbind, rows), stringsAsFactors = FALSE)
  names(result) <- c("stage", "status", "detail")
  cat("stage,status,detail\n")
  cat(sprintf("%s,%s,%s\n", result$stage, result$status, result$detail), sep = "")
  if (write) {
    odbc_write_check("diagnose", odbc_check_row(result$stage, result$status, result$detail))
  }
  invisible(result)
}
