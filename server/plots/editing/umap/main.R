source(paste0("server/", SERVER_NAME, "/functions/heatmap.R"))
source(paste0("server/", SERVER_NAME, "/editing/functions/clustering.R"))
source(paste0("server/", SERVER_NAME, "/editing/umap/functions/index.R"))

## POST & GET Declarations
pandora$handle$plots$editing$umap = list()
source(paste0("server/", SERVER_NAME, "/editing/umap/api/index.R"))
