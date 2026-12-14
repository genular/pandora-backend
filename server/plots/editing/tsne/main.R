## Load shared heatmap and clustering functions files
source(paste0("server/",SERVER_NAME,"/functions/heatmap.R"))
source(paste0("server/",SERVER_NAME,"/editing/functions/clustering.R"))
source(paste0("server/",SERVER_NAME,"/editing/tsne/functions/index.R"))

## POST & GET Declarations
pandora$handle$plots$editing$tsne = list()
source(paste0("server/",SERVER_NAME,"/editing/tsne/api/index.R"))
