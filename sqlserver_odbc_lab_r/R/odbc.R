# --- SQL Server に ODBC で接続し、データと SQL Server の版を取得する（対：src/odbc.py、../README.md「確認」）---

# --- 約束事（../contract）のファイルのパス（無ければプロジェクトの根の隣。LAB_CONTRACT_DIR で変えられる）（../README.md「確認」）---
contract_path <- function(...) {
  dir <- Sys.getenv("LAB_CONTRACT_DIR")
  if (!nzchar(dir)) {
    root <- normalizePath(getwd())
    while (!file.exists(file.path(root, "R", "odbc.R"))) {
      parent <- dirname(root)
      if (identical(parent, root)) {
        stop("プロジェクトの根が見つかりません（LAB_CONTRACT_DIR で約束事の場所を指定できます）",
             call. = FALSE)
      }
      root <- parent
    }
    dir <- file.path(dirname(root), "contract")
  }
  file.path(dir, ...)
}

# --- 接続の既定（../contract/connection.yaml）（../README.md「使い方」）---
contract_connection <- function() yaml::read_yaml(contract_path("connection.yaml"))

# --- 接続設定を環境変数と既定値から読む（証明書はラボの接続先だけ既定で信頼する）（../README.md「使い方」）---
odbc_settings <- function() {
  defaults <- contract_connection()
  server <- Sys.getenv("LAB_SQL_SERVER", paste0(
    "tcp:", defaults$host, ",", Sys.getenv("LAB_SQL_PORT", as.character(defaults$port))
  ))
  local_lab <- grepl(paste0("\\A(?:", defaults$local_server_pattern, ")\\z"), server, perl = TRUE)
  list(
    driver = Sys.getenv("LAB_ODBC_DRIVER", defaults$driver),
    server = server,
    database = Sys.getenv("LAB_SQL_DATABASE", defaults$database),
    uid = Sys.getenv("LAB_SQL_USER", defaults$user),
    trust_server_certificate = Sys.getenv("LAB_TRUST_SERVER_CERTIFICATE",
                                          if (local_lab) "yes" else "no")
  )
}

# --- LAB_ODBC_EXTRA から接続の追加設定を読み、項目の端の空白を除く（../README.md「既にある SQL Server を使う」）---
odbc_extra <- function(text = Sys.getenv("LAB_ODBC_EXTRA")) {
  whitespace <- "[\\p{Z}\\x09-\\x0d\\x1c-\\x1f\\x{85}]"
  parts <- trimws(strsplit(text, ";", fixed = TRUE)[[1L]], whitespace = whitespace)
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

# --- パスワードを使わない認証か（LAB_ODBC_EXTRA に Trusted_Connection=yes）（../README.md「使い方」）---
odbc_trusted <- function(extra = odbc_extra()) {
  keys <- tolower(names(extra))
  hit <- which(keys == "trusted_connection")
  length(hit) > 0L && identical(tolower(extra[[hit[1L]]]), "yes")
}

# --- 接続を開く（database を省くと設定のデータベース）（../README.md「使い方」）---
odbc_connect <- function(database = NULL) {
  extra <- odbc_extra()
  trusted <- odbc_trusted(extra)
  password <- Sys.getenv("LAB_SQL_PASSWORD")
  if (!trusted && !nzchar(password)) stop("LAB_SQL_PASSWORD を設定してください。", call. = FALSE)
  settings <- odbc_settings()
  args <- c(list(odbc::odbc(), driver = settings$driver, server = settings$server,
                 database = if (is.null(database)) settings$database else database),
            if (!trusted) list(uid = settings$uid, pwd = password),
            list(Encrypt = "yes", TrustServerCertificate = settings$trust_server_certificate,
                 timeout = 10),
            extra)
  do.call(DBI::dbConnect, args)
}

# --- 1 つの SELECT を流して data.frame で返す（接続は毎回閉じる）（../README.md「使い方」）---
odbc_each_chunk <- function(sql, handler, params = NULL, batch_size = 1000L, database = NULL) {
  if (!is.function(handler)) stop("handler は関数にしてください。", call. = FALSE)
  if (length(batch_size) != 1L || !is.numeric(batch_size) || is.na(batch_size) ||
      !is.finite(batch_size) || batch_size < 1 || batch_size != trunc(batch_size) ||
      batch_size > .Machine$integer.max) {
    stop("batch_size は正の整数にしてください。", call. = FALSE)
  }
  if (!is.null(params) && !is.list(params)) stop("params はリストにしてください。", call. = FALSE)
  connection <- odbc_connect(database)
  on.exit(DBI::dbDisconnect(connection), add = TRUE)
  result <- DBI::dbSendQuery(connection, sql)
  on.exit(DBI::dbClearResult(result), add = TRUE, after = FALSE)
  if (length(params)) DBI::dbBind(result, params)
  columns <- DBI::dbColumnInfo(result)$name
  if (!length(columns)) stop("SQL は結果セットを返しません。", call. = FALSE)
  count <- 0
  prototype <- NULL
  repeat {
    part <- DBI::dbFetch(result, n = as.integer(batch_size))
    if (is.null(prototype)) prototype <- part[FALSE, , drop = FALSE]
    if (nrow(part) == 0L) break
    handler(columns, part)
    count <- count + nrow(part)
  }
  list(n_rows = count, columns = columns, prototype = prototype)
}

# --- 1 つの SELECT を流し、分けて読んだ行をまとめて data.frame で返す（接続は毎回閉じる）（../README.md「確認」）---
odbc_query <- function(sql, database = NULL, params = NULL, batch_size = 1000L) {
  parts <- list()
  metadata <- odbc_each_chunk(sql, function(columns, part) parts[[length(parts) + 1L]] <<- part,
                              params = params, batch_size = batch_size, database = database)
  if (!length(parts)) {
    return(metadata$prototype)
  }
  out <- do.call(rbind, parts)
  row.names(out) <- NULL
  out
}

# --- SQL Server の版と種類（秘密ではない。取れなければ空）（README.md「確認」）---
odbc_server_version <- function() {
  sql <- paste("SELECT CAST(SERVERPROPERTY('ProductVersion') AS nvarchar(128)) AS version,",
               "CAST(SERVERPROPERTY('Edition') AS nvarchar(128)) AS edition")
  info <- tryCatch(odbc_query(sql, database = "master"), error = function(e) NULL)
  ok <- is.data.frame(info) && identical(names(info), c("version", "edition")) &&
    nrow(info) == 1L && !anyNA(info)
  list(sql_server_version = if (ok) as.character(info$version) else "",
       sql_server_edition = if (ok) as.character(info$edition) else "")
}
