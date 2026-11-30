# --- 検査・実行のコンテナでラボの操作を実行する（対：tools/lab.py、README.md「使い方」）---

local({
  tools <- if (file.exists("tools/lab.R")) "tools" else "../../tools"
  for (file in c("lab-common.R", "lab-image.R", "lab-mounts.R", "lab-sqlserver.R")) {
    sys.source(file.path(tools, file), envir = parent.env(environment()))
  }
})

#: 解析環境のコンテナに渡す、接続の設定の名前。
LAB_CONNECTION_ENV <- c("LAB_SQL_USER", "LAB_ODBC_DRIVER", "LAB_TRUST_SERVER_CERTIFICATE",
                        "LAB_ODBC_EXTRA")

#: 通しの描画で実行するノートブック。
LAB_NOTEBOOK <- "notebooks/odbc-flow.qmd"

# --- イメージとドライバーを選び、事前検査の結果を記録する（README.md「確認」）---
lab_prepare <- function(server = FALSE, check_driver = TRUE, render = FALSE) {
  lab_operation_stage("preflight")
  lab_root_check()
  image <- tryCatch(lab_images(), error = function(e) {
    lab_write_preflight(lab_row("image", "イメージ", "FAIL", conditionMessage(e)))
    stop(e)
  })
  rows <- tryCatch(lab_preflight_rows(image, server = server, render = render),
                   error = function(e) {
                     lab_row("image", "イメージの中の検査", "FAIL", conditionMessage(e))
                   })
  driver <- NULL
  quarto <- NULL
  if (!any(rows$status == "FAIL")) {
    driver <- tryCatch(lab_driver(image), error = function(e) {
      rows <<- rbind(rows, lab_row("driver", "ドライバー一式", "FAIL", conditionMessage(e)))
      NULL
    })
    if (render) {
      quarto <- tryCatch(lab_quarto(image), error = function(e) {
        rows <<- rbind(rows, lab_row("quarto", "Quarto 一式", "FAIL", conditionMessage(e)))
        NULL
      })
    }
    if (!is.null(driver) && check_driver) {
      rows <- rbind(rows, tryCatch(lab_preflight_driver_rows(image, driver, quarto),
                                   error = function(e) {
                                     lab_row("driver", "差し込んだ状態の検査", "FAIL",
                                             conditionMessage(e))
                                   }))
    }
  }
  rows <- rbind(rows, tryCatch(lab_kerberos(), error = function(e) {
    lab_row("site", "Kerberos", "FAIL", conditionMessage(e))
  }))
  path <- lab_write_preflight(rows)
  failed <- rows$item[rows$status == "FAIL"]
  if (length(failed)) {
    stop(image$tag, " の事前検査で足りないもの: ", paste(failed, collapse = "、"),
         "（結果: ", path, "）", call. = FALSE)
  }
  list(image = image, driver = driver, quarto = quarto, preflight = path)
}

# --- 解析コンテナに渡す環境変数の名前を集める（../README.md「使い方」）---
lab_env_args <- function(names) {
  names <- names[nzchar(Sys.getenv(names))]
  as.vector(rbind(rep("-e", length(names)), names))
}

# --- 解析環境を起こす（README.md「使い方」）---
lab_start <- function() {
  local_client <- identical(Sys.getenv("LAB_LOCAL_CLIENT"), "1")
  has_password <- nzchar(Sys.getenv("LAB_RSTUDIO_PASSWORD"))
  if (!local_client && !has_password) {
    stop("LAB_RSTUDIO_PASSWORD を設定してください。", call. = FALSE)
  }
  passwordless <- local_client && !has_password
  Sys.setenv(LAB_BROWSER_NO_AUTH = if (passwordless) "1" else "0")
  lab_prepare(server = TRUE)
  # --- ローカルの使い捨て SQL Server 用のパスワードを用意してから起動する（README.md「使い方」）---
  start_db <- function() {
    if (local_client && identical(Sys.getenv("LAB_SQL_STORAGE", "ephemeral"), "ephemeral")) {
      lab_reuse_sql_password()
      lab_password()
    }
    lab_db_start()
  }
  stages <- if (lab_existing_server()) {
    list(network = lab_network)
  } else {
    list(`db-start` = start_db)
  }
  # --- 解析用コンテナを起こし、ブラウザで使えるまで待つ（README.md「使い方」）---
  stages$container <- function() lab_compose(c("up", "-d", "--wait", "--wait-timeout", "180"))
  lab_run_stages("lab-start", stages)
  message("http://127.0.0.1:", Sys.getenv("LAB_RSTUDIO_PORT", "18787"),
          if (passwordless) " をブラウザで開いてください。" else
            " をブラウザで開き、rstudio でログインしてください。")
}

# --- 解析環境を止める（README.md「使い方」）---
lab_stop <- function() lab_compose("down")

# --- 接続・権限・型の検査や診断を実行する（../README.md「使い方」）---
lab_check <- function(diagnose = FALSE, readonly = FALSE, types = FALSE) {
  if (sum(diagnose, readonly, types) > 1L) {
    stop("diagnose・readonly・types は 1 つだけ指定してください。", call. = FALSE)
  }
  lab_prepare(check_driver = !diagnose)
  mode <- if (diagnose) {
    "--diagnose"
  } else if (readonly) {
    "--readonly-check"
  } else if (types) {
    "--types-check"
  } else {
    "--check"
  }
  stages <- list(network = lab_network)
  if (readonly && !lab_existing_server() && !nzchar(Sys.getenv("LAB_SQL_USER"))) {
    stages$`readonly-login` <- lab_readonly_login
  }
  # --- 起動済みの SQL Server のパスワードを引き継ぎ、接続検査を走らせる（../README.md「使い方」）---
  stages$container <- function() {
    if (identical(Sys.getenv("LAB_LOCAL_CLIENT"), "1")) lab_reuse_sql_password()
    lab_compose(c("run", "--rm", lab_env_args(c("LAB_RUN_ID", LAB_CONNECTION_ENV)),
                  "--entrypoint", "Rscript",
                  "rstudio", "tools/check.R", mode))
  }
  lab_run_stages(paste0("lab-", sub("^--", "", mode)), stages)
}

# --- 単体テストを実行し、結果を CSV に記録する（README.md「テスト」）---
lab_test <- function() {
  lab_prepare(check_driver = FALSE)
  lab_run_stages("lab-test", list(network = lab_network, container = function() {
    lab_compose(c("run", "--rm", lab_env_args("LAB_RUN_ID"), "--entrypoint", "Rscript",
                  "rstudio", "tools/run-tests.R"))
  }))
}

#: 確認と描画に渡す、実行記録用の環境変数の名前。
LAB_RECORD_ENV <- c("LAB_IMAGE_ID", "LAB_PLATFORM", "LAB_IMAGE_TAR", "LAB_IMAGE_TAR_SHA256",
                    "LAB_IMAGE_RECORD", "LAB_VERIFY_SCOPE", "LAB_SQL_KIND", "LAB_DRIVER_SOURCE",
                    "LAB_PREFLIGHT_FILE", "LAB_DATA_VERSION")

# --- イメージと確認範囲を記録用の環境変数に設定する（README.md「確認」）---
lab_record_env <- function(image, existing) {
  Sys.setenv(LAB_IMAGE_ID = image$digest, LAB_IMAGE_TAR = basename(image$tar),
             LAB_IMAGE_TAR_SHA256 = image$sha256,
             LAB_VERIFY_SCOPE = if (existing) "connection" else "full")
  invisible(TRUE)
}

# --- SQL Server を用意し、通しの確認を実行する（README.md「確認」）---
lab_verify <- function(keep = FALSE) {
  lab_operation_stage("server-settings")
  existing <- lab_server_check(keep = keep)
  prepared <- lab_prepare()
  image <- prepared$image
  lab_record_env(image, existing)
  # --- 確認のコンテナで、取得・検証・集計を確かめる（入口 tools/verify.R・段は R/odbc-verify.R）（README.md「確認」）---
  container <- function() {
    env <- c("LAB_RUN_ID", "REPRO_RUN_ID", LAB_RECORD_ENV, LAB_CONNECTION_ENV)
    lab_compose(c("run", "--rm", lab_env_args(env),
                  "--entrypoint", "Rscript", "rstudio", "tools/verify.R"))
  }
  lab_run_with_server("lab-verify", existing, container, keep)
  message("[lab] 確認できました: ", basename(image$tar), "（", image$platform, "・ドライバーは ",
          prepared$driver$source, "・SQL Server は ", Sys.getenv("LAB_SQL_KIND"), "）")
  invisible(TRUE)
}

# --- SQL Server を用意し、通しのノートブックを描画する（README.md「ノートブック」）---
lab_notebook <- function(keep = FALSE) {
  lab_operation_stage("server-settings")
  existing <- lab_server_check(keep = keep)
  prepared <- lab_prepare(render = TRUE)
  lab_record_env(prepared$image, existing)
  # --- コンテナでノートブックを描画する（README.md「ノートブック」）---
  container <- function() {
    env <- c("LAB_RUN_ID", LAB_RECORD_ENV, LAB_CONNECTION_ENV)
    if (nzchar(Sys.getenv("LAB_USER_SQL_STATUS"))) {
      env <- c(env, "LAB_USER_SQL_STATUS", "LAB_USER_SQL_INPUTS")
      script <- file.path(Sys.getenv("LAB_USER_SQL_INPUTS"), "render.sh")
      temp <- paste0("TMPDIR=", Sys.getenv("LAB_USER_SQL_TMPDIR"))
      code <- 'source("R/repro.R"); repro_render(commandArgs(trailingOnly = TRUE)[[1L]])'
      lab_compose(c("run", "--rm", lab_env_args(env), "-e", temp,
                    "--entrypoint", "sh", "rstudio", script, "Rscript", "-e", code),
                  extra_file = Sys.getenv("LAB_USER_SQL_COMPOSE"))
      return(invisible(NULL))
    }
    code <- paste0("source(\"R/repro.R\"); repro_render(\"", LAB_NOTEBOOK, "\")")
    lab_compose(c("run", "--rm", lab_env_args(env),
                  "--entrypoint", "Rscript", "rstudio", "-e", code))
  }
  lab_run_with_server("lab-notebook", existing, container, keep)
  message("[lab] ノートブックを描きました。")
  invisible(TRUE)
}

#: 操作名と実行する関数の対応。
LAB_ACTIONS <- list(
  `db-start` = lab_db_start, `db-load-fixture` = lab_db_load_fixture, `db-stop` = lab_db_stop,
  start = lab_start, stop = lab_stop, check = lab_check,
  diagnose = function() lab_check(diagnose = TRUE),
  `readonly-check` = function() lab_check(readonly = TRUE),
  `types-check` = function() lab_check(types = TRUE), test = lab_test,
  verify = lab_verify, notebook = lab_notebook
)

# --- 引数を読み、ラボの操作を実行する（README.md「使い方」）---
if (sys.nframe() == 0L) {
  lab_runner_check()
  if (!isTRUE(l10n_info()[["UTF-8"]])) invisible(Sys.setlocale("LC_CTYPE", "C.UTF-8"))
  args <- commandArgs(trailingOnly = TRUE)
  keeps <- length(args) && args[[1L]] %in% c("verify", "notebook")
  extra <- if (length(args)) setdiff(args[-1L], if (keeps) "--keep")
  if (!length(args) || !args[[1L]] %in% names(LAB_ACTIONS) || length(extra)) {
    stop("Usage: Rscript tools/lab.R {", paste(names(LAB_ACTIONS), collapse = "|"), "} [--keep]",
         call. = FALSE)
  }
  if (keeps) {
    LAB_ACTIONS[[args[[1L]]]](keep = "--keep" %in% args)
  } else {
    LAB_ACTIONS[[args[[1L]]]]()
  }
}
