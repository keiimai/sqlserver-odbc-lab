# --- 取得結果の検証と列・型のテスト（対：tests/test_odbc_validation.py、README.md「テスト」）---
source("../../R/odbc.R")
source("../../R/odbc-output.R")
source("../../R/odbc-schema.R")
source("../../R/odbc-validation.R")

# --- 検証の判定だけを見る（既定の CSV は書かない。書くことは別のテストで見る）（README.md「テスト」）---
validate <- function(data, spec) odbc_validate(data, spec, write = FALSE)

# --- 共通の入力例を検証に渡す表にする（../contract/tests/validation-cases.json）---
validation_frame <- function(rows) {
  if (!length(rows)) {
    return(data.frame(fixture_id = integer(), category = character(), score = integer()))
  }
  # --- 欠損（JSON の null）を NA にする（README.md「テスト」）---
  text <- function(x) if (is.null(x)) NA_character_ else x
  score <- if (is.character(rows[[1]][[3]])) {
    vapply(rows, `[[`, character(1), 3L)
  } else {
    vapply(rows, function(x) as.integer(x[[3]]), integer(1))
  }
  data.frame(fixture_id = vapply(rows, function(x) as.integer(x[[1]]), integer(1)),
             category = vapply(rows, function(x) text(x[[2]]), character(1)), score = score)
}

# --- 通らなかった検査を「列:検査」の形で並べる（README.md「テスト」）---
failed_checks <- function(result) {
  failed <- Filter(function(x) x$status == "FAIL", result$checks)
  unname(vapply(failed, function(x) paste0(x$column, ":", x$check), character(1)))
}

# --- 共通の入力例で、検証の判定が期待どおりになる（../contract/tests/validation-cases.json）---
test_that("共通入力の取得結果を検証する", {
  spec <- jsonlite::read_json(contract_path("fixture-validation.json"))
  cases <- jsonlite::read_json(contract_path("tests", "validation-cases.json"))$cases
  for (case in cases) {
    result <- validate(validation_frame(case$rows), spec)
    failures <- failed_checks(result)
    expect_equal(failures, as.character(unlist(case$failures, use.names = FALSE)),
                 info = case$name)
    expect_identical(result$ok, length(failures) == 0L)
  }
  expect_error(validate(data.frame(x = 1), list(columns = list())), "columns")
  reordered <- data.frame(score = integer(), category = character(), fixture_id = integer())
  expect_false(validate(reordered, spec)$ok)
  doubled <- data.frame(fixture_id = 1L, fixture_id = 2L, check.names = FALSE)
  expect_error(validate(doubled, spec), "^取得結果の列名が不正です。$")
})

# --- 整数値の件数と省略可能な null を受け、列定義には配列を求める（README.md「テスト」）---
test_that("検証条件は整数値の件数と省略可能な null を受け、列定義には配列を要求する", {
  data <- data.frame(x = "a")
  column <- list(name = "x", type = "text")
  spec <- list(columns = list(column))
  expect_true(validate(data, c(spec, list(min_rows = 1.0, max_rows = 1.0)))$ok)
  for (bad in list(1.5, -1, Inf, TRUE)) {
    expect_error(validate(data, c(spec, list(max_rows = bad))), "件数の条件")
  }
  optional <- list(columns = list(c(column, list(required = NULL, unique = NULL,
                                                  min = NULL, max = NULL))),
                   min_rows = NULL, max_rows = NULL)
  expect_identical(validate(data, optional), validate(data, spec))
  expect_error(validate(data, list(columns = list(first = column))),
               "^columns に列の定義が必要です。$")
})

# --- 検証 JSON の最上位がオブジェクトでなければ columns の診断で止まる（README.md「テスト」）---
test_that("検証 JSON の最上位がオブジェクトでなければ columns の診断で止まる", {
  source("../../R/odbc-stages.R", local = TRUE)
  path <- withr::local_tempfile(fileext = ".json")
  for (document in c("null", "[]", "42", '"x"', "true")) {
    writeLines(document, path)
    expect_error(odbc_stage_validation(data.frame(x = 1L), path),
                 "^columns に列の定義が必要です。$")
  }
})

# --- NaN は型・範囲・重複、欠損は必須の検査に含める（README.md「テスト」）---
test_that("NaN は型・範囲と重複の検査に含め、NA は必須の違反に数える", {
  # --- 検証結果から違反件数を取り出す（README.md「テスト」）---
  counts <- function(x, kind) {
    spec <- list(columns = list(list(name = "x", type = kind, required = TRUE,
                                     unique = TRUE, min = 0)))
    table <- odbc_validation_table(validate(data.frame(x = x), spec))
    table$violations[match(c("type", "required", "unique", "min"), table$check)]
  }
  for (kind in c("number", "integer")) {
    expect_identical(counts(NaN, kind), c(1L, 0L, 0L, 1L))
    expect_identical(counts(NA_real_, kind), c(0L, 1L, 0L, 0L))
    expect_identical(counts(c(NaN, NaN, NA_real_, NA_real_), kind), c(2L, 2L, 1L, 2L))
  }
})

# --- 時刻帯付き日時を UTC の上下限と同じ時点で比較する（README.md「テスト」）---
test_that("時刻帯付き日時を UTC の上下限と同じ時点で比較する", {
  data <- data.frame(x = as.POSIXct("2026-11-26 12:00:00", tz = "Asia/Tokyo"))
  column <- list(name = "x", type = "datetime", min = "2026-11-26 03:00:00",
                 max = "2026-11-26 03:00:00")
  # --- 指定した値と条件で検証し、違反件数を比べる（README.md「テスト」）---
  check <- function() suppressWarnings(validate(data, list(columns = list(column))))
  expect_true(check()$ok)
  column$min <- "2026-11-26 03:00:01"
  expect_identical(failed_checks(check()), "x:min")
  column$min <- "2026-11-26 12:00:00+09:00"
  expect_error(check(), "範囲の条件が不正")
})

# --- 型の名前が 1 つの文字でなければ止める（JSON の ["integer"] も通さない。Python と同じ）（README.md「テスト」）---
test_that("型の名前が文字でない検証条件は止める", {
  spec <- jsonlite::fromJSON('{"columns":[{"name":"x","type":["integer"]}]}',
                             simplifyVector = FALSE)
  expect_error(validate(data.frame(x = 1L), spec), "^列名または型の定義が不正です。$")
})

# --- 日付・日時の範囲の文字を決まった書式で読み、読めなければ NA を返す（Python は None）（README.md「テスト」）---
test_that("日付・日時の範囲の文字を決まった書式で読み、読めなければ NA を返す", {
  expect_identical(odbc_time_limit("2026-01-02", "date"), as.Date("2026-01-02"))
  stamp <- odbc_time_limit("2026-01-02T03:04:05.5", "datetime")
  expect_identical(format(stamp, "%Y-%m-%d %H:%M:%OS1", tz = "UTC"), "2026-01-02 03:04:05.5")
  for (bad in list("2026-02-30", "20260102", "2026-01-02 ", 20260102, NA_character_)) {
    expect_true(is.na(odbc_time_limit(bad, "date")), info = format(bad))
  }
  expect_true(is.na(odbc_time_limit("2026-01-02T24:00:00", "datetime")))
})

# --- 実接続: SQL Server の型と R の型を調べ、結果を検証する（README.md「テスト」）---
test_that("実接続で SQL 型と R 型を調べ、結果を検証する", {
  skip_if_not(identical(Sys.getenv("LAB_SQL_INTEGRATION"), "1"), "実接続は明示的に有効にする")
  sql <- paste(readLines(contract_path("extract-fixture-filtered.sql")), collapse = "\n")
  metadata_sql <- paste(readLines(contract_path("describe-fixture.sql")), collapse = "\n")
  schema <- odbc_describe(sql, params = list(0L), metadata_sql = metadata_sql,
                          metadata_params = "@minimum int")
  expect_equal(schema$name, c("fixture_id", "category", "score"))
  expect_equal(schema$sql_type, c("int", "varchar(8)", "int"))
  expect_equal(schema$language_type, c("integer", "character", "integer"))
  result <- odbc_query(sql, params = list(0L))
  spec <- jsonlite::read_json(contract_path("fixture-validation.json"))
  expect_true(validate(result, spec)$ok)
  expect_true(all(is.na(odbc_describe(sql, params = list(99L))$sql_type)))
  expect_error(odbc_describe(sql, params = list(0L), metadata_sql = "SELECT 1 AS other"),
               "一致しません")
})

# --- 日付の範囲の正常・異常（../contract/tests/validation-date-cases.json）---
test_that("共通の日付範囲の正常・異常を検証する", {
  fixture <- jsonlite::read_json(contract_path("tests", "validation-date-cases.json"))
  for (case in fixture$cases) {
    values <- vapply(case$days, function(x) if (is.null(x)) NA_character_ else x, character(1))
    result <- validate(data.frame(day = as.Date(values)), fixture$spec)
    failed <- Filter(function(x) x$status == "FAIL", result$checks)
    actual <- vapply(failed, function(x) paste0(x$column, ":", x$check), character(1))
    expect_equal(unname(actual), as.character(unlist(case$failures, use.names = FALSE)))
  }
})

# --- 日付と日時の上下限を共通の条件で判定する（../contract/tests/validation-date-cases.json）---
test_that("日付と日時の上下限は値全体で照合し、時刻を残す", {
  fixture <- jsonlite::read_json(contract_path("tests", "validation-date-cases.json"))
  for (case in fixture$bounds) {
    value <- if (case$type == "date") {
      as.Date(case$value)
    } else {
      as.POSIXct(case$value, format = "%Y-%m-%d %H:%M:%OS", tz = "UTC")
    }
    column <- list(name = "x", type = case$type)
    column[[case$bound]] <- case$limit
    # --- 指定した値と条件で検証し、違反件数を比べる（README.md「テスト」）---
    check <- function() validate(data.frame(x = value), list(columns = list(column)))
    if (case$result == "ERROR") {
      expect_error(check(), "^範囲の条件が不正です。$")
    } else {
      result <- check()
      expect_identical(result$checks[[length(result$checks)]]$status, case$result)
    }
  }
})

# --- 大きな整数を、整数としても数値としても扱う（README.md「テスト」）---
test_that("大きな整数を整数・数値として扱う", {
  data <- data.frame(big = bit64::as.integer64("9007199254740993"))
  for (kind in c("integer", "number")) {
    spec <- list(columns = list(list(name = "big", type = kind, required = TRUE)))
    expect_true(validate(data, spec)$ok)
  }
})

# --- BIGINT を小数の上下限と両端の整数で正確に比較する（README.md「テスト」）---
test_that("BIGINT の範囲は小数の上下限と両端の整数を正確に比較する", {
  values <- bit64::as.integer64(c("-9223372036854775807", "-9007199254740993", "-1", "1",
                                  "9007199254740993", "9223372036854775807", NA_character_))
  cases <- list(
    list(limit = -1.5, counts = c(2L, 4L)), list(limit = 1.5, counts = c(4L, 2L)),
    list(limit = -(2^53), counts = c(2L, 4L)), list(limit = 2^53, counts = c(4L, 2L)),
    list(limit = -(2^63), counts = c(0L, 6L)), list(limit = 2^63, counts = c(6L, 0L)),
    list(limit = values[1L], counts = c(0L, 5L)), list(limit = values[6L], counts = c(5L, 0L))
  )
  for (kind in c("integer", "number")) {
    for (case in cases) {
      column <- list(name = "x", type = kind, min = case$limit, max = case$limit, required = TRUE)
      table <- odbc_validation_table(validate(data.frame(x = values), list(columns = list(column))))
      counts <- table$violations[match(c("type", "required", "min", "max"), table$check)]
      expect_identical(counts, c(0L, 1L, case$counts), info = paste(kind, format(case$limit)))
    }
  }
})

# --- 検証の結果は、検査ごとの表（check・column・status・violations）にできる（README.md「テスト」）---
test_that("検証の結果を検査ごとの表にする", {
  spec <- jsonlite::read_json(contract_path("fixture-validation.json"))
  frame <- data.frame(fixture_id = c(1L, 1L), category = c("a", NA), score = c(3L, 9L))
  table <- odbc_validation_table(validate(frame, spec))
  expect_identical(names(table), c("check", "column", "status", "violations"))
  expect_identical(table$violations[table$check == "unique"], 1L)
  expect_identical(table$status[table$check == "max" & table$column == "score"], "FAIL")
})

# --- 通らなかった検査の名前は「列:検査」をカンマでつなぐ（README.md「テスト」）---
test_that("通らなかった検査の名前は「列:検査」をカンマでつなぎ、全部通れば空", {
  spec <- jsonlite::read_json(contract_path("fixture-validation.json"))
  good <- data.frame(fixture_id = 1:3, category = c("alpha", "beta", "alpha"),
                     score = c(3L, 8L, 4L))
  expect_identical(odbc_validation_failed(validate(good, spec)), "")
  bad <- good[c(1L, 1L), ]
  expect_identical(odbc_validation_failed(validate(bad, spec)),
                   ":min_rows,fixture_id:unique")
})

# --- 検証は既定で、結果を checks/<時刻>_validation.csv と結果の一覧に書く（Python も同じバイト）（README.md「テスト」）---
test_that("検証は既定で結果を CSV と結果の一覧に書き、write = FALSE なら書かない", {
  dir <- local_checks_dir()
  spec <- jsonlite::read_json(contract_path("fixture-validation.json"))
  bad <- data.frame(fixture_id = c(1L, 1L), category = c("alpha", "alpha"), score = c(3L, 3L))
  expect_message(odbc_validate(bad, spec), "[odbc] 結果:", fixed = TRUE)
  written <- list.files(dir, pattern = "_validation[.]csv$", full.names = TRUE)
  expect_length(written, 1L)
  lines <- sub("^\ufeff", "", readLines(written, encoding = "UTF-8"))
  expect_identical(lines[1:3], c("\"check\",\"column\",\"status\",\"violations\"",
                                 "\"columns\",\"\",\"PASS\",0", "\"min_rows\",\"\",\"FAIL\",1"))
  results <- lab_test_read_csv(Sys.getenv("LAB_RESULTS_FILE"))
  expect_identical(results$kind, "validation")
  expect_identical(results$result, "FAIL")
  expect_identical(results$failed, ":min_rows・fixture_id:unique")
  odbc_validate(bad, spec, write = FALSE)
  expect_length(list.files(dir, pattern = "_validation[.]csv$"), 1L)
})

# --- 件数の条件は 0 以上の整数だけを受け、重複は欠損を除いた重なりの数を数える（README.md「テスト」）---
test_that("件数の条件の判定と、重複の数え方", {
  expect_true(odbc_count_ok(0))
  expect_true(odbc_count_ok(3L))
  for (bad in list(-1, 1.5, NA, Inf, "3", c(1, 2), TRUE)) expect_false(odbc_count_ok(bad))
  expect_identical(odbc_count_duplicates(c(1L, 1L, 2L, 1L)), 2L)
  expect_identical(odbc_count_duplicates(character()), 0L)
})

# --- 型の確認は、結果を返さない SQL と、形の違う型情報で止まる（接続と取得は差し替える）（README.md「テスト」）---
test_that("型の確認は、結果を返さない SQL と形の違う型情報で止まる", {
  env <- new.env()
  for (path in c("odbc.R", "odbc-schema.R")) sys.source(file.path("../../R", path), env)
  env$odbc_connect <- function(database = NULL) "connection"
  fields <- c("fixture_id", "category", "score")
  closed <- character()
  testthat::local_mocked_bindings(
    dbSendQuery = function(...) "result", dbBind = function(...) invisible(TRUE),
    dbColumnInfo = function(...) list(name = fields),
    dbClearResult = function(...) closed <<- c(closed, "result"),
    dbDisconnect = function(...) closed <<- c(closed, "connection"),
    dbFetch = function(...) {
      data.frame(fixture_id = integer(), category = character(), score = integer())
    },
    .package = "DBI"
  )
  metadata <- data.frame(name = fields, system_type_name = c("int", "varchar(8)", "int"),
                         is_nullable = c(FALSE, FALSE, TRUE), is_hidden = FALSE)
  env$odbc_query <- function(...) {
    expect_identical(closed, c("result", "connection"))
    metadata
  }
  schema <- env$odbc_describe("SELECT fixture_id, category, score FROM t")
  expect_identical(names(schema), c("ordinal", "name", "sql_type", "language_type", "nullable"))
  expect_identical(schema$sql_type, c("int", "varchar(8)", "int"))
  expect_identical(schema$language_type, c("integer", "character", "integer"))
  expect_identical(schema$nullable, c(FALSE, FALSE, TRUE))
  metadata$is_nullable[1] <- NA
  closed <- character()
  expect_identical(env$odbc_describe("SELECT 1")$nullable, c(NA, FALSE, TRUE))
  metadata$is_hidden[1] <- NA
  closed <- character()
  expect_error(env$odbc_describe("SELECT 1"), "^SQL Server の型情報と取得結果の列が一致しません。$")
  env$odbc_query <- function(...) data.frame(name = fields)
  expect_error(env$odbc_describe("SELECT 1"), "型情報を取得できません")
  fields <- character()
  closed <- character()
  expect_error(env$odbc_describe("EXEC x"), "結果セット")
  expect_identical(closed, c("result", "connection"))
})

# --- 検証条件のキーは名前の完全一致で読む（minimum は min として効かない。Python と同じ）（README.md「テスト」）---
test_that("検証条件のキーは名前の完全一致で読む（minimum は min として効かない）", {
  spec <- list(columns = list(list(name = "score", type = "integer", minimum = 99L)))
  result <- odbc_validate(data.frame(score = 1:3), spec, write = FALSE)
  expect_false("min" %in% vapply(result$checks, function(x) x$check, character(1)))
  expect_true(result$ok)
})
