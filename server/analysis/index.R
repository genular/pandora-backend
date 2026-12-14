# Load essential server configurations and lightweight core packages (caret/pROC/PRROC load
# lazily inside ephemeral isolated child workers so analysis workers stay ~100 MB idle).
source("server/includes/header.R")
p_load(plumber, jsonlite, digest)
source("cron/functions/supervisor.R")

# Dynamically source server-specific modules for additional analysis functionalities
source(paste0("server/", SERVER_NAME, "/other/main.R"))

# Capture baseline session state after startup imports for per-request sandbox reset
.pandora_default_theme <- if ("ggplot2" %in% loadedNamespaces()) ggplot2::theme_get() else NULL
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

# Define a function to deploy the API with customizable hosting options, defaulting to localhost:8181
# This function initializes the API, sets up session management, and configures middleware for logging, CORS, and authentication
deployAPI <- function(pandora, options = list(host = "127.0.0.1", port = 8181)) {
    # Ensure the plumber library is available, failing with an informative error if it is not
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

    # Apply filters for request logging, cross-origin resource sharing, and request authentication
    router$filter("logger", pandora$filter$logger)
    router$filter("cors", pandora$filter$cors)
    router$filter("authentication", pandora$filter$authentication)

    # Default route to handle the base URL access
    router$handle("GET", "/", pandora$handle$default)

    # Endpoint to get available ML packages (cold scan runs in isolated child so caret never bloats parent RSS; cached 10m in parent)
    avail_pkgs_isolated <- pandora_wrap_isolated_handler(
        "server/analysis/other/main.R",
        c("analysis", "other", "availablePackages"),
        timeout_sec = 120L,
        step_label = "avail_pkgs",
        server_name = "analysis"
    )
    router$handle("GET", "/analysis/other/available-packages", function(req, res, ...) {
        now_num <- as.numeric(Sys.time())
        cached_at <- if (base::exists(".pandora_avail_pkgs_cache", inherits = TRUE) && base::exists("ts", envir = .pandora_avail_pkgs_cache, inherits = FALSE)) {
            base::get("ts", envir = .pandora_avail_pkgs_cache, inherits = FALSE)
        } else 0
        if (base::exists(".pandora_avail_pkgs_cache", inherits = TRUE) && base::exists("payload", envir = .pandora_avail_pkgs_cache, inherits = FALSE) && (now_num - cached_at) < 600) {
            return(base::get("payload", envir = .pandora_avail_pkgs_cache, inherits = FALSE))
        }
        out <- avail_pkgs_isolated(req, res, ...)
        if (is.list(out) && identical(out$status, "success") && base::exists(".pandora_avail_pkgs_cache", inherits = TRUE)) {
            base::assign("payload", out, envir = .pandora_avail_pkgs_cache)
            base::assign("ts", now_num, envir = .pandora_avail_pkgs_cache)
        }
        out
    }, serializer = plumber::serializer_unboxed_json(null = "null", na = "null"))

    # Endpoints for specific analysis features:
    # SAM (Significance Analysis of Microarrays) for high-dimensional data
    router$handle(
        "GET",
        "/analysis/other/sam/render-options",
        pandora_with_logged_endpoint("analysis", "SAM options configuration", pandora$handle$analysis$other$sam$renderOptions, log_success = FALSE),
        serializer = plumber::serializer_unboxed_json(null = "null", na = "null")
    )
    router$handle(
        "GET",
        "/analysis/other/sam/render-plot",
        pandora_with_logged_endpoint("analysis", "SAM differential expression analysis", pandora_wrap_isolated_handler("server/analysis/other/main.R", c("analysis", "other", "sam", "renderPlot"), timeout_sec = 300L, step_label = "sam_analysis", server_name = "analysis"), log_success = TRUE),
        serializer = plumber::serializer_unboxed_json(null = "null", na = "null")
    )

    # CatBoost predictive modeling, with options for configuring the model and submitting data for prediction
    router$handle(
        "GET",
        "/analysis/other/predict/catboost/renderOptions",
        pandora_with_logged_endpoint("analysis", "CatBoost options configuration", pandora$handle$analysis$other$predict$catboost$renderOptions, log_success = FALSE),
        serializer = plumber::serializer_unboxed_json(null = "null", na = "null")
    )
    router$handle(
        "GET",
        "/analysis/other/predict/catboost/submit",
        pandora_with_logged_endpoint("analysis", "CatBoost gradient boosting training & evaluation", pandora_wrap_isolated_handler("server/analysis/other/main.R", c("analysis", "other", "predict", "catboost", "submit"), timeout_sec = 300L, step_label = "catboost_submit", server_name = "analysis"), log_success = TRUE),
        serializer = plumber::serializer_unboxed_json(null = "null", na = "null")
    )

    # Start the API server with the specified options, including host, port, and debug settings
    router$run(host = options$proxy_host, port = as.numeric(options$proxy_port), debug = options$debug)
}

# Record the start time of the Pandora service atomically (safe under 2-worker simultaneous startup)
pandora_started_at <- Sys.time()
invisible(try({
    pid_tmp <- paste0(UPTIME_PID, ".tmp.", Sys.getpid())
    write(as.POSIXct(format(pandora_started_at), tz = "GMT"), pid_tmp)
    invisible(file.rename(pid_tmp, UPTIME_PID))
}, silent = TRUE))

# Deploy the API using server-specific configurations (PANDORA_PORT override supported)
server_opts <- pandoraConfig[[SERVER_NAME]]$server
port_override <- suppressWarnings(as.integer(Sys.getenv("PANDORA_PORT", unset = "")))
if (!is.na(port_override) && port_override >= 1L && port_override <= 65535L) {
    server_opts$proxy_port <- port_override
}
deployAPI(pandora, server_opts)
