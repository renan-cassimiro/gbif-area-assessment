# Shared by the tests: load only the modules of one flow and complete partial test configs.
# `root` must be defined by the test.
.common <- c("common/utils", "common/logging", "config/config", "gbif/gbif_cache", "gbif/gbif_processing", "analysis/metrics", "outputs/spatial_outputs",
             "outputs/plots", "gbif/darwincore", "common/report", "common/run_metadata")
.modules <- list(assessment = c(.common, "input/area_input", "gbif/gbif_filters", "gbif/gbif_query", "gbif/gbif_download", "assessment"),
                 raster = c(.common, "raster/raster_filtering"))

load_app <- function(...) {
  app <- new.env(parent = globalenv())
  for (m in unique(unlist(.modules[c(...)]))) sys.source(file.path(root, "R", paste0(m, ".R")), envir = app, keep.source = FALSE)
  app
}

.dwc <- list(enabled = FALSE, title = NULL, creator = NULL, institution = NULL, email = NULL, abstract = NULL,
             license_text = NULL, language = NULL)
.analysis <- list(density_cell_km = 5, top_n = 10L, low_coverage_pct = 20, max_map_points = 50000L, metric_crs = "auto")
.templates <- list(
  assessment = list(
    project = list(name = "test"),
    input = list(area = list(mode = "gpkg", path = NULL, layer = NULL, id_column = NULL, fix_invalid = FALSE)),
    gbif = list(filters = NULL,
                query = list(format = "simple_csv", dataset_type = NULL, download_wait_minutes = 5,
                             download_poll_seconds = 1, keep_download_zip = FALSE, max_retries = 0L, retry_wait_seconds = 0),
                cache = list(enabled = TRUE, directory = "data/cache/gbif", use_cached = TRUE, refresh = FALSE)),
    analysis = .analysis,
    output = list(directory = "outputs", write_records_layer = TRUE, spatial_format = "geoparquet", run_label = NULL, darwin_core = .dwc),
    logging = list(level = "INFO")),
  raster = list(
    project = list(name = "test"),
    input = list(from_run = NULL, cache_entries = NULL),
    filters = list(spatial = list(raster = list(enabled = TRUE, path = NULL, accepted_values = 1))),
    analysis = .analysis,
    output = list(directory = "outputs/raster_filtering", spatial_format = "geoparquet", run_label = NULL, darwin_core = .dwc),
    logging = list(level = "INFO"))
)

merge_keep_null <- function(base, over) {
  for (k in names(over)) {
    v <- over[[k]]
    base[k] <- list(if (is.list(v) && is.list(base[[k]])) merge_keep_null(base[[k]], v) else v)
  }
  base
}

full_config <- function(partial, flow) merge_keep_null(.templates[[flow]], partial)

# rewrite a partial YAML file as a complete configuration
complete_config <- function(file, flow) {
  cfg <- full_config(yaml::read_yaml(file), flow)
  yaml::write_yaml(cfg, file, handlers = list(logical = yaml::verbatim_logical))
  file
}
