# Helper function to normalize scores with NA handling
#' @keywords internal
normalize <- function(x) {
    x <- as.numeric(x)
    valid <- is.finite(x)
    if (!any(valid)) return(rep(NA_real_, length(x)))
    rng <- range(x[valid])
    if (rng[2] == rng[1]) {
        out <- rep(NA_real_, length(x))
        out[valid] <- 0.5
        return(out)
    }
    (x - rng[1]) / (rng[2] - rng[1])
}

#' @title Safe ggplot2 theme resolver
#' @description Resolves a ggplot2 theme name against an explicit allowlist instead of eval(parse(...))
#' @param theme_name character
#' @param default character
#' @return ggplot2 theme object
safe_ggplot_theme <- function(theme_name, default = "theme_gray") {
    allowed <- list(
        theme_gray = ggplot2::theme_gray,
        theme_grey = ggplot2::theme_grey,
        theme_bw = ggplot2::theme_bw,
        theme_linedraw = ggplot2::theme_linedraw,
        theme_light = ggplot2::theme_light,
        theme_dark = ggplot2::theme_dark,
        theme_minimal = ggplot2::theme_minimal,
        theme_classic = ggplot2::theme_classic,
        theme_void = ggplot2::theme_void
    )
    key <- if (is.character(theme_name) && length(theme_name) == 1 && !is.na(theme_name) && theme_name %in% names(allowed)) {
        theme_name
    } else {
        default
    }
    allowed[[key]]()
}

#' @title Null/empty coalescing helper
#' @keywords internal
`%||%` <- function(a, b) {
    if (is.null(a)) b else a
}

#' @title Checks process is running
#' @description Checks if we can find process by part of this name in running process list
#' @param identifier cron_analysis
#' @return vector
is_process_running <- function(identifier){
    ## Check if some other R CRON process is already running and KILL it
    if (is.null(identifier) || !is.character(identifier) || length(identifier) != 1L || is.na(identifier) || !nzchar(identifier)) {
        return(character(0))
    }
    process_pid <- as.character(Sys.getpid())
    ps_lines <- tryCatch(
        suppressWarnings(system2("ps", c("-eo", "pid=,args="), stdout = TRUE, stderr = FALSE)),
        error = function(e) character(0)
    )
    process_list <- character(0)
    for (ln in ps_lines) {
        tr <- trimws(ln)
        if (!nzchar(tr)) next
        parts <- strsplit(tr, "\\s+", perl = TRUE)[[1L]]
        if (length(parts) >= 2L && grepl(identifier, parts[length(parts)], fixed = TRUE)) {
            process_list <- c(process_list, parts[1L])
        }
    }
    if (length(process_list) > 0L) {
        process_list <- setdiff(process_list, process_pid)
    }

    return(process_list)
}

#' @title Kill process
#' @description Kills processes by PIDs
#' @param process_list numeric vector
#' @return
kill_process_pids <- function(process_list){
    if(length(process_list) > 0){
        for(cron_pid in process_list){
            print(paste0("==> Killing process SIGKILL: ", cron_pid))
            tools::pskill(as.numeric(cron_pid), signal = 9)
        }
    }
}

custom_json_serializer <- function() {
    serializer_json(
        auto_unbox = TRUE,
        null = "null",
        digits = NA,
        force = TRUE,
        POSIXt = "ISO8601"
    )
}

unbox_nested_scalars <- function(x) {
    if (is.atomic(x) && length(x) == 1) {
        attributes(x) <- NULL
        jsonlite::unbox(x)
    } else if (is.list(x)) {
        x <- lapply(x, unbox_nested_scalars)
    }
    x
}


#' @title  which_cmd
#' @description Get path to system bin file
#' @param bin_file exec name ex. tar
#' @return string
which_cmd <- function(bin_file){
    if (is.null(bin_file) || !is.character(bin_file) || length(bin_file) != 1L || is.na(bin_file) || !grepl("^[A-Za-z0-9._+-]+$", bin_file)) {
        return("")
    }
    found <- unname(Sys.which(bin_file))
    if (nzchar(found)) {
        return(found)
    }
    which_bin <- unname(Sys.which("which"))
    if (!nzchar(which_bin)) {
        return("")
    }
    tryCatch(
        suppressWarnings(system2(which_bin, c(shQuote(bin_file)), stdout = TRUE, stderr = FALSE)),
        error = function(e) ""
    )
}

#' @title  getExtension
#' @description Extract file extension from file path
#' @param file file path
#' @return string
getExtension <- function(file){ 
    ex <- strsplit(basename(file), split="\\.")[[1]]
    return(ex[-1])
}

#' @title calculateTimeDifference
#' @description Returns the time difference in different units
#' @param start_time Object returned from Sys.time()
#' @param unit secs or ms
#' @return numeric
calculateTimeDifference <- function(start_time, unit = "ms"){
    current_time <- Sys.time()
    time_passed <- as.numeric(ceiling(difftime(current_time, start_time,  units = c("secs"))))
    if(unit == "ms"){
        time_passed <- ceiling(time_passed * 1000)  
    }
    return (time_passed)
}

#' @title create_directory
#' @description create directory recursively if directory does not exists
#' @param path Full directory path
#' @return null
create_directory <- function(path, mode = "2770", fallback_mode = "0770"){
    if (is.null(path) || !is.character(path) || length(path) != 1L || is.na(path) || !nzchar(path)) {
        return(invisible(FALSE))
    }
    if (dir.exists(path)) {
        return(invisible(TRUE))
    }
    is_abs <- startsWith(path, "/")
    parts <- unlist(strsplit(path, "/", fixed = TRUE))
    parts <- parts[nzchar(parts)]
    if (length(parts) == 0L) {
        return(invisible(dir.exists(path)))
    }
    cur <- if (is_abs) "" else "."
    for (part in parts) {
        cur <- if (identical(cur, "")) paste0("/", part) else file.path(cur, part)
        if (!dir.exists(cur)) {
            dir.create(cur, showWarnings = FALSE, recursive = TRUE, mode = fallback_mode)
            if (dir.exists(cur)) {
                ok <- isTRUE(tryCatch(suppressWarnings(Sys.chmod(cur, mode = mode, use_umask = FALSE)), error = function(e) FALSE))
                if (!ok && !identical(mode, fallback_mode)) {
                    invisible(tryCatch(suppressWarnings(Sys.chmod(cur, mode = fallback_mode, use_umask = FALSE)), error = function(e) FALSE))
                }
            }
        }
    }
    invisible(dir.exists(path))
}

#' @title thisFileLocation
#' @description Returns the location of the current executing script file
#' Full file path is returned with the filename included
#' @return string
thisFileLocation <- function() {
    cmdArgs <- commandArgs(trailingOnly = FALSE)
    needle <- "--file="
    match <- grep(needle, cmdArgs)
    if (length(match) > 0) {
        return(normalizePath(sub(needle, "", cmdArgs[match])))
    } else {
        return(normalizePath(sys.frames()[[1]]$ofile))
    }
}

#' @title getLibraryLicense
#' @description Extracts the license from the R package
#' @param package Valid R installed package name
#' @return string
getLibraryLicense <- function(package){
    license1 <- packageDescription(package, fields="License")
    license2 <- ""
    ## Check if there is additional license in the LICENSE file
    if(grepl("file LICENSE", license1, fixed=TRUE) == TRUE){
      licenseFile <- system.file("LICENSE",package=package)
      if(file.exists(licenseFile)){
        license2 <- paste(readLines(licenseFile), collapse=" ")
      }
      license1 <- gsub(" + file LICENSE","",license1, fixed = TRUE)
      license1 <- gsub(" | file LICENSE","",license1, fixed = TRUE)
      license1 <- gsub(" file LICENSE","",license1, fixed = TRUE)
    }

    if(license2 != ""){
      if(nchar(license2) > 50){
        license2 <- substr(license2, start = 1, stop = 50)
        license2 <- paste(license2, "...", sep = "", collapse = NULL)
      }
      license <- paste(trimws(license1), trimws(license2), sep = " - ", collapse = NULL)
    }else{
      license <- license1
    }
    ## Merge Multiple spaces to single space
    license <- gsub("(?<=[\\s])\\s*|^\\s+|\\s+$", "", license, perl=TRUE)

    return(license)
}

#' @title getFreeMemory
#' @description
#' @param basePoint Get amount of memory in base-point - 1000 = megabytes
#' @param systemReserved How much to reserve additionally for the OS in KB
#' @return numeric
pandora_read_meminfo_kb <- function(field) {
    if (!file.exists("/proc/meminfo")) return(NA_real_)
    lines <- tryCatch(readLines("/proc/meminfo", warn = FALSE), error = function(e) character(0))
    hit <- grep(paste0("^", field, ":"), lines, value = TRUE)
    if (length(hit) < 1L) return(NA_real_)
    suppressWarnings(as.numeric(gsub("[^0-9]", "", hit[1L])))
}

.pandora_page_size_bytes <- local({
    ps <- tryCatch(
        suppressWarnings(as.numeric(system2("getconf", "PAGESIZE", stdout = TRUE, stderr = FALSE)[1L])),
        error = function(e) NA_real_
    )
    if (length(ps) == 1L && is.finite(ps) && ps >= 512) ps else 4096
})

pandora_read_self_rss_mb <- function() {
    if (!file.exists("/proc/self/statm")) {
        return(NA_real_)
    }
    ln <- tryCatch(readLines("/proc/self/statm", n = 1L, warn = FALSE), error = function(e) character(0))
    if (length(ln) < 1L || !nzchar(ln[1L])) {
        return(NA_real_)
    }
    parts <- strsplit(trimws(ln[1L]), "\\s+", perl = TRUE)[[1L]]
    if (length(parts) < 2L) {
        return(NA_real_)
    }
    resident_pages <- suppressWarnings(as.numeric(parts[2L]))
    if (!is.finite(resident_pages) || resident_pages < 0) {
        return(NA_real_)
    }
    (resident_pages * .pandora_page_size_bytes) / 1048576
}

pandora_effective_ram_gib <- function() {
    mem_kb <- pandora_read_meminfo_kb("MemTotal")
    candidates <- numeric(0)
    if (is.finite(mem_kb) && mem_kb > 0) {
        candidates <- c(candidates, mem_kb * 1024)
    }
    for (cg_file in c("/sys/fs/cgroup/memory.max", "/sys/fs/cgroup/memory/memory.limit_in_bytes")) {
        if (file.exists(cg_file)) {
            raw_cg <- tryCatch(trimws(readLines(cg_file, n = 1L, warn = FALSE)[1L]), error = function(e) "")
            if (nzchar(raw_cg) && !identical(raw_cg, "max")) {
                cg_b <- suppressWarnings(as.numeric(raw_cg))
                if (is.finite(cg_b) && cg_b > 0 && cg_b < 1e15) {
                    candidates <- c(candidates, cg_b)
                }
            }
        }
    }
    if (length(candidates) == 0L) {
        return(NA_real_)
    }
    min(candidates) / (1024^3)
}

pandora_max_psock_cores <- function() {
    ram_gib <- pandora_effective_ram_gib()
    ram_cap <- if (is.finite(ram_gib) && ram_gib <= 20) 2L else 4L
    env_max <- suppressWarnings(as.integer(Sys.getenv("PANDORA_MAX_CORES", unset = ""))[1L])
    if (!is.na(env_max) && env_max >= 1L) {
        as.integer(min(env_max, ram_cap))
    } else {
        as.integer(ram_cap)
    }
}

getUseableFreeMemory <- function(basePoint = 1000, systemReserved = 2000000){
    systemReserved <-  round((systemReserved  / basePoint), digits = 0)

    total_free_memory <- pandora_read_meminfo_kb("MemTotal")
    total_free_memory <- round((total_free_memory  / basePoint), digits = 0)

    memory_free <- (total_free_memory - systemReserved)
    return(memory_free)
}

#' @title get_working_mode
#' @description Returns current mode of operation. So we know what file-system adapter to use
#' @param global_configuration Configuration object from config.yml
#' @return string
get_working_mode <- function(global_configuration){
    working_mode <- "remote"

    IS_DOCKER <- Sys.getenv("IS_DOCKER", unset = "")
    s3_secret <- tryCatch(global_configuration$storage$s3$secret, error = function(e) NULL)
    if (nzchar(IS_DOCKER) || is.null(s3_secret) || length(s3_secret) < 1L || is.na(s3_secret[1L]) ||
        !nzchar(trimws(as.character(s3_secret[1L]))) || identical(as.character(s3_secret[1L]), "PLACEHOLDER")) {
        working_mode <- "local"
    }

    return(working_mode)
}

## Bounded UID-scoped in-memory LRU cache (strictly enabled only for plots/analysis workers)
.pandora_lru_env <- new.env(parent = emptyenv())
.pandora_lru_env$items <- new.env(hash = TRUE, parent = emptyenv())
.pandora_lru_env$total_bytes <- 0
.pandora_lru_env$seq <- 0
.pandora_lru_env$max_entries <- 16L

.pandora_lru_enabled <- function() {
    exists("SERVER_NAME", inherits = TRUE) &&
        isTRUE(base::get("SERVER_NAME", inherits = TRUE) %in% c("plots", "analysis"))
}

.pandora_lru_max_bytes <- function() {
    raw_mb <- suppressWarnings(as.numeric(trimws(Sys.getenv("PANDORA_R_LRU_MAX_MB", unset = "")))[1L])
    mb <- if (length(raw_mb) == 1L && is.finite(raw_mb)) max(32, min(4096, raw_mb)) else 512
    mb * 1024 * 1024
}

pandora_lru_uid <- function() {
    uid <- suppressWarnings(as.integer(getOption("pandora.current_uid", NA_integer_))[1L])
    if (length(uid) != 1L || is.na(uid) || uid <= 0L) {
        return(NULL)
    }
    uid
}

pandora_lru_get <- function(key) {
    if (!.pandora_lru_enabled() || is.null(pandora_lru_uid())) {
        return(NULL)
    }
    if (!is.character(key) || length(key) != 1L || is.na(key) || !nzchar(key)) {
        return(NULL)
    }
    if (!base::exists(key, envir = .pandora_lru_env$items, inherits = FALSE)) {
        return(NULL)
    }
    entry <- base::get(key, envir = .pandora_lru_env$items, inherits = FALSE)
    .pandora_lru_env$seq <- .pandora_lru_env$seq + 1
    entry$seq <- .pandora_lru_env$seq
    base::assign(key, entry, envir = .pandora_lru_env$items)
    entry$value
}

pandora_lru_set <- function(key, value) {
    if (!.pandora_lru_enabled() || is.null(pandora_lru_uid()) || is.null(value)) {
        return(invisible(FALSE))
    }
    if (!is.character(key) || length(key) != 1L || is.na(key) || !nzchar(key)) {
        return(invisible(FALSE))
    }
    max_bytes <- .pandora_lru_max_bytes()
    max_entries <- .pandora_lru_env$max_entries
    sz <- as.numeric(tryCatch(utils::object.size(value), error = function(e) Inf))
    if (length(sz) != 1L || !is.finite(sz) || sz <= 0 || sz > max_bytes * 0.5) {
        return(invisible(FALSE))
    }
    if (base::exists(key, envir = .pandora_lru_env$items, inherits = FALSE)) {
        prev <- base::get(key, envir = .pandora_lru_env$items, inherits = FALSE)
        .pandora_lru_env$total_bytes <- max(0, .pandora_lru_env$total_bytes - as.numeric(prev$bytes))
        rm(list = key, envir = .pandora_lru_env$items)
    }
    keys <- ls(envir = .pandora_lru_env$items, all.names = TRUE)
    while (length(keys) > 0L && (length(keys) >= max_entries || (.pandora_lru_env$total_bytes + sz) > max_bytes)) {
        seqs <- vapply(keys, function(k) {
            base::get(k, envir = .pandora_lru_env$items, inherits = FALSE)$seq
        }, numeric(1L))
        evict_key <- keys[which.min(seqs)[1L]]
        evict_entry <- base::get(evict_key, envir = .pandora_lru_env$items, inherits = FALSE)
        .pandora_lru_env$total_bytes <- max(0, .pandora_lru_env$total_bytes - as.numeric(evict_entry$bytes))
        rm(list = evict_key, envir = .pandora_lru_env$items)
        keys <- keys[keys != evict_key]
    }
    .pandora_lru_env$seq <- .pandora_lru_env$seq + 1
    base::assign(key, list(value = value, bytes = sz, seq = .pandora_lru_env$seq), envir = .pandora_lru_env$items)
    .pandora_lru_env$total_bytes <- .pandora_lru_env$total_bytes + sz
    invisible(TRUE)
}

#' @title loadRObject
#' @description Load R data file object that is saved using R "save" function
#' Create a new environment, load the .rda file into that environment, and retrieve object
#' @param file_path
#' @param verbose
#' @param use_cache
#' @return object
loadRObject <- function(file_path, verbose = FALSE, use_cache = TRUE)
{
    cache_key <- NULL
    fsize <- NA_real_
    uid <- if (isTRUE(use_cache) && .pandora_lru_enabled()) pandora_lru_uid() else NULL
    if (!is.null(uid) && is.character(file_path) && length(file_path) == 1L && !is.na(file_path) && nzchar(file_path) && file.exists(file_path)) {
        cpath <- tryCatch(normalizePath(file_path, winslash = "/", mustWork = TRUE), error = function(e) NULL)
        if (!is.null(cpath)) {
            fi <- file.info(cpath)
            fsize <- as.numeric(fi$size[1L])
            fmtime <- as.numeric(fi$mtime[1L])
            if (is.finite(fsize) && is.finite(fmtime)) {
                cache_key <- paste("robj", uid, cpath, sprintf("%.6f", fmtime), sprintf("%.0f", fsize), sep = "|")
                cached_obj <- pandora_lru_get(cache_key)
                if (!is.null(cached_obj)) {
                    return(cached_obj)
                }
            }
        }
    }

    # Create a new environment to load the object into
    env <- new.env(parent = emptyenv())
    
    # Attempt to load the object and capture the name of the first object loaded
    nm <- tryCatch({
        load(file_path, envir = env, verbose = verbose)
    }, error = function(e) {
        if (verbose) cat("Error loading the file:", e$message, "\n")
        return(NULL)  # Return NULL if there's an error
    })

    # Check if load was successful
    if (is.null(nm) || length(nm) == 0) {
        if (verbose) cat("No objects loaded.\n")
        return(NULL)  # Return NULL if no objects were loaded
    }

    # Return the first object loaded
    first_obj_name <- nm[1]
    if (verbose) cat("Loaded object:", first_obj_name, "\n")
    obj <- env[[first_obj_name]]
    if (!is.null(cache_key) && !is.null(obj) && is.finite(fsize) && fsize <= .pandora_lru_max_bytes() * 0.5) {
        pandora_lru_set(cache_key, obj)
    }
    return(obj)
}

#' @title detach_package
#' @description Detaches package from R session
#' @param pkg
#' @param character.only
#' @return 
detach_package <- function(pkg, character.only = FALSE)
{
    if(!character.only)
    {
        pkg <- deparse(substitute(pkg))
    }
    search_item <- paste("package", pkg, sep = ":")
    while(search_item %in% search())
    {
       suppressWarnings(detach(search_item, unload = TRUE, character.only = TRUE, force = TRUE))
    }
}

#' @title  shortRversion
#' @description Short R version string
#' @return string
shortRversion <- function() {
   rvs <- R.Version()
   return(paste0(rvs$major,".",rvs$minor))
}

#' @title  %!in%
#' @description negation of %in% function in R
#' @return boolean
'%!in%' <- function(x,y)!('%in%'(x,y))

#' @title checkCachedList
#' @description Check if R object file is already cached and loads it using
#' @param cachePath path to the cached data
#' @return boolean
checkCachedList <- function(cachePath){
    data <- NULL
    if(file.exists(cachePath)){
        data <- loadRObject(cachePath)
    }
    return(data)
}

#' @title pandora_check_storage_budget
#' @description Evaluates free MiB across TEMP_DIR and local DATA_PATH via POSIX `df -Pm`
#' without external R dependencies, comparing against PANDORA_DISK_MIN_FREE_CRITICAL_MB
#' and PANDORA_DISK_MIN_FREE_WARN_MB (or pandoraConfig$storage$limits).
#' @param min_free_mb Optional numeric override for critical free MiB floor
#' @return list(ok, status, free_mb, critical_mb, warn_mb)
pandora_check_storage_budget <- function(min_free_mb = NULL) {
    resolve_mb_setting <- function(env_name, cfg_key, default_val, min_v, max_v) {
        raw_env <- trimws(Sys.getenv(env_name, unset = ""))
        val <- NA_real_
        if (nzchar(raw_env) && grepl("^[0-9]+(\\.[0-9]+)?$", raw_env)) {
            val <- suppressWarnings(as.numeric(raw_env))
        } else if (base::exists("pandoraConfig", inherits = TRUE)) {
            cfg_v <- tryCatch(base::get("pandoraConfig", inherits = TRUE)$storage$limits[[cfg_key]], error = function(e) NULL)
            if (!is.null(cfg_v) && length(cfg_v) >= 1L) {
                val <- suppressWarnings(as.numeric(cfg_v[1L]))
            }
        }
        if (length(val) != 1L || is.na(val) || !is.finite(val)) {
            val <- as.numeric(default_val)
        }
        max(as.numeric(min_v), min(as.numeric(max_v), val))
    }

    critical_mb <- resolve_mb_setting("PANDORA_DISK_MIN_FREE_CRITICAL_MB", "disk_min_free_critical_mb", 2048, 64, 1048576)
    if (!is.null(min_free_mb) && length(min_free_mb) >= 1L) {
        ov <- suppressWarnings(as.numeric(min_free_mb[1L]))
        if (is.finite(ov) && ov > 0) {
            critical_mb <- ov
        }
    }
    warn_mb <- resolve_mb_setting("PANDORA_DISK_MIN_FREE_WARN_MB", "disk_min_free_warn_mb", 5120, critical_mb, 2097152)
    warn_mb <- max(critical_mb, warn_mb)

    resolve_existing_dir <- function(p) {
        if (is.null(p) || !is.character(p) || length(p) < 1L || is.na(p[1L])) return(NULL)
        cur <- sub("/+$", "", trimws(p[1L]))
        if (!nzchar(cur) || identical(cur, "PLACEHOLDER")) return(NULL)
        for (step in seq_len(8L)) {
            if (dir.exists(cur)) return(cur)
            parent <- dirname(cur)
            if (identical(parent, cur) || !nzchar(parent)) break
            cur <- parent
        }
        NULL
    }

    cand_paths <- character(0)
    if (base::exists("TEMP_DIR", inherits = TRUE)) {
        td <- tryCatch(base::get("TEMP_DIR", inherits = TRUE), error = function(e) NULL)
        if (is.character(td) && length(td) >= 1L && nzchar(trimws(td[1L]))) {
            cand_paths <- c(cand_paths, trimws(td[1L]))
        }
    }
    if (base::exists("DATA_PATH", inherits = TRUE)) {
        dp <- tryCatch(base::get("DATA_PATH", inherits = TRUE), error = function(e) NULL)
        if (is.character(dp) && length(dp) >= 1L && nzchar(trimws(dp[1L]))) {
            cand_paths <- c(cand_paths, trimws(dp[1L]))
        }
    }
    if (base::exists("pandoraConfig", inherits = TRUE)) {
        cfg_dp <- tryCatch(base::get("pandoraConfig", inherits = TRUE)$storage$local$data_path, error = function(e) NULL)
        if (is.character(cfg_dp) && length(cfg_dp) >= 1L && nzchar(trimws(cfg_dp[1L])) && !identical(trimws(cfg_dp[1L]), "PLACEHOLDER")) {
            cand_paths <- c(cand_paths, trimws(cfg_dp[1L]))
        }
    }
    if (length(cand_paths) == 0L) {
        cand_paths <- tempdir()
    }

    probe_dirs <- unique(unlist(lapply(cand_paths, resolve_existing_dir), use.names = FALSE))
    probe_dirs <- probe_dirs[!is.na(probe_dirs) & nzchar(probe_dirs)]

    free_vals <- numeric(0)
    for (pdir in probe_dirs) {
        df_lines <- tryCatch(
            suppressWarnings(system2("df", c("-Pm", pdir), stdout = TRUE, stderr = FALSE)),
            error = function(e) character(0)
        )
        if (length(df_lines) >= 2L) {
            data_ln <- trimws(df_lines[2L])
            if (nzchar(data_ln)) {
                parts <- strsplit(data_ln, "\\s+", perl = TRUE)[[1L]]
                if (length(parts) >= 4L) {
                    avail_mb <- suppressWarnings(as.numeric(parts[4L]))
                    if (is.finite(avail_mb) && avail_mb >= 0) {
                        free_vals <- c(free_vals, avail_mb)
                    }
                }
            }
        }
    }

    if (length(free_vals) == 0L) {
        return(list(
            ok = TRUE,
            status = "ok",
            free_mb = NA_real_,
            critical_mb = critical_mb,
            warn_mb = warn_mb
        ))
    }

    free_mb <- min(free_vals)
    status <- if (free_mb < critical_mb) {
        "critical"
    } else if (free_mb < warn_mb) {
        "warning"
    } else {
        "ok"
    }

    list(
        ok = (free_mb >= critical_mb),
        status = status,
        free_mb = free_mb,
        critical_mb = critical_mb,
        warn_mb = warn_mb
    )
}

.pandora_storage_budget_env <- new.env(parent = emptyenv())
.pandora_storage_budget_env$last_checked <- NA_real_
.pandora_storage_budget_env$last_result <- NULL

.pandora_storage_budget_cached <- function(ttl_sec = 15) {
    now_ts <- as.numeric(proc.time()[["elapsed"]])
    last_ts <- .pandora_storage_budget_env$last_checked
    last_res <- .pandora_storage_budget_env$last_result
    if (!is.null(last_res) && is.finite(now_ts) && is.finite(last_ts) && (now_ts - last_ts) >= 0 && (now_ts - last_ts) < ttl_sec) {
        return(last_res)
    }
    res <- pandora_check_storage_budget()
    .pandora_storage_budget_env$last_checked <- now_ts
    .pandora_storage_budget_env$last_result <- res
    res
}

#' @title pandora_load_file_header
#' @description Fast, backward-compatible dataset column header loader resolving:
#' (1) sibling .catalog.rds sidecar (<10 ms on 50k columns),
#' (2) sibling .catalog.tsv.gz sidecar via data.table::fread,
#' (3) details$header$formatted via data.table::rbindlist (never plyr::ldply),
#' (4) fallback synthesis from details$header$preview + non_numeric or header$original.
#' @param selectedFileDetails 1-row data.frame/list from db.apps.getFileDetails(), parsed details list, or raw details JSON string
#' @param file_path Optional relative storage file_path fallback when caller passes raw details JSON
#' @return data.frame with columns original (character), remapped (character), position (integer), unique_count (integer)
pandora_load_file_header <- function(selectedFileDetails, file_path = NULL) {
    empty_hdr <- function() {
        data.frame(
            original = character(0),
            remapped = character(0),
            position = integer(0),
            unique_count = integer(0),
            stringsAsFactors = FALSE
        )
    }

    if (is.null(selectedFileDetails) || length(selectedFileDetails) == 0L) {
        return(empty_hdr())
    }

    flatten_chr_col <- function(col_val, n_rows) {
        if (is.null(col_val)) return(rep("", n_rows))
        if (is.character(col_val)) {
            if (anyNA(col_val)) col_val[is.na(col_val)] <- ""
            return(col_val)
        }
        if (is.data.frame(col_val)) {
            if (ncol(col_val) == 0L) return(rep("", n_rows))
            out <- vapply(seq_len(nrow(col_val)), function(i) {
                v <- unlist(col_val[i, , drop = FALSE], recursive = TRUE, use.names = FALSE)
                if (length(v) > 0L) v <- v[!is.na(v)]
                if (length(v) == 0L) "" else as.character(v[[1L]])
            }, character(1L))
        } else if (is.list(col_val)) {
            out <- vapply(col_val, function(v) {
                if (is.null(v) || length(v) == 0L) return("")
                if (is.list(v)) {
                    v <- unlist(v, use.names = FALSE)
                    if (length(v) == 0L) return("")
                }
                val <- as.character(v[[1L]])
                if (is.na(val)) "" else val
            }, character(1L))
        } else {
            out <- as.character(col_val)
            out[is.na(out)] <- ""
        }
        out
    }

    flatten_int_col <- function(col_val, n_rows) {
        if (is.null(col_val)) return(rep(NA_integer_, n_rows))
        if (is.integer(col_val)) return(col_val)
        if (is.data.frame(col_val)) {
            if (ncol(col_val) == 0L) return(rep(NA_integer_, n_rows))
            out <- vapply(seq_len(nrow(col_val)), function(i) {
                v <- unlist(col_val[i, , drop = FALSE], recursive = TRUE, use.names = FALSE)
                if (length(v) > 0L) v <- v[!is.na(v)]
                if (length(v) == 0L) NA_integer_ else suppressWarnings(as.integer(as.numeric(v[[1L]])))
            }, integer(1L))
        } else if (is.list(col_val)) {
            out <- vapply(col_val, function(v) {
                if (is.null(v) || length(v) == 0L) return(NA_integer_)
                if (is.list(v)) {
                    v <- unlist(v, use.names = FALSE)
                    if (length(v) == 0L) return(NA_integer_)
                }
                suppressWarnings(as.integer(as.numeric(v[[1L]])))
            }, integer(1L))
        } else {
            out <- suppressWarnings(as.integer(as.numeric(col_val)))
        }
        out
    }

    normalize_hdr_df <- function(raw_df) {
        if (is.null(raw_df)) return(list(df = empty_hdr(), order = integer(0)))
        df <- as.data.frame(raw_df, stringsAsFactors = FALSE)
        if (".id" %in% names(df)) {
            df$.id <- NULL
        }
        n_rows <- nrow(df)
        if (n_rows == 0L) return(list(df = empty_hdr(), order = integer(0)))

        df$original <- flatten_chr_col(df$original, n_rows)
        df$remapped <- flatten_chr_col(df$remapped, n_rows)
        df$position <- flatten_int_col(df$position, n_rows)
        if (all(is.na(df$position))) {
            df$position <- seq_len(n_rows) - 1L
        }
        df$unique_count <- flatten_int_col(df$unique_count, n_rows)

        if ("na_count" %in% names(df)) {
            df$na_count <- flatten_int_col(df$na_count, n_rows)
        }
        for (lcol in c("is_numeric", "is_constant", "valid_10p")) {
            if (lcol %in% names(df)) {
                lv <- df[[lcol]]
                if (is.numeric(lv) || is.integer(lv)) {
                    df[[lcol]] <- !is.na(lv) & (lv != 0)
                } else if (is.character(lv)) {
                    df[[lcol]] <- tolower(trimws(lv)) %in% c("true", "1", "t", "yes")
                } else {
                    df[[lcol]] <- as.logical(lv)
                }
            }
        }

        core_cols <- c("original", "remapped", "position", "unique_count")
        extra_cols <- setdiff(names(df), core_cols)
        df <- df[, c(core_cols, extra_cols), drop = FALSE]

        ord <- NULL
        if (n_rows > 1L && any(!is.na(df$position)) && is.unsorted(df$position, na.rm = TRUE)) {
            ord <- order(df$position, seq_len(n_rows), na.last = TRUE)
            df <- df[ord, , drop = FALSE]
        }
        rownames(df) <- NULL
        list(df = df, order = ord)
    }

    list_to_hdr_df <- function(items) {
        if (is.null(items) || length(items) == 0L) return(NULL)
        if (is.data.frame(items)) return(as.data.frame(items, stringsAsFactors = FALSE))
        if (!is.list(items)) return(NULL)
        dt_res <- tryCatch(
            data.table::rbindlist(items, fill = TRUE),
            error = function(e) NULL
        )
        if (!is.null(dt_res) && nrow(dt_res) > 0L) {
            return(as.data.frame(dt_res, stringsAsFactors = FALSE))
        }
        cleaned <- lapply(items, function(el) {
            if (is.null(el) || length(el) == 0L) return(NULL)
            if (is.atomic(el) && !is.null(names(el))) el <- as.list(el)
            if (!is.list(el) || length(el) == 0L) return(NULL)
            lapply(el, function(v) {
                if (is.null(v) || length(v) == 0L) return(NA)
                if (is.list(v)) {
                    v <- unlist(v, use.names = FALSE)
                    if (length(v) == 0L) return(NA)
                }
                v[[1L]]
            })
        })
        cleaned <- Filter(Negate(is.null), cleaned)
        if (length(cleaned) == 0L) return(NULL)
        dt_fb <- tryCatch(data.table::rbindlist(cleaned, fill = TRUE), error = function(e) NULL)
        if (!is.null(dt_fb) && nrow(dt_fb) > 0L) as.data.frame(dt_fb, stringsAsFactors = FALSE) else NULL
    }

    # Unpack row fields and raw details string/object
    raw_details_str <- NULL
    details_obj <- NULL
    row_file_path <- if (!is.null(file_path) && length(file_path) >= 1L && !is.na(file_path[1L]) && nzchar(trimws(as.character(file_path[1L])))) {
        trimws(as.character(file_path[1L]))
    } else {
        ""
    }
    row_catalog_path <- ""
    row_rows_total <- NULL

    if (is.data.frame(selectedFileDetails)) {
        if (nrow(selectedFileDetails) == 0L) return(empty_hdr())
        r1 <- selectedFileDetails[1L, , drop = FALSE]
        if (!nzchar(row_file_path) && "file_path" %in% names(r1) && !is.na(r1$file_path[1L])) {
            row_file_path <- trimws(as.character(r1$file_path[1L]))
        }
        if ("catalog_path" %in% names(r1) && !is.na(r1$catalog_path[1L])) {
            row_catalog_path <- trimws(as.character(r1$catalog_path[1L]))
        }
        if ("rows_total" %in% names(r1) && !is.na(r1$rows_total[1L])) {
            rt <- suppressWarnings(as.integer(r1$rows_total[1L]))
            if (!is.na(rt) && rt >= 0L) row_rows_total <- rt
        }
        if ("details" %in% names(r1) && !is.na(r1$details[1L])) {
            raw_details_str <- as.character(r1$details[1L])
        }
    } else if (is.character(selectedFileDetails)) {
        if (!is.na(selectedFileDetails[1L])) {
            raw_details_str <- as.character(selectedFileDetails[1L])
        }
    } else if (is.list(selectedFileDetails)) {
        if (!nzchar(row_file_path) && !is.null(selectedFileDetails$file_path) && length(selectedFileDetails$file_path) >= 1L && !is.na(selectedFileDetails$file_path[1L])) {
            row_file_path <- trimws(as.character(selectedFileDetails$file_path[1L]))
        }
        if (!is.null(selectedFileDetails$catalog_path) && length(selectedFileDetails$catalog_path) >= 1L && !is.na(selectedFileDetails$catalog_path[1L])) {
            row_catalog_path <- trimws(as.character(selectedFileDetails$catalog_path[1L]))
        }
        if (!is.null(selectedFileDetails$rows_total) && length(selectedFileDetails$rows_total) >= 1L && !is.na(selectedFileDetails$rows_total[1L])) {
            rt <- suppressWarnings(as.integer(selectedFileDetails$rows_total[1L]))
            if (!is.na(rt) && rt >= 0L) row_rows_total <- rt
        }
        if ("details" %in% names(selectedFileDetails)) {
            d_el <- selectedFileDetails$details
            if (is.character(d_el) && length(d_el) >= 1L && !is.na(d_el[1L])) {
                raw_details_str <- as.character(d_el[1L])
            } else if (is.list(d_el)) {
                details_obj <- d_el
            }
        } else if (!is.null(selectedFileDetails$header) || !is.null(selectedFileDetails$catalog_rds_path) || !is.null(selectedFileDetails$catalog_path)) {
            details_obj <- selectedFileDetails
        }
    }

    # Resolve local storage root for sidecar catalog reads
    is_local_mode <- !base::exists("WORKING_MODE", inherits = TRUE) ||
        identical(base::get("WORKING_MODE", inherits = TRUE), "local")
    data_root <- ""
    if (base::exists("DATA_PATH", inherits = TRUE)) {
        dp <- tryCatch(base::get("DATA_PATH", inherits = TRUE), error = function(e) "")
        if (is.character(dp) && length(dp) >= 1L && !is.na(dp[1L]) && nzchar(trimws(dp[1L])) && !identical(trimws(dp[1L]), "PLACEHOLDER")) {
            data_root <- sub("/+$", "", trimws(dp[1L]))
        }
    }
    if (!nzchar(data_root) && base::exists("pandoraConfig", inherits = TRUE)) {
        dp <- tryCatch(base::get("pandoraConfig", inherits = TRUE)$storage$local$data_path, error = function(e) "")
        if (is.character(dp) && length(dp) >= 1L && !is.na(dp[1L]) && nzchar(trimws(dp[1L])) && !identical(trimws(dp[1L]), "PLACEHOLDER")) {
            data_root <- sub("/+$", "", trimws(dp[1L]))
        }
    }
    if (!nzchar(data_root) && base::exists("config", inherits = TRUE)) {
        dp <- tryCatch(base::get("config", inherits = TRUE)$storage$local$data_path, error = function(e) "")
        if (is.character(dp) && length(dp) >= 1L && !is.na(dp[1L]) && nzchar(trimws(dp[1L])) && !identical(trimws(dp[1L]), "PLACEHOLDER")) {
            data_root <- sub("/+$", "", trimws(dp[1L]))
        }
    }

    resolve_sidecar_path <- function(cand_path) {
        if (!is_local_mode || is.null(cand_path) || !is.character(cand_path) || length(cand_path) < 1L || is.na(cand_path[1L])) {
            return(NULL)
        }
        p <- trimws(cand_path[1L])
        if (!nzchar(p) || grepl("[[:cntrl:]]", p, perl = TRUE) || grepl("\\", p, fixed = TRUE)) {
            return(NULL)
        }
        segs <- strsplit(p, "/", fixed = TRUE)[[1L]]
        if (any(segs == "..")) {
            return(NULL)
        }
        if (startsWith(p, "/")) {
            if (!file.exists(p) || dir.exists(p) || file.access(p, 4) != 0) return(NULL)
            p_real <- tryCatch(normalizePath(p, winslash = "/", mustWork = TRUE), error = function(e) "")
            if (!nzchar(p_real)) return(NULL)
            if (nzchar(data_root) && dir.exists(data_root)) {
                root_real <- sub("/+$", "", normalizePath(data_root, winslash = "/", mustWork = TRUE))
                if (!startsWith(p_real, paste0(root_real, "/"))) {
                    return(NULL)
                }
            }
            return(p_real)
        }
        if (!nzchar(data_root) || !dir.exists(data_root)) {
            return(NULL)
        }
        if (base::exists("pandora_local_resolve_safe_path", mode = "function")) {
            resolved <- tryCatch(pandora_local_resolve_safe_path(p, must_exist = TRUE), error = function(e) NULL)
            if (!is.null(resolved) && file.exists(resolved) && !dir.exists(resolved) && file.access(resolved, 4) == 0) {
                return(resolved)
            }
            return(NULL)
        }
        root_real <- sub("/+$", "", normalizePath(data_root, winslash = "/", mustWork = TRUE))
        cand_full <- file.path(root_real, p)
        if (!file.exists(cand_full) || dir.exists(cand_full) || file.access(cand_full, 4) != 0) return(NULL)
        cand_real <- tryCatch(normalizePath(cand_full, winslash = "/", mustWork = TRUE), error = function(e) "")
        if (nzchar(cand_real) && startsWith(cand_real, paste0(root_real, "/"))) cand_real else NULL
    }

    try_load_catalog_rds <- function(rds_candidates) {
        rds_candidates <- unique(rds_candidates[!is.na(rds_candidates) & nzchar(rds_candidates)])
        for (cand in rds_candidates) {
            rpath <- resolve_sidecar_path(cand)
            if (is.null(rpath)) next
            obj <- tryCatch(readRDS(rpath), error = function(e) NULL)
            if (is.list(obj) && !is.null(obj$catalog) && (is.data.frame(obj$catalog) || data.table::is.data.table(obj$catalog))) {
                norm <- normalize_hdr_df(obj$catalog)
                df <- norm$df
                if (nrow(df) > 0L) {
                    tl <- obj$top_levels
                    if (is.list(tl) && length(tl) == nrow(df) && !is.null(norm$order)) {
                        tl <- tl[norm$order]
                    }
                    attr(df, "top_levels") <- tl
                    attr(df, "rows_total") <- if (!is.null(obj$rows_total)) suppressWarnings(as.integer(obj$rows_total)[1L]) else row_rows_total
                    attr(df, "columns_total") <- if (!is.null(obj$columns_total)) suppressWarnings(as.integer(obj$columns_total)[1L]) else as.integer(nrow(df))
                    attr(df, "sparsity") <- if (!is.null(obj$sparsity)) suppressWarnings(as.numeric(obj$sparsity)[1L]) else NULL
                    attr(df, "catalog_source") <- "rds"
                    return(df)
                }
            }
        }
        NULL
    }

    # Fast-path 1a: check derived sibling .catalog.rds BEFORE parsing potentially huge legacy JSON
    early_rds_cands <- character(0)
    if (nzchar(row_catalog_path) && grepl("\\.catalog\\.tsv\\.gz$", row_catalog_path, ignore.case = TRUE)) {
        early_rds_cands <- c(early_rds_cands, sub("\\.catalog\\.tsv\\.gz$", ".catalog.rds", row_catalog_path, ignore.case = TRUE))
    } else if (nzchar(row_catalog_path) && grepl("\\.rds$", row_catalog_path, ignore.case = TRUE)) {
        early_rds_cands <- c(early_rds_cands, row_catalog_path)
    }
    if (nzchar(row_file_path)) {
        base_no_tgz <- sub("\\.tar\\.gz$", "", row_file_path, ignore.case = TRUE)
        early_rds_cands <- c(early_rds_cands, paste0(base_no_tgz, ".catalog.rds"))
    }
    if (length(early_rds_cands) > 0L) {
        rds_df <- try_load_catalog_rds(early_rds_cands)
        if (!is.null(rds_df)) return(rds_df)
    }

    # Parse details JSON lazily if not already parsed
    if (is.null(details_obj) && !is.null(raw_details_str) && nzchar(trimws(raw_details_str))) {
        details_obj <- tryCatch(jsonlite::fromJSON(raw_details_str, simplifyVector = TRUE), error = function(e) NULL)
    }

    # Fast-path 1b: explicit details$catalog_rds_path (or derived from details$catalog_path)
    late_rds_cands <- character(0)
    if (is.list(details_obj)) {
        if (!is.null(details_obj$catalog_rds_path) && is.character(details_obj$catalog_rds_path) && length(details_obj$catalog_rds_path) >= 1L) {
            late_rds_cands <- c(late_rds_cands, trimws(details_obj$catalog_rds_path[1L]))
        }
        if (!is.null(details_obj$catalog_path) && is.character(details_obj$catalog_path) && length(details_obj$catalog_path) >= 1L) {
            dcp <- trimws(details_obj$catalog_path[1L])
            if (grepl("\\.catalog\\.tsv\\.gz$", dcp, ignore.case = TRUE)) {
                late_rds_cands <- c(late_rds_cands, sub("\\.catalog\\.tsv\\.gz$", ".catalog.rds", dcp, ignore.case = TRUE))
            }
        }
    }
    late_rds_cands <- setdiff(unique(late_rds_cands), early_rds_cands)
    if (length(late_rds_cands) > 0L) {
        rds_df <- try_load_catalog_rds(late_rds_cands)
        if (!is.null(rds_df)) return(rds_df)
    }

    # Fast-path 2: .catalog.tsv.gz via data.table::fread
    tsv_cands <- character(0)
    if (nzchar(row_catalog_path) && grepl("\\.tsv(\\.gz)?$", row_catalog_path, ignore.case = TRUE)) {
        tsv_cands <- c(tsv_cands, row_catalog_path)
    }
    if (is.list(details_obj) && !is.null(details_obj$catalog_path) && is.character(details_obj$catalog_path) && length(details_obj$catalog_path) >= 1L) {
        tsv_cands <- c(tsv_cands, trimws(details_obj$catalog_path[1L]))
    }
    if (nzchar(row_file_path)) {
        base_no_tgz <- sub("\\.tar\\.gz$", "", row_file_path, ignore.case = TRUE)
        tsv_cands <- c(tsv_cands, paste0(base_no_tgz, ".catalog.tsv.gz"))
    }
    tsv_cands <- unique(tsv_cands[!is.na(tsv_cands) & nzchar(tsv_cands)])
    for (cand in tsv_cands) {
        tpath <- resolve_sidecar_path(cand)
        if (is.null(tpath)) next
        tsv_df <- tryCatch(
            data.table::fread(
                file = tpath,
                sep = "\t",
                header = TRUE,
                quote = "",
                data.table = FALSE,
                showProgress = FALSE
            ),
            error = function(e) NULL
        )
        if (is.data.frame(tsv_df) && nrow(tsv_df) > 0L) {
            norm <- normalize_hdr_df(tsv_df)
            df <- norm$df
            if (nrow(df) > 0L) {
                eff_rows <- row_rows_total
                if (is.null(eff_rows) && is.list(details_obj) && !is.null(details_obj$rows_total)) {
                    rt <- suppressWarnings(as.integer(details_obj$rows_total)[1L])
                    if (!is.na(rt) && rt >= 0L) eff_rows <- rt
                }
                attr(df, "rows_total") <- eff_rows
                attr(df, "columns_total") <- as.integer(nrow(df))
                if (is.list(details_obj) && !is.null(details_obj$sparsity)) {
                    attr(df, "sparsity") <- suppressWarnings(as.numeric(details_obj$sparsity)[1L])
                }
                attr(df, "catalog_source") <- "tsv.gz"
                return(df)
            }
        }
    }

    if (!is.list(details_obj) || !is.list(details_obj$header)) {
        return(empty_hdr())
    }

    # Path 3: legacy/inline details$header$formatted via data.table::rbindlist
    fmt_df <- list_to_hdr_df(details_obj$header$formatted)
    if (is.data.frame(fmt_df) && nrow(fmt_df) > 0L) {
        return(normalize_hdr_df(fmt_df)$df)
    }

    # Path 4: fallback synthesis from preview + non_numeric (deduped by remapped) or header$original
    prev_df <- list_to_hdr_df(details_obj$header$preview)
    nonnum_df <- list_to_hdr_df(details_obj$header$non_numeric)
    parts_list <- Filter(function(x) is.data.frame(x) && nrow(x) > 0L, list(prev_df, nonnum_df))
    if (length(parts_list) > 0L) {
        comb_df <- as.data.frame(data.table::rbindlist(parts_list, fill = TRUE), stringsAsFactors = FALSE)
        norm <- normalize_hdr_df(comb_df)
        df <- norm$df
        if (nrow(df) > 0L) {
            keep_key <- ifelse(nzchar(df$remapped), df$remapped, paste0("__pos_", df$position))
            df <- df[!duplicated(keep_key), , drop = FALSE]
            rownames(df) <- NULL
            return(df)
        }
    }

    orig_str <- details_obj$header$original
    if (is.character(orig_str) && length(orig_str) >= 1L && !is.na(orig_str[1L]) && nzchar(trimws(orig_str[1L]))) {
        orig_cols <- trimws(strsplit(orig_str[1L], ",", fixed = TRUE)[[1L]])
        n_c <- length(orig_cols)
        if (n_c > 0L) {
            return(data.frame(
                original = orig_cols,
                remapped = paste0("column", seq_len(n_c) - 1L),
                position = as.integer(seq_len(n_c) - 1L),
                unique_count = rep(NA_integer_, n_c),
                stringsAsFactors = FALSE
            ))
        }
    }

    empty_hdr()
}

#' @title atomicSaveRDS
#' @description Atomically saves an R object with saveRDS via a PID-unique temp file and rename
#' @param obj R object to serialize
#' @param target_path destination file path
#' @param compress logical or compression type passed to saveRDS (default FALSE for fast local cache writes)
#' @param check_budget logical; if TRUE skips non-essential cache write when free disk is below critical_mb
#' @return invisible(TRUE/FALSE)
atomicSaveRDS <- function(obj, target_path, compress = FALSE, check_budget = TRUE) {
    if (isTRUE(check_budget)) {
        sb <- .pandora_storage_budget_cached(15)
        if (isFALSE(sb$ok)) {
            warning(sprintf(
                "atomicSaveRDS: skipping non-essential cache write to %s due to critical disk space (%.0f MiB free < %.0f MiB).",
                as.character(target_path)[1L],
                as.numeric(sb$free_mb),
                as.numeric(sb$critical_mb)
            ))
            return(invisible(FALSE))
        }
    }
    target_dir <- dirname(target_path)
    if (!dir.exists(target_dir)) {
        create_directory(target_dir)
    }
    tmp <- paste0(target_path, ".tmp.", Sys.getpid(), ".", sample.int(1e6, 1))
    ok <- FALSE
    on.exit({
        if (!ok && file.exists(tmp)) {
            invisible(unlink(tmp))
        }
    }, add = TRUE)

    saveRDS(obj, file = tmp, compress = compress)
    invisible(try(suppressWarnings(Sys.chmod(tmp, mode = "0660", use_umask = FALSE)), silent = TRUE))
    if (!isTRUE(file.rename(tmp, target_path))) {
        stop(paste0("atomicSaveRDS: failed to rename temp file to ", target_path))
    }
    ok <- TRUE
    invisible(try(suppressWarnings(Sys.chmod(target_path, mode = "0660", use_umask = FALSE)), silent = TRUE))
    invisible(TRUE)
}

#' @title atomicWriteCSV
#' @description Atomically writes a data.frame to CSV via a PID-unique temp file and rename
#' @param df data.frame or matrix to write
#' @param target_path destination CSV path
#' @param row.names logical; whether to write row names (default FALSE)
#' @param ... additional arguments passed to data.table::fwrite or utils::write.csv
#' @return invisible(TRUE)
atomicWriteCSV <- function(df, target_path, row.names = FALSE, ...) {
    target_dir <- dirname(target_path)
    if (!dir.exists(target_dir)) {
        create_directory(target_dir)
    }
    if (exists("pandora_neutralize_csv_df", mode = "function") && (is.data.frame(df) || is.matrix(df))) {
        df <- pandora_neutralize_csv_df(df)
    }
    tmp <- paste0(target_path, ".tmp.", Sys.getpid(), ".", sample.int(1e6, 1))
    ok <- FALSE
    on.exit({
        if (!ok && file.exists(tmp)) {
            invisible(unlink(tmp))
        }
    }, add = TRUE)

    dots <- list(...)
    dot_names <- names(dots)
    use_fwrite <- requireNamespace("data.table", quietly = TRUE) &&
        is.data.frame(df) &&
        (length(dots) == 0L || (!is.null(dot_names) && all(nzchar(dot_names)) && all(dot_names %in% names(formals(data.table::fwrite)))))
    if (use_fwrite) {
        data.table::fwrite(df, file = tmp, row.names = row.names, ...)
    } else {
        utils::write.csv(df, file = tmp, row.names = row.names, ...)
    }
    invisible(try(suppressWarnings(Sys.chmod(tmp, mode = "0660", use_umask = FALSE)), silent = TRUE))
    if (!isTRUE(file.rename(tmp, target_path))) {
        stop(paste0("atomicWriteCSV: failed to rename temp file to ", target_path))
    }
    ok <- TRUE
    invisible(try(suppressWarnings(Sys.chmod(target_path, mode = "0660", use_umask = FALSE)), silent = TRUE))
    invisible(TRUE)
}

#' @title saveCachedList
#' @description Saves object atomically using R "save" (or CSV writer) via a PID-unique temp file and rename
#' @param cachePath path to the cached data
#' @param data object to save
#' @param type "Rdata" (default) or "csv"
#' @param check_budget logical; if TRUE skips non-essential .Rdata cache write when free disk is below critical_mb
#' @return invisible(TRUE/FALSE)
saveCachedList <- function(cachePath, data, type = "Rdata", check_budget = TRUE){
    if (!identical(type, "csv") && isTRUE(check_budget)) {
        sb <- .pandora_storage_budget_cached(15)
        if (isFALSE(sb$ok)) {
            warning(sprintf(
                "saveCachedList: skipping non-essential cache write to %s due to critical disk space (%.0f MiB free < %.0f MiB).",
                as.character(cachePath)[1L],
                as.numeric(sb$free_mb),
                as.numeric(sb$critical_mb)
            ))
            return(invisible(FALSE))
        }
    }
    target_dir <- dirname(cachePath)
    if (!dir.exists(target_dir)) {
        create_directory(target_dir)
    }

    if (identical(type, "csv")) {
        atomicWriteCSV(data, cachePath, row.names = FALSE)
    } else {
        tmp <- paste0(cachePath, ".tmp.", Sys.getpid(), ".", sample.int(1e6, 1))
        ok <- FALSE
        on.exit({
            if (!ok && file.exists(tmp)) {
                invisible(unlink(tmp))
            }
        }, add = TRUE)
        save(data, file = tmp, compress = FALSE)
        invisible(try(suppressWarnings(Sys.chmod(tmp, mode = "0660", use_umask = FALSE)), silent = TRUE))
        if (!isTRUE(file.rename(tmp, cachePath))) {
            stop(paste0("saveCachedList: failed to rename temp file to ", cachePath))
        }
        ok <- TRUE
        invisible(try(suppressWarnings(Sys.chmod(cachePath, mode = "0660", use_umask = FALSE)), silent = TRUE))
    }
    invisible(TRUE)
}


#' @title Check if All Elements in Character Vector are Numeric
#' @description Tests, without issuing warnings, whether all elements of a character vector are legal numeric values
#' @param x
#' @param extras
#' @return boolean
all.is.numeric <- function(x, extras=c('.','NA'))
{
    x <- sub('[[:space:]]+$', '', x)
    x <- sub('^[[:space:]]+', '', x)
    xs <- x[x %!in% c('',extras)]
    if(! length(xs)) {
        return(FALSE)
    }
    return(suppressWarnings(!any(is.na(as.numeric(xs)))))
}

#' @title Round dataframe
#' @description Round only numeric columns of a data.frame or numeric matrix
#' @param df data.frame or matrix
#' @param digits integer
#' @return data.frame or matrix (or NULL if input is NULL)
round_df <- function(df, digits) {
  if (is.null(df)) {
    return(NULL)
  }
  if (is.matrix(df)) {
    if (is.numeric(df)) {
      return(round(df, digits = digits))
    }
    df <- as.data.frame(df, stringsAsFactors = FALSE)
  }
  if (!is.data.frame(df) || ncol(df) == 0) {
    return(df)
  }
  nums <- vapply(df, is.numeric, FUN.VALUE = logical(1))
  if (any(nums)) {
    df[, nums] <- lapply(df[, nums, drop = FALSE], round, digits = digits)
  }
  return(df)
}

#' @title Prints data to variable
#' @description Prints data to variable
#' @param R data
#' @return text
convertToString <- function(inputData){
    old_opts <- options(width = 500, digits = 10)
    on.exit(options(old_opts), add = TRUE)

    text_output <- R.utils::captureOutput(print(inputData, width = 500, digits = 10))
    text_output <- paste(text_output, collapse="\n")
    text_output <- toString(RCurl::base64Encode(text_output, "txt"))

    return(text_output)
}

#' @title Check if request variable is Empty
#' @description Checks if the given variable is empty and optionally logs the variable name.
#' @param variable The variable to check.
#' @param variable_name Optional; the name of the variable to log.
#' @return boolean TRUE if the variable is considered empty, FALSE otherwise.
is_var_empty <- function(variable, variable_name = NULL){
    # Initialize is_empty as FALSE
    is_empty <- FALSE
    
    # Check for different conditions that qualify the variable as empty
    if(length(variable) == 0 || rlang::is_null(variable)){
        is_empty <- TRUE
    } else if (is.character(variable) && length(variable) == 1 && variable == "") {
        is_empty <- TRUE
    } else if (rlang::is_empty(variable)) {
        is_empty <- TRUE
    }

    return(is_empty)
}


getPreviouslySavedResponse <- function(plot_unique_hash, response_data, check_count, as_refs = FALSE){
    tmp_dir <- get_plots_cache_dir()
    tmp_check_count <- 0L
    for (name in names(plot_unique_hash)) {
        hash_val <- plot_unique_hash[[name]]
        if (is.null(hash_val) || !is.character(hash_val) || length(hash_val) != 1L || is.na(hash_val) || !nzchar(hash_val)) {
            next
        }
        if (isTRUE(as_refs)) {
            h_low <- tolower(trimws(hash_val))
            found_img <- FALSE
            if (grepl("^[a-f0-9]{24,64}$", h_low)) {
                svg_file <- file.path(tmp_dir, paste0(h_low, ".svg"))
                png_file <- file.path(tmp_dir, paste0(h_low, ".png"))
                svg_ok <- file.exists(svg_file) && {
                    sz <- file.info(svg_file)$size
                    !is.na(sz) && sz > 0 && sz <= 100 * 1024^2
                }
                png_ok <- file.exists(png_file) && {
                    sz <- file.info(png_file)$size
                    !is.na(sz) && sz > 0 && sz <= 100 * 1024^2
                }
                if (svg_ok) {
                    ref <- pandora_make_plot_asset_ref(h_low, has_png = png_ok, has_svg = TRUE)
                    response_data[[name]] <- ref
                    tmp_check_count <- tmp_check_count + 1L
                    found_img <- TRUE
                }
                if (png_ok) {
                    ref_png <- pandora_make_plot_asset_ref(h_low, has_png = TRUE, has_svg = svg_ok)
                    response_data[[paste0(name, "_png")]] <- ref_png
                    tmp_check_count <- tmp_check_count + 1L
                    found_img <- TRUE
                }
            }
            if (!found_img) {
                cachedFiles <- list.files(tmp_dir, full.names = TRUE, pattern = paste0("^", hash_val, ".*"))
                cachedFiles <- cachedFiles[!grepl("\\.tmp\\.", basename(cachedFiles))]
                cachedFiles <- cachedFiles[file.exists(cachedFiles)]
                if (length(cachedFiles) > 0L) {
                    exts <- tolower(tools::file_ext(cachedFiles))
                    valid_mask <- exts %in% c("rdata", "rds")
                    cachedFiles <- cachedFiles[valid_mask]
                    exts <- exts[valid_mask]
                    for (ext in unique(exts)) {
                        ext_files <- cachedFiles[exts == ext]
                        if (length(ext_files) > 1L) {
                            mtimes <- file.info(ext_files)$mtime
                            best_idx <- which.max(as.numeric(mtimes))
                            if (length(best_idx) == 0L || is.na(best_idx)) {
                                best_idx <- 1L
                            }
                            cachedFile <- ext_files[best_idx]
                        } else {
                            cachedFile <- ext_files[1L]
                        }
                        if (!file.exists(cachedFile)) {
                            next
                        }
                        fsize <- file.info(cachedFile)$size
                        if (is.na(fsize) || fsize <= 0 || fsize > 100 * 1024^2) {
                            next
                        }
                        if (ext == "rdata") {
                            response_data[[name]] <- sub("\\.Rdata$", "", basename(cachedFile), ignore.case = TRUE)
                            tmp_check_count <- tmp_check_count + 1L
                        } else if (ext == "rds") {
                            rds_err <- new.env(parent = emptyenv())
                            loaded_obj <- tryCatch(readRDS(cachedFile), error = function(e) rds_err)
                            if (identical(loaded_obj, rds_err)) {
                                loaded_obj <- suppressWarnings(loadRObject(cachedFile))
                            }
                            response_data[[name]] <- loaded_obj
                            tmp_check_count <- tmp_check_count + 1L
                        }
                    }
                }
            }
            next
        }
        cachedFiles <- list.files(tmp_dir, full.names = TRUE, pattern = paste0("^", hash_val, ".*"))
        # Ignore in-flight atomic write temp files (*.tmp.*)
        cachedFiles <- cachedFiles[!grepl("\\.tmp\\.", basename(cachedFiles))]
        cachedFiles <- cachedFiles[file.exists(cachedFiles)]
        if (length(cachedFiles) == 0L) {
            next
        }
        # Deduplicate matches by lowercase file extension, picking the newest file per extension
        # so concurrent workers caching the same hash never cause tmp_check_count > check_count.
        exts <- tolower(tools::file_ext(cachedFiles))
        valid_mask <- exts %in% c("svg", "png", "rdata", "rds")
        cachedFiles <- cachedFiles[valid_mask]
        exts <- exts[valid_mask]
        if (length(cachedFiles) == 0L) {
            next
        }
        for (ext in unique(exts)) {
            ext_files <- cachedFiles[exts == ext]
            if (length(ext_files) > 1L) {
                mtimes <- file.info(ext_files)$mtime
                best_idx <- which.max(as.numeric(mtimes))
                if (length(best_idx) == 0L || is.na(best_idx)) {
                    best_idx <- 1L
                }
                cachedFile <- ext_files[best_idx]
            } else {
                cachedFile <- ext_files[1L]
            }
            if (!file.exists(cachedFile)) {
                next
            }
            fsize <- file.info(cachedFile)$size
            if (is.na(fsize) || fsize <= 0 || fsize > 100 * 1024^2) {
                next
            }
            if (ext == "svg") {
                raw_file <- readBin(cachedFile, "raw", n = fsize)
                encoded_file <- RCurl::base64Encode(raw_file, "txt")
                response_data[[name]] <- as.character(encoded_file)
                tmp_check_count <- tmp_check_count + 1L
            } else if (ext == "png") {
                raw_file <- readBin(cachedFile, "raw", n = fsize)
                encoded_file <- RCurl::base64Encode(raw_file, "txt")
                response_data[[paste0(name, "_png")]] <- as.character(encoded_file)
                tmp_check_count <- tmp_check_count + 1L
            } else if (ext == "rdata") {
                response_data[[name]] <- sub("\\.Rdata$", "", basename(cachedFile), ignore.case = TRUE)
                tmp_check_count <- tmp_check_count + 1L
            } else if (ext == "rds") {
                rds_err <- new.env(parent = emptyenv())
                loaded_obj <- tryCatch(readRDS(cachedFile), error = function(e) rds_err)
                if (identical(loaded_obj, rds_err)) {
                    loaded_obj <- suppressWarnings(loadRObject(cachedFile))
                }
                response_data[[name]] <- loaded_obj
                tmp_check_count <- tmp_check_count + 1L
            }
        }
    }
    if (tmp_check_count == check_count) {
        return(list(success = TRUE, message = response_data))
    } else {
        return(FALSE)
    }
}

#' @title Execute command
#' @description Executes command in system with timeout, If unsuccessful FALSE is returned otherwise command output
#' @param cmd_string
#' @param time_out
#' @return boolean
executeSystemCommand <- function(cmd_string, time_out = 300){
    old_warn <- getOption("warn")
    on.exit(options(warn = old_warn), add = TRUE)

    input_args <- list(
        cmd_string,
        timeout = time_out
    )

    cmd_out <- FALSE
    cmd_out_status <- FALSE

    process.execution <- tryCatch(
        garbage <- R.utils::captureOutput(
            cmd_out <- R.utils::withTimeout(
                do.call(system, input_args),
                elapsed = max(1, time_out - 2),
                cpu = Inf,
                onTimeout = "error"
            )
        ),
        error = function(e) { return(e) }
    )

    options(warn = -1)
    if (!inherits(process.execution, "error") && !inherits(cmd_out, "try-error")) {
        cmd_out_status <- if (is.numeric(cmd_out) && length(cmd_out) == 1L) (cmd_out == 0) else TRUE
    } else {
        if (inherits(cmd_out, "try-error")) {
            message <- base::geterrmessage()
            process.execution$message <- message
        }
        cmd_out <- process.execution$message
    }

    if (
        !isFALSE(cmd_out) &&
        !identical(cmd_out, 0L) &&
        !identical(cmd_out, 0) &&
        length(cmd_out) > 0L &&
        any(nzchar(trimws(as.character(cmd_out))))
    ) {
        cat(paste(pandora_sanitize_log(cmd_out), collapse = " "), "\n")
    }

    return(cmd_out_status)
}

convertSVGtoPNG <- function(tmp_path, dpi = 150, out_path = NULL, return_b64 = TRUE) {
    if (is.null(tmp_path) || isFALSE(tmp_path) || is.na(tmp_path) || !file.exists(tmp_path)) {
        return(NULL)
    }
    tmp_path_png <- if (!is.null(out_path) && is.character(out_path) && length(out_path) == 1L && !is.na(out_path) && nzchar(out_path)) {
        out_path
    } else {
        sub("\\.svg$", ".png", tmp_path, ignore.case = TRUE)
    }
    rsvg_bin <- Sys.which("rsvg-convert")
    if (!nzchar(rsvg_bin)) {
        message("==> Error during SVG to PNG conversion: rsvg-convert not found on PATH")
        return(NULL)
    }
    dpi_val <- suppressWarnings(as.integer(dpi))
    if (length(dpi_val) != 1L || is.na(dpi_val) || dpi_val < 36L || dpi_val > 600L) {
        dpi_val <- 150L
    }
    tmp_path_png_stage <- paste0(tmp_path_png, ".tmp.", Sys.getpid(), ".", sample.int(1e6, 1))
    on.exit({
        if (file.exists(tmp_path_png_stage)) {
            invisible(unlink(tmp_path_png_stage))
        }
    }, add = TRUE)
    png_data <- tryCatch({
        rsvg_args <- c(shQuote(tmp_path), "-f", "png", "--dpi-x", as.character(dpi_val), "--dpi-y", as.character(dpi_val), "-o", shQuote(tmp_path_png_stage))
        rc <- suppressWarnings(system2(unname(rsvg_bin), args = rsvg_args, stdout = FALSE, stderr = FALSE, timeout = 120))
        if (!identical(as.integer(rc), 0L) || !file.exists(tmp_path_png_stage)) {
            stop("SVG conversion command failed.")
        }

        png_size <- file.info(tmp_path_png_stage)$size
        if (is.na(png_size) || png_size <= 0 || png_size > 100 * 1024^2) {
            stop("Generated PNG file is empty or exceeds size limit.")
        }

        invisible(try(suppressWarnings(Sys.chmod(tmp_path_png_stage, mode = "0660", use_umask = FALSE)), silent = TRUE))
        if (!isTRUE(file.rename(tmp_path_png_stage, tmp_path_png))) {
            stop("Failed to rename generated PNG into place.")
        }
        invisible(try(suppressWarnings(Sys.chmod(tmp_path_png, mode = "0660", use_umask = FALSE)), silent = TRUE))

        if (isFALSE(return_b64)) {
            tmp_path_png
        } else {
            png_encoded <- as.character(RCurl::base64Encode(readBin(tmp_path_png, "raw", n = png_size), "txt"))
            attributes(png_encoded) <- NULL
            png_encoded
        }
    }, error = function(e) {
        message("==> Error during SVG to PNG conversion: ", e$message)
        NULL
    })

    return(png_data)
}

#' @title pandora_make_plot_asset_ref
#' @description Constructs a lightweight binary plot asset descriptor for HTTP asset streaming.
pandora_make_plot_asset_ref <- function(asset_hash, has_png = TRUE, has_svg = TRUE) {
    if (is.null(asset_hash) || !is.character(asset_hash) || length(asset_hash) != 1L || is.na(asset_hash)) {
        return(FALSE)
    }
    h <- tolower(trimws(asset_hash))
    if (!grepl("^[a-f0-9]{24,64}$", h)) {
        return(FALSE)
    }
    list(
        pngHash = if (isTRUE(has_png)) h else NULL,
        svgHash = if (isTRUE(has_svg)) h else NULL
    )
}

#' @title pandora_existing_plot_asset_ref
#' @description Checks whether a deterministic plot asset already exists on disk and returns its descriptor.
pandora_existing_plot_asset_ref <- function(asset_hash, cache_dir = NULL, require_png = TRUE) {
    if (is.null(asset_hash) || !is.character(asset_hash) || length(asset_hash) != 1L || is.na(asset_hash)) {
        return(NULL)
    }
    h <- tolower(trimws(asset_hash))
    if (!grepl("^[a-f0-9]{24,64}$", h)) {
        return(NULL)
    }
    target_dir <- if (!is.null(cache_dir) && is.character(cache_dir) && length(cache_dir) == 1L && !is.na(cache_dir) && nzchar(cache_dir)) {
        cache_dir
    } else {
        resolve_plots_cache_dir()
    }
    if (!dir.exists(target_dir)) {
        return(NULL)
    }
    svg_path <- file.path(target_dir, paste0(h, ".svg"))
    if (!file.exists(svg_path)) {
        return(NULL)
    }
    svg_sz <- file.info(svg_path)$size
    if (is.na(svg_sz) || svg_sz <= 0) {
        return(NULL)
    }
    png_path <- file.path(target_dir, paste0(h, ".png"))
    png_ok <- file.exists(png_path) && isTRUE(file.info(png_path)$size > 0)
    if (isTRUE(require_png) && !isTRUE(png_ok)) {
        return(NULL)
    }
    pandora_make_plot_asset_ref(h, has_png = png_ok, has_svg = TRUE)
}

#' @title pandora_verify_response_assets
#' @description Verifies that all non-NULL plot asset hashes referenced in a cached response still exist on disk.
pandora_verify_response_assets <- function(obj, cache_dir = NULL) {
    target_dir <- if (!is.null(cache_dir) && is.character(cache_dir) && length(cache_dir) == 1L && !is.na(cache_dir) && nzchar(cache_dir)) {
        cache_dir
    } else {
        resolve_plots_cache_dir()
    }
    if (!dir.exists(target_dir)) {
        return(FALSE)
    }
    check_file <- function(h, ext) {
        if (is.null(h) || isFALSE(h)) return(TRUE)
        if (!is.character(h) || length(h) != 1L || is.na(h)) return(FALSE)
        hl <- tolower(trimws(h))
        if (!nzchar(hl)) return(TRUE)
        if (!grepl("^[a-f0-9]{24,64}$", hl)) return(FALSE)
        fp <- file.path(target_dir, paste0(hl, ".", ext))
        file.exists(fp) && isTRUE(file.info(fp)$size > 0)
    }
    walk <- function(x) {
        if (is.null(x) || is.atomic(x) || is.data.frame(x)) {
            return(TRUE)
        }
        if (is.list(x)) {
            nms <- names(x)
            if (!is.null(nms) && any(c("pngHash", "svgHash") %in% nms)) {
                if ("svgHash" %in% nms && !check_file(x$svgHash, "svg")) return(FALSE)
                if ("pngHash" %in% nms && !check_file(x$pngHash, "png")) return(FALSE)
                other_keys <- setdiff(nms, c("pngHash", "svgHash"))
                for (k in other_keys) {
                    if (!walk(x[[k]])) return(FALSE)
                }
                return(TRUE)
            }
            for (i in seq_along(x)) {
                if (!walk(x[[i]])) return(FALSE)
            }
        }
        TRUE
    }
    walk(obj)
}

#' @title pandora_alloc_atomic_svg
#' @description Allocates PID+random-scoped staging (.tmp.) and deterministic final SVG/PNG cache paths
#' so getPreviouslySavedResponse() ignores in-flight plots until atomic rename completes.
pandora_alloc_atomic_svg <- function(cache_dir, hash, prefix = "") {
    if (is.null(cache_dir) || !is.character(cache_dir) || length(cache_dir) != 1L || is.na(cache_dir) || !nzchar(cache_dir)) {
        cache_dir <- resolve_plots_cache_dir()
    }
    if (!dir.exists(cache_dir)) {
        create_directory(cache_dir)
    }
    hash_str <- if (is.null(hash) || length(hash) == 0L || is.na(hash[1L])) "plot" else as.character(hash[1L])
    prefix_str <- if (is.null(prefix) || length(prefix) == 0L || is.na(prefix[1L])) "" else as.character(prefix[1L])
    hash_low <- tolower(trimws(hash_str))
    asset_hash <- if (!nzchar(prefix_str) && grepl("^[a-f0-9]{24,64}$", hash_low)) {
        hash_low
    } else {
        tolower(digest::digest(paste0(prefix_str, hash_str), algo = "md5", serialize = FALSE))
    }
    tok <- sprintf("%d_%s", Sys.getpid(), paste(sample(c(0:9, letters[1:6]), 8L, replace = TRUE), collapse = ""))
    final_svg <- file.path(cache_dir, paste0(asset_hash, ".svg"))
    final_png <- file.path(cache_dir, paste0(asset_hash, ".png"))
    tmp_svg <- file.path(cache_dir, paste0(asset_hash, ".svg.tmp.", tok, ".svg"))
    tmp_png <- file.path(cache_dir, paste0(asset_hash, ".png.tmp.", tok, ".png"))
    list(
        tok = tok,
        asset_hash = asset_hash,
        final_svg = final_svg,
        tmp_svg = tmp_svg,
        final_png = final_png,
        tmp_png = tmp_png
    )
}

#' @title pandora_commit_atomic_svg
#' @description Optionally converts staged tmp_svg -> tmp_png, promotes tmp_png -> final_png BEFORE
#' promoting tmp_svg -> final_svg, and guarantees cleanup of any leftover .tmp. artifacts on error.
pandora_commit_atomic_svg <- function(paths, convert_png = FALSE, convert_fn = convertSVGtoPNG, check_budget = TRUE, return_b64 = TRUE) {
    empty_res <- list(final_svg = NULL, final_png = NULL, png_b64 = NULL, asset_hash = NULL, asset_ref = FALSE)
    if (is.null(paths) || !is.list(paths)) {
        return(empty_res)
    }
    on.exit({
        unlink(c(paths$tmp_svg, paths$tmp_png), force = TRUE)
    }, add = TRUE)

    if (isTRUE(check_budget)) {
        sb <- .pandora_storage_budget_cached(15)
        if (isFALSE(sb$ok)) {
            warning(sprintf(
                "pandora_commit_atomic_svg: skipping non-essential plot cache commit to %s due to critical disk space (%.0f MiB free < %.0f MiB).",
                as.character(paths$final_svg %||% "")[1L],
                as.numeric(sb$free_mb),
                as.numeric(sb$critical_mb)
            ))
            return(empty_res)
        }
    }

    if (is.null(paths$tmp_svg) || !file.exists(paths$tmp_svg)) {
        return(empty_res)
    }
    svg_sz <- file.info(paths$tmp_svg)$size
    if (is.na(svg_sz) || svg_sz <= 0) {
        return(empty_res)
    }

    committed_png <- NULL
    png_b64 <- NULL
    if (isTRUE(convert_png) && is.function(convert_fn)) {
        png_b64 <- tryCatch({
            fn_args <- names(formals(convert_fn))
            has_out <- !is.null(fn_args) && ("out_path" %in% fn_args || "..." %in% fn_args)
            has_b64 <- !is.null(fn_args) && ("return_b64" %in% fn_args || "..." %in% fn_args)
            if (has_out && has_b64) {
                convert_fn(paths$tmp_svg, out_path = paths$tmp_png, return_b64 = isTRUE(return_b64))
            } else if (has_out) {
                convert_fn(paths$tmp_svg, out_path = paths$tmp_png)
            } else if (has_b64) {
                res_png <- convert_fn(paths$tmp_svg, return_b64 = isTRUE(return_b64))
                auto_png <- sub("\\.svg$", ".png", paths$tmp_svg, ignore.case = TRUE)
                if (!identical(auto_png, paths$tmp_png) && file.exists(auto_png)) {
                    invisible(file.rename(auto_png, paths$tmp_png))
                }
                res_png
            } else {
                res_png <- convert_fn(paths$tmp_svg)
                auto_png <- sub("\\.svg$", ".png", paths$tmp_svg, ignore.case = TRUE)
                if (!identical(auto_png, paths$tmp_png) && file.exists(auto_png)) {
                    invisible(file.rename(auto_png, paths$tmp_png))
                }
                res_png
            }
        }, error = function(e) NULL)

        if (file.exists(paths$tmp_png)) {
            png_sz <- file.info(paths$tmp_png)$size
            if (!is.na(png_sz) && png_sz > 0) {
                invisible(try(suppressWarnings(Sys.chmod(paths$tmp_png, mode = "0660", use_umask = FALSE)), silent = TRUE))
                if (isTRUE(file.rename(paths$tmp_png, paths$final_png))) {
                    invisible(try(suppressWarnings(Sys.chmod(paths$final_png, mode = "0660", use_umask = FALSE)), silent = TRUE))
                    committed_png <- paths$final_png
                }
            }
        }
    }

    invisible(try(suppressWarnings(Sys.chmod(paths$tmp_svg, mode = "0660", use_umask = FALSE)), silent = TRUE))
    if (!isTRUE(file.rename(paths$tmp_svg, paths$final_svg))) {
        if (!is.null(committed_png) && file.exists(committed_png)) {
            invisible(unlink(committed_png, force = TRUE))
        }
        stop(paste0("pandora_commit_atomic_svg: failed to rename temp SVG to ", paths$final_svg))
    }
    invisible(try(suppressWarnings(Sys.chmod(paths$final_svg, mode = "0660", use_umask = FALSE)), silent = TRUE))

    eff_hash <- paths$asset_hash
    if (is.null(eff_hash) && is.character(paths$final_svg) && length(paths$final_svg) == 1L) {
        bn <- basename(paths$final_svg)
        if (grepl("^[a-f0-9]{24,64}\\.svg$", tolower(bn))) {
            eff_hash <- sub("\\.svg$", "", tolower(bn))
        }
    }

    list(
        final_svg = paths$final_svg,
        final_png = committed_png,
        png_b64 = if (isTRUE(return_b64)) png_b64 else NULL,
        asset_hash = eff_hash,
        asset_ref = pandora_make_plot_asset_ref(eff_hash, has_png = !is.null(committed_png), has_svg = TRUE)
    )
}

#' @title pandora_publish_plot_asset
#' @description Atomically promotes a rendered SVG file into the user's plots cache under a
#' deterministic lowercase hex hash, optionally renders a sibling PNG without base64 encoding,
#' and returns a lightweight plot asset descriptor.
pandora_publish_plot_asset <- function(svg_path, asset_hash = NULL, convert_png = TRUE, dpi = 150L, cache_dir = NULL, force_png = FALSE) {
    if (is.null(svg_path) || isFALSE(svg_path) || !is.character(svg_path) || length(svg_path) != 1L || is.na(svg_path) || !nzchar(svg_path) || !file.exists(svg_path)) {
        return(FALSE)
    }
    svg_sz <- file.info(svg_path)$size
    if (is.na(svg_sz) || svg_sz <= 0) {
        return(FALSE)
    }

    target_dir <- if (!is.null(cache_dir) && is.character(cache_dir) && length(cache_dir) == 1L && !is.na(cache_dir) && nzchar(cache_dir)) {
        cache_dir
    } else {
        resolve_plots_cache_dir()
    }
    if (!dir.exists(target_dir)) {
        create_directory(target_dir)
    }

    h <- NULL
    if (!is.null(asset_hash) && is.character(asset_hash) && length(asset_hash) >= 1L && !is.na(asset_hash[1L])) {
        cand_h <- tolower(trimws(asset_hash[1L]))
        if (grepl("^[a-f0-9]{24,64}$", cand_h)) {
            h <- cand_h
        }
    }
    if (is.null(h)) {
        bn_low <- tolower(basename(svg_path))
        if (grepl("^([a-f0-9]{24,64})\\.svg$", bn_low)) {
            h <- sub("\\.svg$", "", bn_low)
        } else {
            seed_prefix <- if (!is.null(asset_hash) && length(asset_hash) >= 1L && !is.na(asset_hash[1L])) as.character(asset_hash[1L]) else ""
            h <- tolower(digest::digest(paste0(seed_prefix, basename(svg_path)), algo = "md5", serialize = FALSE))
        }
    }

    final_svg <- file.path(target_dir, paste0(h, ".svg"))
    final_png <- file.path(target_dir, paste0(h, ".png"))

    src_norm <- tryCatch(normalizePath(svg_path, winslash = "/", mustWork = TRUE), error = function(e) svg_path)
    dst_norm <- tryCatch(normalizePath(final_svg, winslash = "/", mustWork = FALSE), error = function(e) final_svg)
    moved_new <- FALSE

    if (!identical(src_norm, dst_norm)) {
        invisible(try(suppressWarnings(Sys.chmod(svg_path, mode = "0660", use_umask = FALSE)), silent = TRUE))
        renamed <- isTRUE(tryCatch(suppressWarnings(file.rename(svg_path, final_svg)), error = function(e) FALSE))
        if (!renamed) {
            tok <- sprintf("%d_%s", Sys.getpid(), paste(sample(c(0:9, letters[1:6]), 8L, replace = TRUE), collapse = ""))
            tmp_svg <- file.path(target_dir, paste0(h, ".svg.tmp.", tok, ".svg"))
            on.exit({
                if (file.exists(tmp_svg)) invisible(unlink(tmp_svg, force = TRUE))
            }, add = TRUE)
            copied <- isTRUE(tryCatch(file.copy(svg_path, tmp_svg, overwrite = TRUE), error = function(e) FALSE))
            if (!copied || !file.exists(tmp_svg)) {
                return(FALSE)
            }
            invisible(try(suppressWarnings(Sys.chmod(tmp_svg, mode = "0660", use_umask = FALSE)), silent = TRUE))
            if (!isTRUE(tryCatch(file.rename(tmp_svg, final_svg), error = function(e) FALSE))) {
                return(FALSE)
            }
            invisible(unlink(svg_path, force = TRUE))
        }
        invisible(try(suppressWarnings(Sys.chmod(final_svg, mode = "0660", use_umask = FALSE)), silent = TRUE))
        moved_new <- TRUE
    } else {
        invisible(try(suppressWarnings(Sys.chmod(final_svg, mode = "0660", use_umask = FALSE)), silent = TRUE))
    }

    if (!file.exists(final_svg) || !isTRUE(file.info(final_svg)$size > 0)) {
        return(FALSE)
    }

    if (isTRUE(convert_png)) {
        png_valid <- file.exists(final_png) && isTRUE(file.info(final_png)$size > 0)
        png_fresh <- png_valid && !isTRUE(force_png) && !isTRUE(moved_new) && isTRUE(file.info(final_png)$mtime >= file.info(final_svg)$mtime)
        if (!isTRUE(png_fresh)) {
            invisible(convertSVGtoPNG(final_svg, dpi = dpi, out_path = final_png, return_b64 = FALSE))
        }
    }

    has_png <- file.exists(final_png) && isTRUE(file.info(final_png)$size > 0)
    pandora_make_plot_asset_ref(h, has_png = has_png, has_svg = TRUE)
}

## This function is used to generated SVG string from path
## TODO: optimize SVG using svgo package
optimizeSVGFile <- function(tmp_path){
    if (is.null(tmp_path) || isFALSE(tmp_path) || is.na(tmp_path) || !file.exists(tmp_path)) {
        return(FALSE)
    }

    size_bytes <- file.info(tmp_path)$size
    if (is.na(size_bytes) || size_bytes <= 0 || size_bytes > 100 * 1024^2) {
        return(FALSE)
    }

    # Read the raw data from the file
    svg_raw <- readBin(tmp_path, "raw", n = size_bytes)

    # Base64 encode the raw data
    svg_encoded <- RCurl::base64Encode(svg_raw, "txt")

    # Convert to character string and remove any attributes
    svg_data <- as.character(svg_encoded)
    attributes(svg_data) <- NULL  # Remove all attributes

    return(svg_data)

    ## command <- paste0(which_cmd("svgo")," ",tmp_path," -o ",tmp_path)
    ## cmd_out <- executeSystemCommand(command, 300)
    ## if(cmd_out == FALSE){
    ##     svg_data <- FALSE
    ## }else{
    ##     svg_data <- as.character(RCurl::base64Encode(readBin(tmp_path, "raw", n = file.info(tmp_path)$size), "txt")) 
    ## }
    ## return(svg_data)
}

processTimeout <- function(expr, envir = parent.frame(), timeout, onTimeout=c("error", "warning", "silent")) {
    # substitute expression so it is not executed as soon it is used
    expr <- substitute(expr)
    # match on_timeout
    onTimeout <- match.arg(onTimeout)
    # execute expr in separate fork
    myfork <- parallel::mcparallel({
        eval(expr, envir = envir)
    }, silent = FALSE)

    # wait max n seconds for a result.
    myresult <- parallel::mccollect(myfork, wait = FALSE, timeout = timeout)
    # kill fork after collect has returned
    tools::pskill(myfork$pid, tools::SIGKILL)
    tools::pskill(-1 * myfork$pid, tools::SIGKILL)

    # clean up:
    parallel::mccollect(myfork, wait = FALSE)

    # timeout?
    if (is.null(myresult)) {
        if (onTimeout == "error") {
            stop("reached elapsed time limit")
        } else if (onTimeout == "warning") {
            warning("reached elapsed time limit")
        } else if (onTimeout == "silent") {
            myresult <- NA
        }
    }
    # move this to distinguish between timeout and NULL returns
    myresult <- myresult[[1]]
    if ("try-error" %in% class(myresult)) {
        stop(attr(myresult, "condition"))
    }
    # send the buffered response
    return(myresult)
}

PANDORA_NA_STRINGS <- c(
    "", "NA", "na", "N/A", "n/a", "n.a.", "N.A.",
    "NaN", "nan", "NaaN", "naan", "NAAN", "-NaN", "+NaN", "<NA>",
    "NULL", "null", "None", "none", "missing", "MISSING", "miss",
    "#N/A", "#N/A N/A", "#NA", "#VALUE!", "#REF!", "#DIV/0!",
    "#NAME?", "#NUM!", "#NULL!", "#GETTING_DATA", "#SPILL!", "#CALC!",
    "-1.#IND", "-1.#QNAN", "1.#IND", "1.#QNAN"
)

#' @title loadDataFromFileSystem
#' @description Load dataset CSV file from filesystem with optional UID-scoped in-memory LRU caching
#' @param selectedFilePath string
#' @param header boolean
#' @param sep string
#' @param stringsAsFactors boolean
#' @param data.table boolean
#' @param retype boolean
#' @param use_mem_cache boolean
#' @return dataframe
loadDataFromFileSystem <- function(selectedFilePath, header = T, sep = ',', stringsAsFactors = FALSE, data.table = FALSE, retype = TRUE, use_mem_cache = TRUE){
    cache_key <- NULL
    if (isTRUE(use_mem_cache) && !isTRUE(data.table) && .pandora_lru_enabled()) {
        uid <- pandora_lru_uid()
        if (!is.null(uid) && is.character(selectedFilePath) && length(selectedFilePath) == 1L &&
            !is.na(selectedFilePath) && nzchar(selectedFilePath) && file.exists(selectedFilePath)) {
            cpath <- tryCatch(normalizePath(selectedFilePath, winslash = "/", mustWork = TRUE), error = function(e) NULL)
            if (!is.null(cpath)) {
                fi <- file.info(cpath)
                fsize <- as.numeric(fi$size[1L])
                fmtime <- as.numeric(fi$mtime[1L])
                if (is.finite(fsize) && is.finite(fmtime)) {
                    cache_key <- paste(
                        "csv", uid, cpath,
                        sprintf("%.6f", fmtime),
                        sprintf("%.0f", fsize),
                        isTRUE(header),
                        as.character(sep)[1L],
                        isTRUE(stringsAsFactors),
                        isTRUE(retype),
                        sep = "|"
                    )
                    cached_df <- pandora_lru_get(cache_key)
                    if (!is.null(cached_df)) {
                        return(cached_df)
                    }
                }
            }
        }
    }

    dataset <- data.table::fread(
        selectedFilePath,
        header = header,
        sep = sep,
        na.strings = PANDORA_NA_STRINGS,
        stringsAsFactors = if (isTRUE(retype)) FALSE else stringsAsFactors,
        data.table = data.table,
        strip.white = TRUE,
        nThread = max(1L, min(4L, data.table::getDTthreads()))
    )

    is_dt <- data.table::is.data.table(dataset)

    # Trim quoted leading/trailing whitespace in character columns only
    for (j in seq_along(dataset)) {
        v <- dataset[[j]]
        if (is.character(v) && length(v) > 0L && any(grepl("^[[:space:]]|[[:space:]]$", v, perl = TRUE))) {
            trimmed_v <- base::trimws(v, which = "both")
            if (is_dt) {
                data.table::set(dataset, j = j, value = trimmed_v)
            } else {
                dataset[[j]] <- trimmed_v
            }
        }
    }

    # Auto-detect column types without hablar::retype() overhead
    if (isTRUE(retype)) {
        for (j in seq_along(dataset)) {
            v <- dataset[[j]]
            if (is.logical(v) && !all(is.na(v))) {
                int_v <- as.integer(v)
                if (is_dt) {
                    data.table::set(dataset, j = j, value = int_v)
                } else {
                    dataset[[j]] <- int_v
                }
            }
        }
        dataset <- convert_to_numeric(dataset, already_trimmed = TRUE, verbose = ncol(dataset) <= 20L)
        if (isTRUE(stringsAsFactors)) {
            is_dt <- data.table::is.data.table(dataset)
            for (j in seq_along(dataset)) {
                v <- dataset[[j]]
                if (is.character(v)) {
                    fac_v <- as.factor(v)
                    if (is_dt) {
                        data.table::set(dataset, j = j, value = fac_v)
                    } else {
                        dataset[[j]] <- fac_v
                    }
                }
            }
        }
    }

    if (!is.null(cache_key) && !isTRUE(data.table)) {
        pandora_lru_set(cache_key, dataset)
    }

    return(dataset)
}

#' @title convert_to_numeric
#' @description Computes the percentage of non-missing values that parse cleanly as numeric (`num_perc`).
#' If `num_perc >= threshold` (default 0.85), converts character columns to numeric without destroying
#' mixed categorical columns.
convert_to_numeric <- function(data, threshold = 0.85, excludeColumns = character(0), already_trimmed = FALSE, verbose = TRUE) {
    # Validate input
    if (!is.data.frame(data)) {
        print(paste0("=====> ERROR: The input 'data' must be a dataframe."))
        return(data)
    }
    if (nrow(data) == 0 || ncol(data) == 0) {
        return(data)
    }

    missing_tokens <- unique(c(tolower(PANDORA_NA_STRINGS), "."))
    col_names <- names(data)
    is_dt <- data.table::is.data.table(data)

    # Loop over columns
    for (j in seq_along(data)) {
        col <- col_names[j]
        if (!is.null(col) && col %in% excludeColumns) {
            next
        }
        col_vals <- data[[j]]
        # Only attempt conversion on character columns (do not coerce numeric, logical, Date, POSIXt, etc.)
        if (is.character(col_vals)) {
            trimmed <- if (isTRUE(already_trimmed)) col_vals else trimws(col_vals)
            non_missing_mask <- !is.na(trimmed) & !(tolower(trimmed) %in% missing_tokens)
            non_missing_count <- sum(non_missing_mask)
            if (non_missing_count == 0) {
                next
            }
            numeric_non_missing <- suppressWarnings(as.numeric(trimmed[non_missing_mask]))
            num_count <- sum(!is.na(numeric_non_missing))
            num_perc <- num_count / non_missing_count

            if (is.finite(num_perc) && num_perc >= threshold) {
                if (isTRUE(verbose)) {
                    cat("=====> INFO: Converting column '", col, "' to numeric. Non-missing numeric percentage: ", round(num_perc * 100, 2), "%\n", sep = "")
                }
                out_vec <- rep(NA_real_, length(col_vals))
                out_vec[non_missing_mask] <- numeric_non_missing
                if (is_dt) {
                    data.table::set(data, j = j, value = out_vec)
                } else {
                    data[[j]] <- out_vec
                }
            }
        }
    }

    return(data)
}


#' @title castAllStringsToNA   
#' @description Removes all strings/words from specified columns in dataset
#' @param dataset dataframe
#' @param excludeColumns character
#' @return dataframe
castAllStringsToNA <- function(dataset, excludeColumns = c()) {
    # Validate inputs
    if (!is.data.frame(dataset))  {
        stop("=====> ERROR: The 'dataset' must be a dataframe.")
    }

    if (!is.character(excludeColumns)) {
        stop("=====> ERROR: castAllStringsToNA The 'excludeColumns' must be a character vector.")
    }
    
    # Identify columns to process
    includedColumns <- setdiff(names(dataset), excludeColumns)

    # Process each included column
    dataset[includedColumns] <- lapply(dataset[includedColumns], function(column) {
        if (is.factor(column)) {
            column <- as.character(column)
        }
        if (is.character(column)) {
            # Convert all non-numeric strings to NA
            suppressWarnings(as.numeric(column))
        } else {
            # Leave columns of other types unchanged
            column
        }
    })

    # Return the modified dataset
    return(dataset)
}


safe_access <- function(data, ...) {
  elements <- list(...)
  for(element in elements) {
    if(is.null(data[[element]])) {
      return(FALSE) # Returns FALSE immediately if any element does not exist
    } else {
      data <- data[[element]]
    }
  }
  return(TRUE) # Returns TRUE if all elements exist
}

#' @title pandora_with_cache_lock
#' @description Serializes concurrent cold cache computation across workers using filelock
#' @param lock_key character key uniquely identifying the cached artifact/request
#' @param expr expression evaluated lazily in the caller frame after lock acquisition
#' @param timeout_ms integer lock wait timeout in milliseconds (default 180000L)
#' @return value of expr
pandora_with_cache_lock <- function(lock_key, expr, timeout_ms = 180000L) {
    key_str <- as.character(lock_key)[1L]
    if (length(key_str) != 1L || is.na(key_str) || !nzchar(key_str)) {
        key_str <- "default"
    }
    timeout_int <- suppressWarnings(as.integer(timeout_ms)[1L])
    if (length(timeout_int) != 1L || is.na(timeout_int) || timeout_int < 0L) {
        timeout_int <- 180000L
    }
    if (requireNamespace("filelock", quietly = TRUE)) {
        base_dir <- if (base::exists("TEMP_DIR", inherits = TRUE)) base::get("TEMP_DIR", inherits = TRUE) else tempdir()
        locks_dir <- file.path(base_dir, "locks")
        if (exists("pandora_ensure_private_dir", mode = "function")) {
            pandora_ensure_private_dir(locks_dir, mode = "2770", fallback_mode = "0770")
        } else if (!dir.exists(locks_dir)) {
            dir.create(locks_dir, recursive = TRUE, showWarnings = FALSE, mode = "0770")
            invisible(try(suppressWarnings(Sys.chmod(locks_dir, mode = "2770", use_umask = FALSE)), silent = TRUE))
        }
        h <- substr(tolower(digest::digest(key_str, algo = "sha256", serialize = FALSE)), 1L, 32L)
        lock_path <- file.path(locks_dir, paste0("cache_", h, ".lock"))
        lk <- tryCatch(filelock::lock(lock_path, timeout = timeout_int), error = function(e) NULL)
        if (!is.null(lk)) {
            invisible(try(suppressWarnings(Sys.chmod(lock_path, mode = "0660", use_umask = FALSE)), silent = TRUE))
            on.exit(try(filelock::unlock(lk), silent = TRUE), add = TRUE)
        }
    }
    force(expr)
}

.pandora_svg_env <- new.env(parent = emptyenv())

.pandora_init_svg_caps <- function() {
    if (isTRUE(.pandora_svg_env$initialized)) {
        return(invisible(NULL))
    }
    has_svglite <- isTRUE(requireNamespace("svglite", quietly = TRUE))
    resolved_sans <- "Liberation Sans"
    if (has_svglite && isTRUE(requireNamespace("systemfonts", quietly = TRUE))) {
        for (cand in c("Arial", "Liberation Sans", "DejaVu Sans")) {
            fam <- tryCatch({
                fi <- systemfonts::font_info(family = cand)
                if (is.data.frame(fi) && nrow(fi) >= 1L && "family" %in% names(fi)) {
                    as.character(fi$family[1L])
                } else {
                    ""
                }
            }, error = function(e) "")
            if (length(fam) == 1L && !is.na(fam) && nzchar(trimws(fam))) {
                resolved_sans <- trimws(fam)
                break
            }
        }
    }
    .pandora_svg_env$has_svglite <- has_svglite
    .pandora_svg_env$resolved_sans <- resolved_sans
    .pandora_svg_env$initialized <- TRUE
    invisible(NULL)
}

#' @title pandora_open_svg
#' @description Opens an SVG graphics device preferring svglite for single-page plots with fallback to grDevices::svg
#' @param filename destination SVG path
#' @param width width in inches
#' @param height height in inches
#' @param pointsize base font point size
#' @param family requested font family
#' @param bg background color
#' @param multipage logical; if TRUE uses grDevices::svg(onefile = TRUE)
#' @param ... ignored legacy grDevices::svg arguments (e.g., onefile, antialias)
#' @return invisible(NULL)
pandora_open_svg <- function(filename, width = 10, height = 8, pointsize = 12, family = "Arial", bg = "white", multipage = FALSE, ...) {
    .pandora_init_svg_caps()
    if (isTRUE(.pandora_svg_env$has_svglite) && !isTRUE(multipage)) {
        opened <- tryCatch({
            svglite::svglite(
                filename = filename,
                width = width,
                height = height,
                bg = bg,
                pointsize = pointsize,
                standalone = TRUE,
                system_fonts = list(sans = .pandora_svg_env$resolved_sans),
                fix_text_size = FALSE
            )
            TRUE
        }, error = function(e) FALSE)
        if (isTRUE(opened)) {
            return(invisible(NULL))
        }
    }
    grDevices::svg(
        filename = filename,
        width = width,
        height = height,
        pointsize = pointsize,
        onefile = TRUE,
        family = family,
        bg = bg
    )
    invisible(NULL)
}

#' @title pandora_fast_pca
#' @description FactoMineR::PCA-compatible truncated PCA backed by irlba + matrixStats for larger matrices
#' @param X numeric matrix or data.frame (observations x variables)
#' @param scale.unit logical; whether to standardize variables using population SD (dividing by n)
#' @param ncp integer; number of leading principal components to retain
#' @return object of class c("PCA", "list") matching FactoMineR::PCA fields
pandora_fast_pca <- function(X, scale.unit = TRUE, ncp = 10L) {
    orig_call <- match.call()
    X_df <- as.data.frame(X, check.names = FALSE)
    n <- nrow(X_df)
    p <- ncol(X_df)
    if (is.null(n) || is.null(p) || n < 2L || p < 1L) {
        return(FactoMineR::PCA(X_df, scale.unit = scale.unit, ncp = ncp, graph = FALSE))
    }
    k <- as.integer(max(1L, min(as.integer(ncp), p, n - 1L)))
    scale_flag <- isTRUE(scale.unit)
    fallback <- function() {
        FactoMineR::PCA(X_df, scale.unit = scale_flag, ncp = k, graph = FALSE)
    }

    if (!requireNamespace("irlba", quietly = TRUE) ||
        !requireNamespace("matrixStats", quietly = TRUE) ||
        min(n, p) < max(3L * k, 30L) ||
        ((as.numeric(n) * as.numeric(p)) < 1500000 && min(n, p) < 400L) ||
        !all(vapply(X_df, function(col) is.numeric(col) || is.integer(col) || is.logical(col), logical(1L)))) {
        return(fallback())
    }

    tryCatch({
        M <- as.matrix(X_df)
        storage.mode(M) <- "double"
        if (any(is.infinite(M))) {
            stop("non-finite values in PCA input")
        }
        row_names <- rownames(X_df)
        if (is.null(row_names)) row_names <- as.character(seq_len(n))
        col_names <- colnames(X_df)
        if (is.null(col_names)) col_names <- paste0("V", seq_len(p))
        rownames(M) <- row_names
        colnames(M) <- col_names

        centre <- matrixStats::colMeans2(M, na.rm = TRUE)
        centre[!is.finite(centre)] <- 0
        na_idx <- which(is.na(M), arr.ind = TRUE)
        if (nrow(na_idx) > 0L) {
            M[na_idx] <- centre[na_idx[, 2L]]
        }
        names(centre) <- col_names

        Z <- sweep(M, 2L, centre, "-")
        pop_sd <- sqrt(matrixStats::colSums2(Z^2) / n)
        names(pop_sd) <- col_names
        safe_sd <- ifelse(pop_sd <= 1e-16, 1, pop_sd)
        names(safe_sd) <- col_names

        if (scale_flag) {
            Z <- sweep(Z, 2L, safe_sd, "/")
            ecart_type <- safe_sd
        } else {
            ecart_type <- rep(1, p)
        }

        total_var <- sum(Z^2) / n
        if (!is.finite(total_var) || total_var <= 0) {
            stop("degenerate zero-variance matrix")
        }

        sv <- local({
            has_seed <- exists(".Random.seed", envir = .GlobalEnv, inherits = FALSE)
            if (has_seed) old_seed <- base::get(".Random.seed", envir = .GlobalEnv, inherits = FALSE)
            on.exit({
                if (has_seed) {
                    assign(".Random.seed", old_seed, envir = .GlobalEnv)
                } else if (exists(".Random.seed", envir = .GlobalEnv, inherits = FALSE)) {
                    rm(".Random.seed", envir = .GlobalEnv)
                }
            }, add = TRUE)
            set.seed(1337L)
            irlba::irlba(Z, nv = k, nu = k, tol = 1e-10)
        })

        for (j in seq_len(k)) {
            idx_max <- which.max(abs(sv$v[, j]))
            if (length(idx_max) == 1L && sv$v[idx_max, j] < 0) {
                sv$v[, j] <- -sv$v[, j]
                sv$u[, j] <- -sv$u[, j]
            }
        }

        vs <- sv$d / sqrt(n)
        eig_vals <- vs^2
        safe_eig <- ifelse(eig_vals <= 1e-300, Inf, eig_vals)
        pct_var <- 100 * eig_vals / total_var
        cum_var <- cumsum(pct_var)
        dim_names <- paste0("Dim.", seq_len(k))

        eig <- cbind(
            "eigenvalue" = eig_vals,
            "percentage of variance" = pct_var,
            "cumulative percentage of variance" = cum_var
        )
        rownames(eig) <- paste("comp", seq_len(k))

        U_scaled <- sv$u * sqrt(n)
        ind_coord <- sweep(U_scaled, 2L, vs, "*")
        ind_dist2 <- matrixStats::rowSums2(Z^2)
        ind_dist <- sqrt(ind_dist2)
        safe_dist2 <- ifelse(ind_dist2 <= 1e-300, Inf, ind_dist2)
        ind_cos2 <- sweep(ind_coord^2, 1L, safe_dist2, "/")
        ind_contrib <- sweep(ind_coord^2, 2L, n * safe_eig, "/") * 100
        dimnames(ind_coord) <- list(row_names, dim_names)
        dimnames(ind_cos2) <- list(row_names, dim_names)
        dimnames(ind_contrib) <- list(row_names, dim_names)
        names(ind_dist) <- row_names

        var_coord <- sweep(sv$v, 2L, vs, "*")
        if (scale_flag) {
            var_cor <- var_coord
        } else {
            var_cor <- sweep(var_coord, 1L, safe_sd, "/")
            zero_cols <- pop_sd <= 1e-16
            if (any(zero_cols)) {
                var_cor[zero_cols, ] <- 0
            }
        }
        var_cos2 <- var_cor^2
        var_contrib <- sweep(var_coord^2, 2L, safe_eig, "/") * 100
        dimnames(var_coord) <- list(col_names, dim_names)
        dimnames(var_cor) <- list(col_names, dim_names)
        dimnames(var_cos2) <- list(col_names, dim_names)
        dimnames(var_contrib) <- list(col_names, dim_names)

        res <- list(
            eig = eig,
            var = list(coord = var_coord, cor = var_cor, cos2 = var_cos2, contrib = var_contrib),
            ind = list(coord = ind_coord, cos2 = ind_cos2, contrib = ind_contrib, dist = ind_dist),
            svd = list(vs = vs, U = U_scaled, V = sv$v, sumvp = total_var),
            call = list(
                row.w = rep(1 / n, n),
                col.w = rep(1, p),
                scale.unit = scale_flag,
                ncp = k,
                centre = centre,
                ecart.type = ecart_type,
                X = as.data.frame(M, check.names = FALSE),
                row.w.init = rep(1, n),
                call = orig_call
            )
        )
        class(res) <- c("PCA", "list")
        res
    }, warning = function(w) fallback(), error = function(e) fallback())
}

#' @title pandora_kill_own_children
#' @description Sends SIGTERM then SIGKILL strictly to descendant PIDs of the current R process
#' @return invisible integer vector of signaled descendant PIDs
pandora_kill_own_children <- function() {
    self_pid <- as.integer(Sys.getpid())
    get_descendants <- function(root_pid) {
        lines <- tryCatch(
            suppressWarnings(system2("ps", c("-eo", "pid=,ppid=,stat=,args="), stdout = TRUE, stderr = FALSE)),
            error = function(e) character(0)
        )
        if (length(lines) == 0L) return(integer(0))
        trimmed <- trimws(lines)
        trimmed <- trimmed[nzchar(trimmed)]
        if (length(trimmed) == 0L) return(integer(0))
        m <- regexec("^([0-9]+)[[:space:]]+([0-9]+)[[:space:]]+([^[:space:]]+)[[:space:]]*(.*)$", trimmed, perl = TRUE)
        rm_list <- regmatches(trimmed, m)
        keep <- lengths(rm_list) >= 5L
        if (!any(keep)) return(integer(0))
        rm_list <- rm_list[keep]
        pids <- suppressWarnings(as.integer(vapply(rm_list, `[[`, character(1L), 2L)))
        ppids <- suppressWarnings(as.integer(vapply(rm_list, `[[`, character(1L), 3L)))
        stats <- vapply(rm_list, `[[`, character(1L), 4L)
        cmd_args <- vapply(rm_list, `[[`, character(1L), 5L)
        is_probe <- grepl("pid=,ppid=,stat=,args=", cmd_args, fixed = TRUE)
        ok <- !is.na(pids) & !is.na(ppids) & pids > 0L & !startsWith(stats, "Z") & !is_probe
        pids <- pids[ok]
        ppids <- ppids[ok]
        desc <- integer(0)
        frontier <- as.integer(root_pid)
        while (length(frontier) > 0L) {
            kids <- pids[ppids %in% frontier & !(pids %in% desc) & pids != root_pid]
            if (length(kids) == 0L) break
            desc <- c(desc, kids)
            frontier <- kids
        }
        desc
    }
    desc <- get_descendants(self_pid)
    if (length(desc) == 0L) {
        return(invisible(integer(0)))
    }
    targets <- rev(desc)
    invisible(try(tools::pskill(targets, signal = tools::SIGTERM), silent = TRUE))
    Sys.sleep(0.1)
    remaining <- rev(get_descendants(self_pid))
    if (length(remaining) > 0L) {
        invisible(try(tools::pskill(remaining, signal = tools::SIGKILL), silent = TRUE))
    }
    invisible(unique(c(targets, remaining)))
}
