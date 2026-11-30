# --- SQL Server からの取得・検証・集計を通して確かめる（対：src/odbc_verify.py、../README.md「確認」）---

#: 差し込んだドライバー一式の説明（../README.md「差し込むもの」。無ければ空。LAB_DRIVER_INFO で変えられる）。
ODBC_DRIVER_INFO <- "/opt/lab-odbc/driver.json"

# --- イメージの中の版の記録の場所（docker_container_audit が R.home() に残す。環境変数で変えられる）（README.md「確認」）---
odbc_image_versions_file <- function() {
  Sys.getenv("LAB_IMAGE_VERSIONS_FILE", file.path(R.home(), "r-install-report.tsv"))
}

# --- 通常ファイルへのパスか（実行コンテナの test はディレクトリや FIFO を除く）（README.md「確認」）---
.odbc_is_regular_file <- function(path) {
  system2("test", c("-f", shQuote(path))) == 0L
}

# --- イメージ内の任意の版記録の SHA-256 を返す（無ければ空）（../README.md「確認」）---
odbc_file_sha256 <- function(path) {
  if (.odbc_is_regular_file(path)) digest::digest(path, algo = "sha256", file = TRUE) else ""
}

# --- 確認の記録に残す、イメージの素性（ID・プラットフォーム・tar とその SHA-256・中の版の記録の SHA-256）（README.md「確認」）---
odbc_image_ledger <- function() {
  versions <- odbc_image_versions_file()
  sha256 <- odbc_file_sha256(versions)
  list(image_id = Sys.getenv("LAB_IMAGE_ID"), image_platform = Sys.getenv("LAB_PLATFORM"),
       image_tar = Sys.getenv("LAB_IMAGE_TAR"),
       image_tar_sha256 = Sys.getenv("LAB_IMAGE_TAR_SHA256"),
       image_record = Sys.getenv("LAB_IMAGE_RECORD"),
       image_versions_file = if (nzchar(sha256)) versions else "",
       image_versions_sha256 = sha256)
}

# --- 検査環境を記録する（接続設定が不正なら認証方式は unknown。資格情報は含めない）（../README.md「結果の確認」）---
odbc_site_ledger <- function() {
  info_path <- Sys.getenv("LAB_DRIVER_INFO", ODBC_DRIVER_INFO)
  info <- if (.odbc_is_regular_file(info_path)) jsonlite::read_json(info_path) else list()
  version <- info[["version"]]
  extra <- tryCatch(odbc_extra(), error = function(e) NULL)
  auth <- if (is.null(extra)) "unknown" else if (odbc_trusted(extra)) "trusted" else "password"
  list(driver_source = Sys.getenv("LAB_DRIVER_SOURCE"), driver_name = odbc_settings()$driver,
       driver_version = if (is.null(version)) "" else version,
       driver_info_sha256 = odbc_file_sha256(info_path),
       sql_server = Sys.getenv("LAB_SQL_KIND"),
       auth = auth,
       kerberos = if (nzchar(Sys.getenv("KRB5CCNAME"))) "yes" else "no",
       extra_keys = paste(names(extra), collapse = ","))
}

#: 既にある SQL Server で、取得・検証・集計を確かめないときの補足（自作データが無いため）。
ODBC_VERIFY_SKIPPED <- "既にある SQL Server では確かめない（自作データが無い）"

#: 検証・集計の段で止まったときの補足（接続の誤りと分ける。元のメッセージは出さない）。
ODBC_VERIFY_INPUT_ERROR <- "検証条件または集計の入力を確認"

# --- 段で止まったときの補足（検証・集計の段は入力の誤り、ほかは接続の誤りに分類。元のメッセージは出さない）（README.md「確認」）---
odbc_stage_error <- function(stage, message) {
  if (stage %in% c("validation", "summary")) {
    return(ODBC_VERIFY_INPUT_ERROR)
  }
  odbc_classify_error(message)
}

# --- 止まった段より後に予定していた段に、未実行の判定と理由を書く（README.md「確認」）---
odbc_skip_after <- function(checks, details, stage) {
  stages <- names(checks)
  position <- match(stage, stages)
  if (anyNA(position)) stop("段の名前が違います: ", stage, call. = FALSE)
  later <- stages[seq_along(stages) > position]
  checks[later] <- "SKIP"
  details[later] <- paste(stage, "で停止")
  list(checks = checks, details = details)
}

# --- ノートブックの段の判定・補足・書いた表・台帳の値を入れる入れ物（段はすべて FAIL、補足は空から始める）（README.md「確認」）---
odbc_notebook_flow <- function(state, stages) {
  operation_id <- Sys.getenv("LAB_RUN_ID")
  if (nzchar(operation_id)) {
    directory <- file.path("outputs", "repro", operation_id)
    writeLines(state$run_id, file.path(directory, "notebook-run-id.txt"))
  }
  flow <- new.env(parent = emptyenv())
  flow$run_id <- state$run_id
  flow$checks <- stats::setNames(rep("FAIL", length(stages)), stages)
  flow$details <- stats::setNames(rep("", length(stages)), stages)
  flow$artifacts <- character()
  flow$ledger <- list()
  flow$stopped <- FALSE
  flow
}

# --- ノートブックの段を実行し、判定と補足を記録する（失敗時は分類した理由を記録）（../README.md「ノートブック」）---
odbc_notebook_step <- function(flow, stage, run) {
  if (!stage %in% names(flow$checks)) stop("段の名前が違います: ", stage, call. = FALSE)
  if (flow$stopped) return(invisible(NULL))
  result <- tryCatch(run(), error = function(e) e)
  if (inherits(result, "error")) {
    result <- list(status = "FAIL", detail = odbc_stage_error(stage, conditionMessage(result)))
  }
  flow$checks[[stage]] <- result$status
  detail <- result$detail
  scalar_na <- is.atomic(detail) && is.vector(detail) && length(detail) == 1L &&
    is.na(detail) && !is.nan(detail)
  flow$details[[stage]] <- if (is.null(detail) || scalar_na) "" else detail
  if (!identical(result$status, "PASS")) {
    flow$stopped <- TRUE
    updated <- odbc_skip_after(flow$checks, flow$details, stage)
    flow$checks <- updated$checks
    flow$details <- updated$details
  }
  invisible(result$value)
}

# --- 表を outputs/tables/<run_id>/<file> に書き、記録の成果物に載せる印を付ける（README.md「確認」）---
odbc_notebook_table <- function(flow, file, table) {
  path <- odbc_write_table(flow$run_id, file, table)
  flow$artifacts <- c(flow$artifacts, path)
  invisible(path)
}

# --- ノートブックの判定を保存し、失敗時は理由を返す（記録はノートブックで閉じる）（../README.md「結果の確認」）---
odbc_notebook_result <- function(state, name, flow) {
  path <- odbc_write_stages(flow$run_id, "notebook", flow$checks, flow$details)
  failed <- names(flow$checks)[flow$checks == "FAIL"]
  artifacts <- c(flow$artifacts, path)
  lab_render <- nzchar(Sys.getenv("LAB_RUN_ID")) &&
    identical(Sys.getenv("REPRO_RUN_ID"), flow$run_id)
  if (length(failed) && lab_render) {
    partial <- file.path("outputs", "repro", flow$run_id, "partial", "tables", flow$run_id)
    dir.create(dirname(partial), recursive = TRUE, showWarnings = FALSE)
    if (!file.rename(dirname(path), partial)) {
      stop("途中の成果物を記録先に移せませんでした。", call. = FALSE)
    }
    artifacts <- file.path(partial, basename(artifacts))
    path <- file.path(partial, basename(path))
  }
  state$artifacts <- c(state$artifacts, artifacts)
  ledger <- c(state$ledger, flow$ledger,
              as.list(stats::setNames(flow$checks, paste0("check_", names(flow$checks)))),
              list(result = if (length(failed)) "FAIL" else "PASS"))
  state$ledger <- list()
  for (i in seq_along(ledger)) state$ledger[names(ledger)[i]] <- ledger[i]
  odbc_append_result(paste0("notebook:", name), unname(flow$checks), names(flow$checks), path,
                     state$run_id)
  reason <- if (length(failed)) {
    paste0("ノートブックの段が通りませんでした（", paste(failed, collapse = ","),
           "）。notebook-checks.csv の補足を見てください。")
  } else {
    ""
  }
  list(state = state, reason = reason)
}

# --- 確認の結果を outputs/tables/<run_id>/ の CSV に書き、書いたファイルを返す（記録の成果物に載せる）（README.md「確認」）---
odbc_verify_outputs <- function(run_id, checks, details, validation = NULL, totals = NULL) {
  paths <- odbc_write_stages(run_id, "verify", checks, details)
  dir <- dirname(paths)
  if (!is.null(validation)) {
    paths <- c(paths, odbc_write_table(run_id, "validation-checks.csv",
                                       odbc_validation_table(validation)))
  }
  if (!is.null(totals)) paths <- c(paths, odbc_write_table(run_id, "summary.csv", totals))
  preflight <- Sys.getenv("LAB_PREFLIGHT_FILE")
  if (nzchar(preflight) && .odbc_is_regular_file(preflight)) {
    destination <- file.path(dir, "preflight.csv")
    same_file <- identical(normalizePath(preflight), normalizePath(destination, mustWork = FALSE))
    if (dir.exists(destination) ||
        (!same_file && !file.copy(preflight, destination, overwrite = TRUE))) {
      stop("事前検査の記録をコピーできませんでした。", call. = FALSE)
    }
    paths <- c(paths, destination)
  }
  paths
}

# --- 接続から集計までを確かめ、判定を保存する（記録は tools/verify.R で始めて閉じる）（../README.md「確認」）---
odbc_verify <- function(state, cfg, config_yaml = NULL) {
  full <- !identical(Sys.getenv("LAB_VERIFY_SCOPE", "full"), "connection")
  checks <- c(connection = "FAIL", extract = "FAIL", validation = "FAIL", summary = "FAIL")
  details <- stats::setNames(rep("", length(checks)), names(checks))
  if (!full) {
    checks[c("extract", "validation", "summary")] <- "SKIP"
    details[c("extract", "validation", "summary")] <- ODBC_VERIFY_SKIPPED
  }
  n_rows <- NA_integer_
  validation <- NULL
  totals <- NULL
  server <- list(sql_server_version = "", sql_server_edition = "")
  stage <- "connection"
  error <- tryCatch({
    result <- odbc_stage_connection(function(status) checks[["connection"]] <<- status)
    server <- result$value
    if (full) {
      stage <- "extract"
      extract <- cfg[["extract"]]
      sql <- paste(readLines(extract[["query"]], warn = FALSE, encoding = "UTF-8"), collapse = "\n")
      params <- extract[["params"]]
      shape <- params
      if (!is.null(config_yaml)) {
        if (isTRUE(state$enabled)) {
          stopifnot(identical(digest::digest(config_yaml, "sha256", serialize = FALSE),
                              state$inputs[[1L]]$sha256))
        }
        config <- yaml::yaml.load(rawToChar(config_yaml), handlers = list(seq = as.list))
        shape <- config[["extract"]][["params"]]
      }
      if (!is.null(names(shape)) ||
          (!is.null(config_yaml) && !is.null(shape) && !is.list(shape))) {
        stop("params はリストにしてください。", call. = FALSE)
      }
      result <- odbc_stage_extract(sql, as.list(params), extract[["batch_size"]])
      checks[[stage]] <- result$status
      details[[stage]] <- result$detail
      data <- result$value
      n_rows <- nrow(data)
      stage <- "validation"
      result <- odbc_stage_validation(data, extract[["validation"]])
      checks[[stage]] <- result$status
      details[[stage]] <- result$detail
      validation <- result$value$validation
      stage <- "summary"
      result <- odbc_stage_summary(data, function(value) totals <<- value)
      checks[[stage]] <- result$status
      details[[stage]] <- result$detail
    }
    NULL
  }, error = function(e) odbc_stage_error(stage, conditionMessage(e)))
  if (!is.null(error)) {
    details[[stage]] <- error
    if (full) {
      checks[[stage]] <- "FAIL"
      updated <- odbc_skip_after(checks, details, stage)
      checks <- updated$checks
      details <- updated$details
    }
  }
  failed <- names(checks)[checks == "FAIL"]
  outputs <- odbc_verify_outputs(state$run_id, checks, details, validation, totals)
  state$artifacts <- c(state$artifacts, outputs)
  odbc_append_result("verify", unname(checks), names(checks), outputs[1L], state$run_id)
  state$ledger <- c(odbc_image_ledger(), odbc_site_ledger(), server,
                    as.list(stats::setNames(checks, paste0("check_", names(checks)))),
                    list(n_rows = n_rows, database = odbc_settings()$database,
                         result = if (length(failed)) "FAIL" else "PASS"))
  reason <- if (length(failed)) {
    paste0("確認に失敗しました（", paste(failed, collapse = ","), "）",
           if (!is.null(error)) paste0("。", error))
  } else {
    ""
  }
  list(state = state, reason = reason)
}
