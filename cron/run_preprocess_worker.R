#!/usr/bin/Rscript --vanilla
# Disposable isolated child worker for dataset partitioning, preprocessing, and RFE
# (preProcessDataset). Opens its own minimal MariaDB pool (maxSize = 2) post-spawn and
# closes it cleanly on exit so no socket or flock descriptor is shared with cron/main.R.
# Args: --slot=<N> <in_rds> <out_rds> <stage_file>

Sys.setenv(PANDORA_R_DB_POOL_MAX = "2")
cli_args <- commandArgs(trailingOnly = TRUE)
if (length(cli_args) < 4L) {
    stop("Usage: run_preprocess_worker.R --slot=<N> <in_rds> <out_rds> <stage_file>")
}
in_rds <- cli_args[2L]
out_rds <- cli_args[3L]
stage_file <- cli_args[4L]

write_stage <- function(stage_name) {
    tmp <- paste0(stage_file, ".tmp.", Sys.getpid())
    tryCatch({
        writeLines(as.character(stage_name)[1L], con = tmp)
        file.rename(tmp, stage_file)
    }, error = function(e) {
        if (file.exists(tmp)) try(unlink(tmp), silent = TRUE)
    })
}

write_result_atomic <- function(obj) {
    tmp <- paste0(out_rds, ".tmp.", Sys.getpid())
    saveRDS(obj, file = tmp, compress = FALSE)
    file.rename(tmp, out_rds)
}

input <- readRDS(in_rds)
java_mem_mb <- suppressWarnings(as.integer(if (is.null(input$java_mem_mb)) 2048L else input$java_mem_mb)[1L])
if (is.na(java_mem_mb) || java_mem_mb < 256L) java_mem_mb <- 2048L
options(java.parameters = paste0("-Xmx", java_mem_mb, "M"))

is_rfe <- identical(suppressWarnings(as.integer(input$dataset$resampleDataSource)[1L]), 0L)
write_stage(if (is_rfe) "rfe" else "preprocessing")

source("server/includes/header.R")
on.exit({
    if (exists("databasePool", inherits = TRUE)) {
        pool_obj <- base::get("databasePool", inherits = TRUE)
        if (isTRUE(tryCatch(pool::dbIsValid(pool_obj), error = function(e) FALSE))) {
            try(pool::poolClose(pool_obj), silent = TRUE)
        }
    }
}, add = TRUE)

suppressPackageStartupMessages({
    p_load(caret)
    p_load(dplyr)
})

cores <- suppressWarnings(as.integer(input$cores)[1L])
if (!is.na(cores) && cores > 1L && requireNamespace("doMC", quietly = TRUE)) {
    doMC::registerDoMC(cores)
} else if (requireNamespace("foreach", quietly = TRUE)) {
    foreach::registerDoSEQ()
}

source("cron/functions/database.R")
source("cron/functions/helpers.R")
source("cron/functions/batchAdjust.R")
source("cron/functions/resampleHelpers.R")
source("cron/functions/caretPredict.R")
source("cron/functions/postProcessModel.R")
source("cron/functions/preProcessDataset.R")

options(pandora.current_uid = suppressWarnings(as.integer(input$dataset$userID)[1L]))

err_msg <- NULL
ok <- tryCatch(
    isTRUE(preProcessDataset(input$dataset)),
    error = function(e) {
        err_msg <<- conditionMessage(e)
        FALSE
    }
)

write_result_atomic(list(
    ok = isTRUE(ok),
    error = err_msg
))
