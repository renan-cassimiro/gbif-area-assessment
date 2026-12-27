#!/usr/bin/env Rscript
# GBIF area assessment.
# Terminal: Rscript scripts/run_assessment.R
# IDE:      source("scripts/run_assessment.R")

# Configuration of this run (relative paths start at the project root)
assessment_config <- "config/assessment.yaml"

# Project root, derived from the location of this script (never the working directory)
sourced <- Filter(Negate(is.null), lapply(sys.frames(), function(f) f$ofile))
script <- if (length(sourced)) sourced[[length(sourced)]] else
  gsub("~+~", " ", sub("^--file=", "", grep("^--file=", commandArgs(FALSE), value = TRUE)), fixed = TRUE)
if (length(script) != 1) stop("Run this script with Rscript or source(), so that the project root can be found.")
root <- normalizePath(file.path(dirname(script), ".."), winslash = "/", mustWork = TRUE)
if (file.exists("~/.Renviron")) readRenviron("~/.Renviron")
if (file.exists(file.path(root, ".Renviron"))) readRenviron(file.path(root, ".Renviron"))

modules <- c(
  "common/utils", "common/logging", "config/config", "gbif/gbif_cache", "gbif/gbif_processing", "analysis/metrics",
  "outputs/spatial_outputs", "outputs/plots", "gbif/darwincore", "common/report", "common/run_metadata", "input/area_input",
  "gbif/gbif_filters", "gbif/gbif_query", "gbif/gbif_download", "assessment")
app <- new.env(parent = globalenv())
for (m in modules) sys.source(file.path(root, "R", paste0(m, ".R")), envir = app, keep.source = FALSE)

status <- app$run_assessment(app$resolve_path(assessment_config, root), root)
if (length(sourced)) {
  if (status != 0L) stop("Run failed; see the log above.")
} else {
  quit(save = "no", status = status)
}
