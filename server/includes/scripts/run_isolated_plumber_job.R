#!/usr/bin/env Rscript
# Isolated child runner for heavy Plumber plot & analysis endpoints.
# Spawned by pandora_wrap_isolated_handler() via processx + exec_isolated.sh so:
#   1. Heavy CRAN/Bioconductor packages load strictly inside this ephemeral child and
#      100% of their RAM returns to the OS immediately on completion.
#   2. Client disconnect or tab switch SIGKILLs this process group in <0.5s even while
#      inside blocking C/C++/Fortran calls (Rtsne, uwot, SVD, ComplexHeatmap, samr, catboost).

.pandora_bootstrap_libpaths <- function() {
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

args <- commandArgs(trailingOnly = TRUE)
if (length(args) < 3L) {
    stop("Usage: run_isolated_plumber_job.R <server_name> <input_rds> <output_rds> [stage_file]")
}
# args[1] is SERVER_NAME ("plots" or "analysis") so server/includes/header.R reads it cleanly
SERVER_NAME <- as.character(args[1L])
input_rds <- as.character(args[2L])
output_rds <- as.character(args[3L])
stage_file <- if (length(args) >= 4L) as.character(args[4L]) else ""

payload <- readRDS(input_rds)
Sys.setenv(SERVER_NAME = SERVER_NAME)

suppressPackageStartupMessages({
    source("server/includes/header.R", local = FALSE)
})

on.exit({
    while (grDevices::dev.cur() > 1L) {
        try(grDevices::dev.off(), silent = TRUE)
    }
    if (base::exists("databasePool", inherits = TRUE)) {
        dp <- tryCatch(base::get("databasePool", inherits = TRUE), error = function(e) NULL)
        if (!is.null(dp)) {
            try(pool::poolClose(dp), silent = TRUE)
        }
    }
}, add = TRUE)

suppressPackageStartupMessages({
    for (.core_pkg in c("ggplot2", "dplyr", "tidyr", "tibble", "stringr", "purrr", "jsonlite", "digest", "data.table")) {
        library(.core_pkg, character.only = TRUE, quietly = TRUE)
    }
    rm(.core_pkg)
})
if (requireNamespace("data.table", quietly = TRUE)) {
    try(data.table::setDTthreads(1L), silent = TRUE)
}

# Pin core dplyr/ggplot2 verbs in .GlobalEnv matching parent Plumber worker semantics
select <- dplyr::select
filter <- dplyr::filter
mutate <- dplyr::mutate
arrange <- dplyr::arrange
rename <- dplyr::rename
summarise <- dplyr::summarise
summarize <- dplyr::summarize
count <- dplyr::count
margin <- ggplot2::margin

# Source shared cron & server helpers
source("cron/functions/helpers.R", local = FALSE)
source("cron/functions/resampleHelpers.R", local = FALSE)
source("cron/functions/batchAdjust.R", local = FALSE)

if (identical(SERVER_NAME, "plots")) {
    pandora$handle$plots <- list(
        editing = list(),
        exploration = list(),
        modelsummary = list(renderPlot = list()),
        summary = list(),
        modelInterpretation = list(),
        variableImportance = list()
    )
    if (file.exists("server/plots/general/main.R")) {
        source("server/plots/general/main.R", local = FALSE)
    }
} else if (identical(SERVER_NAME, "analysis")) {
    pandora$handle$analysis <- list(other = list(sam = list(), predict = list(catboost = list())))
}

for (sc in payload$module_scripts) {
    if (is.character(sc) && nzchar(sc) && file.exists(sc)) {
        source(sc, local = FALSE)
    }
}

# Resolve target handler expression/function by dotted path under pandora$handle
resolve_handler <- function(root_obj, path_vec) {
    cur <- root_obj
    for (k in path_vec) {
        if (is.null(cur) || !is.list(cur) || !(k %in% names(cur))) {
            stop("Unable to resolve isolated Plumber handler path: ", paste(path_vec, collapse = "$"))
        }
        cur <- cur[[k]]
    }
    if (is.expression(cur)) eval(cur) else cur
}

handler_fn <- resolve_handler(pandora$handle, as.character(payload$handler_path))
if (!is.function(handler_fn)) {
    stop("Resolved isolated Plumber handler is not a function.")
}

req_env <- list2env(payload$req, parent = emptyenv())
req_env$t0_elapsed <- proc.time()[["elapsed"]]
req_env$.pandora_logged_custom <- FALSE
res_env <- new.env(parent = emptyenv())
res_env$status <- 200L
res_env$headers <- list()
res_env$setHeader <- function(name, value) {
    res_env$headers[[as.character(name)]] <- as.character(value)
    invisible(res_env)
}

if (!is.null(req_env$uid) && !is.na(req_env$uid) && req_env$uid > 0L) {
    options(pandora.current_uid = as.integer(req_env$uid))
}
on.exit(options(pandora.current_uid = NULL), add = TRUE)

fn_formals <- names(formals(handler_fn))
dot_args <- if (is.list(payload$dot_args)) payload$dot_args else list()
raw_call_args <- c(list(req = req_env, res = res_env), dot_args)
call_args <- if (is.null(fn_formals) || length(fn_formals) == 0L) {
    list()
} else if ("..." %in% fn_formals) {
    raw_call_args
} else {
    raw_call_args[intersect(names(raw_call_args), fn_formals)]
}

out_obj <- tryCatch({
    val <- do.call(handler_fn, call_args)
    list(
        ok = TRUE,
        http_status = as.integer(if (!is.null(res_env$status)) res_env$status else 200L),
        logged_custom = isTRUE(req_env$.pandora_logged_custom),
        result = val
    )
}, error = function(err) {
    list(
        ok = FALSE,
        http_status = as.integer(if (!is.null(res_env$status) && res_env$status >= 400L) res_env$status else 500L),
        error_code = "INTERNAL_ERROR",
        error_message = conditionMessage(err)
    )
})

tmp_out <- paste0(output_rds, ".tmp.", Sys.getpid())
saveRDS(out_obj, file = tmp_out, compress = FALSE)
if (!file.rename(tmp_out, output_rds)) {
    file.copy(tmp_out, output_rds, overwrite = TRUE)
    unlink(tmp_out)
}
