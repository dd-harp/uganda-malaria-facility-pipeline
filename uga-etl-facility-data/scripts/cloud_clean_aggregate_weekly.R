####
# Clean, Impute, and Aggregate Weekly DHIS Data — BigQuery version
#
# Reads raw data from BigQuery, applies outlier detection and imputation,
# aggregates to administrative regions, and writes clean data back to BigQuery.
#
# Designed to run as a Cloud Run Job after cloud_update_weekly.R
####

# Setup ----
library(ramptools)
library(lubridate)
library(data.table)
library(forecast)
library(ggplot2)
library(ggforce)

## Source ETL functions ----
invisible(lapply(list.files("R", pattern = "\\.R$", full.names = TRUE), source))

## Arguments ----
frequency <- "weekly"
completeness_threshold <- 0.5
freq <- 365.25 / 7  # Time series frequency for weekly data

# Writes go to staging tables, promoted to the live tables only after every
# indicator is written (R/bq_staging.R), so a run that dies part-way leaves
# the live tables intact.
stage_frequency <- clean_staging_frequency(frequency)

## Connect to BigQuery ----
con <- bq_connect()
run_started <- Sys.time()
raw_version_read <- bq_get_latest_version(con, frequency)  # recorded in clean_run_metadata

## Seed staging with the live schemas so every write can append ----
staging_seeded <- seed_clean_staging(con, frequency)

## Build full dataset grid ----
end_week <- last_full_isoweek()  # R/period_anchor.R
full_period_range <- get_period_range("weekly", 2015, 35,
                                      end_week$year, end_week$week)
full_dt <- expand.grid(
  location_id = loc_table[level == max(level)]$location_id,
  period = full_period_range
)

## Identify indicators for imputation ----
tx_codes <- grep("tx", indicator_table[frequency == "weekly"]$code_name, value = TRUE)
stock_codes <- grep("stock", indicator_table[frequency == "weekly"]$code_name, value = TRUE)
dont_impute_codes <- unique(c("deaths", tx_codes, stock_codes))
codes <- setdiff(
  unique(indicator_table[frequency == "weekly"]$code_name),
  dont_impute_codes
)

# Execute imputation — process one indicator at a time to limit memory ----
total_imputed_rows <- 0L
total_clean_rows <- 0L

for (idx in seq_along(codes)) {
  c <- codes[idx]
  message(sprintf("Processing %s (%d/%d)", c, idx, length(codes)))

  ## Read indicator-specific data from BigQuery
  dataElement_ids <- indicator_table[code_name == c & frequency == "weekly"]$dhis_id
  c_dt <- bq_get_data(con, frequency, id_list = list(
    dataElement = dataElement_ids,
    period = full_period_range
  ))
  setnames(c_dt, "orgUnit", "location_id")

  ## Merge with full grid
  c_dt <- merge(c_dt, full_dt, by = c("location_id", "period"), all.y = TRUE)
  c_dt <- merge(c_dt, make_week_map(), by = "period")

  ## Impute per facility
  out_c_dt <- rbindlist(lapply(unique(c_dt$location_id), function(l) {
    loc_c_dt <- c_dt[location_id == l]
    if (sum(!is.na(loc_c_dt$value)) / nrow(loc_c_dt) >= completeness_threshold) {
      impute_dt <- outlier_and_impute(loc_c_dt, freq = freq)
      return(impute_dt)
    } else {
      non_impute_dt <- loc_c_dt[, .(location_id, date_mid, period, value)]
      return(non_impute_dt)
    }
  }), fill = TRUE)
  out_c_dt[, code_name := c]
  rm(c_dt); gc()

  ## Write imputed data for this indicator
  out_c_dt <- merge(out_c_dt, loc_table[, .(location_id, level)], by = "location_id")
  bq_write_imputed_data(out_c_dt, con, stage_frequency, append_mode = staging_seeded || idx > 1L)
  total_imputed_rows <- total_imputed_rows + nrow(out_c_dt)

  ## Aggregate to parent levels and write
  subcounty_dt <- agg_to_parent(out_c_dt)
  rm(out_c_dt); gc()
  dlg_dt <- agg_to_parent(subcounty_dt)
  district_dt <- agg_to_parent(dlg_dt)
  region_dt <- agg_to_parent(district_dt)
  nat_dt <- agg_to_parent(region_dt)

  agg_dt <- rbindlist(list(subcounty_dt, dlg_dt, district_dt, region_dt, nat_dt))
  rm(subcounty_dt, dlg_dt, district_dt, region_dt, nat_dt); gc()
  bq_write_clean_data(agg_dt, con, stage_frequency, append_mode = staging_seeded || idx > 1L)
  total_clean_rows <- total_clean_rows + nrow(agg_dt)
  rm(agg_dt); gc()
}

## Add non-imputed data (append after imputed indicators) ----
non_imputed_dt <- bq_get_data(con, frequency, id_list = list(
  dataElement = indicator_table[code_name %in% dont_impute_codes]$dhis_id,
  period = full_period_range
))
non_imputed_dt <- make_human_readable(non_imputed_dt)

## Aggregate non-imputed and append
non_imp_out <- merge(non_imputed_dt, loc_table[, .(location_id, level)], by = "location_id")
# agg_to_parent expects an imputed_value column. For codes that bypass
# imputation we set it equal to value.
if (!"imputed_value" %in% names(non_imp_out)) {
  non_imp_out[, imputed_value := value]
}
bq_write_imputed_data(non_imp_out, con, stage_frequency, append_mode = TRUE)
total_imputed_rows <- total_imputed_rows + nrow(non_imp_out)

subcounty_dt <- agg_to_parent(non_imp_out)
rm(non_imp_out, non_imputed_dt); gc()
dlg_dt <- agg_to_parent(subcounty_dt)
district_dt <- agg_to_parent(dlg_dt)
region_dt <- agg_to_parent(district_dt)
nat_dt <- agg_to_parent(region_dt)

agg_dt <- rbindlist(list(subcounty_dt, dlg_dt, district_dt, region_dt, nat_dt))
rm(subcounty_dt, dlg_dt, district_dt, region_dt, nat_dt); gc()
bq_write_clean_data(agg_dt, con, stage_frequency, append_mode = TRUE)
total_clean_rows <- total_clean_rows + nrow(agg_dt)
rm(agg_dt); gc()

promote_clean_staging(con, frequency)
inconsistency(con = con, frequency = frequency)  # R/inconsistency.R: flags, no corrections
bq_append_clean_run_metadata(
  clean_run_record(frequency, raw_version_read, run_started,
                   total_clean_rows, total_imputed_rows),
  con)  # R/run_metadata.R
DBI::dbDisconnect(con)
message("Weekly clean/aggregate complete. Wrote ", total_clean_rows, " clean rows and ",
        total_imputed_rows, " imputed facility rows to BigQuery.")
