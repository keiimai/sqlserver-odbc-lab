# --- 接続の検査と診断の入口（対：tools/check.py、../README.md「使い方」）---

# --- 指定された接続の検査や診断を実行する（../README.md「使い方」）---
if (sys.nframe() == 0L) {
  source("R/odbc.R")
  source("R/odbc-output.R")
  source("R/odbc-checks.R")
  args <- commandArgs(trailingOnly = TRUE)
  if (identical(args, "--diagnose")) {
    odbc_diagnose(write = TRUE)
  } else if (identical(args, "--check")) {
    odbc_check(write = TRUE)
  } else if (identical(args, "--readonly-check")) {
    odbc_readonly_check(write = TRUE)
  } else if (identical(args, "--types-check")) {
    odbc_check_types(write = TRUE)
  } else {
    stop("Usage: Rscript tools/check.R {--check|--diagnose|--readonly-check|--types-check}",
         call. = FALSE)
  }
}
