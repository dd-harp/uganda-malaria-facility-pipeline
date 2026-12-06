####
# Clean, Impute, and Aggregate Monthly DHIS Data — BigQuery version
#
# Reads raw data from BigQuery, applies outlier detection and imputation,
# aggregates to administrative regions, and writes clean data back to BigQuery.
#
# Designed to run as a Cloud Run Job after cloud_update_monthly.R.
# Processes indicators one at a time and writes incrementally to avoid OOM
# (mirrors the weekly clean script).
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
frequency <- "monthly"
completeness_threshold <- 0.5
freq <- 12  # Time series frequency for monthly data

# Writes go to staging tables, promoted to the live tables only after every
# indicator is written (R/bq_staging.R), so a run that dies part-way leaves
# the live tables intact.
stage_frequency <- clean_staging_frequency(frequency)

## Connect to BigQuery ----
con <- bq_connect()
run_started <- Sys.time()
raw_version_read <- bq_get_latest_version(con, frequency)  # recorded in clean_run_metadata
end_month <- last_raw_month(con)  # grid ends at the last downloaded month (R/period_anchor.R)

## Seed staging with the live schemas so every write can append ----
staging_seeded <- seed_clean_staging(con, frequency)

## Identify indicators for imputation ----
codes <- c("conf_malaria", "ip_conf_cases", "tests", "susp_malaria", "opd_new")
dont_impute_codes <- setdiff(
  unique(indicator_table[frequency == "monthly"]$code_name),
  codes
)

# Execute imputation — process one indicator at a time to limit memory ----
total_imputed_rows <- 0L
total_clean_rows <- 0L

for (idx in seq_along(codes)) {
  c <- codes[idx]
  message(sprintf("Processing %s (%d/%d)", c, idx, length(codes)))

  ## Build full dataset grid for this indicator's period range
  if (c %in% c("susp_malaria", "opd_new")) {
    full_period_range <- get_period_range("monthly", 2020, 1,
                                          end_month$year, end_month$month)
  } else {
    full_period_range <- get_period_range("monthly", 2015, 6,
                                          end_month$year, end_month$month)
  }
  full_dt <- expand.grid(
    location_id = loc_table[level == max(level)]$location_id,
    period = full_period_range
  )

  ## Read indicator-specific data from BigQuery
  if (c == "tests") {
    dataElement_ids <- indicator_table[
      code_name %in% c("rdt_tested", "micro_tested") & frequency == "monthly"
    ]$dhis_id
  } else {
    dataElement_ids <- indicator_table[
      code_name == c & frequency == "monthly"
    ]$dhis_id
  }

  c_dt <- bq_get_data(con, frequency, id_list = list(
    dataElement = dataElement_ids,
    period = full_period_range
  ))

  if (c == "tests") {
    setnames(c_dt, "dataElement", "dhis_id")
    c_dt <- merge(c_dt, indicator_table[, .(dhis_id, code_name)])
    cast_dt <- dcast(c_dt, orgUnit + period ~ code_name, value.var = "value")
    cast_dt[rdt_tested > 0 & is.na(micro_tested), micro_tested := 0]
    cast_dt[, value := rdt_tested + micro_tested]
    c_dt <- cast_dt[, .(orgUnit, period, value)]
  }
  setnames(c_dt, "orgUnit", "location_id")

  ## Merge with full grid
  c_dt <- merge(c_dt, full_dt, by = c("location_id", "period"), all.y = TRUE)
  c_dt <- merge(c_dt, make_month_map(), by = "period")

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

  ## Write imputed data for this indicator (first call overwrites)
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
full_period_range <- get_period_range("monthly", 2015, 6,
                                      end_month$year, end_month$month)
non_imputed_dt <- bq_get_data(con, frequency, id_list = list(
  dataElement = indicator_table[code_name %in% dont_impute_codes]$dhis_id,
  period = full_period_range
))
non_imputed_dt <- make_human_readable(non_imputed_dt)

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
message("Monthly clean/aggregate complete. Wrote ", total_clean_rows,
        " clean rows and ", total_imputed_rows, " imputed facility rows to BigQuery.")
