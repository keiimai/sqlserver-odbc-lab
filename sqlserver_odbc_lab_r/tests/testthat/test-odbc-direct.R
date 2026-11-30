# --- 分割取得と実接続での取得・型・権限のテスト（対：tests/test_odbc_direct.py、README.md「テスト」）---
source("../../R/odbc.R")
source("../../R/odbc-output.R")
source("../../R/odbc-checks.R")

# --- 分割取得の入力（handler・batch_size・params）を確かめる（README.md「テスト」）---
test_that("分割取得の入力を検証する", {
  expect_error(odbc_each_chunk("SELECT 1", NULL), "handler")
  for (size in list(0, -1, 1.5, NA, Inf, NaN, TRUE, 2147483648)) {
    expect_error(odbc_each_chunk("SELECT 1", identity, batch_size = size), "batch_size")
  }
  expect_error(odbc_each_chunk("SELECT 1", identity, params = 1), "params")
})

# --- 整数値の小数で指定した batch_size を整数として渡す（README.md「テスト」）---
test_that("整数値の小数で指定した batch_size は整数にして取得に渡す", {
  env <- new.env()
  sys.source("../../R/odbc.R", env)
  env$odbc_connect <- function(...) "connection"
  sizes <- integer()
  testthat::local_mocked_bindings(
    dbSendQuery = function(...) "result", dbColumnInfo = function(...) list(name = "x"),
    dbFetch = function(result, n) {
      expect_type(n, "integer")
      sizes <<- c(sizes, n)
      data.frame(x = if (length(sizes) == 1L) 1L else integer())
    },
    dbClearResult = function(...) TRUE, dbDisconnect = function(...) TRUE, .package = "DBI"
  )
  expect_identical(env$odbc_query("SELECT 1 AS x", batch_size = 1000.0), data.frame(x = 1L))
  expect_identical(sizes, c(1000L, 1000L))
})

# --- 取得は結果列のない SQL で止まり、列のある0行の SELECT を返す（README.md「テスト」）---
test_that("取得は結果列のない SQL で停止し、列のある 0 行の SELECT を返す", {
  env <- new.env()
  sys.source("../../R/odbc.R", env)
  env$odbc_connect <- function(...) "connection"
  cleanup <- character()
  testthat::local_mocked_bindings(
    dbSendQuery = function(connection, sql) sql,
    dbColumnInfo = function(sql) list(name = if (startsWith(sql, "SELECT")) "x" else character()),
    dbFetch = function(sql, n) {
      stopifnot(startsWith(sql, "SELECT"))
      data.frame(x = integer())
    },
    dbClearResult = function(...) cleanup <<- c(cleanup, "clear"),
    dbDisconnect = function(...) cleanup <<- c(cleanup, "disconnect"), .package = "DBI"
  )
  expect_error(env$odbc_query("SET NOCOUNT ON"), "SQL は結果セットを返しません。", fixed = TRUE)
  expect_identical(cleanup, c("clear", "disconnect"))
  expect_identical(env$odbc_query("SELECT 1 AS x WHERE 1=0"), data.frame(x = integer()))
})

# --- 実接続で条件ごとの取得行・型・分割の大きさを確かめる（README.md「テスト」）---
test_that("実接続で直接取得と分割取得を確かめる", {
  skip_if_not(identical(Sys.getenv("LAB_SQL_INTEGRATION"), "1"), "実接続は明示的に有効にする")
  expect_error(odbc_query("SET NOCOUNT ON"), "SQL は結果セットを返しません。", fixed = TRUE)
  data <- odbc_query("SELECT 'x' AS category, CAST(3 AS bigint) AS score")
  expect_s3_class(data$score, "integer64")
  expect_identical(fixture_summary(data), data.frame(category = "x", row_count = 1L,
                                                    total_score = 3L))
  spec <- list(columns = list(list(name = "score", type = "integer", min = 3.5)))
  checked <- odbc_validate(data["score"], spec, write = FALSE)
  expect_identical(odbc_validation_failed(checked), "score:min")
  empty <- odbc_query("SELECT 1 AS category, CAST(3 AS bigint) AS score WHERE 1=0")
  expect_identical(nrow(fixture_summary(empty)), 0L)
  sql <- paste(readLines(contract_path("extract-fixture-filtered.sql")), collapse = "\n")
  cases <- jsonlite::read_json(contract_path("tests", "direct-query-cases.json"))$cases
  for (case in cases) {
    result <- odbc_query(sql, params = list(case$minimum), batch_size = 1L)
    expect_identical(names(result), c("fixture_id", "category", "score"))
    expect_equal(result$fixture_id, as.integer(unlist(case$ids)))
    batches <- list()
    meta <- odbc_each_chunk(sql, function(cols, rows) batches[[length(batches) + 1L]] <<- rows,
                            params = list(case$minimum), batch_size = 1L)
    expect_equal(meta$n_rows, length(case$ids))
    expect_true(all(vapply(batches, nrow, integer(1)) == 1L))
  }
})

# --- 実接続で利用者の権限と更新の拒否を確かめる（README.md「テスト」）---
test_that("実接続で接続用の表を読めて、読み取り専用なら更新を拒む", {
  skip_if_not(identical(Sys.getenv("LAB_SQL_INTEGRATION"), "1"), "実接続は明示的に有効にする")
  if (identical(Sys.getenv("LAB_EXPECT_READONLY"), "1")) {
    expect_true(odbc_readonly_check(write = FALSE))
    con <- odbc_connect()
    on.exit(DBI::dbDisconnect(con))
    select <- "SELECT fixture_id FROM dbo.connection_fixture WHERE fixture_id = 1"
    expect_equal(DBI::dbGetQuery(con, select)$fixture_id, 1L)
    update <- "UPDATE dbo.connection_fixture SET score = score WHERE 1 = 0"
    expect_error(DBI::dbExecute(con, update), "229|permission|権限")
  } else {
    expect_error(odbc_readonly_check(write = FALSE), "読み取り専用")
  }
})
