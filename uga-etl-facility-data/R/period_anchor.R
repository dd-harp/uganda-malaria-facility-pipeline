# End points for period ranges, anchored on the last complete month or ISO week.
# `month(Sys.Date()) - 1` is 0 in January, and pairing the calendar year with
# isoweek() gives keys that do not exist in the ramptools week map near New Year
# (2026-12-29 is ISO 2026-W53, and 2027-01-01 is still in ISO 2026-W53), so ranges
# built that way are invalid or empty at the turn of the year.

# Year and month of the last complete calendar month before `today`.
last_full_month <- function(today = Sys.Date()) {
  a <- lubridate::floor_date(as.Date(today), "month") - 1
  list(year = lubridate::year(a), month = lubridate::month(a))
}

# ISO year and ISO week containing `date`, in the form ramptools keys weeks by.
iso_week_of <- function(date) {
  date <- as.Date(date)
  list(year = lubridate::isoyear(date), week = lubridate::isoweek(date))
}

# The last complete ISO week before `today`.
last_full_isoweek <- function(today = Sys.Date()) {
  iso_week_of(as.Date(today) - 7)
}

# Year and month of the most recent period in the raw monthly table. Scheduled
# monthly runs download through the month before last (reports for the last
# month are not yet complete on the 5th), so ending the cleaning grid at the
# last calendar month would add a month that is entirely imputed.
last_raw_month <- function(con) {
  p <- DBI::dbGetQuery(con, "SELECT MAX(period) AS p FROM `raw_monthly_data`")$p
  list(year = as.integer(substr(p, 1, 4)), month = as.integer(substr(p, 5, 6)))
}
