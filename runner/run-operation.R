# --- 操作の実行 ID を発行して、終了までの記録を残す（README.md「結果の確認」）---

run_tools <- new.env()
sys.source("/lab/sqlserver_odbc_lab_r/R/repro.R", envir = run_tools)
sys.source("/lab/sqlserver_odbc_lab_r/tools/lab-common.R", envir = run_tools)

# --- 操作の記録を置くフォルダを、実行 ID で確保する（README.md「結果の確認」）---
reserve_operation <- function(scope, action, project) {
  previous <- setwd(project)
  on.exit(setwd(previous))
  name <- paste(scope, action, sep = "-")
  for (attempt in seq_len(20L)) {
    run_id <- if (scope == "python") {
      system2("python3", c("tools/lab.py", "--new-run-id", name), stdout = TRUE)
    } else {
      run_tools$repro_new_run_id(name)
    }
    pattern <- "^[0-9]{8}_[0-9]{6}_[a-z0-9-]+_[0-9]{4}$"
    if (length(run_id) != 1L || !grepl(pattern, run_id)) {
      stop("実行 ID を発行できませんでした。", call. = FALSE)
    }
    path <- file.path(project, "outputs", "repro", run_id)
    if (dir.create(path, recursive = TRUE, showWarnings = FALSE)) return(run_id)
  }
  stop("実行 ID の記録先を確保できませんでした。", call. = FALSE)
}

# --- 操作の状態を途中で読めるように書き替える（README.md「結果の確認」）---
write_operation <- function(directory, record) {
  dir.create("/lab/_tmp", showWarnings = FALSE)
  pending <- tempfile("operation-", tmpdir = "/lab/_tmp")
  on.exit(unlink(pending))
  jsonlite::write_json(record, pending, auto_unbox = TRUE, pretty = TRUE,
                       null = "null", na = "null")
  if (!file.rename(pending, file.path(directory, "operation.json"))) {
    stop("操作の実行記録を書けませんでした。", call. = FALSE)
  }
}

# --- 子の処理が書いた判定の段や描画の実行 ID を読む（README.md「結果の確認」）---
read_operation_line <- function(directory, name, default = NULL) {
  file <- file.path(directory, name)
  if (!file.exists(file)) return(default)
  value <- readLines(file, n = 1L, warn = FALSE)
  if (length(value)) value[[1L]] else default
}

# --- 操作の成否と結果の場所を記録する（README.md「結果の確認」）---
finish_operation <- function(project, relative, record, code) {
  directory <- file.path(project, relative)
  record$status <- if (code == 0L) "success" else "failed"
  record$exit_code <- code
  record$finished_at <- format(Sys.time(), "%Y-%m-%dT%H:%M:%S%z")
  record$stage <- read_operation_line(directory, "stage.txt", "start")
  record$register <- read_operation_line(directory, "register-status.txt")
  if (code != 0L) {
    register_failed <- identical(record$register, "FAIL")
    record$failed_stage <- if (register_failed) "register" else record$stage
  }
  notebook_id <- read_operation_line(directory, "notebook-run-id.txt")
  record$notebook_run_id <- notebook_id
  run_id <- record$run_id
  artifact_id <- if (is.null(notebook_id)) run_id else notebook_id
  artifacts <- file.path("outputs", "repro", artifact_id)
  native_files <- c(paste0(artifact_id, "_run.json"), "partial")
  operation_files <- c("register.log", "inputs.sha256", "image.json",
                       "driver.json", "quarto.json", "driver-build.log",
                       "quarto-build.log")
  paths <- unique(c(file.path("outputs", "tables", c(run_id, artifact_id)),
                    file.path("outputs", "reports", artifact_id),
                    file.path(artifacts, native_files),
                    file.path(relative, operation_files)))
  record$paths <- as.list(paths[file.exists(file.path(project, paths))])
  write_operation(directory, record)
  previous <- setwd(project)
  on.exit(setwd(previous))
  result <- if (code == 0L) "PASS" else "FAIL"
  stage <- if (code == 0L) record$stage else record$failed_stage
  run_tools$lab_append_result(paste0("operation:", record$operation), result,
                              stage, file.path(relative, "operation.json"),
                              run_id)
}

# --- Quarto が作った .gitignore を片付ける（README.md「ノートブック」）---
remove_notebook_gitignore <- function(path) {
  if (!file.exists(path) || dir.exists(path) ||
      isTRUE(nzchar(Sys.readlink(path), keepNA = TRUE))) return(invisible(NULL))
  generated <- charToRaw("/.quarto/\n**/*.quarto_ipynb\n")
  contents <- tryCatch(suppressWarnings(readBin(path, "raw", n = length(generated) + 1L)),
                       error = function(e) raw())
  if (identical(contents, generated)) unlink(path)
}

# --- 同じ実行 ID を子へ渡し、終了値をそのまま返す（README.md「結果の確認」）---
run_operation <- function(scope, action, command) {
  project <- paste0("/lab/sqlserver_odbc_lab_", scope)
  run_id <- reserve_operation(scope, action, project)
  relative <- file.path("outputs", "repro", run_id)
  directory <- file.path(project, relative)
  Sys.setenv(LAB_RUN_ID = run_id, LAB_OPERATION_DIR = directory,
             LAB_OPERATION_TABLES = file.path(project, "outputs", "tables", run_id),
             REPRO_RUN_ID = run_id)
  record <- list(run_id = run_id, operation = action, scope = scope,
                 started_at = format(Sys.time(), "%Y-%m-%dT%H:%M:%S%z"),
                 status = "running")
  write_operation(directory, record)
  display_path <- file.path(basename(project), relative)
  message("[lab] 実行 ID: ", run_id, "（記録: ", display_path, "/operation.json）")
  code <- 1L
  on.exit(finish_operation(project, relative, record, code))
  gitignore <- file.path(project, "notebooks", ".gitignore")
  if (action == "notebook" && !file.exists(gitignore) &&
      !isTRUE(nzchar(Sys.readlink(gitignore), keepNA = TRUE))) {
    on.exit(remove_notebook_gitignore(gitignore), add = TRUE, after = FALSE)
  }
  result <- suppressWarnings(system2(command[[1L]], shQuote(command[-1L])))
  code <- as.integer(result)
  code
}

args <- commandArgs(trailingOnly = TRUE)
stopifnot(length(args) >= 3L, args[[1L]] %in% c("r", "python"),
          grepl("^[a-z][a-z0-9-]*$", args[[2L]]))
quit(status = run_operation(args[[1L]], args[[2L]], args[-c(1L, 2L)]))
