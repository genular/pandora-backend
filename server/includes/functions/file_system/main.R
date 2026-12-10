#' @title  initilizeDatasetDirectory
#' @description Initialize local directories needed for temporary file saving
#' @param dataset dataset object
#' @return string
initilizeDatasetDirectory <- function(dataset){
    JOB_DIR <- paste0(TEMP_DIR,"/cron_data/",dataset$userID,"/",dataset$queueID,"/",dataset$resampleID)
  
    output_directories  = c('folds', 'models', 'data')
    for (output_dir in output_directories) {
        full_path <- file.path(JOB_DIR, output_dir)
        create_directory(full_path)
    }

    return (JOB_DIR)
}

#' @title pandora_safe_untar
#' @description Inspects and extracts a tar / tar.gz archive defensively into a fresh private directory
#' @param archive_path Local archive file path
#' @param dest_dir Target extraction directory (created fresh)
#' @param max_bytes Maximum cumulative uncompressed byte budget (default 2 GiB)
#' @param max_files Maximum total entries permitted in archive (default 500)
#' @return invisible(TRUE) on success (stops on violation)
pandora_safe_untar <- function(archive_path, dest_dir, max_bytes = 2 * 1024^3, max_files = 500L) {
    if (is.null(archive_path) || !is.character(archive_path) || length(archive_path) != 1L || is.na(archive_path) || !file.exists(archive_path) || dir.exists(archive_path)) {
        stop("pandora_safe_untar: archive does not exist or is not a regular file")
    }
    arch_lnk <- tryCatch(Sys.readlink(archive_path), error = function(e) NA_character_)
    if (is.na(arch_lnk) || nzchar(arch_lnk)) {
        stop("pandora_safe_untar: archive path must not be a symlink")
    }
    tar_bin <- which_cmd("tar")
    if (!nzchar(tar_bin)) {
        stop("pandora_safe_untar: tar executable not found")
    }

    listing <- suppressWarnings(system2(tar_bin, c("-tvf", shQuote(archive_path)), stdout = TRUE, stderr = TRUE))
    list_status <- attr(listing, "status")
    if (!is.null(list_status) && !identical(as.integer(list_status), 0L)) {
        stop("pandora_safe_untar: failed to inspect archive contents")
    }
    listing <- listing[nzchar(listing)]
    if (length(listing) == 0L) {
        stop("pandora_safe_untar: archive is empty")
    }
    if (length(listing) > as.integer(max_files)) {
        stop(sprintf("pandora_safe_untar: archive exceeds max_files limit (%d > %d)", length(listing), as.integer(max_files)))
    }

    entry_pat <- "^([a-zA-Z-])([rwxstST-]{9}[.+@]?)\\s+\\S+\\s+([0-9]+)\\s+\\S+\\s+\\S+\\s+(.+)$"
    total_bytes <- 0
    for (ln in listing) {
        m <- regexec(entry_pat, ln, perl = TRUE)
        parts <- regmatches(ln, m)[[1L]]
        if (length(parts) != 5L) {
            stop("pandora_safe_untar: rejected unparseable or special tar entry")
        }
        ftype <- parts[2L]
        sz <- suppressWarnings(as.numeric(parts[4L]))
        entry_name <- parts[5L]
        if (!(ftype %in% c("-", "d"))) {
            stop(sprintf("pandora_safe_untar: disallowed tar entry type '%s'", ftype))
        }
        if (is.na(sz) || !is.finite(sz) || sz < 0) {
            stop("pandora_safe_untar: invalid tar entry size")
        }
        total_bytes <- total_bytes + sz
        if (total_bytes > as.numeric(max_bytes)) {
            stop("pandora_safe_untar: cumulative uncompressed size exceeds limit")
        }
        if (grepl("[[:cntrl:]]", entry_name, perl = TRUE) || grepl("\\", entry_name, fixed = TRUE) || startsWith(entry_name, "/")) {
            stop("pandora_safe_untar: unsafe path characters or absolute path in tar archive")
        }
        segs <- strsplit(entry_name, "/", fixed = TRUE)[[1L]]
        if (any(segs == "..")) {
            stop("pandora_safe_untar: path traversal component '..' detected in tar archive")
        }
    }

    if (dir.exists(dest_dir)) {
        unlink(dest_dir, recursive = TRUE, force = TRUE)
    }
    dir.create(dest_dir, recursive = TRUE, showWarnings = FALSE, mode = "0700")
    invisible(tryCatch(suppressWarnings(Sys.chmod(dest_dir, mode = "0700", use_umask = FALSE)), error = function(e) NULL))
    dest_lnk <- tryCatch(Sys.readlink(dest_dir), error = function(e) NA_character_)
    if (!dir.exists(dest_dir) || is.na(dest_lnk) || nzchar(dest_lnk)) {
        stop("pandora_safe_untar: failed to create safe extraction directory")
    }

    ext_out <- suppressWarnings(system2(
        tar_bin,
        c("-xf", shQuote(archive_path), "-C", shQuote(dest_dir), "--no-same-owner", "--no-same-permissions", "--no-overwrite-dir"),
        stdout = TRUE,
        stderr = TRUE
    ))
    ext_status <- attr(ext_out, "status")
    if (!is.null(ext_status) && !identical(as.integer(ext_status), 0L)) {
        unlink(dest_dir, recursive = TRUE, force = TRUE)
        stop("pandora_safe_untar: tar extraction failed")
    }

    root_real <- sub("/+$", "", normalizePath(dest_dir, winslash = "/", mustWork = TRUE))
    root_prefix <- paste0(root_real, "/")
    extracted <- list.files(dest_dir, all.files = TRUE, no.. = TRUE, full.names = TRUE, recursive = TRUE, include.dirs = TRUE)
    for (f in extracted) {
        lnk <- tryCatch(Sys.readlink(f), error = function(e) NA_character_)
        if (is.na(lnk) || nzchar(lnk)) {
            unlink(dest_dir, recursive = TRUE, force = TRUE)
            stop("pandora_safe_untar: extracted entry is a symlink")
        }
        f_real <- tryCatch(normalizePath(f, winslash = "/", mustWork = TRUE), error = function(e) "")
        if (!nzchar(f_real) || !startsWith(f_real, root_prefix)) {
            unlink(dest_dir, recursive = TRUE, force = TRUE)
            stop("pandora_safe_untar: extracted entry escapes destination directory")
        }
    }
    invisible(TRUE)
}

#' @title  downloadDataset
#' @description Downloads remote tar.gz file, safely extracts it into a uid-scoped hashed cache path, and returns local path
#' @param file_from users_files.file_path => "4/uploads/8d6468cae76877133d404b8ea0c68bcd.tar.gz"
#' @param useCache
#' @param uid Optional numeric owner uid (defaults to getOption("pandora.current_uid"))
#' @return string Path to the local file or FALSE if file doesn't exists
downloadDataset <- function(file_from, useCache = TRUE, uid = NULL) {
    if (is.null(file_from) || length(file_from) != 1 || is.na(file_from) || !nzchar(as.character(file_from))) {
        cat("===> ERROR: Invalid or empty remote file path passed to downloadDataset\r\n")
        return(FALSE)
    }
    remote_path <- as.character(file_from)
    if (grepl("[[:cntrl:]]", remote_path, perl = TRUE) || grepl("\\", remote_path, fixed = TRUE) || startsWith(remote_path, "/")) {
        cat("===> ERROR: Rejected unsafe remote file path in downloadDataset\r\n")
        return(FALSE)
    }
    if (any(strsplit(remote_path, "/", fixed = TRUE)[[1L]] == "..")) {
        cat("===> ERROR: Rejected traversal remote file path in downloadDataset\r\n")
        return(FALSE)
    }
    base_name <- basename(remote_path)
    if (!nzchar(base_name) || base_name %in% c(".", "..")) {
        cat("===> ERROR: Invalid remote basename in downloadDataset\r\n")
        return(FALSE)
    }

    eff_uid <- if (!is.null(uid)) uid else getOption("pandora.current_uid", NULL)
    uid_int <- if (!is.null(eff_uid) && length(eff_uid) >= 1L) suppressWarnings(as.integer(eff_uid[1L])) else NA_integer_
    owner_bucket <- if (!is.na(uid_int) && uid_int > 0L) paste0("uid_", uid_int) else "shared"
    path_digest <- tolower(digest::digest(remote_path, algo = "sha256", serialize = FALSE))

    ## Location to private uid-scoped temporary directory where downloaded files are cached
    temp_directory <- file.path(TEMP_DIR, "downloads", owner_bucket, path_digest)
    ## Path to the downloaded file
    file_to <- file.path(temp_directory, base_name)
    ## Path to the local extracted file
    file_path_local <- base::gsub(".tar.gz", "", file_to, fixed = TRUE)
    ## Extract the directory part of the file path
    dir_path <- dirname(file_path_local)
    ## Extract the file name without path, and remove part before the last underscore
    file_name_dup <- sub(".*_", "", basename(file_path_local))
    ## Reconstruct the full path with the modified file name
    file_path_local_dup <- file.path(dir_path, file_name_dup)

    if (useCache) {
        if (file.exists(file_path_local)) {
            return(file_path_local)
        }
        if (file.exists(file_path_local_dup)) {
            return(file_path_local_dup)
        }
    }

    if (requireNamespace("filelock", quietly = TRUE)) {
        dl_locks_dir <- file.path(TEMP_DIR, "locks")
        if (exists("pandora_ensure_private_dir", mode = "function")) {
            pandora_ensure_private_dir(dl_locks_dir, mode = "2770", fallback_mode = "0770")
        } else if (!dir.exists(dl_locks_dir)) {
            create_directory(dl_locks_dir)
        }
        safe_owner_bucket <- gsub("[^A-Za-z0-9_.-]", "_", as.character(owner_bucket)[1L])
        dl_lock_path <- file.path(dl_locks_dir, paste0("dl_", safe_owner_bucket, "_", path_digest, ".lock"))
        dl_lock <- tryCatch(filelock::lock(dl_lock_path, timeout = 60000L), error = function(e) NULL)
        if (!is.null(dl_lock)) {
            invisible(try(suppressWarnings(Sys.chmod(dl_lock_path, mode = "0660", use_umask = FALSE)), silent = TRUE))
            on.exit(try(filelock::unlock(dl_lock), silent = TRUE), add = TRUE)
        }
        if (useCache) {
            if (file.exists(file_path_local)) {
                return(file_path_local)
            }
            if (file.exists(file_path_local_dup)) {
                return(file_path_local_dup)
            }
        }
    }

    ## Check if file exists in local or S3 compatible object storage
    if (!checkFileExists(remote_path)) {
        cat("===> ERROR: Cannot locate remote file\r\n")
        return(FALSE)  # Exit function if the file does not exist remotely
    }

    create_directory(temp_directory)
    extract_root <- file.path(TEMP_DIR, "extract")
    create_directory(extract_root)

    ## Download requested file to a PID+random-suffixed archive so concurrent workers
    ## downloading the same dataset never overwrite or unlink each other's tarball.
    rand_suffix <- sample.int(1e6, 1)
    stage_token <- paste0(path_digest, ".pid", Sys.getpid(), ".", rand_suffix)
    archive_tmp <- file.path(extract_root, paste0(stage_token, ".tar.gz"))
    stage_dir <- file.path(extract_root, paste0(stage_token, ".dir"))
    cleanup_archive <- TRUE
    on.exit({
        if (isTRUE(cleanup_archive) && file.exists(archive_tmp)) invisible(unlink(archive_tmp))
        if (dir.exists(stage_dir)) invisible(unlink(stage_dir, recursive = TRUE))
    }, add = TRUE)

    if (base::exists("WORKING_MODE", inherits = TRUE) &&
        identical(base::get("WORKING_MODE", inherits = TRUE), "local") &&
        base::exists("pandora_local_resolve_safe_path", mode = "function")) {
        src_safe <- tryCatch(pandora_local_resolve_safe_path(remote_path, must_exist = TRUE), error = function(e) NULL)
        if (!is.null(src_safe) && file.exists(src_safe) && !dir.exists(src_safe)) {
            lnk <- tryCatch(Sys.readlink(src_safe), error = function(e) NA_character_)
            if (!is.na(lnk) && !nzchar(lnk)) {
                cleanup_archive <- FALSE
                archive_tmp <- src_safe
            }
        }
    }

    if (isTRUE(cleanup_archive)) {
        downloadFile(remote_path, archive_tmp)
        if (!file.exists(archive_tmp)) {
            Sys.sleep(1)
        }
    }

    if (!file.exists(archive_tmp)) {
        cat("===> ERROR: Cannot locate downloaded gzipped file\r\n")
        return(FALSE)
    }

    ## If another worker completed extraction while we were downloading, reuse it safely
    if (useCache) {
        if (file.exists(file_path_local)) {
            return(file_path_local)
        }
        if (file.exists(file_path_local_dup)) {
            return(file_path_local_dup)
        }
    }

    ## Inspect and extract safely into a worker-unique staging directory and atomically rename into place
    untar_ok <- tryCatch({
        pandora_safe_untar(archive_tmp, stage_dir)
        TRUE
    }, error = function(e) {
        cat("===> ERROR: Unsafe or invalid archive rejected: ", conditionMessage(e), "\r\n", sep = "")
        FALSE
    })
    if (isTRUE(cleanup_archive) && file.exists(archive_tmp)) {
        invisible(file.remove(archive_tmp))  # Remove the tar file after extraction
    }
    if (!isTRUE(untar_ok)) {
        return(FALSE)
    }

    extracted_entries <- list.files(stage_dir, all.files = TRUE, no.. = TRUE, full.names = FALSE)
    dest_real_prefix <- paste0(sub("/+$", "", normalizePath(temp_directory, winslash = "/", mustWork = TRUE)), "/")
    for (entry in extracted_entries) {
        src_path <- file.path(stage_dir, entry)
        dst_path <- file.path(temp_directory, entry)
        if (!startsWith(normalizePath(dst_path, winslash = "/", mustWork = FALSE), dest_real_prefix)) {
            next
        }
        if (isTRUE(useCache) && file.exists(dst_path)) {
            next
        }
        if (dir.exists(src_path) && dir.exists(dst_path)) {
            sub_files <- list.files(src_path, all.files = TRUE, no.. = TRUE, recursive = TRUE)
            for (sf in sub_files) {
                sf_src <- file.path(src_path, sf)
                sf_dst <- file.path(dst_path, sf)
                if (!startsWith(normalizePath(sf_dst, winslash = "/", mustWork = FALSE), dest_real_prefix)) next
                if (isTRUE(useCache) && file.exists(sf_dst)) next
                create_directory(dirname(sf_dst))
                invisible(try(suppressWarnings(Sys.chmod(sf_src, mode = "0660", use_umask = FALSE)), silent = TRUE))
                if (!isTRUE(file.rename(sf_src, sf_dst))) {
                    invisible(file.copy(sf_src, sf_dst, overwrite = !isTRUE(useCache)))
                }
                invisible(try(suppressWarnings(Sys.chmod(sf_dst, mode = "0660", use_umask = FALSE)), silent = TRUE))
            }
        } else {
            if (!dir.exists(src_path)) {
                invisible(try(suppressWarnings(Sys.chmod(src_path, mode = "0660", use_umask = FALSE)), silent = TRUE))
            }
            if (!isTRUE(file.rename(src_path, dst_path))) {
                if (dir.exists(src_path)) {
                    create_directory(dst_path)
                    invisible(file.copy(list.files(src_path, full.names = TRUE, all.files = TRUE, no.. = TRUE), dst_path, recursive = TRUE, overwrite = !isTRUE(useCache)))
                } else {
                    invisible(file.copy(src_path, dst_path, overwrite = !isTRUE(useCache)))
                }
            }
            if (!dir.exists(dst_path)) {
                invisible(try(suppressWarnings(Sys.chmod(dst_path, mode = "0660", use_umask = FALSE)), silent = TRUE))
            }
        }
    }

    ## Check for extracted files existence
    if (file.exists(file_path_local)) {
        return(file_path_local)
    }
    if (file.exists(file_path_local_dup)) {
        return(file_path_local_dup)
    }

    cat("===> ERROR: Cannot locate extracted dataset file in cache directory\r\n")
    return(FALSE)
}


#' @title  compressPath
#' @description Compresses file in .tar.gz format and return paths
#' @param filepath_local
#' @return gzipped_path
compressPath <- function(filepath_local){
    ## Rename file to MD5 hash of its filename
    filename <- digest::digest(basename(filepath_local), algo="md5", serialize=F)
    renamed_path = paste0(dirname(filepath_local) , "/" , filename)
    gzipped_path <- paste0(renamed_path, ".tar.gz")

    file.rename(filepath_local, renamed_path)

    tar_bin <- unname(Sys.which("tar"))
    if (!nzchar(tar_bin)) {
        tar_bin <- which_cmd("tar")
    }
    try(suppressWarnings(system2(
        tar_bin,
        c("-zcf", shQuote(gzipped_path), "-C", shQuote(dirname(renamed_path)), shQuote(basename(renamed_path))),
        wait = TRUE
    )), silent = TRUE)

    if(!file.exists(gzipped_path)){
        cat(paste0("===> ERROR: compressPath archive does not exists: ",filepath_local," => ",gzipped_path," \r\n"))
        gzipped_path <- FALSE
    }

    return (list(gzipped_path=gzipped_path, renamed_path=renamed_path))
}


saveAndUploadObject <- function(saveObject, userID, saveToPath, uploadToPath, saveObjectType, remove = TRUE){

    saveDataPaths = list(path_initial = "", renamed_path = "", gzipped_path = "", file_path = "")
    saveDataPaths$path_initial <- saveToPath

    if(saveObjectType == "RData"){
        cat(paste0("===> INFO: Saving object as Rdata file to: ",saveDataPaths$path_initial," \r\n"))
        save(saveObject, file = saveDataPaths$path_initial, compress = FALSE)
    }else{
        cat(paste0("===> INFO: Saving object as csv file to: ",saveDataPaths$path_initial," \r\n"))
        data.table::fwrite(saveObject, file = saveDataPaths$path_initial, showProgress = TRUE)
    }

    path_details = compressPath(saveDataPaths$path_initial)
    
    saveDataPaths$renamed_path = path_details$renamed_path
    saveDataPaths$gzipped_path = path_details$gzipped_path

    saveDataPaths$file_path = uploadFile(userID, saveDataPaths$gzipped_path, uploadToPath)
    
    if(remove == TRUE){
        if(file.exists(saveDataPaths$renamed_path)){ file.remove(saveDataPaths$renamed_path) }
        if(file.exists(saveDataPaths$gzipped_path)){ file.remove(saveDataPaths$gzipped_path) }
    }


    return(saveDataPaths)
}
