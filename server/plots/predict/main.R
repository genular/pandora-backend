p_load(caret)
p_load(pROC)
p_load(R.utils)
p_load(digest)
p_load(jsonlite)
p_load(plyr)

if (!exists("caretPredict", mode = "function")) {
    source("cron/functions/caretPredict.R")
}

## POST & GET Declarations
if (is.null(pandora$handle$plots$exploration)) {
    pandora$handle$plots$exploration <- list()
}
source(paste0("server/", SERVER_NAME, "/predict/api/index.R"))
