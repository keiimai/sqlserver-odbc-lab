# --- イメージを選び、送り手の記録と中身を確かめる（対：tools/lab_image.py、../README.md「受け取るイメージ」）---

#: イメージに要る R のパッケージ（事前検査で確かめる。../README.md「イメージに要るもの」）。
LAB_PACKAGES <- c("DBI", "odbc", "yaml", "jsonlite", "digest", "bit64")

#: 事前検査 1 で有無を見る git（無ければ WARN。記録層が git_commit・git_dirty を何も言わずに空にするため）。
LAB_GIT_ITEM <- "git（記録層がコードの版を残すのに使う）"

#: ノートブックを描くときに、さらに要る R のパッケージ（Quarto は、差し込む一式を事前検査 2 で確かめる）。
LAB_RENDER_PACKAGES <- c("knitr", "rmarkdown")

#: イメージに PATH が無いときの既定（Debian・Ubuntu）。
LAB_DEFAULT_PATH <- "/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"

#: 目次の項目のうち、イメージのマニフェストを指すものの種類。
LAB_MANIFEST_TYPES <- c("application/vnd.oci.image.manifest.v1+json",
                        "application/vnd.docker.distribution.manifest.v2+json")

# --- tar に含まれる JSON を読む（../README.md「イメージの置き方」）---
lab_tar_json <- function(tar, member) {
  dir <- tempfile("lab-tar-")
  on.exit(unlink(dir, recursive = TRUE), add = TRUE)
  suppressWarnings(utils::untar(tar, files = member, exdir = dir, extras = "2>/dev/null"))
  path <- file.path(dir, member)
  if (file.exists(path)) jsonlite::read_json(path) else NULL
}

# --- 目次またはイメージの設定からプラットフォームを読む（../README.md「イメージの置き方」）---
lab_tar_platform <- function(tar, entry) {
  platform <- entry$platform
  if (is.null(platform)) {
    # --- digest のブロブの場所（../README.md「イメージの置き方」）---
    blob <- function(digest) paste0("blobs/sha256/", sub("^sha256:", "", digest))
    manifest <- lab_tar_json(tar, blob(entry$digest))
    config <- if (!is.null(manifest$config$digest)) lab_tar_json(tar, blob(manifest$config$digest))
    platform <- config[c("os", "architecture")]
  }
  os <- platform$os
  arch <- platform$architecture
  if (is.null(os) || is.null(arch) || identical(arch, "unknown")) return(NULL)
  paste0(os, "/", arch)
}

# --- tar の中の目次から、タグ・プラットフォーム・マニフェストの digest を読む（../README.md「イメージの置き方」）---
lab_tar_info <- function(tar) {
  index <- lab_tar_json(tar, "index.json")
  if (is.null(index)) {
    stop(basename(tar), " に index.json がありません（docker save で作った tar を置いてください）。",
         call. = FALSE)
  }
  entries <- Filter(function(x) isTRUE(x$mediaType %in% LAB_MANIFEST_TYPES), index$manifests)
  platforms <- lapply(entries, function(x) lab_tar_platform(tar, x))
  keep <- !vapply(platforms, is.null, logical(1))
  if (sum(keep) != 1L) {
    stop(basename(tar), " には、プラットフォームが 1 つのイメージを入れてください",
         "（docker save --platform で作る）。", call. = FALSE)
  }
  entry <- entries[keep][[1L]]
  tag <- entry$annotations[["io.containerd.image.name"]]
  if (is.null(tag)) tag <- unlist(lab_tar_json(tar, "manifest.json")[[1L]]$RepoTags)[1L]
  if (is.null(tag) || is.na(tag)) stop(basename(tar), " にタグがありません。", call. = FALSE)
  list(tar = tar, tag = sub("^docker[.]io/library/", "", tag), platform = platforms[keep][[1L]],
       digest = entry$digest)
}

# --- 手元にあるイメージの ID を調べる（../README.md「イメージの置き方」）---
lab_image_id <- function(tag, platform) {
  id <- suppressWarnings(system2("docker", c("image", "inspect", "--platform", platform,
                                             "--format", "{{.Id}}", tag),
                                 stdout = TRUE, stderr = FALSE))
  if (!is.null(attr(id, "status")) || length(id) != 1L) NA_character_ else id
}

# --- イメージの PATH（ドライバー一式の道具を前に足すため。無ければ Debian/Ubuntu の既定）（../README.md「差し込むもの」）---
lab_image_path <- function(image) {
  format <- shQuote("{{range .Config.Env}}{{println .}}{{end}}")
  env <- suppressWarnings(system2("docker", c("image", "inspect", "--platform", image$platform,
                                              "--format", format, image$tag),
                                  stdout = TRUE, stderr = FALSE))
  path <- sub("^PATH=", "", grep("^PATH=", env, value = TRUE))
  if (length(path) == 1L && nzchar(path)) path else LAB_DEFAULT_PATH
}

# --- イメージの中で sh を走らせ、出力の行を返す（extra は docker run に足す引数）（../README.md「イメージに要るもの」）---
lab_image_sh <- function(image, script, extra = character()) {
  out <- suppressWarnings(system2("docker", c("run", "--rm", "--platform", image$platform,
                                              shQuote(extra), "--entrypoint", "sh", image$tag, "-c",
                                              shQuote(script)),
                                  stdout = TRUE, stderr = FALSE))
  if (!is.null(attr(out, "status"))) {
    stop(image$tag, " の中を調べられませんでした。", call. = FALSE)
  }
  out
}

# --- イメージの言語（Rscript があれば r、無くて python3 があれば python）（../README.md「イメージの置き方」）---
lab_image_language <- function(image) {
  out <- lab_image_sh(image, paste(
    "if command -v Rscript >/dev/null 2>&1; then echo r;",
    "elif command -v python3 >/dev/null 2>&1; then echo python; else echo none; fi"
  ))
  out[length(out)]
}

# --- 送り手の記録（TSV の path・sha256 と、監査の result-summary.json）を読む（../README.md「送り手の記録」）---
lab_records <- function(dir) {
  hashes <- list()
  for (file in list.files(dir, pattern = "[.]tsv$", full.names = TRUE)) {
    table <- tryCatch(utils::read.delim(file, colClasses = "character"), error = function(e) NULL)
    if (is.null(table) || !all(c("path", "sha256") %in% names(table))) next
    for (i in seq_len(nrow(table))) {
      if (!nzchar(table$path[i]) || !nzchar(table$sha256[i])) next
      key <- basename(table$path[i])
      hashes[[key]] <- rbind(hashes[[key]], data.frame(sha256 = table$sha256[i],
                                                       file = basename(file)))
    }
  }
  audits <- list()
  for (file in list.files(dir, pattern = "[.]json$", full.names = TRUE)) {
    record <- tryCatch(jsonlite::read_json(file), error = function(e) NULL)
    if (!is.list(record) || is.null(names(record))) next
    if (!identical(record[["schema_version"]], "1.0") || !is.character(record[["operation"]]) ||
          !startsWith(record[["operation"]], "audit-")) {
      next
    }
    audits[[length(audits) + 1L]] <- c(record[c("image", "platform", "status")],
                                       file = basename(file))
  }
  list(hashes = hashes, audits = audits)
}

# --- tar（と同じ名前の SIF）を、読み込む前に送り手の記録と照合する（PASS・WARN・FAIL と補足）（../README.md「送り手の記録」）---
lab_record_check <- function(image, records, sha) {
  name <- basename(image$tar)
  notes <- character()
  status <- "PASS"
  recorded <- records$hashes[[name]]
  if (is.null(recorded)) {
    status <- if (identical(Sys.getenv("LAB_REQUIRE_RECORD"), "1")) "FAIL" else "WARN"
    notes <- c(notes, "SHA-256 の記録が無い")
  } else if (all(recorded$sha256 == sha)) {
    notes <- c(notes, paste0("SHA-256 一致（", paste(unique(recorded$file), collapse = "・"), "）"))
  } else {
    status <- "FAIL"
    notes <- c(notes, "SHA-256 が送り手の記録と違う")
  }
  sif <- sub("[.]tar$", ".sif", image$tar)
  if (file.exists(sif) && !is.null(records$hashes[[basename(sif)]])) {
    if (all(records$hashes[[basename(sif)]]$sha256 == lab_sha256(sif))) {
      notes <- c(notes, "SIF も一致")
    } else {
      status <- "FAIL"
      notes <- c(notes, "SIF の SHA-256 が送り手の記録と違う")
    }
  }
  audits <- Filter(function(x) {
    identical(x$image, image$tag) && identical(x$platform, image$platform)
  }, records$audits)
  if (length(audits)) {
    statuses <- vapply(audits, function(x) as.character(x$status), character(1))
    if (all(statuses == "PASS")) {
      notes <- c(notes, "監査 PASS")
    } else {
      status <- "FAIL"
      notes <- c(notes, paste0("監査が ", paste(unique(statuses[statuses != "PASS"]),
                                              collapse = "・")))
    }
  } else {
    notes <- c(notes, "監査の記録が無い")
  }
  list(status = status, detail = paste(notes, collapse = "・"))
}

# --- tar を照合・取り込みし、解析用のイメージを選ぶ（../README.md「受け取るイメージ」）---
lab_images <- function(language = LAB_LANGUAGE) {
  dir <- Sys.getenv("LAB_IMAGES_DIR", file.path("..", "images"))
  tars <- sort(list.files(dir, pattern = "[.]tar$", full.names = TRUE))
  if (!length(tars)) stop(dir, " に tar がありません。", call. = FALSE)
  records <- lab_records(file.path(dirname(dir), "image-records"))
  found <- list()
  for (tar in tars) {
    image <- lab_tar_info(tar)
    image$sha256 <- lab_sha256(tar)
    image$record <- lab_record_check(image, records, image$sha256)
    if (identical(image$record$status, "FAIL")) {
      stop(basename(tar), " を送り手の記録と照合できません（", image$record$detail,
           "）。読み込みません。", call. = FALSE)
    }
    if (!identical(lab_image_id(image$tag, image$platform), image$digest)) {
      message("[lab] ", basename(tar), " を読み込みます（数分かかることがあります）。")
      if (!identical(as.integer(system2("docker", c("load", "-i", shQuote(tar)))), 0L)) {
        stop(basename(tar), " を読み込めませんでした。", call. = FALSE)
      }
      if (!identical(lab_image_id(image$tag, image$platform), image$digest)) {
        stop("読み込んだ ", image$tag, " が、", basename(tar), " の中身と違います。", call. = FALSE)
      }
    }
    if (identical(lab_image_language(image), language)) found[[length(found) + 1L]] <- image
  }
  if (length(found) != 1L) {
    names <- vapply(found, function(x) basename(x$tar), character(1))
    stop(dir, " に ", language, " のイメージが ", length(found), " 個あります",
         if (length(found)) paste0("（", paste(names, collapse = "・"), "）"),
         "。1 個だけ置いてください。", call. = FALSE)
  }
  image <- found[[1L]]
  operation_dir <- Sys.getenv("LAB_OPERATION_DIR")
  if (nzchar(operation_dir)) {
    record <- list(tar = basename(image$tar), sha256 = image$sha256, image_id = image$digest,
                   platform = image$platform, sender_record = image$record$status)
    jsonlite::write_json(record, file.path(operation_dir, "image.json"), auto_unbox = TRUE,
                         pretty = TRUE)
  }
  Sys.setenv(LAB_IMAGE = image$tag, LAB_PLATFORM = image$platform,
             LAB_IMAGE_RECORD = image$record$status)
  image
}

# --- イメージ内に実行に必要な部品があるか確かめる（../README.md「イメージに要るもの」）---
lab_preflight_rows <- function(image, server = FALSE, render = FALSE) {
  wanted <- c(LAB_PACKAGES, if (render) LAB_RENDER_PACKAGES)
  packages <- paste0("\"", wanted, "\"", collapse = ", ")
  items <- c("unixODBC の実行ライブラリ（libodbc.so.2）", paste("R:", wanted),
             if (server) "RStudio Server")
  script <- paste0(
    "ldconfig -p 2>/dev/null | grep -q 'libodbc[.]so[.]2 ' || ",
    "ls /usr/lib/*/libodbc.so.2 /usr/lib/libodbc.so.2 /usr/local/lib/libodbc.so.2 ",
    ">/dev/null 2>&1 || echo 'unixODBC の実行ライブラリ（libodbc.so.2）'; ",
    "Rscript -e 'for (p in c(", packages, ")) ",
    "if (!requireNamespace(p, quietly = TRUE)) cat(\"R:\", p, \"\\n\")'",
    if (server) "; command -v rstudio-server >/dev/null 2>&1 || echo 'RStudio Server'",
    "; command -v git >/dev/null 2>&1 || echo '", LAB_GIT_ITEM, "'"
  )
  missing <- trimws(lab_image_sh(image, script))
  missing <- unique(missing[nzchar(missing)])
  detail <- paste0(if (!is.null(image$tar)) paste0(basename(image$tar), "・"), image$platform,
                   if (!is.null(image$digest)) paste0("・", image$digest))
  rbind(lab_row("image", "イメージ", "PASS", detail),
        if (!is.null(image$record)) {
          lab_row("image", "送り手の記録", image$record$status, image$record$detail)
        },
        lab_row("image", items, ifelse(items %in% missing, "FAIL", "PASS")),
        lab_row("image", LAB_GIT_ITEM, if (LAB_GIT_ITEM %in% missing) "WARN" else "PASS",
                if (LAB_GIT_ITEM %in% missing) "無いので、記録の git_commit・git_dirty が空になる" else ""),
        if (length(setdiff(missing, c(items, LAB_GIT_ITEM)))) {
          lab_row("image", setdiff(missing, c(items, LAB_GIT_ITEM)), "FAIL")
        })
}

# --- 事前検査の結果を操作の実行 ID のフォルダに書く（README.md「結果の確認」）---
lab_write_preflight <- function(rows) {
  run_id <- Sys.getenv("LAB_RUN_ID")
  dir <- if (nzchar(run_id)) file.path("outputs", "tables", run_id) else
    Sys.getenv("LAB_PREFLIGHT_DIR", file.path("outputs", "tables", "preflight"))
  dir.create(dir, recursive = TRUE, showWarnings = FALSE)
  file <- if (nzchar(run_id)) "preflight.csv" else
    paste0(format(Sys.time(), "%Y%m%d_%H%M%S", tz = lab_timezone()), "_preflight.csv")
  path <- file.path(dir, file)
  lab_write_csv(rows, path)
  lab_append_result("preflight", rows$status, rows$item, path)
  Sys.setenv(LAB_PREFLIGHT_FILE = path)
  message("[lab] 事前検査の結果: ", path)
  path
}
