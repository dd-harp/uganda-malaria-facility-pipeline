## Set up
library(httr); library(jsonlite); library(data.table); library(ggplot2)


# TODO: test connection as part of this setup
setup_dhis_cred <- function(dhis_instance) {
  cred <- jsonlite::read_json("dhis2_credentials.json")
  if(!dhis_instance %in% names(cred)) {
    stop(
      paste0(
        dhis_instance,
        " is not a valid DHIS instance name\nValid options are:\n",
        paste(names(cred), collapse = "\n")
      )
    )
  }
  options(dhis2_username = cred[[dhis_instance]]$username)
  options(dhis2_password = cred[[dhis_instance]]$password)
  options(dhis2_base = cred[[dhis_instance]]$base)
  
  # Test
  url <- unlist(options("dhis2_base"))
  get <- GET(url, 
             authenticate(
               unlist(options("dhis2_username")), 
               unlist(options("dhis2_password"))
            )
          )
  get_text <- content(get, "text")
  if(grepl("resources", get_text)) {
    message("Successful connection!")
    return()
  }
  stop("Connection error")
}


## Tables
#' Generate a URL with a set of data element, period and organization strings
#' @param dx_string Data elements string
#' @param pe_string Periods string
#' @param ou_string Organizational units string
#' @param base String with API website base
#' @param extra_string Extra part to API call
gen_url <- function(dx_string, pe_string, ou_string, base = getOption("dhis2_base"),
                    extra_string = NULL) {
  url <- paste0(base, "analytics/dataValueSet.json?",
                 "dimension=dx:", dx_string,
                 "&dimension=pe:", pe_string,
                 "&dimension=ou:", ou_string)
  if (!is.null(extra_string)) {
    url <- paste0(url, "&dimension=", extra_string)
  }
  return(url)
}

#' Pull data using the DHIS2 API
#' @param url String with the URL to get
#' @param username String with DHIS2 username value
#' @param password String with DHIS2 password value
pull_url <- function(url, username = getOption("dhis2_username"), password = getOption("dhis2_password")) {
  get <- GET(url, authenticate(username, password))
  get_text <- content(get, "text")
  get_json <- fromJSON(get_text, flatten = T)
  data <- data.table(get_json$dataValues)
  if ("period" %in% names(data)) {
    data <- data[order(period)]
    data[, value := as.numeric(value)]
    data <- data[, .(dataElement, period, orgUnit, value)]
  }
  return(data)
}

#' Pull data from DHIS2 for a specific reporting frequency, range of periods,
#' and location level
#' @param frequency String for reporting frequency - either "weekly" or "monthly"
#' @param periods Vector of strings for period values
#' @param level Integer location level
#' @param indicators Indicators
#' @param dhis_v
pull_data <- function(frequency, periods, level, indicators = NULL, dhis_v = "old") {
  # For filtering data.tables
  .frequency = frequency
  .level = level
  
  if(is.null(indicators)) {
    # Grab data elements and locations from their tables
    if(dhis_v == "old") {
      non_age_sex_indicators <- indicator_table[frequency == .frequency & dhis_version == 1]$dhis_id
    } else {
      non_age_sex_indicators <- indicator_table[frequency == .frequency & dhis_version == 2]$dhis_id
    }
    dx_string <- paste(non_age_sex_indicators, collapse = ";")
  } else {
    dx_string <- paste(indicators, collapse = ";")
  }
  pe_string <- paste(periods, collapse = ";")

  # Loop through locations if there are many (>500)
  locs <- unique(loc_table[level == .level]$location_id)
  total <- length(locs)
  step <- 50
  if (total > step) {
    idx_lowers <- seq(1, total, by = step)
    pull_dt <- rbindlist(lapply(idx_lowers, function(idx_lower) {
      print(idx_lower)
      idx_range <- idx_lower:min((idx_lower + step - 1), total)
      ou_string <- paste(locs[idx_range], collapse = ";")
      url <- gen_url(dx_string, pe_string, ou_string)
      data <- pull_url(url)
      return(data)
    }))
    ou_string <- paste(locs, collapse = ";")
    url <- gen_url(dx_string, pe_string, ou_string)
  } else {
    ou_string <- paste(locs, collapse = ";")
    url <- gen_url(dx_string, pe_string, ou_string)
    pull_dt <- pull_url(url)
  }
  return(list(data = pull_dt[], url = url))
}
