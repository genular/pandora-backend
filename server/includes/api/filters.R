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
    res$setHeader("Access-Control-Allow-Headers", "DNT,User-Agent,X-Requested-With,If-Modified-Since,Cache-Control,Content-Type,Range,Authorization,Origin,Accept,Accept-Language,X-Token,X-API-Key,U-Path,X-Pandora-Request-Id,CF-Access-Client-Id,CF-Access-Client-Secret")
    res$setHeader("Access-Control-Expose-Headers", "Content-Disposition, Content-Length, Content-Type")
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
    options(pandora.current_uid = NULL)
    req$uid <- NULL
    req$is_admin <- FALSE
    req$account_type <- NULL
    req$pandora_request_id <- ""
    if ("HTTP_X_PANDORA_REQUEST_ID" %in% names(req) && !is.null(req$HTTP_X_PANDORA_REQUEST_ID)) {
        raw_rid <- trimws(as.character(req$HTTP_X_PANDORA_REQUEST_ID)[1L])
        if (grepl("^[A-Za-z0-9_-]{16,64}$", raw_rid, perl = TRUE)) {
            req$pandora_request_id <- raw_rid
        }
    }
    req$pandora_tcp_needle <- if (exists("pandora_tcp_build_needle", mode = "function")) {
        tryCatch(pandora_tcp_build_needle(req), error = function(e) NULL)
    } else {
        NULL
    }

    route_whitelist <- c('/analysis/other/available-packages')
    current_route <- if (!is.null(req$PATH_INFO) && length(req$PATH_INFO) == 1L && !is.na(req$PATH_INFO)) {
        as.character(req$PATH_INFO)
    } else {
        ""
    }
    raw_uri_path <- if (!is.null(req$REQUEST_URI) && length(req$REQUEST_URI) == 1L && !is.na(req$REQUEST_URI)) {
        sub("\\?.*$", "", as.character(req$REQUEST_URI))
    } else {
        ""
    }
    bad_path_pat <- "(\\.\\.|\\\\|//|%2e|%2f|%5c|%00|[[:cntrl:]])"
    if (!nzchar(current_route) ||
        grepl(bad_path_pat, current_route, ignore.case = TRUE, perl = TRUE) ||
        (nzchar(raw_uri_path) && grepl(bad_path_pat, raw_uri_path, ignore.case = TRUE, perl = TRUE))) {
        res$status <- 400L
        return(list(status = "error", description = "Invalid request path"))
    }

    normalize_origin <- function(url_str) {
        if (is.null(url_str) || length(url_str) != 1L || is.na(url_str)) return("")
        s <- tolower(trimws(as.character(url_str)))
        m <- regexec("^(https?://[^/?#]+)", s, perl = TRUE)
        parts <- regmatches(s, m)[[1L]]
        if (length(parts) >= 2L) sub("/+$", "", parts[2L]) else ""
    }

    extract_cookie_token <- function(cookie_hdr, name = "HTTP_X_TOKEN") {
        if (is.null(cookie_hdr) || length(cookie_hdr) != 1L || is.na(cookie_hdr) || !nzchar(cookie_hdr)) {
            return(NULL)
        }
        pairs <- strsplit(as.character(cookie_hdr), ";", fixed = TRUE)[[1L]]
        for (pair in pairs) {
            eq <- regexpr("=", pair, fixed = TRUE)
            if (eq > 1L) {
                k <- trimws(substr(pair, 1L, eq - 1L))
                if (identical(k, name)) {
                    v <- trimws(substr(pair, eq + 1L, nchar(pair)))
                    v <- tryCatch(utils::URLdecode(v), error = function(e) v)
                    if (nzchar(v)) return(v)
                }
            }
        }
        NULL
    }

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
    if ((is.null(auth_token) || !nzchar(auth_token)) && "HTTP_COOKIE" %in% names(req) && !is.null(req$HTTP_COOKIE)) {
        method <- toupper(trimws(as.character(req$REQUEST_METHOD %||% "GET")[1L]))
        cookie_allowed <- method %in% c("GET", "HEAD")
        if (!cookie_allowed && "HTTP_ORIGIN" %in% names(req) && !is.null(req$HTTP_ORIGIN)) {
            req_origin <- normalize_origin(as.character(req$HTTP_ORIGIN)[1L])
            cfg_origin <- normalize_origin(tryCatch(pandoraConfig$frontend$server$url, error = function(e) ""))
            cookie_allowed <- nzchar(req_origin) && nzchar(cfg_origin) && identical(req_origin, cfg_origin)
        }
        if (isTRUE(cookie_allowed)) {
            auth_token <- extract_cookie_token(req$HTTP_COOKIE, "HTTP_X_TOKEN")
        }
    }

    results <- data.frame()
    if (!is.null(auth_token) && nzchar(auth_token)) {
        results <- db.checkUserAuthToken(auth_token)
    }

    if (is.data.frame(results) && nrow(results) > 0L) {
        req$uid <- as.integer(results$uid[1])
        req$sid <- results$id[1]
        req$salt <- results$salt[1]
        req$account_type <- if ("account_type" %in% names(results)) as.integer(results$account_type[1]) else 2L
        req$is_admin <- if ("is_admin" %in% names(results)) isTRUE(results$is_admin[1]) else identical(req$account_type, 1L)
        req$auth_type <- if ("auth_type" %in% names(results)) as.character(results$auth_type[1]) else "session"
        options(pandora.current_uid = req$uid)
        plumber::forward()
    } else {
        options(pandora.current_uid = NULL)
        if (current_route %in% route_whitelist) {
            plumber::forward()
        } else {
            res$status <- 401L # Unauthorized
            return(list(status = "error", description = "Authentication required"))
        }
    }
}

