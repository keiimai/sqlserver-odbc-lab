# --- 見本データを集計する（対：src/fixture.py、../README.md「確認」）---

# --- 通常集計と分割集計で使う score の整数書式と範囲を確かめる（../README.md「確認」）---
.fixture_scores <- function(score) {
  if (inherits(score, "integer64") &&
      all(score >= -.Machine$integer.max & score <= .Machine$integer.max)) {
    score <- as.integer(score)
  }
  if (is.character(score)) {
    score <- trimws(score)
    if (any(!nzchar(score))) stop("category か score に欠損があります。", call. = FALSE)
    if (any(!grepl("^[+-]?[0-9]+$", score))) stop("score は整数にしてください。", call. = FALSE)
    score <- suppressWarnings(as.numeric(score))
  }
  if (!is.numeric(score) || is.object(score) || any(!is.finite(score)) ||
      any(score != trunc(score)) || any(abs(score) > 2147483647)) {
    stop("score は 32 ビット整数にしてください。", call. = FALSE)
  }
  as.integer(score)
}

# --- category ごとの件数と score の合計（並びは文字コード順で、ロケールによらない）（../README.md「確認」）---
fixture_summary <- function(data) {
  missing <- setdiff(c("category", "score"), names(data))
  if (length(missing) > 0L) stop("列がありません: ", paste(missing, collapse = "・"), call. = FALSE)
  if (NROW(data) == 0L) {
    return(data.frame(category = character(), row_count = integer(), total_score = integer()))
  }
  if (anyNA(data$category) || anyNA(data$score)) {
    stop("category か score に欠損があります。", call. = FALSE)
  }
  if (!(is.character(data$category) || is.factor(data$category))) {
    stop("category は文字列にしてください。", call. = FALSE)
  }
  category <- as.character(data$category)
  if (any(!nzchar(category))) stop("category か score に欠損があります。", call. = FALSE)
  score <- .fixture_scores(data$score)
  categories <- sort(unique(category), method = "radix")
  totals <- vapply(categories, function(x) sum(as.numeric(score[category == x])), numeric(1),
                   USE.NAMES = FALSE)
  if (any(abs(totals) > 2147483647)) stop("score の合計が 32 ビット整数の範囲外です。", call. = FALSE)
  data.frame(
    category = categories,
    row_count = vapply(categories, function(x) sum(category == x), integer(1),
                       USE.NAMES = FALSE),
    total_score = as.integer(totals)
  )
}

# --- 集計の期待値（R と Python が同じ fixture-summary.json を読む）（../README.md「確認」）---
fixture_expected <- function() {
  rows <- jsonlite::read_json(contract_path("fixture-summary.json"))$rows
  data.frame(category = vapply(rows, `[[`, character(1), 1L),
             row_count = vapply(rows, function(x) as.integer(x[[2L]]), integer(1)),
             total_score = vapply(rows, function(x) as.integer(x[[3L]]), integer(1)))
}

#: 分けて読む集計が求める列（../contract/extract-fixture-filtered.sql の結果の列）。
FIXTURE_COLUMNS <- c("fixture_id", "category", "score")

# --- 分けて読む集計の始まりの値（行数・score の欠損の数・最小・最大）（../README.md「確認」）---
fixture_chunk_start <- function() {
  list(n_rows = 0L, missing_score = 0L, min_score = NULL, max_score = NULL)
}

# --- 件数を足し、32 ビットを超えるときは 64 ビット整数で返す（../README.md「確認」）---
.fixture_chunk_count <- function(count, increment) {
  if (isTRUE(count > .Machine$integer.max - as.double(increment))) {
    total <- bit64::as.integer64(count) + bit64::as.integer64(increment)
    if (is.na(total)) stop("分割集計の件数が 64 ビット整数の範囲外です。", call. = FALSE)
    return(total)
  }
  count + increment
}

# --- 1 つの部分を、分けて読む集計に足す（列が違えば止める。部分そのものは持たない）（../README.md「確認」）---
fixture_chunk_add <- function(summary, columns, rows) {
  if (!identical(columns, FIXTURE_COLUMNS)) stop("列が一致しません。", call. = FALSE)
  scores <- rows$score[!is.na(rows$score)]
  if (length(scores)) scores <- .fixture_scores(scores)
  summary$n_rows <- .fixture_chunk_count(summary$n_rows, nrow(rows))
  summary$missing_score <- .fixture_chunk_count(summary$missing_score, sum(is.na(rows$score)))
  if (length(scores)) {
    summary["min_score"] <- list(min(c(summary$min_score, scores)))
    summary["max_score"] <- list(max(c(summary$max_score, scores)))
  }
  summary
}

# --- 分けて読む集計を 1 行の表にする（score が 1 つも無ければ、最小と最大は欠損）（../README.md「確認」）---
fixture_chunk_table <- function(summary) {
  # --- 件数を整数にする（32 ビットを超える件数は 64 ビットで保つ）（../README.md「確認」）---
  as_count <- function(x) {
    if (isTRUE(x > .Machine$integer.max)) bit64::as.integer64(x) else as.integer(x)
  }
  # --- 最小・最大を整数にする（無ければ欠損）（../README.md「確認」）---
  as_score <- function(x) if (is.null(x)) NA_integer_ else as.integer(x)
  data.frame(n_rows = as_count(summary$n_rows), missing_score = as_count(summary$missing_score),
             min_score = as_score(summary$min_score), max_score = as_score(summary$max_score))
}
