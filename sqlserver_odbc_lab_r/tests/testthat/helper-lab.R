# --- ラボのテストに共通する準備（対：tests/conftest.py、README.md「テスト」）---

# --- BOM 付き UTF-8 の CSV を行と列に戻す（README.md「テスト」）---
lab_test_read_csv <- function(path, ...) {
  utils::read.csv(path, fileEncoding = "UTF-8-BOM", ...)
}

# --- 検査 CSV と結果の一覧の一時の出力先を用意し、テストが終われば戻す（README.md「テスト」）---
local_checks_dir <- function(env = parent.frame()) {
  root <- withr::local_tempdir(.local_envir = env)
  dir <- file.path(root, "checks")
  withr::local_envvar(LAB_CHECKS_DIR = dir, LAB_RESULTS_FILE = file.path(root, "lab-results.csv"),
                      .local_envir = env)
  dir
}
