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

#' @title loadRObject
#' @description Load R data file object that is saved using R "save" function
#' Create a new environment, load the .rda file into that environment, and retrieve object
#' @param file_path
#' @return object
loadRObject <- function(file_path, verbose = FALSE)
{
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
    return(env[[first_obj_name]])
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
#' @return invisible(TRUE)
atomicSaveRDS <- function(obj, target_path) {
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

    saveRDS(obj, file = tmp)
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
        save(data, file = tmp)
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
    width <- getOption("width")
    digits <- getOption("digits")

    options(width = 500)
    options(digits = 10)

    text_output <- R.utils::captureOutput(print(inputData, width = 500, digits = 10))
    text_output <- paste(text_output, collapse="\n")
    text_output <- toString(RCurl::base64Encode(text_output, "txt"))

    options(width = width)
    options(digits = digits)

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
                loaded_obj <- suppressWarnings(loadRObject(cachedFile))
                if (is.null(loaded_obj)) {
                    loaded_obj <- tryCatch(readRDS(cachedFile), error = function(e) NULL)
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

convertSVGtoPNG <- function(tmp_path, dpi = 150) {
    if (is.null(tmp_path) || isFALSE(tmp_path) || is.na(tmp_path) || !file.exists(tmp_path)) {
        return(NULL)
    }
    tmp_path_png <- sub("\\.svg$", ".png", tmp_path, ignore.case = TRUE)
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
#' @description Load dataset CSV file from filesystem
#' @param selectedFilePath string
#' @param header boolean
#' @param sep string
#' @param stringsAsFactors boolean
#' @param data.table boolean
#' @param retype boolean
#' @return dataframe
loadDataFromFileSystem <- function(selectedFilePath, header = T, sep = ',', stringsAsFactors = FALSE, data.table = FALSE, retype = TRUE){

    dataset <- data.table::fread(selectedFilePath, header = header, sep = sep, na.strings = PANDORA_NA_STRINGS, stringsAsFactors = stringsAsFactors, 
        data.table = data.table)
    
    # remove any extra spaces in character column values
    dataset <- dataset %>% dplyr::mutate(across(where(is.character), stringr::str_trim))

    # auto-detect column types
    if(retype == TRUE){
        dataset <- dataset %>% hablar::retype()
        dataset <- convert_to_numeric(dataset)
    }

    return(dataset)
}

#' @title convert_to_numeric
#' @description Computes the percentage of non-missing values that parse cleanly as numeric (`num_perc`).
#' If `num_perc >= threshold` (default 0.85), converts character columns to numeric without destroying
#' mixed categorical columns.
convert_to_numeric <- function(data, threshold = 0.85, excludeColumns = character(0)) {
    # Validate input
    if (!is.data.frame(data)) {
        print(paste0("=====> ERROR: The input 'data' must be a dataframe."))
        return(data)
    }
    if (nrow(data) == 0 || ncol(data) == 0) {
        return(data)
    }

    missing_tokens <- unique(c(tolower(PANDORA_NA_STRINGS), "."))

    # Loop over columns
    for (col in names(data)) {
        if (col %in% excludeColumns) {
            next
        }
        col_vals <- data[[col]]
        # Only attempt conversion on character columns (do not coerce numeric, logical, Date, POSIXt, etc.)
        if (is.character(col_vals)) {
            trimmed <- trimws(col_vals)
            non_missing_mask <- !is.na(trimmed) & !(tolower(trimmed) %in% missing_tokens)
            non_missing_count <- sum(non_missing_mask)
            if (non_missing_count == 0) {
                next
            }
            numeric_non_missing <- suppressWarnings(as.numeric(trimmed[non_missing_mask]))
            num_count <- sum(!is.na(numeric_non_missing))
            num_perc <- num_count / non_missing_count

            if (is.finite(num_perc) && num_perc >= threshold) {
                cat("=====> INFO: Converting column '", col, "' to numeric. Non-missing numeric percentage: ", round(num_perc * 100, 2), "%\n", sep = "")
                out_vec <- rep(NA_real_, length(col_vals))
                out_vec[non_missing_mask] <- numeric_non_missing
                data[[col]] <- out_vec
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
