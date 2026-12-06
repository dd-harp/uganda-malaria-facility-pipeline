library(ggforce)
plot_facility_data <- function(dt, element) {
  dt <- merge(dt[code_name == element], loc_table[, .(location_id, location_name, parent_id)], by = "location_id")
  parent_dt <- loc_table[, .(location_id, location_name)]
  setnames(parent_dt, c("location_id", "location_name"), c("parent_id", "parent_name"))
  dt <- merge(dt, parent_dt, by = "parent_id")
  dt[, plot_name := paste(parent_name, location_name, sep = "\n")]
  for (d in unique(loc_table[level == 3][order(location_name)]$location_id)) {
    if(loc_table[location_id == d]$location_name == "Kampala District") next
    print(loc_table[location_id == d]$location_name)
    p_list <- loc_table[parent_id == d]$location_id
    plot_dt <- dt[parent_id %in% p_list]
    na_dt <- plot_dt[is.na(value)]
    outlier_dt <- plot_dt[outlier == 1]

    plot(0:10, type = "n", xaxt="n", yaxt="n", bty="n", xlab = "", ylab = "")
    text(5.5, 8, loc_table[location_id == d]$location_name, cex = 4)
    text(5.5, 4, paste0("Potential outliers: ", nrow(outlier_dt)), cex = 2)
    text(5.5, 3, paste0("Missing reports: ", nrow(na_dt)), cex = 2)

    d_dt <- plot_dt[, .(value = sum(value, na.rm = T)), by = date]
    gg <- ggplot() +
      geom_line(data = d_dt, aes(x = date, y = value), size = 1.5) +
      geom_line(data = plot_dt, aes(x = date, y = value, group = location_id), alpha = 0.3) +
      ggtitle(loc_table[location_id == d]$location_name) +
      expand_limits(y = 0) +
      theme_classic() +
      xlab("Date") + ylab(unique(indicator_table[code_name == element]$display_name))
    print(gg)

    for(i in 1:(ceiling(length(unique(plot_dt$location_id)) / 12))) {
      gg <- ggplot(plot_dt, aes(x = date, y = value)) +
        geom_rect(data = na_dt, aes(xmin = date - 14, xmax = date + 14, ymin = -Inf, ymax = Inf), alpha = 0.2) +
        geom_rect(data = outlier_dt, aes(xmin = date - 14, xmax = date + 14, ymin = -Inf, ymax = Inf), alpha = 0.2, fill = "red") +
        geom_point() +
        geom_line(aes(x = date, y = imputed_value), color = "blue", size = 1) +
        facet_wrap_paginate(.~plot_name, ncol = 3, nrow = 4, scales = "free_y", page = i) +
        ggtitle(loc_table[location_id == d]$location_name) +
        expand_limits(y = 0) +
        theme_classic() +
        theme(legend.position = "bottom") +
        xlab("Date") + ylab("Confirmed malaria cases")
      print(gg)
    }
  }
}
