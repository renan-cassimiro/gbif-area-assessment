# GBIF query -------------------------------------------------------------------

# Orient polygon rings as required by GBIF (exterior CCW, holes CW).
.ring_area <- function(m) {
  n <- nrow(m)
  sum(m[-n, 1] * m[-1, 2] - m[-1, 1] * m[-n, 2]) / 2
}

.orient_polygon <- function(p) {
  p <- lapply(seq_along(p), function(i) {
    m <- p[[i]]
    a <- .ring_area(m)
    if ((i == 1 && a < 0) || (i > 1 && a > 0)) m <- m[nrow(m):1, , drop = FALSE]
    m
  })
  p
}

#' Convert an area geometry to a GBIF-compatible WKT string
#'
#' Rings are re-oriented (exterior counter-clockwise, holes clockwise) and
#' coordinates are rounded to 6 decimals; no simplification is performed.
#'
#' @param geometry An `sfc` of length 1 (POLYGON or MULTIPOLYGON) in EPSG:4326.
#' @return A WKT string.
#' @export
area_to_wkt <- function(geometry) {
  g <- sf::st_geometry(geometry)[[1]]
  crs <- sf::st_crs(geometry)
  if (is.na(crs) || crs != sf::st_crs(4326)) stop("Area geometry must be in EPSG:4326.", call. = FALSE)
  if (inherits(g, "POLYGON")) {
    g <- sf::st_polygon(.orient_polygon(unclass(g)))
  } else if (inherits(g, "MULTIPOLYGON")) {
    g <- sf::st_multipolygon(lapply(unclass(g), .orient_polygon))
  } else stop("Unsupported geometry type for GBIF query.", call. = FALSE)
  sf::st_as_text(g, digits = 6)
}

#' Build the GBIF download description for one area
#'
#' @param area_id Area identifier.
#' @param geometry `sfc` of length 1 (EPSG:4326).
#' @param filters Normalised filters from [normalize_gbif_filters()].
#' @param query_cfg The `gbif$query` configuration section.
#' @return A list describing the request (`area_id`, `geometry`, `filters`,
#'   retry settings and `download` options).
#' @export
build_gbif_query <- function(area_id, geometry, filters, query_cfg) {
  list(
    area_id = area_id,
    geometry = area_to_wkt(geometry),
    filters = filters,
    max_retries = query_cfg$max_retries,
    retry_wait_seconds = query_cfg$retry_wait_seconds,
    download = list(format = toupper(query_cfg$format), dataset_type = query_cfg$dataset_type,
                    wait_minutes = query_cfg$download_wait_minutes,
                    poll_seconds = query_cfg$download_poll_seconds,
                    keep_zip = query_cfg$keep_download_zip)
  )
}

.with_retry <- function(fn, max_retries, wait, what) {
  attempt <- 0
  repeat {
    attempt <- attempt + 1
    res <- tryCatch(fn(), error = function(e) e)
    if (!inherits(res, "error")) return(res)
    if (attempt > max_retries) {
      stop("GBIF request failed after ", attempt, " attempt(s) (", what, "): ", conditionMessage(res), call. = FALSE)
    }
    lg_warn("GBIF request failed (", what, "), attempt ", attempt, "/", max_retries + 1,
            ": ", conditionMessage(res), ". Retrying in ", wait * attempt, " s")
    Sys.sleep(wait * attempt)
  }
}

#' Get records for one area from the cache or from the GBIF API
#'
#' Cache behaviour: the cache is read only when `enabled`, `use_cached` and not
#' `refresh`; it is written whenever `enabled` (previous versions are archived,
#' never overwritten silently).
#'
#' @param query List from [build_gbif_query()].
#' @param cache_cfg The `gbif$cache` section with `directory` resolved.
#' @param cache_dir Absolute cache directory.
#' @param tool_version Tool version recorded in the cache metadata.
#' @return A list with `records`, `meta`, `source` (`"cache"`/`"api"`) and `cache_key`.
#' @export
get_gbif_records <- function(query, cache_cfg, cache_dir, tool_version) {
  key <- build_cache_key(query)
  lg_info("Cache key (area '", query$area_id, "'): ", key)
  found <- cache_cfg$enabled && !is.null(find_cached_query(cache_dir, key))
  read_cache <- cache_cfg$enabled && cache_cfg$use_cached && !cache_cfg$refresh
  if (read_cache && found) {
    lg_info("Cached query found; loading cached occurrence records")
    loaded <- load_gbif_cache(cache_dir, key)
    lg_info("Records loaded from cache: ", NROW(loaded$records))
    return(list(records = loaded$records, meta = loaded$meta, source = "cache", cache_key = key))
  }
  if (!cache_cfg$enabled) lg_info("Cache disabled; requesting a GBIF download")
  else if (cache_cfg$refresh) lg_info("Cache refresh requested; requesting a GBIF download")
  else if (!cache_cfg$use_cached) lg_info("use_cached = false; requesting a GBIF download")
  else lg_info("No cached entry for this key (cache schema ", .CACHE_SCHEMA_VERSION,
               "; entries of earlier schemas are not reused); requesting a GBIF download")
  query$cache_key <- key
  res <- query_gbif_download(query,
                             work_dir = if (cache_cfg$enabled) file.path(cache_dir, key) else file.path(tempdir(), key),
                             wait_minutes = query$download$wait_minutes,
                             poll_seconds = query$download$poll_seconds,
                             keep_zip = query$download$keep_zip)
  meta <- c(list(cache_key = key, area_id = query$area_id, tool_version = tool_version,
                 cache_schema = .CACHE_SCHEMA_VERSION, geometry_wkt = query$geometry,
                 filters = query$filters),
            res$meta)
  if (cache_cfg$enabled) save_gbif_cache(cache_dir, key, res$records, meta)
  # the pending request is only forgotten once the records are safely stored
  unlink(res$pending)
  list(records = res$records, meta = meta, source = "api", cache_key = key)
}
