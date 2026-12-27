# Draw ONE study-area polygon and save it as a GPKG (to be used with input.area.mode: "gpkg").
# Run from an interactive R console: source("scripts/draw_area.R")
sourced <- Filter(Negate(is.null), lapply(sys.frames(), function(f) f$ofile))
script <- if (length(sourced)) sourced[[length(sourced)]] else
  gsub("~+~", " ", sub("^--file=", "", grep("^--file=", commandArgs(FALSE), value = TRUE)), fixed = TRUE)
if (length(script) != 1) stop("Run this script with source() or Rscript, so that the project root can be found.")
root <- normalizePath(file.path(dirname(script), ".."), winslash = "/", mustWork = TRUE)
out <- file.path(root, "data", "input", "areas.gpkg")

app <- new.env(parent = globalenv())
for (m in c("common/utils", "common/logging", "input/area_input")) sys.source(file.path(root, "R", paste0(m, ".R")), envir = app, keep.source = FALSE)
invisible(app$setup_logging("INFO"))
if (file.exists(out)) stop("Refusing to overwrite ", out, "; move it or change `out`.")
area <- app$draw_area()
app$ensure_dir(dirname(out))
sf::st_write(area, out, quiet = TRUE)
message("Saved: ", out, "  (set input.area.mode: \"gpkg\" and input.area.path in config/assessment.yaml)")
