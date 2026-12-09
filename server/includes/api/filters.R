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
    res$setHeader("Access-Control-Allow-Headers", "DNT,User-Agent,X-Requested-With,If-Modified-Since,Cache-Control,Content-Type,Range,Authorization,Origin,Accept,Accept-Language,X-Token,U-Path")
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

    if("HTTP_X_TOKEN" %in% names(req)){
        auth_token <- req$HTTP_X_TOKEN
        results <- db.checkUserAuthToken(auth_token)
    }

    if(!is.null(auth_token) && nrow(results) > 0){
        if(nrow(results) > 0){
            req$uid <- results$uid
            req$sid <- results$id
            req$salt <- results$salt
            plumber::forward()
        }
    }else{
        if(TRUE %in% startsWith(current_route, route_whitelist)){
            plumber::forward()
        }else{
            res$status <- 401 # Unauthorized
            return(list(status = "error", description="Authentication required"))
        }
    }
}

