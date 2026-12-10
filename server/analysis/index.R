# Load essential server configurations and the plumber library for API development
source("server/includes/header.R")
p_load(plumber)

# Dynamically source server-specific modules for additional analysis functionalities
source(paste0("server/", SERVER_NAME, "/other/main.R"))

# Define a function to deploy the API with customizable hosting options, defaulting to localhost:8181
# This function initializes the API, sets up session management, and configures middleware for logging, CORS, and authentication
deployAPI <- function(pandora, options = list(host = "127.0.0.1", port = 8181)) {
    # Ensure the plumber library is available, failing with an informative error if it is not
    if (!requireNamespace("plumber", quietly = TRUE)) {
        stop('plumber (>= 1.0.0) is required for this function to work!')
    }
    router <- plumber::Plumber$new()
    # Ensure per-request user scope never leaks across consecutive requests on the same worker
    router$registerHook("postroute", function(data, req, res, value) {
        options(pandora.current_uid = NULL)
        value
    })
    router$registerHook("postserialize", function(data, req, res, value) {
        options(pandora.current_uid = NULL)
        value
    })

    # Apply filters for request logging, cross-origin resource sharing, and request authentication
    router$filter("logger", pandora$filter$logger)
    router$filter("cors", pandora$filter$cors)
    router$filter("authentication", pandora$filter$authentication)

    # Default route to handle the base URL access
    router$handle("GET", "/", pandora$handle$default)

    # Endpoint to get a list of available machine learning packages, useful for dynamic UI elements or validation
    router$handle("GET", "/analysis/other/available-packages", pandora$handle$analysis$other$availablePackages, serializer = plumber::serializer_unboxed_json(null = "null", na = "null"))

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
        pandora_with_logged_endpoint("analysis", "SAM differential expression analysis", pandora$handle$analysis$other$sam$renderPlot, log_success = TRUE),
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
        pandora_with_logged_endpoint("analysis", "CatBoost gradient boosting training & evaluation", pandora$handle$analysis$other$predict$catboost$submit, log_success = TRUE),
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
