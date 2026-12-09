p_load(jsonlite)
p_load(digest)
p_load(rmarkdown)
p_load(knitr)

if (is.null(pandora$handle$plots$exploration)) {
    pandora$handle$plots$exploration <- list()
}

ms_server_name <- if (exists("SERVER_NAME", inherits = TRUE) && dir.exists(paste0("server/", SERVER_NAME, "/manuscript"))) {
    SERVER_NAME
} else {
    "plots"
}

source(paste0("server/", ms_server_name, "/manuscript/functions/index.R"))
source(paste0("server/", ms_server_name, "/manuscript/api/index.R"))
