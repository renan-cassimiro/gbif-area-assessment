#!/usr/bin/env Rscript
# Tests for the download method with sampling-event data (dataset type discrimination, DWCA, events).
# The GBIF API is replaced by mocks of occ_download, occ_download_meta, occ_download_get and datasets
# (predicates are built by the real rgbif functions). No network is used.
# Usage:  Rscript tests/test_download.R   (needs rgbif, arrow, zip, terra; pandoc + LaTeX for the report)

file_arg <- sub("^--file=", "", grep("^--file=", commandArgs(FALSE), value = TRUE))[1]
root <- normalizePath(file.path(dirname(file_arg), ".."), mustWork = TRUE)
Sys.setenv(GBIF_USER = "u", GBIF_PWD = "p", GBIF_EMAIL = "e@example.org")
suppressMessages(library(sf))
app <- new.env(parent = globalenv())
for (f in sort(list.files(file.path(root, "R"), pattern = "\\.R$", full.names = TRUE))) sys.source(f, envir = app, keep.source = FALSE)
invisible(app$setup_logging("ERROR"))
results <- list()
check <- function(name, expr) {
  ok <- tryCatch(isTRUE(expr), error = function(e) { cat("   error:", conditionMessage(e), "\n"); FALSE })
  results[[name]] <<- ok; cat(if (ok) "PASS" else "FAIL", "-", name, "\n")
}
errors_with <- function(expr, pattern) tryCatch({ force(expr); FALSE }, error = function(e) {
  ok <- grepl(pattern, conditionMessage(e)); if (!ok) cat("   got:", conditionMessage(e), "\n"); ok })
quiet <- function(expr) { zz <- file(nullfile(), "w"); sink(zz, type = "message"); on.exit({ sink(type = "message"); close(zz) }); force(expr) }
td <- if (nzchar(Sys.getenv("KEEP_TMP"))) Sys.getenv("KEEP_TMP") else tempfile("download_tests_")
unlink(td, recursive = TRUE); dir.create(td)

# ---- mocks ------------------------------------------------------------------------------------------
st <- new.env(); st$calls <- 0L; st$preds <- NULL; st$format <- NULL; st$registry_calls <- 0L; st$registry_keys <- NULL
dl_key <- "0009999-260101000000000"
SE <- c("ds-se-1", "ds-se-2")
fake_download <- function(..., format = "SIMPLE_CSV") { st$calls <- st$calls + 1L; st$preds <- list(...); st$format <- format; structure(dl_key, class = "occ_download") }
fake_meta <- function(key, ...) list(status = "SUCCEEDED", doi = "10.15468/dl.fake", size = 1e6, totalRecords = 60, created = "2026-10-08T01:00:00.000+00:00")
fake_get <- function(key, path, overwrite, ...) {
  set.seed(11); area <- st_read(file.path(td, "area.gpkg"), quiet = TRUE); bb <- st_bbox(area)
  ev <- function(ds, n_ev, per, proto) data.frame(datasetKey = ds, eventID = rep(paste0(ds, "_ev", seq_len(n_ev)), each = per),
    parentEventID = rep(paste0(ds, "_parent"), n_ev * per), samplingProtocol = rep(rep(proto, length.out = n_ev), each = per), sampleSizeValue = 10, sampleSizeUnit = "m2")
  d <- rbind(ev("ds-se-1", 6, 5, c("pitfall trap", "transect")), ev("ds-occ-1", 4, 5, "human observation"), ev("ds-se-2", 2, 5, "plot"))
  n <- nrow(d)
  d$gbifID <- as.character(3e9 + seq_len(n)); d$decimalLongitude <- runif(n, bb["xmin"], bb["xmax"]); d$decimalLatitude <- runif(n, bb["ymin"], bb["ymax"])
  d$year <- sample(2010:2020, n, TRUE); d$eventDate <- paste0(d$year, "-05-01"); d$basisOfRecord <- "HUMAN_OBSERVATION"; d$kingdom <- "Animalia"
  d$class <- "Insecta"; d$family <- sample(paste0("Fam", 1:4), n, TRUE); d$genus <- sample(paste0("Gen", 1:5), n, TRUE)
  d$species <- paste0("Gen", 1:5, " sp", 1:5)[sample(5, n, TRUE)]; d$countryCode <- "BR"
  tmp <- tempfile(); dir.create(tmp); write.table(d, file.path(tmp, "occurrence.txt"), sep = "\t", row.names = FALSE, quote = FALSE)
  dir.create(path, showWarnings = FALSE, recursive = TRUE); old <- setwd(tmp); on.exit(setwd(old))
  zip::zip(file.path(path, paste0(key, ".zip")), "occurrence.txt", mode = "cherry-pick"); invisible(NULL)
}
fake_datasets <- function(type = NULL, limit = 100, start = NULL, ...) {
  st$registry_calls <- st$registry_calls + 1L
  st$type_asked <- type
  keys <- st$registry_keys %||% list(c(SE[1], "other-1", "other-2"), c(SE[2], "other-3"))
  i <- min(st$registry_calls, length(keys))
  list(meta = list(endOfRecords = i >= length(keys)), data = data.frame(key = keys[[i]], stringsAsFactors = FALSE))
}
`%||%` <- function(x, y) if (is.null(x)) y else x
utils::assignInNamespace("occ_download", fake_download, "rgbif"); utils::assignInNamespace("occ_download_meta", fake_meta, "rgbif")
utils::assignInNamespace("occ_download_get", fake_get, "rgbif"); utils::assignInNamespace("dataset_search", fake_datasets, "rgbif")

# ---- fixtures: area and config ---------------------------------------------------------------------------
poly <- st_polygon(list(rbind(c(-60, -4), c(-59.5, -4), c(-59.5, -3.5), c(-60, -3.5), c(-60, -4))))
st_write(st_sf(name = "Bacia X", geometry = st_sfc(poly, crs = 4326)), file.path(td, "area.gpkg"), quiet = TRUE)
cfg_file <- function(name, query = c("    method: download", "    format: dwca", "    dataset_type: SAMPLING_EVENT"), out = "res") {
  f <- file.path(td, name)
  writeLines(c("project:", "  name: test_events", "input:", "  area:", "    mode: gpkg", paste0("    path: \"", file.path(td, "area.gpkg"), "\""),
               "gbif:", "  filters: {}", "  query:", query, "    download_poll_seconds: 1", "  cache:", paste0("    directory: \"", file.path(td, "cache"), "\""),
               "analysis:", "  density_cell_km: 10", "output:", paste0("  directory: \"", file.path(td, out), "\""), "  run_label: events_test", "  spatial_format: geoparquet",
               "logging:", "  level: ERROR"), f)
  f
}
status_of <- function(d) yaml::read_yaml(file.path(d, "run_status.yaml"))

# ---- configuration -------------------------------------------------------------------------------------------
vc <- function(query) app$validate_config(app$read_config(cfg_file("v.yaml", query)), root)
check("config: sampling-event download config is valid", is.list(vc(c("    method: download", "    format: dwca", "    dataset_type: SAMPLING_EVENT"))))
check("config: dataset_type needs method download", errors_with(vc(c("    method: search", "    dataset_type: SAMPLING_EVENT")), "requires gbif.query.method"))
check("config: SAMPLING_EVENT needs format dwca", errors_with(vc(c("    method: download", "    format: simple_csv", "    dataset_type: SAMPLING_EVENT")), "requires gbif.query.format"))
check("config: unknown dataset_type rejected", errors_with(vc(c("    method: download", "    format: dwca", "    dataset_type: BIRDS")), "dataset_type must be one of"))
check("config: unknown format rejected", errors_with(vc(c("    method: download", "    format: csv")), "gbif.query.format"))
check("filters: event filters are accepted for downloads", { f <- app$normalize_gbif_filters(list(samplingProtocol = "pitfall trap", eventId = "x")); app$check_download_filters(f) })

# ---- predicates -------------------------------------------------------------------------------------------------
pr <- app$build_download_predicates("POLYGON((0 0,1 0,1 1,0 1,0 0))", list(samplingProtocol = "plot"), "SAMPLING_EVENT")
types <- vapply(pr, function(p) paste(p$type, p$key %||% p$parameter), "")
check("predicates: polygon, samplingProtocol and eventId not-null", length(pr) == 3 && any(grepl("within", types)) && any(grepl("SAMPLING_PROTOCOL", types)) && any(grepl("isNotNull EVENT_ID", types)))
check("predicates: no event predicate without dataset_type", length(app$build_download_predicates("POLYGON((0 0,1 0,1 1,0 1,0 0))", list())) == 1)

# ---- cache key ---------------------------------------------------------------------------------------------------
cfg_a <- vc(c("    method: download", "    format: simple_csv")); cfg_b <- vc(c("    method: download", "    format: dwca", "    dataset_type: SAMPLING_EVENT"))
ar <- quiet(app$load_area(cfg_a$paths$area, NULL, NULL, FALSE))
qa <- app$build_gbif_query("Bacia X", st_geometry(ar), cfg_a$gbif$filters_normalized, cfg_a$gbif$query)
qb <- app$build_gbif_query("Bacia X", st_geometry(ar), cfg_b$gbif$filters_normalized, cfg_b$gbif$query)
qa_old <- qa; qa_old$download$format <- "SIMPLE_CSV"
check("cache key: sampling-event download differs from the plain download", app$build_cache_key(qa) != app$build_cache_key(qb))
check("cache key: plain SIMPLE_CSV download key is unchanged by the new options", identical(app$build_cache_key(qa), app$build_cache_key(qa_old)))

# ---- full assessment run ----------------------------------------------------------------------------------------------
rc <- quiet(app$run_assessment(cfg_file("run1.yaml"), root)); rd <- list.dirs(file.path(td, "res"), recursive = FALSE)[1]
check("run: completes", rc == 0L && identical(status_of(rd)$status, "completed"))
check("run: DWCA format and the eventId predicate were sent to GBIF", identical(st$format, "DWCA") && any(vapply(st$preds, function(p) identical(as.character(p$parameter), "EVENT_ID") && identical(as.character(p$type), "isNotNull"), logical(1))))
check("run: the registry was asked for SAMPLING_EVENT datasets and paged", identical(toupper(st$type_asked), "SAMPLING_EVENT") && st$registry_calls == 2L)
key <- status_of(rd)$lineage$cache_keys[["Bacia X"]]
meta <- yaml::read_yaml(file.path(td, "cache", key, "meta.yaml"))
check("cache meta: dataset type filter recorded (60 downloaded, 40 kept, 20 discarded, 4 registry datasets)",
      identical(meta$dataset_type, "SAMPLING_EVENT") && meta$dataset_type_filter$n_downloaded == 60 && meta$dataset_type_filter$n_kept == 40 &&
      meta$dataset_type_filter$n_discarded == 20 && meta$dataset_type_filter$n_registry_datasets == 5 && meta$n_records == 40 && identical(meta$download_format, "DWCA"))
recs <- readRDS(file.path(td, "cache", key, "records.rds"))
check("cache: only sampling-event datasets kept, event columns present", setequal(unique(recs$datasetKey), SE) && all(c("eventID", "parentEventID", "samplingProtocol", "sampleSizeValue") %in% names(recs)))
ev <- read.csv(file.path(rd, "tables/events.csv")); es <- read.csv(file.path(rd, "tables/events_summary.csv")); pt <- read.csv(file.path(rd, "tables/events_protocols.csv"))
check("events: 8 distinct events with records per event and event fields", nrow(ev) == 8 && all(ev$n_records == 5) && all(c("samplingProtocol", "sampleSizeUnit", "parentEventID") %in% names(ev)))
check("events: summary counts events and datasets", es$n_events == 8 && es$n_datasets == 2 && es$n_events_with_protocol == 8 && es$n_events_with_parent == 8)
check("events: protocols table lists the protocols", all(c("pitfall trap", "transect", "plot") %in% pt$group))
pe <- arrow::read_parquet(file.path(rd, "spatial/gbif_events.parquet"))
check("events: gbif_events GeoParquet layer has one point per event", nrow(pe) == 8 && file.exists(file.path(rd, "spatial/gbif_records.parquet")))
check("run: report produced", file.exists(file.path(rd, "report/gbif_area_assessment.pdf")))
lim <- readRDS(file.path(rd, "tables/run_context.rds"))$limitations
check("run: limitations name the real download format (DWCA, not SIMPLE_CSV)", any(grepl("downloads \\(DWCA\\)", lim)) && !any(grepl("SIMPLE_CSV", lim)))
check("run: report limitations mention the dataset-type resolution", any(grepl("dataset type is resolved from the GBIF registry", readRDS(file.path(rd, "tables/run_context.rds"))$limitations)))

# ---- Darwin Core packaging keeps every column ---------------------------------------------------------------
df <- data.frame(gbifID = c("1", "2", "3"), dynamicProperties = c('{"a":"x"}', "plain text", NA), eventType = "Survey", projectID = c("P1", NA, NA),
                 level0Gid = "BRA", publisher = "Some Org", environments = c("river", NA, ""), mysteryNum = c(1.5, NA, NA), decimalLatitude = -3, decimalLongitude = -60,
                 year = 2020, stringsAsFactors = FALSE)
dres <- quiet(app$write_dwca(df, file.path(td, "dwc_unit"), "Area U", list(creator = "T C", abstract = "null", title = "x"),
                             list(project = "p", run_id = "r", summary = "s", methods = c("m1", "m2"), details = list()), prefix = "t_"))
exu <- file.path(td, "dwc_unit_x"); utils::unzip(dres$zip, exdir = exu)
occu <- utils::read.delim(file.path(exu, "occurrence.txt"), quote = "", stringsAsFactors = FALSE, colClasses = "character", check.names = FALSE)
check("darwin core: no column is dropped (every input column is a field or inside dynamicProperties)",
      all(setdiff(names(df), c("environments", "mysteryNum")) %in% names(occu)) && !any(c("environments", "mysteryNum") %in% names(occu)) &&
      grepl("environments", occu$dynamicProperties[1]) && grepl("mysteryNum", occu$dynamicProperties[1]))
check("darwin core: existing dynamicProperties is merged, not lost", grepl('"a":"x"', occu$dynamicProperties[1], fixed = TRUE) &&
      grepl('"dynamicProperties_source":"plain text"', occu$dynamicProperties[2], fixed = TRUE) == FALSE && occu$dynamicProperties[2] == "plain text" && occu$dynamicProperties[3] == "")
check("darwin core: empty values are omitted from dynamicProperties", !grepl("null", occu$dynamicProperties[1], fixed = TRUE))
mxu <- paste(readLines(file.path(exu, "meta.xml")), collapse = "\n")
check("darwin core: eventType, publisher and GBIF projectID map to term URIs", grepl("dwc/terms/eventType", mxu, fixed = TRUE) && grepl("dc/terms/publisher", mxu, fixed = TRUE) && grepl("gbif.org/terms/1.0/projectId", mxu, fixed = TRUE))
check("darwin core: quoted 'null' text in the config is treated as not set", !grepl("<para>null</para>", paste(readLines(file.path(exu, "eml.xml")), collapse = ""), fixed = TRUE))

# second run reads the cache: no new download, no registry call
Sys.sleep(1.1); calls_before <- st$calls; reg_before <- st$registry_calls
rc2 <- quiet(app$run_assessment(cfg_file("run2.yaml", out = "res2"), root))
check("rerun: served from the cache without contacting GBIF", rc2 == 0L && st$calls == calls_before && st$registry_calls == reg_before)

# ---- failure modes of the dataset-type step ------------------------------------------------------------------------------
retry0 <- function(fn, what) fn()
check("registry: no datasets of the type is an error", { st$registry_keys <- list(character(0)); r <- errors_with(app$filter_records_by_dataset_type(data.frame(datasetKey = "a"), "SAMPLING_EVENT", retry0), "no datasets of type"); st$registry_keys <- NULL; r })
check("registry: records without datasetKey are an error", errors_with(app$filter_records_by_dataset_type(data.frame(x = 1), "SAMPLING_EVENT", retry0), "no datasetKey"))
check("events: records without eventID give an empty events table and a warning, not a failure", {
  e <- app$calculate_event_metrics(data.frame(area_id = "A", species = "x"), "A"); nrow(e$events) == 0 && e$summary$n_events == 0 })

cat(sprintf("\n%d/%d checks passed\n", sum(unlist(results)), length(results)))
quit(status = if (all(unlist(results))) 0 else 1)
