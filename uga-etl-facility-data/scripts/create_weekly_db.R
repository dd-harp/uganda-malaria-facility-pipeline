####
# Create weekly database with raw DHIS data from the old and new databases
####

# Setup ----
## Load dependencies ----
library(ramptools)

## Arguments ----
frequency <- "weekly"
hf_level <- max(loc_table$level) # set level of health facility data. 

## Orient to local machine ----
paths <- read_yaml("my_paths.yaml")

## Source functions ----
source("R/pull_data.R")

## Create paths ----
raw_weekly_db_root <- file.path(
  paths[["box_dir"]], "data", "dhis", frequency, "raw", "prod"
)
dir.create(raw_weekly_db_root, recursive = T, showWarnings = F)
raw_weekly_db_path <- file.path(raw_weekly_db_root, "dhis_raw_weekly.sqlite")

# Pull old data ----
## Define period  ----
year_start <- 2013
sub_year_start <- 1
year_end <- 2019
sub_year_end <- 53
period_range <- get_period_range(frequency, year_start, sub_year_start, year_end,
                                 sub_year_end)

## Pull data ----
setup_dhis_cred("old")
data_pull_old <- pull_data(frequency = frequency, periods = period_range, 
                           level = hf_level, dhis_v = "old")
raw_dt_old <- data_pull_old[["data"]][!is.na(value)]
raw_dt_old[!is.na(categoryOptionCombo), 
           dataElement := paste(dataElement, categoryOptionCombo, sep = "."), 
           by = .I]
raw_dt_old[, categoryOptionCombo := NULL]
ts <- strftime(Sys.time(), tz = "GMT")
raw_dt_old[, timestamp := ts]
version_id <- 1
raw_dt_old[, version := version_id]

weekly_db <- DBI::dbConnect(RSQLite::SQLite(), raw_weekly_db_path)
DBI::dbWriteTable(weekly_db, "data", raw_dt_old)

## Save version metadata ----
version_df <- data.frame(
  version = version_id,
  timestamp = ts,
  user = Sys.info()[["user"]],
  directory = raw_weekly_db_root,
  commit = system("git rev-parse HEAD", intern=TRUE),
  branch = system("git branch --show-current", intern=TRUE),
  period_start = min(period_range),
  period_end = max(period_range),
  api_call = data_pull_old[["url"]],
  n_facilities = length(unique(raw_dt_old$orgUnit))
)
DBI::dbWriteTable(weekly_db, "version_metadata", version_df)
DBI::dbDisconnect(weekly_db)

# Pull new data ----
## Define period  ----
year_start <- 2020
sub_year_start <- 1
year_end <- 2024
sub_year_end <- 36
period_range <- get_period_range(frequency, year_start, sub_year_start, year_end,
                           sub_year_end)

## Pull data ----
setup_dhis_cred("new")
data_pull_new <- pull_data(frequency = frequency, periods = period_range, 
                           level = hf_level, dhis_v = "new")
raw_dt_new <- data_pull_new[["data"]][!is.na(value)]
ts <- strftime(Sys.time(), tz = "GMT")
raw_dt_new[, timestamp := ts]
version_id <- 2
raw_dt_new[, version := version_id]

weekly_db <- DBI::dbConnect(RSQLite::SQLite(), raw_weekly_db_path)
DBI::dbWriteTable(weekly_db, "data", raw_dt_new, append = T)

## Save version metadata ----
version_df <- data.frame(
  version = version_id,
  timestamp = ts,
  user = Sys.info()[["user"]],
  directory = raw_weekly_db_root,
  commit = system("git rev-parse HEAD", intern=TRUE),
  branch = system("git branch --show-current", intern=TRUE),
  period_start = min(period_range),
  period_end = max(period_range),
  api_call = data_pull_old[["url"]],
  n_facilities = length(unique(raw_dt_new$orgUnit))
)
DBI::dbWriteTable(weekly_db, "version_metadata", version_df, append = T)

# Add table with column information ----
column_info <- data.frame(
  column_name = c(
    "dataElement",
    "period",
    "orgUnit",
    "value",
    "timestamp",
    "version"
  ),
  column_description = c(
    "DHIS identifier for data elements",
    "DHIS identifier for time periods",
    "DHIS identifier for facilities",
    "Value reported to DHIS",
    "Timestamp of when observation was added to the database",
    "Version id for tracking additions to the database"
  ),
  column_type = c(
    "chr",
    "chr",
    "chr",
    "num",
    "chr",
    "num"
  ),
  is_identifier = c(
    1,
    1,
    1,
    0,
    0,
    0
  ),
  is_value = c(
    0,
    0,
    0,
    1,
    0,
    0
  )
)
DBI::dbWriteTable(weekly_db, "column_info", column_info)
DBI::dbDisconnect(weekly_db)

message("Done!")
