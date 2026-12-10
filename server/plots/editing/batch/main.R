p_load(digest)
p_load(jsonlite)
p_load(stringr)
p_load(car)
p_load(vegan)
p_load(plyr)

## POST declarations for exploratory batch variance audit (PVCA-lite, PERMANOVA & confounding) (Point 2B)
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

pandora$handle$plots$editing$batch <- list()

.pandora_batch_srv <- if (exists("SERVER_NAME", inherits = TRUE) && nzchar(as.character(SERVER_NAME)[1L])) {
    as.character(SERVER_NAME)[1L]
} else {
    "plots"
}
source(paste0("server/", .pandora_batch_srv, "/editing/batch/functions/index.R"))
source(paste0("server/", .pandora_batch_srv, "/editing/batch/api/index.R"))
rm(.pandora_batch_srv)
