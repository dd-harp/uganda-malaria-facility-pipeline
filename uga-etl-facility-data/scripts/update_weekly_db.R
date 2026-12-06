####
# Extract-Transform-Load weekly DHIS Data
# Extract data from DHIS, label outliers and inconsistencies, impute
# missing values, and aggregate facility data to administrative regions
####

# Setup ----
## Load dependencies ----
library(ramptools)
library(yaml)
library(lubridate)

## Orient to local machine ----
paths <- read_yaml("my_paths.yaml")

## Source functions ----
invisible(lapply(list.files("R", pattern = ".R", full.names = T), source))

## Arguments ----
frequency <- "weekly"
n_weeks <- 5 # Number of weeks to pull, starting from most recent available
develop <- F # Send outputs to test folder and execute any integrated testing
hf_level <- max(loc_table$level) # set level of health facility in loc_table
## Create paths ----
raw_db_root <- file.path(
  paths[["box_dir"]], "data", "dhis", frequency, "raw", "prod"
)
raw_db_path <- file.path(raw_db_root, paste0("dhis_raw_", frequency, ".sqlite"))

if(develop) {
  # Create user-specific scratch space and copy over prod db
  raw_db_root <- file.path(
    paths[["box_dir"]], "data", "dhis", frequency, "raw", "dev", Sys.info()[["user"]]
  )
  dir.create(raw_db_root, showWarnings = F, recursive = F)
  system(paste("cp", raw_db_path, raw_db_root))
  raw_db_path <- file.path(raw_db_root, paste0("dhis_raw_", frequency, ".sqlite"))
}

# Extract ----
## Sort out period information
year_end <- year(Sys.Date() - 7)
sub_year_end <- isoweek(Sys.Date() - 7) # One week before current week
year_start <- ifelse(sub_year_end < n_weeks, year_end - 1, year_end)
sub_year_start <- isoweek(Sys.Date() - 7 * n_weeks)
period_range <- get_period_range(frequency, year_start, sub_year_start, year_end,
                                 sub_year_end)

## Pull data ----
setup_dhis_cred("new")
data_pull <- pull_data(frequency = frequency, periods = period_range, level = hf_level, dhis_v = "new")
new_raw_dt <- data_pull[["data"]][!is.na(value)]

## Compare to db and save diff
db_diff <- get_db_diff(new_raw_dt, raw_db_path)
ts <- strftime(Sys.time(), tz = "GMT")
db_diff$timestamp <- ts
version_id <- get_latest_version(raw_db_path) + 1
db_diff$version <- version_id

raw_db <- DBI::dbConnect(RSQLite::SQLite(), raw_db_path)
DBI::dbWriteTable(raw_db, "data", db_diff, append = T)

## Save version metadata ----
version_df <- data.frame(
  version = version_id,
  timestamp = ts,
  user = Sys.info()[["user"]],
  directory = raw_db_root,
  commit = system("git rev-parse HEAD", intern=TRUE),
  branch = system("git branch --show-current", intern=TRUE),
  period_start = min(period_range),
  period_end = max(period_range),
  api_call = data_pull[["url"]]
)
DBI::dbWriteTable(raw_db, "version_metadata", version_df, append = T)
DBI::dbDisconnect(raw_db)

message("Done!")
