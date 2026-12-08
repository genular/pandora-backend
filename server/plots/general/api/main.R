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

# If the URL gets called the browser will automatically download the file.
#' @serializer contentType list(type="application/octet-stream")
#' @post /plots/general/downloadSavedObject
pandora$handle$plots$general$downloadSavedObject <- expression(
    function(req, res, ...){
        args <- as.list(match.call())

        objectHash <- NULL
        if("objectHash" %in% names(args)){
            objectHash <- as.character(args$objectHash)
        }

        downloadFilename <- "datasetExport"
        if("downloadFilename" %in% names(args)){
            downloadFilename <- sanitize_download_filename(as.character(args$downloadFilename))
        }
        
        if(is_safe_object_hash(objectHash)){
            base_dir <- normalizePath(get_plots_cache_dir(), winslash = "/", mustWork = FALSE)
            fallback_dir <- normalizePath(tempdir(check = FALSE), winslash = "/", mustWork = FALSE)
            search_dirs <- unique(c(base_dir, fallback_dir))

            for (cur_dir in search_dirs) {
                ## .Rdata
                tmp_path <- file.path(cur_dir, paste0(objectHash, ".Rdata"))
                print(paste0("Download data from temp path: ", tmp_path, "\r\n"))

                if(file.exists(tmp_path) && startsWith(normalizePath(tmp_path, winslash = "/", mustWork = FALSE), paste0(cur_dir, "/"))){
                    res$setHeader("Content-Disposition", paste0("attachment; filename=\"", downloadFilename, ".Rdata\""))
                    return(readBin(tmp_path, "raw", n = file.info(tmp_path)$size))
                }

                ## .csv
                tmp_path <- file.path(cur_dir, paste0(objectHash, ".csv"))
                print(paste0("Download data from temp path: ", tmp_path, "\r\n"))

                if(file.exists(tmp_path) && startsWith(normalizePath(tmp_path, winslash = "/", mustWork = FALSE), paste0(cur_dir, "/"))){
                    res$setHeader("Content-Disposition", paste0("attachment; filename=\"", downloadFilename, ".csv\""))
                    return(readBin(tmp_path, "raw", n = file.info(tmp_path)$size))
                }
            }
        } else if (!is.null(objectHash) && nzchar(objectHash[1])) {
            res$status <- 400L
            return("Invalid objectHash")
        }
        res$status <- 404L
        return("File not found")
    }
)


# Get existing file path from temp folder
#' @get /plots/general/getObjectFilePath
pandora$handle$plots$general$getObjectFilePath <- expression(
    function(req, res, ...){
        args <- as.list(match.call())

        status <- FALSE
        message <- FALSE

        objectHash <- NULL
        if("objectHash" %in% names(args)){
            objectHash <- as.character(args$objectHash)
        }

        if(is_safe_object_hash(objectHash)){
            base_dir <- normalizePath(get_plots_cache_dir(), winslash = "/", mustWork = FALSE)
            fallback_dir <- normalizePath(tempdir(check = FALSE), winslash = "/", mustWork = FALSE)
            search_dirs <- unique(c(base_dir, fallback_dir))

            for (cur_dir in search_dirs) {
                ## .csv
                tmp_path <- file.path(cur_dir, paste0(objectHash, ".csv"))
                print(paste0("Download data from temp path: ", tmp_path, "\r\n"))
                
                if(file.exists(tmp_path) && startsWith(normalizePath(tmp_path, winslash = "/", mustWork = FALSE), paste0(cur_dir, "/"))){
                    status <- TRUE
                    message <- tmp_path
                    break
                }
            }
        }

        return (list(success = status, message = message))
    }
)
