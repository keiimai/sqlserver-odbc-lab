# --- 単体テストを実行し、結果を CSV に記録する（対：tools/run_tests.py、README.md「テスト」）---

# --- テストの補足を最初の1行・200文字までに整える（README.md「テスト」）---
lab_test_detail <- function(message) {
  first <- strsplit(sub("^Reason: ", "", message), "\n", fixed = TRUE)[[1L]]
  whitespace <- "[\\p{Z}\\x09-\\x0d\\x1c-\\x1f\\x{85}]"
  detail <- trimws(if (length(first)) first[1L] else "", whitespace = whitespace)
  substr(detail, 1L, 200L)
}

# --- 読み込めなかったファイルを結果の1行にする（README.md「テスト」）---
lab_test_load_error <- function(path) {
  data.frame(file = basename(path), test = "読み込み", result = "ERROR",
             detail = "テストファイルを読み込めませんでした。", stringsAsFactors = FALSE)
}

# --- テストの判定と補足を結果の表にする（README.md「テスト」）---
lab_test_rows <- function(results) {
  rows <- lapply(unclass(results), function(test) {
    # --- 指定の種類の結果だけを取り出す（README.md「テスト」）---
    pick <- function(kind) Filter(function(x) inherits(x, kind), test$results)
    found <- list(ERROR = pick("expectation_error"), FAIL = pick("expectation_failure"),
                  SKIP = pick("expectation_skip"))
    hit <- names(found)[lengths(found) > 0L]
    status <- if (length(hit)) hit[1L] else "PASS"
    if (status == "ERROR" && (is.na(test$test) || !nzchar(test$test))) {
      return(lab_test_load_error(test$file))
    }
    detail <- if (length(hit)) lab_test_detail(conditionMessage(found[[status]][[1L]])) else ""
    data.frame(file = basename(test$file), test = test$test, result = status, detail = detail,
               stringsAsFactors = FALSE)
  })
  if (!length(rows)) {
    return(data.frame(file = character(), test = character(), result = character(),
                      detail = character(), stringsAsFactors = FALSE))
  }
  do.call(rbind, rows)
}

# --- 読み込みの失敗を含めてテスト結果を集める（README.md「テスト」）---
lab_collect_tests <- function(dir, reporter) {
  paths <- testthat::find_test_scripts(dir)
  readable <- vapply(paths, function(path) {
    tryCatch({
      suppressWarnings(parse(path, keep.source = FALSE, encoding = "UTF-8"))
      TRUE
    }, error = function(e) FALSE)
  }, logical(1L))
  if (length(paths) && all(readable)) {
    results <- testthat::test_dir(dir, reporter = reporter, stop_on_failure = FALSE,
                                  stop_on_warning = FALSE)
    lab_test_rows(results)
  } else {
    parts <- lapply(paths[!readable], lab_test_load_error)
    for (path in paths[readable]) {
      parts[[length(parts) + 1L]] <- lab_test_rows(testthat::test_file(path, reporter = reporter))
    }
    do.call(rbind, parts)
  }
}

# --- テストを実行し、成否を CSV と終了値に残す（README.md「テスト」）---
lab_run_tests <- function(dir = "tests/testthat", reporter = "summary", run_id = "") {
  # --- 読み込めない準備ファイルのパスを取り出す（README.md「テスト」）---
  helper_error <- function(e) {
    for (i in rev(seq_len(sys.nframe()))) {
      if (!identical(sys.function(i), testthat::source_file)) next
      path <- sys.frame(i)$path
      if (grepl("^helper.*[.][rR]$", basename(path))) invokeRestart("lab_helper_error", path)
    }
  }
  rows <- withRestarts(withCallingHandlers(lab_collect_tests(dir, reporter), error = helper_error),
                       lab_helper_error = lab_test_load_error)
  if (NROW(rows) == 0L) {
    rows <- data.frame(file = "", test = "対象なし", result = "ERROR", detail = "テストがありません。",
                       stringsAsFactors = FALSE)
  }
  out <- if (nzchar(run_id)) file.path("outputs", "tables", run_id) else
    Sys.getenv("LAB_TESTS_DIR", file.path("outputs", "tables", "tests"))
  dir.create(out, recursive = TRUE, showWarnings = FALSE)
  file <- if (nzchar(run_id)) "tests.csv" else paste0(odbc_now("%Y%m%d_%H%M%S"), "_tests.csv")
  path <- odbc_output_path(out, file)
  contract_write_csv(rows, path)
  statuses <- ifelse(rows$result == "ERROR", "FAIL", rows$result)
  items <- ifelse(nzchar(rows$file), paste0(rows$file, ": ", rows$test), rows$test)
  odbc_append_result("tests", statuses, items, path, run_id)
  message("[test] 結果: ", path, "（PASS ", sum(rows$result == "PASS"), "・FAIL ",
          sum(rows$result == "FAIL"), "・ERROR ", sum(rows$result == "ERROR"), "・SKIP ",
          sum(rows$result == "SKIP"), "）")
  if (any(rows$result %in% c("FAIL", "ERROR"))) {
    stop("通らなかったテストがあります（", path, "）。", call. = FALSE)
  }
  invisible(rows)
}

# --- コマンドから指定された単体テストを実行する（README.md「テスト」）---
if (sys.nframe() == 0L) {
  source("R/odbc-output.R")
  run_id <- Sys.getenv("LAB_RUN_ID")
  Sys.unsetenv("LAB_RUN_ID")
  lab_run_tests(run_id = run_id)
}
