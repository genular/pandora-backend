if (!exists("predictSurvivalModel", mode = "function") && file.exists("cron/functions/survivalModels.R")) {
    tryCatch(source("cron/functions/survivalModels.R"), error = function(e) {
        cat("===> WARNING (modelInterpretation): Could not source survivalModels.R:", conditionMessage(e), "\n")
    })
}

source(paste0("server/", SERVER_NAME, "/modelInterpretation/functions/predictor.R"))
source(paste0("server/", SERVER_NAME, "/modelInterpretation/functions/structured.R"))
source(paste0("server/", SERVER_NAME, "/modelInterpretation/functions/index.R"))

## POST & GET Declarations
pandora$handle$plots$modelInterpretation = list()
source(paste0("server/", SERVER_NAME, "/modelInterpretation/api/index.R"))
