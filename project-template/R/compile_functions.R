# compile_functions.R — Step 1 data compilation (index-wise).
#
# Shared by docs/data/<stock>-2-survey-selection.qmd and <stock>-3-data.qmd. Implements
# index-wise knowledge/data-filtering.md: standard haul filter, mission-level
# (encountered-on-a-cruise) qualification per species, true zeros, duplicate diagnostic,
# swept-area density, depth filling and the fishable-length biomass fraction.
# Requires the packages loaded by R/0_setup.R.

# Cruise-series codes to short labels. Override per project with CRUISE_SERIES_LABELS in config.yaml.
cruise_series_labels <- c(
  `1` = "Other", `2` = "BSS", `3` = "BSS", `2,4` = "BSS", `4` = "BSS", `5` = "WinterS",
  `6` = "EcoS", `7` = "Other", `8` = "IBTS", `9` = "IBTS", `10` = "IBTS", `11` = "IBTS",
  `13` = "Other", `15` = "ShrimpS", `16` = "EggaN", `17` = "Other", `19` = "Other",
  `19,7` = "Other", `23` = "CoastalS", `24` = "IBTS", `24,8` = "IBTS", `25` = "EggaS",
  `26` = "Other", `31` = "Other"
)

# Short names of individual cruise series, used to identify surveys grouped as Other
# (abbreviations from BAIT knowledge/cruise-series-nicknames where they exist).
survey_short_names <- c(
  `1` = "BlueWhitingS", `2` = "BSS-AugSep", `3` = "BSS-OctNov", `4` = "0-groupS",
  `5` = "WinterS", `6` = "EcoS", `7` = "CodS", `13` = "SandeelS", `15` = "ShrimpS",
  `16` = "EggaN", `17` = "NES", `19` = "HerringS", `23` = "CoastalS", `25` = "EggaS",
  `26` = "FjordS", `31` = "CapelinS"
)

#' Path to the Biotic DuckDB database
#'
#' Order: the `BES_DB_PATH` environment variable (a file, or the folder holding it; the legacy
#' names `BES_DATABASE_PATH` and `BIOTIC_DUCKDB` are still read), then `bes_db_path` in
#' `~/.bait/config.json`, then the BAIT default under the shared Fiskwise data folder, then the
#' legacy location directly in the home folder (installs before `Fiskwise_data`).
#' @return Character path to `bioticexplorer.duckdb`.
bes_db_path <- function() {
  env <- Sys.getenv(c("BES_DB_PATH", "BES_DATABASE_PATH", "BIOTIC_DUCKDB"))
  env <- env[nzchar(env)]
  if (length(env)) {
    path <- path.expand(env[[1]])
    if (dir.exists(path)) path <- file.path(path, "bioticexplorer.duckdb")
    return(path)
  }
  home <- if (.Platform$OS.type == "windows") Sys.getenv("USERPROFILE") else path.expand("~")
  bait_config <- file.path(home, ".bait", "config.json")
  if (file.exists(bait_config) && requireNamespace("jsonlite", quietly = TRUE)) {
    configured <- tryCatch(jsonlite::read_json(bait_config)$bes_db_path, error = function(e) NULL)
    if (is.character(configured) && length(configured) == 1 && nzchar(configured)) {
      return(path.expand(configured))
    }
  }
  path <- file.path(home, "Fiskwise_data", "IMR_biotic_BES_database", "bioticexplorer.duckdb")
  if (file.exists(path)) return(path)
  file.path(home, "IMR_biotic_BES_database", "bioticexplorer.duckdb")
}

#' Cruise-series labels: config.yaml CRUISE_SERIES_LABELS when set, else the defaults
series_labels <- function() {
  lab <- if (exists("cfg", inherits = TRUE)) cfg$CRUISE_SERIES_LABELS else NULL
  if (length(lab)) unlist(lab) else cruise_series_labels
}

#' Label cruise series and gear types
#'
#' @param x Data frame with `cruiseseriescode`, `gear` and `gearname`.
#' @return `x` with `cruiseseries` and `geartype` columns.
label_surveys <- function(x) {
  x |>
    dplyr::mutate(
      # The database stores a missing cruise-series code as the string "NA" in some rows
      cruiseseriescode = dplyr::na_if(.data$cruiseseriescode, "NA"),
      cruiseseries = dplyr::coalesce(
        unname(series_labels()[as.character(.data$cruiseseriescode)]), "Other"),
      series_short = unname(survey_short_names[as.character(.data$cruiseseriescode)]),
      geartype = dplyr::case_when(
        grepl("GOV", .data$gearname) ~ "GOV",
        grepl("^32", .data$gear) ~ "Shrimp",
        grepl("^31", .data$gear) ~ "Cod",
        TRUE ~ "Other"
      )
    )
}

#' Group short cruise series into Other
#'
#' A series sampled in fewer than `min_years` years cannot inform a trend and gives unstable
#' leave-one-series-out diagnostics (a two-year series ranked as the most influential in the
#' ling project, 2026-11-26), so its hauls are labelled "Other".
#'
#' @param x Stations with `cruiseseries` and `startyear`.
#' @param min_years Minimum number of years for a series of its own (`MIN_SERIES_YEARS`).
#' @return `x` with short series relabelled "Other".
lump_short_series <- function(x, min_years = 3) {
  n_years <- tapply(x$startyear, x$cruiseseries, function(y) length(unique(y)))
  short <- setdiff(names(n_years)[n_years < min_years], "Other")
  if (length(short)) message("Grouped into Other (fewer than ", min_years, " years): ", paste(short, collapse = ", "))
  x$cruiseseries[x$cruiseseries %in% short] <- "Other"
  x
}

#' Lazy standard haul filter for quantitative research bottom-trawl hauls
#'
#' The stock area is defined either by ICES subareas (`STOCK_SUBAREAS` in `config.yaml`,
#' tested on the `icesarea` code in the database) or, when that is empty, by the polygon in
#' `REGION_FILE` (a bounding-box test here and an exact polygon test in
#' [area_filter_local()] after collection).
#'
#' @param stnall Lazy `stnall` table.
#' @param cfg Project configuration list.
#' @param last_year Last year to include (numeric literal for DuckDB).
#' @param obsolete_gear_codes Unspecified trawl codes to drop.
#' @param area Apply the stock-area condition? `FALSE` for the overview map.
#' @return Lazy table; apply [apply_samplequality()] and [area_filter_local()] after
#'   collecting.
standard_haul_filter <- function(stnall, cfg, last_year,
                                 obsolete_gear_codes = c("3100", "3101", "3130"),
                                 area = TRUE) {
  first_year <- as.integer(cfg$FIRST_YEAR)
  out <- stnall |>
    dplyr::filter(
      gearcategory == "Bottom trawls",
      missiontypename %in% c("Forskningsfartøy", "Leiefartøy"),
      startyear >= first_year,
      startyear <= last_year,
      !is.na(distance), !is.na(latitudestart), !is.na(longitudestart),
      latitudestart > 0,
      gearcondition %in% c("1", "2"),
      is.na(stationtype) | stationtype %in% c("1", "3", "9", "13"),
      distance >= 0.3, distance <= 5,
      is.na(gear) | !gear %in% obsolete_gear_codes
    )
  if (area) area_filter_lazy(out, cfg) else out
}

#' Stock-area condition evaluated in the database
#'
#' @param lazy Lazy station table.
#' @param cfg Project configuration.
area_filter_lazy <- function(lazy, cfg) {
  if (length(cfg$STOCK_SUBAREAS)) {
    prefixes <- paste0("27.", unlist(cfg$STOCK_SUBAREAS), ".")
    cond <- paste0("(", paste0("icesarea LIKE '", prefixes, "%'", collapse = " OR "), ")")
    return(dplyr::filter(lazy, dplyr::sql(cond)))
  }
  bb <- sf::st_bbox(sf::st_transform(read_region(cfg), 4326))
  dplyr::filter(lazy,
                longitudestart >= !!unname(bb["xmin"]), longitudestart <= !!unname(bb["xmax"]),
                latitudestart >= !!unname(bb["ymin"]), latitudestart <= !!unname(bb["ymax"]))
}

#' Exact stock-area test after collection (polygon rule only)
#'
#' @param x Collected station rows with `longitudestart`, `latitudestart`.
#' @param cfg Project configuration.
#' @return Logical vector: inside the stock area.
in_stock_area <- function(x, cfg) {
  if (length(cfg$STOCK_SUBAREAS)) {
    prefixes <- paste0("27.", unlist(cfg$STOCK_SUBAREAS), ".")
    return(Reduce(`|`, lapply(prefixes, function(p) startsWith(dplyr::coalesce(x$icesarea, ""), p))))
  }
  pts <- sf::st_as_sf(x, coords = c("longitudestart", "latitudestart"), crs = 4326,
                      remove = FALSE)
  region <- sf::st_transform(read_region(cfg), 4326)
  lengths(sf::st_intersects(pts, region)) > 0
}

#' Read the stock-area polygon (polygon rule)
#'
#' @param cfg Project configuration with `REGION_FILE`, `REGION_LAYER` and optionally
#'   `ACQUISITION_REGION`.
read_region <- function(cfg) {
  layer <- cfg$ACQUISITION_REGION_LAYER %||% cfg$REGION_LAYER
  sf::st_read(here::here(cfg$REGION_FILE), layer = layer, quiet = TRUE)
}

#' Conditional sample-quality rule (CoastalS code 23 keeps 1–2, others 1)
apply_samplequality <- function(x) {
  dplyr::filter(x, dplyr::if_else(
    !is.na(.data$cruiseseriescode) & .data$cruiseseriescode == "23",
    .data$samplequality %in% c("1", "2"),
    .data$samplequality %in% "1"
  ))
}

# Station-level columns kept in the roster.
station_cols <- c(
  "missionid", "serialnumber", "missiontype", "missiontypename", "missionnumber", "platform",
  "platformname", "cruise", "startyear", "station", "cruiseseriescode", "nation", "gear",
  "gearname", "gearcondition", "samplequality", "stationtype", "stationstartdate",
  "stationstopdate", "latitudestart", "longitudestart", "latitudeend", "longitudeend",
  "bottomdepthstart", "bottomdepthstop", "bottomdepthmean", "fishingdepthmean", "distance",
  "vesselspeed", "trawldoorspread", "wingspread", "verticaltrawlopening", "wirelength",
  "icesarea"
)

#' Compile the station dataset for one species
#'
#' Builds the qualifying-mission set from positive target catches after the standard filter,
#' then keeps every valid haul of those missions with the target catch joined on (true
#' zeros).
#'
#' @param con DuckDB connection to the IMR Biotic database.
#' @param cfg Project configuration (species already merged).
#' @param last_year Last year to include.
#' @return List with `stations` (one row per haul), `diagnostics`, `other_data`.
compile_species_stations <- function(con, cfg, last_year) {
  stnall <- dplyr::tbl(con, "stnall")
  filter_sp <- cfg$FILTER_SP

  lazy <- standard_haul_filter(stnall, cfg, last_year)
  n_candidate <- dplyr::pull(dplyr::count(lazy), n)
  if (n_candidate > (cfg$MAX_COLLECT_ROWS %||% 2e6))
    stop(n_candidate, " candidate catchsample rows exceed MAX_COLLECT_ROWS.")

  rows <- lazy |>
    dplyr::select(dplyr::all_of(c(station_cols, "commonname", "catchsampleid",
                                  "catchpartnumber", "catchcategory", "catchweight",
                                  "catchcount", "lengthsampleweight",
                                  "lengthsamplecount"))) |>
    dplyr::collect() |>
    apply_samplequality() |>
    dplyr::filter(in_stock_area(dplyr::pick(dplyr::everything()), cfg)) |>
    dplyr::mutate(haul_id = paste(missionid, serialnumber, sep = "_"))

  # Roster of all valid hauls, independent of the target catch.
  roster <- rows |>
    dplyr::select(dplyr::all_of(c("haul_id", station_cols))) |>
    dplyr::distinct(haul_id, .keep_all = TRUE)

  # Target catch per haul (sum of additive catchsamples).
  sp_rows <- dplyr::filter(rows, commonname %in% filter_sp)
  multi_sample <- sp_rows |>
    dplyr::count(haul_id, name = "n_catchsamples") |>
    dplyr::filter(n_catchsamples > 1)
  sp_catch <- sp_rows |>
    dplyr::group_by(haul_id) |>
    dplyr::summarise(
      biomass = sum(catchweight, na.rm = TRUE),
      count = sum(catchcount, na.rm = TRUE),
      lengthsampleweight = sum(lengthsampleweight, na.rm = TRUE),
      lengthsamplecount = sum(lengthsamplecount, na.rm = TRUE),
      weight_missing = any(is.na(catchweight)),
      count_missing = any(is.na(catchcount)),
      .groups = "drop"
    )

  # Inconsistent records: the length sample exceeds the catch in count or weight.
  # Compare only recorded totals: a missing catchcount or catchweight sums to 0 and
  # would otherwise flag (and drop) valid hauls.
  inconsistent <- dplyr::filter(
    sp_catch,
    (!count_missing & count < lengthsamplecount) |
      (!weight_missing & biomass < lengthsampleweight)
  )
  # Incomplete records: target recorded but no weight.
  incomplete <- dplyr::filter(sp_catch, weight_missing & biomass == 0)

  # Mission-level qualification (encountered-on-a-cruise).
  positive <- dplyr::filter(sp_catch, biomass > 0 | count > 0,
                            !haul_id %in% c(inconsistent$haul_id, incomplete$haul_id))
  qualifying_missions <- unique(roster$missionid[roster$haul_id %in% positive$haul_id])

  stations <- roster |>
    dplyr::filter(missionid %in% qualifying_missions,
                  !haul_id %in% c(inconsistent$haul_id, incomplete$haul_id)) |>
    dplyr::left_join(dplyr::select(sp_catch, haul_id, biomass, count), by = "haul_id") |>
    dplyr::mutate(biomass = dplyr::coalesce(biomass, 0), count = dplyr::coalesce(count, 0)) |>
    label_surveys()

  # Russian research vessels (nation codes 140 and 90): summarised before any exclusion, so the
  # documents can state what INCLUDE_RUSSIAN: false removes.
  russian <- dplyr::filter(stations, nation %in% c("140", "90"))
  russian <- list(missions = dplyr::n_distinct(russian$missionid), hauls = nrow(russian),
                  positive = sum(russian$biomass > 0))
  if (!isTRUE(cfg$INCLUDE_RUSSIAN))
    stations <- dplyr::filter(stations, !nation %in% c("140", "90"))

  excluded <- dplyr::bind_rows(lapply(cfg$EXCLUDE_CRUISES %||% list(), tibble::as_tibble))
  if (nrow(excluded) > 0)
    stations <- dplyr::filter(
      stations, !paste(platformname, cruise) %in% paste(excluded$platformname, excluded$cruise))
  stations <- lump_short_series(stations, cfg$MIN_SERIES_YEARS %||% 3)

  list(
    stations = stations,
    roster = dplyr::select(roster, haul_id, missionid, startyear, cruiseseriescode,
                           latitudestart, longitudestart),
    diagnostics = list(
      n_candidate_rows = n_candidate,
      n_valid_hauls = nrow(roster),
      n_qualifying_missions = length(qualifying_missions),
      inconsistent = inconsistent,
      duplicates = inconsistent,   # older name of `inconsistent`
      russian = russian,
      incomplete = incomplete,
      multi_sample = multi_sample
    )
  )
}

#' Swept area, density, dates and depth
#'
#' @param stations Output `stations` from [compile_species_stations()].
#' @param cfg Project configuration.
#' @return Stations with `swept_area` (nmi²), `rho_biomass` (kg nmi⁻²), `rho_abundance`
#'   (n nmi⁻²), `year`, `month`, `index_year`, `hour`, `depth` and depth diagnostics.
add_response_and_covariates <- function(stations, cfg) {
  out <- stations |>
    dplyr::mutate(
      gear_width = gear_width_m(gearname, geartype, cfg),   # GEAR_WIDTH / GEAR_WIDTHS (index_helpers.R)
      swept_area = swept_area_nmi2(distance, gear_width), # the one conversion (index_helpers.R)
      rho_biomass = biomass / swept_area,
      rho_abundance = count / swept_area,
      start_time = as.POSIXct(stationstartdate, tz = "UTC"),
      station_date = as.Date(start_time),
      duration_min = as.numeric(difftime(as.POSIXct(stationstopdate, tz = "UTC"),
                                         start_time, units = "mins")),
      year = as.integer(startyear),
      month = as.integer(format(start_time, "%m")),
      # Index year (config INDEX_YEAR_START_MONTH/LABEL); `year` stays the calendar year.
      index_year = index_year(year, month, cfg$INDEX_YEAR_START_MONTH %||% 1L,
                              cfg$INDEX_YEAR_LABEL %||% "start"),
      yday = as.integer(format(start_time, "%j")),
      # Haul start time in UTC, a catchability covariate (CATCHABILITY_TERMS: hour).
      hour = as.numeric(format(start_time, "%H")) + as.numeric(format(start_time, "%M")) / 60,
      depth_recorded = dplyr::coalesce(bottomdepthmean, bottomdepthstart, bottomdepthstop)
    )
  gebco <- ggOceanMaps::get_depth(
    data.frame(lon = out$longitudestart, lat = out$latitudestart),
    bathy.style = "rcb", bind = FALSE
  )
  out |>
    dplyr::mutate(
      depth_gebco = as.numeric(gebco),
      depth_source = dplyr::if_else(is.na(depth_recorded) | depth_recorded <= 0,
                                    "GEBCO", "recorded"),
      depth = dplyr::if_else(depth_source == "GEBCO", depth_gebco, depth_recorded),
      depth_ratio = depth_recorded / depth_gebco
    ) |>
    add_sun_altitude(cfg)
}

#' Sun altitude at the haul position, only when CATCHABILITY_TERMS includes it
#'
#' At high latitudes, where polar day and night decouple light from clock time, the sun's
#' altitude (degrees above the horizon) is a better proxy for diel catchability than `hour`.
#'
#' @param out Stations with `start_time`, `latitudestart` and `longitudestart`.
#' @param cfg Project configuration.
#' @return `out`, with `sun_altitude` when requested.
add_sun_altitude <- function(out, cfg) {
  if (!"sun_altitude" %in% unlist(cfg$CATCHABILITY_TERMS)) return(out)
  ensure_packages("suncalc")   # installed on demand; see R/0_setup.R
  sun <- suncalc::getSunlightPosition(
    data = data.frame(date = out$start_time, lat = out$latitudestart, lon = out$longitudestart)
  )
  dplyr::mutate(out, sun_altitude = sun$altitude * 180 / pi)
}

#' Individual length records of the target species for retained hauls
#'
#' @param con DuckDB connection.
#' @param cfg Project configuration.
#' @param stations Retained stations (`missionid`, `haul_id`).
#' @return Tibble with haul_id, length (cm), weight (kg), sex, raising factor.
collect_lengths <- function(con, cfg, stations) {
  missions <- unique(stations$missionid)
  haul_ids <- stations$haul_id
  dplyr::tbl(con, "indall") |>
    dplyr::filter(commonname %in% !!cfg$FILTER_SP, missionid %in% !!missions,
                  !is.na(length)) |>
    dplyr::select(missionid, serialnumber, catchsampleid, catchcount, lengthsamplecount,
                  length, individualweight, sex, maturationstage) |>
    dplyr::collect() |>
    dplyr::mutate(haul_id = paste(missionid, serialnumber, sep = "_")) |>
    dplyr::filter(haul_id %in% haul_ids) |>
    dplyr::mutate(
      # Biotic lengths are in metres; round away the floating-point error of the conversion
      # (0.58 * 100 = 57.999...), which otherwise drops fish to the bin below in floor() or cut().
      length_cm = round(length * 100, 6),
      weight_kg = individualweight,
      raising = dplyr::if_else(!is.na(catchcount) & !is.na(lengthsamplecount) &
                                 lengthsamplecount > 0, catchcount / lengthsamplecount, 1)
    )
}

#' Fit the length–weight relationship with ggFishPlots
#'
#' Log-log regression with `ggFishPlots::plot_lw()`. Records with an absolute standardised
#' residual above `outlier_sd` are flagged as gross errors, excluded from the fit and shown as
#' crosses in the returned figure.
#'
#' @param lengths Output of [collect_lengths()].
#' @param outlier_sd Standardised-residual threshold (`LW_OUTLIER_SD` in `config.yaml`).
#' @return List with `a`, `b` (weight in kg, length in cm), `n` (records in the fit),
#'   `outliers` (flagged records) and `plot` (ggplot).
fit_length_weight <- function(lengths, outlier_sd = 4) {
  d <- dplyr::filter(lengths, !is.na(weight_kg), weight_kg > 0, length_cm > 0)
  res <- ggFishPlots::plot_lw(as.data.frame(dplyr::select(d, length_cm, weight_kg)),
                              length = "length_cm", weight = "weight_kg",
                              outlier.sd = outlier_sd, xlab = "Length", ylab = "Weight",
                              verbose = FALSE)
  fit0 <- stats::lm(log(weight_kg) ~ log(length_cm), data = d)
  out <- abs(stats::rstandard(fit0)) > outlier_sd
  pars <- res$params
  list(a = pars$estimate[pars$term == "a"], b = pars$estimate[pars$term == "b"],
       n = sum(!out), outliers = d[out, ], plot = res$plot)
}

#' Fishable biomass fraction per haul
#'
#' Weight fraction of the catch at or above `over_cm`, from the raised length distribution
#' and the length–weight relationship. Positive hauls without length measurements get the
#' biomass-weighted mean fraction of their survey (mission), then of their cruise series and
#' year, then of the cruise series; `fishable_imputed` records which.
#'
#' @param stations Station data with `biomass`.
#' @param lengths Length records (gross errors removed).
#' @param lw Length–weight fit from [fit_length_weight()].
#' @param over_cm Threshold length (cm).
#' @return `stations` with `fishable_fraction`, `fishable_imputed`, `biomass_fishable`,
#'   `rho_biomass_fishable`.
add_fishable_biomass <- function(stations, lengths, lw, over_cm) {
  frac <- lengths |>
    dplyr::mutate(w = raising * lw$a * length_cm^lw$b) |>
    dplyr::group_by(haul_id) |>
    dplyr::summarise(fishable_fraction = sum(w[length_cm >= over_cm]) / sum(w),
                     n_measured = dplyr::n(), .groups = "drop")

  out <- stations |>
    dplyr::left_join(frac, by = "haul_id") |>
    dplyr::mutate(n_measured = dplyr::coalesce(n_measured, 0L))

  wmean <- function(f, w) if (all(is.na(f))) NA_real_ else stats::weighted.mean(f, w, na.rm = TRUE)
  by_mission <- out |> dplyr::filter(!is.na(fishable_fraction)) |>
    dplyr::group_by(missionid) |>
    dplyr::summarise(f_mission = wmean(fishable_fraction, biomass), .groups = "drop")
  by_cs_year <- out |> dplyr::filter(!is.na(fishable_fraction)) |>
    dplyr::group_by(cruiseseries, year) |>
    dplyr::summarise(f_cs_year = wmean(fishable_fraction, biomass), .groups = "drop")
  by_cs <- out |> dplyr::filter(!is.na(fishable_fraction)) |>
    dplyr::group_by(cruiseseries) |>
    dplyr::summarise(f_cs = wmean(fishable_fraction, biomass), .groups = "drop")

  out |>
    dplyr::left_join(by_mission, by = "missionid") |>
    dplyr::left_join(by_cs_year, by = c("cruiseseries", "year")) |>
    dplyr::left_join(by_cs, by = "cruiseseries") |>
    dplyr::mutate(
      fishable_imputed = dplyr::case_when(
        biomass == 0 ~ "zero catch",
        !is.na(fishable_fraction) ~ "measured",
        !is.na(f_mission) ~ "survey mean",
        !is.na(f_cs_year) ~ "series-year mean",
        !is.na(f_cs) ~ "series mean",
        TRUE ~ "none"
      ),
      fishable_fraction = dplyr::case_when(
        biomass == 0 ~ 0,
        !is.na(fishable_fraction) ~ fishable_fraction,
        TRUE ~ dplyr::coalesce(f_mission, f_cs_year, f_cs)
      ),
      biomass_fishable = biomass * fishable_fraction,
      rho_biomass_fishable = biomass_fishable / swept_area
    ) |>
    dplyr::select(-f_mission, -f_cs_year, -f_cs)
}

#' Counts of other data types for the species in the stock area (no positions)
#'
#' @param con DuckDB connection.
#' @param cfg Project configuration.
#' @return Tibble of station counts by mission type and gear category.
other_data_summary <- function(con, cfg) {
  dplyr::tbl(con, "stnall") |>
    dplyr::filter(commonname %in% !!cfg$FILTER_SP) |>
    area_filter_lazy(cfg) |>
    dplyr::distinct(missionid, serialnumber, missiontypename, gearcategory, startyear,
                    icesarea, longitudestart, latitudestart) |>
    dplyr::collect() |>
    dplyr::filter(in_stock_area(dplyr::pick(dplyr::everything()), cfg)) |>
    dplyr::group_by(missiontypename, gearcategory) |>
    dplyr::summarise(stations = dplyr::n(), first_year = min(startyear, na.rm = TRUE),
                     last_year = max(startyear, na.rm = TRUE), .groups = "drop") |>
    dplyr::arrange(dplyr::desc(stations))
}

#' Prediction region: survey coverage of ICES subareas 1 and 2
#'
#' Concave hull of all valid research bottom-trawl hauls in the stock area (species
#' independent, so species in one project can share the region), optionally cut at a
#' southern latitude (e.g. 62°N, the southern boundary of ICES Subarea 2).
#'
#' @param roster Valid-haul roster with `longitudestart`, `latitudestart`.
#' @param crs Projected CRS (EPSG).
#' @param ratio Concavity ratio for [sf::st_concave_hull()].
#' @param label Region name (`REGION` in `config.yaml`).
#' @return sf polygon with a `region` column.
build_prediction_region <- function(roster, crs, ratio = 0.05, label = "ALL",
                                    min_lat = NULL) {
  hull <- sf::st_as_sf(roster, coords = c("longitudestart", "latitudestart"), crs = 4326) |>
    sf::st_transform(crs) |>
    sf::st_union() |>
    sf::st_concave_hull(ratio = ratio) |>
    sf::st_buffer(5000)
  if (!is.null(min_lat)) {
    # Densified lon/lat box north of min_lat (dense vertices keep the edge on the parallel
    # after projection; avoids an lwgeom dependency).
    lon <- seq(-60, 100, by = 0.25)
    lat <- seq(min_lat, 89, by = 0.25)
    box <- rbind(cbind(lon, min_lat), cbind(100, lat), cbind(rev(lon), 89), cbind(-60, rev(lat)))
    north <- sf::st_transform(sf::st_sfc(sf::st_polygon(list(box)), crs = 4326), crs)
    hull <- sf::st_intersection(hull, north)
  }
  sf::st_sf(region = label, geometry = sf::st_make_valid(hull))
}

#' Quality-filtered positive bottom-trawl hauls without the area filter
#'
#' Used for the overview map that shows which observations fall inside and outside the
#' stock area. Applies the standard haul filter except the stock-area condition, within
#' `MAP_LIMITS`.
#'
#' @param con DuckDB connection.
#' @param cfg Project configuration (species merged).
#' @param last_year Last year to include.
#' @return Tibble of positive hauls with `inside` (in the stock area).
collect_positive_observations <- function(con, cfg, last_year) {
  lim <- unlist(cfg$MAP_LIMITS)
  dplyr::tbl(con, "stnall") |>
    dplyr::filter(commonname %in% !!cfg$FILTER_SP, catchweight > 0 | catchcount > 0) |>
    standard_haul_filter(cfg, last_year, area = FALSE) |>
    dplyr::filter(longitudestart >= !!lim[1], longitudestart <= !!lim[2],
                  latitudestart >= !!lim[3], latitudestart <= !!lim[4]) |>
    dplyr::distinct(missionid, serialnumber, cruiseseriescode, samplequality, startyear,
                    icesarea, longitudestart, latitudestart) |>
    dplyr::collect() |>
    apply_samplequality() |>
    dplyr::mutate(inside = in_stock_area(dplyr::pick(dplyr::everything()), cfg))
}

#' Reference-code descriptions for the quality fields
#'
#' @param con DuckDB connection.
#' @return Tibble of codeindex rows for gearcondition, samplequality and stationtype.
quality_code_table <- function(con) {
  dplyr::tbl(con, "codeindex") |>
    dplyr::filter(reftable %in% c("gearcondition", "samplequality", "stationtype")) |>
    dplyr::select(reftable, code, shortname, description) |>
    dplyr::collect()
}

#' Tow-distance diagnostics: all valid hauls and target-positive hauls before the distance
#' and unspecified-gear filters
#'
#' @param con DuckDB connection.
#' @param cfg Project configuration (species merged).
#' @param last_year Last year to include.
#' @return Tibble, one row per haul: distance, gear, cruiseseriescode, target catch (kg).
distance_diagnostics <- function(con, cfg, last_year) {
  first_year <- as.integer(cfg$FIRST_YEAR)
  base <- dplyr::tbl(con, "stnall") |>
    dplyr::filter(
      gearcategory == "Bottom trawls",
      missiontypename %in% c("Forskningsfartøy", "Leiefartøy"),
      startyear >= first_year, startyear <= last_year,
      gearcondition %in% c("1", "2"),
      is.na(stationtype) | stationtype %in% c("1", "3", "9", "13")
    ) |>
    area_filter_lazy(cfg)
  hauls <- base |>
    dplyr::distinct(missionid, serialnumber, cruiseseriescode, samplequality, gear,
                    distance, icesarea, longitudestart, latitudestart) |>
    dplyr::collect() |>
    apply_samplequality() |>
    dplyr::filter(in_stock_area(dplyr::pick(dplyr::everything()), cfg)) |>
    dplyr::distinct(missionid, serialnumber, .keep_all = TRUE)
  catch <- base |>
    dplyr::filter(commonname %in% !!cfg$FILTER_SP) |>
    dplyr::group_by(missionid, serialnumber) |>
    dplyr::summarise(catch_kg = sum(catchweight, na.rm = TRUE), .groups = "drop") |>
    dplyr::collect()
  hauls |>
    dplyr::left_join(catch, by = c("missionid", "serialnumber")) |>
    dplyr::mutate(catch_kg = dplyr::coalesce(catch_kg, 0)) |>
    dplyr::select(cruiseseriescode, gear, distance, catch_kg)
}

#' Survey label for the Other-survey table
#'
#' Short cruise-series name and code when the survey has a code; otherwise the survey name
#' from `SURVEY_NAMES` in `config.yaml` (keyed by cruise number); otherwise "–".
#'
#' @param code Cruise-series code.
#' @param short Short cruise-series name (`series_short`).
#' @param cruise Cruise number.
#' @param cfg Project configuration.
survey_label <- function(code, short, cruise, cfg) {
  code <- dplyr::na_if(as.character(code), "NA")
  named <- unlist(cfg$SURVEY_NAMES)
  by_cruise <- if (length(named)) unname(named[as.character(cruise)]) else NA_character_
  dplyr::case_when(
    !is.na(code) ~ paste0(dplyr::coalesce(short, "?"), " (", code, ")"),
    !is.na(by_cruise) ~ by_cruise,
    TRUE ~ "–"
  )
}

#' Prediction region of a stock from its positive hauls
#'
#' Concave hull of the hauls that caught the species, buffered and cut to the stock-area
#' polygon, so that the prediction grid does not cover areas with only zero observations.
#' The region never extends outside the stock polygon: the buffer would otherwise carry it
#' into neighbouring stock areas, where the haul filter has removed the data, and the model
#' would predict density where it has no observations. Hauls positioned outside the polygon
#' (coded to the stock area but lying just across its boundary, or in fjords the polygon does
#' not cover) fall outside the region and must be removed from the model data with it. Land
#' and depth limits are applied later when the prediction grid is built.
#'
#' @param dt Compiled station data (`biomass`, `longitudestart`, `latitudestart`).
#' @param stock_area Stock-area polygon from [read_stock_area()].
#' @param crs Projected CRS for the hull (`CRS` in `config.yaml`).
#' @param buffer_km Buffer around the hull (`REGION_BUFFER_KM`).
#' @param ratio Concavity ratio for [sf::st_concave_hull()] (`REGION_CONCAVITY`).
#' @param label Region name.
#' @return sf polygon with a `region` column.
build_stock_region <- function(dt, stock_area, crs, buffer_km = 50, ratio = 0.1,
                               label = "prediction region") {
  pos <- dplyr::filter(dt, biomass > 0)
  pts <- sf::st_as_sf(pos, coords = c("longitudestart", "latitudestart"), crs = 4326) |>
    sf::st_transform(crs)
  # Cut to the stock polygon only: never extend the region outside it (see above).
  area <- sf::st_union(sf::st_transform(sf::st_make_valid(stock_area), crs))
  pts |>
    sf::st_union() |>
    sf::st_concave_hull(ratio = ratio) |>
    sf::st_buffer(buffer_km * 1000) |>
    sf::st_intersection(area) |>
    sf::st_make_valid() |>
    sf::st_sf(region = label, geometry = _)
}

#' Tow speed from distance and duration; implausible durations set to NA
#'
#' The towed distance is taken as correct, because it defines the swept area. When the speed
#' implied by distance and duration is outside `limits`, the start/stop times are the likely
#' error: `duration_min` and `tow_speed` are set to `NA` and `speed_flag` is `TRUE`. The haul
#' is kept.
#'
#' @param dt Stations with `distance` (nmi) and `duration_min`.
#' @param limits Plausible tow speeds (knots), `TOW_SPEED_LIMITS` in `config.yaml`.
#' @return `dt` with `tow_speed` (knots) and `speed_flag`.
clean_tow_speed <- function(dt, limits = c(1.5, 6)) {
  limits <- as.numeric(unlist(limits))
  speed <- dt$distance / (dt$duration_min / 60)
  bad <- !is.na(speed) & (!is.finite(speed) | speed < limits[1] | speed > limits[2])
  dt$speed_flag <- bad
  dt$tow_speed <- dplyr::if_else(bad, NA_real_, speed)
  dt$duration_min[bad] <- NA_real_
  dt
}

#' Hauls whose position cannot be right: deep water on GEBCO, shallow recorded depth
#'
#' A bottom-trawl haul whose position lies deeper than `min_gebco` m on GEBCO while its
#' recorded bottom depth is less than `1 / ratio` of that (or missing) has a wrong position:
#' the trawl did not fish in the deep ocean. Such hauls cannot be placed in space and are
#' removed in the survey selection (`POSITION_ERROR_DEPTH`, `POSITION_ERROR_RATIO`).
#'
#' @param dt Stations with `depth_gebco` and `depth_recorded`.
#' @param min_gebco GEBCO depth (m) beyond which a position is checked.
#' @param ratio Factor by which GEBCO depth must exceed the recorded depth.
#' @return The flagged rows of `dt`.
flag_position_errors <- function(dt, min_gebco = 1500, ratio = 3) {
  dplyr::filter(
    dt, !is.na(depth_gebco), depth_gebco > min_gebco,
    is.na(depth_recorded) | depth_recorded <= 0 | depth_recorded * ratio < depth_gebco
  )
}

#' Hauls at the same date and position, classified by vessel and start time
#'
#' @param dt Stations with `station_date`, `start_time`, `platform`, positions.
#' @param max_minutes Start times closer than this on the same vessel are possible double
#'   entries.
#' @return Hauls in groups of more than one with `pair_type`: "different vessels" (paired or
#'   comparison hauls; not duplicates), "same vessel, repeated tow" (start times differ;
#'   repeated or experimental tows) or "same vessel, same start time" (possible double entry).
classify_same_position_hauls <- function(dt, max_minutes = 30) {
  dt |>
    dplyr::mutate(key = paste(station_date, round(latitudestart, 2),
                              round(longitudestart * cos(latitudestart * pi / 180), 2))) |>
    dplyr::group_by(key) |>
    dplyr::filter(dplyr::n() > 1) |>
    dplyr::mutate(n_vessels = dplyr::n_distinct(platform)) |>
    dplyr::group_by(key, platform) |>
    dplyr::arrange(start_time, .by_group = TRUE) |>
    dplyr::mutate(
      gap = pmin(abs(as.numeric(difftime(start_time, dplyr::lag(start_time), units = "mins"))),
                 abs(as.numeric(difftime(dplyr::lead(start_time), start_time, units = "mins"))),
                 na.rm = TRUE),
      n_same = dplyr::n()
    ) |>
    dplyr::ungroup() |>
    dplyr::mutate(pair_type = dplyr::case_when(
      n_same > 1 & !is.na(gap) & gap < max_minutes ~ "same vessel, same start time",
      n_same > 1 ~ "same vessel, repeated tow",
      TRUE ~ "different vessels"
    ))
}

#' Hauls whose position lies in another ICES subarea than the recorded area code
#'
#' @param dt Stations with `icesarea` and positions.
#' @param ices_file ICES areas as an sf object (from [read_ices_areas()]) or a file path,
#'   with `Area_Full`.
#' @return The mismatching rows with `ices_position`, or `NULL` without a file.
ices_area_mismatch <- function(dt, ices_file) {
  if (is.null(ices_file)) return(NULL)
  if (!inherits(ices_file, "sf")) {
    if (!file.exists(ices_file)) return(NULL)
    ices_file <- sf::read_sf(ices_file)
  }
  ices <- sf::st_make_valid(ices_file)[, "Area_Full"]
  pts <- sf::st_as_sf(dplyr::select(dt, haul_id, icesarea, longitudestart, latitudestart),
                      coords = c("longitudestart", "latitudestart"), crs = 4326) |>
    sf::st_transform(sf::st_crs(ices))
  hit <- sf::st_join(pts, ices, join = sf::st_intersects, left = TRUE) |>
    sf::st_drop_geometry() |>
    dplyr::group_by(haul_id, icesarea) |>
    dplyr::summarise(ices_position = paste(unique(Area_Full), collapse = ", "), .groups = "drop")
  # Compare at subarea level (27.1, 27.2, ...), which defines the stocks. Division codes
  # differ systematically between Biotic and the 2021 polygons along some boundaries (for
  # example 27.2.b.2 in Biotic vs 27.2.a.2 in the polygons at 73.5-73.8 N), which is a
  # definition difference rather than a record error.
  subarea <- function(x) sub("^([0-9]+\\.[0-9]+).*$", "\\1", x)
  dplyr::filter(hit, !is.na(icesarea), ices_position != "NA",
                subarea(icesarea) != subarea(ices_position))
}

#' Data checks for the compiled station and length data
#'
#' Checks flag hauls for inspection; none removes data.
#'
#' @param dt Compiled station data.
#' @param lengths Length records with `haul_id`, `length_cm`, `raising`, `catchsampleid`,
#'   `catchcount`.
#' @param lw Length–weight fit (`a`, `b`).
#' @param region Prediction-region polygon (or `NULL`).
#' @param ices_file ICES areas shapefile for the area-code check (or `NULL`).
#' @param max_depth Deepest prediction-grid depth (m), `MAX_DEPTH` (or `NULL`).
#' @param depth_ratio Factor by which recorded and GEBCO depth may differ before a haul is
#'   flagged.
#' @return Tibble of checks with the number of flagged hauls or records; attribute
#'   `flagged` lists the flagged hauls and attribute `same_position` the hauls at a shared
#'   date and position.
data_checks <- function(dt, lengths, lw, region = NULL, ices_file = NULL, max_depth = NULL,
                        depth_ratio = 2) {
  pos <- dplyr::filter(dt, biomass > 0)
  # Mean fish weight in the catch against the mean predicted weight of the measured fish
  pred <- lengths |>
    dplyr::mutate(w = lw$a * length_cm^lw$b) |>
    dplyr::group_by(haul_id) |>
    dplyr::summarise(pred_mean_w = stats::weighted.mean(w, raising), .groups = "drop")
  wcheck <- pos |>
    dplyr::filter(count > 0) |>
    dplyr::inner_join(pred, by = "haul_id") |>
    dplyr::mutate(ratio = (biomass / count) / pred_mean_w)
  # Share of the haul count covered by the length-measured catch samples
  cover <- lengths |>
    dplyr::distinct(haul_id, catchsampleid, catchcount) |>
    dplyr::group_by(haul_id) |>
    dplyr::summarise(measured_count = sum(catchcount, na.rm = TRUE), .groups = "drop") |>
    dplyr::inner_join(dplyr::select(pos, haul_id, count), by = "haul_id") |>
    dplyr::filter(count > 0)
  speed_flag <- if ("speed_flag" %in% names(dt)) dt$speed_flag else rep(NA, nrow(dt))
  outside <- if (is.null(region)) NA_integer_ else {
    pts <- sf::st_as_sf(pos, coords = c("longitudestart", "latitudestart"), crs = 4326) |>
      sf::st_transform(sf::st_crs(region))
    sum(lengths(sf::st_intersects(pts, region)) == 0)
  }
  years <- seq(min(dt$year), max(dt$year))
  same_pos <- classify_same_position_hauls(dt)
  dup <- dplyr::filter(same_pos, pair_type == "same vessel, same start time")
  ices_mis <- ices_area_mismatch(dt, ices_file)
  depth_mis <- dplyr::filter(dt, !is.na(depth_ratio),
                             depth_ratio > !!depth_ratio | depth_ratio < 1 / !!depth_ratio)
  deep_pos <- if (is.null(max_depth)) pos[0, ] else dplyr::filter(pos, depth > max_depth)
  flagged <- dplyr::bind_rows(
    dplyr::transmute(dup, haul_id, check = "possible double entry (same vessel, start time and position)",
                     value = gap),
    dplyr::transmute(dplyr::filter(wcheck, ratio > 3 | ratio < 1 / 3), haul_id,
                     check = "mean fish weight", value = ratio),
    dplyr::transmute(dplyr::filter(dt, speed_flag %in% TRUE), haul_id,
                     check = "tow speed implausible; duration set to NA",
                     value = distance),
    if (!is.null(ices_mis)) dplyr::transmute(ices_mis, haul_id,
                     check = paste0("ICES area code ", icesarea, " but position in ", ices_position),
                     value = NA_real_),
    dplyr::transmute(depth_mis, haul_id, check = "recorded depth / GEBCO depth",
                     value = depth_ratio),
    dplyr::transmute(deep_pos, haul_id, check = "positive haul deeper than MAX_DEPTH (m)",
                     value = depth)
  )
  n_type <- function(x) sum(same_pos$pair_type == x)
  out <- tibble::tibble(
    Check = c(
      "Mean fish weight in the catch differs from the length-based prediction by more than a factor of 3",
      "Length-measured catch samples cover less than 90 % of the haul count",
      "Fishable biomass exceeds total biomass",
      "Density differs from catch / swept area",
      "Tow speed (distance / duration) implausible; duration set to NA, distance kept",
      "Recorded ICES subarea differs from the subarea of the position",
      paste0("Recorded depth differs from GEBCO depth by more than a factor of ", depth_ratio),
      "Positive hauls outside the prediction region",
      if (is.null(max_depth)) "Positive hauls deeper than the prediction grid" else
        paste0("Positive hauls deeper than the prediction grid (", max_depth, " m)"),
      "Years without positive hauls",
      "Same date and position (about 1 km): different vessels (paired or comparison hauls)",
      "Same date and position: same vessel, different start times (repeated tows)",
      "Same date and position: same vessel, start times < 30 min apart (possible double entry)"
    ),
    Unit = c("hauls", "hauls", "hauls", "hauls", "hauls", "hauls", "hauls", "hauls", "hauls",
             "years", "hauls", "hauls", "hauls"),
    Flagged = c(
      sum(wcheck$ratio > 3 | wcheck$ratio < 1 / 3),
      sum(cover$measured_count / cover$count < 0.9),
      sum(dt$biomass_fishable > dt$biomass + 1e-9),
      sum(abs(dt$rho_biomass - dt$biomass / dt$swept_area) > 1e-6),
      sum(speed_flag, na.rm = TRUE),
      if (is.null(ices_mis)) NA_integer_ else nrow(ices_mis),
      nrow(depth_mis),
      outside,
      nrow(deep_pos),
      sum(!years %in% pos$year),
      n_type("different vessels"),
      n_type("same vessel, repeated tow"),
      n_type("same vessel, same start time")
    ),
    Of = c(nrow(wcheck), nrow(cover), nrow(dt), nrow(dt), sum(!is.na(dt$distance)), nrow(dt),
           sum(!is.na(dt$depth_ratio)), nrow(pos), nrow(pos), length(years), nrow(dt), nrow(dt),
           nrow(dt))
  )
  attr(out, "flagged") <- flagged
  attr(out, "same_position") <- same_pos
  out
}
