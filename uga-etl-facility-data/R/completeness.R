completeness <- function(dt) {
  full_dt <- expand.grid(location_id = unique(dt$location_id), date = unique(dt$date), code_name = unique(dt$code_name))
  dt <- merge(dt[outlier == 0], full_dt, by = c("location_id", "date", "code_name"), all.y = T)

  first_last_dt <- dt[!is.na(value), .(first = min(date), last = max(date)), by = .(location_id, code_name)]
  dt <- merge(dt, first_last_dt, by = c("location_id", "code_name"))

  before_dt <- dt[date < first]
  after_dt <- dt[date >= first]
  completeness_dt <- after_dt[, .(completeness = (sum(!is.na(value)) / .N)), by = .(location_id, code_name, first, last)]
  return(completeness_dt)
}
