####
# Multi-page PDF of raw, imputed, and outlier-flagged facility-level time
# series for one district (default: Tororo District, conf_malaria, monthly).
# Same panels as R/plot_facility_data(), scoped to one district and read
# straight from BigQuery. Produces Additional file 2 of the facility-data
# paper (11 x 8.5 in), with facilities numbered rather than named.
#
# Usage:
#   Rscript scripts/plot_facility_pdf_district.R \
#     [--out figures/facility_data_tororo_conf_malaria.pdf] \
#     [--district "Tororo District"] [--code conf_malaria]
#
# Picks up default BigQuery credentials, or falls back to
# outbreak/outbreak_detection/sa-key.json if present.
####

suppressPackageStartupMessages({
  library(ramptools)
  library(data.table)
  library(ggplot2)
  library(ggforce)
  library(DBI)
  library(bigrquery)
})

args <- commandArgs(trailingOnly = TRUE)
get_arg <- function(flag, default = NULL) {
  i <- which(args == flag)
  if (length(i) == 1L && i < length(args)) args[i + 1L] else default
}
# NB: don't name this variable after a loc_table column (e.g. district_name);
# data.table would resolve it as the column and silently filter to zero rows.
target_district <- get_arg("--district", "Tororo District")
element         <- get_arg("--code", "conf_malaria")
frequency       <- "monthly"
pdf_path        <- get_arg("--out", "figures/facility_data_tororo_conf_malaria.pdf")

## --- Auth -------------------------------------------------------------
sa_candidates <- c(
  "../outbreak/outbreak_detection/sa-key.json",
  "../../outbreak/outbreak_detection/sa-key.json",
  "outbreak/outbreak_detection/sa-key.json"
)
sa_key <- sa_candidates[file.exists(sa_candidates)][1]
if (!is.na(sa_key)) bigrquery::bq_auth(path = sa_key)

loc_table <- as.data.table(ramptools::loc_table)
indicator_table <- as.data.table(ramptools::indicator_table)

district_row <- loc_table[level == 3 & location_name == target_district]
if (nrow(district_row) != 1L) {
  stop(sprintf("Could not resolve district '%s' (got %d rows).",
               target_district, nrow(district_row)))
}
district_id <- district_row$location_id

# Facilities = max-level locations whose path_to_top_parent contains the
# district id (region 2 > district 3 > DLG 4 > subcounty 5 > facility 6).
fac_level <- max(loc_table$level)
descendants <- loc_table[
  level == fac_level & grepl(district_id, path_to_top_parent, fixed = TRUE)
]
if (nrow(descendants) == 0L) {
  stop(sprintf("No level-%d facilities found under %s.",
               fac_level, target_district))
}
facility_ids <- descendants$location_id
message(sprintf("%s: %d facilities at level %d.",
                target_district, length(facility_ids), fac_level))

## --- Pull facility-level imputed data ---------------------------------
con <- bq_connect()
on.exit(try(DBI::dbDisconnect(con), silent = TRUE), add = TRUE)

table_name <- sprintf("imputed_%s_facility_data", frequency)
fac_id_quoted <- paste0("'", facility_ids, "'", collapse = ",")
sql <- sprintf(
  "SELECT location_id, period, value, imputed_value, is_outlier, code_name
   FROM `%s`
   WHERE code_name = '%s' AND location_id IN (%s)",
  table_name, element, fac_id_quoted)
dt <- as.data.table(DBI::dbGetQuery(con, sql))
message(sprintf("Got %d rows.", nrow(dt)))
if (nrow(dt) == 0L) stop("Query returned no rows.")

dt[, date := as.Date(paste0(substr(period, 1, 4), "-",
                            substr(period, 5, 6), "-15"))]

## --- Facility labels ---------------------------------------------------
# Facilities are numbered, not named (numbered in alphabetical order of their
# DHIS2 names; subcounty names are left out, since a subcounty with one
# facility would identify it).
key <- loc_table[location_id %in% unique(dt$location_id), .(location_id, location_name)]
setorder(key, location_name)
key[, plot_name := factor(paste("Facility", seq_len(.N)),
                          levels = paste("Facility", seq_len(.N)))]
dt <- merge(dt, key[, .(location_id, plot_name)], by = "location_id")
setnames(dt, "is_outlier", "outlier")

na_dt      <- dt[is.na(value)]
outlier_dt <- dt[outlier == 1]

display_name <- indicator_table[code_name == element]$display_name[1]
if (length(display_name) == 0 || is.na(display_name) || display_name == "") {
  display_name <- element
}

## --- PDF --------------------------------------------------------------
dir.create(dirname(pdf_path), recursive = TRUE, showWarnings = FALSE)
pdf(pdf_path, width = 11, height = 8.5)

# Page 1: title + summary
plot.new()
text(0.5, 0.82, target_district, cex = 2.6, font = 2)
text(0.5, 0.70, sprintf("Facility-level %s — %s", display_name, frequency),
     cex = 1.3)
text(0.5, 0.58, sprintf("%d facilities", length(facility_ids)), cex = 1.1)
text(0.5, 0.50, sprintf("Date range: %s to %s",
                        format(min(dt$date), "%Y-%m"),
                        format(max(dt$date), "%Y-%m")), cex = 1.1)
text(0.5, 0.36, sprintf("Potential outliers: %d", nrow(outlier_dt)),
     cex = 1.3, font = 2)
text(0.5, 0.28, sprintf("Missing reports: %d", nrow(na_dt)),
     cex = 1.3, font = 2)
text(0.5, 0.12,
     paste0("Black points: raw value  |  Blue line: imputed value  |  ",
            "Red shade: outlier  |  Grey shade: missing"),
     cex = 0.85)

# Page 2: district aggregate + facility lines
agg_dt <- dt[, .(value         = sum(value,         na.rm = TRUE),
                 imputed_value = sum(imputed_value, na.rm = TRUE)),
             by = date]
gg <- ggplot() +
  geom_line(data = agg_dt, aes(x = date, y = imputed_value),
            linewidth = 1.4, colour = "#1f77b4") +
  geom_line(data = agg_dt, aes(x = date, y = value),
            linewidth = 1.0, colour = "#222222") +
  geom_line(data = dt,
            aes(x = date, y = imputed_value, group = location_id),
            alpha = 0.15, colour = "#1f77b4") +
  ggtitle(sprintf("%s — district aggregate (sum of facility imputed value)",
                  target_district),
          subtitle = "Black = sum of raw values | Blue = sum of imputed values | thin lines = facilities") +
  expand_limits(y = 0) +
  theme_classic(base_size = 13) +
  xlab("Date") +
  ylab(display_name)
print(gg)

# Pages 3+: paginated facility panels (12 per page)
n_facilities <- uniqueN(dt$location_id)
n_pages <- ceiling(n_facilities / 12)
for (i in seq_len(n_pages)) {
  gg <- ggplot(dt, aes(x = date, y = value)) +
    geom_rect(data = na_dt,
              aes(xmin = date - 14, xmax = date + 14,
                  ymin = -Inf, ymax = Inf),
              alpha = 0.20, fill = "grey40", inherit.aes = FALSE) +
    geom_rect(data = outlier_dt,
              aes(xmin = date - 14, xmax = date + 14,
                  ymin = -Inf, ymax = Inf),
              alpha = 0.25, fill = "red", inherit.aes = FALSE) +
    geom_point(size = 0.8) +
    geom_line(aes(y = imputed_value), colour = "#1f77b4", linewidth = 0.8) +
    facet_wrap_paginate(~ plot_name, ncol = 3, nrow = 4,
                        scales = "free_y", page = i) +
    ggtitle(sprintf("%s — page %d / %d", target_district, i, n_pages)) +
    expand_limits(y = 0) +
    theme_classic(base_size = 9) +
    theme(strip.text = element_text(size = 7),
          plot.title = element_text(face = "bold")) +
    xlab("Date") + ylab(display_name)
  print(gg)
}

dev.off()
message(sprintf("PDF written to: %s (%d facility pages)", pdf_path, n_pages))
