####
# Cloud Diagnostics — Generate Summary PDF and Upload to GCS
#
# Produces a diagnostic PDF with:
#   1. Title page with run metadata
#   2. National-level time series for key indicators (last 12 months/weeks)
#   3. Reporting completeness by district
#   4. Outlier summary
#
# Uploads the PDF to gs://uganda-malaria-diagnostics/
# Called by cloud_pipeline_monthly.R and cloud_pipeline_weekly.R
####

library(ramptools)
library(data.table)
library(ggplot2)
library(lubridate)

# Determine frequency from the environment (set by the update script)
freq_label <- if (exists("frequency")) frequency else "monthly"
run_time <- Sys.time()
date_stamp <- format(run_time, "%Y-%m-%d")

message("Generating ", freq_label, " diagnostics...")

## Connect to BigQuery ----
con <- bq_connect()

## --- 1. Check for new data flag ---
has_new_data <- tryCatch(
  trimws(readLines("/tmp/new_data_flag", warn = FALSE)) == "true",
  error = function(e) FALSE
)

## --- 2. Query latest version metadata ---
latest_ver <- bq_get_latest_version(con, freq_label)
ver_meta <- tryCatch(
  bq_get_version_metadata(con, freq_label, latest_ver),
  error = function(e) NULL
)

## --- 3. Read clean data (district level, last N periods) ---
n_recent <- if (freq_label == "monthly") 12 else 26
# Last 12 complete months / 52 complete ISO weeks (R/period_anchor.R)
if (freq_label == "monthly") {
  end_m <- last_full_month()
  end_period <- sprintf("%d%02d", end_m$year, end_m$month)
  recent_periods <- get_period_range("monthly",
    year(Sys.Date()) - 1, month(Sys.Date()), end_m$year, end_m$month)
} else {
  end_w <- last_full_isoweek()
  start_w <- iso_week_of(Sys.Date() - 7 * 52)
  recent_periods <- get_period_range("weekly",
    start_w$year, start_w$week, end_w$year, end_w$week)
}

## Key indicators to plot
key_codes <- if (freq_label == "monthly") {
  c("conf_malaria", "tests", "opd_new")
} else {
  c("cases", "opd", "suspected")
}

## --- 4. Read national-level clean data ---
clean_dt <- tryCatch({
  bq_get_clean_data(con, freq_label, code_names = key_codes, levels = 1)
}, error = function(e) {
  message("Could not read clean data: ", e$message)
  data.table()
})

## --- 5. Read district-level clean data for completeness ---
district_dt <- tryCatch({
  bq_get_clean_data(con, freq_label, code_names = key_codes[1], levels = 3)
}, error = function(e) {
  message("Could not read district data: ", e$message)
  data.table()
})

## --- 6. Read imputed facility data for outlier summary ---
outlier_summary <- tryCatch({
  imputed_dt <- bq_get_imputed_sample(con, freq_label, n = 500000)
  if (nrow(imputed_dt) > 0 && "is_outlier" %in% names(imputed_dt)) {
    imputed_dt[, .(
      n_total = .N,
      n_outlier = sum(is_outlier == 1, na.rm = TRUE),
      pct_outlier = round(100 * sum(is_outlier == 1, na.rm = TRUE) / .N, 2)
    ), by = code_name]
  } else {
    data.table(code_name = character(0), n_total = integer(0),
               n_outlier = integer(0), pct_outlier = numeric(0))
  }
}, error = function(e) {
  message("Could not read outlier data: ", e$message)
  data.table()
})

DBI::dbDisconnect(con)

## --- Generate PDF ---
pdf_file <- sprintf("/tmp/diagnostics_%s_%s.pdf", freq_label, date_stamp)
pdf(pdf_file, width = 11, height = 8.5)

## Page 1: Title / metadata ----
plot.new()
text(0.5, 0.85, sprintf("Uganda DHIS2 %s Pipeline", tools::toTitleCase(freq_label)),
     cex = 2.5, font = 2)
text(0.5, 0.72, sprintf("Diagnostic Report — %s", date_stamp), cex = 1.5)

info_lines <- c(
  sprintf("Run time: %s", format(run_time, "%Y-%m-%d %H:%M:%S UTC")),
  sprintf("New data appended: %s", ifelse(has_new_data, "Yes", "No")),
  sprintf("Latest raw version: %d", latest_ver)
)
if (!is.null(ver_meta) && nrow(ver_meta) > 0) {
  info_lines <- c(info_lines,
    sprintf("Periods covered: %s to %s", ver_meta$period_start[1], ver_meta$period_end[1]),
    sprintf("Timestamp: %s", ver_meta$timestamp[1])
  )
}
for (i in seq_along(info_lines)) {
  text(0.5, 0.55 - (i - 1) * 0.07, info_lines[i], cex = 1.1)
}

if (nrow(outlier_summary) > 0) {
  text(0.5, 0.20, "Outlier Summary (sampled facility data)", cex = 1.3, font = 2)
  header <- sprintf("%-20s %10s %10s %8s", "Indicator", "Total", "Outliers", "Pct")
  text(0.5, 0.14, header, cex = 0.9, family = "mono")
  for (j in seq_len(nrow(outlier_summary))) {
    row_text <- sprintf("%-20s %10s %10s %7s%%",
      outlier_summary$code_name[j],
      format(outlier_summary$n_total[j], big.mark = ","),
      format(outlier_summary$n_outlier[j], big.mark = ","),
      outlier_summary$pct_outlier[j]
    )
    text(0.5, 0.14 - j * 0.04, row_text, cex = 0.85, family = "mono")
  }
}

## Page 2+: National time series ----
if (nrow(clean_dt) > 0 && "period" %in% names(clean_dt)) {
  # Parse period to date
  clean_dt[, date := tryCatch({
    if (freq_label == "monthly") {
      as.Date(paste0(period, "01"), "%Y%m%d")
    } else {
      # Weekly: period like "2025W05"
      yr <- as.integer(substr(period, 1, 4))
      wk <- as.integer(sub(".*W", "", period))
      as.Date(paste(yr, wk, 1, sep = "-"), "%Y-%U-%u")
    }
  }, error = function(e) as.Date(NA))]

  for (code in key_codes) {
    plot_dt <- clean_dt[code_name == code]
    if (nrow(plot_dt) == 0) next

    display <- tryCatch(
      indicator_table[code_name == code]$display_name[1],
      error = function(e) code
    )

    gg <- ggplot(plot_dt, aes(x = date, y = value)) +
      geom_line(linewidth = 1.2, color = "#2c7fb8") +
      geom_point(size = 2, color = "#2c7fb8") +
      expand_limits(y = 0) +
      labs(
        title = sprintf("National %s — %s", display, tools::toTitleCase(freq_label)),
        subtitle = sprintf("Level 1 aggregate, last %d periods", n_recent),
        x = "Date", y = display
      ) +
      theme_minimal(base_size = 14) +
      theme(plot.title = element_text(face = "bold"))
    print(gg)
  }
}

## Page: District completeness heatmap ----
if (nrow(district_dt) > 0 && "period" %in% names(district_dt)) {
  district_dt[, date := tryCatch({
    if (freq_label == "monthly") as.Date(paste0(period, "01"), "%Y%m%d")
    else {
      yr <- as.integer(substr(period, 1, 4))
      wk <- as.integer(sub(".*W", "", period))
      as.Date(paste(yr, wk, 1, sep = "-"), "%Y-%U-%u")
    }
  }, error = function(e) as.Date(NA))]

  # bq_get_clean_data already returns location_name, no merge needed

  # Reporting: non-NA value = reported
  district_dt[, reported := as.integer(!is.na(value) & value > 0)]

  completeness <- district_dt[, .(
    pct_reported = round(100 * mean(reported, na.rm = TRUE), 1)
  ), by = .(location_name, date)]

  if (nrow(completeness) > 0) {
    gg <- ggplot(completeness, aes(x = date, y = reorder(location_name, pct_reported),
                                    fill = pct_reported)) +
      geom_tile() +
      scale_fill_gradient2(low = "#d73027", mid = "#fee08b", high = "#1a9850",
                            midpoint = 50, limits = c(0, 100),
                            name = "% Reported") +
      labs(
        title = sprintf("District Reporting Completeness — %s",
                         tools::toTitleCase(freq_label)),
        x = "Date", y = ""
      ) +
      theme_minimal(base_size = 10) +
      theme(axis.text.y = element_text(size = 6),
            plot.title = element_text(face = "bold"))
    print(gg)
  }
}

dev.off()
message("Diagnostic PDF saved to: ", pdf_file)

## --- Upload to GCS ---
bucket <- "uganda-malaria-diagnostics"
gcs_path <- sprintf("gs://%s/%s/%s", bucket, freq_label,
                     basename(pdf_file))

# Use gsutil (available in the container via gcloud SDK, or system call)
upload_cmd <- sprintf("gsutil cp %s %s", pdf_file, gcs_path)
upload_result <- tryCatch({
  system(upload_cmd, intern = TRUE, ignore.stderr = FALSE)
}, error = function(e) {
  message("GCS upload failed (gsutil not available): ", e$message)
  message("PDF is available locally at: ", pdf_file)
  NULL
})

if (!is.null(upload_result)) {
  message("Diagnostic PDF uploaded to: ", gcs_path)
}

message("Diagnostics complete.")
