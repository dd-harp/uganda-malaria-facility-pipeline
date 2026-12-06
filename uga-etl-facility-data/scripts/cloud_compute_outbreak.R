####
# Compute Outbreak Indices and Write to BigQuery
#
# Reads clean monthly + weekly data from BigQuery, computes four outbreak
# methods per district, and writes the result to the `outbreak_data`
# table so the Shiny app can read it directly without heavy computation.
#
# Output schema (long format, overwritten on each run):
#   date DATE, code_name STRING, name STRING, frequency STRING,
#   method STRING, value FLOAT64, threshold FLOAT64,
#   Year INT64, Month STRING
#
# Methods:
#   ramp      — b_60 / b_0 (short-term smooth / seasonally-adjusted baseline)
#   who_p75   — imputed_value / 75th percentile within same period-of-year
#   mean_2sd  — imputed_value / (mean + 2*sd) within same period-of-year
#   mean_1sd  — imputed_value / (mean +   sd) within same period-of-year
####

library(ramptools)
library(data.table)
library(lubridate)

# -- Helpers ------------------------------------------------------------------

gen_smooths <- function(dt, bandwidths) {
  rbindlist(lapply(bandwidths, function(i) {
    copy_dt <- copy(dt)
    copy_dt[, value := as.numeric(value)]
    # ksmooth returns $y in sorted-x order; assignment writes row-for-row.
    # Sort within each group so the smooth column aligns with its dates.
    setorder(copy_dt, location_name, code_name, date)
    if (i == 0) {
      copy_dt[, smooth := median(value), by = .(location_name, code_name)]
    } else {
      copy_dt[, smooth := ksmooth(date, value, kernel = "normal",
                                  x.points = date, bandwidth = i)$y,
              by = .(location_name, code_name)]
    }
    copy_dt[, bandwidth := paste0("b_", i)]
    copy_dt
  }))
}

compute_ramp <- function(input_dt, period_map, bandwidths = c(60, 100, 365, 0)) {
  d <- copy(input_dt)
  d[, period := as.character(period)]
  d <- merge(d, period_map, by = "period")
  d[, date := date_mid]
  setnames(d, "value", "raw_value")
  setnames(d, "imputed_value", "value")

  s <- gen_smooths(d, bandwidths)

  cast_dt <- dcast(s,
                   location_name + date + code_name + value ~ bandwidth,
                   value.var = "smooth")
  cast_dt[, monthly_to_year := b_100 / b_365]

  season_dt <- cast_dt[, .(monthly_to_year, location_name, date, code_name)]
  season_dt[, month := month(date)]
  season_dt <- season_dt[, .(median = median(monthly_to_year, na.rm = TRUE)),
                         by = .(location_name, code_name, month)]
  # `by` returns rows in first-appearance order of `month`, not 1→12.
  # Sort before ksmooth so the smooth aligns with the months it claims.
  setorder(season_dt, location_name, code_name, month)
  season_dt[, smooth := ksmooth(month, median, kernel = "normal",
                                x.points = month, bandwidth = 3)$y,
            by = .(location_name, code_name)]

  s[, month := month(date)]
  s <- merge(
    s,
    season_dt[, .(location_name, code_name, month, rel_seasonality = smooth)],
    by = c("location_name", "code_name", "month"))
  s[bandwidth == "b_0", smooth := smooth * rel_seasonality]

  dt <- dcast(s, location_name + code_name + date + value ~ bandwidth,
              value.var = "smooth")
  dt[, excess_rel_baseline := b_60 / b_0]
  # `obs` = imputed observation (case count). `threshold` = b_0 (seasonal
  # baseline in case-count units); the app multiplies by the user's
  # severity slider when drawing the threshold line.
  dt[, .(date, code_name, name = location_name,
         obs = value, value = excess_rel_baseline, threshold = b_0)]
}

compute_period_method <- function(input_dt, period_map, period_of_year,
                                  threshold_fn) {
  d <- copy(input_dt)
  d[, period := as.character(period)]
  d <- merge(d, period_map, by = "period")
  d[, date := date_mid]
  d[, obs := as.numeric(imputed_value)]
  d[, poy := period_of_year(date)]

  thr <- d[, .(threshold = threshold_fn(obs)),
           by = .(location_name, code_name, poy)]
  d <- merge(d, thr, by = c("location_name", "code_name", "poy"))
  d[, value := obs / threshold]
  d[!is.finite(value), value := NA_real_]
  d[, .(date, code_name, name = location_name, obs, value, threshold)]
}

add_combined <- function(dt) {
  if (uniqueN(dt$code_name) <= 1) {
    combined <- copy(dt)
    combined[, code_name := "combined"]
  } else {
    by_cols <- setdiff(names(dt),
                       c("code_name", "obs", "value", "threshold"))
    combined <- dt[, .(obs       = mean(obs,       na.rm = TRUE),
                       value     = mean(value,     na.rm = TRUE),
                       threshold = mean(threshold, na.rm = TRUE)),
                   by = by_cols]
    combined[, code_name := "combined"]
  }
  rbind(dt, combined, fill = TRUE)
}

compute_all_methods <- function(input_dt, frequency_label) {
  if (frequency_label == "monthly") {
    period_map <- make_month_map()
    period_of_year <- function(d) month(d)
  } else {
    period_map <- make_week_map()
    period_of_year <- function(d) isoweek(d)
  }

  ramp_dt <- compute_ramp(input_dt, period_map)
  ramp_dt[, method := "ramp"]

  p75_dt <- compute_period_method(input_dt, period_map, period_of_year,
                                  function(x) as.numeric(quantile(x, 0.75, na.rm = TRUE)))
  p75_dt[, method := "who_p75"]

  s2_dt <- compute_period_method(input_dt, period_map, period_of_year,
                                 function(x) mean(x, na.rm = TRUE) + 2 * sd(x, na.rm = TRUE))
  s2_dt[, method := "mean_2sd"]

  s1_dt <- compute_period_method(input_dt, period_map, period_of_year,
                                 function(x) mean(x, na.rm = TRUE) + sd(x, na.rm = TRUE))
  s1_dt[, method := "mean_1sd"]

  out <- rbind(ramp_dt, p75_dt, s2_dt, s1_dt, fill = TRUE)
  out <- add_combined(out)
  out[, frequency := frequency_label]
  out[, Year := year(date)]
  out[, Month := as.character(month(date, label = TRUE))]
  out[Year >= 2017]
}

# -- Main ---------------------------------------------------------------------

con <- bq_connect()
on.exit(DBI::dbDisconnect(con))

message("Reading clean monthly data from BigQuery...")
monthly_input <- bq_get_clean_data(
  con = con, frequency = "monthly",
  code_names = c("conf_malaria", "ip_conf_cases"), levels = 3)
monthly_dt <- compute_all_methods(monthly_input, "monthly")

message("Reading clean weekly data from BigQuery...")
weekly_input <- bq_get_clean_data(
  con = con, frequency = "weekly",
  code_names = "cases", levels = 3)
weekly_input[code_name == "cases", code_name := "conf_malaria"]
weekly_dt <- compute_all_methods(weekly_input, "weekly")

outbreak_dt <- rbind(monthly_dt, weekly_dt, fill = TRUE)
outbreak_dt[, date := as.Date(date)]

# Column order matches the schema documented at the top of the file.
setcolorder(outbreak_dt, c("date", "code_name", "name", "frequency",
                           "method", "obs", "value", "threshold",
                           "Year", "Month"))

# Use explicit schema so BQ doesn't infer `threshold` as INT64 from the
# leading ramp rows (where threshold is constant 2.0).
fields <- bigrquery::as_bq_fields(list(
  bigrquery::bq_field("date",      "DATE"),
  bigrquery::bq_field("code_name", "STRING"),
  bigrquery::bq_field("name",      "STRING"),
  bigrquery::bq_field("frequency", "STRING"),
  bigrquery::bq_field("method",    "STRING"),
  bigrquery::bq_field("obs",       "FLOAT64"),
  bigrquery::bq_field("value",     "FLOAT64"),
  bigrquery::bq_field("threshold", "FLOAT64"),
  bigrquery::bq_field("Year",      "INT64"),
  bigrquery::bq_field("Month",     "STRING")
))

tbl <- bigrquery::bq_table(
  project = "uganda-malaria",
  dataset = "uga_facility_data",
  table   = "outbreak_data")
if (bigrquery::bq_table_exists(tbl)) bigrquery::bq_table_delete(tbl)

message(sprintf("Writing %d rows to outbreak_data...", nrow(outbreak_dt)))
bigrquery::bq_table_upload(tbl, outbreak_dt, fields = fields,
                           create_disposition = "CREATE_IF_NEEDED",
                           write_disposition  = "WRITE_TRUNCATE")

message("Outbreak computation complete.")
