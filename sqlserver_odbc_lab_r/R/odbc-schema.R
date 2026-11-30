# --- SQL Server と ODBC が返す列と型を確かめる（対：src/odbc_schema.py、../README.md「確認」）---

#: sp_describe_first_result_set の結果に要る列。
ODBC_METADATA_COLUMNS <- c("name", "system_type_name", "is_nullable", "is_hidden")

# --- ODBC と SQL Server が返す型を列順に並べる（結果を返さない SQL は止める）（../README.md「確認」）---
odbc_describe <- function(sql, params = NULL, database = NULL, metadata_sql = NULL,
                          metadata_params = NULL) {
  if (!is.null(params) && !is.list(params)) stop("params はリストにしてください。", call. = FALSE)
  if (is.null(metadata_sql) && !length(params)) metadata_sql <- sql
  # --- 取得結果の列を調べ、型の説明へ進む前に結果と接続を閉じる（../README.md「確認」）---
  read_columns <- function() {
    con <- odbc_connect(database)
    on.exit(DBI::dbDisconnect(con), add = TRUE)
    result <- DBI::dbSendQuery(con, sql)
    on.exit(DBI::dbClearResult(result), add = TRUE, after = FALSE)
    if (length(params)) DBI::dbBind(result, params)
    info <- DBI::dbColumnInfo(result)
    if (!length(info$name)) stop("SQL は結果セットを返しません。", call. = FALSE)
    prototype <- DBI::dbFetch(result, n = 0L)
    data.frame(
      ordinal = seq_along(info$name), name = info$name,
      sql_type = rep(NA_character_, length(info$name)),
      language_type = vapply(prototype, function(x) paste(class(x), collapse = "/"), character(1)),
      nullable = rep(NA, length(info$name)), stringsAsFactors = FALSE
    )
  }
  output <- read_columns()
  if (!is.null(metadata_sql)) {
    declare <- "SET NOCOUNT ON; DECLARE @stmt nvarchar(max) = CONVERT(nvarchar(max), ?)"
    describe <- "EXEC sys.sp_describe_first_result_set @tsql = @stmt"
    q <- if (is.null(metadata_params)) {
      paste0(declare, "; ", describe)
    } else {
      paste0(declare, ", @decl nvarchar(max) = CONVERT(nvarchar(max), ?); ", describe,
             ", @params = @decl")
    }
    values <- c(list(metadata_sql), if (!is.null(metadata_params)) list(metadata_params))
    meta <- odbc_query(q, database = database, params = values)
    if (!all(ODBC_METADATA_COLUMNS %in% names(meta))) {
      stop("SQL Server の型情報を取得できません。", call. = FALSE)
    }
    meta <- meta[!as.logical(meta$is_hidden), , drop = FALSE]
    if (nrow(meta) != nrow(output) || !identical(as.character(meta$name), output$name)) {
      stop("SQL Server の型情報と取得結果の列が一致しません。", call. = FALSE)
    }
    output$sql_type <- as.character(meta$system_type_name)
    output$nullable <- as.logical(meta$is_nullable)
  }
  output
}
