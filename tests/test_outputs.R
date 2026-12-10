#!/usr/bin/env Rscript
# Tests for GeoParquet/GPKG output, Darwin Core archives, run labels and run lineage (assessment -> filtering).
# No GBIF access: the cache is pre-populated so the assessment run only reads it.
# Usage:  Rscript tests/test_outputs.R   (needs arrow, zip, rgbif, terra; pandoc + LaTeX for the reports)

file_arg <- sub("^--file=", "", grep("^--file=", commandArgs(FALSE), value = TRUE))[1]
root <- normalizePath(file.path(dirname(file_arg), ".."), mustWork = TRUE)
Sys.unsetenv(c("GBIF_USER", "GBIF_PWD", "GBIF_EMAIL"))
app <- new.env(parent = globalenv())
for (f in sort(list.files(file.path(root, "R"), pattern = "\\.R$", full.names = TRUE))) sys.source(f, envir = app, keep.source = FALSE)
suppressMessages(library(sf))
invisible(app$setup_logging("ERROR"))
`%||%` <- function(x, y) if (is.null(x)) y else x
results <- list()
check <- function(name, expr) {
  ok <- tryCatch(isTRUE(expr), error = function(e) { cat("   error:", conditionMessage(e), "\n"); FALSE })
  results[[name]] <<- ok; cat(if (ok) "PASS" else "FAIL", "-", name, "\n")
}
errors_with <- function(expr, pattern) tryCatch({ force(expr); FALSE }, error = function(e) {
  ok <- grepl(pattern, conditionMessage(e)); if (!ok) cat("   got:", conditionMessage(e), "\n"); ok })
quiet <- function(expr) { zz <- file(nullfile(), "w"); sink(zz, type = "message"); on.exit({ sink(type = "message"); close(zz) }); force(expr) }
td <- if (nzchar(Sys.getenv("KEEP_TMP"))) Sys.getenv("KEEP_TMP") else tempfile("output_tests_")
unlink(td, recursive = TRUE); dir.create(td)

# ---- fixtures -------------------------------------------------------------------------------------
mk <- function(x, y, w, h) st_polygon(list(rbind(c(x, y), c(x + w, y), c(x + w, y + h), c(x, y + h), c(x, y))))
areas <- st_sf(name = c("Area A", "Area B"), geometry = st_sfc(mk(-47.9, -15.9, 0.4, 0.3), mk(-47.3, -15.8, 0.2, 0.2), crs = 4326))
gpkg <- file.path(td, "areas.gpkg"); st_write(areas, gpkg, quiet = TRUE)
r <- terra::rast(nrows = 20, ncols = 20, xmin = -48, xmax = -47, ymin = -16, ymax = -15.5, crs = "EPSG:4326")
m <- matrix(2, 20, 20); m[, 1:10] <- 1; terra::values(r) <- as.vector(t(m))        # west half = 1, east half = 2
rfile <- file.path(td, "zones.tif"); terra::writeRaster(r, rfile, datatype = "INT1U")

cfg_text <- function(label = "purus_b1", format = "geoparquet", dwc = TRUE, out = "results") c(
  "project:", "  name: test_outputs", "input:", "  area:", "    mode: gpkg", paste0("    path: \"", gpkg, "\""),
  "gbif:", "  filters:", "    basisOfRecord: [PRESERVED_SPECIMEN]", "  query:", "    method: search",
  "  cache:", paste0("    directory: \"", file.path(td, "cache"), "\""),
  "analysis:", "  density_cell_km: 5",
  "output:", paste0("  directory: \"", file.path(td, out), "\""), if (!is.null(label)) paste0("  run_label: ", label),
  paste0("  spatial_format: ", format),
  if (dwc) c("  darwin_core:", "    enabled: true", "    creator: \"Test Creator\"", "    institution: \"Test Institute\"", "    email: \"test@example.org\"") ,
  "logging:", "  level: ERROR")
write_cfg <- function(name, ...) { f <- file.path(td, name); writeLines(cfg_text(...), f); f }
cfg0 <- app$validate_config(app$read_config(write_cfg("fixture.yaml")), root)
ar <- quiet(app$load_area(cfg0$paths$area, NULL, NULL, FALSE))
set.seed(7)
n_by_area <- c(40, 25)
for (i in 1:2) {
  q <- app$build_gbif_query(ar$area_id[i], st_geometry(ar[i, ]), cfg0$gbif$filters_normalized, cfg0$gbif$query)
  key <- app$build_cache_key(q); bb <- st_bbox(ar[i, ]); n <- n_by_area[i]
  rec <- data.frame(gbifID = as.character(1e9 + i * 1e5 + seq_len(n)),
    decimalLongitude = runif(n, bb["xmin"], bb["xmax"]), decimalLatitude = runif(n, bb["ymin"], bb["ymax"]),
    year = sample(2005:2020, n, TRUE), basisOfRecord = "PRESERVED_SPECIMEN", kingdom = "Animalia",
    class = sample(c("Aves", "Mammalia"), n, TRUE), family = sample(paste0("Fam", 1:4), n, TRUE),
    genus = sample(paste0("Gen", 1:6), n, TRUE), species = paste0("Gen", 1:6, " sp", 1:6)[sample(6, n, TRUE)],
    scientificName = "Gen sp", datasetKey = "11111111-2222-3333-4444-555555555555", license = "CC_BY_4_0",
    mysteryCol = paste0("note,\t\"x\"", seq_len(n)), stringsAsFactors = FALSE)
  meta <- list(cache_key = key, area_id = q$area_id, tool_version = "0.1.0", cache_schema = 1L, geometry_wkt = q$geometry,
               filters = q$filters, queried_at = "2026-01-01T00:00:00+0000", n_records = n, n_total_without_filters = n + 5)
  app$save_gbif_cache(cfg0$paths$cache, key, rec, meta)
}
assess_dirs <- function(out) list.dirs(file.path(td, out), recursive = FALSE)
status_of <- function(d) yaml::read_yaml(file.path(d, "run_status.yaml"))

# ---- assessment run: label, GeoParquet, Darwin Core ----------------------------------------------------
rc <- quiet(app$run_assessment(write_cfg("a1.yaml", out = "res_a1"), root)); ra <- assess_dirs("res_a1")[1]
check("assessment: completes", rc == 0L && identical(status_of(ra)$status, "completed"))
check("label: run directory and log carry the label prefix", startsWith(basename(ra), "purus_b1_run_") &&
      any(grepl("^purus_b1_run_.*\\.log$", list.files(file.path(ra, "logs")))))
lin <- status_of(ra)$lineage
check("lineage: status has type, label and cache keys per area", identical(lin$run_type, "assessment") && identical(lin$run_label, "purus_b1") &&
      setequal(names(lin$cache_keys), c("Area A", "Area B")) && all(nchar(unlist(lin$cache_keys)) == 32))
check("geoparquet: one file per layer", all(file.exists(file.path(ra, "spatial", c("areas.parquet", "gbif_records.parquet", "gbif_density.parquet")))) &&
      !file.exists(file.path(ra, "spatial", "gbif_area_assessment.gpkg")))
pq <- arrow::read_parquet(file.path(ra, "spatial/gbif_records.parquet"), as_data_frame = FALSE)
geo <- pq$schema$metadata$geo
check("geoparquet: geo metadata is 1.0.0 with WKB geometry and Point type",
      grepl('"version":"1.0.0"', geo, fixed = TRUE) && grepl('"encoding":"WKB"', geo, fixed = TRUE) && grepl('"Point"', geo, fixed = TRUE))
check("geoparquet: row count equals processed records and list columns are absent", pq$num_rows == 65 && !"lst" %in% names(pq))
py <- Sys.which("python3")
if (nzchar(py) && system2(py, c("-c", shQuote("import geopandas, pyarrow")), stdout = FALSE, stderr = FALSE) == 0) {
  out <- system2(py, c("-c", shQuote(sprintf("import geopandas as g; d=g.read_parquet(r'%s'); print(len(d), d.crs.to_string(), d.geom_type.iloc[0])",
                                             file.path(ra, "spatial/gbif_records.parquet")))), stdout = TRUE, stderr = FALSE)
  check("geoparquet: geopandas reads it (65 points, CRS84)", identical(out, "65 OGC:CRS84 Point"))
} else cat("SKIP - geopandas not available\n")

zA <- file.path(ra, "darwincore", "purus_b1_Area_A_dwca.zip")
check("darwin core: one archive per area", file.exists(zA) && file.exists(file.path(ra, "darwincore", "purus_b1_Area_B_dwca.zip")))
ex <- file.path(td, "dwca_A"); utils::unzip(zA, exdir = ex)
check("darwin core: archive has the four files", setequal(list.files(ex), c("eml.xml", "meta.xml", "occurrence.txt", "provenance.yaml")))
occ <- utils::read.delim(file.path(ex, "occurrence.txt"), quote = "", stringsAsFactors = FALSE, check.names = FALSE, colClasses = "character")
check("darwin core: occurrence.txt has one row per record, gbifID first, dynamicProperties last",
      nrow(occ) == 40 && names(occ)[1] == "gbifID" && tail(names(occ), 1) == "dynamicProperties" && !anyDuplicated(occ$gbifID))
check("darwin core: unmapped column kept in dynamicProperties as valid-looking JSON", all(grepl('^\\{"mysteryCol":"note,', occ$dynamicProperties)) && !"mysteryCol" %in% names(occ))
if (requireNamespace("xml2", quietly = TRUE)) {
  mx <- xml2::read_xml(file.path(ex, "meta.xml")); xml2::xml_ns_strip(mx)
  fields <- xml2::xml_attr(xml2::xml_find_all(mx, "//core/field"), "term")
  check("darwin core: meta.xml is well-formed and lists every column with a term URI", length(fields) == ncol(occ) && all(grepl("^http", fields)) &&
        xml2::xml_attr(xml2::xml_find_first(mx, "//core"), "ignoreHeaderLines") == "1" && xml2::xml_attr(xml2::xml_find_first(mx, "//core/id"), "index") == "0")
  ex_eml <- xml2::read_xml(file.path(ex, "eml.xml")); xml2::xml_ns_strip(ex_eml)
  check("darwin core: eml.xml is well-formed with creator, coverage and methods",
        xml2::xml_text(xml2::xml_find_first(ex_eml, "//dataset/creator//surName")) == "Test Creator" &&
        length(xml2::xml_find_all(ex_eml, "//geographicCoverage/boundingCoordinates")) == 1 && length(xml2::xml_find_all(ex_eml, "//methodStep")) >= 2)
} else cat("SKIP - xml2 not available\n")
prov <- yaml::read_yaml(file.path(ex, "provenance.yaml"))
check("darwin core: provenance.yaml records the cache key and run id", identical(prov$cache_key, lin$cache_keys[["Area A"]]) && identical(prov$run_id, lin$run_id))
check("darwin core: term URIs (spot check)", identical(unname(app$dwc_term_uris(c("scientificName", "gbifID", "license", "foo"))),
      c("http://rs.tdwg.org/dwc/terms/scientificName", "http://rs.gbif.org/terms/1.0/gbifID", "http://purl.org/dc/terms/license", NA)))

# ---- GPKG option and no label -------------------------------------------------------------------------------
Sys.sleep(1.1)
rg <- quiet(app$run_assessment(write_cfg("a2.yaml", label = NULL, format = "gpkg", dwc = FALSE, out = "res_a2"), root)); rg_dir <- assess_dirs("res_a2")[1]
check("gpkg option: single GPKG with the three layers, no label prefix, no darwincore folder",
      rg == 0L && startsWith(basename(rg_dir), "run_") && setequal(st_layers(file.path(rg_dir, "spatial/gbif_area_assessment.gpkg"))$name, c("areas", "gbif_records", "gbif_density")) &&
      !dir.exists(file.path(rg_dir, "darwincore")))

# ---- filtering run derived from the assessment run ---------------------------------------------------------------
fcfg <- function(name, input, label = NULL, dwc = TRUE, extra_out = "") {
  f <- file.path(td, name)
  writeLines(c("project:", "  name: test_outputs", "input:", input, "filters:", "  spatial:", "    raster:", "      enabled: true",
               paste0("      path: \"", rfile, "\""), "      accepted_values: [1]",
               "output:", paste0("  directory: \"", file.path(td, "res_f"), "\""), if (!is.null(label)) paste0("  run_label: ", label),
               if (dwc) c("  darwin_core:", "    enabled: true", "    creator: \"Test Creator\""), extra_out,
               "analysis:", "  density_cell_km: 5", "logging:", "  level: ERROR"), f)
  f
}
Sys.sleep(1.1)
rf <- quiet(app$run_filtering(fcfg("f1.yaml", paste0("  from_run: \"", ra, "\"")), root)); fd <- list.dirs(file.path(td, "res_f"), recursive = FALSE)[1]
fst <- status_of(fd)
check("from_run: filtering completes and inherits the parent's label in the directory name", rf == 0L && identical(fst$status, "completed") && startsWith(basename(fd), "purus_b1_run_"))
check("from_run: lineage links to the parent run and the same cache keys", identical(fst$lineage$parent_run$run_id, lin$run_id) &&
      identical(fst$lineage$run_type, "filtering") && identical(fst$lineage$cache_keys, lin$cache_keys))
ie <- read.csv(file.path(fd, "tables/input_entries.csv"))
check("lineage: run ids keep the YYYYMMDD_HHMMSS text (no numeric parsing of the underscore)", grepl("^[0-9]{8}_[0-9]{6}$", lin$run_id) &&
      grepl("^[0-9]{8}_[0-9]{6}$", fst$lineage$parent_run$run_id) && identical(fst$lineage$parent_run$run_id, lin$run_id))
check("from_run: input entries are the parent's cache entries", setequal(ie$cache_key, unlist(lin$cache_keys)))
check("filtering outputs: GeoParquet records (area A retained, area B removed by the raster)",
      arrow::read_parquet(file.path(fd, "spatial/gbif_filtered_records.parquet"))$area_id |> unique() |> identical("Area A"))
zf <- list.files(file.path(fd, "darwincore"), pattern = "_dwca\\.zip$")
check("filtering darwin core: archive only for the area with retained records", identical(zf, "purus_b1_Area_A_dwca.zip"))
exf <- file.path(td, "dwca_F"); utils::unzip(file.path(fd, "darwincore", zf), exdir = exf)
occf <- utils::read.delim(file.path(exf, "occurrence.txt"), quote = "", stringsAsFactors = FALSE, check.names = FALSE, colClasses = "character")
check("filtering darwin core: raster_value and the unmapped column are in dynamicProperties", nrow(occf) == 40 &&
      all(grepl('"raster_value":1', occf$dynamicProperties, fixed = TRUE)) && all(grepl('"mysteryCol"', occf$dynamicProperties, fixed = TRUE)))
provf <- yaml::read_yaml(file.path(exf, "provenance.yaml"))
check("filtering darwin core: provenance has parent run, filters applied and stage counts",
      identical(provf$parent_run$run_id, lin$run_id) && identical(provf$filters_applied[[1]]$id, "spatial.raster") && length(provf$stages) == 2)

# explicit label in the filter config wins; invalid inputs fail clearly
Sys.sleep(1.1)
rl <- quiet(app$run_filtering(fcfg("f2.yaml", paste0("  from_run: \"", ra, "\""), label = "my_filter", dwc = FALSE), root))
check("label: explicit output.run_label overrides the inherited one", rl == 0L && any(startsWith(basename(list.dirs(file.path(td, "res_f"), recursive = FALSE)), "my_filter_run_")))
vf <- function(input, ...) app$validate_filter_config(app$read_config(fcfg("fv.yaml", input, ...)), root)
check("from_run: nonexistent directory fails", errors_with(vf("  from_run: \"/nonexistent/run\""), "not found"))
check("from_run: a directory that is not an assessment run fails", errors_with(vf(paste0("  from_run: \"", file.path(td, "cache"), "\"")), "not a completed assessment run"))
check("from_run: cannot be combined with cache_entries", errors_with(vf(c(paste0("  from_run: \"", ra, "\""), "  cache_entries:", "    - \"x\"")), "not both"))
check("from_run: a filtering run is rejected as a parent",
      errors_with(vf(paste0("  from_run: \"", fd, "\"")), "not a completed assessment run|assessment run"))
bad_run <- file.path(td, "bad_run"); dir.create(file.path(bad_run, "tables"), recursive = TRUE)
file.copy(file.path(ra, c("config_effective.yaml")), bad_run); file.copy(file.path(ra, "tables/retrieval.csv"), file.path(bad_run, "tables"))
yaml::write_yaml(list(status = "failed"), file.path(bad_run, "run_status.yaml"))
check("from_run: a failed parent run is rejected", errors_with(vf(paste0("  from_run: \"", bad_run, "\"")), "did not complete"))
check("config: invalid run_label rejected", errors_with(app$validate_output_options(list(run_label = "bad label", spatial_format = "gpkg", darwin_core = list(enabled = FALSE))), "run_label"))
check("config: darwin_core without creator rejected", errors_with(app$validate_output_options(list(spatial_format = "gpkg", darwin_core = list(enabled = TRUE))), "creator is required"))
check("config: unknown spatial_format rejected", errors_with(app$validate_output_options(list(spatial_format = "shp", darwin_core = list(enabled = FALSE))), "spatial_format"))
check("config: unknown darwin_core option rejected", errors_with(app$validate_output_options(list(spatial_format = "gpkg", darwin_core = list(enabled = FALSE, foo = 1))), "unknown output.darwin_core"))

cat(sprintf("\n%d/%d checks passed\n", sum(unlist(results)), length(results)))
quit(status = if (all(unlist(results))) 0 else 1)
