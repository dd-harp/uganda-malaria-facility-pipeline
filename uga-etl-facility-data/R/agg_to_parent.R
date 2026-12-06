agg_to_parent <- function(dt) {
  level <- unique(dt$level)
  dt <- merge(dt, loc_table[, .(location_id, parent_id)], by = "location_id")
  sum_dt <- dt[, .(value = sum(value, na.rm = T), imputed_value = sum(imputed_value, na.rm = T)), by = .(parent_id, code_name, period)]
  setnames(sum_dt, "parent_id", "location_id")
  # loc_table has no row for the national unit (the parent of the top-level
  # regions), so the name merge below would drop the region -> national
  # aggregate. Supply its name here. This only adds the national row.
  top_level <- min(loc_table$level)
  national_ids <- setdiff(unique(loc_table$parent_id[loc_table$level == top_level]),
                          loc_table$location_id)
  name_dt <- rbind(loc_table[, .(location_id, location_name)],
                   data.table(location_id = national_ids, location_name = "Uganda"))
  agg_dt <- merge(sum_dt, name_dt, by = "location_id")
  agg_dt[, level := level - 1]
  return(agg_dt)
}
