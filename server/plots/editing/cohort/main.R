p_load(digest)
p_load(jsonlite)
p_load(plyr)

## POST & GET Declarations (safe whether sourced from server/plots/index.R or editing/main.R)
if (is.null(pandora$handle$plots$editing)) {
    pandora$handle$plots$editing <- list()
}
pandora$handle$plots$editing$cohort <- list()
source(paste0("server/", SERVER_NAME, "/editing/cohort/api/index.R"))
