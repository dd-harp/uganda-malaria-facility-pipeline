#' Set DHIS2 credentials from environment and validate the connection
#'
#' Reads DHIS2_USERNAME, DHIS2_PASSWORD and DHIS2_BASE_URL (set via Secret
#' Manager on Cloud Run) into options, then makes one authenticated request.
#' Fails with a message that distinguishes an unreachable server, a server
#' error, and rejected credentials, so the cause shows in the job logs.
#'
#' @param timeout_sec Request timeout in seconds
#' @return Invisibly TRUE; errors on any failure
setup_dhis_cred_from_env <- function(timeout_sec = 60) {
  options(
    dhis2_username = Sys.getenv("DHIS2_USERNAME"),
    dhis2_password = Sys.getenv("DHIS2_PASSWORD"),
    dhis2_base     = Sys.getenv("DHIS2_BASE_URL")
  )
  url <- getOption("dhis2_base")
  if (!nzchar(url)) stop("DHIS2 check failed: DHIS2_BASE_URL is empty")

  resp <- tryCatch(
    httr::GET(url,
              httr::authenticate(getOption("dhis2_username"),
                                 getOption("dhis2_password")),
              httr::timeout(timeout_sec)),
    error = function(e) {
      stop(sprintf("DHIS2 server unreachable at %s (%s)", url, conditionMessage(e)),
           call. = FALSE)
    }
  )

  status <- httr::status_code(resp)
  # A rejected login either returns 401/403 or redirects to the login page
  redirected_to_login <- resp$url != url && grepl("login", resp$url, ignore.case = TRUE)
  if (status %in% c(401, 403) || redirected_to_login) {
    # Don't print resp$url: after a redirect httr embeds user:password in it
    stop(sprintf(paste("DHIS2 rejected the credentials (HTTP %d%s).",
                       "Check the dhis2-username / dhis2-password secrets;",
                       "do not retry logins by hand."),
                 status, if (redirected_to_login) ", redirected to login page" else ""),
         call. = FALSE)
  }
  if (status >= 500) {
    stop(sprintf("DHIS2 server error (HTTP %d) at %s; server likely down", status, url),
         call. = FALSE)
  }
  body <- httr::content(resp, "text", encoding = "UTF-8")
  if (status >= 400 || !grepl("resources", body)) {
    stop(sprintf("DHIS2 returned an unexpected response (HTTP %d) at %s", status, url),
         call. = FALSE)
  }
  message("DHIS2 connection successful (HTTP ", status, ")")
  invisible(TRUE)
}
