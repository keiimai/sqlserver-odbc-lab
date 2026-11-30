# --- 通しの確認とノートブックの記録のテスト（対：tests/test_odbc_verify.py、README.md「テスト」）---

#: R/ の場所（テストは一時フォルダに移ってから読むので、先に決めておく）。
R_DIR <- normalizePath("../../R")

#: 通しの確認の入口（同じく先に決めておく）。
VERIFY_ENTRY <- normalizePath("../../tools/verify.R")

# --- 通る接続の検査の代わり（確認は自分の CSV に残すので、検査の CSV は書かせない）（README.md「テスト」）---
passing_check <- function(write) {
  stopifnot(isFALSE(write))
  invisible(TRUE)
}

# --- R/ を別の環境に読み、接続の検査と取得を差し替える（README.md「テスト」）---
load_verify <- function(check, query) {
  env <- new.env()
  for (path in list.files(R_DIR, pattern = "[.][Rr]$", full.names = TRUE)) sys.source(path, env)
  env$odbc_check <- check
  env$odbc_query <- query
  env
}

# --- 入口 tools/verify.R を、接続を差し替えた環境で走らせ、記録の state を返す（README.md「テスト」）---
run_verify <- function(env) {
  sys.source(VERIFY_ENTRY, env)
  invisible(env$result$state)
}

# --- 一時フォルダに、確認の設定を持つプロジェクトと約束事を作り、そこへ移る（README.md「テスト」）---
local_verify_project <- function(env = parent.frame()) {
  root <- normalizePath(withr::local_tempdir(.local_envir = env))
  dir.create(file.path(root, "project", "configs"), recursive = TRUE)
  file.copy(normalizePath("../../../contract"), root, recursive = TRUE)
  file.copy("../../configs/verify.yaml", file.path(root, "project", "configs"))
  writeLines(c("package\tversion\tsha256", "odbc\t1.0\tx"), file.path(root, "versions.tsv"))
  writeLines("{\"version\": \"18.7.1.1-1\"}", file.path(root, "driver.json"))
  writeLines(c("\"stage\",\"item\",\"status\",\"detail\"", "\"image\",\"x\",\"PASS\",\"\""),
             file.path(root, "preflight.csv"))
  withr::local_envvar(LAB_CONTRACT_DIR = file.path(root, "contract"), OMP_NUM_THREADS = "1",
                      OPENBLAS_NUM_THREADS = "1", REPRO_RUN_ID = NA, LAB_IMAGE_ID = "sha256:x",
                      LAB_PLATFORM = "linux/arm64", LAB_IMAGE_TAR = "r.tar",
                      LAB_IMAGE_TAR_SHA256 = "abc",
                      LAB_IMAGE_VERSIONS_FILE = file.path(root, "versions.tsv"),
                      LAB_DRIVER_INFO = file.path(root, "driver.json"), LAB_DRIVER_SOURCE = "lab",
                      LAB_SQL_KIND = "lab", LAB_VERIFY_SCOPE = NA, LAB_ODBC_EXTRA = NA,
                      LAB_PREFLIGHT_FILE = file.path(root, "preflight.csv"),
                      .local_envir = env)
  withr::local_dir(file.path(root, "project"), .local_envir = env)
  root
}

# --- 自作データと同じ 3 行（score を変えられる）（../sqlserver/sql/setup-fixture.sql）---
fixture_rows <- function(score = c(3L, 8L, 4L)) {
  data.frame(fixture_id = 1:3, category = c("alpha", "beta", "alpha"), score = score)
}

# --- CSV を、BOM を除いた行の文字にする（README.md「テスト」）---
read_csv_lines <- function(path) {
  sub("^\ufeff", "", readLines(path, encoding = "UTF-8", warn = FALSE))
}

# --- 記録を読む（README.md「テスト」）---
read_record <- function(state) jsonlite::read_json(state$meta_path)

# --- すべて確かめられれば PASS を記録し、イメージの素性も残す（README.md「テスト」）---
test_that("取得・検証・集計が通れば PASS を記録し、イメージの素性を残す", {
  local_verify_project()
  env <- load_verify(function(write) cat("SQL SERVER ODBC OK\n"), function(...) fixture_rows())
  output <- capture.output(state <- run_verify(env))
  expect_true(any(grepl("LAB VERIFY PASS", output, fixed = TRUE)))
  expect_false(any(grepl("SQL SERVER ODBC OK", output, fixed = TRUE)))
  ledger <- read_record(state)$ledger
  expect_identical(ledger$result, "PASS")
  expect_identical(ledger$image_id, "sha256:x")
  expect_identical(ledger$image_tar_sha256, "abc")
  expect_identical(nchar(ledger$image_versions_sha256), 64L)
  expect_identical(ledger$n_rows, 3L)
  expect_identical(ledger[c("driver_source", "driver_version", "sql_server", "auth")],
                   list(driver_source = "lab", driver_version = "18.7.1.1-1",
                        sql_server = "lab", auth = "password"))
  expect_identical(nchar(ledger$driver_info_sha256), 64L)
  out <- file.path("outputs", "tables", state$run_id)
  expect_identical(read_csv_lines(file.path(out, "verify-checks.csv")),
                   c("\"check\",\"status\",\"detail\"", "\"connection\",\"PASS\",\"\"",
                     "\"extract\",\"PASS\",\"rows=3\"", "\"validation\",\"PASS\",\"\"",
                     "\"summary\",\"PASS\",\"\""))
  checks <- lab_test_read_csv(file.path(out, "validation-checks.csv"))
  expect_identical(names(checks), c("check", "column", "status", "violations"))
  expect_true(all(checks$status == "PASS"))
  expect_identical(readBin(file.path(out, "summary.csv"), "raw", 1e4),
                   readBin(env$contract_path("tests", "fixture-summary.csv"), "raw", 1e4))
  expect_true(file.exists(file.path(out, "preflight.csv")))
  paths <- vapply(read_record(state)$artifacts, function(x) x$path, character(1))
  expect_true(all(file.path(out, c("verify-checks.csv", "validation-checks.csv", "summary.csv",
                                   "preflight.csv")) %in% paths))
  results <- lab_test_read_csv(file.path("outputs", "tables", "lab-results.csv"))
  expect_identical(results$kind, "verify")
  expect_identical(results$result, "PASS")
  expect_identical(results$run_id, state$run_id)
  expect_true(all(c("image_record", "sql_server_version", "kerberos") %in% names(ledger)))
})

# --- 版の記録と事前検査の成果物には、通常ファイルだけを使う（README.md「テスト」）---
test_that("版の記録は通常ファイルのパスと内容のハッシュだけを残す", {
  local_verify_project()
  env <- load_verify(passing_check, function(...) fixture_rows())
  file <- "versions with space"
  writeBin(charToRaw("abc"), file)
  digest <- "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
  for (path in c(file, ".", "missing")) {
    withr::local_envvar(LAB_IMAGE_VERSIONS_FILE = path)
    ledger <- env$odbc_image_ledger()
    expect_identical(ledger$image_versions_file, if (path == file) file else "")
    expect_identical(ledger$image_versions_sha256, if (path == file) digest else "")
  }
})

# --- ドライバー情報は通常ファイルのハッシュと完全一致の版を記録する（README.md「テスト」）---
test_that("ドライバー情報は通常ファイルのハッシュと完全一致の版を記録する", {
  local_verify_project()
  env <- load_verify(passing_check, function(...) fixture_rows())
  path <- "driver-info.json"
  for (absent in c(".", path)) {
    withr::local_envvar(LAB_DRIVER_INFO = absent)
    ledger <- env$odbc_site_ledger()
    expect_identical(c(ledger$driver_version, ledger$driver_info_sha256), c("", ""))
  }
  withr::local_envvar(LAB_DRIVER_INFO = path)
  cases <- list('{"version":null}' = "", '{"version_old":"18"}' = "", "[1]" = "", "null" = "",
                '{"version":0}' = 0L, '{"version":false}' = FALSE, '{"version":"18"}' = "18")
  for (json in names(cases)) {
    writeBin(charToRaw(json), path)
    ledger <- env$odbc_site_ledger()
    expect_identical(ledger$driver_version, cases[[json]])
    expect_identical(ledger$driver_info_sha256, digest::digest(path, "sha256", file = TRUE))
  }
  writeLines("{", path)
  expect_error(env$odbc_site_ledger())
})

# --- 事前検査はコピーに成功したファイルだけを成果物に含める（README.md「テスト」）---
test_that("事前検査はコピー成功で記録し、コピー先で失敗した場合は入口で失敗を記録する", {
  local_verify_project()
  env <- load_verify(passing_check, function(...) fixture_rows())
  source <- Sys.getenv("LAB_PREFLIGHT_FILE")
  for (path in c(source, ".", "missing")) {
    withr::local_envvar(LAB_PREFLIGHT_FILE = path)
    paths <- env$odbc_verify_outputs("probe", c(connection = "PASS"), c(connection = ""))
    expect_identical("preflight.csv" %in% basename(paths), path == source)
    if (path == source) expect_identical(read_csv_lines(paths[2]), read_csv_lines(source))
  }
  withr::local_envvar(REPRO_RUN_ID = "copy_failed", LAB_PREFLIGHT_FILE = source)
  dir.create("outputs/tables/copy_failed/preflight.csv", recursive = TRUE)
  expect_error(run_verify(env), "事前検査の記録をコピーできません")
  expect_identical(read_record(env$state)$status, "failed")
})

# --- 既にある SQL Server では、接続だけを確かめ、ほかの段は SKIP と記録する（README.md「テスト」）---
test_that("既にある SQL Server では接続だけを確かめ、ほかの段は SKIP と記録する", {
  local_verify_project()
  withr::local_envvar(LAB_VERIFY_SCOPE = "connection", LAB_SQL_KIND = "existing",
                      LAB_ODBC_EXTRA = "Trusted_Connection=yes")
  env <- load_verify(passing_check, function(...) stop("呼ばれないはず"))
  output <- capture.output(state <- run_verify(env))
  expect_true(any(grepl("LAB VERIFY PASS", output, fixed = TRUE)))
  ledger <- read_record(state)$ledger
  expect_identical(unlist(ledger[c("check_connection", "check_extract", "check_validation",
                                   "check_summary", "result", "sql_server", "auth",
                                   "extra_keys")], use.names = FALSE),
                   c("PASS", "SKIP", "SKIP", "SKIP", "PASS", "existing", "trusted",
                     "Trusted_Connection"))
  out <- file.path("outputs", "tables", state$run_id)
  written <- lab_test_read_csv(file.path(out, "verify-checks.csv"))
  expect_identical(written$detail[2:4], rep(env$ODBC_VERIFY_SKIPPED, 3L))
  expect_false(file.exists(file.path(out, "validation-checks.csv")))
  expect_false(file.exists(file.path(out, "summary.csv")))
  result <- env$odbc_verify(list(run_id = "minimal"), list())
  expect_identical(result$reason, "")
  statuses <- lab_test_read_csv("outputs/tables/minimal/verify-checks.csv")$status
  expect_identical(statuses, c("PASS", rep("SKIP", 3L)))
})

# --- 接続限定の入口は設定にある入力ファイルだけを記録する（README.md「テスト」）---
test_that("接続限定は取得設定を省略でき、指定した入力パスだけを記録する", {
  local_verify_project()
  withr::local_envvar(LAB_VERIFY_SCOPE = "connection")
  env <- load_verify(passing_check, function(...) stop("呼ばれないはず"))
  env$odbc_server_version <- function() list(sql_server_version = "", sql_server_edition = "")
  config <- "configs/verify.yaml"
  writeLines("SELECT 1", "query.txt")
  writeLines("{}", "validation.txt")
  for (keys in list(character(), "query", "validation", c("query", "validation"))) {
    cfg <- list(seed = 42L)
    files <- paste0(keys, ".txt", recycle0 = TRUE)
    if (length(keys)) cfg$extract <- as.list(stats::setNames(files, keys))
    yaml::write_yaml(cfg, config)
    expect_output(state <- run_verify(env), "LAB VERIFY PASS")
    record <- read_record(state)
    expect_identical(record$status, "success")
    expect_identical(vapply(record$inputs, function(x) x$path, character(1)), c(config, files))
    hashes <- vapply(record$inputs, function(x) x$sha256, character(1))
    expect_identical(hashes, unname(vapply(c(config, files), digest::digest, character(1),
                                         algo = "sha256", file = TRUE)))
    stages <- paste0("check_", c("connection", "extract", "validation", "summary"))
    expect_identical(unname(unlist(record$ledger[stages])), c("PASS", rep("SKIP", 3L)))
  }
})

# --- 全段の確認では、設定が欠けた段を実行記録と CSV に残す（README.md「テスト」）---
test_that("全段の確認は取得設定の欠落を該当段の FAIL として記録する", {
  local_verify_project()
  env <- load_verify(passing_check, function(...) fixture_rows())
  config <- "configs/verify.yaml"
  original <- yaml::read_yaml(config)
  original$extract$params <- as.list(original$extract$params)
  stages <- paste0("check_", c("connection", "extract", "validation", "summary"))
  for (key in c("extract", "query", "validation", "extract_backup", "query_backup",
                "validation_backup")) {
    missing <- sub("_backup$", "", key)
    cfg <- list(seed = original$seed, extract = original$extract)
    if (missing == "extract") {
      cfg[[key]] <- cfg[["extract"]]
      cfg[["extract"]] <- NULL
    } else {
      cfg[["extract"]][[key]] <- cfg[["extract"]][[missing]]
      cfg[["extract"]][[missing]] <- NULL
    }
    yaml::write_yaml(cfg, config)
    expect_error(run_verify(env), "確認に失敗しました")
    record <- read_record(env$state)
    expect_identical(record$status, "failed")
    paths <- vapply(record$inputs, function(x) x$path, character(1))
    expect_identical(paths, c(config, cfg[["extract"]][["query"]],
                              cfg[["extract"]][["validation"]]))
    expected <- if (missing == "validation") c("PASS", "PASS", "FAIL", "SKIP") else
      c("PASS", "FAIL", "SKIP", "SKIP")
    expect_identical(unname(unlist(record$ledger[stages])), expected)
    csv <- lab_test_read_csv(file.path("outputs", "tables", record$run_id, "verify-checks.csv"))
    expect_identical(paste0("check_", csv$check), stages)
    expect_identical(csv$status, expected)
  }
})

# --- コマンドからの起動で失敗時の標準エラーと終了コードを確かめる（README.md「テスト」）---
test_that("確認のコマンドは失敗理由を標準エラーに出して終了する", {
  local_verify_project()
  dir.create("R")
  file.copy(list.files(R_DIR, full.names = TRUE), "R")
  dir.create("query-dir")
  writeLines(c("seed: 42", "extract:", "  query: query-dir"), "configs/verify.yaml")
  out <- withr::local_tempfile()
  err <- withr::local_tempfile()
  status <- system2("Rscript", c("--vanilla", shQuote(VERIFY_ENTRY)), stdout = out, stderr = err)
  expect_identical(status, 1L)
  expect_length(readLines(out, warn = FALSE), 0L)
  expect_identical(readLines(err, encoding = "UTF-8"), paste0(
    "Error: query-dir はフォルダです。inputs にはファイルを 1 つずつ渡してください",
    "（→ docs/REPRODUCIBILITY.md 2 節）"
  ))
})

# --- params の配列を束縛し、省略と null を0件として扱う（README.md「テスト」）---
test_that("取得設定の params は配列を束縛し、省略と null を0件として取得する", {
  local_verify_project()
  path <- "configs/verify.yaml"
  original <- readLines(path, encoding = "UTF-8")
  original[grep("^  query:", original)] <- "  query: params.sql"
  line <- grep("^  params:", original)
  cases <- list(omitted = NULL, "null" = NULL, "[]" = NULL, "[1]" = 1L,
                "\n    - 1" = 1L, "[1, 2]" = 1:2, "1" = FALSE, "{}" = FALSE, "{a: 1}" = FALSE)
  env <- load_verify(passing_check, function(sql, params, ...) {
    received <<- params
    fixture_rows()
  })
  env$odbc_server_version <- function() list()
  for (form in names(cases)) {
    config <- original
    if (form == "omitted") config <- config[-line] else config[line] <- paste("  params:", form)
    writeLines(config, path)
    expected <- cases[[form]]
    sql <- switch(as.character(length(expected)), "0" = "SELECT 1", "1" = "SELECT ?", "SELECT ?, ?")
    writeLines(sql, "params.sql")
    received <- NULL
    if (identical(expected, FALSE)) {
      expect_error(run_verify(env), "確認に失敗しました（extract）", fixed = TRUE)
      expect_null(received)
      expect_identical(read_record(env$state)$ledger$check_validation, "SKIP")
    } else {
      expect_output(run_verify(env), "LAB VERIFY PASS")
      expect_identical(received, as.list(expected))
    }
  }
  cfg <- sub("enabled: true", "enabled: false", original, fixed = TRUE)
  writeLines(cfg, path)
  writeLines("SELECT ?", "params.sql")
  received <- NULL
  expect_warning(expect_output(run_verify(env), "LAB VERIFY PASS"), "repro.enabled=false")
  expect_identical(received, list(0L))
})

# --- 値が検証条件や期待値と違えば、FAIL を記録して止める（README.md「テスト」）---
test_that("値が検証条件と期待値に合わなければ、failed を記録して止める", {
  local_verify_project()
  env <- load_verify(passing_check, function(...) fixture_rows(c(3L, 9L, 4L)))
  expect_error(capture.output(run_verify(env)), "確認に失敗しました（validation,summary）")
  record <- jsonlite::read_json(Sys.glob("outputs/repro/*/*_run.json"))
  expect_identical(record$status, "failed")
  expect_identical(record$ledger$check_extract, "PASS")
  expect_identical(record$ledger$result, "FAIL")
  out <- file.path("outputs", "tables", record$run_id)
  written <- lab_test_read_csv(file.path(out, "verify-checks.csv"))
  expect_identical(written$detail, c("", "rows=3", "score:max", "期待値と違う"))
  expect_identical(read_csv_lines(file.path(out, "summary.csv"))[-1L],
                   c("\"alpha\",2,7", "\"beta\",1,9"))
  results <- lab_test_read_csv(file.path("outputs", "tables", "lab-results.csv"))
  expect_identical(c(results$result, results$failed), c("FAIL", "validation・summary"))
})

# --- 検証・集計の段で止まれば、その段に理由を書き、接続の誤りとは分ける（README.md「テスト」）---
test_that("検証・集計の段で止まれば、その段に理由を書き、接続の誤りとは分ける", {
  local_verify_project()
  env <- load_verify(passing_check, function(...) {
    data.frame(fixture_id = 1:3, category = c("alpha", "beta", "alpha"), score = c(3, 8.5, 4))
  })
  error <- tryCatch(capture.output(run_verify(env)), error = conditionMessage)
  expect_match(error, env$ODBC_VERIFY_INPUT_ERROR, fixed = TRUE)
  record <- jsonlite::read_json(Sys.glob("outputs/repro/*/*_run.json"))
  out <- file.path("outputs", "tables", record$run_id)
  written <- lab_test_read_csv(file.path(out, "verify-checks.csv"))
  expect_identical(written$status, c("PASS", "PASS", "FAIL", "FAIL"))
  expect_identical(written$detail[4], env$ODBC_VERIFY_INPUT_ERROR)
  expect_true(file.exists(file.path(out, "validation-checks.csv")))
  expect_false(file.exists(file.path(out, "summary.csv")))
})

# --- 繋がらなければ、生のメッセージを出さずに分類して止める（README.md「テスト」）---
test_that("繋がらなければ、生のメッセージを出さずに分類して止める", {
  local_verify_project()
  env <- load_verify(function(write) stop("Login failed for user 'secret-host'"),
                     function(...) stop("呼ばれないはず"))
  error <- tryCatch(capture.output(run_verify(env)), error = conditionMessage)
  expect_match(error, "確認に失敗しました（connection）", fixed = TRUE)
  expect_identical(jsonlite::read_json(Sys.glob("outputs/repro/*/*_run.json"))$status, "failed")
  expect_match(error, "認証情報または利用者権限を確認", fixed = TRUE)
  expect_false(grepl("secret-host", error, fixed = TRUE))
  written <- read_csv_lines(Sys.glob("outputs/tables/*/verify-checks.csv"))
  expect_identical(written[2], "\"connection\",\"FAIL\",\"認証情報または利用者権限を確認\"")
  expect_identical(written[3:5], paste0("\"", c("extract", "validation", "summary"),
                                       "\",\"SKIP\",\"connection で停止\""))
  expect_false(any(grepl("secret-host", written, fixed = TRUE)))
})

# --- 通しの確認が予定された接続・版取得・データ取得だけを一度ずつ呼ぶ（README.md「テスト」）---
test_that("接続限定・接続失敗・取得後の違反でも SQL を重ねて実行しない", {
  local_verify_project()
  for (case in c("success", "connection", "wrong_values", "invalid_input", "no_connection")) {
    withr::local_envvar(LAB_VERIFY_SCOPE = if (case == "connection") "connection" else "full")
    calls <- character()
    env <- load_verify(function(write) {
      calls <<- c(calls, "check")
      if (case == "no_connection") stop("login failed")
      passing_check(write)
    }, function(...) {
      calls <<- c(calls, "extract")
      scores <- switch(case, wrong_values = c(3L, 9L, 4L), invalid_input = c(3, 8.5, 4),
                       c(3L, 8L, 4L))
      fixture_rows(scores)
    })
    env$odbc_server_version <- function() {
      calls <<- c(calls, "version")
      list(sql_server_version = "", sql_server_edition = "")
    }
    if (case %in% c("success", "connection")) {
      expect_output(run_verify(env), "LAB VERIFY PASS")
    } else {
      expect_error(run_verify(env), "確認に失敗しました")
    }
    expected <- switch(case, no_connection = "check", connection = c("check", "version"),
                       c("check", "version", "extract"))
    expect_identical(calls, expected)
  }
})

# --- 段ごとの判定は <名前>-checks.csv に書き、止まった段の補足は入力の誤りと接続の誤りに分ける（README.md「テスト」）---
test_that("段ごとの判定を <名前>-checks.csv に書き、止まった段の補足を分類する", {
  local_verify_project()
  env <- load_verify(passing_check, function(...) stop("呼ばれないはず"))
  path <- env$odbc_write_stages("run_1", "notebook", c(extract = "PASS", validation = "FAIL"),
                                c(validation = "score:max", extract = "rows=3"))
  expect_identical(path, file.path("outputs", "tables", "run_1", "notebook-checks.csv"))
  expect_identical(read_csv_lines(path),
                   c("\"check\",\"status\",\"detail\"", "\"extract\",\"PASS\",\"rows=3\"",
                     "\"validation\",\"FAIL\",\"score:max\""))
  path <- env$odbc_write_stages("run_1", "notebook", c(a = "PASS", b = "FAIL"), c(b = "detail"))
  expected <- "\"check\",\"status\",\"detail\"\n\"a\",\"PASS\",\"\"\n\"b\",\"FAIL\",\"detail\"\n"
  bytes <- readBin(path, "raw", n = file.size(path))
  expect_identical(bytes, c(as.raw(c(0xef, 0xbb, 0xbf)), charToRaw(expected)))
  path <- env$odbc_write_stages("run_1", "notebook", c(a = "PASS"), NULL)
  expect_identical(read_csv_lines(path)[2], "\"a\",\"PASS\",\"\"")
  path <- env$odbc_write_stages("run_1", "notebook", c(a = "PASS"), c(a = NA_character_))
  expect_identical(read_csv_lines(path)[2], "\"a\",\"PASS\",")
  expect_identical(env$odbc_stage_error("summary", "Login failed for user 'x'"),
                   env$ODBC_VERIFY_INPUT_ERROR)
  expect_identical(env$odbc_stage_error("validation", "anything"), env$ODBC_VERIFY_INPUT_ERROR)
  expect_identical(env$odbc_stage_error("extract", "Login failed for user 'x'"),
                   "認証情報または利用者権限を確認")
  expect_identical(env$odbc_stage_error("describe", "SSL error"), "証明書または暗号化設定を確認")
  checks <- c(extract = "PASS", validation = "FAIL")
  details <- c(extract = "", validation = "")
  expect_error(env$odbc_skip_after(checks, details, "unknown"), "unknown")
  expect_identical(env$odbc_skip_after(checks, details, "extract")$checks,
                   c(extract = "PASS", validation = "SKIP"))
  expect_identical(env$odbc_skip_after(checks, details, "validation"),
                   list(checks = checks, details = details))
})

# --- ノートブックの段は前の段で止まれば走らせず、止まった理由は分類して書き、表は記録に載せる印を付ける（README.md「テスト」）---
test_that("ノートブックの段は順に判定を入れ、止まったら後ろの段を走らせない", {
  local_verify_project()
  env <- load_verify(passing_check, function(...) stop("呼ばれないはず"))
  flow <- env$odbc_notebook_flow(list(run_id = "run_1"), c("extract", "validation", "summary"))
  expect_identical(unname(flow$checks), rep("FAIL", 3L))
  value <- env$odbc_notebook_step(flow, "extract", function() {
    env$odbc_notebook_table(flow, "summary.csv", env$fixture_expected())
    list(status = "PASS", detail = "rows=3", value = 3L)
  })
  expect_identical(value, 3L)
  expect_identical(flow$artifacts, file.path("outputs", "tables", "run_1", "summary.csv"))
  expect_true(file.exists(flow$artifacts))
  expect_null(env$odbc_notebook_step(flow, "validation", function() stop("Login failed for 'x'")))
  expect_identical(flow$details[["validation"]], env$ODBC_VERIFY_INPUT_ERROR)
  expect_null(env$odbc_notebook_step(flow, "summary", function() stop("呼ばれないはず")))
  expect_identical(unname(flow$checks), c("PASS", "FAIL", "SKIP"))
  expect_identical(unname(flow$details), c("rows=3", env$ODBC_VERIFY_INPUT_ERROR, "validation で停止"))
  expect_error(env$odbc_notebook_step(flow, "other", function() NULL), "段の名前")
})

# --- ノートブックの段で補足が無ければ空文字を記録する（README.md「テスト」）---
test_that("ノートブックの段は省略・NULL・スカラー NA の補足を空文字で記録する", {
  env <- load_verify(passing_check, function(...) fixture_rows())
  flow <- env$odbc_notebook_flow(list(run_id = "run_1"), "extract")
  # --- 1段を実行して記録された補足を返す（README.md「テスト」）---
  step <- function(result) {
    flow$details[["extract"]] <- "previous"
    env$odbc_notebook_step(flow, "extract", function() result)
    flow$details[["extract"]]
  }
  expect_identical(step(list(status = "PASS")), "")
  for (value in list(NULL, NA, NA_character_, NA_integer_, NA_real_, NA_complex_, "")) {
    expect_identical(step(list(status = "PASS", detail = value)), "")
  }
  for (value in list("rows=3", FALSE, 0, NaN)) {
    expect_identical(step(list(status = "PASS", detail = value)), as.character(value))
  }
})

# --- 空のノートブックは段の表の見出しを書いて停止する（README.md「テスト」）---
test_that("空のノートブックは段表の見出しを書いて停止する", {
  local_verify_project()
  env <- load_verify(passing_check, function(...) fixture_rows())
  state <- env$repro_run(env$repro_config_load("configs/verify.yaml"))
  flow <- env$odbc_notebook_flow(state, character())
  expect_error(env$odbc_notebook_result(state, "empty", flow))
  path <- file.path("outputs", "tables", state$run_id, "notebook-checks.csv")
  expect_identical(read_csv_lines(path), '"check","status","detail"')
  expect_false(file.exists("outputs/tables/lab-results.csv"))
  expect_null(state$ledger$result)
})

# --- ノートブックの段ごとの判定は、通っても止まっても notebook-checks.csv と結果の一覧に残す（README.md「テスト」）---
test_that("ノートブックの段ごとの判定は、通っても止まっても CSV と結果の一覧に残す", {
  local_verify_project()
  env <- load_verify(passing_check, function(...) stop("呼ばれないはず"))
  cfg <- env$repro_config_load("configs/verify.yaml")
  state <- env$repro_run(cfg)
  state$ledger <- list(result = "old", check_summary = "old", source = "before", note = NULL)
  flow <- env$odbc_notebook_flow(state, c("extract", "validation", "summary"))
  env$odbc_notebook_step(flow, "extract", function() {
    flow$ledger <- list(n_rows = 3L, source = "after", result = "pending")
    env$odbc_notebook_table(flow, "summary.csv", env$fixture_expected())
    list(status = "PASS", detail = "rows=3")
  })
  for (stage in c("validation", "summary")) {
    env$odbc_notebook_step(flow, stage, function() list(status = "PASS", detail = ""))
  }
  result <- env$odbc_notebook_result(state, "odbc-flow", flow)
  expect_identical(result$reason, "")
  expect_identical(anyDuplicated(names(result$state$ledger)), 0L)
  expect_identical(result$state$ledger[c("source", "note")], list(source = "after", note = NULL))
  expect_identical(read_record(state)$status, "running")
  env$repro_finish(result$state)
  record <- read_record(state)
  expect_identical(record$status, "success")
  expect_identical(record$ledger[c("n_rows", "check_summary", "result")],
                   list(n_rows = 3L, check_summary = "PASS", result = "PASS"))
  path <- file.path("outputs", "tables", state$run_id, "notebook-checks.csv")
  artifacts <- vapply(record$artifacts, function(x) x$path, character(1))
  expect_true(all(c(path, file.path(dirname(path), "summary.csv")) %in% artifacts))
  expect_identical(read_csv_lines(path)[2], "\"extract\",\"PASS\",\"rows=3\"")
  state <- env$repro_run(cfg)
  flow <- env$odbc_notebook_flow(state, c("extract", "validation", "summary"))
  env$odbc_notebook_step(flow, "extract", function() list(status = "PASS", detail = "rows=3"))
  env$odbc_notebook_step(flow, "validation", function() list(status = "FAIL", detail = "score:max"))
  result <- env$odbc_notebook_result(state, "odbc-flow", flow)
  expect_match(result$reason, "ノートブックの段が通りませんでした（validation）",
               fixed = TRUE)
  expect_identical(read_record(state)$status, "running")
  env$repro_fail(result$state, result$reason)
  record <- read_record(state)
  expect_identical(record$status, "failed")
  expect_match(record$error, "notebook-checks.csv", fixed = TRUE)
  failed <- file.path("outputs", "tables", state$run_id, "notebook-checks.csv")
  expect_identical(read_csv_lines(failed)[3:4],
                   c("\"validation\",\"FAIL\",\"score:max\"",
                     "\"summary\",\"SKIP\",\"validation で停止\""))
  results <- lab_test_read_csv(file.path("outputs", "tables", "lab-results.csv"))
  expect_identical(results$kind, rep("notebook:odbc-flow", 2L))
  expect_identical(results$result, c("PASS", "FAIL"))
  expect_identical(results$failed, c("", "validation"))
  expect_identical(results$file, c(path, failed))
  expect_identical(results$run_id[2], state$run_id)
})

# --- 描画の失敗時は実在する途中成果物を実行記録と一覧に載せる（README.md「テスト」）---
test_that("ラボからの描画が失敗したら途中成果物の保存先を記録する", {
  local_verify_project()
  env <- load_verify(passing_check, function(...) fixture_rows())
  operation <- "20261201_120000_r-notebook_0001"
  id <- "20261201_120000_odbc-flow_0002"
  dir.create(file.path("outputs", "repro", operation), recursive = TRUE)
  withr::local_envvar(LAB_RUN_ID = operation, REPRO_RUN_ID = id)
  state <- env$repro_run(env$repro_config_load("configs/verify.yaml"))
  flow <- env$odbc_notebook_flow(state, "validation")
  result <- env$odbc_notebook_result(state, "odbc-flow", flow)
  env$repro_fail(result$state, result$reason)
  partial <- file.path("outputs", "repro", id, "partial", "tables", id, "notebook-checks.csv")
  expect_true(file.exists(partial))
  expect_false(dir.exists(file.path("outputs", "tables", id)))
  expect_identical(read_record(state)$artifacts[[1L]]$path, partial)
  expect_identical(lab_test_read_csv("outputs/tables/lab-results.csv")$file, partial)
})

# --- 確認の入口とノートブックの終わりで、記録と一覧を確かめる（README.md「テスト」）---
for (entry in c("verify", "notebook")) {
  for (outcome in c("success", "stage", "write")) {
    test_that(paste("記録を閉じる", entry, outcome), {
      local_verify_project()
      check <- if (outcome == "stage") function(...) stop("login failed") else passing_check
      env <- load_verify(check, function(...) fixture_rows())
      if (outcome == "write") withr::local_envvar(LAB_RESULTS_FILE = getwd())
      if (entry == "verify") {
        # --- 接続を差し替えて通しの確認を実行する（README.md「テスト」）---
        run <- function() run_verify(env)
      } else {
        path <- file.path(dirname(R_DIR), "notebooks", "odbc-flow.qmd")
        doc <- readLines(path, encoding = "UTF-8")
        start <- match("#| label: finish", doc)
        end <- which(seq_along(doc) > start & doc == "```")[1L]
        cell <- parse(text = doc[seq.int(start + 1L, end - 1L)])
        env$state <- env$repro_run(env$repro_config_load("configs/verify.yaml"))
        env$flow <- env$odbc_notebook_flow(env$state, "connection")
        env$odbc_notebook_step(env$flow, "connection", function() {
          env$odbc_stage_connection()
        })
        env$show_table <- function(...) invisible(NULL)
        # --- ノートブックの最後のコードを実行する（README.md「テスト」）---
        run <- function() eval(cell, env)
      }
      if (outcome == "success") {
        invisible(utils::capture.output(run()))
      } else {
        suppressWarnings(expect_error(run()))
      }
      paths <- list.files("outputs/repro", "_run[.]json$", recursive = TRUE, full.names = TRUE)
      expect_length(paths, 1L)
      record <- jsonlite::read_json(paths[[1L]])
      expect_identical(record$status, if (outcome == "success") "success" else "failed")
      index <- "outputs/tables/lab-results.csv"
      if (outcome == "write") {
        expect_false(file.exists(index))
        expect_true(nzchar(record$error))
      } else {
        rows <- lab_test_read_csv(index)
        expect_identical(rows$result, if (outcome == "success") "PASS" else "FAIL")
      }
    })
  }
}

# --- 2 本のノートブックがあり、付属データの確認の設定と段がそろっている（README.md「テスト」）---
test_that("2 本のノートブックがあり、付属データの確認の設定と段がそろっている", {
  root <- dirname(R_DIR)
  expect_identical(list.files(file.path(root, "notebooks"), pattern = "[.](qmd|Rmd|ipynb)$"),
                   c("odbc-flow.qmd", "user-sql-check.qmd"))
  text <- paste(readLines(file.path(root, "notebooks", "odbc-flow.qmd"), encoding = "UTF-8"),
                collapse = "\n")
  expect_match(text, "configs/odbc-flow.yaml", fixed = TRUE)
  for (code in c("result <- tryCatch(odbc_notebook_result(state, \"odbc-flow\", flow)",
                 "repro_fail(state, result$reason)", "repro_finish(state)",
                 "flow$ledger <- c(odbc_image_ledger(), odbc_site_ledger())")) {
    expect_match(text, code, fixed = TRUE)
  }
  for (stage in c("connection", "types", "describe", "extract", "validation", "summary",
                  "chunk")) {
    expect_match(text, paste0("odbc_notebook_step(flow, \"", stage, "\""), fixed = TRUE)
  }
  cfg <- yaml::read_yaml(file.path(root, "configs", "odbc-flow.yaml"))
  for (path in unlist(cfg$extract[c("query", "validation", "metadata_sql")])) {
    expect_true(file.exists(file.path(root, path)), label = path)
  }
  expect_true(cfg$chunk$batch_size >= 1)
})

# --- ノートブックの表は、欠損を空にし、数の列を右寄せ、ほかを左寄せにする（Python の表と同じ形）（README.md「テスト」）---
test_that("ノートブックの表は、欠損を空にし、数の列を右寄せ、ほかを左寄せにする", {
  lines <- readLines(file.path(dirname(R_DIR), "notebooks", "odbc-flow.qmd"), encoding = "UTF-8")
  start <- grep("^show_table <- function", lines)
  end <- start + which(lines[-seq_len(start)] == "}")[1L]
  env <- new.env()
  eval(parse(text = lines[start:end], encoding = "UTF-8"), env)
  shown <- as.character(env$show_table(data.frame(name = c("a", "b"), n = c(1L, NA),
                                                  flag = c(TRUE, NA))))
  expect_identical(gsub("-+", "-", shown[2L]), "|:-|-:|:-|")
  expect_identical(trimws(strsplit(shown[4L], "|", fixed = TRUE)[[1L]]), c("", "b", "", ""))
  expect_identical(trimws(strsplit(shown[3L], "|", fixed = TRUE)[[1L]]), c("", "a", "1", "TRUE"))
})

# --- LAB_ODBC_EXTRA の形が誤っていても、記録の素性は止めずに auth を unknown にする（README.md「テスト」）---
test_that("LAB_ODBC_EXTRA の形が誤っていても、記録の素性は止めずに auth を unknown にする", {
  local_verify_project()
  withr::local_envvar(LAB_ODBC_EXTRA = "形の誤り")
  env <- load_verify(passing_check, function(...) stop("呼ばれないはず"))
  ledger <- env$odbc_site_ledger()
  expect_identical(ledger[c("auth", "extra_keys")], list(auth = "unknown", extra_keys = ""))
})

# --- 接続の検査が通れば版を返し、止まれば理由をそのまま呼ぶ側に渡す（README.md「テスト」）---
test_that("接続の段は版を返し、接続に失敗したら版を読まない", {
  checked <- 0L
  version_reads <- 0L
  env <- load_verify(function(write) {
    checked <<- checked + 1L
    passing_check(write)
  }, function(...) stop("呼ばれないはず"))
  version <- list(sql_server_version = "16", sql_server_edition = "Developer")
  env$odbc_server_version <- function() {
    version_reads <<- version_reads + 1L
    version
  }
  expect_identical(env$odbc_stage_connection(), list(status = "PASS", detail = "", value = version))
  expect_identical(checked, 1L)
  env$odbc_check <- function(...) stop("接続できません")
  expect_error(env$odbc_stage_connection(), "接続できません")
  expect_identical(version_reads, 1L)
})

# --- 型の段は、通らなかった項目の名前を元の順に並べる（README.md「テスト」）---
test_that("型の段は通らなかった項目の名前を返す", {
  data <- data.frame(test = 1L)
  env <- load_verify(passing_check, function(sql) {
    expect_identical(sql, env$ODBC_TYPES_SQL)
    data
  })
  table <- env$odbc_check_row(c("a", "b"), c("PASS", "PASS"), "")
  env$odbc_type_checks <- function(x) {
    expect_identical(x, data)
    table
  }
  expect_identical(env$odbc_stage_types(), list(status = "PASS", detail = "", value = table))
  table$status <- c("FAIL", "FAIL")
  expect_identical(env$odbc_stage_types(), list(status = "FAIL", detail = "a,b", value = table))
})

# --- 列を調べる段は、列数と型の表を返す（README.md「テスト」）---
test_that("列を調べる段は列数と型の表を返す", {
  env <- load_verify(passing_check, function(...) stop("呼ばれないはず"))
  table <- data.frame(ordinal = 1L, name = "score", sql_type = "int", language_type = "int",
                      nullable = FALSE)
  env$odbc_describe <- function(sql, params, metadata_sql, metadata_params) {
    expect_identical(list(sql, params, metadata_sql, metadata_params),
                     list("sql", list(0L), "metadata", "@x int"))
    table
  }
  result <- env$odbc_stage_describe("sql", list(0L), "metadata", "@x int")
  expect_identical(result, list(status = "PASS", detail = "columns=1", value = table))
})

# --- 取得の段は、指定した条件で読んだ全行と行数を返す（README.md「テスト」）---
test_that("取得の段は条件どおりに読んだ全行と行数を返す", {
  data <- fixture_rows()
  env <- load_verify(passing_check, function(sql, params, batch_size) {
    expect_identical(list(sql, params, batch_size), list("sql", list(0L), 2L))
    data
  })
  result <- env$odbc_stage_extract("sql", list(0L), 2L)
  expect_identical(result, list(status = "PASS", detail = "rows=3", value = data))
})

# --- 検証の段は、判定と通らなかった検査の名前と表を返す（README.md「テスト」）---
test_that("検証の段は通らなかった検査の名前と表を返す", {
  root <- local_verify_project()
  env <- load_verify(passing_check, function(...) stop("呼ばれないはず"))
  path <- file.path(root, "contract", "fixture-validation.json")
  result <- env$odbc_stage_validation(fixture_rows(), path)
  expect_identical(c(result$status, result$detail), c("PASS", ""))
  expect_true(result$value$validation$ok)
  expect_true(all(result$value$table$status == "PASS"))
  result <- env$odbc_stage_validation(fixture_rows(c(3L, 9L, 4L)), path)
  expect_identical(c(result$status, result$detail), c("FAIL", "score:max"))
  expect_false(result$value$validation$ok)
  table <- result$value$table
  expect_true(any(table$check == "max" & table$column == "score" & table$status == "FAIL" &
                    table$violations == 1L))
})

# --- 集計の段は期待値と比べ、期待値を読めないときも先に集計を渡す（README.md「テスト」）---
test_that("集計の段は期待値と比べる前に集計を渡せる", {
  local_verify_project()
  env <- load_verify(passing_check, function(...) stop("呼ばれないはず"))
  expected <- env$fixture_expected()
  result <- env$odbc_stage_summary(fixture_rows())
  expect_identical(result, list(status = "PASS", detail = "", value = expected))
  result <- env$odbc_stage_summary(fixture_rows(c(3L, 9L, 4L)))
  expect_identical(c(result$status, result$detail), c("FAIL", "期待値と違う"))
  calls <- list()
  # --- 段が返す集計結果を控える（README.md「テスト」）---
  collect <- function(value) calls[[length(calls) + 1L]] <<- value
  expect_error(env$odbc_stage_summary(data.frame(id = integer()), collect),
               "列がありません: category・score", fixed = TRUE)
  expect_length(calls, 0L)
  result <- env$odbc_stage_summary(fixture_rows()[FALSE, ], collect)
  expect_identical(result$status, "FAIL")
  expect_identical(calls, list(result$value))
  expect_identical(nrow(result$value), 0L)
  env$fixture_expected <- function() stop("期待値を読めません")
  totals <- NULL
  expect_error(env$odbc_stage_summary(fixture_rows(), function(value) totals <<- value),
               "期待値を読めません")
  expect_identical(totals, expected)
})

# --- 必須列が足りない空の取得結果は、verify の集計 CSV を書く前に止める（README.md「テスト」）---
test_that("必須列のない空の結果では verify は集計 CSV を書かない", {
  local_verify_project()
  env <- load_verify(passing_check, function(...) data.frame(id = integer()))
  env$odbc_server_version <- function() list(sql_server_version = "", sql_server_edition = "")
  expect_error(capture.output(run_verify(env)), env$ODBC_VERIFY_INPUT_ERROR, fixed = TRUE)
  record <- jsonlite::read_json(Sys.glob("outputs/repro/*/*_run.json"))
  out <- file.path("outputs", "tables", record$run_id)
  written <- lab_test_read_csv(file.path(out, "verify-checks.csv"))
  expect_identical(tail(written$status, 1L), "FAIL")
  expect_identical(tail(written$detail, 1L), env$ODBC_VERIFY_INPUT_ERROR)
  expect_false(file.exists(file.path(out, "summary.csv")))
})

# --- 分けて読む段は、途中の集計と表を返し、まとめて読んだ行数と比べる（README.md「テスト」）---
test_that("分けて読む段は途中の集計と表を返し、行数の違いを知らせる", {
  env <- load_verify(passing_check, function(...) stop("呼ばれないはず"))
  env$odbc_each_chunk <- function(sql, handler, params, batch_size) {
    expect_identical(list(sql, params, batch_size), list("sql", list(0L), 2L))
    data <- fixture_rows()
    handler(names(data), data[1:2, ])
    handler(names(data), data[3L, ])
  }
  result <- env$odbc_stage_chunk("sql", list(0L), 2L, 3L)
  expect_identical(c(result$status, result$detail), c("PASS", "rows=3"))
  expect_identical(result$value$running$n_rows, 3L)
  expect_equal(unname(unlist(result$value$table)), c(3, 0, 3, 8))
  result <- env$odbc_stage_chunk("sql", list(0L), 2L, 4L)
  expect_identical(c(result$status, result$detail), c("FAIL", "行数がまとめて読んだときと違う"))
})

# --- 通しの確認は検証で違反が返れば集計を続け、例外で止まれば以後を SKIP にする（README.md「テスト」）---
test_that("通しの確認は実行した段と前の段で停止した段を書き分ける", {
  local_verify_project()
  stages <- c("connection", "extract", "validation", "summary")
  cases <- list(connection = c("FAIL", "SKIP", "SKIP", "SKIP"),
                extract = c("PASS", "FAIL", "SKIP", "SKIP"),
                invalid = c("PASS", "PASS", "FAIL", "PASS"),
                validation = c("PASS", "PASS", "FAIL", "SKIP"),
                summary = c("PASS", "PASS", "PASS", "FAIL"))
  for (case in names(cases)) {
    rows <- fixture_rows()
    if (case == "invalid") rows$fixture_id[2] <- 1L
    if (case == "summary") rows$score[3] <- 5L
    check <- if (case == "connection") function(...) stop("login failed") else passing_check
    env <- load_verify(check, function(...) {
      if (case == "extract") stop("取得できません")
      rows
    })
    env$odbc_server_version <- function() list()
    cfg <- env$repro_config_load("configs/verify.yaml")
    if (case == "validation") {
      writeLines("{", "broken.json")
      cfg$extract$validation <- "broken.json"
    }
    state <- env$repro_run(cfg)
    result <- env$odbc_verify(state, cfg)
    env$repro_fail(result$state, result$reason)
    record <- read_record(state)
    out <- file.path("outputs", "tables", state$run_id)
    written <- lab_test_read_csv(file.path(out, "verify-checks.csv"))
    expected <- cases[[case]]
    failed <- stages[expected == "FAIL"]
    detail <- switch(case, connection = "認証情報または利用者権限を確認",
                     extract = "接続先・ドライバー・データベース設定を確認",
                     validation = "検証条件または集計の入力を確認",
                     invalid = "fixture_id:unique", summary = "期待値と違う")
    details <- c("", "rows=3", "", "")
    details[expected == "FAIL"] <- detail
    details[expected == "SKIP"] <- paste(failed, "で停止")
    expect_identical(written$check, stages)
    expect_identical(written$status, expected)
    expect_identical(written$detail, details)
    expect_identical(unname(unlist(record$ledger[paste0("check_", stages)])), expected)
    reason <- paste0("確認に失敗しました（", failed, "）")
    if (case %in% c("connection", "extract", "validation")) reason <- paste0(reason, "。", detail)
    expect_identical(result$reason, reason)
    expect_identical(record$error, reason)
    index <- tail(lab_test_read_csv("outputs/tables/lab-results.csv"), 1L)
    expect_identical(c(index$result, index$failed), c("FAIL", failed))
    expect_identical(file.exists(file.path(out, "summary.csv")), case %in% c("invalid", "summary"))
  }
})

# --- 接続後の版取得が止まった場合、通しの確認と接続限定で従来の全体判定を保つ（README.md「テスト」）---
test_that("接続後に版取得関数から例外が出ても全体の判定を保つ", {
  local_verify_project()
  env <- load_verify(passing_check, function(...) stop("呼ばれないはず"))
  env$odbc_server_version <- function() stop("版を取得できません")
  cfg <- env$repro_config_load("configs/verify.yaml")
  for (scope in c("full", "connection")) {
    Sys.setenv(LAB_VERIFY_SCOPE = scope)
    result <- env$odbc_verify(list(run_id = scope), cfg)
    written <- lab_test_read_csv(file.path("outputs", "tables", scope, "verify-checks.csv"))
    full <- scope == "full"
    expect_identical(written$status, c(if (full) "FAIL" else "PASS", rep("SKIP", 3L)))
    detail <- if (full) "connection で停止" else env$ODBC_VERIFY_SKIPPED
    expect_identical(written$detail[-1], rep(detail, 3L))
    expect_identical(nzchar(result$reason), full)
    expect_identical(result$state$ledger$result, if (full) "FAIL" else "PASS")
  }
})

# --- ノートブックの7段は既存の接続先でも順に進み、例外または判定違反の後は実行しない（README.md「テスト」）---
test_that("ノートブックが接続・取得・検証・集計で止まった位置を記録する", {
  local_verify_project()
  withr::local_envvar(LAB_VERIFY_SCOPE = "connection")
  env <- load_verify(passing_check, function(...) stop("呼ばれないはず"))
  stages <- c("connection", "types", "describe", "extract", "validation", "summary", "chunk")
  for (case in c("success", "connection", "extract", "validation", "invalid", "summary")) {
    failed <- if (case == "invalid") "validation" else case
    state <- env$repro_run(env$repro_config_load("configs/verify.yaml"))
    flow <- env$odbc_notebook_flow(state, stages)
    called <- character()
    for (stage in stages) {
      env$odbc_notebook_step(flow, stage, function() {
        called <<- c(called, stage)
        if (stage != failed) return(list(status = "PASS"))
        if (case %in% c("invalid", "summary")) return(list(status = "FAIL", detail = "違反"))
        stop("段の実行に失敗")
      })
    }
    end <- if (case == "success") length(stages) else match(failed, stages)
    expect_identical(called, stages[seq_len(end)])
    expected <- rep("PASS", length(stages))
    details <- rep("", length(stages))
    expected[!stages %in% called] <- "SKIP"
    if (case == "success") {
      reason <- ""
      failed <- ""
    } else {
      expected[end] <- "FAIL"
      details[end] <- switch(case, invalid = "違反", summary = "違反",
                             validation = "検証条件または集計の入力を確認",
                             "接続先・ドライバー・データベース設定を確認")
      details[expected == "SKIP"] <- paste(failed, "で停止")
      reason <- paste0("ノートブックの段が通りませんでした（", failed,
                       "）。notebook-checks.csv の補足を見てください。")
    }
    result <- env$odbc_notebook_result(state, "odbc-flow", flow)
    expect_identical(result$reason, reason)
    if (nzchar(reason)) env$repro_fail(result$state, reason) else env$repro_finish(result$state)
    record <- read_record(state)
    expect_identical(unname(unlist(record$ledger[paste0("check_", stages)])), expected)
    if (nzchar(reason)) expect_identical(record$error, reason)
    path <- file.path("outputs", "tables", state$run_id, "notebook-checks.csv")
    written <- lab_test_read_csv(path, colClasses = "character")
    expect_identical(written$check, stages)
    expect_identical(written$status, expected)
    expect_identical(written$detail, details)
    index <- tail(lab_test_read_csv("outputs/tables/lab-results.csv", colClasses = "character"), 1L)
    expect_identical(index$failed, failed)
    expect_identical(index$result, if (nzchar(reason)) "FAIL" else "PASS")
  }
})

# --- 接続限定の取得設定では null を許し、誤った型であれば接続の前に止める（README.md「テスト」）---
test_that("接続限定の extract は null を許し、偽値のスカラーは記録開始前に止める", {
  local_verify_project()
  withr::local_envvar(LAB_VERIFY_SCOPE = "connection")
  env <- load_verify(passing_check, function(...) stop("呼ばれないはず"))
  env$odbc_server_version <- function() list(sql_server_version = "", sql_server_edition = "")
  config <- "configs/verify.yaml"
  for (value in c("false", "0", "''")) {
    writeLines(c("seed: 42", paste("extract:", value)), config)
    expect_error(run_verify(env))
    expect_length(Sys.glob("outputs/repro/*/*_run.json"), 0L)
  }
  writeLines(c("seed: 42", "extract: null"), config)
  expect_output(state <- run_verify(env), "LAB VERIFY PASS")
  record <- read_record(state)
  expect_identical(record$status, "success")
  expect_identical(vapply(record$inputs, function(x) x$path, character(1)), config)
})
