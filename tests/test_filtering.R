#!/usr/bin/env Rscript
# Deterministic tests for the filtering module (no GBIF access, no network).
# Usage (from anywhere):  Rscript tests/test_filtering.R
# Exits non-zero if any check fails. Needs pandoc + a LaTeX engine for the report checks.

file_arg <- sub("^--file=", "", grep("^--file=", commandArgs(FALSE), value = TRUE))[1]
root <- normalizePath(file.path(dirname(file_arg), ".."), mustWork = TRUE)
Sys.unsetenv(c("GBIF_USER", "GBIF_PWD", "GBIF_EMAIL"))   # filtering must not need credentials

app <- new.env(parent = globalenv())
for (f in sort(list.files(file.path(root, "R"), pattern = "\\.R$", full.names = TRUE))) sys.source(f, envir = app, keep.source = FALSE)
suppressMessages(library(sf))
invisible(app$setup_logging("ERROR"))

results <- list()
check <- function(name, expr) {
  ok <- tryCatch(isTRUE(expr), error = function(e) { cat("   error:", conditionMessage(e), "\n"); FALSE })
  results[[name]] <<- ok
  cat(if (ok) "PASS" else "FAIL", "-", name, "\n")
}
errors_with <- function(expr, pattern) tryCatch({ force(expr); FALSE }, error = function(e) {
  ok <- grepl(pattern, conditionMessage(e)); if (!ok) cat("   got:", conditionMessage(e), "\n"); ok })
quiet <- function(expr) { zz <- file(nullfile(), "w"); sink(zz, type = "message"); on.exit({ sink(type = "message"); close(zz) }); force(expr) }

td <- if (nzchar(Sys.getenv("KEEP_TMP"))) Sys.getenv("KEEP_TMP") else tempfile("filter_tests_")   # KEEP_TMP=<dir> keeps fixtures for debugging
unlink(td, recursive = TRUE); dir.create(td)

# ---- fixtures: rasters -------------------------------------------------------------
mk_raster <- function(file, crs = "EPSG:4326", datatype = "INT1U", vals = NULL, ext = c(-50, -40, -20, -10)) {
  r <- terra::rast(nrows = 10, ncols = 10, xmin = ext[1], xmax = ext[2], ymin = ext[3], ymax = ext[4], crs = crs)
  m <- matrix(2, 10, 10); m[, 1:3] <- 1; m[, 4:5] <- 3; m[1, 10] <- NA        # row 1 = northernmost
  terra::values(r) <- if (is.null(vals)) as.vector(t(m)) else vals
  terra::writeRaster(r, file, datatype = datatype, overwrite = TRUE)
  invisible(file)
}
r_ok <- mk_raster(file.path(td, "mask.tif"))
r_proj <- mk_raster(file.path(td, "mask_3857.tif"), crs = "EPSG:3857", ext = c(-5.5e6, -4.5e6, -2.3e6, -1.1e6))
r_nocrs <- mk_raster(file.path(td, "mask_nocrs.tif"), crs = "", ext = c(0, 2000, 0, 2000))   # terra assigns CRS84 to lon/lat-sized extents, so use a metric-sized extent
r_float <- mk_raster(file.path(td, "mask_float.tif"), datatype = "FLT8S", vals = rep(1.0000001, 100))

pts_df <- data.frame(
  gbifID = as.character(1:6), area_id = "A",
  decimalLongitude = c(-49.5, -45.5, -44.5, -40.5, -60, -45), decimalLatitude = c(-15.5, -15.5, -15.5, -10.5, -15, -5))
pts <- st_as_sf(pts_df, coords = c("decimalLongitude", "decimalLatitude"), crs = 4326, remove = FALSE)
#  1: value 1 (accepted) 2: value 3 (accepted) 3: value 2 (rejected) 4: NoData  5,6: outside extent

# ---- raster filter ----------------------------------------------------------------------
p_ok <- quiet(app$validate_raster_filter(list(enabled = TRUE, path = r_ok, accepted_values = c(1, 3)), root))
res <- quiet(app$apply_raster_filter(pts, p_ok))
check("raster: accepted values retained (1 and 3)", identical(sort(res$retained$gbifID), c("1", "2")))
check("raster: other valid value removed", any(res$removed$reason == "raster_value_not_accepted" & res$removed$n_removed == 1))
check("raster: NoData counted separately", any(res$removed$reason == "raster_nodata" & res$removed$n_removed == 1))
check("raster: out-of-extent counted separately", any(res$removed$reason == "outside_raster_extent" & res$removed$n_removed == 2))
check("raster: derived raster_value column holds cell codes", identical(sort(res$retained$raster_value), c(1, 3)))
check("raster: original columns preserved", all(names(pts) %in% names(res$retained)))
pts_clash <- pts; pts_clash$raster_value <- "orig"
check("raster: name collision does not overwrite original field",
      { rr <- quiet(app$apply_raster_filter(pts_clash, p_ok)); all(rr$retained$raster_value == "orig") && "raster_value_derived" %in% names(rr$retained) })
p_float <- quiet(app$validate_raster_filter(list(enabled = TRUE, path = r_float, accepted_values = 1), root))
check("raster: exact matching (1 does not match 1.0000001)", nrow(quiet(app$apply_raster_filter(pts[1, ], p_float))$retained) == 0)
p_float2 <- quiet(app$validate_raster_filter(list(enabled = TRUE, path = r_float, accepted_values = 1.0000001), root))
check("raster: exact matching (1.0000001 matches itself)", nrow(quiet(app$apply_raster_filter(pts[1, ], p_float2))$retained) == 1)

# categorical raster: codes (not labels) are compared
r_cat <- terra::rast(r_ok); levels(r_cat) <- data.frame(id = 1:3, label = c("a", "b", "c"))
r_cat_file <- file.path(td, "mask_cat.tif"); terra::writeRaster(r_cat, r_cat_file, datatype = "INT1U", overwrite = TRUE)
p_cat <- quiet(app$validate_raster_filter(list(enabled = TRUE, path = r_cat_file, accepted_values = c(1, 3)), root))
check("raster: categorical raster matched by raw codes", identical(sort(quiet(app$apply_raster_filter(pts, p_cat))$retained$gbifID), c("1", "2")))

# ---- CRS policy (CIDI 4.1: EPSG:4326 only, no automatic reprojection) -----------------------
check("crs: projected raster is rejected with a clear error",
      errors_with(app$validate_raster_filter(list(enabled = TRUE, path = r_proj, accepted_values = 1), root), "must be EPSG:4326"))
check("crs: raster without CRS is rejected",
      errors_with(app$validate_raster_filter(list(enabled = TRUE, path = r_nocrs, accepted_values = 1), root), "no CRS"))

# ---- configuration errors ---------------------------------------------------------------------
v <- function(node) app$validate_raster_filter(c(list(enabled = TRUE, path = r_ok), node), root)
check("config: empty accepted_values rejected", errors_with(v(list(accepted_values = list())), "non-empty"))
check("config: string accepted_values rejected", errors_with(v(list(accepted_values = c("a", "b"))), "category-label"))
check("config: non-finite accepted_values rejected", errors_with(v(list(accepted_values = c(1, NaN))), "finite"))
check("config: ranges/thresholds not supported", errors_with(v(list(accepted_values = 1, min = 0)), "unsupported raster filter option"))
check("config: missing raster file rejected", errors_with(app$validate_raster_filter(list(enabled = TRUE, path = file.path(td, "nope.tif"), accepted_values = 1), root), "not found"))

# ---- fixtures: cache entries -----------------------------------------------------------------------
wkt <- function(x0, x1, y0, y1) sprintf("POLYGON((%s %s, %s %s, %s %s, %s %s, %s %s))", x0, y0, x1, y0, x1, y1, x0, y1, x0, y0)
make_entry <- function(root_dir, area_id, df, wkt_str, key = NULL, n_meta = NULL, schema = 1L) {
  key <- key %||% rlang::hash(area_id)
  meta <- list(cache_key = key, area_id = area_id, cache_schema = schema, n_records = n_meta %||% nrow(df),
               geometry_wkt = wkt_str, filters = list(basisOfRecord = "PRESERVED_SPECIMEN"), queried_at = "2026-01-01T00:00:00+0000")
  app$save_gbif_cache(root_dir, key, df, meta)
  file.path(root_dir, key)
}
`%||%` <- function(x, y) if (is.null(x)) y else x
cache_root <- file.path(td, "cache"); dir.create(cache_root)
grid <- expand.grid(col = 1:10, row = 1:10)                                  # one point per raster cell
cell_df <- data.frame(gbifID = as.character(seq_len(100)), decimalLongitude = -50 + grid$col - 0.5,
                      decimalLatitude = -10 - grid$row + 0.5, year = 2000 + (seq_len(100) %% 20),
                      species = paste("Gen", seq_len(100) %% 7, "sp", seq_len(100) %% 7), genus = paste("Gen", seq_len(100) %% 7),
                      family = paste("Fam", seq_len(100) %% 3), class = "Aves", basisOfRecord = "PRESERVED_SPECIMEN", stringsAsFactors = FALSE)
A <- rbind(cell_df, data.frame(gbifID = c("bad1", "bad2"), decimalLongitude = c(-45, -45), decimalLatitude = c(NA, 95),
                               year = 2001, species = "X y", genus = "X", family = "F", class = "Aves", basisOfRecord = "PRESERVED_SPECIMEN"))
B <- data.frame(gbifID = paste0("b", 1:8), decimalLongitude = c(-49.5, -48.5, -47.5, -44.5, -43.5, -42.5, -60, -70),
                decimalLatitude = rep(-15.5, 8), year = 2010, species = paste("B sp", 1:8), genus = "B", family = "FB", class = "Mammalia",
                basisOfRecord = "PRESERVED_SPECIMEN", stringsAsFactors = FALSE)
eA <- make_entry(cache_root, "area_A", A, wkt(-50, -40, -20, -10))
eB <- make_entry(cache_root, "area_B", B, wkt(-50, -40, -20, -10))
cache_md5 <- function(es) unlist(lapply(es, function(e) tools::md5sum(file.path(e, c("records.rds", "meta.yaml")))))
md5_before <- cache_md5(c(eA, eB))

# ---- loader ---------------------------------------------------------------------------------------------
check("loader: multiple entries keep area_id and key", { l <- quiet(app$load_filter_inputs(c(eA, eB)))
  identical(sort(l$inputs$area_id), c("area_A", "area_B")) && all(nchar(l$inputs$cache_key) == 32) })
check("loader: missing directory fails clearly", errors_with(app$load_filter_inputs(file.path(td, "missing")), "not found"))
tmp_e <- file.path(td, "cache_bad"); dir.create(tmp_e)
dirs <- function(name) { d <- file.path(tmp_e, name); dir.create(d, recursive = TRUE); file.copy(file.path(eA, c("records.rds", "meta.yaml")), d); d }
d1 <- dirs("nometa"); file.remove(file.path(d1, "meta.yaml"))
check("loader: missing meta.yaml fails clearly", errors_with(app$load_filter_inputs(d1), "missing meta.yaml"))
d2 <- dirs(rlang::hash("other")); check("loader: key/dir name mismatch fails", errors_with(app$load_filter_inputs(d2), "does not match the directory"))
d3 <- dirs("nrows"); m <- yaml::read_yaml(file.path(d3, "meta.yaml")); m$n_records <- 5; yaml::write_yaml(m, file.path(d3, "meta.yaml"))
check("loader: row count mismatch fails", errors_with(app$load_filter_inputs(d3), "Row count mismatch"))
d4 <- dirs("schema"); m <- yaml::read_yaml(file.path(d4, "meta.yaml")); m$cache_schema <- 99L; yaml::write_yaml(m, file.path(d4, "meta.yaml"))
check("loader: unsupported schema fails", errors_with(app$load_filter_inputs(d4), "Unsupported cache_schema"))
d5 <- dirs("noarea"); m <- yaml::read_yaml(file.path(d5, "meta.yaml")); m$area_id <- NULL; yaml::write_yaml(m, file.path(d5, "meta.yaml"))
check("loader: missing area_id fails", errors_with(app$load_filter_inputs(d5), "no area_id"))
d6 <- dirs("dup"); m <- yaml::read_yaml(file.path(d6, "meta.yaml")); m$cache_key <- "abc"; yaml::write_yaml(m, file.path(d6, "meta.yaml"))
check("loader: duplicate area_id fails", errors_with(app$load_filter_inputs(c(eA, d6)), "Duplicate area_id"))
check("loader: duplicate directory in config fails",
      errors_with(app$validate_filter_config(list(input = list(cache_entries = c(eA, eA)), filters = list(spatial = list(raster = list(enabled = TRUE, path = r_ok, accepted_values = 1)))), root), "duplicate"))

# ---- orchestrator -----------------------------------------------------------------------------------------
write_cfg <- function(name, entries = c(eA, eB), accepted = "[1, 3]", raster = r_ok, extra = "", level = "ERROR") {
  f <- file.path(td, name)
  writeLines(c("project:", "  name: test_filtering", "input:", "  cache_entries:", paste0("    - \"", entries, "\""),
               "filters:", "  spatial:", "    raster:", "      enabled: true", paste0("      path: \"", raster, "\""),
               paste0("      accepted_values: ", accepted), extra,
               "analysis:", "  density_cell_km: 100", paste0("output:\n  directory: \"", file.path(td, "out"), "\""), "logging:", paste0("  level: ", level)), f)
  f
}
run_dir_of <- function() { d <- list.dirs(file.path(td, "out"), recursive = FALSE); d[order(d)][length(d)] }
status_of <- function(d) yaml::read_yaml(file.path(d, "run_status.yaml"))

rc <- quiet(app$run_filtering(write_cfg("ok.yaml"), root)); rd <- run_dir_of()
check("run: completes (exit 0) and status=completed", rc == 0L && identical(status_of(rd)$status, "completed"))
exp_files <- c("config_original.yaml", "config_effective.yaml", "run_status.yaml",
  "tables/input_entries.csv", "tables/profile_raw.csv", "tables/profile_before_filter.csv", "tables/profile_after_filter.csv",
  "tables/filter_summary.csv", "tables/removed_records.csv", "tables/run_context.rds", "spatial/gbif_filtered_records.parquet", "spatial/areas.parquet",
  "report/filtering_report.pdf")
cat("   logs:", list.files(file.path(rd, "logs")), "| files exist:", all(file.exists(file.path(rd, exp_files))), "\n")
check("run: expected files are produced", all(file.exists(file.path(rd, c("config_original.yaml", "config_effective.yaml", "run_status.yaml",
  "tables/input_entries.csv", "tables/profile_raw.csv", "tables/profile_before_filter.csv", "tables/profile_after_filter.csv",
  "tables/filter_summary.csv", "tables/removed_records.csv", "tables/run_context.rds", "spatial/gbif_filtered_records.parquet", "spatial/areas.parquet",
  "report/filtering_report.pdf"))) ) && length(list.files(file.path(rd, "logs"), "\\.log$")) == 1)
fs <- read.csv(file.path(rd, "tables/filter_summary.csv")); rem <- read.csv(file.path(rd, "tables/removed_records.csv"))
a_tv <- fs[fs$area_id == "area_A" & fs$filter_id == "technical_validation", ]
a_rf <- fs[fs$area_id == "area_A" & fs$filter_id == "spatial.raster", ]
check("run: technical validation counted separately (A: 102 -> 100)", a_tv$n_input == 102 && a_tv$n_retained == 100)
check("run: raster stage denominator is post-validation (A: 100 -> 50)", a_rf$n_input == 100 && a_rf$n_retained == 50 && a_rf$n_removed == 50)
check("run: removal reasons separated per stage", all(c("technical_validation", "spatial.raster") %in% rem$filter_id) &&
      rem$n_removed[rem$area_id == "area_A" & rem$reason == "raster_nodata"] == 1)
b_rf <- fs[fs$area_id == "area_B" & fs$filter_id == "spatial.raster", ]
check("run: area B summarised separately (8 in, 3 retained, 2 outside raster)", b_rf$n_input == 8 && b_rf$n_retained == 3 &&
      rem$n_removed[rem$area_id == "area_B" & rem$reason == "outside_raster_extent"] == 2)
ie <- read.csv(file.path(rd, "tables/input_entries.csv"))
check("run: input_entries keeps area_id and cache keys", identical(sort(ie$area_id), c("area_A", "area_B")) && all(nchar(ie$cache_key) == 32))
pa <- read.csv(file.path(rd, "tables/profile_after_filter.csv")); pb <- read.csv(file.path(rd, "tables/profile_before_filter.csv"))
check("run: before/after profiles share columns and areas", identical(names(pa), names(pb)) && identical(pa$area_id, pb$area_id) && pa$n_records[1] == 50)
gp <- arrow::read_parquet(file.path(rd, "spatial/gbif_filtered_records.parquet"))
check("run: filtered GeoParquet has the retained records with raster_value", nrow(gp) == 53 && "raster_value" %in% names(gp) && "geometry" %in% names(gp))
check("run: raw cache files unchanged after successful run", identical(cache_md5(c(eA, eB)), md5_before) && isTRUE(status_of(rd)$inputs_unchanged))
check("run: GBIF client was never loaded", !"rgbif" %in% loadedNamespaces())

Sys.sleep(1.1)
rc0 <- quiet(app$run_filtering(write_cfg("empty.yaml", accepted = "[99]", level = "WARN"), root)); rd0 <- run_dir_of()
if (rc0 != 0L) cat("   empty-run status:", unlist(status_of(rd0)[c("status", "error")]), "\n")
check("empty result: completed with valid status and report", rc0 == 0L && identical(status_of(rd0)$status, "completed") &&
      status_of(rd0)$n_retained == 0 && file.exists(file.path(rd0, "report/filtering_report.pdf")))
check("empty result: warning logged", any(grepl("No records remain", readLines(list.files(file.path(rd0, "logs"), full.names = TRUE)))))

Sys.sleep(1.1)
bad_entry <- file.path(td, "cache_bad", "nrows")
rc1 <- quiet(app$run_filtering(write_cfg("bad_data.yaml", entries = c(eA, bad_entry)), root)); rd1 <- run_dir_of()
check("failure: non-zero status, run_status=failed, no PDF", rc1 == 1L && identical(status_of(rd1)$status, "failed") &&
      !file.exists(file.path(rd1, "report/filtering_report.pdf")))
check("failure: raw cache files unchanged", identical(cache_md5(c(eA, eB)), md5_before))
check("failure: unsupported filter category (quality) rejected before running",
      errors_with(app$validate_filter_config(list(input = list(cache_entries = eA), filters = list(quality = list(x = list(enabled = TRUE)))), root), "unsupported filter categor"))
check("failure: projected raster aborts the run", { Sys.sleep(1.1); quiet(app$run_filtering(write_cfg("proj.yaml", raster = r_proj), root)) == 1L })

# exit status of the real command line
status_cli <- suppressWarnings(system2("Rscript", c(file.path(root, "scripts", "filter.R"), write_cfg("cli_bad.yaml", entries = file.path(td, "missing"))),
                                       stdout = FALSE, stderr = FALSE))
check("cli: scripts/filter.R exits non-zero on failure", status_cli != 0)
check("cli: filtering code does not call rgbif functions",
      !any(grepl("rgbif::", readLines(file.path(root, "R", "filtering.R")), fixed = TRUE)) &&
      !any(grepl("rgbif|occ_download", readLines(file.path(root, "scripts", "filter.R")))))

cat(sprintf("\n%d/%d checks passed\n", sum(unlist(results)), length(results)))
quit(status = if (all(unlist(results))) 0 else 1)
