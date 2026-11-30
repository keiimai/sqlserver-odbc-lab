# --- ラボの操作とコンテナに渡す設定のテスト（対：tests/test_lab.py、README.md「テスト」）---

# --- tools/lab.R を別の環境に読み、system2() を差し替えられるようにする（README.md「テスト」）---
load_lab <- function() {
  env <- new.env()
  sys.source("../../tools/lab.R", env)
  env
}

# --- 検査・実行のコンテナが追加の接続設定を共通の見本どおりに判定する（README.md「テスト」）---
test_that("検査・実行のコンテナは追加の接続設定を共通の見本どおりに読む", {
  env <- load_lab()
  cases <- jsonlite::read_json("../../../contract/tests/odbc-extra-cases.json")$cases
  for (case in cases) {
    withr::local_envvar(LAB_ODBC_EXTRA = case$input)
    if (!is.null(case$error)) {
      error <- tryCatch(env$lab_trusted(), error = conditionMessage)
      expect_identical(error, case$error)
    } else {
      expect_identical(env$lab_trusted(), identical(case$auth, "trusted"))
    }
  }
})

# --- docker save の形を小さくした tar（目次・マニフェスト・設定だけ）を作る（README.md「テスト」）---
write_tar <- function(dir, file, tag, digest, platforms = list(c("linux", "arm64")),
                      annotate = TRUE, in_index = TRUE) {
  work <- tempfile("tar-")
  dir.create(file.path(work, "blobs", "sha256"), recursive = TRUE)
  # --- JSON をブロブとして書き、tar の中の場所を返す（README.md「テスト」）---
  blob <- function(name, value) {
    jsonlite::write_json(value, file.path(work, "blobs", "sha256", name), auto_unbox = TRUE)
    file.path("blobs", "sha256", name)
  }
  members <- character()
  manifests <- lapply(seq_along(platforms), function(i) {
    p <- platforms[[i]]
    name <- paste0(sub("^sha256:", "", digest), i)
    members <<- c(members, blob(paste0("config", i), list(os = p[[1]], architecture = p[[2]])),
                  blob(name, list(config = list(digest = paste0("sha256:config", i)))))
    entry <- list(mediaType = "application/vnd.oci.image.manifest.v1+json",
                  digest = if (i == 1L) digest else paste0("sha256:", name))
    if (in_index) entry$platform <- list(os = p[[1]], architecture = p[[2]])
    if (annotate) {
      entry$annotations <- list(`io.containerd.image.name` = paste0("docker.io/library/", tag))
    }
    entry
  })
  if (!in_index) {
    file.copy(file.path(work, "blobs", "sha256", paste0(sub("^sha256:", "", digest), 1L)),
              file.path(work, "blobs", "sha256", sub("^sha256:", "", digest)))
    members <- c(members, file.path("blobs", "sha256", sub("^sha256:", "", digest)))
  }
  jsonlite::write_json(list(manifests = manifests), file.path(work, "index.json"),
                       auto_unbox = TRUE)
  jsonlite::write_json(list(list(RepoTags = list(tag))), file.path(work, "manifest.json"),
                       auto_unbox = TRUE)
  withr::with_dir(work, utils::tar(file.path(dir, file),
                                   c("index.json", "manifest.json", members)))
  file.path(dir, file)
}

# --- ドライバー一式の形（etc/odbcinst.ini・opt/microsoft/・driver.json）を作る（README.md「テスト」）---
write_driver <- function(dir) {
  dir.create(file.path(dir, "etc"), recursive = TRUE)
  dir.create(file.path(dir, "opt", "microsoft"), recursive = TRUE)
  writeLines(c("[ODBC Driver 18 for SQL Server]", "Driver=/opt/microsoft/msodbcsql18/lib.so"),
             file.path(dir, "etc", "odbcinst.ini"))
  writeLines("{\"version\": \"18\"}", file.path(dir, "driver.json"))
  dir
}

# --- Quarto 一式の形（bin/quarto・quarto.json）を作る（README.md「テスト」）---
write_quarto <- function(dir) {
  dir.create(file.path(dir, "bin"), recursive = TRUE)
  writeLines("#!/bin/sh", file.path(dir, "bin", "quarto"))
  writeLines("{\"version\": \"1.9.36\"}", file.path(dir, "quarto.json"))
  dir
}

# --- R と Python の tar を置いた受け取り口と、ドライバー一式・Quarto 一式の置き場を作る（README.md「テスト」）---
local_images <- function(env = parent.frame()) {
  dir <- normalizePath(withr::local_tempdir(.local_envir = env))
  images <- file.path(dir, "images")
  dir.create(images)
  write_tar(images, "r.tar", "r-image:local", "sha256:r")
  write_tar(images, "py.tar", "py-image:local", "sha256:py")
  write_driver(file.path(dir, "mounts", "odbc-driver", "linux-arm64"))
  write_quarto(file.path(dir, "mounts", "quarto", "linux-arm64"))
  withr::local_envvar(LAB_RUNNER = "1", LAB_QUARTO_DIR = NA, LAB_QUARTO_MOUNT = NA,
                      LAB_SQL_USER = NA, LAB_SQL_READONLY_PASSWORD = NA,
                      LAB_IMAGES_DIR = images, LAB_MOUNTS_DIR = file.path(dir, "mounts"),
                      LAB_PREFLIGHT_DIR = file.path(dir, "preflight"), LAB_PREFLIGHT_FILE = NA,
                      LAB_RESULTS_FILE = file.path(dir, "lab-results.csv"),
                      LAB_REQUIRE_RECORD = NA, LAB_KRB5_CONF = NA, LAB_KRB5_CCACHE = NA,
                      LAB_KRB5_CONF_MOUNT = NA, LAB_KRB5_CCACHE_MOUNT = NA,
                      LAB_IMAGE = NA, LAB_PLATFORM = NA, LAB_ODBC_DRIVER_DIR = NA,
                      LAB_SQL_SERVER = NA, LAB_ODBC_EXTRA = NA, LAB_ODBC_DRIVER = NA,
                      LAB_SQL_STORAGE = NA, LAB_SQLSERVER_DIR = NA,
                      LAB_IMAGE_RECORD = NA, LAB_ODBC_DRIVER_MOUNT = NA, LAB_IMAGE_PATH = NA,
                      LAB_DRIVER_SOURCE = NA, LAB_SQL_KIND = NA, LAB_IMAGE_ID = NA,
                      LAB_IMAGE_TAR = NA, LAB_IMAGE_TAR_SHA256 = NA, LAB_VERIFY_SCOPE = NA,
                      LAB_SQL_PASSWORD = NA, LAB_ACCEPT_EULA = NA, LAB_DATA_VERSION = NA,
                      .local_envir = env)
  dir
}

# --- docker の呼び出しを記録し、ID・言語・足りないものを決めた値で返す（README.md「テスト」）---
fake_docker <- function(ids = list(), languages = list(`r-image:local` = "r",
                                                      `py-image:local` = "python"),
                        missing = character(), driver_missing = character(), loads = list(),
                        build = NULL) {
  seen <- new.env()
  seen$calls <- list()
  seen$ids <- ids
  # --- system2() の代わり（README.md「テスト」）---
  fn <- function(command, args, stdout = "", ...) {
    seen$calls[[length(seen$calls) + 1L]] <- c(command, args)
    if (identical(command, "sha256sum")) return("abc  file")
    if (identical(command, "bash")) {
      if (!is.null(build)) build(gsub("'", "", args[[length(args)]]))
      return(0L)
    }
    if (identical(args[1:2], c("image", "inspect"))) {
      id <- seen$ids[[args[[length(args)]]]]
      return(if (is.null(id)) structure(character(), status = 1L) else id)
    }
    if (identical(args[1L], "load")) {
      tar <- basename(gsub("'", "", args[[3L]]))
      for (tag in names(loads[[tar]])) seen$ids[[tag]] <- loads[[tar]][[tag]]
      return(0L)
    }
    if (identical(args[1L], "run")) {
      script <- args[[length(args)]]
      tag <- args[[which(args == "--entrypoint")[1L] + 2L]]
      if (grepl("command -v Rscript", script, fixed = TRUE)) return(languages[[tag]])
      if (grepl("ldd", script, fixed = TRUE)) return(driver_missing)
      return(missing)
    }
    0L
  }
  list(fn = fn, calls = function() seen$calls)
}

#: 読み込み済みのイメージと ID の見本。
LOADED <- list(`r-image:local` = "sha256:r", `py-image:local` = "sha256:py")

# --- 呼び出しを 1 行の文字にする（README.md「テスト」）---
call_lines <- function(fake) vapply(fake$calls(), paste, character(1), collapse = " ")

# --- 記録の環境変数の名を共通の見本と照合し、設定した名前だけを確認と描画に渡す（README.md「テスト」）---
test_that("記録の 10 個の名前が見本と一致し、設定したものだけが解析環境に届く", {
  env <- load_lab()
  local_images()
  withr::local_dir("../..")
  names <- jsonlite::fromJSON("../contract/tests/lab-record-env.json")
  expect_length(unique(names), 10L)
  expect_length(env$LAB_RECORD_ENV, 10L)
  expect_identical(sort(env$LAB_RECORD_ENV), sort(names))
  withr::local_envvar(LAB_ACCEPT_EULA = "Y", LAB_TRUST_SERVER_CERTIFICATE = NA)
  record <- env$lab_record_env
  for (action in c("lab_verify", "lab_notebook")) {
    for (missing in list(character(), names[seq(2L, 10L, 2L)], names[seq(1L, 9L, 2L)])) {
      Sys.setenv(LAB_DATA_VERSION = "test")
      env$lab_record_env <- function(image, existing) {
        record(image, existing)
        Sys.unsetenv(missing)
        if ("LAB_SQL_KIND" %in% missing) Sys.setenv(LAB_SQL_KIND = "")
      }
      fake <- fake_docker(LOADED)
      env$system2 <- fake$fn
      suppressMessages(env[[action]]())
      runs <- Filter(function(args) {
        identical(args[2], shQuote("compose")) && shQuote("run") %in% args
      }, fake$calls())
      expect_length(runs, 1L)
      options <- head(runs[[1L]], match(shQuote("--entrypoint"), runs[[1L]]) - 1L)
      passed <- options[which(options == shQuote("-e")) + 1L]
      expect_identical(sort(passed), sort(shQuote(setdiff(names, missing))))
    }
  }
})

# --- compose.yaml は届いたイメージを使い、ドライバー一式を差し込み、SQL Server だけをラボで作る（README.md「テスト」）---
test_that("解析環境は届いたイメージにドライバー一式を差し込み、SQL Server は無ければ作る", {
  own <- suppressWarnings(yaml::read_yaml("../../compose.yaml"))$services$rstudio
  expect_null(own$build)
  expect_identical(own$pull_policy, "never")
  expect_identical(own$image, "${LAB_IMAGE:-lab-image-not-selected}")
  expect_identical(own$platform, "${LAB_PLATFORM:-linux/arm64}")
  targets <- vapply(Filter(is.list, own$volumes), function(x) x$target, character(1))
  expect_true(all(c("/opt/microsoft", "/opt/lab-odbc") %in% targets))
  expect_identical(own$environment$ODBCSYSINI, "/opt/lab-odbc/etc")
  expect_identical(own$environment$LD_LIBRARY_PATH, "/opt/lab-odbc/lib")
  expect_match(own$environment$PATH, "^/opt/lab-odbc/bin:")
  connection <- load_lab()$LAB_CONNECTION_ENV
  expect_true("LAB_DATA_VERSION" %in% load_lab()$LAB_RECORD_ENV)
  expect_true(all(connection %in% names(own$environment)))
  expect_true(all(vapply(own$environment[connection], is.null, logical(1))))
  expect_identical(unlist(own$ports),
                   "${LAB_PUBLISH_ADDRESS:-127.0.0.1}:${LAB_RSTUDIO_PORT:-18787}:8787")
  quarto <- suppressWarnings(yaml::read_yaml("../../compose.quarto.yaml"))$services$rstudio
  expect_identical(vapply(quarto$volumes, function(x) x$target, character(1)), "/opt/lab-quarto")
  expect_true(all(vapply(quarto$volumes, function(x) isTRUE(x$read_only), logical(1))))
  expect_identical(quarto$environment$PATH, paste0("/opt/lab-quarto/bin:", own$environment$PATH))
  db_compose <- file.path("..", "..", "..", "sqlserver", "compose.yaml")
  skip_if_not(file.exists(db_compose), "../sqlserver が見えない（プロジェクトだけを別の場所で動かしたときなど）")
  db <- suppressWarnings(yaml::read_yaml(db_compose))$services$sqlserver
  expect_identical(db$build$context, ".")
  expect_identical(db$image, "sqlserver-odbc-lab-sqlserver:local")
  expect_identical(db$pull_policy, "never")
})

# --- tar の目次から、タグ・プラットフォーム・digest を読む（README.md「テスト」）---
test_that("tar の目次からタグ・プラットフォーム・digest を読み、読めない tar では止める", {
  env <- load_lab()
  dir <- withr::local_tempdir()
  info <- env$lab_tar_info(write_tar(dir, "a.tar", "a:local", "sha256:a"))
  expect_identical(info[c("tag", "platform", "digest")],
                   list(tag = "a:local", platform = "linux/arm64", digest = "sha256:a"))
  info <- env$lab_tar_info(write_tar(dir, "b.tar", "b:local", "sha256:b", annotate = FALSE))
  expect_identical(info$tag, "b:local")
  plain <- write_tar(dir, "e.tar", "e:local", "sha256:e", list(c("linux", "amd64")),
                     in_index = FALSE)
  expect_identical(env$lab_tar_info(plain)[c("platform", "digest")],
                   list(platform = "linux/amd64", digest = "sha256:e"))
  two <- write_tar(dir, "c.tar", "c:local", "sha256:c",
                   platforms = list(c("linux", "arm64"), c("linux", "amd64")))
  expect_error(env$lab_tar_info(two), "プラットフォームが 1 つ")
  writeLines("x", file.path(dir, "plain.txt"))
  withr::with_dir(dir, utils::tar(file.path(dir, "d.tar"), "plain.txt"))
  expect_error(env$lab_tar_info(file.path(dir, "d.tar")), "index.json がありません")
})

# --- 同じ digest があれば読み込まず、無ければ読み込んで確かめ、R のイメージを選ぶ（README.md「テスト」）---
test_that("同じ digest のイメージがあれば読み込まず、無ければ読み込み、R のイメージを選ぶ", {
  env <- load_lab()
  local_images()
  fake <- fake_docker(ids = list(`py-image:local` = "sha256:py"),
                      loads = list(r.tar = list(`r-image:local` = "sha256:r")))
  env$system2 <- fake$fn
  image <- suppressMessages(env$lab_images())
  expect_identical(image$tag, "r-image:local")
  expect_identical(Sys.getenv(c("LAB_IMAGE", "LAB_PLATFORM"), names = FALSE),
                   c("r-image:local", "linux/arm64"))
  loaded <- Filter(function(x) identical(x[2], "load"), fake$calls())
  expect_length(loaded, 1L)
  expect_match(loaded[[1]][4], "r.tar", fixed = TRUE)
})

# --- 読み込んだ中身が tar と違うか、R のイメージが 1 つに決まらなければ止める（README.md「テスト」）---
test_that("読み込んだ中身が tar と違うか、R のイメージが 1 個でなければ止める", {
  env <- load_lab()
  dir <- file.path(local_images(), "images")
  env$system2 <- fake_docker(loads = list(r.tar = list(`r-image:local` = "sha256:other")))$fn
  expect_error(suppressMessages(env$lab_images()), "中身と違います")
  ids <- c(LOADED, list(`r2:local` = "sha256:r2"))
  write_tar(dir, "r2.tar", "r2:local", "sha256:r2")
  env$system2 <- fake_docker(ids, languages = list(`r-image:local` = "r",
                                                   `py-image:local` = "python",
                                                   `r2:local` = "r"))$fn
  expect_error(env$lab_images(), "r のイメージが 2 個あります（r.tar・r2.tar）")
  env$system2 <- fake_docker(ids, languages = list(`r-image:local` = "python",
                                                   `py-image:local` = "python",
                                                   `r2:local` = "none"))$fn
  expect_error(env$lab_images(), "r のイメージが 0 個あります。")
  unlink(list.files(dir, full.names = TRUE))
  expect_error(env$lab_images(), "tar がありません")
})

# --- 事前検査 1 は、ODBC の受け口とパッケージだけを見て、足りないものを FAIL の行にする（README.md「テスト」）---
test_that("事前検査 1 は ODBC の受け口とパッケージを見て、ドライバーは求めない", {
  env <- load_lab()
  image <- list(tag = "r-image:local", platform = "linux/arm64")
  env$system2 <- fake_docker(missing = c("unixODBC の実行ライブラリ（libodbc.so.2）",
                                         "R: odbc ", ""))$fn
  rows <- env$lab_preflight_rows(image)
  expect_identical(rows$item[rows$status == "FAIL"],
                   c("unixODBC の実行ライブラリ（libodbc.so.2）", "R: odbc"))
  env$system2 <- fake_docker(missing = env$LAB_GIT_ITEM)$fn
  rows <- env$lab_preflight_rows(image)
  expect_identical(rows$status[rows$item == env$LAB_GIT_ITEM], "WARN")
  expect_match(rows$detail[rows$item == env$LAB_GIT_ITEM], "git_commit", fixed = TRUE)
  expect_false(any(rows$status == "FAIL"))
  fake <- fake_docker()
  env$system2 <- fake$fn
  rows <- env$lab_preflight_rows(image)
  expect_true(all(rows$status == "PASS"))
  expect_false(any(c("Quarto", "R: knitr") %in% rows$item))
  script <- fake$calls()[[1]][[length(fake$calls()[[1]])]]
  expect_match(script, "libodbc", fixed = TRUE)
  expect_match(script, "c(\\\"DBI\\\", \\\"odbc\\\"", fixed = TRUE)
  expect_false(grepl("ODBC Driver 18", script, fixed = TRUE))
  expect_match(script, "command -v git", fixed = TRUE)
  expect_identical(rows$status[rows$item == env$LAB_GIT_ITEM], "PASS")
  rows <- env$lab_preflight_rows(image, render = TRUE)
  expect_true(all(c("R: knitr", "R: rmarkdown") %in% rows$item))
  expect_false("Quarto" %in% rows$item)
  script <- fake$calls()[[2]][[length(fake$calls()[[2]])]]
  expect_false(grepl("quarto", script, fixed = TRUE))
})

# --- ドライバー一式は、サイトのものを使い、無ければラボが作る（形が違えば止める）（README.md「テスト」）---
test_that("ドライバー一式はサイトのものを使い、無ければ同意を確かめてラボが作る", {
  env <- load_lab()
  dir <- local_images()
  image <- list(tag = "r-image:local", platform = "linux/arm64")
  env$system2 <- fake_docker(ids = list(`r-image:local` = "PATH=/x/bin"))$fn
  driver <- env$lab_driver(image)
  expect_identical(driver$source, "lab")
  expect_identical(driver$dir,
                   normalizePath(file.path(dir, "mounts", "odbc-driver", "linux-arm64")))
  expect_identical(driver$path, "/x/bin")
  expect_identical(Sys.getenv("LAB_ODBC_DRIVER_MOUNT"), driver$dir)
  site <- write_driver(file.path(dir, "elsewhere"))
  withr::local_envvar(LAB_ODBC_DRIVER_DIR = site)
  expect_identical(env$lab_driver(image)$source, "site")
  withr::local_envvar(LAB_ODBC_DRIVER_DIR = file.path(dir, "images"))
  expect_error(env$lab_driver(image), "ドライバー一式の形ではありません")
  withr::local_envvar(LAB_ODBC_DRIVER_DIR = NA, LAB_ACCEPT_EULA = NA)
  amd <- list(tag = "r-image:local", platform = "linux/amd64")
  expect_error(suppressMessages(env$lab_driver(amd)), "LAB_ACCEPT_EULA")
  withr::local_envvar(LAB_ACCEPT_EULA = "Y")
  fake <- fake_docker(build = write_driver)
  env$system2 <- fake$fn
  built <- suppressMessages(env$lab_driver(amd))
  expect_match(built$dir, "odbc-driver/linux-amd64$")
  expect_true(any(grepl("build-odbc-driver.sh", call_lines(fake), fixed = TRUE)))
  results <- lab_test_read_csv(Sys.getenv("LAB_RESULTS_FILE"))
  expect_identical(results$kind[nrow(results)], "driver-build")
})

# --- 事前検査 2 は、ドライバー一式を差し込んで、読み込みと登録を確かめる（足りないものは FAIL の行）（README.md「テスト」）---
test_that("事前検査 2 はドライバー一式を差し込み、足りないものを FAIL の行にする", {
  env <- load_lab()
  dir <- local_images()
  image <- list(tag = "r-image:local", platform = "linux/arm64")
  driver <- list(dir = file.path(dir, "mounts", "odbc-driver", "linux-arm64"), source = "lab",
                 path = "/usr/bin:/bin")
  fake <- fake_docker()
  env$system2 <- fake$fn
  rows <- env$lab_preflight_driver_rows(image, driver)
  expect_true(all(rows$status == "PASS"))
  args <- fake$calls()[[1]]
  expect_true(shQuote(paste0(driver$dir, ":/opt/lab-odbc:ro")) %in% args)
  expect_true(shQuote("PATH=/opt/lab-odbc/bin:/usr/bin:/bin") %in% args)
  script <- args[[length(args)]]
  expect_match(script, "/opt/microsoft/msodbcsql18/lib.so", fixed = TRUE)
  expect_match(script, "ODBC Driver 18 for SQL Server", fixed = TRUE)
  env$system2 <- fake_docker(driver_missing = c("共有ライブラリ: libkrb5.so.3", "",
                                                "共有ライブラリ: libkrb5.so.3"))$fn
  rows <- env$lab_preflight_driver_rows(image, driver)
  expect_identical(rows$item[rows$status == "FAIL"], "共有ライブラリ: libkrb5.so.3")
})

# --- 同じ SIF の送り手の記録が二つあっても1回だけ計り、両方と照合する（README.md「テスト」）---
test_that("同じ SIF は一度だけ計り、二つ目の記録の不一致も見つける", {
  env <- load_lab()
  dir <- withr::local_tempdir()
  image <- list(tar = file.path(dir, "r.tar"), tag = "r:local", platform = "linux/arm64")
  sif <- file.path(dir, "r.sif")
  file.create(sif)
  calls <- character()
  env$lab_sha256 <- function(path) {
    calls <<- c(calls, path)
    "sif-hash"
  }
  hashes <- list(r.tar = data.frame(sha256 = "tar-hash", file = "tar.tsv"))
  for (second in c("sif-hash", "other")) {
    calls <- character()
    hashes$r.sif <- data.frame(sha256 = c("sif-hash", second), file = c("a.tsv", "b.tsv"))
    record <- env$lab_record_check(image, list(hashes = hashes, audits = list()), "tar-hash")
    expect_identical(record$status, if (second == "sif-hash") "PASS" else "FAIL")
    expect_identical(calls, sif)
  }
})

# --- tar は読み込む前に送り手の記録と照合し、違えば読み込まず、無ければ WARN（README.md「テスト」）---
test_that("tar は送り手の記録と照合し、違えば読み込まず、無ければ WARN（LAB_REQUIRE_RECORD=1 なら止める）", {
  env <- load_lab()
  dir <- local_images()
  images <- file.path(dir, "images")
  file.create(file.path(images, "r.sif"))
  fake <- fake_docker(LOADED)
  env$system2 <- function(command, ...) {
    if (command == "sha256sum") return(base::system2(command, ...))
    fake$fn(command, ...)
  }
  image <- suppressMessages(env$lab_images())
  expect_identical(image$record$status, "WARN")
  expect_match(image$record$detail, "SHA-256 の記録が無い", fixed = TRUE)
  withr::local_envvar(LAB_REQUIRE_RECORD = "1")
  expect_error(suppressMessages(env$lab_images()), "照合できません")
  paths <- c("r.tar", "py.tar")
  hashes <- vapply(file.path(images, paths), digest::digest, character(1), algo = "sha256",
                   file = TRUE)
  records <- paste0("images/", paths, "\t", hashes)
  records_dir <- file.path(dir, "image-records")
  dir.create(records_dir)
  writeLines(c("path\tsha256", records), file.path(records_dir, "archive.tsv"))
  jsonlite::write_json(list(schema_version = "1.0", operation = "audit-r", status = "PASS",
                            image = "r-image:local", platform = "linux/arm64"),
                       file.path(records_dir, "audit.json"), auto_unbox = TRUE)
  image <- suppressMessages(env$lab_images())
  expect_identical(image$record$status, "PASS")
  expect_match(image$record$detail, "SHA-256 一致（archive.tsv）・監査 PASS", fixed = TRUE)
  expect_identical(Sys.getenv("LAB_IMAGE_RECORD"), "PASS")
  jsonlite::write_json(list(schema_version = "1.0", operation = "audit-r", status = "REVIEW",
                            image = "r-image:local", platform = "linux/arm64"),
                       file.path(records_dir, "audit.json"), auto_unbox = TRUE)
  expect_error(suppressMessages(env$lab_images()), "監査が REVIEW")
  writeLines(c("path\tsha256", records[1L], "images/py.tar\tother"),
             file.path(records_dir, "archive.tsv"))
  fake <- fake_docker()
  expect_error(suppressMessages(env$lab_images()), "SHA-256 が送り手の記録と違う")
  expect_false(any(vapply(fake$calls(), function(x) identical(x[2], "load"), logical(1))))
})

# --- 確認の結果は、1 行ずつ outputs/tables/lab-results.csv に足していく（README.md「テスト」）---
test_that("事前検査のたびに、結果を lab-results.csv に 1 行足す", {
  env <- load_lab()
  dir <- local_images()
  withr::local_dir("../..")
  env$system2 <- fake_docker(LOADED)$fn
  suppressMessages(env$lab_prepare())
  env$system2 <- fake_docker(LOADED, missing = "R: odbc")$fn
  try(suppressMessages(env$lab_prepare()), silent = TRUE)
  results <- lab_test_read_csv(file.path(dir, "lab-results.csv"))
  expect_identical(names(results), c("time", "kind", "result", "failed", "run_id", "file"))
  expect_identical(results$kind, c("preflight", "preflight"))
  expect_identical(results$result, c("WARN", "FAIL"))
  expect_identical(results$failed[1], "送り手の記録")
  expect_match(results$failed[2], "R: odbc", fixed = TRUE)
})

# --- 事前検査の出力と一覧に操作の実行 ID が付く（README.md「テスト」）---
test_that("事前検査の出力と一覧に操作の実行 ID が付く", {
  env <- load_lab()
  dir <- local_images()
  withr::local_dir(dir)
  ids <- c("20261201_120000_r-check_0001", "20261201_120000_r-check_0002")
  for (id in ids) {
    withr::with_envvar(c(LAB_RUN_ID = id), {
      suppressMessages(env$lab_write_preflight(env$lab_row("image", "イメージ", "PASS")))
    })
  }
  results <- lab_test_read_csv(file.path(dir, "lab-results.csv"))
  expect_identical(results$run_id, ids)
  expect_identical(results$file, file.path("outputs", "tables", ids, "preflight.csv"))
  expect_true(all(file.exists(results$file)))
})

# --- Kerberos の設定とチケットは、両方あれば compose に重ねて差し込む（README.md「テスト」）---
test_that("Kerberos は両方のファイルがあれば重ね、片方だけなら事前検査で止める", {
  env <- load_lab()
  dir <- local_images()
  withr::local_dir("../..")
  fake <- fake_docker(LOADED)
  env$system2 <- fake$fn
  conf <- file.path(dir, "krb5.conf")
  cache <- file.path(dir, "ccache")
  writeLines("[libdefaults]", conf)
  writeLines("x", cache)
  withr::local_envvar(LAB_KRB5_CONF = conf)
  error <- tryCatch(suppressMessages(env$lab_check()), error = conditionMessage)
  expect_match(error, "Kerberos", fixed = TRUE)
  withr::local_envvar(LAB_KRB5_CCACHE = cache)
  suppressMessages(env$lab_check())
  compose <- Filter(function(x) identical(x[2], shQuote("compose")), fake$calls())
  expect_true(shQuote("compose.kerberos.yaml") %in% compose[[length(compose)]])
  expect_identical(Sys.getenv("LAB_KRB5_CCACHE_MOUNT"), normalizePath(cache))
  overlay <- yaml::read_yaml("compose.kerberos.yaml")$services$rstudio
  expect_identical(overlay$environment$KRB5CCNAME, "FILE:/opt/lab-krb5/ccache")
})

# --- 事前検査の結果は、通っても止まっても CSV に残す（README.md「テスト」）---
test_that("事前検査の結果は、通っても止まっても CSV に残す", {
  env <- load_lab()
  dir <- local_images()
  withr::local_dir("../..")
  env$system2 <- fake_docker(LOADED)$fn
  now <- as.POSIXct("2026-01-01 12:00:00", tz = "UTC")
  env$Sys.time <- function() now
  prepared <- suppressMessages(env$lab_prepare())
  expect_identical(Sys.getenv("LAB_PREFLIGHT_FILE"), prepared$preflight)
  rows <- lab_test_read_csv(prepared$preflight)
  expect_identical(names(rows), c("stage", "item", "status", "detail"))
  expect_true(all(rows$status[rows$item != "送り手の記録"] == "PASS"))
  expect_identical(rows$status[rows$item == "送り手の記録"], "WARN")
  expect_true(all(c("image", "driver") %in% rows$stage))
  expect_true("R: odbc" %in% rows$item)
  expect_match(rows$detail[rows$item == "イメージ"], "r.tar・linux/arm64・sha256:r", fixed = TRUE)
  env$system2 <- fake_docker(LOADED, missing = "R: odbc")$fn
  now <- now + 1L
  error <- tryCatch(suppressMessages(env$lab_prepare()), error = conditionMessage)
  expect_match(error, "事前検査で足りないもの: R: odbc（結果: ", fixed = TRUE)
  failed <- lab_test_read_csv(Sys.getenv("LAB_PREFLIGHT_FILE"))
  expect_identical(failed$status[failed$item == "R: odbc"], "FAIL")
  expect_false("driver" %in% failed$stage)
  expect_length(list.files(file.path(dir, "preflight")), 2L)
})

# --- イメージの中を調べられなくても、事前検査の結果を FAIL として CSV に残す（README.md「テスト」）---
test_that("イメージの中を調べられなくても、事前検査の結果を FAIL として CSV に残す", {
  env <- load_lab()
  local_images()
  withr::local_dir("../..")
  fake <- fake_docker(LOADED)
  # --- イメージ内の R パッケージを調べるときだけ Docker を失敗させる（README.md「テスト」）---
  env$system2 <- function(command, args, ...) {
    script <- args[[length(args)]]
    if (identical(args[1L], "run") && grepl("requireNamespace", script, fixed = TRUE)) {
      return(structure(character(), status = 125L))
    }
    fake$fn(command, args, ...)
  }
  error <- tryCatch(suppressMessages(env$lab_prepare()), error = conditionMessage)
  expect_match(error, "事前検査で足りないもの: イメージの中の検査", fixed = TRUE)
  rows <- lab_test_read_csv(Sys.getenv("LAB_PREFLIGHT_FILE"))
  expect_identical(rows$status[rows$item == "イメージの中の検査"], "FAIL")
  expect_match(rows$detail[rows$item == "イメージの中の検査"], "調べられませんでした")
  # --- ドライバーの共有ライブラリを調べるときだけ Docker を失敗させる（README.md「テスト」）---
  env$system2 <- function(command, args, ...) {
    script <- args[[length(args)]]
    if (identical(args[1L], "run") && grepl("ldd", script, fixed = TRUE)) {
      return(structure(character(), status = 125L))
    }
    fake$fn(command, args, ...)
  }
  error <- tryCatch(suppressMessages(env$lab_prepare()), error = conditionMessage)
  expect_match(error, "差し込んだ状態の検査", fixed = TRUE)
  rows <- lab_test_read_csv(Sys.getenv("LAB_PREFLIGHT_FILE"))
  expect_identical(rows$status[rows$item == "差し込んだ状態の検査"], "FAIL")
})

# --- 検査とテストは、外側の段（ネットワーク・コンテナ）の成否も lab-<操作> として一覧に残す（README.md「テスト」）---
test_that("検査とテストの外側の段も、結果の一覧に lab-<操作> として残す", {
  env <- load_lab()
  local_images()
  withr::local_dir("../..")
  fake <- fake_docker(LOADED)
  env$system2 <- function(command, args, ...) {
    if (identical(tail(args, 1L), shQuote("--types-check"))) return(1L)
    fake$fn(command, args, ...)
  }
  suppressMessages(env$lab_check())
  expect_error(suppressMessages(env$lab_check(types = TRUE)), "docker compose が失敗しました")
  suppressMessages(env$lab_check(diagnose = TRUE))
  suppressMessages(env$lab_test())
  results <- lab_test_read_csv(Sys.getenv("LAB_RESULTS_FILE"))
  outer <- results[startsWith(results$kind, "lab-"), ]
  expect_identical(outer$kind, c("lab-check", "lab-types-check", "lab-diagnose", "lab-test"))
  expect_identical(outer$result, c("PASS", "FAIL", "PASS", "PASS"))
  expect_identical(outer$failed[2], "container")
  expect_true(all(grepl("_preflight[.]csv$", outer$file)))
})

# --- verify は同意を求め、パスワードを作って出さず、ラボの SQL Server で確かめてから止める（README.md「テスト」）---
test_that("verify はラボの SQL Server で、同意を求め、パスワードを出さず、確かめてから止める", {
  env <- load_lab()
  local_images()
  withr::local_envvar(LAB_ACCEPT_EULA = NA, LAB_SQL_PASSWORD = NA, LAB_IMAGE_ID = NA,
                      LAB_IMAGE_TAR = NA, LAB_IMAGE_TAR_SHA256 = NA, LAB_VERIFY_SCOPE = NA)
  withr::local_dir("../..")
  fake <- fake_docker(LOADED)
  env$system2 <- fake$fn
  expect_error(env$lab_verify(), "LAB_ACCEPT_EULA")
  Sys.setenv(LAB_ACCEPT_EULA = "Y")
  messages <- testthat::capture_messages(output <- capture.output(env$lab_verify()))
  expect_true(any(grepl("確認できました: r.tar", messages, fixed = TRUE)))
  password <- Sys.getenv("LAB_SQL_PASSWORD")
  expect_true(nchar(password) >= 20L)
  calls <- call_lines(fake)
  expect_false(any(grepl(password, c(calls, output, messages), fixed = TRUE)))
  compose <- calls[grepl("compose", calls, fixed = TRUE)]
  expect_match(compose[1], "'up'", fixed = TRUE)
  expect_match(compose[2], "lab-load-fixture", fixed = TRUE)
  expect_match(compose[3], "tools/verify.R", fixed = TRUE)
  expect_match(compose[3], "'LAB_PREFLIGHT_FILE'", fixed = TRUE)
  expect_match(compose[4], "'down'", fixed = TRUE)
  expect_identical(Sys.getenv(c("LAB_VERIFY_SCOPE", "LAB_SQL_KIND", "LAB_DRIVER_SOURCE"),
                              names = FALSE), c("full", "lab", "lab"))
  results <- lab_test_read_csv(Sys.getenv("LAB_RESULTS_FILE"))
  expect_identical(results$kind[nrow(results)], "lab-verify")
  expect_identical(results$result[nrow(results)], "PASS")
  fake <- fake_docker(LOADED)
  env$system2 <- fake$fn
  suppressMessages(env$lab_verify(keep = TRUE))
  expect_false(any(grepl("'down'", call_lines(fake), fixed = TRUE)))
})

# --- SQL Server の保存設定と --keep を、同意と同じく事前検査より前に確かめる（README.md「テスト」）---
test_that("verify と notebook は SQL Server を残すときにパスワードを先に求める", {
  env <- load_lab()
  dir <- local_images()
  withr::local_dir("../..")
  withr::local_envvar(LAB_ACCEPT_EULA = "Y",
                      LAB_ODBC_DRIVER_DIR = file.path(dir, "mounts", "odbc-driver", "linux-arm64"))
  cases <- expand.grid(storage = c("ephemeral", "persistent"), keep = c(FALSE, TRUE),
                       existing = c(FALSE, TRUE), supplied = c(FALSE, TRUE),
                       stringsAsFactors = FALSE)
  for (action in c("verify", "notebook")) {
    for (i in seq_len(nrow(cases))) {
      row <- cases[i, ]
      path <- file.path(dir, paste0(action, "-", i, ".csv"))
      Sys.setenv(LAB_SQL_STORAGE = row$storage, LAB_RESULTS_FILE = path,
                 LAB_SQL_SERVER = if (row$existing) "tcp:sqlserver,1433" else "",
                 LAB_SQL_PASSWORD = if (row$supplied) env$lab_random_password() else "")
      fake <- fake_docker(LOADED)
      env$system2 <- fake$fn
      if (!row$supplied && (row$existing || row$keep || row$storage == "persistent")) {
        reason <- if (row$existing) {
          "既にある SQL Server に繋ぐので、LAB_SQL_PASSWORD を設定してください。"
        } else {
          paste0("データを残す設定（LAB_SQL_STORAGE=persistent）か --keep で、",
                 "ラボの SQL Server を使うときは、LAB_SQL_PASSWORD を設定してください。")
        }
        expect_error(env$LAB_ACTIONS[[action]](keep = row$keep), reason, fixed = TRUE)
        expect_length(fake$calls(), 0L)
        expect_false(file.exists(path))
      } else {
        suppressMessages(env$LAB_ACTIONS[[action]](keep = row$keep))
        result <- utils::read.csv(path, fileEncoding = "UTF-8-BOM")
        expect_identical(tail(result$result, 1L), "PASS")
      }
    }
  }
})

# --- パスワードの準備とネットワークの用意で失敗した段を、実際の段名で残す（README.md「テスト」）---
test_that("SQL Server を用意できなかったときに止まった段の名前が残る", {
  env <- load_lab()
  dir <- local_images()
  withr::local_dir("../..")
  withr::local_envvar(LAB_ACCEPT_EULA = "Y", LAB_SQL_PASSWORD = env$lab_random_password())
  env$system2 <- fake_docker(LOADED)$fn
  prepare_password <- env$lab_password
  # --- ネットワークの準備に失敗した場合を再現する（README.md「テスト」）---
  fail <- function() stop("準備失敗", call. = FALSE)
  env$lab_network <- fail
  for (stage in c("password", "db-start", "network")) {
    env$lab_password <- if (stage == "password") fail else prepare_password
    expect_error(env$lab_run_with_server("lab-verify", stage == "network", function() NULL,
                                         keep = FALSE), "準備失敗")
    last <- tail(utils::read.csv(file.path(dir, "lab-results.csv"), fileEncoding = "UTF-8-BOM"), 1L)
    expect_identical(c(last$kind, last$result, last$failed), c("lab-verify", "FAIL", stage))
  }
})

# --- verify が途中で失敗しても、ラボの SQL Server は止める（README.md「テスト」）---
test_that("verify が途中で失敗しても、ラボの SQL Server は止める", {
  env <- load_lab()
  local_images()
  withr::local_envvar(LAB_ACCEPT_EULA = "Y", LAB_SQL_PASSWORD = NA)
  withr::local_dir("../..")
  fake <- fake_docker(LOADED)
  env$system2 <- function(command, args, ...) {
    status <- fake$fn(command, args, ...)
    if (identical(tail(args, 1L), shQuote("tools/verify.R"))) return(1L)
    status
  }
  expect_error(suppressMessages(env$lab_verify()), "docker compose が失敗しました")
  expect_match(tail(call_lines(fake), 1L), "'down'", fixed = TRUE)
  results <- lab_test_read_csv(Sys.getenv("LAB_RESULTS_FILE"))
  last <- results[nrow(results), ]
  expect_identical(c(last$kind, last$result, last$failed), c("lab-verify", "FAIL", "container"))
})

# --- notebook は描く道具を事前検査で確かめ、ラボの SQL Server を起こし、コンテナの中で描いてから止める（README.md「テスト」）---
test_that("notebook は描く道具を確かめ、ラボの SQL Server でノートブックを描いてから止める", {
  env <- load_lab()
  local_images()
  withr::local_envvar(LAB_ACCEPT_EULA = "Y", LAB_SQL_PASSWORD = NA, LAB_IMAGE_ID = NA,
                      LAB_IMAGE_TAR = NA, LAB_IMAGE_TAR_SHA256 = NA, LAB_VERIFY_SCOPE = NA)
  withr::local_dir("../..")
  fake <- fake_docker(LOADED)
  env$system2 <- fake$fn
  suppressMessages(env$lab_notebook())
  calls <- call_lines(fake)
  expect_true(any(grepl("/opt/lab-quarto/bin/quarto --version", calls, fixed = TRUE)))
  compose <- calls[grepl("compose", calls, fixed = TRUE)]
  expect_match(compose[1], "'up'", fixed = TRUE)
  expect_false(grepl("compose.quarto.yaml", compose[1], fixed = TRUE))
  expect_match(compose[3], "'-f' 'compose.yaml' '-f' 'compose.quarto.yaml'", fixed = TRUE)
  expect_match(compose[2], "lab-load-fixture", fixed = TRUE)
  expect_match(compose[3], "repro_render(\"notebooks/odbc-flow.qmd\")", fixed = TRUE)
  render <- Filter(function(args) shQuote("rstudio") %in% args, fake$calls())
  expect_length(render, 1L)
  root <- withr::local_tempdir()
  dir.create(file.path(root, "R"))
  writeLines('repro_render <- function(path) stop("描けません: ", path, call. = FALSE)',
             file.path(root, "R", "repro.R"))
  withr::local_envvar(LANGUAGE = "en")
  err <- file.path(root, "stderr")
  status <- withr::with_dir(root, system2("Rscript", c("--vanilla", "-e", tail(render[[1]], 1L)),
                                          stdout = FALSE, stderr = err))
  expect_identical(status, 1L)
  expect_true("Error: 描けません: notebooks/odbc-flow.qmd" %in% readLines(err))
  expect_match(compose[3], "'LAB_SQL_KIND'", fixed = TRUE)
  expect_match(compose[4], "'down'", fixed = TRUE)
  results <- lab_test_read_csv(Sys.getenv("LAB_RESULTS_FILE"))
  expect_identical(c(results$kind[nrow(results)], results$result[nrow(results)]),
                   c("lab-notebook", "PASS"))
  runs <- "Quarto（差し込んだ一式が動くか）"
  env$system2 <- fake_docker(LOADED, driver_missing = runs)$fn
  expect_error(suppressMessages(env$lab_notebook()), paste0("足りないもの: ", runs), fixed = TRUE)
  results <- lab_test_read_csv(Sys.getenv("LAB_RESULTS_FILE"))
  expect_identical(c(results$kind[nrow(results)], results$result[nrow(results)]),
                   c("preflight", "FAIL"))
  expect_true(endsWith(results$failed[nrow(results)], paste0("・", runs)))
})

# --- Quarto 一式は、サイトのものを使い、無ければラボが公式の配布物から用意する（README.md「テスト」）---
test_that("Quarto 一式はサイトのものを使い、無ければラボが公式の配布物から用意する", {
  env <- load_lab()
  dir <- local_images()
  image <- list(tag = "py-image:local", platform = "linux/amd64")
  fake <- fake_docker(build = write_quarto)
  env$system2 <- fake$fn
  quarto <- suppressMessages(env$lab_quarto(image))
  target <- normalizePath(file.path(dir, "mounts", "quarto", "linux-amd64"))
  expect_identical(fake$calls()[[1]][1:3],
                   c("bash", shQuote(file.path(dir, "mounts", "build-quarto.sh")),
                     shQuote("linux/amd64")))
  expect_identical(quarto, list(dir = target, source = "lab", version = "1.9.36"))
  expect_identical(Sys.getenv("LAB_QUARTO_MOUNT"), target)
  results <- lab_test_read_csv(Sys.getenv("LAB_RESULTS_FILE"))
  expect_identical(c(results$kind[nrow(results)], results$result[nrow(results)]),
                   c("quarto-build", "PASS"))
  withr::local_envvar(LAB_QUARTO_DIR = write_quarto(file.path(dir, "elsewhere")))
  fake <- fake_docker()
  env$system2 <- fake$fn
  expect_identical(env$lab_quarto(image)$source, "site")
  expect_length(fake$calls(), 0L)
  withr::local_envvar(LAB_QUARTO_DIR = dir)
  expect_error(env$lab_quarto(image), "Quarto 一式の形ではありません")
})

# --- readonly-check は、ラボの SQL Server では読み取り専用の利用者を作り、その利用者で検査する（README.md「テスト」）---
test_that("readonly-check は、ラボの SQL Server では読み取り専用の利用者を作り、その利用者で検査する", {
  env <- load_lab()
  local_images()
  withr::local_envvar(LAB_SQL_PASSWORD = "sa-secret")
  withr::local_dir("../..")
  fake <- fake_docker(LOADED)
  env$system2 <- fake$fn
  suppressMessages(env$lab_check(readonly = TRUE))
  compose <- Filter(function(x) identical(x[2], shQuote("compose")), fake$calls())
  expect_identical(compose[[1]][3:4],
                   shQuote(c("-f", file.path("..", "sqlserver", "compose.yaml"))))
  expect_identical(tail(compose[[1]], 6),
                   shQuote(c("exec", "-T", "-e", "LAB_SQL_READONLY_PASSWORD", "sqlserver",
                             "lab-readonly-login")))
  expect_identical(tail(compose[[2]], 1), shQuote("--readonly-check"))
  expect_true(shQuote("LAB_SQL_USER") %in% compose[[2]])
  password <- Sys.getenv("LAB_SQL_READONLY_PASSWORD")
  expect_identical(Sys.getenv("LAB_SQL_USER"), "lab_reader")
  expect_identical(Sys.getenv("LAB_SQL_PASSWORD"), password)
  expect_false(identical(password, "sa-secret"))
  expect_false(any(grepl(password, call_lines(fake), fixed = TRUE)))
  results <- lab_test_read_csv(Sys.getenv("LAB_RESULTS_FILE"))
  expect_identical(c(results$kind[nrow(results)], results$result[nrow(results)]),
                   c("lab-readonly-check", "PASS"))
  withr::local_envvar(LAB_SQL_USER = "site_reader")
  fake <- fake_docker(LOADED)
  env$system2 <- fake$fn
  suppressMessages(env$lab_check(readonly = TRUE))
  compose <- Filter(function(x) identical(x[2], shQuote("compose")), fake$calls())
  expect_length(compose, 1L)
  expect_identical(tail(compose[[1]], 1), shQuote("--readonly-check"))
  expect_identical(Sys.getenv("LAB_SQL_USER"), "site_reader")
})

# --- 既にある SQL Server では、ラボの SQL Server を起こさず、接続だけを確かめる（README.md「テスト」）---
test_that("既にある SQL Server では、ラボの SQL Server を起こさず接続だけを確かめる", {
  env <- load_lab()
  dir <- local_images()
  withr::local_envvar(LAB_SQL_SERVER = "tcp:db.example,1433", LAB_SQL_PASSWORD = NA,
                      LAB_ACCEPT_EULA = NA, LAB_ODBC_EXTRA = NA,
                      LAB_ODBC_DRIVER_DIR = file.path(dir, "mounts", "odbc-driver", "linux-arm64"))
  withr::local_dir("../..")
  env$system2 <- fake_docker(LOADED)$fn
  expect_error(env$lab_verify(), "LAB_SQL_PASSWORD")
  Sys.setenv(LAB_ODBC_EXTRA = "\u3000Trusted_Connection\u00a0=\u00a0yes\u3000")
  fake <- fake_docker(LOADED)
  env$system2 <- fake$fn
  suppressMessages(env$lab_verify())
  calls <- call_lines(fake)
  compose <- calls[grepl("compose", calls, fixed = TRUE)]
  expect_length(compose, 1L)
  expect_match(compose, "tools/verify.R", fixed = TRUE)
  expect_match(compose, "'LAB_ODBC_EXTRA'", fixed = TRUE)
  expect_identical(Sys.getenv(c("LAB_VERIFY_SCOPE", "LAB_SQL_KIND", "LAB_DRIVER_SOURCE"),
                              names = FALSE), c("connection", "existing", "site"))
})

# --- SQL Server は ../sqlserver、解析環境は根の compose を使う（README.md「テスト」）---
test_that("SQL Server は ../sqlserver の compose、解析環境は根の compose を使う", {
  env <- load_lab()
  local_images()
  fake <- fake_docker(LOADED)
  env$system2 <- fake$fn
  withr::local_dir("../..")
  env$lab_db_load_fixture()
  env$lab_check()
  compose <- Filter(function(x) identical(x[2], shQuote("compose")), fake$calls())
  expect_identical(compose[[1]][3:4],
                   shQuote(c("-f", file.path("..", "sqlserver", "compose.yaml"))))
  expect_identical(compose[[2]][3:4], shQuote(c("-f", "compose.yaml")))
  expect_identical(tail(compose[[2]], 1), shQuote("--check"))
  env$lab_check(types = TRUE)
  last <- Filter(function(x) identical(x[2], shQuote("compose")), fake$calls())
  expect_identical(tail(last[[length(last)]], 1), shQuote("--types-check"))
  expect_error(env$lab_check(diagnose = TRUE, types = TRUE), "1 つだけ")
  before <- length(fake$calls())
  env$lab_test()
  last <- Filter(function(x) identical(x[2], shQuote("compose")), fake$calls())
  expect_identical(tail(last[[length(last)]], 1), shQuote("tools/run-tests.R"))
  new <- fake$calls()[-seq_len(before)]
  network <- which(vapply(new, function(x) identical(x[2], "network"), logical(1)))
  run <- which(vapply(new, function(x) shQuote("tools/run-tests.R") %in% x, logical(1)))
  expect_true(length(network) > 0L && length(run) == 1L && min(network) < run)
  withr::local_envvar(LAB_SQL_STORAGE = "persistent")
  env$lab_db_stop()
  last <- fake$calls()[[length(fake$calls())]]
  expect_true(shQuote(file.path("..", "sqlserver", "compose.persistent.yaml")) %in% last)
  withr::local_envvar(LAB_SQL_STORAGE = "bad")
  expect_error(env$lab_db_stop(), "LAB_SQL_STORAGE")
})

# --- パスワードが無ければ起こさず、根の外では動かない（README.md「テスト」）---
test_that("RStudio のパスワードが無ければ起こさない・根の外では動かない", {
  env <- load_lab()
  env$system2 <- function(...) stop("呼ばれないはず")
  withr::local_envvar(LAB_LOCAL_CLIENT = NA, LAB_RSTUDIO_PASSWORD = NA)
  withr::with_dir("../..", expect_error(env$lab_start(), "LAB_RSTUDIO_PASSWORD"))
  expect_error(env$lab_stop(), "根を作業フォルダ")
})

# --- ローカル起動ではブラウザの入力を省き、SQL Server のパスワードを再利用する（README.md「テスト」）---
test_that("ローカル起動ではブラウザの入力を省き、起動済み SQL Server のパスワードを再利用する", {
  env <- load_lab()
  local_images()
  withr::local_dir("../..")
  withr::local_envvar(LAB_LOCAL_CLIENT = "1", LAB_RSTUDIO_PASSWORD = NA,
                      LAB_BROWSER_NO_AUTH = NA, LAB_ACCEPT_EULA = "Y")
  fake <- fake_docker(LOADED)
  running_password <- character()
  # --- 起動済みの SQL Server のパスワードを返す（README.md「テスト」）---
  env$system2 <- function(command, args, ...) {
    result <- fake$fn(command, args, ...)
    if (shQuote("MSSQL_SA_PASSWORD") %in% args) return(running_password)
    result
  }

  suppressMessages(env$lab_start())
  expect_identical(Sys.getenv("LAB_BROWSER_NO_AUTH"), "1")
  running_password <- Sys.getenv("LAB_SQL_PASSWORD")
  expect_match(running_password, "^Aa1![0-9a-f]{32}$")

  Sys.unsetenv("LAB_SQL_PASSWORD")
  suppressMessages(env$lab_start())
  expect_identical(Sys.getenv("LAB_SQL_PASSWORD"), running_password)

  Sys.unsetenv("LAB_SQL_PASSWORD")
  env$lab_check()
  expect_identical(Sys.getenv("LAB_SQL_PASSWORD"), running_password)

  Sys.setenv(LAB_RSTUDIO_PASSWORD = "example")
  suppressMessages(env$lab_start())
  expect_identical(Sys.getenv("LAB_BROWSER_NO_AUTH"), "0")
})

# --- start は事前検査をし、外側の段（SQL Server・コンテナ）の成否を lab-start として残す（README.md「テスト」）---
test_that("start は事前検査をし、外側の段を結果の一覧に lab-start として残す", {
  env <- load_lab()
  local_images()
  withr::local_envvar(LAB_RSTUDIO_PASSWORD = "x", LAB_ACCEPT_EULA = "Y", LAB_SQL_PASSWORD = "y")
  withr::local_dir("../..")
  fake <- fake_docker(LOADED)
  env$system2 <- fake$fn
  suppressMessages(env$lab_start())
  compose <- Filter(function(x) identical(x[2], shQuote("compose")), fake$calls())
  expect_identical(compose[[1]][3:4],
                   shQuote(c("-f", file.path("..", "sqlserver", "compose.yaml"))))
  expect_identical(compose[[2]][3:4], shQuote(c("-f", "compose.yaml")))
  expect_true(shQuote("up") %in% compose[[2]])
  withr::local_envvar(LAB_SQL_PASSWORD = NA)
  expect_error(suppressMessages(env$lab_start()), "LAB_SQL_PASSWORD")
  results <- lab_test_read_csv(Sys.getenv("LAB_RESULTS_FILE"))
  outer <- results[results$kind == "lab-start", ]
  expect_identical(outer$result, c("PASS", "FAIL"))
  expect_identical(outer$failed, c("", "db-start"))
  expect_true(all(grepl("_preflight[.]csv$", outer$file)))
  expect_identical(sum(results$kind == "preflight"), 2L)
})

# --- ネットワークは無ければ作り、あれば作らない（README.md「テスト」）---
test_that("ネットワークが無ければ作り、あれば作らない", {
  env <- load_lab()
  withr::local_envvar(LAB_RUNNER = "1")
  calls <- list()
  env$system2 <- function(command, args, ...) {
    calls[[length(calls) + 1L]] <<- args
    if (identical(args[1:2], c("network", "inspect"))) 1L else 0L
  }
  env$lab_network()
  expect_identical(calls[[2]], c("network", "create", "sqlserver-odbc-lab"))
  calls <- list()
  env$system2 <- function(command, args, ...) {
    calls[[length(calls) + 1L]] <<- args
    0L
  }
  env$lab_network()
  expect_identical(calls, list(c("network", "inspect", "sqlserver-odbc-lab")))
})

# --- docker やドライバー一式を作るスクリプトが失敗したら、Python と同じ文で止め、作れなければ一覧に残す（README.md「テスト」）---
test_that("docker やドライバーを作るスクリプトが失敗したら、Python と同じ文で止める", {
  env <- load_lab()
  local_images()
  env$system2 <- function(command, args, ...) {
    if (identical(command, "sha256sum")) return("abc  file")
    if (identical(args[1:2], c("image", "inspect"))) return(structure(character(), status = 1L))
    1L
  }
  expect_error(env$lab_network(), "docker network create sqlserver-odbc-lab が失敗しました")
  withr::with_dir("../..", expect_error(env$lab_stop(), "docker compose が失敗しました（exit 1）"))
  expect_error(suppressMessages(env$lab_images()), "py.tar を読み込めませんでした")
  withr::local_envvar(LAB_ACCEPT_EULA = "Y")
  amd <- list(tag = "r-image:local", platform = "linux/amd64")
  expect_error(suppressMessages(env$lab_driver(amd)), "ODBC ドライバー一式を作れませんでした")
  last <- utils::tail(readLines(Sys.getenv("LAB_RESULTS_FILE"), encoding = "UTF-8"), 1L)
  expect_match(last, "\"driver-build\",\"FAIL\",\"build-odbc-driver.sh\"", fixed = TRUE)
})

# --- 知らせの文（[lab] …）は message() で標準エラーに出す（Python も同じ）（README.md「テスト」）---
test_that("知らせの文は標準エラーに出し、標準出力には出さない", {
  env <- load_lab()
  local_images()
  withr::local_dir("../..")
  env$system2 <- fake_docker(LOADED)$fn
  output <- capture.output(expect_message(env$lab_prepare(), "[lab] 事前検査の結果:",
                                          fixed = TRUE))
  expect_false(any(grepl("[lab]", output, fixed = TRUE)))
})

# --- 操作の名前は Python と同じ（README.md「テスト」）---
test_that("検査・実行のコンテナの中（LAB_RUNNER=1）でなければ、Docker を触る前に止まる", {
  env <- load_lab()
  withr::local_envvar(LAB_RUNNER = NA)
  env$system2 <- function(...) stop("呼ばれないはず")
  expect_error(env$lab_runner_check(), "./lab r <操作>", fixed = TRUE)
  expect_error(env$lab_network(), "./lab r <操作>", fixed = TRUE)
  withr::with_dir("../..", expect_error(env$lab_db_stop(), "./lab r <操作>", fixed = TRUE))
  withr::local_envvar(LAB_RUNNER = "1")
  expect_true(env$lab_runner_check())
})

# --- 操作の名前は、Python の tools/lab.py と同じ並びになる（README.md「テスト」）---
test_that("操作の名前は、Python の tools/lab.py と同じ並びになる", {
  env <- load_lab()
  expect_identical(names(env$LAB_ACTIONS),
                   c("db-start", "db-load-fixture", "db-stop", "start", "stop", "check", "diagnose",
                     "readonly-check", "types-check", "test", "verify", "notebook"))
})

# --- 子の入口に渡した操作・--keep・実行場所を、実際の終了値と標準エラーで確かめる（README.md「テスト」）---
test_that("子の入口は検査・実行のコンテナを確かめ、--keep を許す操作にだけ渡す", {
  dir <- local_images()
  withr::local_dir("../..")
  bin <- file.path(dir, "bin")
  dir.create(bin)
  calls <- file.path(dir, "docker-calls")
  writeLines(c("#!/bin/sh", paste("echo called >>", shQuote(calls))), file.path(bin, "docker"))
  Sys.chmod(file.path(bin, "docker"), "755")
  withr::local_envvar(PATH = paste(bin, Sys.getenv("PATH"), sep = .Platform$path.sep),
                      LANGUAGE = "en", LAB_RUNNER = NA, LAB_ACCEPT_EULA = "Y")
  err <- file.path(dir, "stderr")
  # --- 子のコマンドを起動し、終了値と出力を取る（README.md「テスト」）---
  run <- function(args) {
    system2("Rscript", c("--vanilla", "tools/lab.R", args), stdout = FALSE, stderr = err)
  }
  expect_identical(run("stop"), 1L)
  expect_true(any(grepl("Error: 検査・実行のコンテナの中", readLines(err), fixed = TRUE)))
  expect_false(file.exists(calls))
  withr::local_envvar(LAB_RUNNER = "1")
  expect_identical(run(c("check", "--keep")), 1L)
  expect_true(any(startsWith(readLines(err), "Error: Usage: Rscript tools/lab.R")))
  expect_identical(run(c("notebook", "--keep")), 1L)
  expect_true(any(grepl("LAB_SQL_PASSWORD を設定してください。", readLines(err), fixed = TRUE)))
  expect_false(file.exists(calls))
  expect_identical(run("stop"), 0L)
  expect_identical(readLines(calls), "called")
})

# --- 入口の ../lab は、知らない操作と --keep の誤りを、コンテナを起こす前に止める（README.md「テスト」）---
test_that("入口の ./lab は、操作の名前を同じ並びで持ち、間違いは docker を呼ぶ前に止める", {
  entry <- normalizePath("../../../lab", mustWork = FALSE)
  skip_if(!file.exists(entry) || !nzchar(Sys.which("bash")), "リポジトリの根の lab か bash が無い")
  line <- grep("^actions=\\(", readLines(entry, encoding = "UTF-8"), value = TRUE)
  expect_identical(strsplit(sub("^actions=\\((.*)\\)$", "\\1", line), " ")[[1L]],
                   names(load_lab()$LAB_ACTIONS))
  bin <- withr::local_tempdir()
  calls <- file.path(bin, "calls")
  writeLines(c("#!/bin/sh", paste0("echo \"$*\" >> '", calls, "'")), file.path(bin, "docker"))
  Sys.chmod(file.path(bin, "docker"), "755")
  withr::local_envvar(PATH = paste(bin, Sys.getenv("PATH"), sep = ":"))
  for (args in list(c("r", "no-such-action"), c("r", "check", "--keep"),
                    c("python", "verify", "--keep", "x"))) {
    expect_identical(system2("bash", c(shQuote(entry), args), stdout = FALSE, stderr = FALSE), 2L)
  }
  expect_false(file.exists(calls))
})

# --- シェルのスクリプトで、変数の名前の直後に ASCII でない文字を置かない（README.md「テスト」）---
test_that("シェルのスクリプトは、変数の名前を ASCII でない文字に続けない", {
  root <- normalizePath("../../..", mustWork = FALSE)
  skip_if(!file.exists(file.path(root, "lab")), "リポジトリの根の lab が見えない")
  folders <- c("runner", "mounts", "sqlserver", "sqlserver_odbc_lab_*/tools")
  scripts <- c(
    file.path(root, c("lab", ".githooks/pre-commit")),
    Sys.glob(file.path(root, folders, "*.sh"))
  )
  found <- unlist(lapply(scripts, function(file) {
    lines <- readLines(file, encoding = "UTF-8", warn = FALSE)
    hits <- grep("\\$[A-Za-z_][A-Za-z0-9_]*[^\\x01-\\x7f]", lines, perl = TRUE)
    if (length(hits)) paste0(substring(file, nchar(root) + 2L), ":", hits)
  }))
  expect_identical(found, NULL)
})

# --- runner のイメージのタグを決めるファイルが、Dockerfile の COPY の元を全部含む（README.md「テスト」）---
test_that("runner のタグを決めるファイルは、Dockerfile と COPY の元を全部含む", {
  root <- normalizePath("../../..", mustWork = FALSE)
  skip_if(!file.exists(file.path(root, "lab")), "リポジトリの根の lab が見えない")
  line <- grep("^runner_inputs=\\(", readLines(file.path(root, "lab"), encoding = "UTF-8"),
               value = TRUE)
  inputs <- strsplit(sub("^runner_inputs=\\((.*)\\)$", "\\1", line), " ")[[1L]]
  copies <- grep("^COPY ", readLines(file.path(root, "runner", "Dockerfile")), value = TRUE)
  copies <- copies[!grepl("--from=", copies, fixed = TRUE)]
  sources <- unlist(lapply(strsplit(copies, " +"), function(words) {
    words <- words[-1L]
    utils::head(words[!startsWith(words, "--")], -1L)
  }))
  expect_true("Dockerfile" %in% inputs)
  expect_identical(setdiff(sources, inputs), character())
})

# --- オブジェクトでない JSON を照合記録から外す（README.md「テスト」）---
test_that("image-records/ の JSON がオブジェクトでなければ、送り手の記録として読まずに飛ばす", {
  env <- load_lab()
  dir <- withr::local_tempdir()
  writeLines("[1, 2]", file.path(dir, "list.json"))
  writeLines("\"text\"", file.path(dir, "text.json"))
  writeLines("3", file.path(dir, "number.json"))
  expect_identical(env$lab_records(dir)$audits, list())
})
