is_safe_object_hash <- function(h) {
    if (is.null(h) || !is.character(h) || length(h) != 1L || is.na(h) || !nzchar(h)) {
        return(FALSE)
    }
    if (grepl("\\.\\.", h, fixed = FALSE)) {
        return(FALSE)
    }
    if (!grepl("^[A-Za-z0-9_.-]+$", h)) {
        return(FALSE)
    }
    return(identical(basename(h), h))
}

sanitize_download_filename <- function(fname, default = "datasetExport") {
    if (is.null(fname) || !is.character(fname) || length(fname) != 1L || is.na(fname)) {
        return(default)
    }
    cleaned <- gsub("[^A-Za-z0-9_.-]", "_", basename(fname))
    cleaned <- gsub("^\\.+|\\.+$", "", cleaned)
    if (!nzchar(cleaned)) {
        return(default)
    }
    return(cleaned)
}

pandora_infer_artifact_mime <- function(ext) {
    switch(
        tolower(as.character(ext)[1L]),
        "svg" = "image/svg+xml",
        "png" = "image/png",
        "pdf" = "application/pdf",
        "csv" = "text/csv; charset=utf-8",
        "tsv" = "text/tab-separated-values; charset=utf-8",
        "md" = "text/markdown; charset=utf-8",
        "html" = "text/html; charset=utf-8",
        "bib" = "application/x-bibtex; charset=utf-8",
        "r" = "text/plain; charset=utf-8",
        "json" = "application/json; charset=utf-8",
        "txt" = "text/plain; charset=utf-8",
        "zip" = "application/zip",
        "tar.gz" = "application/gzip",
        "application/octet-stream"
    )
}

pandora_resolve_user_artifact <- function(uid, object_hash, preferred_exts = NULL) {
    uid_int <- suppressWarnings(as.integer(if (!is.null(uid) && length(uid) >= 1L) uid[1L] else NA_integer_))
    if (is.na(uid_int) || uid_int <= 0L || !is_safe_object_hash(object_hash)) {
        return(NULL)
    }
    allowed_exts <- c("csv", "Rdata", "R", "md", "html", "bib", "svg", "png", "pdf", "tsv", "rds", "json", "txt", "zip", "tar.gz")
    if (!is.null(preferred_exts) && length(preferred_exts) > 0L) {
        allowed_exts <- unique(c(intersect(preferred_exts, allowed_exts), allowed_exts))
    }
    max_download_bytes <- 250 * 1024^2

    match_allowed_ext <- function(fname) {
        for (ext in allowed_exts) {
            pat <- paste0("\\.", gsub("\\.", "\\\\.", ext), "$")
            if (grepl(pat, fname, ignore.case = TRUE)) {
                return(ext)
            }
        }
        NULL
    }

    is_valid_regular_file <- function(fp, root_dirs) {
        if (is.null(fp) || !is.character(fp) || length(fp) != 1L || is.na(fp) || !nzchar(fp)) return(FALSE)
        if (!file.exists(fp) || dir.exists(fp)) return(FALSE)
        lnk <- tryCatch(Sys.readlink(fp), error = function(e) NA_character_)
        if (is.na(lnk) || nzchar(lnk)) return(FALSE)
        real_fp <- tryCatch(normalizePath(fp, winslash = "/", mustWork = TRUE), error = function(e) "")
        if (!nzchar(real_fp)) return(FALSE)
        contained <- any(vapply(root_dirs, function(rd) {
            if (is.null(rd) || !nzchar(rd) || !dir.exists(rd)) return(FALSE)
            rd_real <- sub("/+$", "", normalizePath(rd, winslash = "/", mustWork = TRUE))
            startsWith(real_fp, paste0(rd_real, "/"))
        }, logical(1)))
        if (!isTRUE(contained)) return(FALSE)
        sz <- file.info(real_fp)$size
        !is.na(sz) && sz >= 0 && sz <= max_download_bytes
    }

    # 1. Primary authoritative lookup: per-user temp_artifacts registry
    if (exists("pandora_lookup_temp_artifact", mode = "function")) {
        art <- pandora_lookup_temp_artifact(uid_int, object_hash)
        if (is.data.frame(art) && nrow(art) == 1L) {
            fp <- as.character(art$file_path[1L])
            ext_m <- match_allowed_ext(basename(fp))
            roots <- c(
                if (exists("PLOTS_CACHE_DIR", inherits = TRUE)) base::get("PLOTS_CACHE_DIR", inherits = TRUE) else "",
                if (exists("TEMP_DIR", inherits = TRUE)) base::get("TEMP_DIR", inherits = TRUE) else ""
            )
            if (!is.null(ext_m) && is_valid_regular_file(fp, roots)) {
                real_fp <- normalizePath(fp, winslash = "/", mustWork = TRUE)
                mt <- as.character(art$mime_type[1L])
                if (is.na(mt) || !nzchar(mt)) mt <- pandora_infer_artifact_mime(ext_m)
                return(list(path = real_fp, ext = ext_m, mime = mt, registered = TRUE))
            }
        }
    }

    # 2. Controlled fallback: strictly within the caller's uid_<uid> plots cache directory and mtime <= 48h
    user_dir <- sub("/+$", "", normalizePath(get_plots_cache_dir(uid = uid_int), winslash = "/", mustWork = FALSE))
    expected_suffix <- paste0("/uid_", uid_int)
    if (!endsWith(user_dir, expected_suffix) || !dir.exists(user_dir)) {
        return(NULL)
    }
    now_ts <- Sys.time()
    for (ext in allowed_exts) {
        cand <- file.path(user_dir, paste0(object_hash, ".", ext))
        if (is_valid_regular_file(cand, c(user_dir))) {
            real_cand <- normalizePath(cand, winslash = "/", mustWork = TRUE)
            fi <- file.info(real_cand)
            age_sec <- suppressWarnings(as.numeric(difftime(now_ts, fi$mtime, units = "secs")))
            if (is.finite(age_sec) && age_sec <= 172800) {
                return(list(path = real_cand, ext = ext, mime = pandora_infer_artifact_mime(ext), registered = FALSE))
            }
        }
    }
    NULL
}

# If the URL gets called the browser will automatically download the file.
#' @serializer contentType list(type="application/octet-stream")
#' @post /plots/general/downloadSavedObject
pandora$handle$plots$general$downloadSavedObject <- expression(
    function(req, res, ...){
        on.exit(options(pandora.current_uid = NULL), add = TRUE)
        if (!pandora_require_auth(req, res)) {
            res$setHeader("Content-Type", "text/plain; charset=utf-8")
            return("Authentication required")
        }
        args <- as.list(match.call())

        objectHash <- NULL
        if ("objectHash" %in% names(args)) {
            objectHash <- as.character(args$objectHash)[1L]
        }

        downloadFilename <- "datasetExport"
        if ("downloadFilename" %in% names(args)) {
            downloadFilename <- sanitize_download_filename(as.character(args$downloadFilename)[1L])
        }

        if (!is_safe_object_hash(objectHash)) {
            res$status <- 400L
            res$setHeader("Content-Type", "text/plain; charset=utf-8")
            return("Invalid objectHash")
        }

        resolved <- pandora_resolve_user_artifact(req$uid, objectHash)
        if (!is.null(resolved)) {
            ext <- resolved$ext
            base_dl <- sub(paste0("\\.", gsub("\\.", "\\\\.", ext), "$"), "", downloadFilename, ignore.case = TRUE)
            base_dl <- sanitize_download_filename(base_dl, default = "datasetExport")
            res$setHeader("Content-Disposition", paste0("attachment; filename=\"", base_dl, ".", ext, "\""))
            res$setHeader("X-Content-Type-Options", "nosniff")
            res$setHeader("Cache-Control", "private, no-store")
            fsize <- file.info(resolved$path)$size
            return(readBin(resolved$path, "raw", n = fsize))
        }

        res$status <- 404L
        res$setHeader("Content-Type", "text/plain; charset=utf-8")
        return("File not found")
    }
)


# Prepare authenticated artifact token metadata (never leaks absolute server filesystem paths)
#' @get /plots/general/getObjectFilePath
pandora$handle$plots$general$getObjectFilePath <- expression(
    function(req, res, ...){
        if (!pandora_require_auth(req, res)) {
            return(list(success = FALSE, message = "Authentication required"))
        }
        args <- as.list(match.call())

        objectHash <- NULL
        if ("objectHash" %in% names(args)) {
            objectHash <- as.character(args$objectHash)[1L]
        }

        if (!is_safe_object_hash(objectHash)) {
            res$status <- 400L
            return(list(success = FALSE, message = "Invalid objectHash"))
        }

        resolved <- pandora_resolve_user_artifact(req$uid, objectHash, preferred_exts = c("csv"))
        if (!is.null(resolved)) {
            if (!isTRUE(resolved$registered) && exists("pandora_register_temp_artifact", mode = "function")) {
                invisible(pandora_register_temp_artifact(req$uid, resolved$path, mime_type = resolved$mime, object_hash = objectHash))
            }
            return(list(
                success = TRUE,
                message = list(
                    objectHash = objectHash,
                    artifactToken = objectHash,
                    fileName = basename(resolved$path),
                    fileSize = as.numeric(file.info(resolved$path)$size)
                )
            ))
        }

        res$status <- 404L
        return(list(success = FALSE, message = FALSE))
    }
)
