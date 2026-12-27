#!/usr/bin/env Rscript
# Raster filtering of cached GBIF records (never contacts GBIF).
# Terminal: Rscript scripts/run_raster_filtering.R
# IDE:      source("scripts/run_raster_filtering.R")

# Configuration of this run (relative paths start at the project root)
raster_filtering_config <- "config/raster_filtering.yaml"

# Project root, derived from the location of this script (never the working directory)
sourced <- Filter(Negate(is.null), lapply(sys.frames(), function(f) f$ofile))
script <- if (length(sourced)) sourced[[length(sourced)]] else
  gsub("~+~", " ", sub("^--file=", "", grep("^--file=", commandArgs(FALSE), value = TRUE)), fixed = TRUE)
if (length(script) != 1) stop("Run this script with Rscript or source(), so that the project root can be found.")
root <- normalizePath(file.path(dirname(script), ".."), winslash = "/", mustWork = TRUE)

modules <- c(
  "common/utils", "common/logging", "config/config", "gbif/gbif_cache", "gbif/gbif_processing", "analysis/metrics",
  "outputs/spatial_outputs", "outputs/plots", "gbif/darwincore", "common/report", "common/run_metadata", "raster/raster_filtering")
app <- new.env(parent = globalenv())
for (m in modules) sys.source(file.path(root, "R", paste0(m, ".R")), envir = app, keep.source = FALSE)

status <- app$run_filtering(app$resolve_path(raster_filtering_config, root), root)
if (length(sourced)) {
  if (status != 0L) stop("Run failed; see the log above.")
} else {
  quit(save = "no", status = status)
}
