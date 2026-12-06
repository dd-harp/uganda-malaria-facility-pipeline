####
# Extract-Transform-Load weekly DHIS Data
# Extract data from DHIS, label outliers and inconsistencies, impute
# missing values, and aggregate facility data to administrative regions
####

# Setup ----
rm(list = ls())
## Load dependencies ----
library(ramptools)
library(yaml)
library(lubridate)

# Arguments
completeness_threshold <- 0.5
dev <- F # Development Mode - if testing, set to true


## Orient to local machine ----
paths <- read_yaml("my_paths.yaml")

## Source functions ----
invisible(lapply(list.files("R", pattern = ".R", full.names = T), source))

## Arguments ----
frequency <- "monthly"

## Create paths ----
raw_db_root <- file.path(paths[["box_dir"]], "data", "dhis", frequency, "raw", "prod"
  )
raw_db_path <- file.path(raw_db_root, paste0("dhis_raw_", frequency, ".sqlite"))
  
if(!dev){
    clean_data_root <- file.path(
    paths[["box_dir"]], "data", "dhis", frequency, "clean", "prod"
  )
}
if(dev){
  clean_data_root <- file.path(
    paths[["box_dir"]], "data", "dhis", frequency, "clean", "dev"
  )
}
clean_data_dir <- get_output_dir(clean_data_root, "today")

## Construct metadata
metadata <- list(
  time = Sys.time(),
  user = Sys.info()[["user"]],
  raw_db_path = raw_db_path,
  clean_data_dir = clean_data_dir,
  commit = system("git rev-parse HEAD", intern=TRUE),
  branch = system("git branch --show-current", intern=TRUE)
)

## Outlier and impute while filtering on completeness
# Identify codes for imputation and skipping imputation
codes <- c("conf_malaria", "ip_conf_cases", "tests", "susp_malaria", "opd_new")
dont_impute_codes <- setdiff(
  unique(indicator_table[frequency == "monthly"]$code_name), 
  codes
)


# Define frequency used in generating time series object
if (frequency == "weekly") {
  freq <- 365.25 / 7
} else if (frequency == "monthly") {
  freq <- 12
}

# Execute imputation
imputed_dt <- rbindlist(lapply(codes, function(c) {
  print(paste0(which(codes == c), " / ", length(codes)))
  ## Build full dataset, one line for every combination of location_id and period
  if(c %in% c("susp_malaria", "opd_new")) {
    full_period_range <- get_period_range("monthly", 2020, 1, year(Sys.Date()),
                                          month(Sys.Date()) - 1)
  } else {
    full_period_range <- get_period_range("monthly", 2015, 6, year(Sys.Date()),
                                          month(Sys.Date()) - 1)
  }
  full_dt <- expand.grid(
    location_id = loc_table[level == max(level)]$location_id, 
    period = full_period_range
  )
  ## Read in code-specific data
  if(c == "tests") {
    dataElement_ids <- indicator_table[code_name %in% c("rdt_tested", "micro_tested") & frequency == "monthly"]$dhis_id
  } else {
    dataElement_ids <- indicator_table[code_name == c & frequency == "monthly"]$dhis_id
  }
  c_dt <- get_data(
    raw_db_path, 
    id_list = list(
      dataElement = dataElement_ids,
      period = full_period_range
    )
  )
  if (c == "tests") {
    setnames(c_dt, "dataElement", "dhis_id")
    c_dt <- merge(c_dt, indicator_table[, .(dhis_id, code_name)])
    # Impute zeros for LM when RDT non-zero
    cast_dt <- dcast(c_dt, orgUnit + period ~ code_name, value.var = "value")
    cast_dt[rdt_tested > 0 & is.na(micro_tested), micro_tested := 0]
    cast_dt[, value := rdt_tested + micro_tested]
    c_dt <- cast_dt[, .(orgUnit, period, value)]
  }
  setnames(c_dt, "orgUnit", "location_id")
  ## Make full
  c_dt <-  merge(c_dt, full_dt, by = c("location_id", "period"), all.y = T)
  c_dt <- merge(c_dt, make_month_map(), by = "period")
  out_c_dt <- rbindlist(lapply(unique(c_dt$location_id), function(l) {
    # For each facility
    loc_c_dt <- c_dt[location_id == l]
    # If facility has sufficient completeness, impute
    if(sum(!is.na(loc_c_dt$value)) / nrow(loc_c_dt) >= completeness_threshold) {
      # outlier_and_impute is sourced from R/outlier_and_impute.R
      impute_dt <- outlier_and_impute(loc_c_dt, freq = freq)
      return(impute_dt)
    } else { # Else attach without imputation
      non_impute_dt <- loc_c_dt[, .(location_id, date_mid, period, value)]
      return(non_impute_dt)
    }
  }), fill = T)
  out_c_dt[, code_name := c]
  return(out_c_dt)
}), fill = T)

## Add non imputed data
full_period_range <- get_period_range("monthly", 2015, 6, year(Sys.Date()),
                                      month(Sys.Date()) - 1)
non_imputed_dt <- get_data(
  raw_db_path,
  id_list = list(
    dataElement = indicator_table[code_name %in% dont_impute_codes]$dhis_id,
    period = full_period_range
  )
)
non_imputed_dt <- make_human_readable(non_imputed_dt)

# Combine
all_dt <- rbind(imputed_dt, non_imputed_dt, fill = T)

## Aggregate to various administrative regions and save ----
out_dt <- merge(all_dt, loc_table[, .(location_id, level)], by = "location_id")
subcounty_dt <- agg_to_parent(out_dt)
dlg_dt <- agg_to_parent(subcounty_dt)
district_dt <- agg_to_parent(dlg_dt)
region_dt <- agg_to_parent(district_dt)
nat_dt <- agg_to_parent(region_dt)

aggregate_dt <- rbindlist(list(subcounty_dt, dlg_dt, district_dt, region_dt, nat_dt))

## Imputed ----
write_yaml(as.yaml(metadata), file.path(clean_data_dir, "metadata.yml"))
write_yaml(as.yaml(metadata), file.path(clean_data_root, "metadata.yml"))

# Save best imputed facility data only to root
write.csv(out_dt, file.path(clean_data_root,"imputed_facility_data.csv"), row.names = F)

# Save clean aggregate data to root and to version directory
write.csv(aggregate_dt, file.path(clean_data_dir,"clean_data.csv"), row.names = F)
write.csv(aggregate_dt, file.path(clean_data_root,"clean_data.csv"), row.names = F)

# TODO: Generate outlier report

### Plot imputed facility data against the raw data ----
element <- "conf_malaria"

all_dt[, location_name := NULL]
dt <- merge(all_dt[code_name == element], loc_table[, .(location_id, location_name, parent_id)], by = "location_id")
parent_dt <- loc_table[, .(location_id, location_name)]
setnames(parent_dt, c("location_id", "location_name"), c("parent_id", "parent_name"))
dt <- merge(dt, parent_dt, by = "parent_id")
dt[, plot_name := paste(parent_name, location_name, sep = "\n")]

# Plot imputed time-series against raw data for each facility
pdf(file.path(clean_data_dir, "imputed_facility_data.pdf"), width = 15, height = 8)
for (d in unique(loc_table[level == 3][order(location_name)]$location_id)) {
  if(loc_table[location_id == d]$location_name %in% c("Kampala District", "Wakiso District")) next
  print(loc_table[location_id == d]$location_name)
  dlg_list <- unique(loc_table[parent_id==d]$location_id) #get DLG(s) within district
  p_list <- loc_table[parent_id %in% dlg_list]$location_id #get subcounties in district
  plot_dt <- dt[parent_id %in% p_list]
  na_dt <- plot_dt[is.na(value)]
  outlier_dt <- plot_dt[is_outlier == 1]
  
  plot(0:10, type = "n", xaxt="n", yaxt="n", bty="n", xlab = "", ylab = "")
  text(5.5, 8, loc_table[location_id == d]$location_name, cex = 4)
  text(5.5, 4, paste0("Potential outliers: ", nrow(outlier_dt)), cex = 2)
  text(5.5, 3, paste0("Missing reports: ", nrow(na_dt)), cex = 2)
  
  d_dt <- plot_dt[, .(value = sum(value, na.rm = T), imputed_value = sum(imputed_value, na.rm = T)), by = date_mid]
  gg <- ggplot() +
    geom_line(data = d_dt, aes(x = date_mid, y = value), size = 1.5) +
    geom_line(data = d_dt, aes(x = date_mid, y = imputed_value), size = 1.5, color = 'blue') +
    geom_line(data = plot_dt, aes(x = date_mid, y = value, group = location_id), alpha = 0.3) +
    ggtitle(loc_table[location_id == d]$location_name) +
    expand_limits(y = 0) +
    theme_classic() +
    xlab("Date") + ylab(unique(indicator_table[code_name == element]$display_name))
  print(gg)
  
  for(i in 1:(ceiling(length(unique(plot_dt$location_id)) / 16))) {
    gg <- ggplot() + 
      geom_rect(data = plot_dt[is.na(value)], 
                aes(xmin = date_mid - 15, xmax = date_mid + 15, ymin = -Inf, ymax = Inf), alpha = 0.4) +
      geom_rect(data = plot_dt[is_outlier == 1], 
                aes(xmin = date_mid - 15, xmax = date_mid + 15, ymin = -Inf, ymax = Inf), alpha = 0.4, fill ="red") +
      geom_line(data = plot_dt, aes(x = date_mid, y = imputed_value), color = "blue") + 
      geom_line(data = plot_dt, aes(x = date_mid, y = value), na.rm = T) + 
      geom_point(data = plot_dt[is_outlier == 1], aes(x = date_mid, y = value), color = "red", size = 0.8) +
      
      facet_wrap_paginate(.~plot_name, ncol = 4, nrow = 4, scales = "free_y", page = i) +
      ggtitle(loc_table[location_id == d]$location_name) +
      expand_limits(y = 0) +
      theme_classic() +
      theme(legend.position = "bottom") +
      xlab("Date") + ylab(unique(indicator_table[code_name == element]$display_name)) 
    print(gg)
  }
}
dev.off()
