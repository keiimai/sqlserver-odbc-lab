# --- ラボの各操作に共通する確認・Docker の操作・結果の記録（対：tools/lab_common.py、README.md「使い方」）---

#: SQL Server と解析環境をつなぐネットワークの名前。
LAB_NETWORK <- "sqlserver-odbc-lab"

#: この言語の名前（../images/ の tar から、この言語のイメージを選ぶ）。
LAB_LANGUAGE <- "r"

# --- プロジェクトの根で実行しているか確かめる（README.md「使い方」）---
lab_root_check <- function() {
  if (!file.exists("compose.yaml") || !file.exists("tools/lab.R")) {
    stop("このプロジェクトの根を作業フォルダにしてください。", call. = FALSE)
  }
  lab_runner_check()
}

# --- 検査・実行のコンテナで実行しているか確かめる（README.md「使い方」）---
lab_runner_check <- function() {
  if (!identical(Sys.getenv("LAB_RUNNER"), "1")) {
    stop("検査・実行のコンテナの中で走らせてください（ラボの根で ./lab r <操作>）。", call. = FALSE)
  }
  invisible(TRUE)
}

# --- 対象の設定で Docker Compose を呼ぶ（README.md「使い方」）---
lab_compose <- function(args, db = FALSE, extra_file = NULL, capture = FALSE) {
  lab_root_check()
  files <- c("-f", "compose.yaml",
             if (nzchar(Sys.getenv("LAB_KRB5_CONF_MOUNT"))) c("-f", "compose.kerberos.yaml"),
             if (nzchar(Sys.getenv("LAB_QUARTO_MOUNT"))) c("-f", "compose.quarto.yaml"))
  if (db) {
    storage <- Sys.getenv("LAB_SQL_STORAGE", "ephemeral")
    if (!storage %in% c("ephemeral", "persistent")) {
      stop("LAB_SQL_STORAGE は ephemeral または persistent にしてください。", call. = FALSE)
    }
    dir <- Sys.getenv("LAB_SQLSERVER_DIR", file.path("..", "sqlserver"))
    files <- c("-f", file.path(dir, "compose.yaml"),
               if (storage == "persistent") c("-f", file.path(dir, "compose.persistent.yaml")))
  }
  if (!is.null(extra_file)) files <- c(files, "-f", extra_file)
  command <- shQuote(c("compose", files, args))
  if (capture) {
    output <- suppressWarnings(system2("docker", command, stdout = TRUE, stderr = FALSE))
    status <- attr(output, "status")
    if (is.null(status)) return(output)
  } else {
    status <- system2("docker", command)
  }
  if (!identical(as.integer(status), 0L)) {
    stop("docker compose が失敗しました（exit ", status, "）。", call. = FALSE)
  }
  invisible(TRUE)
}

# --- SQL Server とドライバーの使用条件への同意を確かめる（README.md「確認」）---
lab_eula_check <- function() {
  if (!identical(Sys.getenv("LAB_ACCEPT_EULA"), "Y")) {
    stop("SQL Server と Microsoft ODBC Driver の使用条件に同意してから、",
         "LAB_ACCEPT_EULA=Y を設定してください。", call. = FALSE)
  }
  invisible(TRUE)
}

# --- 既にある SQL Server を使うか確かめる（README.md「確認」）---
lab_existing_server <- function() nzchar(Sys.getenv("LAB_SQL_SERVER"))

# --- 接続文字列に足す設定を読み、重複するキーを確かめる（../README.md「使い方」）---
lab_extra <- function() {
  whitespace <- "[\\p{Z}\\x09-\\x0d\\x1c-\\x1f\\x{85}]"
  parts <- trimws(strsplit(Sys.getenv("LAB_ODBC_EXTRA"), ";", fixed = TRUE)[[1L]],
                  whitespace = whitespace)
  parts <- parts[nzchar(parts)]
  if (!length(parts)) return(list())
  if (!all(grepl("^[^=]+=", parts))) {
    stop("LAB_ODBC_EXTRA は「キー=値;キー=値」の形にしてください。", call. = FALSE)
  }
  keys <- trimws(sub("=.*$", "", parts), whitespace = whitespace)
  duplicate <- anyDuplicated(tolower(keys))
  if (duplicate > 0L) {
    stop("LAB_ODBC_EXTRA に同じキーが 2 回あります（", keys[[duplicate]], "）。", call. = FALSE)
  }
  values <- trimws(sub("^[^=]+=", "", parts), whitespace = whitespace)
  stats::setNames(as.list(values), keys)
}

# --- パスワードを使わない認証か確かめる（../README.md「使い方」）---
lab_trusted <- function() {
  extra <- lab_extra()
  hit <- which(tolower(names(extra)) == "trusted_connection")
  length(hit) > 0L && identical(tolower(extra[[hit[1L]]]), "yes")
}

# --- ファイルの SHA-256 を求める（README.md「確認」）---
lab_sha256 <- function(path) {
  strsplit(system2("sha256sum", shQuote(path), stdout = TRUE), " ")[[1L]][1L]
}

# --- 事前検査の結果の行を作る（README.md「確認」）---
lab_row <- function(stage, item, status, detail = "") {
  data.frame(stage = stage, item = item, status = status, detail = detail,
             stringsAsFactors = FALSE)
}

# --- 実行環境の決まりから記録の時刻帯を読む（../README.md「確認」）---
lab_timezone <- function() {
  path <- file.path(Sys.getenv("LAB_CONTRACT_DIR", file.path("..", "contract")), "runtime.yaml")
  line <- if (file.exists(path)) grep("^timezone:", readLines(path, warn = FALSE), value = TRUE)
  if (length(line) != 1L) return("Asia/Tokyo")
  gsub("^timezone:[[:space:]]*\"?|\"?[[:space:]]*$", "", line)
}

# --- CSV 用の文字列を二重引用符で囲む（../README.md「結果の確認」）---
lab_csv_quote <- function(x) paste0("\"", gsub("\"", "\"\"", as.character(x), fixed = TRUE), "\"")

# --- 文字の表を共通の書式で CSV に書く（../README.md「結果の確認」）---
lab_write_csv <- function(rows, path) {
  lines <- c(paste(lab_csv_quote(names(rows)), collapse = ","),
             if (nrow(rows)) do.call(paste, c(lapply(rows, lab_csv_quote), sep = ",")))
  connection <- file(path, open = "wb")
  on.exit(close(connection), add = TRUE)
  writeBin(as.raw(c(0xef, 0xbb, 0xbf)), connection)
  writeBin(charToRaw(enc2utf8(paste0(paste(lines, collapse = "\n"), "\n"))), connection)
  invisible(path)
}

# --- 成否と結果ファイルを一覧に追記する（README.md「確認」）---
lab_append_result <- function(kind, statuses, items, file, run_id = Sys.getenv("LAB_RUN_ID")) {
  path <- Sys.getenv("LAB_RESULTS_FILE", file.path("outputs", "tables", "lab-results.csv"))
  dir.create(dirname(path), recursive = TRUE, showWarnings = FALSE)
  result <- if (any(statuses == "FAIL")) "FAIL" else if (any(statuses == "WARN")) "WARN" else "PASS"
  values <- c(format(Sys.time(), "%Y-%m-%d %H:%M:%S", tz = lab_timezone()), kind, result,
              paste(items[statuses != "PASS" & statuses != "SKIP"], collapse = "・"), run_id, file)
  new <- !file.exists(path)
  connection <- file(path, open = if (new) "wb" else "ab")
  on.exit(close(connection), add = TRUE)
  if (new) {
    writeBin(as.raw(c(0xef, 0xbb, 0xbf)), connection)
    header <- c("time", "kind", "result", "failed", "run_id", "file")
    writeBin(charToRaw(paste0(paste(lab_csv_quote(header), collapse = ","), "\n")), connection)
  }
  line <- paste0(paste(lab_csv_quote(values), collapse = ","), "\n")
  writeBin(charToRaw(enc2utf8(line)), connection)
  invisible(path)
}

# --- 操作の記録に、いま実行している段を残す（README.md「結果の確認」）---
lab_operation_stage <- function(stage) {
  directory <- Sys.getenv("LAB_OPERATION_DIR")
  if (nzchar(directory)) writeLines(stage, file.path(directory, "stage.txt"))
}

# --- 段を順に実行し、成否と停止した段を記録する（README.md「確認」）---
lab_run_stages <- function(kind, stages) {
  stage <- names(stages)[1L]
  failure <- tryCatch({
    for (stage in names(stages)) {
      lab_operation_stage(stage)
      stages[[stage]]()
    }
    NULL
  }, error = function(e) e)
  lab_append_result(kind, if (is.null(failure)) "PASS" else "FAIL", stage,
                    Sys.getenv("LAB_PREFLIGHT_FILE"))
  if (!is.null(failure)) stop(failure)
  invisible(TRUE)
}
