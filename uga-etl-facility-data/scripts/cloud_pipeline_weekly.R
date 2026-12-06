####
# Weekly Pipeline Orchestrator
#
# Runs the full weekly pipeline:
#   1. Pull new data from DHIS2, diff and append to BigQuery
#   2. If clean tables are stale relative to raw (or FORCE_CLEAN=true),
#      re-run clean/aggregate. Staleness is checked against BigQuery so a
#      failed previous attempt gets retried on the next run.
#   3. Generate diagnostic summary and upload to GCS
#
# Set environment variable FORCE_CLEAN=true to force re-cleaning regardless
# of staleness.
####

library(ramptools)
library(data.table)

invisible(lapply(list.files("R", pattern = "\\.R$", full.names = TRUE), source))

message("=== Weekly pipeline started at ", Sys.time(), " ===")

# Step 1: Update ----
# DHIS2 pull is wrapped so a pull failure doesn't block cleaning raw data
# already in BigQuery. The failure is re-raised at the end of the pipeline.
message("\n--- Step 1: Pull and update raw data ---")
step1_error <- tryCatch({
  source("scripts/cloud_update_weekly.R")
  NULL
}, error = function(e) {
  message("Step 1 failed: ", e$message)
  message("Continuing to Step 2 on existing raw data; the execution will be ",
          "marked failed at the end.")
  conditionMessage(e)
})

# Decide whether to clean ----
has_new_data <- tryCatch(
  trimws(readLines("/tmp/new_data_flag", warn = FALSE)) == "true",
  error = function(e) FALSE
)
force_clean <- tolower(Sys.getenv("FORCE_CLEAN", unset = "false")) == "true"

# Clean is stale if raw has a later period, or if any indicator with raw data
# is missing from clean (a clean run that died part-way). This also catches a
# previous attempt that appended raw but failed during clean.
clean_is_stale <- tryCatch({
  con2 <- bq_connect()
  stale <- check_clean_staleness(con2, "weekly")
  DBI::dbDisconnect(con2)
  stale
}, error = function(e) {
  message("Could not check clean staleness (", e$message, "); defaulting to run.")
  TRUE
})

should_clean <- has_new_data || force_clean || clean_is_stale

# Step 2: Conditionally clean/aggregate ----
if (should_clean) {
  reasons <- c(
    if (has_new_data) "new data found",
    if (force_clean) "FORCE_CLEAN=true",
    if (clean_is_stale && !has_new_data) "clean is stale relative to raw"
  )
  message(sprintf("\n--- Step 2: Clean/aggregate (%s) ---",
                  paste(reasons, collapse = "; ")))
  source("scripts/cloud_clean_aggregate_weekly.R")
} else {
  message("\n--- Step 2: Skipping clean/aggregate (clean is up to date) ---")
  message("Set FORCE_CLEAN=true to override.")
}

# Step 3: Diagnostics ----
message("\n--- Step 3: Generating diagnostics ---")
tryCatch(
  source("scripts/cloud_diagnostics.R"),
  error = function(e) message("Diagnostics failed (non-fatal): ", e$message)
)

message("\n=== Weekly pipeline complete at ", Sys.time(), " ===")

# A DHIS2 pull failure must not finish green: an outage or rejected
# credentials otherwise only shows up as stale data weeks later.
if (!is.null(step1_error)) {
  stop("Step 1 (DHIS2 pull) failed: ", step1_error)
}
