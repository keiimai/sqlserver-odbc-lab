# --- 取得結果を共通の条件で検証する（対：src/odbc_validation.py、../README.md「確認」）---

#: 検証条件で使える列の種類。
ODBC_KINDS <- c("integer", "number", "text", "boolean", "date", "datetime")

#: 範囲（min・max）を指定できる列の種類。
ODBC_RANGE_KINDS <- c("integer", "number", "date", "datetime")

# --- 1 つの値が 0 以上の整数か（件数の条件）（../README.md「確認」）---
odbc_count_ok <- function(x) {
  length(x) == 1L && is.numeric(x) && !is.na(x) && is.finite(x) && x >= 0 && x == trunc(x)
}

# --- 検証条件の名前を完全一致で読み、取得結果の列と照合する（../README.md「確認」）---
odbc_check_spec <- function(data, spec) {
  defs <- if (is.list(spec)) spec[["columns"]]
  if (!is.data.frame(data) || !is.list(defs) || !length(defs) || !is.null(names(defs))) {
    stop("columns に列の定義が必要です。", call. = FALSE)
  }
  names_expected <- vapply(defs, function(x) {
    named <- is.list(x) && length(x[["name"]]) == 1L && is.character(x[["name"]]) &&
      nzchar(x[["name"]])
    if (!named || !is.character(x[["type"]]) || length(x[["type"]]) != 1L ||
        !x[["type"]] %in% ODBC_KINDS) {
      stop("列名または型の定義が不正です。", call. = FALSE)
    }
    for (key in c("required", "unique")) {
      flag <- x[[key]]
      if (!is.null(flag) && (!is.logical(flag) || length(flag) != 1L || is.na(flag))) {
        stop("required と unique は真偽値にしてください。", call. = FALSE)
      }
    }
    if ((!is.null(x[["min"]]) || !is.null(x[["max"]])) && !x[["type"]] %in% ODBC_RANGE_KINDS) {
      stop("範囲を指定できない型です。", call. = FALSE)
    }
    x[["name"]]
  }, character(1))
  if (anyDuplicated(names_expected)) stop("検証条件の列名が重複しています。", call. = FALSE)
  for (key in c("min_rows", "max_rows")) {
    if (!is.null(spec[[key]]) && !odbc_count_ok(spec[[key]])) {
      stop("件数の条件は 0 以上の整数にしてください。", call. = FALSE)
    }
  }
  rows <- spec[c("min_rows", "max_rows")]
  if (!is.null(rows[[1L]]) && !is.null(rows[[2L]]) && rows[[1L]] > rows[[2L]]) {
    stop("件数の範囲が不正です。", call. = FALSE)
  }
  if (anyDuplicated(names(data))) stop("取得結果の列名が不正です。", call. = FALSE)
  names_expected
}

# --- 列が種類に合うか（R の型で列ごとに見る。bigint の integer64 は整数としても数値としても扱う）（../README.md「確認」）---
odbc_type_ok <- function(value, kind) {
  switch(kind,
         integer = is.integer(value) || inherits(value, "integer64"),
         number = is.numeric(value) && !inherits(value, c("Date", "POSIXt")),
         text = is.character(value), boolean = is.logical(value),
         date = inherits(value, "Date"), datetime = inherits(value, "POSIXct"))
}

# --- 欠損を除いた値の重複の数（../README.md「確認」）---
odbc_count_duplicates <- function(values) sum(duplicated(values))

# --- 日付・日時の範囲を決められた書式で読み、存在しない日を除く（../README.md「確認」）---
odbc_time_limit <- function(limit, kind) {
  day_pattern <- "[0-9]{4}-[0-9]{2}-[0-9]{2}"
  time_pattern <- "[ T]([01][0-9]|2[0-3]):[0-5][0-9]:[0-5][0-9]([.][0-9]{1,6})?"
  pattern <- paste0("^", day_pattern, if (kind == "datetime") time_pattern, "\\z")
  if (!is.character(limit) || length(limit) != 1L || is.na(limit) ||
      !grepl(pattern, limit, perl = TRUE)) return(NA)
  day <- as.Date(substr(limit, 1L, 10L), format = "%Y-%m-%d")
  if (is.na(day) || startsWith(limit, "0000") ||
      format(day, "%m-%d") != substr(limit, 6L, 10L)) return(NA)
  if (kind == "date") return(day)
  as.POSIXct(chartr("T", " ", limit), format = "%Y-%m-%d %H:%M:%OS", tz = "UTC")
}

# --- 範囲外の値を数える（integer64 の範囲外にある境界は整数に変換する前に扱う）（../README.md「確認」）---
odbc_range_violations <- function(value, kind, bound, limit, type_ok, type_bad, present) {
  if (kind %in% c("date", "datetime")) limit <- odbc_time_limit(limit, kind)
  numeric_bad <- kind %in% c("integer", "number") && (!is.numeric(limit) || !is.finite(limit))
  if (length(limit) != 1L || is.na(limit) || numeric_bad) {
    stop("範囲の条件が不正です。", call. = FALSE)
  }
  if (!type_ok) return(sum(present))
  if (inherits(value, "integer64") && !inherits(limit, "integer64")) {
    if (limit >= 2^63) return(if (bound == "min") sum(present) else 0L)
    if (limit <= -(2^63)) return(if (bound == "max") sum(present) else 0L)
    limit <- bit64::as.integer64(if (bound == "min") ceiling(limit) else floor(limit))
  }
  outside <- if (bound == "min") value < limit else value > limit
  sum(type_bad | (present & outside), na.rm = TRUE)
}

# --- 列・型・欠損・重複・範囲・件数を検証し、値を含まない判定を返す（既定で CSV に書く。FALSE は記録をほかで残すとき）（../README.md「確認」）---
odbc_validate <- function(data, spec, write = TRUE) {
  names_expected <- odbc_check_spec(data, spec)
  found <- new.env(parent = emptyenv())
  found$checks <- list()
  # --- 検査の結果を 1 つ足す（違反が 0 なら PASS）（../README.md「確認」）---
  add <- function(check, column, count) {
    found$checks[[length(found$checks) + 1L]] <- list(check = check, column = column,
                                                      status = if (count == 0L) "PASS" else "FAIL",
                                                      violations = as.integer(count))
  }
  add("columns", "", as.integer(!identical(names(data), names_expected)))
  if (!is.null(spec[["min_rows"]])) add("min_rows", "", as.integer(nrow(data) < spec[["min_rows"]]))
  if (!is.null(spec[["max_rows"]])) add("max_rows", "", as.integer(nrow(data) > spec[["max_rows"]]))
  for (item in spec[["columns"]]) {
    name <- item[["name"]]
    kind <- item[["type"]]
    if (!name %in% names(data)) next
    value <- data[[name]]
    present <- !is.na(value)
    if (is.double(value) && !is.object(value)) {
      present <- present | is.nan(value)
    }
    type_ok <- odbc_type_ok(value, kind)
    type_bad <- if (kind == "number" && type_ok && !inherits(value, "integer64")) {
      present & !is.finite(value)
    } else {
      rep(!type_ok, length(value)) & present
    }
    add("type", name, sum(type_bad))
    if (isTRUE(item[["required"]])) add("required", name, sum(!present))
    if (isTRUE(item[["unique"]])) add("unique", name, odbc_count_duplicates(value[present]))
    for (bound in c("min", "max")) {
      if (is.null(item[[bound]])) next
      add(bound, name, odbc_range_violations(value, kind, bound, item[[bound]], type_ok,
                                             type_bad, present))
    }
  }
  checks <- found$checks
  ok <- all(vapply(checks, function(x) identical(x$status, "PASS"), logical(1)))
  result <- list(ok = ok, n_rows = nrow(data), checks = checks)
  if (write) odbc_write_validation(result)
  result
}

# --- 検証の結果を、検査ごとの表にする（CSV に書くため。値は含めない）（../README.md「確認」）---
odbc_validation_table <- function(validation) {
  checks <- validation$checks
  data.frame(
    check = vapply(checks, function(x) x$check, character(1)),
    column = vapply(checks, function(x) x$column, character(1)),
    status = vapply(checks, function(x) x$status, character(1)),
    violations = vapply(checks, function(x) as.integer(x$violations), integer(1)),
    stringsAsFactors = FALSE
  )
}

# --- 検証の結果を checks/<時刻>_validation.csv と結果の一覧に書く（項目は「列:検査」）（../README.md「確認」）---
odbc_write_validation <- function(validation) {
  table <- odbc_validation_table(validation)
  odbc_write_check("validation", table, paste(table$column, table$check, sep = ":"))
}

# --- 通らなかった検査の名前（「列:検査」をカンマでつなぐ。値は含めない）（../README.md「確認」）---
odbc_validation_failed <- function(validation) {
  failed <- Filter(function(x) identical(x$status, "FAIL"), validation$checks)
  paste(vapply(failed, function(x) paste(x$column, x$check, sep = ":"), character(1)),
        collapse = ",")
}
