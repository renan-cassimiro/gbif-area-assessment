# Run metadata (one file per execution) ---------------------------------------

.METADATA_FILE <- "run_metadata.yaml"

#' Start the metadata of one execution
#' @param config_path Configuration file used.
#' @param root Project root directory.
#' @param started Start time.
#' @return A list that the orchestrator completes during the run.
#' @keywords internal
new_run_metadata <- function(config_path, root, started) {
  list(
    started_at = format(started, "%Y-%m-%dT%H:%M:%S%z"),
    pipeline = list(name = "gbif-area-assessment", version = get_tool_version(root)),
    git = git_info(root),
    environment = environment_info(),
    config_file = config_path
  )
}

#' Copy the configuration used into the run directory
#'
#' Configurations have no implicit defaults, so the exact copy of the YAML is the
#' effective configuration.
#'
#' @param config_path Configuration file.
#' @param run_dir Run directory.
#' @return The copy path, invisibly.
#' @keywords internal
save_effective_config <- function(config_path, run_dir) {
  to <- file.path(run_dir, "config_effective.yaml")
  if (!file.copy(config_path, to)) stop("Could not save the effective configuration: ", to, call. = FALSE)
  invisible(to)
}

#' Write `run_metadata.yaml`
#'
#' @param state Environment with `run_dir`, `meta`, `lineage`, `started` and,
#'   optionally, `timings`.
#' @param status `"completed"` or `"failed"`.
#' @param warnings Warning and error lines collected by the logger.
#' @param ... Extra top-level fields.
#' @return The file path, invisibly.
#' @keywords internal
write_run_metadata <- function(state, status, warnings, ...) {
  products <- list.files(state$run_dir, recursive = TRUE)
  meta <- c(
    list(status = status, run_id = state$lineage$run_id, lineage = state$lineage,
         finished_at = format(Sys.time(), "%Y-%m-%dT%H:%M:%S%z"),
         duration_seconds = round(as.numeric(difftime(Sys.time(), state$started, units = "secs")), 1)),
    state$meta,
    list(timings_seconds = as.list(state$timings), warnings = as.list(warnings),
         products = as.list(setdiff(products, .METADATA_FILE))),
    list(...)
  )
  path <- file.path(state$run_dir, .METADATA_FILE)
  yaml::write_yaml(meta, path, column.major = FALSE)
  invisible(path)
}
