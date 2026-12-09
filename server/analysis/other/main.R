## POST & GET Declarations
pandora$handle$analysis$other = list(sam = list(), predict = list(catboost=list()))
source(paste0("server/",SERVER_NAME,"/other/api/index.R"))
source(paste0("server/",SERVER_NAME,"/other/api/sam.R"))

## Ensure ML & data helpers required by predict/caretPredict/postProcessModel are available
p_load(caret, dplyr, tibble, tidyr, pROC, PRROC)

## Include helpers to make predictions
source("cron/functions/helpers.R")
source("cron/functions/caretPredict.R")
source("cron/functions/postProcessModel.R")
source("cron/functions/preProcessDataset.R")

source(paste0("server/",SERVER_NAME,"/other/api/predict.R"))
