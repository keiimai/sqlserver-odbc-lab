# --- 接続・取得・CSV・集計のテスト（対：tests/test_odbc.py、README.md「テスト」）---

# --- R/ を別の環境に読み、odbc_query() を差し替えられるようにする（README.md「テスト」）---
load_odbc <- function(query = function(sql, database = NULL) stop("not mocked")) {
  env <- new.env()
  for (path in list.files("../../R", pattern = "[.][Rr]$", full.names = TRUE)) sys.source(path, env)
  env$odbc_query <- query
  env
}

# --- 約束事の見本（../contract/tests/types.json）を、R の型の data.frame にする（README.md「テスト」）---
golden_types <- function(env) {
  spec <- jsonlite::read_json(env$contract_path("tests", "types.json"))
  # --- i 番目の列を、見本の種類どおりの R の型にする（../contract/tests/types.json）---
  column <- function(i) {
    values <- lapply(spec$rows, function(row) row[[i]])
    missing <- vapply(values, is.null, logical(1))
    values[missing] <- NA
    text <- as.character(unlist(values))
    switch(spec$columns[[i]]$type,
           integer = as.integer(text),
           text = text,
           decimal = as.numeric(text),
           float = as.numeric(text),
           boolean = as.logical(unlist(values)),
           date = as.Date(text),
           datetime = as.POSIXct(text, tz = "UTC", format = "%Y-%m-%d %H:%M:%OS"),
           bigint = bit64::as.integer64(text))
  }
  data <- lapply(seq_along(spec$columns), column)
  names(data) <- vapply(spec$columns, function(x) x$name, character(1))
  as.data.frame(data, stringsAsFactors = FALSE)
}

# --- ファイルをバイト列で読む（見本の CSV とバイト単位で比べる）（README.md「テスト」）---
read_bytes <- function(path) readBin(path, "raw", file.info(path)$size)

# --- 共通の入力例で集計結果と入力エラーを確かめる（../contract/tests/fixture-summary-cases.json）---
test_that("共通入力の集計と入力エラーを判定する", {
  env <- load_odbc()
  cases <- jsonlite::read_json(env$contract_path("tests", "fixture-summary-cases.json"))$cases
  for (case in cases) {
    rows <- case$rows
    keys <- if (length(rows)) unique(unlist(lapply(rows, names))) else c("category", "score")
    frame <- as.data.frame(lapply(keys, function(key) {
      values <- lapply(rows, `[[`, key)
      present <- Filter(Negate(is.null), values)
      if (length(present) && all(vapply(present, is.logical, logical(1)))) {
        vapply(values, function(x) if (is.null(x)) NA else as.logical(x), logical(1))
      } else if (length(present) && all(vapply(present, is.numeric, logical(1)))) {
        vapply(values, function(x) if (is.null(x)) NA_real_ else as.numeric(x), numeric(1))
      } else {
        vapply(values, function(x) if (is.null(x)) NA_character_ else as.character(x), "")
      }
    }), stringsAsFactors = FALSE)
    names(frame) <- keys
    if (isTRUE(case$error)) {
      expect_error(env$fixture_summary(frame), info = case$name)
    } else {
      actual <- env$fixture_summary(frame)
      expected <- case$expected
      want <- data.frame(category = vapply(expected, `[[`, "", 1L),
                         row_count = vapply(expected, function(row) as.integer(row[[2L]]), 0L),
                         total_score = vapply(expected, function(row) as.integer(row[[3L]]), 0L))
      expect_equal(actual, want, info = case$name)
    }
  }
})

# --- 接続の既定は約束事から読み、証明書はラボの接続先だけ信頼する（README.md「テスト」）---
test_that("接続の既定は約束事から読み、ラボの接続先だけ証明書を既定で信頼する", {
  env <- load_odbc()
  defaults <- env$contract_connection()
  withr::local_envvar(LAB_SQL_SERVER = defaults$container_server, LAB_TRUST_SERVER_CERTIFICATE = NA)
  expect_identical(env$odbc_settings()$trust_server_certificate, "yes")
  withr::local_envvar(LAB_SQL_SERVER = paste0(defaults$container_server, "\n"))
  expect_identical(env$odbc_settings()$trust_server_certificate, "no")
  withr::local_envvar(LAB_TRUST_SERVER_CERTIFICATE = "yes")
  expect_identical(env$odbc_settings()$trust_server_certificate, "yes")
  withr::local_envvar(LAB_TRUST_SERVER_CERTIFICATE = NA)
  withr::local_envvar(LAB_SQL_SERVER = "tcp:db.example.org,1433")
  expect_identical(env$odbc_settings()$trust_server_certificate, "no")
  withr::local_envvar(LAB_SQL_SERVER = NA, LAB_SQL_PORT = "15000", LAB_SQL_DATABASE = NA,
                      LAB_SQL_USER = NA, LAB_ODBC_DRIVER = NA)
  settings <- env$odbc_settings()
  expect_identical(settings$server, paste0("tcp:", defaults$host, ",15000"))
  expect_identical(settings[c("database", "uid", "driver")],
                   list(database = defaults$database, uid = defaults$user,
                        driver = defaults$driver))
  expect_identical(settings$trust_server_certificate, "yes")
})

# --- 独自のラボ接続先パターンを接続先全体と照合する（README.md「テスト」）---
test_that("独自のラボ接続先パターンは接続先の文字列全体と照合する", {
  env <- load_odbc()
  defaults <- env$contract_connection()
  defaults$local_server_pattern <- "sql|sqlserver|dev.*"
  dir <- withr::local_tempdir()
  yaml::write_yaml(defaults, file.path(dir, "connection.yaml"))
  withr::local_envvar(LAB_CONTRACT_DIR = dir, LAB_TRUST_SERVER_CERTIFICATE = NA)
  servers <- list(
    yes = c("sql", "sqlserver", "dev01"),
    no = c("tcp:sqlserver,1433", "prefix-sqlserver", "sql-backup", "sqlserver\n", "dev\n01")
  )
  for (trust in names(servers)) {
    for (server in servers[[trust]]) {
      withr::local_envvar(LAB_SQL_SERVER = server)
      expect_identical(env$odbc_settings()$trust_server_certificate, trust)
    }
  }
})

# --- compose.yaml の接続の既定が、約束事と食い違わない（README.md「テスト」）---
test_that("compose.yaml の既定が、約束事の接続の既定と食い違わない", {
  env <- load_odbc()
  defaults <- env$contract_connection()
  own <- suppressWarnings(yaml::read_yaml("../../compose.yaml"))$services$rstudio$environment
  expect_identical(own$LAB_SQL_SERVER,
                   sprintf("${LAB_SQL_SERVER:-%s}", defaults$container_server))
  expect_identical(own$LAB_SQL_DATABASE, sprintf("${LAB_SQL_DATABASE:-%s}", defaults$database))
  db_compose <- env$contract_path("..", "sqlserver", "compose.yaml")
  skip_if_not(file.exists(db_compose), "../sqlserver が見えない（LAB_CONTRACT_DIR で約束事を別の場所に置いたときなど）")
  db <- yaml::read_yaml(db_compose)$services$sqlserver
  expect_identical(db$ports[[1]],
                   sprintf("${LAB_PUBLISH_ADDRESS:-127.0.0.1}:${LAB_SQL_PORT:-%d}:1433",
                           defaults$port))
})

# --- compose.yaml の時刻帯とスレッド数が、約束事と食い違わない（README.md「テスト」）---
test_that("compose.yaml の時刻帯とスレッド数が、約束事の実行環境の決まりと食い違わない", {
  env <- load_odbc()
  runtime <- yaml::read_yaml(env$contract_path("runtime.yaml"))
  own <- suppressWarnings(yaml::read_yaml("../../compose.yaml"))$services$rstudio$environment
  expect_identical(own$TZ, runtime$timezone)
  for (name in unlist(runtime$thread_variables)) {
    expect_identical(own[[name]], as.character(runtime$threads), label = name)
  }
})

# --- 接続文字列に足す設定は「キー=値;…」で読み、Trusted_Connection=yes ならパスワードを求めない（README.md「テスト」）---
test_that("LAB_ODBC_EXTRA を読み、Trusted_Connection=yes ならパスワードを求めない", {
  env <- load_odbc()
  expect_identical(env$odbc_extra(""), list())
  expect_identical(env$odbc_extra(" Trusted_Connection = yes ; ServerSPN=MSSQLSvc/db:1433;"),
                   list(Trusted_Connection = "yes", ServerSPN = "MSSQLSvc/db:1433"))
  expect_error(env$odbc_extra("novalue"), "キー=値")
  expect_true(env$odbc_trusted(list(trusted_connection = "YES")))
  expect_false(env$odbc_trusted(list(Encrypt = "yes")))
  withr::local_envvar(LAB_SQL_PASSWORD = NA,
                      LAB_ODBC_EXTRA = "\u3000Trusted_Connection\u00a0=\u00a0yes\u3000;App=A B")
  calls <- list()
  testthat::local_mocked_bindings(dbConnect = function(...) {
    calls[[length(calls) + 1L]] <<- list(...)
  }, .package = "DBI")
  env$odbc_connect()
  expect_length(calls, 1L)
  expect_identical(calls[[1L]]$Trusted_Connection, "yes")
  expect_identical(calls[[1L]]$App, "A B")
  expect_false(any(c("uid", "pwd") %in% names(calls[[1L]])))
})

# --- パスワードが無ければ接続しない（README.md「テスト」）---
test_that("パスワードが無ければ接続しない", {
  env <- load_odbc()
  withr::local_envvar(LAB_SQL_PASSWORD = NA)
  expect_error(env$odbc_connect(), "LAB_SQL_PASSWORD")
})

# --- database を渡せば、空でもそれを使う（README.md「テスト」）---
test_that("database を渡せば、空でも設定のデータベースより先に使う", {
  env <- load_odbc()
  seen <- NULL
  testthat::local_mocked_bindings(dbConnect = function(...) seen <<- list(...), .package = "DBI")
  withr::local_envvar(LAB_SQL_PASSWORD = "test", LAB_ODBC_EXTRA = NA)
  env$odbc_connect(database = "")
  expect_identical(seen$database, "")
  expect_identical(seen$pwd, "test")
})

# --- 接続の検査は master で SELECT 1 を確かめる（README.md「テスト」）---
test_that("接続の検査は master で SELECT 1 を確かめる", {
  seen <- NULL
  env <- load_odbc(function(sql, database = NULL) {
    seen <<- list(sql = sql, database = database)
    data.frame(ok = 1L)
  })
  expect_output(env$odbc_check(write = FALSE), "SQL SERVER ODBC OK")
  expect_identical(seen$sql, "SELECT 1 AS ok")
  expect_identical(seen$database, "master")
  env$odbc_query <- function(sql, database = NULL) data.frame(ok = 0L)
  expect_error(env$odbc_check(write = FALSE), "SELECT 1")
  env$odbc_query <- function(sql, database = NULL) data.frame(ok = 1.5)
  expect_error(env$odbc_check(write = FALSE), "SELECT 1")
  env$odbc_query <- function(sql, database = NULL) data.frame(ok = TRUE)
  dir <- local_checks_dir()
  expect_error(suppressMessages(env$odbc_check()), "SELECT 1")
  written <- list.files(dir, pattern = "_check[.]csv$", full.names = TRUE)
  expect_length(written, 1L)
  rejected <- lab_test_read_csv(written)
  expect_identical(rejected$check, "select_1")
  expect_identical(rejected$status, "FAIL")
  env$odbc_query <- function(sql, database = NULL) data.frame(other = 1L)
  expect_error(env$odbc_check(write = FALSE), "SELECT 1")
})

# --- 見本の値を書いた CSV が、見本の CSV とバイト単位で同じになる（README.md「テスト」）---
test_that("CSV の書き方: 見本の値を書くと、約束事の見本の CSV とバイト単位で同じになる", {
  skip_if_not_installed("bit64")
  env <- load_odbc()
  path <- withr::local_tempfile(fileext = ".csv")
  env$contract_write_csv(golden_types(env), path)
  expect_identical(read_bytes(path), read_bytes(env$contract_path("tests", "types.csv")))
})

# --- 集計の期待値を書き直すと、元のファイルと同じバイトになる（README.md「テスト」）---
test_that("CSV の書き方: 集計の期待値を書き直すと、元のファイルと同じバイトになる", {
  env <- load_odbc()
  path <- withr::local_tempfile(fileext = ".csv")
  env$contract_write_csv(env$fixture_expected(), path)
  expect_identical(read_bytes(path),
                   read_bytes(env$contract_path("tests", "fixture-summary.csv")))
})

# --- 数は 15 桁の %g、日時は壁時計、書けない型と有限でない数は止める（README.md「テスト」）---
test_that("CSV の書き方: 数は 15 桁の %g、書けない型と有限でない数は止める", {
  env <- load_odbc()
  expect_identical(env$contract_csv_field(c(0.0001, 1e15, 1 / 3, -0.5, NA), "x"),
                   c("0.0001", "1e+15", "0.333333333333333", "-0.5", ""))
  expect_error(env$contract_csv_field(c(1, Inf), "x"), "有限でない")
  expect_error(env$contract_csv_field(list(1), "x"), "書けない型")
  stamp <- as.POSIXct("2026-01-02 03:04:05.999999", tz = "UTC")
  expect_identical(env$contract_csv_field(stamp, "x"), "2026-01-02 03:04:05.999999")
  tokyo <- as.POSIXct("2026-01-02 03:04:05", tz = "Asia/Tokyo")
  expect_identical(env$contract_csv_field(tokyo, "x"), "2026-01-02 03:04:05")
})

# --- 書けない値がある列を報告し、指定された見出しを保つ（README.md「テスト」）---
test_that("CSV の列名をエラー文と見出しに使う", {
  env <- load_odbc()
  path <- file.path(withr::local_tempdir(), "data.csv")
  for (value in c(Inf, -Inf)) {
    expect_error(env$contract_write_csv(data.frame(id = 1, score = value), path),
                 "score 列に有限でない数があります。", fixed = TRUE)
  }
  unsupported <- data.frame(id = 1)
  unsupported$score <- list(1)
  expect_error(env$contract_write_csv(unsupported, path),
               "score 列は CSV に書けない型です（list）。", fixed = TRUE)
  expect_false(file.exists(path))
  env$contract_write_csv(list("a b" = 1, score = 2), path)
  expected <- c(as.raw(c(0xef, 0xbb, 0xbf)), charToRaw("\"a b\",\"score\"\n1,2\n"))
  expect_identical(read_bytes(path), expected)
  env$contract_write_csv(matrix(1:2, nrow = 1L), path)
  expect_identical(lab_test_read_csv(path), data.frame(V1 = 1L, V2 = 2L))
  env$as.data.frame.fixture_table <- function(x) data.frame(score = x$points)
  env$contract_write_csv(structure(list(points = 3L), class = "fixture_table"), path)
  expect_identical(lab_test_read_csv(path), data.frame(score = 3L))
})

# --- 取得した表を約束事の CSV に書くと、見本と同じバイトになる（README.md「テスト」）---
test_that("取得した表を約束事の CSV に書くと、見本と同じバイトになる", {
  dir <- withr::local_tempdir()
  env <- load_odbc()
  rows <- data.frame(fixture_id = 1:3, category = c("alpha", "beta", "alpha"),
                     score = c(3L, 8L, 4L))
  dest <- file.path(dir, "fixture.csv")
  env$contract_write_csv(rows, dest)
  expect_identical(read_bytes(dest), read_bytes(env$contract_path("tests", "fixture.csv")))
})

# --- 集計は文字コード順で、約束事の期待値と同じになる（README.md「テスト」）---
test_that("集計は category の文字コード順で、約束事の期待値と同じになる", {
  env <- load_odbc()
  data <- lab_test_read_csv(env$contract_path("tests", "fixture.csv"))
  expect_identical(env$fixture_summary(data[3:1, ]), env$fixture_expected())
  for (columns in list("category", "score", character())) {
    missing <- paste(setdiff(c("category", "score"), columns), collapse = "・")
    expect_error(env$fixture_summary(data[columns]), paste0("列がありません: ", missing),
                 fixed = TRUE)
  }
  data$score[1] <- NA
  expect_error(env$fixture_summary(data), "欠損")
})

# --- 複数の違反の順と、文字列・数値の score の条件を確かめる（README.md「テスト」）---
test_that("集計は列の優先順、端の空白、数値の欠損・整数値を確かめる", {
  env <- load_odbc()
  # --- 指定した入力で自作データを集計する（README.md「テスト」）---
  run <- function(score, category = "x") {
    env$fixture_summary(data.frame(category = category, score = score))
  }
  expect_error(run("", 1L), "category は文字列にしてください。", fixed = TRUE)
  for (scores in list(c("abc", NA_character_), c(NA_character_, "abc"))) {
    expect_error(run(scores), "category か score に欠損があります。", fixed = TRUE)
  }
  expect_error(run("　3　"), "score は整数にしてください。", fixed = TRUE)
  expect_identical(run(" \t\r\n3\n\r\t ")$total_score, 3L)
  expect_identical(run(3.0)$total_score, 3L)
  expect_error(run(NaN), "category か score に欠損があります。", fixed = TRUE)
  for (score in c(Inf, -Inf, 3.1, 2147483648)) {
    expect_error(run(score), "score は 32 ビット整数にしてください。", fixed = TRUE)
  }
})

# --- SQL BIGINT の score を変換前の値と欠損で判定する（README.md「テスト」）---
test_that("SQL BIGINT の score は共通の整数範囲で集計できる", {
  env <- load_odbc()
  # --- 指定した BIGINT で自作データを集計する（README.md「テスト」）---
  run <- function(score) {
    env$fixture_summary(data.frame(category = "x", score = bit64::as.integer64(score)))
  }
  for (score in c("-2147483647", "3", "2147483647")) {
    expect_identical(run(score)$total_score, as.integer(score))
  }
  for (score in c("-2147483648", "2147483648", "-9007199254740993", "9007199254740993")) {
    expect_error(run(score), "score は 32 ビット整数にしてください。", fixed = TRUE)
  }
  expect_error(run(NA_character_), "category か score に欠損があります。", fixed = TRUE)
})

# --- 空の取得結果も、集計段から見出しのある CSV を出す（README.md「テスト」）---
test_that("必須列を持つ整数型の空表を集計して見出しを出せる", {
  env <- load_odbc()
  path <- file.path(withr::local_tempdir(), "summary.csv")
  data <- data.frame(category = integer(), score = integer())
  result <- env$odbc_stage_summary(data, function(value) env$contract_write_csv(value, path))
  expected <- data.frame(category = character(), row_count = integer(), total_score = integer())
  expect_identical(result, list(status = "FAIL", detail = "期待値と違う", value = expected))
  expect_identical(readLines(path, encoding = "UTF-8"), '"category","row_count","total_score"')
})

# --- 集計する列の重複は、行を読んだりコールバックへ渡したりする前に検出する（README.md「テスト」）---
test_that("集計の段は必須列の重複を空表でも検出する", {
  env <- load_odbc()
  first <- data.frame(category = "x", score = 1L)
  called <- FALSE
  # --- 段が返す集計結果を控える（README.md「テスト」）---
  collect <- function(value) called <<- TRUE
  for (duplicate in c("category", "score")) {
    data <- first
    data$other <- if (duplicate == "category") "y" else 9L
    names(data)[3L] <- duplicate
    for (empty in c(FALSE, TRUE)) {
      rows <- if (empty) integer() else 1L
      input <- data[rows, , drop = FALSE]
      names(input) <- names(data)
      expect_error(env$odbc_stage_summary(input, collect), "取得結果の列名が不正です。", fixed = TRUE)
      expect_false(called)
    }
  }
  extras <- data.frame(first, extra = 1L, extra = 9L, check.names = FALSE)
  expect_identical(env$odbc_stage_summary(extras, collect)$value, env$fixture_summary(first))
  expect_true(called)
})

# --- 分割して数えた大きい件数を、まとめて読んだ件数と照合し CSV にも正確に書く（README.md「テスト」）---
test_that("分割集計の大きな件数は判定と CSV の末尾の桁まで保つ", {
  env <- load_odbc()
  path <- file.path(withr::local_tempdir(), "chunk.csv")
  empty <- env$fixture_chunk_start()
  env$odbc_each_chunk <- function(sql, handler, ...) {
    handler(env$FIXTURE_COLUMNS, data.frame(fixture_id = 1L, category = "x", score = NA_integer_))
  }
  starts <- list(.Machine$integer.max, bit64::as.integer64("9007199254740992"),
                 bit64::as.integer64("9223372036854775806"))
  ends <- list(2^31, bit64::as.integer64("9007199254740993"),
               bit64::as.integer64("9223372036854775807"))
  for (i in seq_along(starts)) {
    env$fixture_chunk_start <- function() {
      empty$n_rows <- empty$missing_score <- starts[[i]]
      empty
    }
    count <- as.character(ends[[i]])
    result <- env$odbc_stage_chunk("SELECT ...", list(), 1L, ends[[i]])
    expect_identical(c(result$status, result$detail), c("PASS", paste0("rows=", count)))
    table <- result$value$table
    expect_identical(as.character(table$n_rows), count)
    expect_identical(as.character(table$missing_score), count)
    env$contract_write_csv(table, path)
    expect_identical(readLines(path, encoding = "UTF-8")[2], paste0(count, ",", count, ",,"))
    mismatch <- env$odbc_stage_chunk("SELECT ...", list(), 1L, starts[[i]])
    expect_identical(mismatch$status, "FAIL")
  }
})

# --- score の合計が 32 ビット整数を超えたら止め、範囲内なら整数で返す（Python と同じ）（README.md「テスト」）---
test_that("score の合計が 32 ビット整数の範囲を超えたら止め、範囲内なら整数で返す", {
  env <- load_odbc()
  over <- data.frame(category = c("x", "x"), score = c(2147483647L, 1L))
  expect_error(env$fixture_summary(over), "score の合計が 32 ビット整数の範囲外です。",
               fixed = TRUE)
  inside <- data.frame(category = c("x", "x", "x"), score = c(2147483647L, 1L, -1L))
  expect_identical(env$fixture_summary(inside)$total_score, 2147483647L)
})

# --- 接続の失敗は、生のメッセージを出さずに分類する（README.md「テスト」）---
test_that("接続の失敗は、生のメッセージを出さずに分類する", {
  env <- load_odbc()
  expect_match(env$odbc_classify_error("SSL Provider: certificate verify failed"), "証明書")
  expect_match(env$odbc_classify_error("Login failed for user 'sa'"), "認証")
  expect_match(env$odbc_classify_error("TCP Provider: timeout"), "接続先")
})

# --- SQL Server から取得した表の CSV を見本と照合する（README.md「テスト」）---
check_live_csv_matches_sample <- function(name) {
  dest <- withr::local_tempfile(fileext = ".csv")
  sql <- readLines(contract_path("tests", paste0("extract-", name, ".sql")), encoding = "UTF-8")
  contract_write_csv(odbc_query(paste(sql, collapse = "\n")), dest)
  sample <- contract_path("tests", paste0(name, ".csv"))
  expect_identical(read_bytes(dest), read_bytes(sample), label = name)
}

# --- 実接続で接続用データの CSV を見本と照合する（README.md「テスト」）---
test_that("実接続で接続用データの CSV が見本と一致する", {
  skip_if_not(identical(Sys.getenv("LAB_SQL_INTEGRATION"), "1"), "実接続は明示的に有効にする")
  expect_output(odbc_check(write = FALSE), "SQL SERVER ODBC OK")
  check_live_csv_matches_sample("fixture")
})

# --- 実接続で型の検査と型見本の CSV を確かめる（README.md「テスト」）---
test_that("実接続で型見本の検査が通り、CSV が見本と一致する", {
  skip_if_not(identical(Sys.getenv("LAB_SQL_INTEGRATION"), "1"), "実接続は明示的に有効にする")
  if (identical(Sys.getenv("LAB_EXPECT_READONLY"), "1")) {
    sql <- paste("SELECT COALESCE(HAS_PERMS_BY_NAME('dbo.type_fixture', 'OBJECT', 'SELECT'), 0)",
                 "AS can_select")
    access <- odbc_query(sql)
    skip_if(identical(access, data.frame(can_select = 0L)), "dbo.type_fixture の SELECT 権限が無い")
    expect_identical(access, data.frame(can_select = 1L))
  }
  expect_true(odbc_check_types(write = FALSE))
  check_live_csv_matches_sample("types")
})

# --- 型と値の検査を項目別の判定で確かめる（../contract/tests/types.json）---
test_that("型の検査は項目ごとの表になり、見本の値なら全部 PASS、型が違えばその項目が FAIL", {
  env <- load_odbc()
  data <- golden_types(env)
  table <- env$odbc_type_checks(data)
  expect_identical(names(table), c("check", "status", "detail"))
  expect_identical(table$check[1:4], c("columns", "rows", "id:type", "label:type"))
  expect_true(all(table$status == "PASS"))
  data$big <- suppressWarnings(as.numeric(data$big))
  bad <- env$odbc_type_checks(data)
  expect_identical(bad$check[bad$status == "FAIL"], c("big:type", "big:exact"))
})

# --- 空の結果を含め、列名・型・値に基づく判定を確かめる（README.md「テスト」）---
test_that("型は空の列でも判定し、値は列名・実在する行・正確な見本で判定する", {
  env <- load_odbc()
  data <- golden_types(env)
  # --- 型の検査結果を項目名で引けるようにする（README.md「テスト」）---
  status <- function(x) {
    table <- env$odbc_type_checks(x)
    stats::setNames(table$status, table$check)
  }
  for (size in 0:2) {
    short <- status(utils::head(data, size))
    expect_identical(unname(short[c("label:type", "rows", "nulls")]), c("PASS", "FAIL", "FAIL"))
  }
  data$label[1] <- NA_character_
  expect_identical(status(data)[["label:type"]], "PASS")
  wrong <- data
  wrong$label <- seq_len(nrow(data))
  expect_identical(status(wrong)[["label:type"]], "FAIL")
  reordered <- status(data[rev(names(data))])
  expect_identical(names(reordered)[reordered != "PASS"], "columns")
  renamed <- data
  selected <- names(renamed) %in% c("label", "amount", "big")
  names(renamed)[selected] <- paste0(names(renamed)[selected], "_backup")
  value_checks <- c("big:exact", "nulls", "label:quote", "amount:value")
  expect_identical(unname(status(renamed)[value_checks]), rep("FAIL", length(value_checks)))
  data$label <- NULL
  expect_identical(status(data)[["label:quote"]], "FAIL")
  data$amount[1] <- 12.500000001
  data$big <- as.character(data$big)
  expect_identical(unname(status(data)[c("amount:value", "big:exact")]), c("FAIL", "FAIL"))
  data$day[3] <- as.Date("2026-01-01")
  expect_identical(status(data)[["nulls"]], "FAIL")
})

# --- 型の取得が止まれば、問い合わせの失敗を一度だけ記録する（README.md「テスト」）---
test_that("型の取得に失敗したら1回で元のエラーを返し、query の失敗を記録する", {
  dir <- local_checks_dir()
  calls <- 0L
  env <- load_odbc(function(sql) {
    expect_identical(sql, env$ODBC_TYPES_SQL)
    calls <<- calls + 1L
    stop("SQL Server 229")
  })
  expect_error(suppressMessages(env$odbc_check_types()), "SQL Server 229")
  expect_identical(calls, 1L)
  written <- list.files(dir, pattern = "_types-check[.]csv$", full.names = TRUE)
  expect_length(written, 1L)
  table <- lab_test_read_csv(written)
  expect_identical(table$check, "query")
  expect_identical(table$status, "FAIL")
  expect_error(env$odbc_stage_types(), "SQL Server 229")
  expect_identical(calls, 2L)
})

# --- 権限の検査は権限ごとの表になり、形が違えば 1 行の FAIL（README.md「テスト」）---
test_that("権限の検査は権限ごとの表になり、形が違えば 1 行の FAIL", {
  env <- load_odbc()
  value <- data.frame(can_read = 1L, can_insert = 1L, can_update = 0L, can_delete = 0L,
                      can_alter = 0L, can_control = 0L)
  table <- env$odbc_permission_checks(value)
  expect_identical(table$check, c("SELECT", "INSERT", "UPDATE", "DELETE", "ALTER", "CONTROL"))
  expect_identical(table$status[1:2], c("PASS", "FAIL"))
  expect_identical(table$detail[2], "allowed=1 expected=0")
  shape <- env$odbc_permission_checks(data.frame(other = 1L))
  expect_identical(unlist(shape[1, ], use.names = FALSE),
                   c("permissions", "FAIL", "対象表の権限を確認できません"))
})

# --- 権限の応答が不正なら permissions の失敗を1件記録する（README.md「テスト」）---
test_that("数値にできない権限応答は permissions の失敗を1件記録する", {
  for (bad in list(NaN, "unknown")) {
    dir <- local_checks_dir()
    env <- load_odbc(function(...) {
      data.frame(can_read = 1L, can_insert = 0L, can_update = 0L, can_delete = bad,
                 can_alter = 0L, can_control = 0L)
    })
    expect_error(suppressMessages(env$odbc_readonly_check()),
                 "^対象表の読み取り専用権限を確認できません。$")
    written <- list.files(dir, pattern = "_readonly-check[.]csv$", full.names = TRUE)
    expect_length(written, 1L)
    expect_identical(readLines(written, encoding = "UTF-8")[-1],
                     '"permissions","FAIL","対象表の権限を確認できません"')
  }
})

# --- 検査は既定で、成否によらず結果を CSV に書き、繋がらないときの元のエラーは残す（README.md「テスト」）---
test_that("検査は既定で成否によらず CSV に書き、繋がらないときは元のエラーで止まる", {
  dir <- local_checks_dir()
  results <- Sys.getenv("LAB_RESULTS_FILE")
  env <- load_odbc(function(sql, database = NULL) data.frame(ok = 1L))
  expect_output(suppressMessages(env$odbc_check()), "SQL SERVER ODBC OK")
  written <- list.files(dir, pattern = "_check[.]csv$", full.names = TRUE)
  expect_length(written, 1L)
  expect_identical(sub("^﻿", "", readLines(written, encoding = "UTF-8")),
                   c("\"check\",\"status\",\"detail\"", "\"select_1\",\"PASS\",\"\""))
  unlink(written)
  env$odbc_query <- function(sql, database = NULL) stop("Login failed for user 'x'")
  expect_error(suppressMessages(env$odbc_check()), "Login failed")
  failed <- readLines(list.files(dir, full.names = TRUE), encoding = "UTF-8")
  expect_match(failed[2], "\"query\",\"FAIL\",\"認証情報または利用者権限を確認\"", fixed = TRUE)
  env$odbc_query <- function(sql, params = NULL, ...) {
    data.frame(can_read = 1L, can_insert = 1L, can_update = 1L, can_delete = 1L,
               can_alter = 1L, can_control = 1L)
  }
  expect_error(suppressMessages(env$odbc_readonly_check()), "読み取り専用権限")
  expect_length(list.files(dir, pattern = "_readonly-check[.]csv$"), 1L)
  summary <- lab_test_read_csv(results)
  expect_identical(summary$kind, c("check", "check", "readonly-check"))
  expect_identical(summary$result, c("PASS", "FAIL", "FAIL"))
  expect_identical(summary$failed[3], "INSERT・UPDATE・DELETE・ALTER・CONTROL")
})

# --- 検査の入口が失敗理由を出して終了コード1を返すか確かめる（README.md「テスト」）---
test_that("入口は、止まったら「Error: 理由」の 1 行を出して 1 を返す", {
  dir <- local_checks_dir()
  withr::local_envvar(LAB_SQL_PASSWORD = NA, LAB_ODBC_EXTRA = NA, LANGUAGE = "en")
  rscript <- file.path(R.home("bin"), "Rscript")
  output <- withr::with_dir("../..", suppressWarnings(
    system2(rscript, c("tools/check.R", "--check"), stdout = TRUE, stderr = TRUE)
  ))
  expect_identical(attr(output, "status"), 1L)
  expect_true("Error: LAB_SQL_PASSWORD を設定してください。" %in% output)
  written <- list.files(dir, pattern = "_check[.]csv$", full.names = TRUE)
  expect_match(readLines(written, encoding = "UTF-8")[2], "^\"query\",\"FAIL\"")
})

# --- SQL Server の版と種類は、取れればその値、形が違えば空（README.md「テスト」）---
test_that("SQL Server の版と種類は、取れればその値、形が違えば空", {
  env <- load_odbc(function(sql, database = NULL) {
    data.frame(version = "16.0.4235.2", edition = "Developer Edition (64-bit)")
  })
  expect_identical(env$odbc_server_version(),
                   list(sql_server_version = "16.0.4235.2",
                        sql_server_edition = "Developer Edition (64-bit)"))
  env$odbc_query <- function(sql, database = NULL) data.frame(other = 1L)
  expect_identical(env$odbc_server_version()$sql_server_version, "")
  env$odbc_query <- function(sql, database = NULL) stop("down")
  expect_identical(env$odbc_server_version()$sql_server_edition, "")
})

# --- 結果の時刻は TZ の時刻帯で付ける（系の時刻帯の設定に頼らない）（../contract/runtime.yaml）---
test_that("結果の時刻は TZ の時刻帯で付け、TZ が無ければ Asia/Tokyo にする", {
  env <- load_odbc()
  withr::local_envvar(TZ = "Asia/Tokyo")
  expect_identical(env$odbc_now("%z"), "+0900")
  withr::local_envvar(TZ = "UTC")
  expect_identical(env$odbc_now("%z"), "+0000")
  withr::local_envvar(TZ = NA)
  expect_identical(env$odbc_now("%z"), "+0900")
  withr::local_envvar(TZ = "Not/AZone")
  expect_match(env$odbc_now("%Y-%m-%d %H:%M:%S"), "^[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9:]{8}$")
})

# --- 診断は段ごとに PASS/FAIL/SKIP を出し、既定で CSV に書く（パスワードの値と接続先は出さない）（README.md「テスト」）---
test_that("診断は前の段が通らなければ後ろを SKIP にし、既定で結果を CSV に書く", {
  dir <- local_checks_dir()
  withr::local_envvar(LAB_SQL_PASSWORD = NA, LAB_ODBC_EXTRA = NA, LAB_SQL_SERVER = "secret-host")
  env <- load_odbc()
  output <- capture.output(rows <- suppressMessages(env$odbc_diagnose()))
  expect_identical(output[1], "stage,status,detail")
  expect_identical(rows$stage, c("credentials", "packages", "driver", "network", "connection"))
  expect_identical(rows$status[c(1L, 4L, 5L)], c("FAIL", "SKIP", "SKIP"))
  expect_false(any(grepl("secret-host", output, fixed = TRUE)))
  written <- list.files(dir, pattern = "_diagnose[.]csv$", full.names = TRUE)
  expect_length(written, 1L)
  expect_identical(lab_test_read_csv(written)$check, rows$stage)
})

# --- 範囲外のポートを SKIP とし、診断を続ける（README.md「テスト」）---
test_that("範囲外の長いポートも network の SKIP として診断を続ける", {
  env <- load_odbc()
  withr::local_envvar(LAB_SQL_PASSWORD = NA, LAB_ODBC_EXTRA = NA)
  ports <- integer()
  env$socketConnection <- function(host, port, ...) {
    ports <<- c(ports, port)
    rawConnection(raw())
  }
  for (port in c(strrep("9", 5000), "65536", "0", "00080")) {
    withr::local_envvar(LAB_SQL_SERVER = paste0("tcp:db,", port))
    invisible(capture.output(rows <- env$odbc_diagnose(write = FALSE)))
    expect_identical(rows$status[rows$stage == "network"], if (port == "00080") "PASS" else "SKIP")
  }
  expect_identical(ports, 80L)
})

# --- 名前として読めない接続先でも、診断は network を FAIL にして続け、CSV を書く（Python と同じ）（README.md「テスト」）---
test_that("名前として読めない接続先でも、診断は network を FAIL にして CSV を書く", {
  dir <- local_checks_dir()
  withr::local_envvar(LAB_SQL_PASSWORD = NA, LAB_ODBC_EXTRA = NA, LAB_SQL_SERVER = "tcp:a..b,1433")
  env <- load_odbc()
  output <- capture.output(rows <- suppressMessages(env$odbc_diagnose()))
  expect_identical(rows$status[4:5], c("FAIL", "SKIP"))
  expect_identical(rows$detail[4], "接続先・ポートを確認")
  expect_false(any(grepl("a..b", output, fixed = TRUE)))
  expect_length(list.files(dir, pattern = "_diagnose[.]csv$"), 1L)
})

# --- 分割集計のスコアに通常集計と同じ整数書式と範囲を使う（README.md「テスト」）---
test_that("分割した score にも通常集計の整数書式と範囲を使う", {
  env <- load_odbc()
  # --- 指定したスコアから分割取得の見本を作る（README.md「テスト」）---
  rows <- function(x) data.frame(fixture_id = seq_along(x), category = "x", score = x)
  # --- 指定したスコアを分割集計に足す（README.md「テスト」）---
  add <- function(state, x) env$fixture_chunk_add(state, env$FIXTURE_COLUMNS, rows(x))
  start <- add(env$fixture_chunk_start(), c(" +10 ", NA_character_, "-2"))
  expected <- data.frame(n_rows = 3L, missing_score = 1L, min_score = -2L, max_score = 10L)
  expect_identical(env$fixture_chunk_table(start), expected)
  missing <- add(start, c(NaN, NA_real_))
  expect_identical(env$fixture_chunk_table(missing), data.frame(
    n_rows = 5L, missing_score = 3L, min_score = -2L, max_score = 10L
  ))
  bounds <- add(start, bit64::as.integer64(c("-2147483647", "2147483647")))
  expect_identical(env$fixture_chunk_table(bounds), data.frame(
    n_rows = 5L, missing_score = 1L, min_score = -2147483647L, max_score = 2147483647L
  ))
  for (bad in list(c(1.8, 2.4), "1.8", 2147483648, TRUE, c("x", ""))) {
    reason <- tryCatch(env$fixture_summary(rows(bad)), error = conditionMessage)
    expect_error(add(start, bad), reason, fixed = TRUE)
    expect_identical(env$fixture_chunk_table(start), expected)
  }
})

# --- 分割取得の件数を整数値と照合し、真偽値と小数を退ける（README.md「テスト」）---
test_that("分割1行と整数値の1.0が一致し、真偽値や小数は一致しない", {
  env <- load_odbc()
  env$odbc_each_chunk <- function(sql, handler, ...) {
    handler(env$FIXTURE_COLUMNS, data.frame(fixture_id = 1L, category = "x", score = 1L))
  }
  # --- 指定した件数で分割取得の段を実行する（README.md「テスト」）---
  stage <- function(n) env$odbc_stage_chunk("SELECT ...", list(), 1L, n)
  for (n in list(1L, 1.0, bit64::as.integer64(1))) expect_identical(stage(n)$status, "PASS")
  for (n in list(TRUE, 1.5, NA, -1L, "1")) expect_identical(stage(n)$status, "FAIL")
})

# --- 分けて読む集計は、部分の分け方によらず同じになり、列が違えば止める（README.md「テスト」）---
test_that("分けて読む集計は部分の分け方によらず同じになり、列が違えば止める", {
  env <- load_odbc()
  rows <- data.frame(fixture_id = 1:4, category = c("alpha", "beta", "alpha", "beta"),
                     score = c(3L, NA, 4L, 8L))
  whole <- env$fixture_chunk_add(env$fixture_chunk_start(), names(rows), rows)
  parts <- env$fixture_chunk_start()
  for (i in list(1:2, 3:4)) parts <- env$fixture_chunk_add(parts, names(rows), rows[i, ])
  expect_identical(env$fixture_chunk_table(parts), env$fixture_chunk_table(whole))
  expect_identical(env$fixture_chunk_table(whole),
                   data.frame(n_rows = 4L, missing_score = 1L, min_score = 3L, max_score = 8L))
  expect_error(env$fixture_chunk_add(parts, c("fixture_id", "score"), rows), "列が一致しません")
  path <- withr::local_tempfile(fileext = ".csv")
  env$contract_write_csv(env$fixture_chunk_table(env$fixture_chunk_start()), path)
  expect_identical(sub("^﻿", "", readLines(path, encoding = "UTF-8")),
                   c("\"n_rows\",\"missing_score\",\"min_score\",\"max_score\"", "0,0,,"))
})

# --- 接続前のエラーと記録に残す認証・キー名を共通の見本で確かめる（README.md「テスト」）---
test_that("追加の接続設定を共通の見本どおりに読み、値を記録しない", {
  env <- load_odbc()
  cases <- jsonlite::read_json(env$contract_path("tests", "odbc-extra-cases.json"))$cases
  calls <- 0L
  testthat::local_mocked_bindings(dbConnect = function(...) calls <<- calls + 1L, .package = "DBI")
  for (case in cases) {
    withr::local_envvar(LAB_ODBC_EXTRA = case$input)
    if (!is.null(case$error)) {
      error <- tryCatch(env$odbc_connect(), error = conditionMessage)
      expect_identical(error, case$error)
      auth <- "unknown"
      keys <- ""
    } else {
      expect_identical(env$odbc_trusted(), identical(case$auth, "trusted"))
      auth <- case$auth
      keys <- case$keys
    }
    ledger <- env$odbc_site_ledger()
    expect_identical(ledger[c("auth", "extra_keys")], list(auth = auth, extra_keys = keys))
  }
  expect_identical(calls, 0L)
})

# --- 両方のコンテナの文字 CSV・結果一覧・SHA-256 を同じ見本と照合する（README.md「テスト」）---
test_that("検査用と解析用で文字の CSV・結果一覧・ファイルのハッシュが見本と合う", {
  analysis <- load_odbc()
  runner <- new.env()
  sys.source("../../tools/lab-common.R", runner)
  spec <- jsonlite::read_json(analysis$contract_path("tests", "lab-output-cases.json"))
  dir <- withr::local_tempdir()
  withr::local_envvar(TZ = "Asia/Tokyo", LAB_CONTRACT_DIR = normalizePath("../../../contract"))
  # --- 一覧の時刻を見本の時刻に固定する（README.md「テスト」）---
  clock <- function() as.POSIXct("2026-01-02 00:00:00", tz = "UTC")
  runner$Sys.time <- clock
  analysis$Sys.time <- clock
  bom <- as.raw(c(0xef, 0xbb, 0xbf))
  # --- 見本の文字列を BOM 付き UTF-8 にする（README.md「テスト」）---
  bytes <- function(text) c(bom, charToRaw(enc2utf8(text)))
  table <- data.frame(value = unlist(spec$values))
  names(table) <- spec$column
  path <- file.path(dir, "文字.csv")
  for (write in list(runner$lab_write_csv, analysis$contract_write_csv)) {
    write(table[FALSE, , drop = FALSE], path)
    expect_identical(read_bytes(path), bytes(spec$header))
    write(table, path)
    expect_identical(read_bytes(path), bytes(paste0(spec$header, spec$data)))
  }
  expect_identical(runner$lab_sha256(path), spec$sha256)
  expect_identical(analysis$odbc_file_sha256(path), spec$sha256)
  absent <- file.path(dir, "missing")
  runner$system2 <- function(command, args, stdout) {
    base::system2(command, args, stdout = stdout, stderr = FALSE)
  }
  expect_error(suppressWarnings(runner$lab_sha256(absent)))
  expect_identical(analysis$odbc_file_sha256(absent), "")

  for (append in list(runner$lab_append_result, analysis$odbc_append_result)) {
    ledger <- tempfile(tmpdir = dir)
    withr::local_envvar(LAB_RESULTS_FILE = ledger)
    expected <- spec$results_header
    for (entry in spec$results) {
      args <- entry$input
      append(args$kind, unlist(args$statuses), unlist(args$items), args$file, args$run_id)
      expected <- paste0(expected, entry$row)
      expect_identical(read_bytes(ledger), bytes(expected))
    }
  }
})

# --- 結果の一覧に足すとき、項目と判定の数が違えば、何も書かずに止める（Python と同じく止める）（README.md「テスト」）---
test_that("結果の一覧に足すとき、項目と判定の数が違えば何も書かずに止める", {
  env <- load_odbc()
  ledger <- file.path(withr::local_tempdir(), "results", "lab-results.csv")
  withr::local_envvar(LAB_RESULTS_FILE = ledger)
  expect_error(env$odbc_append_result("k", c("FAIL", "PASS"), c("a", "b", "c"), "f.csv"),
               "items と statuses の長さが違います。", fixed = TRUE)
  expect_error(env$odbc_append_result("k", c("PASS", "FAIL"), "a", "f.csv"),
               "items と statuses の長さが違います。", fixed = TRUE)
  expect_false(dir.exists(dirname(ledger)))
})

# --- FAIL がない場合は判定の欠損を成功として台帳に追記しない（README.md「テスト」）---
test_that("FAIL がない判定の欠損は結果一覧への追記前に止まる", {
  env <- load_odbc()
  ledger <- file.path(withr::local_tempdir(), "ledger.csv")
  withr::local_envvar(LAB_RESULTS_FILE = ledger)
  env$odbc_append_result("k", "OTHER", "a", "f.csv")
  saved <- read_bytes(ledger)
  for (statuses in list(NA_character_, c("WARN", NA_character_))) {
    expect_error(env$odbc_append_result("k", statuses, rep("a", length(statuses)), "f.csv"))
    expect_identical(read_bytes(ledger), saved)
  }
  env$odbc_append_result("k", c("FAIL", NA_character_), c("a", "b"), "f.csv")
  expect_identical(lab_test_read_csv(ledger)$result, c("PASS", "FAIL"))
})

# --- 検査の表に status 列が無ければ、結果の一覧に書かずに止める（Python と同じく止める）（README.md「テスト」）---
test_that("検査の表に status 列が無ければ、結果の一覧に書かずに止める", {
  dir <- local_checks_dir()
  env <- load_odbc()
  expect_error(env$odbc_write_check("x", data.frame(check = "a", result = "FAIL")),
               "status 列がありません。", fixed = TRUE)
  written <- list.files(dir, pattern = "_x[.]csv$", full.names = TRUE)
  expect_length(written, 1L)
  expect_identical(lab_test_read_csv(written)$result, "FAIL")
  expect_false(file.exists(Sys.getenv("LAB_RESULTS_FILE")))
})

# --- check 列が無い検査は詳細だけを書き、一覧への記録前に止まる（README.md「テスト」）---
test_that("項目名を省略した検査は空行でも完全一致の check 列を求める", {
  dir <- local_checks_dir()
  env <- load_odbc()
  tables <- list(data.frame(status = character()), data.frame(status = "FAIL", check_id = "a"))
  for (table in tables) {
    expect_error(env$odbc_write_check("x", table), "check 列がありません。", fixed = TRUE)
    written <- tail(sort(list.files(dir, pattern = "_x[.]csv$", full.names = TRUE)), 1L)
    expect_identical(names(lab_test_read_csv(written)), names(table))
    expect_false(file.exists(Sys.getenv("LAB_RESULTS_FILE")))
  }
})

# --- 検査結果のパスにある余分なドットと区切りを除く（README.md「テスト」）---
test_that("検査の出力先に含む単独のドットと余分な区切りを台帳と表示から除く", {
  env <- load_odbc()
  env$odbc_now <- function(format) "20261126_080000"
  dir <- withr::local_tempdir()
  withr::local_dir(dir)
  withr::local_envvar(LAB_CHECKS_DIR = "./checks//./", LAB_RESULTS_FILE = "ledger.csv")
  expected <- file.path("checks", "20261126_080000_x.csv")
  expect_message(path <- env$odbc_write_check("x", env$odbc_check_row("a", "PASS")),
                 paste0("[odbc] 結果: ", expected), fixed = TRUE)
  expect_identical(path, expected)
  expect_true(file.exists(path))
  expect_identical(lab_test_read_csv("ledger.csv")$file, path)
})

# --- 項目名を渡せば、status だけの検査表も結果一覧に記録できる（README.md「テスト」）---
test_that("check 列がなくても、指定した項目名を結果一覧に記録する", {
  local_checks_dir()
  env <- load_odbc()
  path <- suppressMessages(env$odbc_write_check("x", data.frame(status = "FAIL"), items = "a"))
  expect_identical(lab_test_read_csv(path)$status, "FAIL")
  result <- lab_test_read_csv(Sys.getenv("LAB_RESULTS_FILE"))
  expect_identical(c(result$result, result$failed), c("FAIL", "a"))
  row <- data.frame(status = "WARN", check = "b")
  path <- suppressMessages(env$odbc_write_check("y", row))
  expect_identical(lab_test_read_csv(path), row)
  last <- tail(lab_test_read_csv(Sys.getenv("LAB_RESULTS_FILE")), 1L)
  expect_identical(c(last$result, last$failed), c("WARN", "b"))
})

# --- 型検査とノートブックの型の段が、先頭が欠損の列と型付きの空表を取得して判定する（README.md「テスト」）---
test_that("型検査とノートブックの型の段が、先頭が欠損の列と型付きの空表を取得して判定する", {
  queries <- character()
  env <- load_odbc(function(sql) {
    queries <<- c(queries, sql)
    data
  })
  data <- golden_types(env)
  data$label[1L] <- NA_character_
  expect_output(env$odbc_check_types(write = FALSE), "SQL SERVER TYPES OK")
  expect_identical(env$odbc_stage_types()$status, "PASS")
  expect_identical(queries, rep(env$ODBC_TYPES_SQL, 2L))

  data <- data[FALSE, , drop = FALSE]
  stage <- env$odbc_stage_types()
  status <- stats::setNames(stage$value$status, stage$value$check)
  expect_identical(unname(status[c("label:type", "rows", "nulls")]), c("PASS", "FAIL", "FAIL"))
})

# --- SQL Server の版の照会は、応答の列が違う場合も接続失敗の場合も1回だけ行う（README.md「テスト」）---
test_that("SQL Server の版の照会は、応答の列が違う場合も接続失敗の場合も1回だけ行う", {
  calls <- 0L
  env <- load_odbc(function(...) {
    calls <<- calls + 1L
    if (unavailable) stop("down")
    data.frame(other = 1L)
  })
  for (unavailable in c(FALSE, TRUE)) {
    calls <- 0L
    expect_identical(env$odbc_server_version(),
                     list(sql_server_version = "", sql_server_edition = ""))
    expect_identical(calls, 1L)
  }
})
