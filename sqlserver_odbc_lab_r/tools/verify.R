# --- 通しの確認を実行し、記録を始めて閉じる（対：tools/verify.py、README.md「確認」）---

# --- 確認で使う関数を読み込む（README.md「確認」）---
if (!exists("odbc_verify", mode = "function")) {
  for (path in c("R/repro.R", "R/odbc.R", "R/odbc-output.R", "R/odbc-checks.R",
                 "R/fixture.R", "R/odbc-schema.R", "R/odbc-validation.R",
                 "R/odbc-stages.R", "R/odbc-verify.R")) {
    source(path)
  }
}

# --- 通しの確認を実行し、失敗理由を標準エラーに出す（README.md「確認」）---
verify_cli <- sys.nframe() == 0L
withCallingHandlers({
  config <- "configs/verify.yaml"
  cfg <- repro_config_load(config)
  config_yaml <- readBin(config, "raw", n = file.info(config)$size)
  repro_set_seed(cfg$seed)
  extract <- cfg[["extract"]]
  state <- repro_run(cfg, inputs = c(config, extract[["query"]], extract[["validation"]]))
  result <- tryCatch(odbc_verify(state, cfg, config_yaml), error = function(e) {
    repro_fail(state, e)
    stop(e)
  })
  if (nzchar(result$reason)) {
    repro_fail(result$state, result$reason)
    stop(result$reason, call. = FALSE)
  }
  repro_finish(result$state)
  cat("LAB VERIFY PASS\n")
}, error = function(e) {
  if (verify_cli) {
    cat("Error: ", conditionMessage(e), "\n", sep = "", file = stderr())
    quit(save = "no", status = 1L, runLast = FALSE)
  }
})
