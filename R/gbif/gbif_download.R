# GBIF asynchronous occurrence download (occ_download) -------------------------

.GBIF_DATASET_TYPES <- c("OCCURRENCE", "CHECKLIST", "METADATA", "SAMPLING_EVENT", "MATERIAL_ENTITY")
.DOWNLOAD_FAILED <- c("CANCELLED", "KILLED", "FAILED", "FILE_ERASED")

.range_predicates <- function(nm, v, kind) {
  conv <- if (kind == "date") identity else as.numeric
  if (!grepl(",", v, fixed = TRUE)) return(list(rgbif::pred(nm, conv(v))))
  p <- strsplit(v, ",", fixed = TRUE)[[1]]
  list(rgbif::pred_gte(nm, conv(p[1])), rgbif::pred_lte(nm, conv(p[2])))
}

#' Translate the area and filters into GBIF download predicates
#'
#' All predicates are combined with AND (the default of
#' [rgbif::occ_download()]); multi-valued filters become `pred_in()`.
#'
#' @param geometry_wkt WKT of the study area (from [area_to_wkt()]).
#' @param filters Normalised filters.
#' @param dataset_type Optional GBIF dataset type. rgbif has no download predicate for the
#'   dataset type, so for `SAMPLING_EVENT` the request is narrowed to records that have an
#'   `eventId` (required in sampling-event datasets) and the exact discrimination by dataset
#'   type is done after the download, from the registry (see [query_gbif_download()]).
#' @return A list of rgbif predicates.
#' @export
build_download_predicates <- function(geometry_wkt, filters, dataset_type = NULL) {
  reg <- gbif_filter_registry()
  preds <- list(rgbif::pred_within(geometry_wkt))
  if (identical(dataset_type, "SAMPLING_EVENT")) preds <- c(preds, list(rgbif::pred_notnull("eventId")))
  for (nm in names(filters)) {
    v <- filters[[nm]]
    spec <- reg[[nm]]
    p <- if (spec$type == "range") {
      .range_predicates(nm, v, spec$kind)
    } else if (spec$type == "logical" || length(v) == 1) {
      list(rgbif::pred(nm, v))
    } else {
      list(rgbif::pred_in(nm, v))
    }
    preds <- c(preds, p)
  }
  preds
}

#' Dataset keys of a given dataset type, from the GBIF registry
#'
#' @param type One of the GBIF dataset types (e.g. `"SAMPLING_EVENT"`).
#' @param retry A function `retry(fn, what)` that retries transient failures.
#' @return A character vector of unique dataset keys.
#' @keywords internal
fetch_dataset_keys <- function(type, retry) {
  keys <- character(); start <- 0L
  repeat {
    res <- retry(function() rgbif::dataset_search(type = type, limit = 500, start = start), paste0("dataset registry, offset ", start))
    d <- res$data
    if (is.null(d) || NROW(d) == 0) break
    # rgbif::dataset_search() returns the dataset key in `datasetKey`
    kc <- intersect(c("datasetKey", "key"), names(d))
    if (length(kc) == 0) {
      stop("Unexpected result from rgbif::dataset_search: no datasetKey/key column (columns: ",
           paste(names(d), collapse = ", "), ").", call. = FALSE)
    }
    keys <- c(keys, as.character(d[[kc[1]]]))
    start <- start + NROW(d)
    if (isTRUE(res$meta$endOfRecords)) break
  }
  unique(keys)
}

#' Keep only the records of datasets of a given type
#'
#' The dataset type is not a download predicate in rgbif, so the type is resolved
#' from the registry (`rgbif::dataset_search`, all dataset keys of that type) and records are matched by
#' `datasetKey`. The numbers before and after, and the registry size, are returned
#' for the cache metadata and the report.
#'
#' @param records Imported download (needs a `datasetKey` column).
#' @param type GBIF dataset type.
#' @param retry Retry helper.
#' @return A list with `records` and `info`.
#' @keywords internal
filter_records_by_dataset_type <- function(records, type, retry) {
  if (!"datasetKey" %in% names(records)) stop("The download has no datasetKey column; cannot discriminate dataset type.", call. = FALSE)
  keys <- fetch_dataset_keys(type, retry)
  if (length(keys) == 0) stop("The GBIF registry returned no datasets of type ", type, "; refusing to continue.", call. = FALSE)
  n0 <- NROW(records)
  records <- records[records$datasetKey %in% keys, ]
  lg_info("Dataset type ", type, ": ", length(keys), " registry datasets; kept ", NROW(records), " of ", n0, " downloaded records")
  if (NROW(records) == 0) lg_warn("No records from ", type, " datasets inside the study area")
  list(records = records, info = list(type = type, n_registry_datasets = length(keys), n_downloaded = n0,
                                      n_kept = NROW(records), n_discarded = n0 - NROW(records),
                                      registry_fetched_at = format(Sys.time(), "%Y-%m-%dT%H:%M:%S%z")))
}

# GBIF download keys, e.g. "0001234-240229165702484"
.DOWNLOAD_KEY_PATTERN <- "^[0-9]{7}-[0-9]{15}$"

#' Read and validate a pending download request
#'
#' A malformed file, or one written for another query, stops the run: a new
#' request is never made as a silent fallback.
#'
#' @param path Path of `download_pending.yaml`.
#' @param cache_key Cache key of the current query.
#' @return The GBIF download key.
#' @keywords internal
read_pending_download <- function(path, cache_key) {
  fail <- function(why) {
    stop("Invalid pending download file (", why, "): ", path,
         ". No new request was made; check the download on gbif.org and fix or delete the file.", call. = FALSE)
  }
  p <- tryCatch(yaml::read_yaml(path), error = function(e) fail(paste("unreadable YAML:", conditionMessage(e))))
  if (!is.list(p)) fail("not a mapping")
  key <- p$download_key
  if (!is.character(key) || length(key) != 1 || !grepl(.DOWNLOAD_KEY_PATTERN, key)) fail("missing or malformed download_key")
  if (!identical(p$cache_key, cache_key)) fail("cache_key does not match the current query")
  key
}

#' Get records through a GBIF occurrence download
#'
#' Requests (or resumes) an asynchronous download, waits for it, downloads and
#' imports the file (SIMPLE_CSV or DWCA). The pending request key is stored in
#' `work_dir`, so an interrupted run resumes instead of requesting again.
#' Requires `GBIF_USER`, `GBIF_PWD` and `GBIF_EMAIL` environment variables.
#'
#' @param query List from [build_gbif_query()].
#' @param work_dir Directory for the pending-request file and the zip.
#' @param wait_minutes Maximum waiting time for GBIF to prepare the file.
#' @param poll_seconds Seconds between status checks.
#' @param keep_zip Keep the downloaded zip after import.
#' @return A list with `records` (tibble), `meta` (download key, DOI, ...) and
#'   `pending` (request file, to be removed by the caller once records are stored).
#' @export
query_gbif_download <- function(query, work_dir, wait_minutes, poll_seconds, keep_zip = FALSE) {
  missing_env <- Filter(function(v) !nzchar(Sys.getenv(v)), c("GBIF_USER", "GBIF_PWD", "GBIF_EMAIL"))
  if (length(missing_env)) {
    stop("GBIF downloads need credentials in environment variables; missing: ",
         paste(missing_env, collapse = ", "), ". Set them in ~/.Renviron.", call. = FALSE)
  }
  ensure_dir(work_dir)
  pending <- file.path(work_dir, "download_pending.yaml")
  retry <- function(fn, what) .with_retry(fn, query$max_retries, query$retry_wait_seconds, what)

  if (file.exists(pending)) {
    key <- read_pending_download(pending, query$cache_key)
    lg_info("Resuming previously requested GBIF download: ", key)
  } else {
    preds <- build_download_predicates(query$geometry, query$filters, query$download$dataset_type)
    lg_info("Requesting GBIF download (", query$download$format, ") for area '", query$area_id, "'")
    req <- do.call(rgbif::occ_download, c(preds, list(format = query$download$format)))
    key <- as.character(req)[1]
    tmp <- paste0(pending, ".tmp")
    yaml::write_yaml(list(download_key = key, cache_key = query$cache_key, area_id = query$area_id,
                          requested_at = format(Sys.time(), "%Y-%m-%dT%H:%M:%S%z")), tmp)
    if (!isTRUE(file.rename(tmp, pending))) {
      stop("GBIF download ", key, " was requested but its pending file could not be written: ", pending, call. = FALSE)
    }
    lg_info("GBIF download requested: ", key)
  }

  deadline <- Sys.time() + wait_minutes * 60
  last <- ""
  repeat {
    meta <- retry(function() rgbif::occ_download_meta(key), "download status")
    status <- as.character(meta$status)
    if (!identical(status, last)) lg_info("GBIF download ", key, " status: ", status)
    last <- status
    if (identical(status, "SUCCEEDED")) break
    if (status %in% .DOWNLOAD_FAILED) {
      unlink(pending)
      stop("GBIF download ", key, " ended with status ", status, ". A new request will be made on the next run.", call. = FALSE)
    }
    if (Sys.time() > deadline) {
      stop("Timed out after ", wait_minutes, " min waiting for GBIF download ", key,
           " (status ", status, "). Run again to resume waiting for the same request.", call. = FALSE)
    }
    Sys.sleep(poll_seconds)
  }

  zipdir <- file.path(work_dir, "download")
  ensure_dir(zipdir)
  lg_info("Downloading file (", round(as.numeric(meta$size %||% NA) / 1e6, 1), " MB)")
  retry(function() rgbif::occ_download_get(key, path = zipdir, overwrite = TRUE), "download file")
  lg_info("Importing downloaded records")
  records <- dplyr::as_tibble(retry(function() rgbif::occ_download_import(key = key, path = zipdir), "import"))
  if ("gbifID" %in% names(records) && is.numeric(records$gbifID)) {
    records$gbifID <- format(records$gbifID, scientific = FALSE, trim = TRUE)
  }
  total <- as.numeric(meta$totalRecords %||% NA)
  if (!is.na(total) && total != NROW(records)) {
    lg_warn("Imported ", NROW(records), " records but GBIF reports ", total, " for download ", key)
  }
  type_filter <- NULL
  dtype <- query$download$dataset_type
  if (!is.null(dtype)) {
    ft <- filter_records_by_dataset_type(records, dtype, retry)
    records <- ft$records
    type_filter <- ft$info
  }
  if (!keep_zip) unlink(zipdir, recursive = TRUE)
  lg_info("Records imported from download: ", NROW(records), " (DOI: ", meta$doi %||% "n/a", ")")
  list(
    records = records,
    pending = pending,
    meta = list(
      queried_at = as.character(meta$created %||% format(Sys.time(), "%Y-%m-%dT%H:%M:%S%z")),
      n_records = NROW(records),
      n_total_without_filters = NA_real_,
      method = "download",
      download_key = key,
      download_doi = as.character(meta$doi %||% NA),
      download_format = query$download$format,
      download_total_records = total,
      dataset_type = dtype,
      dataset_type_filter = type_filter,
      rgbif_version = as.character(utils::packageVersion("rgbif"))
    )
  )
}
