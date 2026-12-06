####
# Plot DHIS2 Monthly Data Completeness
#
# Four-panel figure characterising health facility reporting completeness:
#   A. Example facility-indicator time series. The reporting window
#      (first to last report) is partitioned into pre-first-report
#      (purple), inter-report gaps (grey), and post-last-report (blue).
#      Reported values are dots; outliers (per imputed_monthly_facility_data)
#      are highlighted in red.
#   B. CDF of timing of first report across facilities.
#   C. CDF of timing of last report across facilities.
#   D. CDF of full-grid reporting completeness across facility-indicator
#      pairs for the five cleaned indicators: months reported / months in
#      the cleaning grid (2015-06, or 2020-01 for susp_malaria and opd_new,
#      to the latest month). This is the ratio the clean pipeline tests
#      against its 50% exclusion threshold
#      (scripts/cloud_clean_aggregate_monthly.R), marked on the panel.
#
# Usage:
#   Rscript scripts/plot_data_completeness.R \
#     [--out data_completeness.pdf] \
#     [--example-loc <location_id>] \
#     [--example-code <code_name>]
#
# Reads from BigQuery (`uganda-malaria.uga_facility_data`). Picks up
# default credentials, or falls back to outbreak/outbreak_detection/sa-key.json
# if present.
####

suppressMessages({
  library(ramptools)
  library(data.table)
  library(ggplot2)
  library(lubridate)
  library(patchwork)
  library(scales)
  library(bigrquery)
})

# ---- Arg parsing -----------------------------------------------------------
args <- commandArgs(trailingOnly = TRUE)
get_arg <- function(flag, default = NULL) {
  i <- which(args == flag)
  if (length(i) == 1L && i < length(args)) args[i + 1L] else default
}
out_path        <- get_arg("--out", "figures/data_completeness.pdf")
# Facility names are not approved for publication: the paper's panel A facility
# is chosen by DHIS2 id and titled with --example-display, never by its name.
example_loc     <- get_arg("--example-loc", NULL)  # NULL: chosen automatically; facilities are not named in outputs
example_name    <- get_arg("--example-name", NULL)
example_display <- get_arg("--example-display", "Facility A")
example_code    <- get_arg("--example-code", "conf_malaria")
# Friendly label shown in panel A. Falls back to example_code.
code_label_map <- c(
  conf_malaria  = "Confirmed malaria cases",
  ip_conf_cases = "Malaria admissions",
  tests         = "Malaria tests",
  susp_malaria  = "Suspected malaria",
  opd_new       = "OPD new visits"
)
example_label   <- get_arg(
  "--example-label",
  if (example_code %in% names(code_label_map))
    code_label_map[[example_code]] else example_code)

# ---- BigQuery auth ---------------------------------------------------------
sa_candidates <- c(
  "../outbreak/outbreak_detection/sa-key.json",
  "../../outbreak/outbreak_detection/sa-key.json",
  "outbreak/outbreak_detection/sa-key.json"
)
sa_key <- sa_candidates[file.exists(sa_candidates)][1]
if (!is.na(sa_key)) {
  message("Authenticating to BigQuery with ", sa_key)
  bigrquery::bq_auth(path = sa_key)
}

con <- bq_connect()
on.exit(DBI::dbDisconnect(con), add = TRUE)

# ---- Period helpers --------------------------------------------------------
# YYYYMM (int) → integer month index (year*12 + month-1) for arithmetic.
ym_index <- function(period) {
  p <- as.integer(period)
  (p %/% 100L) * 12L + (p %% 100L) - 1L
}
# YYYYMM → date (mid-month).
ym_date <- function(period) {
  p <- as.integer(period)
  as.Date(sprintf("%04d-%02d-15", p %/% 100L, p %% 100L))
}

# ---- Pull per-facility-indicator stats from BigQuery -----------------------
# Per (location_id, code_name) we need: first/last reporting periods (where
# value is non-null in the raw data), count of reports, and the number of
# months in the inclusive first→last window.
message("Querying per-facility-indicator stats...")
stats_sql <- "
WITH per AS (
  SELECT
    location_id,
    code_name,
    period,
    value
  FROM `uga_facility_data.imputed_monthly_facility_data`
),
agg AS (
  SELECT
    location_id,
    code_name,
    MIN(IF(value IS NOT NULL, period, NULL)) AS first_p,
    MAX(IF(value IS NOT NULL, period, NULL)) AS last_p,
    COUNTIF(value IS NOT NULL) AS n_reports
  FROM per
  GROUP BY location_id, code_name
)
SELECT
  location_id, code_name, first_p, last_p, n_reports
FROM agg
WHERE first_p IS NOT NULL
"
stats <- as.data.table(DBI::dbGetQuery(con, stats_sql))

stats[, first_idx := ym_index(first_p)]
stats[, last_idx  := ym_index(last_p)]
stats[, n_window  := last_idx - first_idx + 1L]
stats[, completeness := pmin(1, n_reports / pmax(n_window, 1L))]

# Full-grid completeness, matching the exclusion rule in
# scripts/cloud_clean_aggregate_monthly.R: share of months reported over the
# whole cleaning grid, which starts 2015-06 (2020-01 for susp_malaria and
# opd_new) and ends at the latest month in the data.
cleaned_codes <- c("conf_malaria", "ip_conf_cases", "tests",
                   "susp_malaria", "opd_new")
completeness_threshold <- 0.5
grid_end_idx <- ym_index(stats[code_name %in% cleaned_codes, max(last_p)])
grid <- stats[code_name %in% cleaned_codes]
grid[, grid_start_idx := ym_index(fifelse(
  code_name %in% c("susp_malaria", "opd_new"), 202001L, 201506L))]
grid[, n_grid := grid_end_idx - grid_start_idx + 1L]
grid[, completeness_grid := pmin(1, n_reports / n_grid)]
message(sprintf(
  "Full grid ends %s. Pairs below the %.0f%% full-grid rule: %s",
  stats[code_name %in% cleaned_codes, max(last_p)],
  100 * completeness_threshold,
  paste(grid[completeness_grid < completeness_threshold, .N,
             by = code_name][, sprintf("%s=%d", code_name, N)],
        collapse = ", ")))

# ---- Pick an example facility-indicator for panel A ------------------------
# Want a series with: pre-first-report gap, inter-report gaps, post-last-report
# gap, and ≥1 outlier. Filter, then pick a deterministic-but-non-degenerate
# example.
message("Selecting example facility-indicator for panel A...")
global_min <- stats[, min(first_p)]
global_max <- stats[, max(last_p)]

outlier_sql <- "
SELECT location_id, code_name, COUNT(*) AS n_outliers
FROM `uga_facility_data.imputed_monthly_facility_data`
WHERE is_outlier = 1
GROUP BY location_id, code_name
"
outliers <- as.data.table(DBI::dbGetQuery(con, outlier_sql))
stats <- merge(stats, outliers, by = c("location_id", "code_name"),
               all.x = TRUE)
stats[is.na(n_outliers), n_outliers := 0L]

if (is.null(example_loc) && !is.null(example_name)) {
  # Accept either the formal name ("<Name> Health Centre II") or the common
  # abbreviation ("<Name> HC II"). Expand the abbreviation before matching.
  search_name <- gsub("\\bHC\\b", "Health Centre", example_name)
  search_name <- gsub("\\bHosp\\b", "Hospital", search_name)
  matches <- loc_table[grepl(search_name, location_name,
                             ignore.case = TRUE, fixed = FALSE)]
  if (nrow(matches) == 1L) {
    example_loc <- matches$location_id
  } else if (nrow(matches) > 1L) {
    # Prefer rows that actually have data for the requested indicator.
    have_data <- intersect(matches$location_id,
                           stats[code_name == example_code, location_id])
    if (length(have_data) >= 1L) {
      example_loc <- have_data[1L]
    } else {
      example_loc <- matches$location_id[1L]
    }
  }
}

if (is.null(example_loc)) {
  candidates <- stats[
    code_name == example_code &
    first_p > global_min &
    last_p  < global_max &
    n_reports < n_window &
    n_outliers >= 2 &
    completeness > 0.5
  ]
  setorder(candidates, -n_outliers, -completeness)
  if (nrow(candidates) == 0) stop("No candidate facility for panel A.")
  example_loc <- candidates[1L, location_id]
}

# Friendly name (for the panel title); strips the long-form suffixes.
example_full_name <- loc_table[location_id == example_loc, location_name]
if (length(example_full_name) == 0L || is.na(example_full_name)) {
  example_pretty <- example_loc
} else {
  example_pretty <- example_full_name
  # "<Name> Health Centre II" -> "<Name> HC II", etc.
  example_pretty <- sub("Health Centre", "HC", example_pretty, fixed = TRUE)
  example_pretty <- sub("Hospital", "Hosp",     example_pretty, fixed = TRUE)
}
if (!is.null(example_display) && nzchar(example_display)) example_pretty <- example_display
message(sprintf("Using example: %s (%s) / %s [%s]",
                example_pretty, example_loc, example_code, example_label))

# ---- Pull the example facility's full series + outlier flags ---------------
example_sql <- sprintf("
SELECT period, value, imputed_value, is_outlier
FROM `uga_facility_data.imputed_monthly_facility_data`
WHERE location_id = '%s' AND code_name = '%s'
ORDER BY period
", example_loc, example_code)
ex <- as.data.table(DBI::dbGetQuery(con, example_sql))
if (nrow(ex) == 0) stop("Example series is empty.")

ex[, date := ym_date(period)]
ex[, reported := !is.na(value)]
ex_first <- min(ex[reported == TRUE, date])
ex_last  <- max(ex[reported == TRUE, date])

# Fill missing periods so the time axis is continuous (so background rects
# can colour the appropriate regions).
period_range <- seq(min(ex$date), max(ex$date), by = "month")
ex_full <- data.table(date = period_range)
ex <- merge(ex_full, ex, by = "date", all.x = TRUE)
ex[, segment := fcase(
  date < ex_first, "Pre-first report",
  date > ex_last,  "Post-last report",
  reported %in% c(NA, FALSE), "Inter-report gap",
  default = "Reported")]

segment_colors <- c(
  "Pre-first report" = "#7B3294",
  "Inter-report gap" = "#A6A6A6",
  "Post-last report" = "#2C7BB6",
  "Reported"         = "#222222")

# ---- Build panel A ---------------------------------------------------------
# Background colour blocks for missingness regions, then plot reported
# values; outliers (is_outlier=1) overplotted in red.
bg_dt <- ex[segment != "Reported"]
y_max <- max(ex$value, ex$imputed_value, na.rm = TRUE)
if (!is.finite(y_max)) y_max <- 1

panel_A <- ggplot() +
  geom_rect(data = bg_dt,
            aes(xmin = date - 15, xmax = date + 15,
                ymin = 0, ymax = y_max * 1.05,
                fill = segment),
            alpha = 0.25, colour = NA) +
  geom_line(data = ex[reported == TRUE],
            aes(x = date, y = value), colour = "#222222", linewidth = 0.4) +
  geom_point(data = ex[reported == TRUE & (is_outlier %in% c(0, NA))],
             aes(x = date, y = value), colour = "#222222", size = 1.3) +
  geom_point(data = ex[reported == TRUE & is_outlier == 1],
             aes(x = date, y = value, colour = "Outlier"), size = 2.2) +
  scale_fill_manual(values = segment_colors, name = NULL,
                    breaks = c("Pre-first report", "Inter-report gap",
                               "Post-last report")) +
  scale_colour_manual(values = c("Outlier" = "#D7191C"), name = NULL) +
  scale_x_date(date_breaks = "2 years", date_labels = "%Y") +
  labs(title = sprintf("A. %s (%s)", example_label, example_pretty),
       x = NULL, y = "Reported value") +
  coord_cartesian(ylim = c(0, y_max * 1.05), expand = FALSE) +
  theme_bw(base_size = 11) +
  theme(legend.position = "bottom",
        legend.box = "vertical",
        legend.margin = margin(0, 0, 0, 0),
        plot.title = element_text(face = "bold"))

# ---- Panel B: CDF of first-report date -------------------------------------
# One observation per facility (across all monthly indicators it ever
# reported): the earliest period it ever reported anything.
fac_first <- stats[, .(first_p = min(first_p, na.rm = TRUE)),
                   by = location_id]
fac_first[, date := ym_date(first_p)]
panel_B <- ggplot(fac_first, aes(x = date)) +
  stat_ecdf(geom = "step", linewidth = 0.8, colour = "#7B3294") +
  scale_x_date(date_breaks = "2 years", date_labels = "%Y") +
  scale_y_continuous(labels = percent_format(accuracy = 1)) +
  labs(title = "B. CDF of first-report timing (facility)",
       x = NULL,
       y = "Cumulative share of facilities") +
  theme_bw(base_size = 11) +
  theme(plot.title = element_text(face = "bold"))

# ---- Panel C: CDF of last-report date --------------------------------------
fac_last <- stats[, .(last_p = max(last_p, na.rm = TRUE)),
                  by = location_id]
fac_last[, date := ym_date(last_p)]
panel_C <- ggplot(fac_last, aes(x = date)) +
  stat_ecdf(geom = "step", linewidth = 0.8, colour = "#2C7BB6") +
  scale_x_date(date_breaks = "2 years", date_labels = "%Y") +
  scale_y_continuous(labels = percent_format(accuracy = 1)) +
  labs(title = "C. CDF of last-report timing (facility)",
       x = NULL,
       y = "Cumulative share of facilities") +
  theme_bw(base_size = 11) +
  theme(plot.title = element_text(face = "bold"))

# ---- Panel D: CDF of full-grid completeness ratio --------------------------
# One observation per facility × cleaned indicator. The vertical line marks
# the 50% threshold the clean pipeline applies to this same ratio.
panel_D <- ggplot(grid, aes(x = completeness_grid)) +
  stat_ecdf(geom = "step", linewidth = 0.8, colour = "#222222") +
  geom_vline(xintercept = 0.5, linetype = "dashed", colour = "#D7191C") +
  annotate("text", x = 0.5, y = 0.05, label = " 50% threshold",
           hjust = 0, colour = "#D7191C", size = 3.5) +
  scale_x_continuous(labels = percent_format(accuracy = 1),
                     limits = c(0, 1)) +
  scale_y_continuous(labels = percent_format(accuracy = 1)) +
  labs(title = "D. CDF of reporting completeness",
       subtitle = "facility-indicator pairs; months reported / months in full grid",
       x = "Reports / full-grid length",
       y = "Cumulative share of pairs") +
  theme_bw(base_size = 11) +
  theme(plot.title = element_text(face = "bold"))

# ---- Compose and save ------------------------------------------------------
fig <- (panel_A | panel_B) / (panel_C | panel_D) +
  plot_annotation(
    title = "Data completeness patterns in DHIS2 facility reporting (monthly)",
    theme = theme(plot.title = element_text(face = "bold", size = 13)))

dir.create(dirname(out_path), recursive = TRUE, showWarnings = FALSE)
# PDF avoids the headless-workstation libXt / cairo issues that bite png().
ggsave(out_path, fig, width = 12, height = 8, device = "pdf")
message("Wrote ", out_path)
