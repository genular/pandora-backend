# Load the necessary header files and configurations for the server environment
source("server/includes/header.R")

# Load lightweight core libraries only; heavy domain packages (ggplot2, caret, FactoMineR, factoextra,
# Rtsne, uwot, iml, lime, reticulate, corrplot, vegan, car, pheatmap, etc.) load lazily on demand
# or inside ephemeral isolated processx workers so idle Plumber RAM stays ~140 MB/worker.
p_load(plumber, dplyr, tidyr, tibble, stringr, purrr, jsonlite, digest, data.table)

# Source helper functions for cron jobs, resampling tasks, and isolated subprocess supervision
source(paste0("cron/functions/helpers.R"))
source(paste0("cron/functions/resampleHelpers.R"))
source(paste0("cron/functions/batchAdjust.R"))
source(paste0("cron/functions/supervisor.R"))

# Dynamically load server-specific modules based on the SERVER_NAME environment variable.
# These modules include functionalities for correlation analysis, heatmaps, variable importance,
# statistical analysis, summary statistics, and distribution analysis.
source(paste0("server/", SERVER_NAME, "/correlation/main.R"))
source(paste0("server/", SERVER_NAME, "/heatmap/main.R"))
source(paste0("server/", SERVER_NAME, "/variableImportance/main.R"))
source(paste0("server/", SERVER_NAME, "/stats/main.R"))
source(paste0("server/", SERVER_NAME, "/summary/main.R"))
source(paste0("server/", SERVER_NAME, "/modelInterpretation/main.R"))
source(paste0("server/", SERVER_NAME, "/distribution/main.R"))

# Load modules for data editing and general utilities
source(paste0("server/", SERVER_NAME, "/editing/main.R"))
source(paste0("server/", SERVER_NAME, "/general/main.R"))
source(paste0("server/", SERVER_NAME, "/editing/cohort/main.R"))
source(paste0("server/", SERVER_NAME, "/editing/longitudinal/main.R"))
source(paste0("server/", SERVER_NAME, "/editing/batch/main.R"))
source(paste0("server/", SERVER_NAME, "/predict/main.R"))
source(paste0("server/", SERVER_NAME, "/confounderAudit/main.R"))
source(paste0("server/", SERVER_NAME, "/permutationChance/main.R"))
source(paste0("server/", SERVER_NAME, "/manuscript/main.R"))
source(paste0("server/", SERVER_NAME, "/assistant/main.R"))

# Pin core dplyr/ggplot2 verbs in .GlobalEnv so dynamically attached packages (e.g. MASS::select,
# stats::filter, plyr::summarise, randomForest::margin, mclust::count) cannot mask calls in long-running Plumber sessions.
select <- dplyr::select
filter <- dplyr::filter
mutate <- dplyr::mutate
arrange <- dplyr::arrange
rename <- dplyr::rename
summarise <- dplyr::summarise
summarize <- dplyr::summarize
count <- dplyr::count

# Capture baseline session state after startup imports for per-request sandbox reset
.pandora_default_theme <- NULL
.pandora_default_opts <- options(c("width", "digits", "scipen"))

if (!exists("pandora_read_self_rss_mb", mode = "function")) {
    pandora_read_self_rss_mb <- function() {
        if (!file.exists("/proc/self/statm")) return(NA_real_)
        ln <- tryCatch(readLines("/proc/self/statm", n = 1L, warn = FALSE), error = function(e) character(0))
        if (length(ln) < 1L || !nzchar(ln[1L])) return(NA_real_)
        parts <- strsplit(trimws(ln[1L]), "\\s+", perl = TRUE)[[1L]]
        if (length(parts) < 2L) return(NA_real_)
        resident_pages <- suppressWarnings(as.numeric(parts[2L]))
        if (!is.finite(resident_pages) || resident_pages < 0) return(NA_real_)
        (resident_pages * 4096) / 1048576
    }
}

# Define a function to deploy the API with specified options, defaulting to localhost and port 8181.
# This function checks for the plumber library and sets up the API routes and hooks.
deployAPI <- function(pandora, options = list(host = "127.0.0.1", port = 8181)) {
    if (!requireNamespace("plumber", quietly = TRUE)) {
        stop('plumber (>= 1.0.0) is required for this function to work!')
    }
    router <- plumber::Plumber$new()
    .pandora_inflight_reqs <- 0L
    .pandora_recycle_scheduled <- FALSE

    pandora_finalize_request <- function(req = NULL) {
        if (is.environment(req)) {
            if (isTRUE(req$.pandora_finalized)) {
                return(invisible(NULL))
            }
            req$.pandora_finalized <- TRUE
            if (isTRUE(req$.pandora_inflight_counted)) {
                req$.pandora_inflight_counted <- FALSE
                .pandora_inflight_reqs <<- max(0L, .pandora_inflight_reqs - 1L)
            }
        } else {
            .pandora_inflight_reqs <<- max(0L, .pandora_inflight_reqs - 1L)
        }

        options(.pandora_default_opts)
        options(pandora.current_uid = NULL)
        if (!is.null(.pandora_default_theme)) {
            try(ggplot2::theme_set(.pandora_default_theme), silent = TRUE)
        } else if ("ggplot2" %in% loadedNamespaces()) {
            try(ggplot2::theme_set(ggplot2::theme_grey()), silent = TRUE)
        }
        while (grDevices::dev.cur() > 1L) {
            try(grDevices::dev.off(), silent = TRUE)
        }
        if ("foreach" %in% loadedNamespaces()) {
            try(foreach::registerDoSEQ(), silent = TRUE)
        }

        soft_mb <- suppressWarnings(as.numeric(Sys.getenv("PANDORA_SOFT_MEM_MB", "0")))
        if (!is.na(soft_mb) && soft_mb >= 512 && .pandora_inflight_reqs <= 0L && !isTRUE(.pandora_recycle_scheduled)) {
            rss_mb <- pandora_read_self_rss_mb()
            if (is.finite(rss_mb) && rss_mb > soft_mb) {
                gc(verbose = FALSE, full = TRUE)
                rss_mb <- pandora_read_self_rss_mb()
                if (is.finite(rss_mb) && rss_mb > soft_mb) {
                    if (requireNamespace("later", quietly = TRUE)) {
                        .pandora_recycle_scheduled <<- TRUE
                        later::later(function() quit(save = "no", status = 0L), delay = 0.05)
                    }
                }
            }
        }
        invisible(NULL)
    }

    router$registerHook("preroute", function(data, req, res) {
        if (is.environment(req)) {
            req$.pandora_inflight_counted <- TRUE
            req$.pandora_finalized <- FALSE
        }
        .pandora_inflight_reqs <<- .pandora_inflight_reqs + 1L
        invisible(NULL)
    })
    # Ensure per-request user scope and worker state never leak across consecutive requests on the same worker
    router$registerHook("postroute", function(data, req, res, value) {
        options(pandora.current_uid = NULL)
        if (inherits(value, "PlumberResponse")) {
            pandora_finalize_request(req)
        }
        value
    })
    router$registerHook("postserialize", function(data, req, res, value) {
        pandora_finalize_request(req)
        value
    })
    router$setErrorHandler(function(req, res, err) {
        err_msg <- pandora_sanitize_error_message(conditionMessage(err))
        cat(sprintf("[%s] ERROR %s: %s\n", format(Sys.time(), "%Y-%m-%d %H:%M:%S"), as.character(req$PATH_INFO %||% ""), conditionMessage(err)), file = stderr())
        if (is.null(res$status) || res$status < 400L) {
            res$status <- 500L
        }
        pandora_finalize_request(req)
        list(
            success = FALSE,
            status = FALSE,
            errorCode = "INTERNAL_ERROR",
            message = err_msg
        )
    })

    # Register filters for logging, CORS, and authentication
    router$filter("logger", pandora$filter$logger)
    router$filter("cors", pandora$filter$cors)
    router$filter("authentication", pandora$filter$authentication)

    # Define API endpoints for default operations, plot status, statistical analyses, and various plot types
    # Each endpoint is associated with a handler function and, when applicable, a specific serializer
    router$handle("GET", "/", pandora$handle$default)
    router$handle("GET", "/plots/status/<hash>", pandora$handle$status, serializer = serializer_unboxed_json())
    router$handle("GET", "/plots/stats", pandora$handle$stats, serializer = serializer_unboxed_json())

    router$handle("GET", "/plots/correlation/render-options", pandora_with_logged_endpoint("plots", "Exploration correlation options", pandora$handle$plots$correlation$renderOptions, log_success = FALSE), serializer = serializer_unboxed_json())
    router$handle("GET", "/plots/correlation/render-plot", pandora_with_logged_endpoint("plots", "Exploration feature correlation matrix", pandora$handle$plots$correlation$renderPlot, log_success = TRUE), serializer = serializer_unboxed_json())

    router$handle("GET", "/plots/heatmap/render-plot", pandora_with_logged_endpoint("plots", "Exploration hierarchical clustering heatmap", pandora$handle$plots$heatmap$renderPlot, log_success = TRUE), serializer = serializer_unboxed_json())

    router$handle("GET", "/plots/variableImportance/render-plot", pandora_with_logged_endpoint("plots", "Model variable importance analysis", pandora$handle$plots$variableImportance$renderPlot, log_success = TRUE), serializer = serializer_unboxed_json())

    router$handle("GET", "/plots/stats/multi-class", pandora_with_logged_endpoint("plots", "Multi-class model performance comparison", pandora$handle$plots$stats$multiClass, log_success = TRUE), serializer = serializer_unboxed_json())
    router$handle("GET", "/plots/stats/two-class", pandora_with_logged_endpoint("plots", "Two-class model performance comparison", pandora$handle$plots$stats$twoClass, log_success = TRUE), serializer = serializer_unboxed_json())

    router$handle("GET", "/plots/summary/render-plot", pandora_with_logged_endpoint("plots", "Training & holdout metric summary plots", pandora$handle$plots$summary$renderPlot, log_success = TRUE), serializer = serializer_unboxed_json(null = "null", na = "null"))

    ## Model Summary TAB (isolated child: <0.5s client-abort kill + zero parent RSS retention)
    router$handle("GET", "/plots/model-summary/render-plot/multi-class", pandora_with_logged_endpoint("plots", "ROC / PR curves, DeLong 95% CI & cutoff evaluation", pandora_wrap_isolated_handler("server/plots/summary/main.R", c("plots", "modelsummary", "renderPlot", "multiClass"), timeout_sec = 300L, step_label = "model_summary"), log_success = TRUE), serializer = serializer_unboxed_json(null = "null", na = "null"))

    ## Model Interpretation TAB
    router$handle("GET", "/plots/model-interpretation/samples", pandora_with_logged_endpoint("plots", "Model interpretation holdout sample directory & health scan", pandora$handle$plots$modelInterpretation$getSamples, log_success = FALSE), serializer = custom_json_serializer())
    router$handle("GET", "/plots/model-interpretation/render-plot", pandora_with_logged_endpoint("plots", "Model feature interpretation & partial profile", pandora_wrap_isolated_handler("server/plots/modelInterpretation/main.R", c("plots", "modelInterpretation", "renderPlot"), timeout_sec = 300L, step_label = "model_interp"), log_success = TRUE), serializer = custom_json_serializer())

    router$handle("GET", "/plots/distribution/render-plot", pandora_with_logged_endpoint("plots", "Feature class distribution & statistical test plots", pandora$handle$plots$distribution$renderPlot, log_success = TRUE), serializer = serializer_unboxed_json())
    
    # Define additional editing and general utility endpoints
    router$handle("GET", "/plots/editing/correlation/render-options", pandora_with_logged_endpoint("plots", "Discovery correlation options", pandora$handle$plots$editing$correlation$renderOptions, log_success = FALSE), serializer = serializer_unboxed_json(null = "null", na = "null"))
    router$handle("GET", "/plots/editing/correlation/render-plot", pandora_with_logged_endpoint("plots", "Discovery feature correlation matrix", pandora$handle$plots$editing$correlation$renderPlot, log_success = TRUE), serializer = serializer_unboxed_json(null = "null", na = "null"))

    router$handle("GET", "/plots/editing/heatmap/render-plot", pandora_with_logged_endpoint("plots", "Discovery hierarchical clustering heatmap", pandora_wrap_isolated_handler("server/plots/editing/heatmap/main.R", c("plots", "editing", "heatmap", "renderPlot"), timeout_sec = 300L, step_label = "edit_heatmap"), log_success = TRUE), serializer = serializer_unboxed_json(null = "null", na = "null"))

    router$handle("GET", "/plots/editing/pcaAnalysis/render-plot", pandora_with_logged_endpoint("plots", "Discovery Principal Component Analysis (PCA)", pandora_wrap_isolated_handler("server/plots/editing/pcaAnalysis/main.R", c("plots", "editing", "pcaAnalysis", "renderPlot"), timeout_sec = 300L, step_label = "edit_pca"), log_success = TRUE), serializer = serializer_unboxed_json(null = "null", na = "null"))

    router$handle("GET", "/plots/editing/overview/getAvaliableColumns", pandora_with_logged_endpoint("plots", "Discovery dataset column metadata scan", pandora$handle$plots$editing$overview$getAvaliableColumns, log_success = FALSE), serializer = serializer_unboxed_json(null = "null", na = "null"))
    router$handle("GET", "/plots/editing/overview/render-plot", pandora_with_logged_endpoint("plots", "Discovery dataset overview & distribution profiling", pandora_wrap_isolated_handler("server/plots/editing/overview/main.R", c("plots", "editing", "overview", "renderPlot"), timeout_sec = 300L, step_label = "edit_overview"), log_success = TRUE), serializer = serializer_unboxed_json(null = "null", na = "null"))

    router$handle("GET", "/plots/editing/tsne/render-plot", pandora_with_logged_endpoint("plots", "Discovery t-SNE embedding & endotype clustering", pandora_wrap_isolated_handler("server/plots/editing/tsne/main.R", c("plots", "editing", "tsne", "renderPlot"), timeout_sec = 300L, step_label = "edit_tsne"), log_success = TRUE), serializer = serializer_unboxed_json(null = "null", na = "null"))

    router$handle("GET", "/plots/general/download-saved-object", pandora$handle$plots$general$downloadSavedObject, serializer = serializer_content_type("application/octet-stream"))
    router$handle("GET", "/plots/general/get-temp-file-path", pandora_with_logged_endpoint("plots", "Artifact export preparation", pandora$handle$plots$general$getObjectFilePath, log_success = FALSE), serializer = serializer_unboxed_json())

    router$handle("GET", "/plots/editing/umap/render-plot", pandora_with_logged_endpoint("plots", "Discovery UMAP embedding & endotype clustering", pandora_wrap_isolated_handler("server/plots/editing/umap/main.R", c("plots", "editing", "umap", "renderPlot"), timeout_sec = 300L, step_label = "edit_umap"), log_success = TRUE), serializer = serializer_unboxed_json(null = "null", na = "null"))

    # Interactive scatter lasso cohort CSV export (Feature 2.4), bio-inspector & multi-model cohort inference (Feature 1.1)
    router$handle("POST", "/plots/editing/cohort/export-csv", pandora_with_logged_endpoint("plots", "Interactive lasso cohort CSV export", pandora$handle$plots$editing$cohort$exportCsv, log_success = TRUE), serializer = serializer_unboxed_json(null = "null", na = "null"))
    router$handle("POST", "/plots/editing/cohort/inspect", pandora_with_logged_endpoint("plots", "Interactive lasso cohort bio-inspector", pandora$handle$plots$editing$cohort$inspect, log_success = FALSE), serializer = serializer_unboxed_json(null = "null", na = "null"))
    router$handle("POST", "/plots/editing/longitudinal/preview", pandora_with_logged_endpoint("plots", "Longitudinal paired delta & donor trajectory preview", pandora$handle$plots$editing$longitudinal$preview, log_success = TRUE), serializer = serializer_unboxed_json(null = "null", na = "null"))
    router$handle("POST", "/plots/editing/longitudinal/generate-csv", pandora_with_logged_endpoint("plots", "Longitudinal paired delta CSV export", pandora$handle$plots$editing$longitudinal$generateCsv, log_success = TRUE), serializer = serializer_unboxed_json(null = "null", na = "null"))
    router$handle("POST", "/plots/editing/batch/variance-audit", pandora_with_logged_endpoint("plots", "Batch & covariate variance partitioning (PVCA/PERMANOVA)", pandora_wrap_isolated_handler("server/plots/editing/batch/main.R", c("plots", "editing", "batch", "varianceAudit"), timeout_sec = 300L, step_label = "edit_batch"), log_success = TRUE), serializer = serializer_unboxed_json(null = "null", na = "null"))
    router$handle("POST", "/plots/exploration/predict-cohort", pandora_with_logged_endpoint("plots", "External validation cohort prediction", pandora_wrap_isolated_handler("server/plots/predict/main.R", c("plots", "exploration", "predictCohort"), timeout_sec = 300L, step_label = "predict_cohort"), log_success = TRUE), serializer = serializer_unboxed_json(null = "null", na = "null"))
    router$handle("POST", "/plots/exploration/confounder-audit", pandora_with_logged_endpoint("plots", "Confounder & clinical covariate independence audit", pandora_wrap_isolated_handler("server/plots/confounderAudit/main.R", c("plots", "exploration", "confounderAudit"), timeout_sec = 300L, step_label = "confounder_audit"), log_success = TRUE), serializer = serializer_unboxed_json(null = "null", na = "null"))

    # M3 Statistical, Consensus Biomarker & Manuscript Reporting endpoints
    router$handle("POST", "/plots/exploration/permutation-chance", pandora_with_logged_endpoint("plots", "Permutation & small-sample chance test (fcab084)", pandora_wrap_isolated_handler("server/plots/permutationChance/main.R", c("plots", "exploration", "permutationChance"), timeout_sec = 300L, step_label = "perm_chance"), log_success = TRUE), serializer = serializer_unboxed_json(null = "null", na = "null"))
    router$handle("POST", "/plots/exploration/learning-curve", pandora_with_logged_endpoint("plots", "Learning-curve sample-size & power forecaster", pandora_wrap_isolated_handler("server/plots/permutationChance/main.R", c("plots", "exploration", "learningCurve"), timeout_sec = 300L, step_label = "learning_curve"), log_success = TRUE), serializer = serializer_unboxed_json(null = "null", na = "null"))
    router$handle("POST", "/plots/exploration/variable-importance/consensus", pandora_with_logged_endpoint("plots", "Signed consensus biomarkers, Pareto panel & BTM enrichment", pandora$handle$plots$variableImportance$consensus, log_success = TRUE), serializer = serializer_unboxed_json(null = "null", na = "null"))
    router$handle("POST", "/plots/exploration/manuscript-report", pandora_with_logged_endpoint("plots", "Manuscript methods, results & TRIPOD+AI report", pandora$handle$plots$exploration$manuscriptReport, log_success = TRUE), serializer = serializer_unboxed_json(null = "null", na = "null"))
    router$handle("POST", "/plots/assistant/analyze", pandora_with_logged_endpoint("plots", "AI assistant compact dataset analysis", pandora$handle$plots$assistant$analyze, log_success = FALSE), serializer = serializer_unboxed_json(null = "null", na = "null"))

    # Start the router with the specified options
    router$run(host = options$proxy_host, port = as.numeric(options$proxy_port), debug = options$debug)
}

# Record the start time of the Pandora service atomically (safe under 4-worker simultaneous startup)
pandora_started_at <- Sys.time()
invisible(try({
    pid_tmp <- paste0(UPTIME_PID, ".tmp.", Sys.getpid())
    write(as.POSIXct(format(pandora_started_at), tz = "GMT"), pid_tmp)
    invisible(file.rename(pid_tmp, UPTIME_PID))
}, silent = TRUE))

# Deploy the API using the configuration specified for the current server (PANDORA_PORT override supported)
server_opts <- pandoraConfig[[SERVER_NAME]]$server
port_override <- suppressWarnings(as.integer(Sys.getenv("PANDORA_PORT", unset = "")))
if (!is.na(port_override) && port_override >= 1L && port_override <= 65535L) {
    server_opts$proxy_port <- port_override
}
deployAPI(pandora, server_opts)
