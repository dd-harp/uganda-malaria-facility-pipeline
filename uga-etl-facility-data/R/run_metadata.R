# One row per cleaning run in clean_run_metadata: when it ran, the raw-data version
# it read, and the code and package versions it ran with. With renv.lock at that
# commit (cloud/build.sh), this is enough to rebuild the environment and regenerate
# an earlier clean table from the append-only raw table.

clean_run_record <- function(frequency, raw_version, started_at,
                             rows_clean, rows_imputed,
                             lockfile = "renv.lock") {
  prov <- git_provenance()  # R/provenance.R
  key_pkgs <- c("forecast", "ramptools", "data.table", "bigrquery", "lubridate")
  pkg_versions <- vapply(key_pkgs, function(p) as.character(utils::packageVersion(p)), "")
  lock_md5 <- if (file.exists(lockfile)) unname(tools::md5sum(lockfile)) else "unknown"
  data.frame(
    run_timestamp = strftime(Sys.time(), tz = "GMT"),
    started_at    = strftime(started_at, tz = "GMT"),
    frequency     = frequency,
    raw_version   = as.integer(raw_version),
    commit        = prov$commit,
    branch        = prov$branch,
    r_version     = paste(R.version$major, R.version$minor, sep = "."),
    packages      = paste(key_pkgs, pkg_versions, collapse = "; "),
    lockfile_md5  = lock_md5,
    rows_clean    = as.integer(rows_clean),
    rows_imputed  = as.integer(rows_imputed),
    stringsAsFactors = FALSE
  )
}

bq_append_clean_run_metadata <- function(record, con) {
  DBI::dbExecute(con, "CREATE TABLE IF NOT EXISTS `clean_run_metadata` (
      run_timestamp STRING, started_at STRING, frequency STRING, raw_version INT64,
      commit STRING, branch STRING, r_version STRING, packages STRING,
      lockfile_md5 STRING, rows_clean INT64, rows_imputed INT64)")
  DBI::dbWriteTable(con, "clean_run_metadata", record, append = TRUE)
  message(sprintf("Recorded %s clean run (raw version %d, commit %s) in clean_run_metadata",
                  record$frequency, record$raw_version, substr(record$commit, 1, 7)))
}
