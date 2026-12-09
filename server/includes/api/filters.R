#* @filter logger
pandora$filter$logger <- function(req){
    req$t0_elapsed <- proc.time()[["elapsed"]]
    method <- as.character(req$REQUEST_METHOD)
    path_info <- as.character(req$PATH_INFO)
    if (
        !identical(method, "OPTIONS") &&
        !identical(path_info, "/") &&
        !startsWith(path_info, "/plots/status/")
    ) {
        cat(sprintf("[%s] %s %s\n", format(Sys.time(), "%Y-%m-%d %H:%M:%S"), method, path_info))
    }
    plumber::forward()
}

#* @filter cors
pandora$filter$cors <- function(req, res){
    res$setHeader("Access-Control-Allow-Origin", pandoraConfig$frontend$server$url)
    res$setHeader("Access-Control-Allow-Credentials", "true")
    res$setHeader("Access-Control-Allow-Methods", "GET, POST, PUT, DELETE, PATCH, OPTIONS, HEAD")
    res$setHeader("Access-Control-Allow-Headers", "DNT,User-Agent,X-Requested-With,If-Modified-Since,Cache-Control,Content-Type,Range,Authorization,Origin,Accept,Accept-Language,X-Token,X-API-Key,U-Path")
    res$setHeader("Access-Control-Max-Age", "86400")
    
    ## If request is not OPTIONS forward; otherwise terminate preflight immediately with 204 + explicit 0-byte body
    ## so HTTP/1.1 keep-alive connections never stall waiting for socket EOF.
    if(req$REQUEST_METHOD != "OPTIONS"){
        return (plumber::forward())
    }else{
        res$status <- 204L
        res$setHeader("Content-Length", "0")
        res$body <- ""
        return (res)
    }
}

#* @filter authentication
pandora$filter$authentication <- function(req, res){
    route_whitelist <- c('/analysis/other/available-packages', '/plots/general/download-saved-object')
    current_route <- req$PATH_INFO

    auth_token <- NULL
    if ("HTTP_AUTHORIZATION" %in% names(req) && !is.null(req$HTTP_AUTHORIZATION)) {
        raw_auth <- trimws(as.character(req$HTTP_AUTHORIZATION)[1])
        if (grepl("^Bearer\\s+[^\\s]+$", raw_auth, ignore.case = TRUE)) {
            auth_token <- trimws(sub("^Bearer\\s+", "", raw_auth, ignore.case = TRUE))
        }
    }
    if ((is.null(auth_token) || !nzchar(auth_token)) && "HTTP_X_API_KEY" %in% names(req) && !is.null(req$HTTP_X_API_KEY)) {
        auth_token <- trimws(as.character(req$HTTP_X_API_KEY)[1])
    }
    if ((is.null(auth_token) || !nzchar(auth_token)) && "HTTP_X_TOKEN" %in% names(req) && !is.null(req$HTTP_X_TOKEN)) {
        auth_token <- trimws(as.character(req$HTTP_X_TOKEN)[1])
    }

    results <- data.frame()
    if (!is.null(auth_token) && nzchar(auth_token)) {
        results <- db.checkUserAuthToken(auth_token)
    }

    if (is.data.frame(results) && nrow(results) > 0L) {
        req$uid <- results$uid[1]
        req$sid <- results$id[1]
        req$salt <- results$salt[1]
        req$auth_type <- if ("auth_type" %in% names(results)) as.character(results$auth_type[1]) else "session"
        plumber::forward()
    } else {
        if (TRUE %in% startsWith(current_route, route_whitelist)) {
            plumber::forward()
        } else {
            res$status <- 401 # Unauthorized
            return(list(status = "error", description = "Authentication required"))
        }
    }
}

