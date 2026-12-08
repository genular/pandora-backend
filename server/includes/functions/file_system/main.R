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

#' @title  downloadDataset
#' @description Downloads remote tar.gz file extract it and return path
#' @param file_from users_files.file_path => "4/uploads/8d6468cae76877133d404b8ea0c68bcd.tar.gz"
#' @param useCache
#' @return string Path to the local file or FALSE if file doesn't exists
downloadDataset <- function(file_from, useCache = TRUE) {
    if (is.null(file_from) || length(file_from) != 1 || is.na(file_from) || !nzchar(as.character(file_from))) {
        cat("===> ERROR: Invalid or empty remote file path passed to downloadDataset\r\n")
        return(FALSE)
    }
    ## Location to temporary directory where to download files
    temp_directory <- paste0(TEMP_DIR, "/downloads")
    ## Path to the downloaded file
    file_to <- paste0(temp_directory, "/", basename(file_from))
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

    ## Check if file exists in S3 compatible object storage
    if (!checkFileExists(file_from)) {
        cat(paste0("===> ERROR: Cannot locate remote file: ", file_from, " \r\n"))
        return(FALSE)  # Exit function if the file does not exist remotely
    }

    ## Download requested file to a PID+random-suffixed archive so concurrent workers
    ## downloading the same dataset never overwrite or unlink each other's tarball.
    rand_suffix <- sample.int(1e5, 1)
    archive_tmp <- paste0(file_to, ".pid", Sys.getpid(), ".", rand_suffix)
    stage_dir <- paste0(file_to, ".extract.pid", Sys.getpid(), ".", rand_suffix)
    on.exit({
        if (file.exists(archive_tmp)) invisible(unlink(archive_tmp))
        if (dir.exists(stage_dir)) invisible(unlink(stage_dir, recursive = TRUE))
    }, add = TRUE)

    downloadFile(file_from, archive_tmp)
    if (!file.exists(archive_tmp)) {
        Sys.sleep(1)
    }

    if (!file.exists(archive_tmp)) {
        cat(paste0("===> ERROR: Cannot locate downloaded gzipped file: ", archive_tmp, " \r\n"))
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

    ## Extract into a worker-unique staging directory and atomically rename into place
    dir.create(stage_dir, recursive = TRUE, showWarnings = FALSE)
    utils::untar(tarfile = archive_tmp, exdir = stage_dir, verbose = TRUE, tar = which_cmd("tar"))
    if (file.exists(archive_tmp)) {
        invisible(file.remove(archive_tmp))  # Remove the tar file after extraction
    }

    extracted_entries <- list.files(stage_dir, all.files = TRUE, no.. = TRUE, full.names = FALSE)
    for (entry in extracted_entries) {
        src_path <- file.path(stage_dir, entry)
        dst_path <- file.path(temp_directory, entry)
        if (isTRUE(useCache) && file.exists(dst_path)) {
            next
        }
        if (dir.exists(src_path) && dir.exists(dst_path)) {
            sub_files <- list.files(src_path, all.files = TRUE, no.. = TRUE, recursive = TRUE)
            for (sf in sub_files) {
                sf_src <- file.path(src_path, sf)
                sf_dst <- file.path(dst_path, sf)
                if (isTRUE(useCache) && file.exists(sf_dst)) next
                dir.create(dirname(sf_dst), recursive = TRUE, showWarnings = FALSE)
                invisible(file.rename(sf_src, sf_dst))
            }
        } else {
            invisible(file.rename(src_path, dst_path))
        }
    }

    ## Check for extracted files existence
    if (file.exists(file_path_local)) {
        return(file_path_local)
    }
    if (file.exists(file_path_local_dup)) {
        return(file_path_local_dup)
    }

    cat(paste0("===> ERROR: Cannot locate extracted file: ", file_path_local, " nor ", file_path_local_dup, " \r\n"))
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
    try(system(paste(shQuote(tar_bin), "-zcvf", shQuote(gzipped_path), "-C", shQuote(dirname(renamed_path)), shQuote(basename(renamed_path))), wait = TRUE))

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
        save(saveObject, file = saveDataPaths$path_initial)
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
