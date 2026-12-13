#!/usr/bin/Rscript
## Pin BLAS/OpenMP thread pools to 1 by default (only if unset) to prevent oversubscription
for (.thr_var in c("OPENBLAS_NUM_THREADS", "OMP_NUM_THREADS", "MKL_NUM_THREADS", "BLIS_NUM_THREADS", "VECLIB_MAXIMUM_THREADS")) {
    if (!nzchar(Sys.getenv(.thr_var, unset = ""))) {
        .thr_val <- list("1")
        names(.thr_val) <- .thr_var
        do.call(Sys.setenv, .thr_val)
        rm(.thr_val)
    }
}
rm(.thr_var)

## Follow the host/container /etc/localtime symlink when TZ is unset (avoids stale /etc/timezone mismatch)
.cur_tz <- trimws(Sys.getenv("TZ", unset = ""))
if (!nzchar(.cur_tz) || identical(.cur_tz, ":/etc/localtime") || identical(.cur_tz, "/etc/localtime")) {
    .lt_link <- tryCatch(Sys.readlink("/etc/localtime"), error = function(e) NA_character_)
    if (length(.lt_link) == 1L && !is.na(.lt_link) && nzchar(.lt_link)) {
        .lt_real <- tryCatch(normalizePath("/etc/localtime", mustWork = FALSE), error = function(e) "")
        .zi_prefix <- "/usr/share/zoneinfo/"
        .lt_mounts <- tryCatch(readLines("/proc/mounts", warn = FALSE), error = function(e) character(0))
        .lt_is_mounted <- any(vapply(strsplit(.lt_mounts, " ", fixed = TRUE), function(p) length(p) >= 2L && identical(p[2L], .lt_real), logical(1L)))
        if (!.lt_is_mounted && startsWith(.lt_real, .zi_prefix)) {
            .tz_cand <- sub("^(posix|right)/", "", substr(.lt_real, nchar(.zi_prefix) + 1L, nchar(.lt_real)))
            if (nzchar(.tz_cand) && (.tz_cand %in% OlsonNames())) {
                Sys.setenv(TZ = .tz_cand)
            }
            rm(.tz_cand)
        }
        rm(.lt_mounts, .lt_is_mounted, .lt_real, .zi_prefix)
    }
    rm(.lt_link)
}
rm(.cur_tz)

suppressPackageStartupMessages(require(pacman, quietly = TRUE))

## Variables defined in this file should be always globally accessible in any other R file/script
## This file must be always included as a start point in any other R process
p_load(config)

args <- commandArgs(TRUE)

SERVER_NAME <- args[1]
SERVER_TYPES <- c("analysis", "plots")

if(is.na(SERVER_NAME) || is.null(SERVER_NAME) || grepl("^--slot=[0-9]+$", SERVER_NAME)){
    SERVER_NAME <- "cron_analysis"
}

.dt_env <- trimws(Sys.getenv("R_DATATABLE_NUM_THREADS", unset = ""))
if (!nzchar(.dt_env)) {
    .dt_env <- trimws(Sys.getenv("PANDORA_R_DATATABLE_NUM_THREADS", unset = ""))
}
if (!nzchar(.dt_env)) {
    .dt_env <- trimws(Sys.getenv("PANDORA_DT_THREADS", unset = ""))
}
.dt_default <- if (identical(SERVER_NAME, "cron_analysis")) 1L else 2L
.dt_parsed <- suppressWarnings(as.integer(.dt_env))
.dt_threads <- if (length(.dt_parsed) == 1L && !is.na(.dt_parsed) && .dt_parsed >= 1L) .dt_parsed else .dt_default
if (!nzchar(trimws(Sys.getenv("R_DATATABLE_NUM_THREADS", unset = "")))) {
    Sys.setenv(R_DATATABLE_NUM_THREADS = as.character(.dt_threads))
}
if (requireNamespace("data.table", quietly = TRUE)) {
    data.table::setDTthreads(.dt_threads)
}
rm(.dt_env, .dt_default, .dt_parsed, .dt_threads)

pandoraConfig <- config::get(file = "config.yml")


if(!(SERVER_NAME %in% names(pandoraConfig))){
    if(SERVER_NAME != "cron_analysis"){
        stop("Cannot find configuration for given server name!")    
    }
}

# Allow PM2 multi-worker pool to bind per-worker ports via PANDORA_PORT env var
env_port <- suppressWarnings(as.integer(Sys.getenv("PANDORA_PORT", unset = "")))
if (length(env_port) == 1L && !is.na(env_port) && env_port >= 1L && env_port <= 65535L &&
    SERVER_NAME %in% names(pandoraConfig) && !is.null(pandoraConfig[[SERVER_NAME]]$server)) {
    pandoraConfig[[SERVER_NAME]]$server$proxy_port <- env_port
}

pandora_ensure_private_dir <- function(path, mode = "2770", fallback_mode = "0770") {
    if (is.null(path) || !is.character(path) || length(path) != 1L || is.na(path) || !nzchar(path)) {
        return(invisible(FALSE))
    }
    if (!dir.exists(path)) {
        dir.create(path, recursive = TRUE, showWarnings = FALSE, mode = fallback_mode)
    }
    if (dir.exists(path)) {
        ok <- isTRUE(tryCatch(suppressWarnings(Sys.chmod(path, mode = mode, use_umask = FALSE)), error = function(e) FALSE))
        if (!ok && !identical(mode, fallback_mode)) {
            invisible(tryCatch(suppressWarnings(Sys.chmod(path, mode = fallback_mode, use_umask = FALSE)), error = function(e) FALSE))
        }
    }
    invisible(dir.exists(path))
}

pandora_resolve_runtime_dir <- function() {
    env_rt <- trimws(Sys.getenv("PANDORA_RUNTIME_PATH", unset = ""))
    if (nzchar(env_rt)) {
        return(sub("/+$", "", env_rt))
    }
    cfg_rt <- tryCatch({
        v <- pandoraConfig$storage$runtime_path
        if (is.null(v) || length(v) < 1L || is.na(v[1L])) "" else trimws(as.character(v[1L]))
    }, error = function(e) "")
    if (nzchar(cfg_rt) && !identical(cfg_rt, "PLACEHOLDER")) {
        return(sub("/+$", "", cfg_rt))
    }
    data_path <- tryCatch({
        v <- pandoraConfig$storage$local$data_path
        if (is.null(v) || length(v) < 1L || is.na(v[1L])) "" else trimws(as.character(v[1L]))
    }, error = function(e) "")
    if (nzchar(data_path) && !identical(data_path, "PLACEHOLDER")) {
        parent_dir <- dirname(sub("/+$", "", data_path))
        cand_rt <- file.path(parent_dir, "runtime")
        if ((dir.exists(cand_rt) && file.access(cand_rt, 2) == 0) ||
            (dir.exists(parent_dir) && file.access(parent_dir, 2) == 0)) {
            return(cand_rt)
        }
    }
    file.path(normalizePath(file.path(getwd(), ".."), mustWork = FALSE), "runtime")
}

.pandora_secret_env <- new.env(parent = emptyenv())

pandora_cache_secret <- function() {
    cfg_sec <- tryCatch({
        v <- pandoraConfig$secret
        if (is.null(v) || length(v) < 1L || is.na(v[1L])) "" else trimws(as.character(v[1L]))
    }, error = function(e) "")
    if (nzchar(cfg_sec) && !identical(cfg_sec, "SECRET_PLACEHOLDER") && !identical(cfg_sec, "PLACEHOLDER")) {
        return(cfg_sec)
    }
    if (!base::exists("ephemeral", envir = .pandora_secret_env, inherits = FALSE)) {
        raw_b <- tryCatch(
            openssl::rand_bytes(32L),
            error = function(e) {
                con <- file("/dev/urandom", "rb")
                on.exit(close(con), add = TRUE)
                readBin(con, "raw", n = 32L)
            }
        )
        base::assign("ephemeral", paste(sprintf("%02x", as.integer(raw_b)), collapse = ""), envir = .pandora_secret_env)
    }
    base::get("ephemeral", envir = .pandora_secret_env, inherits = FALSE)
}

TEMP_DIR <- pandora_resolve_runtime_dir()
dir.create(file.path(TEMP_DIR, "tmp"), recursive = TRUE, mode = "0770", showWarnings = FALSE)
PLOTS_CACHE_DIR <- file.path(TEMP_DIR, "plots_cache")
UPTIME_PID <- file.path(TEMP_DIR, paste0("uptime_", SERVER_NAME, ".pid"))
if (identical(SERVER_NAME, "cron_analysis")) {
    .cron_slot_raw <- trimws(Sys.getenv("PANDORA_CRON_SLOT", unset = ""))
    if (!nzchar(.cron_slot_raw)) {
        .cron_slot_arg <- grep("^--slot=[0-9]+$", args, value = TRUE)
        if (length(.cron_slot_arg) >= 1L) {
            .cron_slot_raw <- sub("^--slot=", "", .cron_slot_arg[1L])
        }
        rm(.cron_slot_arg)
    }
    .cron_slot_int <- suppressWarnings(as.integer(.cron_slot_raw))
    if (length(.cron_slot_int) == 1L && !is.na(.cron_slot_int) && .cron_slot_int > 0L) {
        UPTIME_PID <- file.path(TEMP_DIR, sprintf("uptime_cron_analysis_slot_%d.pid", .cron_slot_int))
    }
    rm(.cron_slot_raw, .cron_slot_int)
}

get_plots_cache_dir <- function(uid = NULL) {
    eff_uid <- if (!is.null(uid)) uid else getOption("pandora.current_uid", NULL)
    uid_int <- if (!is.null(eff_uid) && length(eff_uid) >= 1L) suppressWarnings(as.integer(eff_uid[1L])) else NA_integer_
    target_dir <- if (!is.na(uid_int) && uid_int > 0L) {
        file.path(PLOTS_CACHE_DIR, paste0("uid_", uid_int))
    } else {
        PLOTS_CACHE_DIR
    }
    pandora_ensure_private_dir(target_dir, mode = "2770", fallback_mode = "0770")
    target_dir
}

resolve_plots_cache_dir <- function(uid = NULL) {
    if (exists("get_plots_cache_dir", mode = "function")) {
        return(get_plots_cache_dir(uid = uid))
    }
    if (exists("PLOTS_CACHE_DIR", inherits = TRUE)) {
        d <- base::get("PLOTS_CACHE_DIR", inherits = TRUE)
        pandora_ensure_private_dir(d, mode = "2770", fallback_mode = "0770")
        return(d)
    }
    tempdir(check = TRUE)
}

## Load libraries that are commonly used
p_load(DBI)
p_load(pool)
p_load(urltools)

.db_pool_max_raw <- suppressWarnings(as.integer(trimws(Sys.getenv("PANDORA_R_DB_POOL_MAX", unset = ""))))
.db_pool_max <- if (length(.db_pool_max_raw) == 1L && !is.na(.db_pool_max_raw)) {
    as.integer(max(2L, min(16L, .db_pool_max_raw)))
} else {
    4L
}
rm(.db_pool_max_raw)

databasePool <- pool::dbPool(
        drv = RMySQL::MySQL(), ## RMySQL::MySQL() --- RMariaDB::MariaDB()
        dbname = pandoraConfig$database$dbname,
        host = pandoraConfig$database$host,
        port = pandoraConfig$database$port,
        username = pandoraConfig$database$user,
        password = pandoraConfig$database$password,
        maxSize = .db_pool_max,
        idleTimeout = 3600000
)

RNGkind("Mersenne-Twister")
set.seed(1337) 
 
## If warn is one, warnings are printed as they occur.
## If warn is two or larger all warnings are turned into errors.
## https://stat.ethz.ch/R-manual/R-devel/library/base/html/options.html
options(warn=1, warning.length=8170)
options(scipen=999)  # turn-off scientific notation like 1e+48
# options(error = quote(dump.frames(paste0(TEMP_DIR,"/error_dump_", SERVER_NAME), TRUE)))
options(ggrepel.max.overlaps = Inf)
# Prevent implicit dev.new() (e.g. grid/ggplotGrob/plotROC/tableplot) from writing stray Rplots.pdf to cwd
options(device = function(...) {
    dots <- list(...)
    dots$file <- NULL
    do.call(grDevices::pdf, c(list(file = NULL), dots))
})

Sys.setlocale("LC_ALL", "C")

source("server/includes/functions/helpers.R")
source("server/includes/functions/database.R")
source("server/includes/functions/user_logger.R")

create_directory(TEMP_DIR)
dir.create(file.path(TEMP_DIR, "tmp"), recursive = TRUE, mode = "0770", showWarnings = FALSE)
for (.rt_sub in c("tmp", "downloads", "plots_cache", "locks", "cron_data", "extract")) {
    pandora_ensure_private_dir(file.path(TEMP_DIR, .rt_sub), mode = "2770", fallback_mode = "0770")
}
rm(.rt_sub)

## local or remote
WORKING_MODE <- get_working_mode(pandoraConfig)
source("server/includes/functions/file_system/main.R")

if (!identical(SERVER_NAME, "cron_analysis")) {
    cat(paste0("===> INFO: WORKING MODE: ", WORKING_MODE, " \r\n"))
}

if(WORKING_MODE == "local"){
    source("server/includes/functions/file_system/adapters/local.R")
}else{
    require(aws.s3)
    source("server/includes/functions/file_system/adapters/s3.R")
}

## MAIN Route handler
pandora <- list(filter = list(), handle = list(analysis = list(), general = list(), plots = list() ))

## Load Shared API Endpoints
source("server/includes/api/main.R")
source("server/includes/api/filters.R")
