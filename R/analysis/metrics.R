# Descriptive metrics ----------------------------------------------------------

.UNASSIGNED <- "Unassigned"
.MAX_DENSITY_CELLS <- 2e5

#' Choose the projected CRS used for areas and density grids
#'
#' @param areas Study areas (`sf`, EPSG:4326).
#' @param setting `"auto"` (Lambert azimuthal equal-area centred on the areas)
#'   or any CRS accepted by [sf::st_crs()] that is projected.
#' @return An `sf` `crs` object.
#' @export
get_metric_crs <- function(areas, setting = "auto") {
  if (identical(setting, "auto")) {
    cen <- suppressWarnings(sf::st_coordinates(sf::st_centroid(sf::st_union(sf::st_geometry(areas)))))
    return(sf::st_crs(sprintf("+proj=laea +lat_0=%.4f +lon_0=%.4f +x_0=0 +y_0=0 +datum=WGS84 +units=m +no_defs",
                              cen[1, 2], cen[1, 1])))
  }
  crs <- sf::st_crs(setting)
  if (is.na(crs) || isTRUE(sf::st_is_longlat(crs))) {
    stop("analysis.metric_crs must be a valid projected CRS (got '", setting, "').", call. = FALSE)
  }
  crs
}

#' Area of each polygon in km2
#' @param areas Study areas.
#' @param metric_crs Projected CRS.
#' @return Numeric vector (km2) aligned with `areas`.
#' @export
area_km2 <- function(areas, metric_crs) {
  as.numeric(sf::st_area(sf::st_transform(areas, metric_crs))) / 1e6
}

.zero_fill <- function(df, area_ids, fill = 0) {
  full <- data.frame(area_id = area_ids, stringsAsFactors = FALSE)
  out <- merge(full, df, by = "area_id", all.x = TRUE, sort = FALSE)
  out <- out[match(area_ids, out$area_id), , drop = FALSE]
  for (nm in setdiff(names(out), "area_id")) if (is.numeric(out[[nm]])) out[[nm]][is.na(out[[nm]])] <- fill
  rownames(out) <- NULL
  out
}

#' Record counts and densities per area
#'
#' @param records_sf Processed records.
#' @param areas Study areas with an `area_km2` column.
#' @param retrieval Data frame with `area_id`, `n_total_without_filters`, `n_retrieved`.
#' @return A data frame with one row per area.
#' @export
calculate_area_metrics <- function(records_sf, areas, retrieval) {
  ids <- areas$area_id
  n_proc <- table(factor(records_sf$area_id, levels = ids))
  out <- data.frame(
    area_id = ids,
    area_km2 = areas$area_km2,
    n_total_without_filters = retrieval$n_total_without_filters[match(ids, retrieval$area_id)],
    n_retrieved = retrieval$n_retrieved[match(ids, retrieval$area_id)],
    n_processed = as.integer(n_proc[ids]),
    stringsAsFactors = FALSE
  )
  out$records_per_km2 <- out$n_processed / out$area_km2
  out
}

.top_by_area <- function(df, col, area_ids, top_n) {
  if (nrow(df) == 0) {
    return(data.frame(area_id = character(), group = character(), n_records = integer(), pct_records = numeric()))
  }
  v <- as.character(df[[col]])
  v[is.na(v) | !nzchar(v)] <- .UNASSIGNED
  tab <- as.data.frame(table(area_id = df$area_id, group = v), stringsAsFactors = FALSE)
  names(tab)[3] <- "n_records"
  tab <- tab[tab$n_records > 0, ]
  tot <- tapply(tab$n_records, tab$area_id, sum)
  tab$pct_records <- 100 * tab$n_records / tot[tab$area_id]
  tab <- tab[order(match(tab$area_id, area_ids), -tab$n_records, tab$group), ]
  tab <- do.call(rbind, lapply(split(tab, factor(tab$area_id, levels = area_ids)), utils::head, n = top_n))
  rownames(tab) <- NULL
  tab
}

#' Taxonomic richness and main groups per area
#'
#' Counts distinct non-missing `species`, `genus` and `family` values (as
#' returned by the GBIF backbone) and lists the most frequent classes,
#' families and species.
#'
#' @param records_sf Processed records.
#' @param area_ids Area identifiers (to include areas without records).
#' @param top_n Number of top groups per area.
#' @return A list with `summary`, `top_classes`, `top_families`, `top_species`.
#' @export

calculate_taxonomic_metrics <- function(records_sf, area_ids, top_n = 10L) {
  
  # Extract only required attributes; do not copy geometry.
  df <- data.frame(
    area_id = records_sf$area_id,
    species = records_sf$species,
    genus = records_sf$genus,
    family = records_sf$family,
    class = records_sf$class,
    stringsAsFactors = FALSE
  )
  
  dt <- data.table::as.data.table(df)
  rm(df)
  
  # Normalize empty values.
  for (col in c("species", "genus", "family", "class")) {
    dt[is.na(get(col)) | get(col) == "", (col) := NA_character_]
  }
  
  # One aggregation over all records.
  s <- dt[, .(
    n_species = data.table::uniqueN(species, na.rm = TRUE),
    n_genera = data.table::uniqueN(genus, na.rm = TRUE),
    n_families = data.table::uniqueN(family, na.rm = TRUE),
    n_records_without_species = sum(is.na(species))
  ), by = area_id]
  
  s <- as.data.frame(s)
  
  # Lightweight tables for frequency calculations.
  top_classes <- .top_by_area(
    as.data.frame(dt[, .(area_id, class)]),
    "class", area_ids, top_n
  )
  
  top_families <- .top_by_area(
    as.data.frame(dt[, .(area_id, family)]),
    "family", area_ids, top_n
  )
  
  top_species <- .top_by_area(
    as.data.frame(dt[!is.na(species), .(area_id, species)]),
    "species", area_ids, top_n
  )
  
  rm(dt)
  gc(verbose = FALSE)
  
  list(
    summary = .zero_fill(s, area_ids),
    top_classes = top_classes,
    top_families = top_families,
    top_species = top_species
  )
}


#' Temporal distribution of records
#'
#' @param records_sf Processed records.
#' @param area_ids Area identifiers.
#' @return A list with `by_year` (records and species per area and year) and
#'   `summary` (year range, years with records, records without year).
#' @export

calculate_temporal_metrics <- function(records_sf, area_ids) {
  
  # Extract only the necessary attributes.
  dt <- data.table::data.table(
    area_id = records_sf$area_id,
    year = records_sf$year,
    species = records_sf$species
  )
  
  # Temporal summary.
  summ <- dt[, .(
    year_min = if (any(is.finite(year))) min(year[is.finite(year)]) else NA_real_,
    year_max = if (any(is.finite(year))) max(year[is.finite(year)]) else NA_real_,
    n_years_with_records = data.table::uniqueN(year[is.finite(year)]),
    n_records_without_year = sum(!is.finite(year))
  ), by = area_id]
  
  # Records and distinct species by area/year.
  by_year <- dt[
    is.finite(year),
    .(
      n_records = .N,
      n_species = data.table::uniqueN(
        species[!is.na(species) & nzchar(species)]
      )
    ),
    by = .(area_id, year)
  ]
  
  # Preserve requested area order.
  by_year[, area_order := match(area_id, area_ids)]
  data.table::setorder(by_year, area_order, year)
  by_year[, area_order := NULL]
  
  summ <- .zero_fill(as.data.frame(summ), area_ids)
  
  by_year <- as.data.frame(by_year)
  
  rownames(by_year) <- NULL
  
  list(
    by_year = by_year,
    summary = summ
  )
}


#' Density grid and spatial coverage per area
#'
#' A square grid (side `cell_km`) is laid over each area, clipped to the
#' polygon. Each record is counted in exactly one cell. Coverage is the share
#' of cells with at least one record; concentration is the share of records in
#' the 10% most populated cells.
#'
#' @param records_sf Processed records (EPSG:4326).
#' @param areas Study areas (EPSG:4326).
#' @param metric_crs Projected CRS.
#' @param cell_km Cell side in km.
#' @return A list with `density` (`sf`, EPSG:4326) and `summary` (data frame).
#' @export

calculate_density <- function(records_sf, areas, metric_crs, cell_km) {
  
  cell_m <- cell_km * 1000
  areas_m <- sf::st_transform(areas, metric_crs)
  
  dens <- list()
  summ <- list()
  
  # Transform only geometries, not the complete sf object.
  if (nrow(records_sf) > 0) {
    coords <- sf::st_coordinates(
      sf::st_transform(
        sf::st_geometry(records_sf),
        metric_crs
      )
    )
  } else {
    coords <- matrix(numeric(), ncol = 2)
  }
  
  for (i in seq_len(nrow(areas_m))) {
    
    a <- areas_m[i, "area_id"]
    id <- a$area_id
    bb <- sf::st_bbox(a)
    
    width <- as.numeric(bb["xmax"] - bb["xmin"])
    height <- as.numeric(bb["ymax"] - bb["ymin"])
    
    ncol_grid <- ceiling(width / cell_m)
    nrow_grid <- ceiling(height / cell_m)
    
    n_est <- ncol_grid * nrow_grid
    
    if (n_est > .MAX_DENSITY_CELLS) {
      stop(
        "Density grid for area '", id,
        "' would have ~",
        format(n_est, scientific = FALSE),
        " cells; increase analysis.density_cell_km.",
        call. = FALSE
      )
    }
    
    # Create regular grid.
    grid <- sf::st_make_grid(
      sf::st_geometry(a),
      cellsize = cell_m
    )
    
    grid <- sf::st_sf(
      cell_id = seq_along(grid),
      geometry = grid
    )
    
    # Keep cells intersecting the study area.
    grid <- grid[
      lengths(sf::st_intersects(
        grid, sf::st_geometry(a)
      )) > 0,
    ]
    
    clipped <- suppressWarnings(
      sf::st_intersection(grid, a)
    )
    
    clipped <- suppressWarnings(
      sf::st_collection_extract(clipped, "POLYGON")
    )
    
    clipped <- clipped |>
      dplyr::group_by(.data$cell_id, .data$area_id) |>
      dplyr::summarise(.groups = "drop")
    
    clipped$cell_area_km2 <-
      as.numeric(sf::st_area(clipped)) / 1e6
    
    # Initialize counts using original grid cell IDs.
    n_rec <- integer(n_est)
    n_sp <- integer(n_est)
    
    # Select records belonging to this area.
    idx <- which(records_sf$area_id == id)
    
    if (length(idx) > 0) {
      
      xy <- coords[idx, , drop = FALSE]
      
      # Calculate regular grid cell IDs directly.
      col <- floor((xy[, 1] - bb["xmin"]) / cell_m)
      row <- floor((xy[, 2] - bb["ymin"]) / cell_m)
      
      # Handle points exactly on the maximum boundary.
      col <- pmax(0, pmin(col, ncol_grid - 1L))
      row <- pmax(0, pmin(row, nrow_grid - 1L))
      
      cell <- as.integer(row * ncol_grid + col + 1L)
      
      # Count records.
      n_rec <- tabulate(cell, nbins = n_est)
      
      # Count distinct species per cell.
      sp <- records_sf$species[idx]
      
      keep <- !is.na(sp) & nzchar(sp)
      
      if (any(keep)) {
        
        species_counts <- data.table::data.table(
          cell = cell[keep],
          species = sp[keep]
        )[, .(n_species = data.table::uniqueN(species)),
          by = cell]
        
        n_sp[species_counts$cell] <-
          species_counts$n_species
      }
      
      rm(xy, col, row, cell, sp)
    }
    
    clipped$n_records <- n_rec[clipped$cell_id]
    clipped$n_species <- n_sp[clipped$cell_id]
    
    clipped$records_per_km2 <-
      clipped$n_records / clipped$cell_area_km2
    
    dens[[id]] <- clipped
    
    counts <- sort(
      clipped$n_records,
      decreasing = TRUE
    )
    
    n_cells <- length(counts)
    top_k <- max(1, ceiling(0.1 * n_cells))
    
    summ[[id]] <- data.frame(
      area_id = id,
      cell_km = cell_km,
      n_cells = n_cells,
      n_cells_with_records = sum(counts > 0),
      coverage_pct = 100 * sum(counts > 0) / n_cells,
      top10pct_cells_share_pct =
        if (sum(counts) > 0) {
          100 * sum(counts[seq_len(top_k)]) / sum(counts)
        } else {
          NA_real_
        }
    )
    
    rm(grid, clipped, n_rec, n_sp)
    gc(verbose = FALSE)
  }
  
  density <- sf::st_transform(
    do.call(rbind, dens),
    4326
  )
  
  rownames(density) <- NULL
  
  list(
    density = density,
    summary = do.call(rbind, summ) |>
      `rownames<-`(NULL)
  )
}


#' Descriptive comparison between areas
#'
#' Only meaningful (and only called) when there are two or more areas.
#'
#' @param area_metrics From [calculate_area_metrics()].
#' @param tax From [calculate_taxonomic_metrics()].
#' @param temporal From [calculate_temporal_metrics()].
#' @param spatial Spatial summary from [calculate_density()].
#' @param records_sf Processed records (used for shared species).
#' @return A list with `table` (one row per area) and `shared_species`
#'   (pairwise shared species and Jaccard index; descriptive only).
#' @export
calculate_comparison <- function(area_metrics, tax, temporal, spatial, records_sf) {
  tab <- Reduce(function(x, y) merge(x, y, by = "area_id", sort = FALSE),
                list(area_metrics[, c("area_id", "area_km2", "n_processed", "records_per_km2")],
                     tax$summary[, c("area_id", "n_species", "n_genera", "n_families")],
                     temporal$summary[, c("area_id", "year_min", "year_max", "n_years_with_records")],
                     spatial[, c("area_id", "coverage_pct", "top10pct_cells_share_pct")]))
  tab <- tab[match(area_metrics$area_id, tab$area_id), ]
  rownames(tab) <- NULL
  df <- sf::st_drop_geometry(records_sf)
  sets <- lapply(area_metrics$area_id, function(id) {
    s <- df$species[df$area_id == id]
    unique(s[!is.na(s) & nzchar(s)])
  })
  names(sets) <- area_metrics$area_id
  pairs <- utils::combn(area_metrics$area_id, 2, simplify = FALSE)
  shared <- do.call(rbind, lapply(pairs, function(p) {
    inter <- length(intersect(sets[[p[1]]], sets[[p[2]]]))
    uni <- length(union(sets[[p[1]]], sets[[p[2]]]))
    data.frame(area_a = p[1], area_b = p[2], n_shared_species = inter, n_union_species = uni,
               jaccard = if (uni > 0) inter / uni else NA_real_)
  }))
  list(table = tab, shared_species = shared)
}

# Sampling events ----------------------------------------------------------------------

.EVENT_COLUMNS <- c("parentEventID", "eventDate", "year", "month", "day", "samplingProtocol", "sampleSizeValue", "sampleSizeUnit",
                    "samplingEffort", "locality", "decimalLatitude", "decimalLongitude")

#' Sampling events derived from occurrence records
#'
#' GBIF downloads are tables of occurrences; events are reconstructed here as the distinct
#' `(datasetKey, eventID)` pairs of the records in each area, with the event-level fields of
#' the first record of the group. Events that produced no occurrence inside the area
#' (e.g. empty samples) cannot appear in this table.
#'
#' @param records_sf Processed records (needs `eventID`; `datasetKey` and event fields are used when present).
#' @param area_ids Area identifiers.
#' @param top_n Number of sampling protocols listed per area.
#' @return A list with `events` (one row per event), `summary` (one row per area) and `protocols`.
#' @export

calculate_event_metrics <- function(records_sf, area_ids, top_n = 10L) {
  
  empty_events <- data.frame(
    area_id = character(),
    datasetKey = character(),
    eventID = character(),
    n_records = integer(),
    n_species = integer()
  )
  
  zero_summary <- data.frame(
    area_id = area_ids,
    n_events = 0L,
    n_datasets = 0L,
    n_events_with_protocol = 0L,
    n_events_with_parent = 0L,
    median_records_per_event = NA_real_
  )
  
  if (!"eventID" %in% names(records_sf)) {
    lg_warn("Records have no eventID column")
    return(list(
      events = empty_events,
      summary = zero_summary,
      protocols = data.frame()
    ))
  }
  
  n <- nrow(records_sf)
  
  # Build a minimal table using only four columns.
  dt <- data.table::data.table(
    area_id = records_sf$area_id,
    datasetKey = if ("datasetKey" %in% names(records_sf)) {
      records_sf$datasetKey
    } else {
      rep(NA_character_, n)
    },
    eventID = as.character(records_sf$eventID),
    species = if ("species" %in% names(records_sf)) {
      records_sf$species
    } else {
      rep(NA_character_, n)
    }
  )
  
  # Identify records with event IDs.
  valid <- !is.na(dt$eventID) & nzchar(dt$eventID)
  
  n_valid <- sum(valid)
  
  lg_info(
    "Records with eventID: ",
    format(n_valid, big.mark = ","),
    " of ",
    format(n, big.mark = ",")
  )
  
  if (n_valid == 0L) {
    return(list(
      events = empty_events,
      summary = zero_summary,
      protocols = data.frame()
    ))
  }
  
  keys <- c("area_id", "datasetKey", "eventID")
  
  # --------------------------------------------------
  # 1. Count records per event and retain first row.
  # --------------------------------------------------
  
  event_counts <- dt[
    valid,
    .(
      n_records = .N,
      first_row = .I[1L]
    ),
    by = keys
  ]
  
  lg_info(
    "Distinct events: ",
    format(nrow(event_counts), big.mark = ",")
  )
  
  # --------------------------------------------------
  # 2. Count distinct species per event separately.
  # --------------------------------------------------
  
  species_pairs <- unique(
    dt[
      valid & !is.na(species),
      c(keys, "species"),
      with = FALSE
    ]
  )
  
  species_counts <- species_pairs[
    ,
    .(n_species = .N),
    by = keys
  ]
  
  rm(species_pairs)
  gc(verbose = FALSE)
  
  # --------------------------------------------------
  # 3. Join the two aggregations.
  # --------------------------------------------------
  
  ev <- merge(
    event_counts,
    species_counts,
    by = keys,
    all.x = TRUE,
    sort = FALSE
  )
  
  ev[is.na(n_species), n_species := 0L]
  
  rm(event_counts, species_counts, dt)
  gc(verbose = FALSE)
  
  # --------------------------------------------------
  # 4. Recover event attributes from first occurrence.
  # --------------------------------------------------
  
  first_rows <- ev$first_row
  
  extra <- intersect(.EVENT_COLUMNS, names(records_sf))
  
  for (col in extra) {
    ev[[col]] <- records_sf[[col]][first_rows]
  }
  
  ev[, first_row := NULL]
  
  # --------------------------------------------------
  # 5. Summaries by area.
  # --------------------------------------------------
  
  ev[, has_protocol := if ("samplingProtocol" %in% names(ev)) {
    !is.na(samplingProtocol) &
      nzchar(as.character(samplingProtocol))
  } else {
    FALSE
  }]
  
  ev[, has_parent := if ("parentEventID" %in% names(ev)) {
    !is.na(parentEventID) &
      nzchar(as.character(parentEventID))
  } else {
    FALSE
  }]
  
  summ <- ev[
    ,
    .(
      n_events = .N,
      n_datasets = data.table::uniqueN(
        datasetKey,
        na.rm = TRUE
      ),
      n_events_with_protocol = sum(has_protocol),
      n_events_with_parent = sum(has_parent),
      median_records_per_event = as.numeric(stats::median(n_records))
    ),
    by = area_id
  ]
  
  # Include areas without events.
  summ <- .zero_fill(
    as.data.frame(summ),
    area_ids
  )
  
  # --------------------------------------------------
  # 6. Most frequent sampling protocols.
  # --------------------------------------------------
  
  if ("samplingProtocol" %in% names(ev)) {
    
    protocols <- ev[
      ,
      .(
        area_id,
        group = ifelse(
          is.na(samplingProtocol) |
            !nzchar(as.character(samplingProtocol)),
          .UNASSIGNED,
          as.character(samplingProtocol)
        )
      )
    ][
      ,
      .(n_events = .N),
      by = .(area_id, group)
    ]
    
    protocols[
      ,
      pct_events := 100 * n_events / sum(n_events),
      by = area_id
    ]
    
    data.table::setorderv(
      protocols,
      c("area_id", "n_events", "group"),
      c(1L, -1L, 1L)
    )
    
    protocols <- protocols[
      ,
      head(.SD, top_n),
      by = area_id
    ]
    
    names(protocols)[names(protocols) == "group"] <-
      "samplingProtocol"
    
    protocols <- as.data.frame(protocols)
    
  } else {
    protocols <- data.frame()
  }
  
  ev[, c("has_protocol", "has_parent") := NULL]
  
  lg_info(
    "Sampling event derivation completed: ",
    format(nrow(ev), big.mark = ","),
    " events"
  )
  
  list(
    events = as.data.frame(ev),
    summary = summ,
    protocols = protocols
  )
}
