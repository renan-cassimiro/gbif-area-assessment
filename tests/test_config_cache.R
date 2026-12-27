#!/usr/bin/env Rscript
# Strict configuration, ISO dates, cache integrity, pending downloads, entry points,
# run metadata and multiple areas. GBIF is mocked; no network is used.
# Usage: Rscript tests/test_config_cache.R   (needs pandoc + LaTeX for the runs)

file_arg <- sub("^--file=", "", grep("^--file=", commandArgs(FALSE), value = TRUE))[1]
root <- normalizePath(file.path(dirname(file_arg), ".."), mustWork = TRUE)
Sys.setenv(GBIF_USER = "u", GBIF_PWD = "p", GBIF_EMAIL = "e@example.org")
suppressMessages(library(sf))
source(file.path(root, "tests", "helpers.R"))
app <- load_app("assessment", "raster")
invisible(app$setup_logging("ERROR"))
results <- list()
check <- function(name, expr) {
  ok <- tryCatch(isTRUE(expr), error = function(e) { cat("   error:", conditionMessage(e), "\n"); FALSE })
  results[[name]] <<- ok; cat(if (ok) "PASS" else "FAIL", "-", name, "\n")
}
errors_with <- function(expr, pattern) tryCatch({ force(expr); FALSE }, error = function(e) {
  ok <- grepl(pattern, conditionMessage(e)); if (!ok) cat("   got:", conditionMessage(e), "\n"); ok })
quiet <- function(expr) { zz <- file(nullfile(), "w"); sink(zz, type = "message"); on.exit({ sink(type = "message"); close(zz) }); force(expr) }
td <- tempfile("config_tests_"); dir.create(td)

# ---- mocks: two areas, records inside each polygon, one record without coordinates per area -------
st <- new.env(); st$requests <- 0L; st$wkt <- list()
fake_download <- function(..., format = "SIMPLE_CSV") {
  st$requests <- st$requests + 1L
  key <- sprintf("%07d-260101000000000", st$requests)
  st$wkt[[key]] <- as.character(list(...)[[1]]$geometry)
  structure(key, class = "occ_download")
}
fake_meta <- function(key, ...) list(status = "SUCCEEDED", doi = "10.15468/dl.fake", size = 1e6, totalRecords = 11)
fake_get <- function(key, path, ...) invisible(NULL)
fake_import <- function(key, path, ...) {
  bb <- st_bbox(st_as_sfc(st$wkt[[key]], crs = 4326))
  id <- as.numeric(substr(key, 1, 7)) * 100 + 1:11
  data.frame(gbifID = as.character(id), decimalLongitude = c(seq(bb[["xmin"]], bb[["xmax"]], length.out = 10), NA),
             decimalLatitude = c(seq(bb[["ymin"]], bb[["ymax"]], length.out = 10), NA), year = 2001:2011,
             species = rep(c("A a", "B b"), length.out = 11), genus = "A", family = "F", class = "Aves",
             datasetKey = "d1", stringsAsFactors = FALSE)
}
for (n in c("occ_download", "occ_download_meta", "occ_download_get", "occ_download_import")) {
  utils::assignInNamespace(n, switch(n, occ_download = fake_download, occ_download_meta = fake_meta,
                                     occ_download_get = fake_get, occ_download_import = fake_import), "rgbif")
}

# ---- fixtures: a project copy with its own configs, two areas -----------------------------------
proj <- file.path(td, "project with space")
dir.create(file.path(proj, "config"), recursive = TRUE)
invisible(file.copy(file.path(root, c("R", "report", "scripts", "DESCRIPTION")), proj, recursive = TRUE))
sq <- function(x) st_polygon(list(rbind(c(x, -4), c(x + 0.3, -4), c(x + 0.3, -3.7), c(x, -3.7), c(x, -4))))
dir.create(file.path(proj, "data"))
st_write(st_sf(name = c("North", "South"), geometry = st_sfc(sq(-60), sq(-59), crs = 4326)), file.path(proj, "data", "areas.gpkg"), quiet = TRUE)
base <- full_config(list(input = list(area = list(path = "data/areas.gpkg"))), "assessment")
save_cfg <- function(cfg, file) yaml::write_yaml(cfg, file, handlers = list(logical = yaml::verbatim_logical))
valid <- function(cfg) app$validate_config(cfg, proj)

# ---- strict configuration (BUG-03) ----------------------------------------------------------------
check("config: a complete configuration is accepted", is.list(valid(base)))
for (path in list(c(), "project", c("input", "area"), "gbif", c("gbif", "query"), c("gbif", "cache"), "analysis", "output",
                  c("output", "darwin_core"), "logging")) {
  bad <- base
  if (length(path)) bad[[c(path, "typo")]] <- 1 else bad$typo <- 1
  check(paste("config: unknown key rejected at", paste(c("root", path), collapse = ".")), errors_with(valid(bad), "unknown key.*typo"))
}
miss <- base; miss$analysis$top_n <- NULL
check("config: a missing key is rejected (no implicit default)", errors_with(valid(miss), "missing key.*analysis.top_n"))
typ <- base; typ$analysis$top_n <- "10"
check("config: wrong type rejected", errors_with(valid(typ), "analysis.top_n"))
for (k in c("method", "max_records", "page_size")) {
  bad <- base; bad$gbif$query[[k]] <- 1
  check(paste("config: search parameter rejected:", k), errors_with(valid(bad), "unknown key"))
}
check("config: unknown GBIF filter rejected", errors_with(app$normalize_gbif_filters(list(q = "x")), "unknown GBIF filter"))
check("config: repository YAMLs have exactly the expected keys", {
  keys <- function(x) if (is.list(x) && !is.null(names(x))) lapply(x[order(names(x))], keys)
  a <- yaml::read_yaml(file.path(root, "config", "assessment.yaml")); a$gbif$filters <- NULL
  f <- yaml::read_yaml(file.path(root, "config", "raster_filtering.yaml"))
  identical(keys(a)[c("input", "gbif", "analysis", "output")],
            keys(local({ t <- .templates$assessment; t$gbif$filters <- NULL; t }))[c("input", "gbif", "analysis", "output")]) &&
    identical(keys(f), keys(.templates$raster)) })

# ---- ISO dates (BUG-01) ---------------------------------------------------------------------------
for (nm in c("eventDate", "lastInterpreted")) {
  ok <- function(v) app$normalize_gbif_filters(stats::setNames(list(v), nm))[[nm]]
  check(paste(nm, "valid date and interval"), ok("2020-02-29") == "2020-02-29" && ok("2020-01-01,2020-12-31") == "2020-01-01,2020-12-31" &&
          ok(list(min = "2020-01-01", max = "2020-01-01")) == "2020-01-01,2020-01-01")
  bad <- list("2020", "2020-05", "2020-02-30", "2020-13-01", "2020-1-1", "2020-01-01,", "2020-01-01,2021-01-01,",
              "2021-01-01,2020-01-01", "2020,2020-05-01", list(min = "2020-01-01"), list(max = "2020-01-01"))
  check(paste(nm, "partial, impossible, incomplete and inverted values rejected"),
        all(vapply(bad, function(v) inherits(try(ok(v), silent = TRUE), "try-error"), NA)))
}
check("year and month keep their numeric rule", app$normalize_gbif_filters(list(year = list(min = 2000, max = 2001), month = 5L))$year == "2000,2001")

# ---- cache persistence (BUG-05) and old schema ----------------------------------------------------
cache <- file.path(td, "cache"); df <- data.frame(gbifID = c("1", "2"))
meta <- list(cache_key = "k", area_id = "A", cache_schema = 2L, n_records = 2L)
quiet(app$save_gbif_cache(cache, "k", df, meta))
check("cache: round trip", identical(app$load_gbif_cache(cache, "k")$records, df))
quiet(app$save_gbif_cache(cache, "k", df, meta)); quiet(app$save_gbif_cache(cache, "k", df, meta))
check("cache: every previous version is archived", length(list.files(file.path(cache, "k", "archive"), "records.rds", recursive = TRUE)) == 2)
n <- 0L
app$file.rename <- function(from, to) { n <<- n + 1L; if (n == 2L) FALSE else base::file.rename(from, to) }
check("cache: a failed move raises and leaves no valid entry",
      errors_with(quiet(app$save_gbif_cache(cache, "k2", df, meta)), "Could not move") && is.null(app$find_cached_query(cache, "k2")))
rm("file.rename", envir = app)
check("cache: no temporary files remain", length(list.files(cache, "^tmp_", recursive = TRUE)) == 0)
old <- meta; old$cache_schema <- 1L; old$cache_key <- "old"
quiet(app$save_gbif_cache(cache, "old", df, old))
check("cache: schema 1 entry rejected by both readers", errors_with(app$load_gbif_cache(cache, "old"), "mismatch") &&
        errors_with(app$load_filter_inputs(file.path(cache, "old")), "Unsupported cache_schema"))

# ---- pending downloads (BUG-06) -------------------------------------------------------------------
cfg <- valid(base)
area <- quiet(app$load_area(cfg$paths$area))
q <- app$build_gbif_query("North", st_geometry(area[1, ]), list(), cfg$gbif$query); q$cache_key <- app$build_cache_key(q)
work <- file.path(td, "work"); dir.create(work); pending <- file.path(work, "download_pending.yaml")
get_dl <- function() quiet(app$query_gbif_download(q, work, 1, 1))
bad <- c(malformed = "download_key: [", scalar = "abc", no_key = "cache_key: x",
         bad_key = paste0("download_key: abc\ncache_key: ", q$cache_key),
         other_query = "download_key: 0000009-260101000000000\ncache_key: other")
for (nm in names(bad)) {
  writeLines(bad[[nm]], pending); before <- st$requests
  check(paste("pending:", nm, "stops without a new request"), errors_with(get_dl(), "Invalid pending download") && st$requests == before)
}
st$wkt[["0000009-260101000000000"]] <- q$geometry
writeLines(c("download_key: 0000009-260101000000000", paste("cache_key:", q$cache_key)), pending); before <- st$requests
res <- get_dl()
check("pending: a valid request is resumed", res$meta$download_key == "0000009-260101000000000" && st$requests == before && file.exists(pending))

# ---- entry points (BUG-07), multiple areas (BUG-08), metadata and logs ----------------------------
save_cfg(base, file.path(proj, "config", "assessment.yaml"))
script <- function(name) file.path(proj, "scripts", name)
# sourced, from a working directory outside the project (mocks stay active)
other <- file.path(td, "elsewhere"); dir.create(other)
old_wd <- setwd(other)
sourced_ok <- tryCatch({ quiet(source(script("run_assessment.R"), local = new.env())); TRUE }, error = function(e) { cat(conditionMessage(e), "\n"); FALSE })
setwd(old_wd)
runs <- list.dirs(file.path(proj, "outputs"), recursive = FALSE); rd <- runs[grepl("^run_", basename(runs))][1]
check("entry point: source() from another directory runs the assessment", sourced_ok && !is.na(rd))
m <- yaml::read_yaml(file.path(rd, "run_metadata.yaml"))
check("multiple areas: both processed, removals counted per area", {
  rm_ <- read.csv(file.path(rd, "tables", "removed_records.csv")); s <- read.csv(file.path(rd, "tables", "area_summary.csv"))
  setequal(rm_$area_id, c("North", "South")) && all(rm_$n == 1) && all(s$n_processed == 10) })
check("metadata: one file with the required fields",
      length(list.files(rd, "run_metadata|run_status|run_context", recursive = TRUE)) == 1 && m$status == "completed" &&
        all(c("run_id", "started_at", "finished_at", "duration_seconds", "pipeline", "git", "environment", "config",
              "sources", "products", "limitations", "timings_seconds", "warnings", "lineage") %in% names(m)) &&
        all(file.exists(file.path(rd, unlist(m$products)))) && !anyNA(m$sources$retrieval[[1]]$download_doi))
check("effective configuration is the exact YAML used",
      identical(readLines(file.path(rd, "config_effective.yaml")), readLines(file.path(proj, "config", "assessment.yaml"))))
log <- readLines(list.files(file.path(rd, "logs"), full.names = TRUE))
check("log file has the events from the start, step times and total duration",
      any(grepl("Starting GBIF area assessment", log)) && any(grepl("Step finished: validate configuration", log)) &&
        any(grepl("completed successfully \\(", log)))

# Rscript from another directory, raster filtering from the cache of that run
Sys.sleep(1.1)
r <- terra::rast(nrows = 10, ncols = 20, xmin = -60.5, xmax = -58.5, ymin = -4.5, ymax = -3.5, crs = "EPSG:4326", vals = 1)
terra::writeRaster(r, file.path(proj, "data", "mask.tif"), datatype = "INT1U")
save_cfg(full_config(list(input = list(from_run = sub(paste0(proj, "/"), "", rd, fixed = TRUE)),
                          filters = list(spatial = list(raster = list(path = "data/mask.tif")))), "raster"),
         file.path(proj, "config", "raster_filtering.yaml"))
old_wd <- setwd(other); Sys.unsetenv(c("GBIF_USER", "GBIF_PWD", "GBIF_EMAIL"))
rc <- system2(file.path(R.home("bin"), "Rscript"), shQuote(script("run_raster_filtering.R")), stdout = FALSE, stderr = FALSE)
setwd(old_wd)
fd <- list.dirs(file.path(proj, "outputs", "raster_filtering"), recursive = FALSE)
check("entry point: Rscript from another directory runs raster filtering without credentials",
      rc == 0L && length(fd) == 1 && yaml::read_yaml(file.path(fd, "run_metadata.yaml"))$record_counts$n_retained == 20)
unlink(script("run_raster_filtering.R")); invisible(file.copy(file.path(root, "scripts", "run_raster_filtering.R"), script("run_raster_filtering.R")))
save_cfg(full_config(list(input = list(cache_entries = list("missing"))), "raster"), file.path(proj, "config", "raster_filtering.yaml"))
check("entry point: Rscript exits non-zero on failure",
      system2(file.path(R.home("bin"), "Rscript"), shQuote(script("run_raster_filtering.R")), stdout = FALSE, stderr = FALSE) != 0)

# ---- drawing utility (BUG-02) ---------------------------------------------------------------------
# run the script with the interactive map replaced by a fixed polygon
drawn <- readLines(script("draw_area.R"))
drawn <- sub("^area <- app\\$draw_area\\(\\)$", "area <- app$prepare_areas(sf::st_read(file.path(root, 'data', 'areas.gpkg'), quiet = TRUE)[1, ])", drawn)
writeLines(drawn, script("draw_area_test.R"))
check("draw_area: creates data/input when it does not exist", {
  quiet(suppressMessages(source(script("draw_area_test.R"), local = new.env())))
  file.exists(file.path(proj, "data", "input", "areas.gpkg")) })

cat(sprintf("\n%d/%d checks passed\n", sum(unlist(results)), length(results)))
quit(status = if (all(unlist(results))) 0 else 1)
