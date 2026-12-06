#' Check whether the clean table is stale relative to raw
#'
#' Clean is stale if raw has a later period than clean, or if any indicator
#' with raw data is missing from clean. The second check catches a clean run
#' that died part-way through: clean is rebuilt one indicator at a time, so the
#' indicators written before the failure still reach the latest period.
#'
#' @param con BigQuery connection
#' @param frequency "weekly" or "monthly"
#' @return TRUE if clean should be rebuilt
check_clean_staleness <- function(con, frequency) {
  raw_tbl <- sprintf("`uga_facility_data.raw_%s_data`", frequency)
  clean_tbl <- sprintf("`uga_facility_data.clean_%s_data`", frequency)
  # Weekly periods like "2026W9" don't sort as strings (W9 > W19), so compare
  # year*100+week. Monthly "YYYYMM" casts directly.
  pnum <- if (frequency == "weekly") {
    paste("CAST(SPLIT(period, 'W')[OFFSET(0)] AS INT64) * 100",
          "+ CAST(SPLIT(period, 'W')[OFFSET(1)] AS INT64)")
  } else {
    "CAST(period AS INT64)"
  }

  raw_dt <- as.data.table(DBI::dbGetQuery(con, sprintf(
    "SELECT dataElement, MAX(%s) AS pnum FROM %s GROUP BY dataElement", pnum, raw_tbl)))
  clean_dt <- as.data.table(DBI::dbGetQuery(con, sprintf(
    "SELECT code_name, MAX(%s) AS pnum FROM %s GROUP BY code_name", pnum, clean_tbl)))

  if (nrow(raw_dt) == 0) return(FALSE)
  if (nrow(clean_dt) == 0) {
    message("Clean table is empty.")
    return(TRUE)
  }

  freq_label <- frequency
  expected_codes <- unique(
    indicator_table[frequency == freq_label & dhis_id %in% raw_dt$dataElement]$code_name
  )
  missing_codes <- setdiff(expected_codes, clean_dt$code_name)
  raw_max <- max(raw_dt$pnum)
  clean_max <- max(clean_dt$pnum)

  message(sprintf("Raw max: %d | Clean max: %d | Indicators in clean: %d of %d expected",
                  raw_max, clean_max, length(expected_codes) - length(missing_codes),
                  length(expected_codes)))
  if (length(missing_codes) > 0) {
    message("Clean is missing indicators present in raw: ",
            paste(sort(missing_codes), collapse = ", "))
  }
  raw_newer <- raw_modified_after_clean(con, frequency)
  raw_max > clean_max || length(missing_codes) > 0 || raw_newer
}

#' Has raw been appended to since clean was last promoted?
#'
#' raw is append-only and written only by the update step; the live clean table
#' is replaced only when a clean build completes. So a raw modification time
#' later than clean's means at least one raw version never reached clean. The
#' period and indicator checks miss this when DHIS2 revises values inside
#' periods clean already covers: on 2026-11-05 the monthly attempt appended raw
#' version 21 and failed in clean, and the retry reported "no new raw data",
#' passed those checks and exited 0 with clean never rebuilt.
#'
#' @param con BigQuery connection
#' @param frequency "weekly" or "monthly"
#' @return TRUE if raw was modified after the live clean table
raw_modified_after_clean <- function(con, frequency) {
  raw_name <- sprintf("raw_%s_data", frequency)
  clean_name <- sprintf("clean_%s_data", frequency)
  # Compare in SQL: last_modified_time is INT64 millis, which comes back to R
  # as integer64 and gave NA when compared there (2026-11-15).
  mod_sql <- function(t) sprintf("MAX(IF(table_id = '%s', last_modified_time, NULL))", t)
  res <- DBI::dbGetQuery(con, sprintf(
    "SELECT %s > %s AS raw_newer,
       FORMAT_TIMESTAMP('%%F %%H:%%M UTC', TIMESTAMP_MILLIS(%s)) AS raw_mod,
       FORMAT_TIMESTAMP('%%F %%H:%%M UTC', TIMESTAMP_MILLIS(%s)) AS clean_mod
     FROM `uga_facility_data.__TABLES__` WHERE table_id IN ('%s', '%s')",
    mod_sql(raw_name), mod_sql(clean_name), mod_sql(raw_name), mod_sql(clean_name),
    raw_name, clean_name))
  newer <- isTRUE(res$raw_newer[1])
  if (newer) {
    message(sprintf("Raw last appended %s, after clean was last built %s.",
                    res$raw_mod[1], res$clean_mod[1]))
  }
  newer
}
