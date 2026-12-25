#!/usr/bin/env Rscript
# Tests for event-level filtering of sampling-event cache entries (no GBIF access).
# Usage: Rscript tests/test_filtering_events.R   (needs terra, arrow, zip, rgbif; pandoc + LaTeX for the report)

file_arg <- sub("^--file=", "", grep("^--file=", commandArgs(FALSE), value = TRUE))[1]
root <- normalizePath(file.path(dirname(file_arg), ".."), mustWork = TRUE)
Sys.unsetenv(c("GBIF_USER", "GBIF_PWD", "GBIF_EMAIL"))
app <- new.env(parent = globalenv())
for (f in sort(list.files(file.path(root, "R"), pattern = "\\.R$", full.names = TRUE))) sys.source(f, envir = app, keep.source = FALSE)
invisible(app$setup_logging("ERROR"))
`%||%` <- function(x, y) if (is.null(x)) y else x
results <- list()
check <- function(name, expr) {
  ok <- tryCatch(isTRUE(expr), error = function(e) { cat("   error:", conditionMessage(e), "\n"); FALSE })
  results[[name]] <<- ok; cat(if (ok) "PASS" else "FAIL", "-", name, "\n")
}
quiet <- function(expr) { zz <- file(nullfile(), "w"); sink(zz, type = "message"); on.exit({ sink(type = "message"); close(zz) }); force(expr) }
td <- if (nzchar(Sys.getenv("KEEP_TMP"))) Sys.getenv("KEEP_TMP") else tempfile("filter_events_")
unlink(td, recursive = TRUE); dir.create(td)

# raster: columns 1-3 = 1, 4-5 = 3 (accepted: 1 and 3), others = 2 (rejected)
r <- terra::rast(nrows = 10, ncols = 10, xmin = -50, xmax = -40, ymin = -20, ymax = -10, crs = "EPSG:4326")
m <- matrix(2, 10, 10); m[, 1:3] <- 1; m[, 4:5] <- 3
terra::values(r) <- as.vector(t(m)); rfile <- file.path(td, "mask.tif"); terra::writeRaster(r, rfile, datatype = "INT1U")
lon <- function(col) -50 + col - 0.5
lat <- function(row) -10 - row + 0.5
wkt <- "POLYGON((-50 -20, -40 -20, -40 -10, -50 -10, -50 -20))"

mk_events <- function(ds, spec, proto) {   # spec: list(event_id = c(col, col, ...)), one record per column given
  do.call(rbind, lapply(names(spec), function(ev) {
    cols <- spec[[ev]]
    data.frame(datasetKey = ds, eventID = ev, parentEventID = paste0(ds, "_parent"), samplingProtocol = proto,
               decimalLongitude = lon(cols), decimalLatitude = lat(3), stringsAsFactors = FALSE)
  }))
}
finish <- function(d, id0) {
  n <- nrow(d); d$gbifID <- as.character(id0 + seq_len(n)); d$year <- 2010 + (seq_len(n) %% 5); d$basisOfRecord <- "HUMAN_OBSERVATION"
  d$kingdom <- "Animalia"; d$class <- "Aves"; d$family <- paste0("Fam", seq_len(n) %% 3); d$genus <- paste0("Gen", seq_len(n) %% 4)
  d$species <- paste0("Gen", seq_len(n) %% 4, " sp", seq_len(n) %% 6); d
}
A <- finish(mk_events("ds-A", list(E1 = c(1, 1, 2, 2), E2 = c(8, 8, 9, 9), E3 = c(1, 1, 8, 8), E4 = c(4, 4, 4, 4), E5 = c(7, 7, 7, 7), E6 = c(5, 5, 5, 5)),
                      "pitfall"), 1e9)
B <- finish(mk_events("ds-B", list(F1 = c(2, 3), F2 = c(9, 10)), "plot"), 2e9)
# occurrence-type entry (no dataset_type, no event columns)
O <- finish(data.frame(decimalLongitude = lon(c(1, 2, 8)), decimalLatitude = lat(5)), 3e9)

cache_root <- file.path(td, "cache"); dir.create(cache_root)
entry <- function(area_id, df, extra = list()) {
  key <- rlang::hash(area_id)
  meta <- c(list(cache_key = key, area_id = area_id, cache_schema = 1L, n_records = nrow(df), geometry_wkt = wkt,
                 filters = list(), queried_at = "2026-01-01T00:00:00+0000", method = "download"), extra)
  app$save_gbif_cache(cache_root, key, df, meta); file.path(cache_root, key)
}
se <- list(dataset_type = "SAMPLING_EVENT", download_format = "DWCA", download_doi = "10.15468/dl.fake")
eA <- entry("area_A", A, se); eB <- entry("area_B", B, se); eO <- entry("area_O", O)

write_cfg <- function(name, entries, label = NULL) {
  f <- file.path(td, name)
  writeLines(c("project:", "  name: test_events_filter", "input:", "  cache_entries:", paste0("    - \"", entries, "\""),
               "filters:", "  spatial:", "    raster:", "      enabled: true", paste0("      path: \"", rfile, "\""), "      accepted_values: [1, 3]",
               "analysis:", "  density_cell_km: 100", "output:", paste0("  directory: \"", file.path(td, sub("\\.yaml$", "", name)), "\""),
               "  spatial_format: geoparquet", "logging:", "  level: ERROR"), f)
  f
}
run <- function(name, entries) { rc <- quiet(app$run_filtering(write_cfg(name, entries), root)); d <- list.dirs(file.path(td, sub("\\.yaml$", "", name)), recursive = FALSE); list(rc = rc, dir = d[1]) }
md5 <- function(es) unlist(lapply(es, function(e) tools::md5sum(file.path(e, c("records.rds", "meta.yaml")))))
md5_before <- md5(c(eA, eB, eO))

# ---- sampling-event run -------------------------------------------------------------------------
r1 <- run("ev1.yaml", c(eA, eB)); rd <- r1$dir
check("events run: completes", r1$rc == 0L && identical(yaml::read_yaml(file.path(rd, "run_status.yaml"))$status, "completed"))
tab <- function(n) read.csv(file.path(rd, "tables", paste0(n, ".csv")), stringsAsFactors = FALSE)
check("events run: event tables are written", all(file.exists(file.path(rd, "tables", paste0(c("events_comparison", "events_before_filter", "events_after_filter",
      "events_summary_before", "events_summary_after", "events_protocols_after"), ".csv")))))
cmp <- tab("events_comparison"); ca <- cmp[cmp$area_id == "area_A", ]; cb <- cmp[cmp$area_id == "area_B", ]
check("comparison: area A has 6 events before, 4 after, 2 lost, 1 partially filtered",
      ca$n_events_before == 6 && ca$n_events_after == 4 && ca$n_events_lost == 2 && ca$n_events_partially_filtered == 1 && isTRUE(all.equal(ca$pct_events_retained, 100 * 4 / 6)))
check("comparison: area B has 2 events before, 1 after, 1 lost, none partial", cb$n_events_before == 2 && cb$n_events_after == 1 && cb$n_events_lost == 1 && cb$n_events_partially_filtered == 0)
check("comparison: records inside events are counted before and after (A: 24 -> 14)", ca$n_event_records_before == 24 && ca$n_event_records_after == 14)
ea <- tab("events_after_filter"); e3 <- ea[ea$eventID == "E3", ]
check("events after filter: E3 is partially filtered (4 -> 2); retained events are not", nrow(ea) == 5 && e3$partially_filtered && e3$n_records_before == 4 && e3$n_records == 2 &&
      !any(ea$partially_filtered[ea$eventID != "E3"]))
check("events after filter: lost events are absent", !any(c("E2", "E5", "F2") %in% ea$eventID) && all(c("E1", "E3", "E4", "E6", "F1") %in% ea$eventID))
eb <- tab("events_before_filter")
check("events before filter: all 8 events with their protocol and parent", nrow(eb) == 8 && all(c("samplingProtocol", "parentEventID", "decimalLongitude") %in% names(eb)))
ie <- tab("input_entries")
check("input entries record the dataset type and download format", all(ie$dataset_type == "SAMPLING_EVENT") && all(ie$download_format == "DWCA"))
pe <- arrow::read_parquet(file.path(rd, "spatial", "gbif_filtered_events.parquet"))
check("spatial: gbif_filtered_events layer has one point per retained event", nrow(pe) == 5 && "geometry" %in% names(pe) && file.exists(file.path(rd, "spatial", "gbif_filtered_records.parquet")))
ctx <- readRDS(file.path(rd, "tables", "run_context.rds"))
check("report: events context and limitations are present and the PDF is produced", !is.null(ctx$events) && any(grepl("lost when all its records|an event is lost", ctx$limitations)) &&
      file.exists(file.path(rd, "report", "filtering_report.pdf")))
check("cache files are unchanged", identical(md5(c(eA, eB, eO)), md5_before))

# ---- occurrence-only entries: nothing event-related -------------------------------------------------------
Sys.sleep(1.1)
r2 <- run("occ.yaml", c(eO)); rd2 <- r2$dir
check("occurrence-only run: completes with no event tables, layer or report section",
      r2$rc == 0L && !any(grepl("^events_", list.files(file.path(rd2, "tables")))) && !file.exists(file.path(rd2, "spatial", "gbif_filtered_events.parquet")) &&
      is.null(readRDS(file.path(rd2, "tables", "run_context.rds"))$events))

# ---- mixed entries: events only where the cache says so --------------------------------------------------------
Sys.sleep(1.1)
r3 <- run("mixed.yaml", c(eA, eO)); rd3 <- r3$dir
cm <- read.csv(file.path(rd3, "tables", "events_comparison.csv"), stringsAsFactors = FALSE)
check("mixed run: event analysis runs; the occurrence area has zero events", r3$rc == 0L && cm$n_events_before[cm$area_id == "area_A"] == 6 &&
      cm$n_events_before[cm$area_id == "area_O"] == 0 && cm$n_events_after[cm$area_id == "area_O"] == 0)

cat(sprintf("\n%d/%d checks passed\n", sum(unlist(results)), length(results)))
quit(status = if (all(unlist(results))) 0 else 1)
