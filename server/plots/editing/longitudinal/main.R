p_load(digest)
p_load(jsonlite)
p_load(stringr)
p_load(ggplot2)
p_load(data.table)
p_load(plyr)

## POST declarations for longitudinal paired-delta preview & CSV export (Point 1B)
if (!exists("pandora", inherits = TRUE) || is.null(pandora)) {
    pandora <- list()
}
if (is.null(pandora$handle)) {
    pandora$handle <- list()
}
if (is.null(pandora$handle$plots)) {
    pandora$handle$plots <- list()
}
if (is.null(pandora$handle$plots$editing)) {
    pandora$handle$plots$editing <- list()
}

pandora$handle$plots$editing$longitudinal <- list()

.pandora_long_srv <- if (exists("SERVER_NAME", inherits = TRUE) && nzchar(as.character(SERVER_NAME)[1L])) {
    as.character(SERVER_NAME)[1L]
} else {
    "plots"
}
source(paste0("server/", .pandora_long_srv, "/editing/longitudinal/functions/index.R"))
source(paste0("server/", .pandora_long_srv, "/editing/longitudinal/api/index.R"))
rm(.pandora_long_srv)
