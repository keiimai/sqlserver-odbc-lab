# --- ドライバー・Quarto・Kerberos を用意して検査する（対：tools/lab_mounts.py、../README.md「差し込むもの」）---

#: ドライバー一式を差し込む、コンテナの中の場所（../README.md「差し込むもの」）。
LAB_ODBC_HOME <- "/opt/lab-odbc"

#: Quarto 一式を差し込む、コンテナの中の場所（../README.md「Quarto 一式」）。
LAB_QUARTO_HOME <- "/opt/lab-quarto"

# --- ドライバーと Quarto を差し込む引数を組み立てる（../README.md「差し込むもの」）---
lab_driver_args <- function(driver, quarto = NULL) {
  c("-v", paste0(file.path(driver$dir, "opt", "microsoft"), ":/opt/microsoft:ro"),
    "-v", paste0(driver$dir, ":", LAB_ODBC_HOME, ":ro"),
    if (!is.null(quarto)) c("-v", paste0(quarto$dir, ":", LAB_QUARTO_HOME, ":ro")),
    "-e", paste0("ODBCSYSINI=", LAB_ODBC_HOME, "/etc"),
    "-e", paste0("LD_LIBRARY_PATH=", LAB_ODBC_HOME, "/lib"),
    "-e", paste0("PATH=", if (!is.null(quarto)) paste0(LAB_QUARTO_HOME, "/bin:"),
                 LAB_ODBC_HOME, "/bin:", driver$path))
}

# --- 一式を作る際の検査結果を一覧に追記する（../README.md「一式をラボで作る」）---
lab_record_build <- function(dir, kind = "driver-build") {
  checks <- file.path(dir, "build-checks.csv")
  run_id <- Sys.getenv("LAB_RUN_ID")
  if (nzchar(run_id)) {
    tables <- file.path("outputs", "tables", run_id)
    records <- file.path("outputs", "repro", run_id)
    dir.create(tables, recursive = TRUE, showWarnings = FALSE)
    dir.create(records, recursive = TRUE, showWarnings = FALSE)
    source <- paste0(sub("-build$", "", kind), ".json")
    info <- file.path(dir, source)
    if (file.exists(info) && !file.copy(info, records, overwrite = TRUE)) {
      stop("差し込み一式の出どころを記録できませんでした。", call. = FALSE)
    }
    if (file.exists(checks)) {
      path <- file.path(tables, paste0(kind, ".csv"))
      if (!file.copy(checks, path, overwrite = TRUE)) {
        stop("差し込み一式の検査結果を記録できませんでした。", call. = FALSE)
      }
      checks <- path
    }
  }
  if (file.exists(checks)) {
    rows <- utils::read.csv(checks, fileEncoding = "UTF-8-BOM", colClasses = "character")
    lab_append_result(kind, rows$status, rows$check, checks)
  } else {
    lab_append_result(kind, "PASS", "build", dir)
  }
}

# --- 差し込み一式を作り、実行 ID でたどれるログを残す（README.md「結果の確認」）---
lab_run_build <- function(script, platform, dest, kind) {
  args <- shQuote(c(script, platform, dest))
  directory <- Sys.getenv("LAB_OPERATION_DIR")
  log <- if (nzchar(directory)) file.path(directory, paste0(kind, ".log")) else ""
  status <- suppressWarnings(system2("bash", args, stdout = log, stderr = log))
  if (nzchar(log) && file.exists(log)) {
    message(paste(readLines(log, warn = FALSE, encoding = "UTF-8"), collapse = "\n"))
  }
  if (identical(as.integer(status), 0L)) return(TRUE)
  path <- ""
  if (nzchar(log) && file.exists(log)) {
    path <- file.path("outputs", "repro", Sys.getenv("LAB_RUN_ID"), basename(log))
  }
  lab_append_result(kind, "FAIL", basename(script), path)
  FALSE
}

# --- サイトのドライバー一式を使うか、ラボで用意する（../README.md「差し込むもの」）---
lab_driver <- function(image) {
  dir <- Sys.getenv("LAB_ODBC_DRIVER_DIR")
  source <- if (nzchar(dir)) "site" else "lab"
  if (identical(source, "lab")) {
    mounts <- Sys.getenv("LAB_MOUNTS_DIR", file.path("_tmp", "mounts"))
    dir <- file.path(mounts, "odbc-driver", sub("/", "-", image$platform, fixed = TRUE))
    if (!file.exists(file.path(dir, "driver.json"))) {
      lab_eula_check()
      message("[lab] ", image$platform, " の ODBC ドライバー一式を作ります（サイトの代わり）。")
      dir.create(dirname(dir), recursive = TRUE, showWarnings = FALSE)
      script <- file.path(Sys.getenv("LAB_MOUNTS_DIR", file.path("..", "mounts")),
                          "build-odbc-driver.sh")
      if (!lab_run_build(script, image$platform, normalizePath(dir, mustWork = FALSE),
                         "driver-build")) {
        stop("ODBC ドライバー一式を作れませんでした。", call. = FALSE)
      }
      lab_record_build(dir)
    }
  }
  if (!file.exists(file.path(dir, "etc", "odbcinst.ini")) ||
        !dir.exists(file.path(dir, "opt", "microsoft"))) {
    stop(dir, " はドライバー一式の形ではありません",
         "（etc/odbcinst.ini と opt/microsoft/ が要る。→ ../README.md「差し込むもの」）。", call. = FALSE)
  }
  driver <- list(dir = normalizePath(dir), source = source, path = lab_image_path(image))
  Sys.setenv(LAB_ODBC_DRIVER_MOUNT = driver$dir, LAB_IMAGE_PATH = driver$path,
             LAB_DRIVER_SOURCE = source)
  driver
}

# --- サイトの Quarto 一式を使うか、ラボで用意する（../README.md「Quarto 一式」）---
lab_quarto <- function(image) {
  dir <- Sys.getenv("LAB_QUARTO_DIR")
  source <- if (nzchar(dir)) "site" else "lab"
  if (identical(source, "lab")) {
    mounts <- Sys.getenv("LAB_MOUNTS_DIR", file.path("_tmp", "mounts"))
    dir <- file.path(mounts, "quarto", sub("/", "-", image$platform, fixed = TRUE))
    if (!file.exists(file.path(dir, "quarto.json"))) {
      message("[lab] ", image$platform, " の Quarto 一式を用意します（公式の配布物から）。")
      dir.create(dirname(dir), recursive = TRUE, showWarnings = FALSE)
      script <- file.path(Sys.getenv("LAB_MOUNTS_DIR", file.path("..", "mounts")),
                          "build-quarto.sh")
      if (!lab_run_build(script, image$platform, normalizePath(dir, mustWork = FALSE),
                         "quarto-build")) {
        stop("Quarto 一式を用意できませんでした。", call. = FALSE)
      }
      lab_record_build(dir, "quarto-build")
    }
  }
  if (!file.exists(file.path(dir, "bin", "quarto"))) {
    stop(dir, " は Quarto 一式の形ではありません（bin/quarto が要る。→ ../README.md「差し込むもの」）。",
         call. = FALSE)
  }
  info <- file.path(dir, "quarto.json")
  quarto <- list(dir = normalizePath(dir), source = source,
                 version = if (file.exists(info)) jsonlite::read_json(info)$version)
  Sys.setenv(LAB_QUARTO_MOUNT = quarto$dir)
  quarto
}

# --- 差し込んだドライバーと Quarto が動くか確かめる（../README.md「差し込むもの」）---
lab_preflight_driver_rows <- function(image, driver, quarto = NULL) {
  ini <- readLines(file.path(driver$dir, "etc", "odbcinst.ini"), warn = FALSE)
  names <- sub("^\\[(.*)\\]$", "\\1", grep("^\\[.*\\]$", ini, value = TRUE))
  files <- trimws(sub("^Driver[[:space:]]*=", "", grep("^Driver[[:space:]]*=", ini, value = TRUE)))
  wanted <- Sys.getenv("LAB_ODBC_DRIVER", names[1L])
  ssl <- "共有ライブラリ: libssl.so.3（ドライバーが暗号化に使う）"
  registered <- paste0("ODBC ドライバーの登録: ", wanted)
  runs <- "Quarto（差し込んだ一式が動くか）"
  script <- paste0(
    paste0("ldd '", files, "' 2>&1 | awk '/not found/{print \"共有ライブラリ:\", $1}'; ",
           collapse = ""),
    "ls ", LAB_ODBC_HOME, "/lib/libssl.so.3 >/dev/null 2>&1 || ldconfig -p 2>/dev/null | ",
    "grep -q 'libssl[.]so[.]3 ' || echo '", ssl, "'; ",
    "Rscript -e 'if (!\"", wanted, "\" %in% odbc::odbcListDrivers()$name) ",
    "cat(\"", registered, "\\n\")'",
    if (!is.null(quarto)) {
      paste0("; ", LAB_QUARTO_HOME, "/bin/quarto --version >/dev/null 2>&1 || echo '", runs, "'")
    }
  )
  missing <- trimws(lab_image_sh(image, script, lab_driver_args(driver, quarto)))
  missing <- unique(missing[nzchar(missing)])
  info <- file.path(driver$dir, "driver.json")
  version <- if (file.exists(info)) jsonlite::read_json(info)$version
  libraries <- setdiff(missing, c(ssl, registered))
  libraries <- setdiff(libraries, runs)
  rbind(lab_row("driver", "ドライバー一式", "PASS",
                paste0(driver$source, if (!is.null(version)) paste0("・", version))),
        if (length(libraries)) {
          lab_row("driver", libraries, "FAIL")
        } else {
          lab_row("driver", "共有ライブラリ（ldd）", "PASS", paste(files, collapse = "・"))
        },
        lab_row("driver", c(ssl, registered),
                ifelse(c(ssl, registered) %in% missing, "FAIL", "PASS")),
        if (!is.null(quarto)) {
          lab_row("quarto", runs, if (runs %in% missing) "FAIL" else "PASS",
                  paste0(quarto$source, if (!is.null(quarto$version)) paste0("・", quarto$version)))
        })
}

# --- Kerberos の設定とチケットの差し込みを用意する（../README.md「Windows 認証」）---
lab_kerberos <- function() {
  conf <- Sys.getenv("LAB_KRB5_CONF")
  cache <- Sys.getenv("LAB_KRB5_CCACHE")
  if (!nzchar(conf) && !nzchar(cache)) {
    Sys.unsetenv(c("LAB_KRB5_CONF_MOUNT", "LAB_KRB5_CCACHE_MOUNT"))
    return(NULL)
  }
  if (!nzchar(conf) || !nzchar(cache)) {
    stop("LAB_KRB5_CONF と LAB_KRB5_CCACHE は両方を設定してください。", call. = FALSE)
  }
  missing <- c(conf, cache)[!file.exists(c(conf, cache))]
  if (length(missing)) {
    stop("Kerberos のファイルがありません: ", paste(missing, collapse = "・"), call. = FALSE)
  }
  paths <- normalizePath(c(conf, cache))
  Sys.setenv(LAB_KRB5_CONF_MOUNT = paths[1L], LAB_KRB5_CCACHE_MOUNT = paths[2L])
  lab_row("site", "Kerberos", "PASS", "krb5.conf・チケット")
}
