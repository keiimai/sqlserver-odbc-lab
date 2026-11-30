# --- 通しの確認とノートブックで使う、段ごとの取り出しと判定（対：src/odbc_stages.py、../README.md「確認」）---

# --- SELECT 1 で接続を確かめ、SQL Server の版と種類を読む（README.md「確認」）---
odbc_stage_connection <- function(on_connected = NULL) {
  invisible(utils::capture.output(odbc_check(write = FALSE)))
  status <- "PASS"
  if (!is.null(on_connected)) on_connected(status)
  list(status = status, detail = "", value = odbc_server_version())
}

# --- 型の見本を取り出し、通らなかった項目の名前をまとめる（README.md「確認」）---
odbc_stage_types <- function() {
  table <- odbc_type_checks(odbc_query(ODBC_TYPES_SQL))
  failed <- table$check[table$status != "PASS"]
  list(status = if (length(failed)) "FAIL" else "PASS", detail = paste(failed, collapse = ","),
       value = table)
}

# --- 結果の列の型を調べ、列数を補足にする（README.md「確認」）---
odbc_stage_describe <- function(sql, params, metadata_sql, metadata_params) {
  schema <- odbc_describe(sql, params = params, metadata_sql = metadata_sql,
                          metadata_params = metadata_params)
  list(status = "PASS", detail = paste0("columns=", nrow(schema)), value = schema)
}

# --- 条件付きの SQL で全行を取り出し、行数を補足にする（README.md「確認」）---
odbc_stage_extract <- function(sql, params, batch_size) {
  data <- odbc_query(sql, params = params, batch_size = batch_size)
  list(status = "PASS", detail = paste0("rows=", nrow(data)), value = data)
}

# --- 取り出した表を検証し、通らなかった検査の名前をまとめる（README.md「確認」）---
odbc_stage_validation <- function(data, path) {
  validation <- odbc_validate(data, jsonlite::read_json(path), write = FALSE)
  list(status = if (isTRUE(validation$ok)) "PASS" else "FAIL",
       detail = odbc_validation_failed(validation),
       value = list(validation = validation, table = odbc_validation_table(validation)))
}

# --- 集計して期待値と比べる（集計できた時点で呼ぶ側に表を渡せる）（README.md「確認」）---
odbc_stage_summary <- function(data, on_totals = NULL) {
  required <- c("category", "score")
  columns <- names(data)
  if (all(required %in% columns) && anyDuplicated(columns[columns %in% required])) {
    stop("取得結果の列名が不正です。", call. = FALSE)
  }
  totals <- fixture_summary(data)
  if (!is.null(on_totals)) on_totals(totals)
  same <- identical(totals, fixture_expected())
  list(status = if (same) "PASS" else "FAIL", detail = if (same) "" else "期待値と違う",
       value = totals)
}

# --- 分割集計の行数を比較する（64 ビット整数の上限を超える double は比較しない）（../README.md「確認」）---
odbc_stage_chunk <- function(sql, params, batch_size, n_rows) {
  running <- fixture_chunk_start()
  odbc_each_chunk(sql, function(columns, rows) {
    running <<- fixture_chunk_add(running, columns, rows)
  }, params = params, batch_size = batch_size)
  table <- fixture_chunk_table(running)
  same <- odbc_count_ok(n_rows) && (inherits(n_rows, "integer64") || n_rows < 2^63) &&
    isTRUE(table$n_rows == n_rows)
  list(status = if (same) "PASS" else "FAIL",
       detail = if (same) paste0("rows=", table$n_rows) else "行数がまとめて読んだときと違う",
       value = list(running = running, table = table))
}
