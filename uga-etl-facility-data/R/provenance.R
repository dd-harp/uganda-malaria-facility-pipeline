# Commit and branch of the running code, for the version metadata tables.
# Cloud images carry no .git directory, so cloud/build.sh passes the commit in as
# the GIT_COMMIT / GIT_BRANCH environment variables; local runs fall back to git.
git_provenance <- function() {
  from_git <- function(cmd) {
    out <- tryCatch(system(cmd, intern = TRUE, ignore.stderr = TRUE),
                    error = function(e) character(0))
    if (length(out) == 0 || nchar(out[1]) == 0) "unknown" else out[1]
  }
  pick <- function(var, cmd) {
    v <- Sys.getenv(var)
    if (nzchar(v) && v != "unknown") v else from_git(cmd)
  }
  list(commit = pick("GIT_COMMIT", "git rev-parse HEAD"),
       branch = pick("GIT_BRANCH", "git branch --show-current"))
}
