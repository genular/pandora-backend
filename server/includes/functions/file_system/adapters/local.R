pandora_local_resolve_safe_path <- function(rel_path, must_exist = FALSE) {
    root_raw <- tryCatch(pandoraConfig$storage$local$data_path, error = function(e) NULL)
    if (is.null(root_raw) || !is.character(root_raw) || length(root_raw) != 1L || is.na(root_raw) || !nzchar(trimws(root_raw))) {
        stop("Local storage data_path is not configured")
    }
    if (!dir.exists(root_raw)) {
        stop("Local storage data_path does not exist")
    }
    root_real <- sub("/+$", "", normalizePath(root_raw, winslash = "/", mustWork = TRUE))
    root_prefix <- paste0(root_real, "/")

    if (is.null(rel_path) || !is.character(rel_path) || length(rel_path) != 1L || is.na(rel_path) || !nzchar(rel_path)) {
        stop("Invalid empty storage path")
    }
    if (grepl("[[:cntrl:]]", rel_path, perl = TRUE) || grepl("\\", rel_path, fixed = TRUE) || startsWith(rel_path, "/")) {
        stop("Disallowed characters or absolute storage path")
    }
    raw_segs <- strsplit(rel_path, "/", fixed = TRUE)[[1L]]
    raw_segs <- raw_segs[nzchar(raw_segs)]
    if (length(raw_segs) == 0L || any(raw_segs %in% c(".", ".."))) {
        stop("Path traversal segment rejected")
    }

    candidate <- do.call(file.path, c(list(root_real), as.list(raw_segs)))
    # Reject dangling or direct symlinks escaping root
    cand_lnk <- tryCatch(Sys.readlink(candidate), error = function(e) "")
    if (!is.na(cand_lnk) && nzchar(cand_lnk)) {
        if (!file.exists(candidate)) {
            stop("Dangling symlink rejected in storage path")
        }
        cand_real <- normalizePath(candidate, winslash = "/", mustWork = TRUE)
        if (!startsWith(cand_real, root_prefix)) {
            stop("Symlink target escapes storage root")
        }
        return(cand_real)
    }

    # Walk existing ancestors to canonicalize symlinks even when target does not yet exist
    anc <- candidate
    tail_segs <- character(0)
    while (!file.exists(anc) && !dir.exists(anc)) {
        parent_anc <- dirname(anc)
        if (identical(parent_anc, anc)) {
            stop("Unable to resolve storage ancestor path")
        }
        anc_lnk <- tryCatch(Sys.readlink(anc), error = function(e) "")
        if (!is.na(anc_lnk) && nzchar(anc_lnk)) {
            stop("Dangling symlink ancestor rejected in storage path")
        }
        tail_segs <- c(basename(anc), tail_segs)
        anc <- parent_anc
    }
    anc_real <- sub("/+$", "", normalizePath(anc, winslash = "/", mustWork = TRUE))
    if (!identical(anc_real, root_real) && !startsWith(anc_real, root_prefix)) {
        stop("Resolved storage path escapes root directory")
    }
    if (length(tail_segs) > 0L) {
        resolved <- do.call(file.path, c(list(anc_real), as.list(tail_segs)))
    } else {
        resolved <- anc_real
    }
    resolved_norm <- normalizePath(resolved, winslash = "/", mustWork = FALSE)
    if (!startsWith(resolved_norm, root_prefix)) {
        stop("Normalized storage path escapes root directory")
    }
    if (isTRUE(must_exist) && !file.exists(resolved_norm)) {
        return(NULL)
    }
    resolved_norm
}

#' @title  downloadFile
#' @description Download / copy file from one path to another
#' @param file_path_from Relative path inside local storage root
#' @param file_path_to Full path to local file location. (Where to save it)
#' @return string or FALSE on rejection
downloadFile <- function(file_path_from, file_path_to){
    src_safe <- tryCatch(pandora_local_resolve_safe_path(file_path_from, must_exist = TRUE), error = function(e) NULL)
    if (is.null(src_safe) || dir.exists(src_safe)) {
        return(FALSE)
    }
    file_path_from_basedir <- dirname(file_path_to)
    create_directory(file_path_from_basedir)

    # copy the files to the new folder
    ok <- isTRUE(file.copy(src_safe, file_path_to, overwrite = TRUE))
    if (!ok) {
        if (file.exists(file_path_to)) invisible(unlink(file_path_to))
        return(FALSE)
    }
    invisible(try(suppressWarnings(Sys.chmod(file_path_to, mode = "0660", use_umask = FALSE)), silent = TRUE))
    return(file_path_to)
}

#' @title  checkFileExists
#' @description Checks if file on the path exist or not
#' @param file_path
#' @return boolean
checkFileExists <- function(file_path){
    safe_path <- tryCatch(pandora_local_resolve_safe_path(file_path, must_exist = TRUE), error = function(e) NULL)
    !is.null(safe_path) && file.exists(safe_path)
}


#' @title  uploadFile
#' @description Saves / Uploads file from one location to another
#' @param user_id
#' @param file_from Full path to the local file-system file
#' @param upload_directory example: "analysis/",serverData$queueID,"/",resampleID
#' @return string
uploadFile <- function(user_id, file_from, upload_directory, retry_count = 0){
    uid_int <- suppressWarnings(as.integer(user_id)[1L])
    if (is.na(uid_int) || uid_int <= 0L) {
        stop("uploadFile: invalid user_id")
    }
    if (is.null(file_from) || !is.character(file_from) || length(file_from) != 1L || !file.exists(file_from) || dir.exists(file_from)) {
        stop("uploadFile: source file does not exist")
    }
    src_lnk <- tryCatch(Sys.readlink(file_from), error = function(e) NA_character_)
    if (is.na(src_lnk) || nzchar(src_lnk)) {
        stop("uploadFile: source file must not be a symlink")
    }
    filename <- basename(file_from)
    upload_dir_clean <- gsub("^/+|/+$", "", as.character(upload_directory)[1L])
    file_to <- paste0("users/", uid_int, "/", upload_dir_clean, "/", filename)

    exists <- checkFileExists(file_to)
    if (isTRUE(exists)) {
        uniqueID <- paste0(format(Sys.time(), "%Y%m%d%H%M%OS6"), "_", Sys.getpid(), "_", sample.int(1e6, 1))
        uniqueIDHash <- substr(tolower(digest::digest(paste0(filename, "_", uniqueID), algo = "sha256", serialize = FALSE)), 1L, 16L)
        file_to <- paste0("users/", uid_int, "/", upload_dir_clean, "/", uniqueIDHash, "_", filename)
    }

    local_file_to <- pandora_local_resolve_safe_path(file_to, must_exist = FALSE)
    local_file_basedir <- dirname(local_file_to)
    create_directory(local_file_basedir)

    tmp_file_to <- paste0(local_file_to, ".tmp.", Sys.getpid(), ".", sample.int(1e9, 1L))
    on.exit({
        if (file.exists(tmp_file_to)) invisible(unlink(tmp_file_to))
    }, add = TRUE)
    copied <- isTRUE(file.copy(file_from, tmp_file_to, overwrite = TRUE))
    if (!copied || !file.exists(tmp_file_to)) {
        stop(paste0("uploadFile: failed to copy artifact to staging path: ", tmp_file_to))
    }
    invisible(try(suppressWarnings(Sys.chmod(tmp_file_to, mode = "0660", use_umask = FALSE)), silent = TRUE))
    if (!isTRUE(file.rename(tmp_file_to, local_file_to))) {
        stop(paste0("uploadFile: failed to atomically move artifact into place: ", local_file_to))
    }

    return(file_to)
}
