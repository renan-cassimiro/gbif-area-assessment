# Configuration ----------------------------------------------------------------

#' Read the YAML configuration file
#'
#' @param path Path to the YAML file.
#' @return The raw configuration as a list.
#' @export
read_config <- function(path) {
  if (!file.exists(path)) abort_config("file not found: ", path)
  cfg <- tryCatch(yaml::yaml.load(paste(readLines(path, warn = FALSE, encoding = "UTF-8"), collapse = "\n")),
                  error = function(e) abort_config("invalid YAML in ", path, ": ", conditionMessage(e)))
  if (!is.list(cfg)) abort_config("configuration must be a YAML mapping")
  cfg
}

.check_flag <- function(x, name) {
  if (!is.logical(x) || length(x) != 1 || is.na(x)) abort_config(name, " must be true or false")
}

.check_number <- function(x, name, min = -Inf, max = Inf, integer = FALSE) {
  if (!is.numeric(x) || length(x) != 1 || is.na(x) || x < min || x > max ||
      (integer && x != round(x))) {
    abort_config(name, " must be ", if (integer) "an integer" else "a number",
                 " between ", min, " and ", max)
  }
}

.check_string <- function(x, name, null_ok = FALSE) {
  if (null_ok && is.null(x)) return(invisible())
  if (!is.character(x) || length(x) != 1 || is.na(x) || !nzchar(x)) {
    abort_config(name, " must be a non-empty string", if (null_ok) " or null")
  }
}

#' Require a YAML mapping with exactly the expected keys
#'
#' There are no implicit defaults: every key must be written in the YAML (use
#' `null` where it is allowed) and unknown keys are rejected.
#'
#' @param node Parsed YAML node.
#' @param keys Expected key names.
#' @param where Dotted path used in messages (`""` for the top level).
#' @return `node`, invisibly.
#' @keywords internal
check_keys <- function(node, keys, where = "") {
  at <- function(k) paste0(if (nzchar(where)) paste0(where, "."), k, collapse = ", ")
  if (!is.list(node) || (length(node) && is.null(names(node)))) {
    abort_config(if (nzchar(where)) where else "configuration", " must be a mapping")
  }
  extra <- setdiff(names(node), keys)
  if (length(extra)) abort_config("unknown key(s): ", at(extra))
  missing <- setdiff(keys, names(node))
  if (length(missing)) abort_config("missing key(s): ", at(missing))
  invisible(node)
}

#' Validate the `analysis` section shared by both configurations
#' @param an The `analysis` mapping.
#' @return `TRUE`, invisibly.
#' @keywords internal
validate_analysis <- function(an) {
  check_keys(an, c("density_cell_km", "top_n", "low_coverage_pct", "max_map_points", "metric_crs"), "analysis")
  .check_number(an$density_cell_km, "analysis.density_cell_km", 0.001, 10000)
  .check_number(an$top_n, "analysis.top_n", 1, 1000, TRUE)
  .check_number(an$low_coverage_pct, "analysis.low_coverage_pct", 0, 100)
  .check_number(an$max_map_points, "analysis.max_map_points", 100, 5e6, TRUE)
  .check_string(an$metric_crs, "analysis.metric_crs")
  invisible(TRUE)
}

#' Validate the assessment configuration
#'
#' Checks every section and GBIF filter and resolves paths against the project
#' root. Values are not completed or rewritten.
#'
#' @param cfg Raw configuration list from [read_config()].
#' @param root Project root directory.
#' @return The configuration with `paths`, `gbif$filters_normalized` and the
#'   log level in canonical form added.
#' @export
validate_config <- function(cfg, root) {
  check_keys(cfg, c("project", "input", "gbif", "analysis", "output", "logging"))
  check_keys(cfg$project, "name", "project")
  .check_string(cfg$project$name, "project.name")

  check_keys(cfg$input, "area", "input")
  a <- cfg$input$area
  check_keys(a, c("mode", "path", "layer", "id_column", "fix_invalid"), "input.area")
  if (!is.character(a$mode) || length(a$mode) != 1 || !a$mode %in% c("gpkg", "draw")) {
    abort_config("input.area.mode must be \"gpkg\" or \"draw\"")
  }
  .check_flag(a$fix_invalid, "input.area.fix_invalid")
  .check_string(a$layer, "input.area.layer", TRUE)
  .check_string(a$id_column, "input.area.id_column", TRUE)
  if (a$mode == "gpkg") {
    .check_string(a$path, "input.area.path")
    if (!grepl("\\.gpkg$", a$path, ignore.case = TRUE)) abort_config("input.area.path must be a .gpkg file")
    f <- resolve_path(a$path, root)
    if (!file.exists(f)) abort_config("GPKG not found: ", f)
    if (file.access(f, 4) != 0) abort_config("GPKG is not readable: ", f)
  } else if (!is.null(a$path) || !is.null(a$layer)) {
    abort_config("mode = \"draw\" cannot be combined with input.area.path/layer; set them to null")
  }

  check_keys(cfg$gbif, c("filters", "query", "cache"), "gbif")
  q <- cfg$gbif$query
  check_keys(q, c("format", "dataset_type", "download_wait_minutes", "download_poll_seconds",
                  "keep_download_zip", "max_retries", "retry_wait_seconds"), "gbif.query")
  if (!is.character(q$format) || length(q$format) != 1 || !q$format %in% c("simple_csv", "dwca")) {
    abort_config("gbif.query.format must be \"simple_csv\" or \"dwca\"")
  }
  dt <- q$dataset_type
  if (!is.null(dt)) {
    if (!is.character(dt) || length(dt) != 1 || !dt %in% .GBIF_DATASET_TYPES) {
      abort_config("gbif.query.dataset_type must be one of: ", paste(.GBIF_DATASET_TYPES, collapse = ", "), " (or null)")
    }
    if (dt == "SAMPLING_EVENT" && q$format != "dwca") {
      abort_config("gbif.query.dataset_type = SAMPLING_EVENT requires gbif.query.format = \"dwca\" (the SIMPLE_CSV format has no event columns)")
    }
  }
  .check_number(q$download_wait_minutes, "gbif.query.download_wait_minutes", 1, 10080)
  .check_number(q$download_poll_seconds, "gbif.query.download_poll_seconds", 1, 3600)
  .check_flag(q$keep_download_zip, "gbif.query.keep_download_zip")
  .check_number(q$max_retries, "gbif.query.max_retries", 0, 20, TRUE)
  .check_number(q$retry_wait_seconds, "gbif.query.retry_wait_seconds", 0, 600)
  ca <- cfg$gbif$cache
  check_keys(ca, c("enabled", "directory", "use_cached", "refresh"), "gbif.cache")
  for (k in c("enabled", "use_cached", "refresh")) .check_flag(ca[[k]], paste0("gbif.cache.", k))
  .check_string(ca$directory, "gbif.cache.directory")
  if (ca$refresh && !ca$enabled) lg_warn("gbif.cache.refresh = true has no effect when the cache is disabled")

  validate_analysis(cfg$analysis)
  check_keys(cfg$output, c("directory", "write_records_layer", "spatial_format", "run_label", "darwin_core"), "output")
  .check_string(cfg$output$directory, "output.directory")
  .check_flag(cfg$output$write_records_layer, "output.write_records_layer")
  validate_output_options(cfg$output)
  check_keys(cfg$logging, "level", "logging")
  cfg$logging$level <- normalise_log_level(cfg$logging$level)

  cfg$gbif$filters_normalized <- normalize_gbif_filters(cfg$gbif$filters)
  cfg$paths <- list(
    root = root,
    area = resolve_path(a$path, root),
    cache = resolve_path(ca$directory, root),
    output = resolve_path(cfg$output$directory, root)
  )
  cfg
}

.DWC_CONFIG_KEYS <- c("enabled", "title", "creator", "institution", "email", "abstract", "license_text", "language")

#' Validate the output options shared by the assessment and filtering configs
#'
#' Checks `run_label` (used as run-directory prefix), `spatial_format`
#' (`geoparquet` needs the `arrow` package) and the optional `darwin_core`
#' block (a `creator` is mandatory when enabled, as EML requires one).
#'
#' @param out The `output` section of a configuration.
#' @return `TRUE`, invisibly; errors with a configuration message otherwise.
#' @keywords internal
validate_output_options <- function(out) {
  lab <- out$run_label
  if (!is.null(lab) && (!is.character(lab) || length(lab) != 1 || !grepl("^[A-Za-z0-9][A-Za-z0-9_-]{0,39}$", lab))) {
    abort_config("output.run_label must be 1-40 characters: letters, digits, '_' or '-', starting with a letter or digit")
  }
  fmt <- out$spatial_format
  if (!is.character(fmt) || length(fmt) != 1 || !fmt %in% .SPATIAL_FORMATS) {
    abort_config("output.spatial_format must be one of: ", paste(.SPATIAL_FORMATS, collapse = ", "))
  }
  if (fmt == "geoparquet" && !requireNamespace("arrow", quietly = TRUE)) {
    abort_config("output.spatial_format = \"geoparquet\" needs the 'arrow' package (install it) or use \"gpkg\"")
  }
  dwc <- out$darwin_core
  if (!is.list(dwc)) abort_config("output.darwin_core must be a mapping")
  check_keys(dwc, .DWC_CONFIG_KEYS, "output.darwin_core")
  .check_flag(dwc$enabled, "output.darwin_core.enabled")
  for (k in setdiff(names(dwc), "enabled")) {
    v <- dwc[[k]]
    .check_string(v, paste0("output.darwin_core.", k), TRUE)
    if (!is.null(v) && tolower(trimws(v)) == "null") {
      abort_config("output.darwin_core.", k, " is the text 'null'; write null without quotes")
    }
  }
  if (isTRUE(dwc$enabled) && is.null(dwc$creator)) {
    abort_config("output.darwin_core.creator is required when Darwin Core output is enabled (EML needs a dataset creator)")
  }
  invisible(TRUE)
}
