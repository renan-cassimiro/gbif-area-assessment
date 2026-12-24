#!/usr/bin/env Rscript
# Usage: Rscript scripts/run.R config/config.yaml
readRenviron(path.expand("~/.Renviron"))


args <- commandArgs(trailingOnly = TRUE)
if (length(args) != 1) {
  cat("Usage: Rscript scripts/run.R <config.yaml>\n", file = stderr())
  quit(status = 2)
}
config_path <- normalizePath(args[1], mustWork = FALSE)
if (!file.exists(config_path)) {
  cat("Configuration file not found:", args[1], "\n", file = stderr())
  quit(status = 2)
}

file_arg <- sub("^--file=", "", grep("^--file=", commandArgs(FALSE), value = TRUE))[1]
root <- normalizePath(file.path(dirname(file_arg), ".."), mustWork = TRUE)

# Conda manages the R environment; do not activate renv.

# Load the modules into a private environment (no global state)
app <- new.env(parent = globalenv())
for (f in sort(list.files(file.path(root, "R"), pattern = "\\.R$", full.names = TRUE))) {
  sys.source(f, envir = app, keep.source = FALSE)
}
quit(status = app$run_assessment(config_path, root))
