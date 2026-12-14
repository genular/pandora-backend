#!/usr/bin/env Rscript
# Minimal CLI entrypoint for fast C/R data.table CSV ingestion & dataset intersection.
# Loads ONLY data.table, jsonlite, and digest (~150ms cold start, zero MySQL/Plumber overhead).
#
# Usage:
#   Rscript --vanilla fast_ingest_cli.R profile <spec_json_path> <out_json_path>
#   Rscript --vanilla fast_ingest_cli.R intersect <spec_json_path> <out_json_path>

# Ensure R package library paths installed under the PANDORA service user (e.g.
# /home/genular/R/... in Docker or /home/<owner>/R/... on bare-metal) are visible
# when PHP-FPM spawns Rscript --vanilla as www-data.
.pandora_bootstrap_libpaths <- function() {
    if (requireNamespace("data.table", quietly = TRUE) &&
        requireNamespace("jsonlite", quietly = TRUE) &&
        requireNamespace("digest", quietly = TRUE)) {
        return(invisible(NULL))
    }
    candidates <- character(0)
    for (env_k in c("PANDORA_R_LIBS", "R_LIBS_USER", "R_LIBS")) {
        v <- Sys.getenv(env_k, "")
        if (nzchar(v)) {
            candidates <- c(candidates, unlist(strsplit(v, .Platform$path.sep, fixed = TRUE)))
        }
    }
    cmd_args <- commandArgs(trailingOnly = FALSE)
    file_arg <- grep("^--file=", cmd_args, value = TRUE)
    r_maj_min <- paste(R.version$major, sub("\\..*$", "", R.version$minor), sep = ".")
    plat_dir <- paste0(R.version$platform, "-library")
    if (length(file_arg) > 0L) {
        s_path <- sub("^--file=", "", file_arg[1L])
        owner <- tryCatch(as.character(file.info(s_path)$uname), error = function(e) "")
        if (length(owner) == 1L && !is.na(owner) && nzchar(owner) && owner != "root") {
            candidates <- c(
                candidates,
                file.path("/home", owner, "R", plat_dir, r_maj_min),
                Sys.glob(file.path("/home", owner, "R", "*-library", r_maj_min))
            )
        }
    }
    candidates <- c(
        candidates,
        file.path("/home/genular/R", plat_dir, r_maj_min),
        Sys.glob(file.path("/home/genular/R", "*-library", r_maj_min)),
        "/usr/local/lib/R/site-library",
        "/usr/lib/R/site-library"
    )
    candidates <- unique(candidates[nzchar(candidates) & dir.exists(candidates)])
    if (length(candidates) > 0L) {
        .libPaths(unique(c(candidates, .libPaths())))
    }
    invisible(NULL)
}
.pandora_bootstrap_libpaths()

suppressPackageStartupMessages({
    library(data.table)
    library(jsonlite)
    library(digest)
})

args <- commandArgs(trailingOnly = TRUE)
if (length(args) < 3L) {
    stop("Usage: fast_ingest_cli.R <profile|intersect> <spec_json> <out_json>")
}

mode <- as.character(args[1L])
spec_path <- as.character(args[2L])
out_path <- as.character(args[3L])

# Resolve sibling functions/fast_ingest.R relative to this script
cmd_args <- commandArgs(trailingOnly = FALSE)
file_arg <- grep("^--file=", cmd_args, value = TRUE)
script_dir <- if (length(file_arg) > 0L) {
    dirname(normalizePath(sub("^--file=", "", file_arg[1L]), mustWork = TRUE))
} else {
    getwd()
}
source(file.path(dirname(script_dir), "functions", "fast_ingest.R"), local = FALSE)

spec <- jsonlite::fromJSON(spec_path, simplifyVector = TRUE)

result <- tryCatch({
    if (identical(mode, "profile")) {
        pandora_fast_profile_and_rewrite_csv(
            input_csv = spec$input_csv,
            output_csv = spec$output_csv,
            catalog_rds = spec$catalog_rds,
            catalog_tsv_gz = spec$catalog_tsv_gz,
            inline_threshold = if (!is.null(spec$inline_threshold)) as.integer(spec$inline_threshold) else 500L,
            n_threads = if (!is.null(spec$n_threads)) as.integer(spec$n_threads) else 4L
        )
    } else if (identical(mode, "intersect")) {
        pandora_fast_dataset_intersect(
            input_csv = spec$input_csv,
            output_dir = spec$output_dir,
            selected_features = if (!is.null(spec$selected_features)) spec$selected_features else character(0),
            outcome_col = spec$outcome_col,
            classes_cols = if (!is.null(spec$classes_cols)) spec$classes_cols else character(0),
            time_series_cols = if (!is.null(spec$time_series_cols)) spec$time_series_cols else character(0),
            survival_time_col = spec$survival_time_col,
            group_col = spec$group_col,
            batch_col = spec$batch_col,
            residualize_cols = if (!is.null(spec$residualize_cols)) spec$residualize_cols else character(0),
            outcome_mode = if (!is.null(spec$outcome_mode)) spec$outcome_mode else "classification",
            partition_split = if (!is.null(spec$partition_split)) as.numeric(spec$partition_split) else 75,
            cv_folds = if (!is.null(spec$cv_folds)) as.integer(spec$cv_folds) else 10L,
            extraction = isTRUE(spec$extraction),
            impute = isTRUE(spec$impute),
            n_threads = if (!is.null(spec$n_threads)) as.integer(spec$n_threads) else 4L
        )
    } else {
        list(success = FALSE, errorCode = "INVALID_MODE", message = paste0("Unknown mode: ", mode))
    }
}, error = function(e) {
    list(success = FALSE, errorCode = "FAST_INGEST_ERROR", message = conditionMessage(e))
})

tmp_json <- paste0(out_path, ".tmp.", Sys.getpid())
jsonlite::write_json(result, path = tmp_json, auto_unbox = TRUE, null = "null", digits = 6)
if (!file.rename(tmp_json, out_path)) {
    file.copy(tmp_json, out_path, overwrite = TRUE)
    unlink(tmp_json)
}
Sys.chmod(out_path, mode = "0660")
