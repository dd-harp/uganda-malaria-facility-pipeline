#' Apply a diff to a data.table
#'
#' @param dt data.table with current data
#' @param diff data.table with old_value and new_value columns
#' @param id_vars Character vector of ID column names (default: all except 'value')
#' @return Updated data.table
apply_diff <- function(dt, diff, id_vars = NULL) {
  if(is.null(id_vars)) {
    id_vars <- setdiff(names(dt), "value")
  }

  # Change old values
  new_dt <- merge(dt, diff[!is.na(old_value)], by = id_vars, all.x = T)
  new_dt[, value := new_value]
  new_dt[, .(new_value, old_value) := NULL]

  # Add new values
  new_dt <- rbind(new_dt, diff[is.na(old_value)])

  return(new_dt[])
}

create_diff <- function(old_dt, new_dt, id_vars = NULL) {
  if(is.null(id_vars)) {
    id_vars <- setdiff(names(old_dt), "value")
  }
  # Check for changed values
  if (nrow(old_dt) > 0) {
    changed_values_dt <- merge(old_dt, new_dt, by = id_vars)[value.x != value.y]
    setnames(changed_values_dt, c("value.x", "value.y"), c("old_value", "new_value"))
  } else {
    changed_values_dt <- data.table()
  }

  # Check for new values
  if (nrow(old_dt) > 0) {
    new_values_dt <- anti_join(new_dt, old_dt, by = id_vars)
  } else {
    new_values_dt <- new_dt[, old_value := NA]
  }
  setnames(new_values_dt, "value", "new_value")

  # Combine
  diff_dt <- rbind(changed_values_dt, new_values_dt, fill = T)

  return(diff_dt[])
}

diff_and_save <- function(updated_dt, root, version_dir, file_name) {
  filetype <- strsplit(file_name, ".")[[1]][2]
  if (filetype == "csv") {
    old_dt <- fread(file.path(root, file_name))
    write.csv(updated_dt, file.path(root, file_name), row.names = F)
  } else if (filetype == "rds") {
    old_dt <- readRDS(file.path(root, file_name))
    saveRDS(updated_dt, file.path(root, file_name))
  }
  ### Diff with current best data and save ----
  diff <- create_diff(old_dt, updated_dt)
  if (filetype == "csv") {
    write.csv(diff, file.path(version_dir, file_name), row.names = F)
  } else if (filetype == "rds") {
    saveRDS(diff, file.path(version_dir, file_name))
  }
  
}

reverse_diff <- function(dt, diff, id_vars = NULL) {
  if(is.null(id_vars)) {
    id_vars <- setdiff(names(dt), "value")
  }

  # Change new values to old values
  old_dt <- merge(dt, diff[!is.na(old_value)], by = id_vars, all.x = T)
  old_dt[, value := old_value]
  old_dt[, .(new_value, old_value) := NULL]

  # Remove new values
  old_dt <- setdiff(old_dt, diff[is.na(old_value)])

  return(old_dt[])
}

reconstruct_version <- function(dir, version, filename) {
  versions <- list.dirs(dir, full.names = F)
  inter_versions <- versions[versions > version]
  dt <- fread(file.path(dir, filename))
  # Iterate through intervening diffs
  for (v in inter_versions) {
    diff <- fread(file.path(dir, v, "diff.csv"))
    dt <- reverse_diff(dt, diff)
  }
  return(dt)
}
