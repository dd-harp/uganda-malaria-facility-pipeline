####
# Initialize BigQuery and Migrate SQLite Data
#
# One-time script to:
# 1. Create BigQuery tables
# 2. Migrate existing SQLite data from Box to BigQuery
#
# Run locally (not in Cloud Run) with access to existing Box SQLite databases.
####

library(ramptools)
library(yaml)
library(data.table)
library(DBI)
library(RSQLite)

## Orient to local machine ----
# Try my_paths.yaml first, fall back to migration_data directory
migration_dir <- if (file.exists("my_paths.yaml")) {
  paths <- read_yaml("my_paths.yaml")
  paths[["box_dir"]]
} else {
  # When using manual upload, put files in ~/migration_data/
  migration_base <- Sys.getenv("MIGRATION_DIR",
    unset = file.path(Sys.getenv("HOME"), "migration_data"))
  message("Using migration directory: ", migration_base)
  migration_base
}

# Step 1: Initialize BigQuery tables ----
message("Creating BigQuery tables...")
bq_con <- bq_connect()
bq_init_tables(bq_con, frequency = "both")

# Step 2: Migrate monthly data ----
message("\n--- Migrating monthly data ---")
# Support both Box layout and flat migration directory
monthly_db_path_box <- file.path(
  migration_dir, "data", "dhis", "monthly", "raw", "prod",
  "dhis_raw_monthly.sqlite"
)
monthly_db_path_flat <- file.path(migration_dir, "dhis_raw_monthly.sqlite")
monthly_db_path <- if (file.exists(monthly_db_path_box)) {
  monthly_db_path_box
} else {
  monthly_db_path_flat
}

if (file.exists(monthly_db_path)) {
  sqlite_con <- dbConnect(RSQLite::SQLite(), monthly_db_path)

  ## Raw data
  message("Reading monthly raw data from SQLite...")
  monthly_raw <- dbReadTable(sqlite_con, "data")
  monthly_raw <- as.data.table(monthly_raw)
  message(sprintf("  %d rows to migrate", nrow(monthly_raw)))

  message("Writing monthly raw data to BigQuery...")
  bq_append_raw_data(monthly_raw, bq_con, "monthly")

  ## Version metadata
  message("Migrating monthly version metadata...")
  monthly_meta <- dbReadTable(sqlite_con, "version_metadata")
  monthly_meta <- as.data.table(monthly_meta)
  # Standardize columns (remove Box-specific 'directory' column if present)
  if ("directory" %in% names(monthly_meta)) {
    monthly_meta[, directory := NULL]
  }
  if ("n_facilities" %in% names(monthly_meta)) {
    monthly_meta[, n_facilities := NULL]
  }
  bq_append_version_metadata(monthly_meta, bq_con, "monthly")

  dbDisconnect(sqlite_con)
  message("Monthly migration complete.")
} else {
  message("Monthly SQLite not found at: ", monthly_db_path)
}

# Step 3: Migrate weekly data ----
message("\n--- Migrating weekly data ---")
weekly_db_path_box <- file.path(
  migration_dir, "data", "dhis", "weekly", "raw", "prod",
  "dhis_raw_weekly.sqlite"
)
weekly_db_path_flat <- file.path(migration_dir, "dhis_raw_weekly.sqlite")
weekly_db_path <- if (file.exists(weekly_db_path_box)) {
  weekly_db_path_box
} else {
  weekly_db_path_flat
}

if (file.exists(weekly_db_path)) {
  sqlite_con <- dbConnect(RSQLite::SQLite(), weekly_db_path)

  ## Raw data
  message("Reading weekly raw data from SQLite...")
  weekly_raw <- dbReadTable(sqlite_con, "data")
  weekly_raw <- as.data.table(weekly_raw)
  message(sprintf("  %d rows to migrate", nrow(weekly_raw)))

  message("Writing weekly raw data to BigQuery...")
  bq_append_raw_data(weekly_raw, bq_con, "weekly")

  ## Version metadata
  message("Migrating weekly version metadata...")
  weekly_meta <- dbReadTable(sqlite_con, "version_metadata")
  weekly_meta <- as.data.table(weekly_meta)
  if ("directory" %in% names(weekly_meta)) {
    weekly_meta[, directory := NULL]
  }
  if ("n_facilities" %in% names(weekly_meta)) {
    weekly_meta[, n_facilities := NULL]
  }
  bq_append_version_metadata(weekly_meta, bq_con, "weekly")

  dbDisconnect(sqlite_con)
  message("Weekly migration complete.")
} else {
  message("Weekly SQLite not found at: ", weekly_db_path)
}

# Step 4: Migrate clean data (if available) ----
message("\n--- Migrating clean data ---")
for (freq in c("monthly", "weekly")) {
  clean_path_box <- file.path(
    migration_dir, "data", "dhis", freq, "clean", "prod", "clean_data.csv"
  )
  # Flat layout: prefix with frequency for weekly to avoid conflicts
  clean_path_flat <- if (freq == "weekly") {
    file.path(migration_dir, "weekly_clean_data.csv")
  } else {
    file.path(migration_dir, "clean_data.csv")
  }
  clean_path <- if (file.exists(clean_path_box)) clean_path_box else clean_path_flat
  if (file.exists(clean_path)) {
    message(sprintf("Migrating %s clean data...", freq))
    clean_dt <- fread(clean_path)
    bq_write_clean_data(clean_dt, bq_con, freq)
    message(sprintf("  %d rows migrated", nrow(clean_dt)))
  }

  imputed_path_box <- file.path(
    migration_dir, "data", "dhis", freq, "clean", "prod",
    "imputed_facility_data.csv"
  )
  imputed_path_flat <- if (freq == "weekly") {
    file.path(migration_dir, "weekly_imputed_facility_data.csv")
  } else {
    file.path(migration_dir, "imputed_facility_data.csv")
  }
  imputed_path <- if (file.exists(imputed_path_box)) imputed_path_box else imputed_path_flat
  if (file.exists(imputed_path)) {
    message(sprintf("Migrating %s imputed facility data...", freq))
    imputed_dt <- fread(imputed_path)
    bq_write_imputed_data(imputed_dt, bq_con, freq)
    message(sprintf("  %d rows migrated", nrow(imputed_dt)))
  }
}

DBI::dbDisconnect(bq_con)
message("\n=== Migration complete ===")
