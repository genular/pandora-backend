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

#' @title atomicSaveRDS
#' @description Atomically saves an R object with saveRDS via a PID-unique temp file and rename
#' @param obj R object to serialize
#' @param target_path destination file path
#' @param compress logical or compression type passed to saveRDS (default FALSE for fast local cache writes)
#' @return invisible(TRUE)
atomicSaveRDS <- function(obj, target_path, compress = FALSE) {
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
#' @return invisible(TRUE)
saveCachedList <- function(cachePath, data, type = "Rdata"){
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


getPreviouslySavedResponse <- function(plot_unique_hash, response_data, check_count){
    tmp_dir <- get_plots_cache_dir()
    tmp_check_count <- 0L
    for (name in names(plot_unique_hash)) {
        hash_val <- plot_unique_hash[[name]]
        if (is.null(hash_val) || !is.character(hash_val) || length(hash_val) != 1L || is.na(hash_val) || !nzchar(hash_val)) {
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

convertSVGtoPNG <- function(tmp_path, dpi = 150, out_path = NULL) {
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

        png_encoded <- as.character(RCurl::base64Encode(readBin(tmp_path_png, "raw", n = png_size), "txt"))
        attributes(png_encoded) <- NULL
        png_encoded
    }, error = function(e) {
        message("==> Error during SVG to PNG conversion: ", e$message)
        NULL
    })

    return(png_data)
}

#' @title pandora_alloc_atomic_svg
#' @description Allocates PID+random-scoped staging (.tmp.) and final SVG/PNG cache paths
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
    tok <- sprintf("%d_%s", Sys.getpid(), paste(sample(c(0:9, letters[1:6]), 8L, replace = TRUE), collapse = ""))
    final_svg <- file.path(cache_dir, paste0(prefix_str, hash_str, "_", tok, ".svg"))
    tmp_svg <- paste0(final_svg, ".tmp.", tok, ".svg")
    final_png <- sub("\\.svg$", ".png", final_svg)
    tmp_png <- paste0(final_png, ".tmp.", tok, ".png")
    list(
        tok = tok,
        final_svg = final_svg,
        tmp_svg = tmp_svg,
        final_png = final_png,
        tmp_png = tmp_png
    )
}

#' @title pandora_commit_atomic_svg
#' @description Optionally converts staged tmp_svg -> tmp_png, promotes tmp_png -> final_png BEFORE
#' promoting tmp_svg -> final_svg, and guarantees cleanup of any leftover .tmp. artifacts on error.
pandora_commit_atomic_svg <- function(paths, convert_png = FALSE, convert_fn = convertSVGtoPNG) {
    if (is.null(paths) || !is.list(paths)) {
        return(list(final_svg = NULL, final_png = NULL, png_b64 = NULL))
    }
    on.exit({
        unlink(c(paths$tmp_svg, paths$tmp_png), force = TRUE)
    }, add = TRUE)

    if (is.null(paths$tmp_svg) || !file.exists(paths$tmp_svg)) {
        return(list(final_svg = NULL, final_png = NULL, png_b64 = NULL))
    }
    svg_sz <- file.info(paths$tmp_svg)$size
    if (is.na(svg_sz) || svg_sz <= 0) {
        return(list(final_svg = NULL, final_png = NULL, png_b64 = NULL))
    }

    committed_png <- NULL
    png_b64 <- NULL
    if (isTRUE(convert_png) && is.function(convert_fn)) {
        png_b64 <- tryCatch({
            fn_args <- names(formals(convert_fn))
            if (!is.null(fn_args) && ("out_path" %in% fn_args || "..." %in% fn_args)) {
                convert_fn(paths$tmp_svg, out_path = paths$tmp_png)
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

    list(
        final_svg = paths$final_svg,
        final_png = committed_png,
        png_b64 = png_b64
    )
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
