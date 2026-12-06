####
# Update DHIS data in BigQuery — Weekly
#
# Pulls the most recent N weeks from DHIS2, diffs against BigQuery,
# and appends only new/changed rows.
#
# Designed to run as a Cloud Run Job on a cron schedule.
####

# Setup ----
library(ramptools)
library(lubridate)
library(data.table)

## Source ETL functions ----
invisible(lapply(list.files("R", pattern = "\\.R$", full.names = TRUE), source))

## Arguments ----
frequency <- "weekly"
n_weeks <- 5
hf_level <- max(loc_table$level)

## DHIS credentials from environment (set via Secret Manager) ----
# setup_dhis_cred_from_env() is defined in R/dhis_connection.R

# Connect ----
setup_dhis_cred_from_env()
con <- bq_connect()

# Extract ----
# The last n_weeks complete ISO weeks (R/period_anchor.R)
end_week <- last_full_isoweek()
start_week <- iso_week_of(Sys.Date() - 7 * n_weeks)
period_range <- get_period_range(frequency, start_week$year, start_week$week,
                                 end_week$year, end_week$week)

## Pull data from DHIS2 ----
data_pull <- pull_data(frequency = frequency, periods = period_range,
                       level = hf_level, dhis_v = "new")
new_raw_dt <- data_pull[["data"]][!is.na(value)]

## Compare to BigQuery and get diff ----
db_diff <- bq_get_db_diff(new_raw_dt, con, frequency)
if (nrow(db_diff) == 0) {
  message("No new raw data to append.")
  writeLines("false", "/tmp/new_data_flag")
} else {
  writeLines("true", "/tmp/new_data_flag")
  ts <- strftime(Sys.time(), tz = "GMT")
  db_diff$timestamp <- ts
  version_id <- bq_get_latest_version(con, frequency) + 1L
  db_diff$version <- version_id

  ## Append to BigQuery ----
  bq_append_raw_data(db_diff, con, frequency)

  ## Save version metadata ----
  prov <- git_provenance()  # R/provenance.R
  version_df <- data.frame(
    version = version_id,
    timestamp = ts,
    user = Sys.getenv("USER", unset = "cloud-run"),
    commit = prov$commit,
    branch = prov$branch,
    period_start = min(period_range),
    period_end = max(period_range),
    api_call = data_pull[["url"]]
  )
  bq_append_version_metadata(version_df, con, frequency)

  message("Weekly update complete. Appended ", nrow(db_diff), " rows as version ", version_id)
}

DBI::dbDisconnect(con)
