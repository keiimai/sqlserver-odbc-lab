# --- 検査の判定と結果の一覧を CSV に記録する（対：src/odbc_output.py、../README.md「結果の確認」）---

# --- 検査の結果の行（検査・PASS/FAIL・補足）（../README.md「使い方」）---
odbc_check_row <- function(check, status, detail = "") {
  data.frame(check = check, status = status, detail = detail, stringsAsFactors = FALSE)
}

# --- 今の時刻を書式どおりに（TZ の時刻帯。無ければ Asia/Tokyo。系の時刻帯の設定に頼らない）（../contract/runtime.yaml）---
odbc_now <- function(format) {
  tz <- Sys.getenv("TZ")
  if (!nzchar(tz)) tz <- "Asia/Tokyo"
  if (!tz %in% OlsonNames()) tz <- ""
  suppressWarnings(format(Sys.time(), format, tz = tz))
}

# --- 検証の結果を 1 行、outputs/tables/lab-results.csv に足す（時刻・種類・判定・項目・run_id・ファイル）（README.md「確認」）---
odbc_append_result <- function(kind, statuses, items, file, run_id = "") {
  if (length(items) != length(statuses)) stop("items と statuses の長さが違います。", call. = FALSE)
  path <- Sys.getenv("LAB_RESULTS_FILE", file.path("outputs", "tables", "lab-results.csv"))
  dir.create(dirname(path), recursive = TRUE, showWarnings = FALSE)
  result <- if (any(statuses == "FAIL")) "FAIL" else if (any(statuses == "WARN")) "WARN" else "PASS"
  values <- c(odbc_now("%Y-%m-%d %H:%M:%S"), kind, result,
              paste(items[statuses != "PASS" & statuses != "SKIP"], collapse = "・"), run_id, file)
  new <- !file.exists(path)
  connection <- file(path, open = if (new) "wb" else "ab")
  on.exit(close(connection), add = TRUE)
  if (new) {
    writeBin(as.raw(c(0xef, 0xbb, 0xbf)), connection)
    header <- c("time", "kind", "result", "failed", "run_id", "file")
    writeBin(charToRaw(paste0(paste(contract_csv_quote(header), collapse = ","), "\n")),
             connection)
  }
  writeBin(charToRaw(enc2utf8(paste0(paste(contract_csv_quote(values), collapse = ","), "\n"))),
           connection)
  invisible(path)
}

# --- 出力パスから「.」と余分な区切りだけを除く（../README.md「結果の確認」）---
odbc_output_path <- function(dir, file) {
  if (!nzchar(dir)) return(file.path(dir, file))
  root <- if (startsWith(dir, "//") && !startsWith(dir, "///")) {
    "//"
  } else if (startsWith(dir, "/")) {
    "/"
  } else {
    ""
  }
  parts <- strsplit(dir, "/", fixed = TRUE)[[1L]]
  paste0(root, paste(c(parts[!parts %in% c("", ".")], file), collapse = "/"))
}

# --- 個別検査の結果を実行 ID のフォルダに書く（../README.md「結果の確認」）---
odbc_write_check <- function(name, table, items = table[["check"]]) {
  run_id <- Sys.getenv("LAB_RUN_ID")
  path <- if (nzchar(run_id)) {
    odbc_write_table(run_id, paste0(name, ".csv"), table)
  } else {
    dir <- Sys.getenv("LAB_CHECKS_DIR", file.path("outputs", "tables", "checks"))
    dir.create(dir, recursive = TRUE, showWarnings = FALSE)
    legacy <- odbc_output_path(dir, paste0(odbc_now("%Y%m%d_%H%M%S"), "_", name, ".csv"))
    contract_write_csv(table, legacy)
    legacy
  }
  if (!"status" %in% names(table)) stop("status 列がありません。", call. = FALSE)
  if (missing(items) && !"check" %in% names(table)) stop("check 列がありません。", call. = FALSE)
  odbc_append_result(name, table$status, items, path, run_id)
  message("[odbc] 結果: ", path)
  invisible(path)
}

# --- 表を outputs/tables/<run_id>/<file> に約束事の CSV で書き、そのパスを返す（README.md「確認」）---
odbc_write_table <- function(run_id, file, table) {
  dir <- file.path("outputs", "tables", run_id)
  dir.create(dir, recursive = TRUE, showWarnings = FALSE)
  path <- file.path(dir, file)
  contract_write_csv(table, path)
  path
}

# --- 段ごとの判定と補足を outputs/tables/<run_id>/<name>-checks.csv に書き、そのパスを返す（README.md「確認」）---
odbc_write_stages <- function(run_id, name, checks, details) {
  check_names <- names(checks)
  detail <- rep("", length(checks))
  present <- check_names %in% names(details)
  detail[present] <- unname(details[check_names[present]])
  rows <- odbc_check_row(check_names, unname(checks), detail)
  odbc_write_table(run_id, paste0(name, "-checks.csv"), rows)
}

# --- 文字を二重引用符で囲む（中の " は "" にする）（../README.md「結果の確認」）---
contract_csv_quote <- function(x) paste0("\"", gsub("\"", "\"\"", x, fixed = TRUE), "\"")

# --- 日時を、その値の時刻帯の壁時計で書く（秒の端数はマイクロ秒まで、末尾の 0 は落とす）（../README.md「結果の確認」）---
contract_csv_datetime <- function(x) {
  tz <- attr(x, "tzone")
  tz <- if (is.null(tz) || !nzchar(tz[1])) "" else tz[1]
  seconds <- as.numeric(x)
  whole <- floor(seconds)
  micro <- round((seconds - whole) * 1e6)
  carry <- !is.na(micro) & micro >= 1e6
  whole[carry] <- whole[carry] + 1
  micro[carry] <- 0
  base <- format(as.POSIXct(whole, origin = "1970-01-01", tz = "UTC"), "%Y-%m-%d %H:%M:%S",
                 tz = tz)
  fraction <- ifelse(!is.na(micro) & micro > 0,
                     sub("0+$", "", sprintf(".%06d", as.integer(micro))), "")
  paste0(base, fraction)
}

# --- 1 つの列を、決まりどおりの欄の文字にする（欠損は空の欄。書けない型と有限でない数は止める）（../README.md「結果の確認」）---
contract_csv_field <- function(x, name) {
  out <- if (is.character(x) || is.factor(x)) {
    contract_csv_quote(as.character(x))
  } else if (inherits(x, "integer64")) {
    as.character(x)
  } else if (inherits(x, "POSIXct")) {
    contract_csv_datetime(x)
  } else if (inherits(x, "Date")) {
    format(x, "%Y-%m-%d")
  } else if (is.logical(x)) {
    ifelse(x, "TRUE", "FALSE")
  } else if (is.integer(x) && is.null(attr(x, "class"))) {
    as.character(x)
  } else if (is.double(x) && is.null(attr(x, "class"))) {
    if (any(is.infinite(x) | is.nan(x))) stop(name, " 列に有限でない数があります。", call. = FALSE)
    sprintf("%.15g", x)
  } else {
    stop(name, " 列は CSV に書けない型です（", class(x)[1], "）。", call. = FALSE)
  }
  out[is.na(x)] <- ""
  out
}

# --- 表を、R と Python で同じバイトになる CSV に書く（../README.md「結果の確認」）---
contract_write_csv <- function(data, path) {
  keep_names <- is.list(data) && !is.object(data) && !is.null(names(data))
  data <- if (keep_names) as.data.frame(data, optional = TRUE) else as.data.frame(data)
  fields <- mapply(contract_csv_field, data, names(data), SIMPLIFY = FALSE, USE.NAMES = FALSE)
  lines <- paste(contract_csv_quote(names(data)), collapse = ",")
  if (nrow(data) > 0L) lines <- c(lines, do.call(paste, c(fields, sep = ",")))
  connection <- file(path, open = "wb")
  on.exit(close(connection), add = TRUE)
  writeBin(as.raw(c(0xef, 0xbb, 0xbf)), connection)
  writeBin(charToRaw(enc2utf8(paste0(paste(lines, collapse = "\n"), "\n"))), connection)
  invisible(path)
}
