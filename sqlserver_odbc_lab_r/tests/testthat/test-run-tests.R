# --- 単体テストの実行と結果の分類のテスト（対：tests/test_run_tests.py、README.md「テスト」）---

# --- 一時フォルダに、通る・飛ばす・通らない・止まるテストを置く（README.md「テスト」）---
local_test_dir <- function(fail = FALSE, env = parent.frame()) {
  dir <- withr::local_tempdir(.local_envir = env)
  writeLines(c('test_that("通る", expect_true(TRUE))',
               'test_that("飛ばす", skip("\\u3000理由\\u3000"))',
               if (fail) {
                 c('test_that("通らない", expect_identical(1L, 2L))',
                   'test_that("止まる", stop("こわれた\\n2 行目"))',
                   'test_that("明示的失敗", fail("期待と違う"))')
               }),
             file.path(dir, "test-sample.R"))
  dir
}

# --- テストごとの結果を CSV に書き、結果の一覧に 1 行足し、通らなければ止める（README.md「テスト」）---
test_that("単体テストの結果をテストごとに CSV に書き、通らなければ止める", {
  env <- new.env()
  sys.source("../../R/odbc-output.R", env)
  sys.source("../../tools/run-tests.R", env)
  out <- withr::local_tempdir()
  withr::local_envvar(LAB_TESTS_DIR = out, LAB_RESULTS_FILE = file.path(out, "lab-results.csv"))
  rows <- suppressMessages(env$lab_run_tests(local_test_dir(), reporter = "silent"))
  expect_identical(rows$test, c("通る", "飛ばす"))
  expect_identical(rows$result, c("PASS", "SKIP"))
  written <- lab_test_read_csv(list.files(out, pattern = "_tests[.]csv$", full.names = TRUE))
  expect_identical(names(written), c("file", "test", "result", "detail"))
  expect_identical(written$detail, c("", "理由"))
  failed_out <- file.path(out, "failed")
  withr::local_envvar(LAB_TESTS_DIR = failed_out)
  expect_error(suppressMessages(env$lab_run_tests(local_test_dir(TRUE), reporter = "silent")),
               "通らなかったテスト")
  latest <- list.files(failed_out, pattern = "_tests[.]csv$", full.names = TRUE)
  expect_length(latest, 1L)
  bad <- lab_test_read_csv(latest)
  expect_identical(bad$result, c("PASS", "SKIP", "FAIL", "ERROR", "FAIL"))
  expect_true(nzchar(bad$detail[3]))
  expect_match(bad$detail[4], "こわれた$")
  expect_match(bad$detail[5], "期待と違う")
  results <- lab_test_read_csv(file.path(out, "lab-results.csv"))
  expect_identical(results$kind, c("tests", "tests"))
  expect_identical(results$result, c("PASS", "FAIL"))
  expect_identical(results$failed[2],
                   "test-sample.R: 通らない・test-sample.R: 止まる・test-sample.R: 明示的失敗")
})

# --- 読み込めないテストを含むプロジェクトで本物の入口を走らせ、終了値と 2 つの CSV を確かめる（README.md「テスト」）---
expect_test_load_failure <- function(kind) {
  root <- withr::local_tempdir()
  for (dir in c("R", "tools", "tests/testthat")) dir.create(file.path(root, dir), recursive = TRUE)
  file.copy("../../R/odbc-output.R", file.path(root, "R"))
  file.copy("../../tools/run-tests.R", file.path(root, "tools"))
  withr::local_dir(root)
  withr::local_envvar(LAB_TESTS_DIR = "./out/", LAB_RESULTS_FILE = "out/lab-results.csv")
  path <- "tests/testthat/test-broken.R"
  if (kind %in% c("syntax", "mixed")) writeLines("test_that(", path)
  if (kind == "source") writeLines('source("missing.R")', path)
  if (kind == "helper") {
    writeLines(c('write("loaded", file = "counter", append = TRUE)', 'stop("準備失敗")'),
               "tests/testthat/helper-case.R")
    writeLines('test_that("通る", expect_true(TRUE))', path)
  }
  if (kind == "unreadable") {
    writeLines('test_that("読めた", expect_true(TRUE))', path)
    Sys.chmod(path, "000")
    if (file.access(path, 4L) == 0L) {
      unlink(path)
      expect_true(file.symlink("missing.R", path))
    }
  }
  if (kind == "mixed") {
    for (file in c("test-a.R", "test-z.R")) {
      writeLines('test_that("通る", expect_true(TRUE))', file.path("tests", "testthat", file))
    }
  }
  withr::local_envvar(LANGUAGE = "en")
  status <- system2("Rscript", "tools/run-tests.R", stdout = FALSE, stderr = "stderr.txt")
  expect_identical(status, 1L)
  if (kind == "helper") expect_identical(readLines("tests/testthat/counter"), "loaded")
  csv <- list.files("out", pattern = "_tests[.]csv$", full.names = TRUE)
  expect_length(csv, 1L)
  expect_true(paste0("Error: 通らなかったテストがあります（", csv, "）。") %in% readLines("stderr.txt"))
  rows <- lab_test_read_csv(csv, colClasses = "character")
  expect_identical(names(rows), c("file", "test", "result", "detail"))
  expect_equal(nrow(rows), if (kind == "mixed") 3L else 1L)
  error <- rows[rows$result == "ERROR", ]
  empty <- kind == "empty"
  broken <- if (kind == "helper") "helper-case.R" else "test-broken.R"
  expect_identical(error$file, if (empty) "" else broken)
  expect_identical(error$test, if (empty) "対象なし" else "読み込み")
  expect_identical(error$detail, if (empty) "テストがありません。" else "テストファイルを読み込めませんでした。")
  if (kind == "mixed") {
    expect_identical(rows$file[rows$result == "PASS"], c("test-a.R", "test-z.R"))
    expect_identical(rows$test[rows$result == "PASS"], c("通る", "通る"))
  }
  index <- lab_test_read_csv("out/lab-results.csv")
  expect_identical(index$kind, "tests")
  expect_identical(index$result, "FAIL")
  expect_identical(index$file, csv)
  expect_identical(index$failed, if (empty) "対象なし" else paste0(broken, ": 読み込み"))
}

# --- 構文が誤ったファイルを読み込みのエラーにする（README.md「テスト」）---
test_that("構文が誤ったファイルを読み込みのエラーにする", {
  expect_test_load_failure("syntax")
})

# --- 読めないファイルを読み込みのエラーにする（README.md「テスト」）---
test_that("読めないファイルを読み込みのエラーにする", {
  expect_test_load_failure("unreadable")
})

# --- source 先がないファイルを読み込みのエラーにする（README.md「テスト」）---
test_that("source 先がないファイルを読み込みのエラーにする", {
  expect_test_load_failure("source")
})

# --- 初期 helper の失敗を実際のファイル名で一度記録する（README.md「テスト」）---
test_that("初期 helper の失敗を実際のファイル名で一度記録する", {
  expect_test_load_failure("helper")
})

# --- テストが 0 件なら対象なしのエラーにする（README.md「テスト」）---
test_that("テストが 0 件なら対象なしのエラーにする", {
  expect_test_load_failure("empty")
})

# --- 壊れたファイルが混ざってもほかのテストの結果を残す（README.md「テスト」）---
test_that("壊れたファイルが混ざってもほかのテストの結果を残す", {
  expect_test_load_failure("mixed")
})
