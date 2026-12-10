p_load(jsonlite)
p_load(digest)
p_load(data.table)

if (is.null(pandora$handle$plots)) {
    pandora$handle$plots <- list()
}
if (is.null(pandora$handle$plots$assistant)) {
    pandora$handle$plots$assistant <- list()
}

assistant_server_name <- if (exists("SERVER_NAME", inherits = TRUE) && dir.exists(paste0("server/", SERVER_NAME, "/assistant"))) {
    SERVER_NAME
} else {
    "plots"
}

source(paste0("server/", assistant_server_name, "/assistant/api/index.R"))
