outlier_and_impute <- function(loc_c_dt, freq, plot = F) {
  l <- unique(loc_c_dt$location_id)
  # Convert to time series data type
  y <- y1 <- ts(loc_c_dt$value, start = decimal_date(min(loc_c_dt$date_mid)), frequency = freq)
  
  # Execute initial outliering based on variance
  init_outlier_idx <- which(abs(y - median(y, na.rm = T)) > sd(y, na.rm = T) * 5)
  y1[init_outlier_idx] <- NA
  
  # Execute outliering _and_ imputation using forecast::tsclean
  y2 <- forecast::tsclean(y1)
  tsclean_outlier_idx <- which((y2 - y1) != 0) # Should be a better way to identify outliers, but this is what I came up with
  y2[y2 < 0] <- 0 # Choosing to set a floor of zero rather than imputing in log space
  
  # Build post-imputation dataset
  impute_dt <- data.table(location_id = l, date_mid = loc_c_dt$date_mid, 
                          value = as.numeric(y), imputed_value = as.numeric(y2),
                          period = loc_c_dt$period)
  impute_dt[, is_outlier := ifelse(
    .I %in% c(init_outlier_idx, tsclean_outlier_idx), 1, 0)]
  
  # Plots for assessing imputation during development
  if (plot) { 
    gg <- ggplot() +
      geom_rect(data = impute_dt[is.na(value)],
                aes(xmin = date_mid - 3, xmax = date_mid + 3, ymin = -Inf, ymax = Inf), alpha = 0.4) +
      geom_rect(data = impute_dt[!is.na(is_outlier)],
                aes(xmin = date_mid - 3, xmax = date_mid + 3, ymin = -Inf, ymax = Inf, fill = is_outlier), alpha = 0.4) +
      geom_line(data = impute_dt, aes(x = date_mid, y = imputed_value), color = "blue") +
      geom_line(data = impute_dt, aes(x = date_mid, y = value), na.rm = T) +
      geom_point(data = impute_dt[is_outlier == 1], aes(x = date_mid, y = value, color = is_outlier)) +
      theme_classic() + theme(legend.title = element_blank())
    print(gg)
  }
  return(impute_dt)
}
