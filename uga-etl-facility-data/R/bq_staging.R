#' Frequency label that routes clean/imputed writes to staging tables
#'
#' ramptools' bq_write_clean_data() and bq_write_imputed_data() build the
#' table name from `frequency`, so passing this label writes to
#' clean_<frequency>_staging_data and imputed_<frequency>_staging_facility_data.
#'
#' @param frequency "weekly" or "monthly"
#' @return Character label to pass to the bq_write_* functions
clean_staging_frequency <- function(frequency) {
  paste0(frequency, "_staging")
}

#' Create empty staging tables with the live tables' schemas
#'
#' The clean scripts write imputed indicators (no dhis_id, version, timestamp
#' or location_name columns) before the non-imputed codes (which carry them).
#' If the first write created the staging table, its schema came from the
#' imputed rows alone and the non-imputed append failed with "No such field:
#' dhis_id" (every weekly and monthly run from 2026-11-03 on). Seeding staging
#' as an empty copy of the live table gives it the full schema the live table
#' has always had, and the scripts then append every write. bigrquery loads
#' into an existing table without sending a schema, so columns a write lacks
#' are left NULL and integer values load into FLOAT columns.
#'
#' @param con BigQuery connection
#' @param frequency "weekly" or "monthly"
#' @return TRUE if both staging tables were seeded (scripts should append
#'   every write); FALSE if a live table is missing, in which case any old
#'   staging tables are dropped so the first write creates them.
seed_clean_staging <- function(con, frequency) {
  templates <- c("clean_%s_data", "imputed_%s_facility_data")
  live <- sprintf(templates, frequency)
  stage <- sprintf(templates, clean_staging_frequency(frequency))
  if (!all(vapply(live, function(t) DBI::dbExistsTable(con, t), logical(1)))) {
    for (s in stage) {
      DBI::dbExecute(con, sprintf("DROP TABLE IF EXISTS `uga_facility_data.%s`", s))
    }
    message("A live clean table is missing; staging tables will be created by the first write.")
    return(FALSE)
  }
  for (i in seq_along(templates)) {
    DBI::dbExecute(con, sprintf(
      "CREATE OR REPLACE TABLE `uga_facility_data.%s` LIKE `uga_facility_data.%s`",
      stage[i], live[i]))
    message(sprintf("Seeded empty %s with the schema of %s", stage[i], live[i]))
  }
  TRUE
}

#' Promote staging clean/imputed tables to the live tables
#'
#' The clean scripts rebuild every indicator into staging tables and call this
#' once all of them are written, so a run that dies part-way leaves the live
#' tables as they were instead of partially rewritten. Each
#' CREATE OR REPLACE ... COPY replaces one live table atomically.
#'
#' @param con BigQuery connection
#' @param frequency "weekly" or "monthly"
#' @return Invisibly NULL
promote_clean_staging <- function(con, frequency) {
  templates <- c("clean_%s_data", "imputed_%s_facility_data")
  live <- sprintf(templates, frequency)
  stage <- sprintf(templates, clean_staging_frequency(frequency))
  for (i in seq_along(templates)) {
    DBI::dbExecute(con, sprintf(
      "CREATE OR REPLACE TABLE `uga_facility_data.%s` COPY `uga_facility_data.%s`",
      live[i], stage[i]))
    message(sprintf("Promoted %s -> %s", stage[i], live[i]))
  }
  for (s in stage) {
    DBI::dbExecute(con, sprintf("DROP TABLE `uga_facility_data.%s`", s))
  }
  invisible(NULL)
}
