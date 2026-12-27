# Pipeline orchestration -------------------------------------------------------

#' Run the full GBIF area assessment
#'
#' Entry point used by `scripts/run_assessment.R`. Errors are logged and turned
#' into a non-zero status; `run_metadata.yaml` records whether the run completed.
#'
#' @param config_path Absolute path to the YAML configuration.
#' @param root Project root directory.
#' @return `0L` on success, `1L` on failure (integer exit status).
#' @export
run_assessment <- function(config_path, root) {
  collector <- setup_logging("INFO")
  state <- new.env(parent = emptyenv())
  ok <- tryCatch({
    withCallingHandlers(
      .run_pipeline(config_path, root, collector, state),
      warning = function(w) {
        lg_warn("R warning: ", conditionMessage(w))
        invokeRestart("muffleWarning")
      }
    )
    TRUE
  }, error = function(e) {
    lg_error(conditionMessage(e))
    lg_error("Analysis aborted; no final report was produced.")
    if (!is.null(state$run_dir)) {
      try(write_run_metadata(state, "failed", collector$store$msgs, error = conditionMessage(e)), silent = TRUE)
    }
    FALSE
  })
  if (ok) 0L else 1L
}

.run_pipeline <- function(config_path, root, collector, state) {
  started <- Sys.time()
  timings <- new.env(parent = emptyenv())
  state$timings <- timings
  state$started <- started
  lg_info("Starting GBIF area assessment")

  # configuration ---------------------------------------------------------------
  raw_cfg <- run_step("read configuration", read_config(config_path), timings)
  cfg <- run_step("validate configuration", validate_config(raw_cfg, root), timings)
  set_log_level(cfg$logging$level)

  run_id <- format(started, "%Y%m%d_%H%M%S")
  label <- cfg$output$run_label
  prefix <- if (is.null(label)) "" else paste0(label, "_")
  run_dir <- file.path(cfg$paths$output, paste0(prefix, "run_", run_id))
  if (dir.exists(run_dir)) stop("Run directory already exists: ", run_dir, call. = FALSE)
  lineage <- list(run_type = "assessment", run_id = .yq(run_id), run_label = .yq(label), parent_run = NULL, cache_keys = NULL)
  state$lineage <- lineage
  for (d in c("figures", "spatial", "tables", "logs", "report")) ensure_dir(file.path(run_dir, d))
  state$meta <- new_run_metadata(config_path, root, started)
  state$run_dir <- run_dir
  add_log_file(file.path(run_dir, "logs", paste0(prefix, "run_", run_id, ".log")))
  save_effective_config(config_path, run_dir)
  cfg_eff <- cfg[setdiff(names(cfg), "paths")]; cfg_eff$gbif$filters_normalized <- NULL
  state$meta$config <- cfg_eff
  lg_info("Run directory: ", run_dir)
  lg_info("Configuration file: ", config_path)

  tool_version <- state$meta$pipeline$version
  env <- state$meta$environment
  lg_info("Project: ", cfg$project$name, " | tool ", tool_version, " | ", env$r_version)

  # areas -----------------------------------------------------------------------
  a <- cfg$input$area
  lg_info("Input mode: ", a$mode)
  areas <- run_step("load study areas", {
    if (a$mode == "gpkg") {
      load_area(cfg$paths$area, a$layer, a$id_column, a$fix_invalid)
    } else {
      x <- draw_area()
      sf::st_write(x, file.path(run_dir, "spatial", "drawn_area.gpkg"), quiet = TRUE)
      lg_info("Drawn polygon saved to results (spatial/drawn_area.gpkg) for reproduction")
      x
    }
  }, timings)
  metric_crs <- get_metric_crs(areas, cfg$analysis$metric_crs)
  areas$area_km2 <- area_km2(areas, metric_crs)
  lg_info("Number of study areas: ", nrow(areas))
  for (i in seq_len(nrow(areas))) lg_info("  ", areas$area_id[i], ": ", round(areas$area_km2[i], 2), " km2")
  if (nrow(areas) == 1) lg_info("Single area: individual analysis only") else lg_info("Multiple areas: individual analyses + comparison")

  # GBIF ------------------------------------------------------------------------
  filters <- cfg$gbif$filters_normalized
  lg_info("GBIF acquisition: occurrence download (occ_download)")
  if (length(filters)) {
    for (nm in names(filters)) lg_info("GBIF filter ", nm, " = ", paste(filters[[nm]], collapse = ", "))
  } else lg_info("No GBIF filters configured (spatial restriction only)")

  results <- list()
  for (i in seq_len(nrow(areas))) {
    id <- areas$area_id[i]
    results[[id]] <- run_step(paste0("GBIF records: ", id), {
      q <- build_gbif_query(id, sf::st_geometry(areas[i, ]), filters, cfg$gbif$query)
      get_gbif_records(q, cfg$gbif$cache, cfg$paths$cache, tool_version)
    }, timings)
  }
  retrieval <- do.call(rbind, lapply(names(results), function(id) {
    r <- results[[id]]
    data.frame(area_id = id, source = r$source, cache_key = r$cache_key,
               queried_at = as.character(r$meta$queried_at),
               n_total_without_filters = as.numeric(r$meta$n_total_without_filters %||% NA),
               n_retrieved = NROW(r$records), method = r$meta$method %||% "download",
               download_doi = as.character(r$meta$download_doi %||% NA),
               download_format = as.character(r$meta$download_format %||% NA), stringsAsFactors = FALSE)
  }))
  lineage$cache_keys <- as.list(stats::setNames(retrieval$cache_key, retrieval$area_id))
  state$lineage <- lineage
  state$meta$sources <- list(
    input_data = list(area_mode = a$mode, area_file = cfg$paths$area),
    cache_directory = cfg$paths$cache,
    gbif_filters = as.list(filters),
    areas = lapply(seq_len(nrow(areas)), function(i) list(
      area_id = areas$area_id[i], area_km2 = areas$area_km2[i],
      geometry_wkt = results[[areas$area_id[i]]]$meta$geometry_wkt)),
    retrieval = retrieval
  )
  lg_info("Records retrieved in total: ", sum(retrieval$n_retrieved))
  if (sum(retrieval$n_retrieved) == 0) lg_warn("No GBIF records were found for any study area; empty results will be produced")

  # processing --------------------------------------------------------------------
  # Records are already restricted to each polygon by the GBIF download predicate,
  # so no point-in-polygon check is repeated here.
  proc <- run_step("process records", {
    if (length(results) == 1) {
      # Reuse the original records instead of combining data frames.
      id <- names(results)[1]
      raw <- results[[id]]$records
      # Release the reference held by results.
      results[[id]]$records <- NULL
      raw$area_id <- id
    } else {
      raw <- combine_area_records(lapply(results, `[[`, "records"))
    }
    v <- validate_records(raw)
    rm(raw)
    removed <- v$removed
    sfr <- records_to_sf(v$records)
    rm(v)
    gc(verbose = FALSE)
    list(records = sfr, removed = removed)
  }, timings)
  records_sf <- proc$records
  lg_info("Records after processing: ", nrow(records_sf))

  
  # Derive sampling events first, before creating metric outputs.
  ev <- NULL
  
  if (!is.null(cfg$gbif$query$dataset_type) &&
      cfg$gbif$query$dataset_type == "SAMPLING_EVENT") {
    
    ev <- run_step(
      "derive sampling events",
      calculate_event_metrics(
        records_sf,
        areas$area_id,
        cfg$analysis$top_n
      ),
      timings
    )
    
    gc(verbose = FALSE)
    
    lg_info("Sampling events derived: ", nrow(ev$events))
  }
  
  # Calculate metrics afterwards.
  metrics <- run_step("calculate metrics", {
    ids <- areas$area_id
    
    area_m <- calculate_area_metrics(records_sf, areas, retrieval)
    
    tax <- calculate_taxonomic_metrics(
      records_sf, ids, cfg$analysis$top_n
    )
    
    temporal <- calculate_temporal_metrics(records_sf, ids)
    
    dens <- calculate_density(
      records_sf, areas, metric_crs,
      cfg$analysis$density_cell_km
    )
    
    list(
      area = area_m,
      taxonomic = tax,
      temporal = temporal,
      spatial = dens$summary,
      density = dens$density
    )
  }, timings)
  
  comparison <- NULL
  if (nrow(areas) >= 2) {
    comparison <- run_step("compare areas", calculate_comparison(metrics$area, metrics$taxonomic,
                                                                 metrics$temporal, metrics$spatial, records_sf), timings)
  }

  # outputs -----------------------------------------------------------------------
  run_step("write spatial layers", {
    ev_sf <- NULL
    if (!is.null(ev) && nrow(ev$events) > 0 && all(c("decimalLongitude", "decimalLatitude") %in% names(ev$events))) {
      ok <- is.finite(ev$events$decimalLongitude) & is.finite(ev$events$decimalLatitude)
      if (any(ok)) ev_sf <- sf::st_as_sf(ev$events[ok, ], coords = c("decimalLongitude", "decimalLatitude"), crs = 4326, remove = FALSE)
    }
    layers <- create_spatial_layers(areas, records_sf, metrics$density, cfg$output$write_records_layer, ev_sf)
    write_spatial_layers(layers, file.path(run_dir, "spatial"), "gbif_area_assessment", cfg$output$spatial_format)
  }, timings)
  if (isTRUE(cfg$output$darwin_core$enabled)) {
    run_step("write Darwin Core archives", {
      for (i in seq_len(nrow(areas))) {
        id <- areas$area_id[i]
        r <- results[[id]]
        recs <- records_sf[records_sf$area_id == id, ]
        if (nrow(recs) == 0) { lg_warn("No records for area '", id, "'; Darwin Core archive skipped"); next }
        doi <- r$meta$download_doi
        doi <- if (is.null(doi) || is.na(doi)) NULL else as.character(doi)
        fl <- if (length(filters)) paste(names(filters), "=", vapply(filters, function(v) paste(v, collapse = ", "), ""), collapse = "; ") else "none (spatial restriction only)"
        write_dwca(recs, file.path(run_dir, "darwincore"), id, cfg$output$darwin_core, list(
          project = cfg$project$name, run_id = run_id,
          summary = paste0("Occurrence records from GBIF inside study area ", id, " (", nrow(recs), " records after technical validation)."),
          methods = c(paste0("Records were retrieved from GBIF (method: download, source: ", r$source, ", queried at ", r$meta$queried_at, ") with the filters: ", fl, "."),
                      paste0("Cache key: ", r$cache_key, ". Run ", run_id, " of gbif-area-assessment ", tool_version, "."),
                      "Technical validation removed records with missing or invalid coordinates and duplicated gbifID; no scientific filtering was applied."),
          doi = doi, citation = if (!is.null(doi)) paste0("GBIF.org (", format(Sys.Date(), "%d %B %Y"), ") GBIF Occurrence Download https://doi.org/", doi) else NULL,
          bbox = as.numeric(sf::st_bbox(areas[i, ]))[c(1, 3, 2, 4)],
          details = list(run_id = .yq(run_id), run_label = .yq(label), cache_key = r$cache_key, method = "download",
                         queried_at = r$meta$queried_at, download_doi = doi, filters = as.list(filters),
                         geometry_wkt = r$meta$geometry_wkt, tool_version = tool_version)),
          prefix = prefix)
      }
    }, timings)
  }
  tables <- c(list(retrieval = retrieval, removed_records = proc$removed,
                   area_summary = metrics$area, taxonomic = metrics$taxonomic,
                   temporal = metrics$temporal, spatial_summary = metrics$spatial),
              if (!is.null(comparison)) list(comparison = comparison),
              if (!is.null(ev)) list(events = ev$events, events_summary = ev$summary, events_protocols = ev$protocols))
  run_step("write tables", write_output_tables(tables, file.path(run_dir, "tables")), timings)

  figs <- run_step("create figures", {
    fd <- file.path(run_dir, "figures")
    f <- list()
    f$areas_map <- save_plot(plot_areas(areas), file.path(fd, "map_areas.png"))
    rm_ <- plot_records(areas, records_sf, cfg$analysis$max_map_points); dm_ <- plot_density(metrics$density, areas)
    nm <- .safe_name(areas$area_id)
    f$records_maps <- stats::setNames(lapply(seq_along(rm_), function(i) save_plot(rm_[[i]], file.path(fd, paste0("map_records_", nm[i], ".png")))), areas$area_id)
    f$density_maps <- stats::setNames(lapply(seq_along(dm_), function(i) save_plot(dm_[[i]], file.path(fd, paste0("map_density_", nm[i], ".png")))), areas$area_id)
    f$temporal <- save_plot(plot_temporal_distribution(metrics$temporal$by_year), file.path(fd, "temporal_distribution.png"),
                            width = max(7, 2.5 * nrow(areas) + 2))
    f$records_by_area <- save_plot(plot_records_by_area(metrics$area), file.path(fd, "records_by_area.png"))
    f$species_by_area <- save_plot(plot_species_by_area(metrics$taxonomic$summary), file.path(fd, "species_by_area.png"))
    f$taxon_groups <- save_plot(plot_taxon_groups(metrics$taxonomic$top_classes), file.path(fd, "taxon_groups.png"),
                                width = max(7, 3 * min(nrow(areas), 3)), height = 5)
    if (!is.null(comparison)) f$comparison <- save_plot(plot_area_comparison(comparison$table), file.path(fd, "area_comparison.png"), width = 9, height = 6)
    f
  }, timings)

  # report ------------------------------------------------------------------------
  filters_table <- data.frame(filter = names(filters),
                              value = vapply(filters, function(v) paste(v, collapse = ", "), ""),
                              stringsAsFactors = FALSE)
  ctx <- list(
    project = cfg$project$name, run_id = run_id, run_dir = run_dir, lineage = lineage, config_path = config_path,
    generated_at = format(Sys.time(), "%Y-%m-%d %H:%M:%S %Z"),
    tool_version = tool_version, git = state$meta$git, environment = env,
    config = cfg, config_effective = cfg_eff, input_mode = a$mode,
    areas = sf::st_drop_geometry(areas), filters_table = filters_table,
    retrieval = retrieval, removed = proc$removed,
    metrics = c(metrics[setdiff(names(metrics), "density")], if (!is.null(ev)) list(events = ev[c("summary", "protocols")])), comparison = comparison,
    dataset_type = cfg$gbif$query$dataset_type,
    dataset_type_filter = lapply(results, function(r) r$meta$dataset_type_filter),
    figures = figs, warnings = collector$store$msgs, timings = as.list(timings)
  )
  ctx$limitations <- build_limitations(ctx)
  state$meta$limitations <- as.list(ctx$limitations)
  # the context only feeds the report template; it is not a run product
  ctx_file <- tempfile("run_context_", fileext = ".rds")
  on.exit(unlink(ctx_file), add = TRUE)
  saveRDS(ctx, ctx_file)
  run_step("render PDF report", render_report(ctx_file, file.path(root, "report", "report_template.Rmd"),
                                              file.path(run_dir, "report", "gbif_area_assessment.pdf")), timings)

  dur <- round(as.numeric(difftime(Sys.time(), started, units = "secs")), 1)
  lg_info("Analysis completed successfully (", dur, " s). Results: ", run_dir)
  write_run_metadata(state, "completed", collector$store$msgs)
  invisible(TRUE)
}
