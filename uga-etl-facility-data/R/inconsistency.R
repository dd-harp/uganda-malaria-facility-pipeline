#' Flag inconsistencies in parent-child indicator relationships
#'
#' Checks whether child indicators exceed parent indicators (e.g. RDT positive
#' should not exceed RDT tested). Relationships are defined in
#' tables/inconsistency_table.csv.
#'
#' With \code{con} and \code{frequency} instead of \code{dt}, the same check
#' runs inside BigQuery on the facility-level table and writes every violation
#' (reported or cleaned) to \code{inconsistency_<frequency>}, replacing the
#' previous run's table. Violations are flagged, not corrected.
#'
#' @param dt data.table with columns: location_id, period, code_name, value
#' @param con,frequency BigQuery connection and "weekly"/"monthly", for the
#'   in-database check run after each clean
#' @return dt with an added \code{inconsistency} column (0/1); for the BigQuery
#'   path, the number of rows flagged, invisibly
inconsistency <- function(dt = NULL, con = NULL, frequency = NULL) {
  if (is.null(dt)) return(invisible(bq_inconsistency(con, frequency)))
  incon_table <- fread("tables/inconsistency_table.csv")
  incon_pairs <- split(incon_table, seq(nrow(incon_table)))
  dt_codes <- unique(dt$code_name)

  # Check if pair present in the data
  present_idx <- unlist(lapply(incon_pairs, function(pair) {
    pair$child %in% dt_codes & pair$parent %in% dt_codes
  }))
  if (any(present_idx)) {
    present_table <- incon_table[present_idx, ]
    # Iterate through parent-child relationships
    incon_dt <- rbindlist(lapply(seq_len(nrow(present_table)), function(i) {
      child_code <- present_table[i, ]$child
      parent_code <- present_table[i, ]$parent
      # Subset to parent and child
      subset_dt <- dt[code_name %in% c(child_code, parent_code)]
      # Cast wide: one column per code_name
      id_cols <- setdiff(names(subset_dt), c("code_name", "value"))
      cast_dt <- dcast(subset_dt, ... ~ code_name, value.var = "value")
      # Compare: child should not exceed parent
      cast_dt[, inconsistency := fifelse(
        get(child_code) > get(parent_code), 1L, 0L, na = 0L
      )]
      # Melt back to long form
      melt_dt <- melt(cast_dt, measure.vars = c(child_code, parent_code),
                      variable.name = "code_name", value.name = "value")
      return(melt_dt)
    }))

    dt <- merge(dt, incon_dt[, .(location_id, period, code_name, inconsistency)],
                by = c("location_id", "period", "code_name"), all.x = TRUE)
    dt[is.na(inconsistency), inconsistency := 0L]
  } else {
    dt[, inconsistency := 0L]
  }

  return(dt[])
}

# In-database version of the check: one row per facility, period and rule where
# the child exceeds the parent in the reported or the cleaned values.
bq_inconsistency <- function(con, frequency) {
  rules <- fread("tables/inconsistency_table.csv")
  rules_sql <- paste(sprintf("STRUCT('%s' AS child, '%s' AS parent)",
                             rules$child, rules$parent), collapse = ", ")
  out_table <- paste0("inconsistency_", frequency)
  sql <- sprintf("CREATE OR REPLACE TABLE `%s` AS
    WITH rules AS (SELECT * FROM UNNEST([%s])),
    f AS (SELECT location_id, period, code_name, value, imputed_value
          FROM `imputed_%s_facility_data`
          WHERE code_name IN (SELECT child FROM rules UNION DISTINCT SELECT parent FROM rules))
    SELECT r.child, r.parent, c.location_id, c.period,
      c.value AS child_reported, p.value AS parent_reported,
      c.imputed_value AS child_cleaned, p.imputed_value AS parent_cleaned,
      IFNULL(c.value > p.value, FALSE) AS flag_reported,
      IFNULL(c.imputed_value > p.imputed_value, FALSE) AS flag_cleaned,
      CURRENT_TIMESTAMP() AS checked_at
    FROM rules r
    JOIN f c ON c.code_name = r.child
    JOIN f p ON p.code_name = r.parent AND p.location_id = c.location_id AND p.period = c.period
    WHERE IFNULL(c.value > p.value, FALSE) OR IFNULL(c.imputed_value > p.imputed_value, FALSE)",
    out_table, rules_sql, frequency)
  DBI::dbExecute(con, sql)
  n <- DBI::dbGetQuery(con, sprintf("SELECT COUNT(*) AS n FROM `%s`", out_table))$n
  message(sprintf("Consistency check: %s facility-period-rule violations flagged in %s", n, out_table))
  n
}
