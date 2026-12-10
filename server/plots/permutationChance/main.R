p_load(ggplot2)
p_load(RColorBrewer)
p_load(digest)
p_load(parallel)
p_load(pROC)
p_load(R.utils)
p_load(data.table)

# NEVER attach `pls` (avoids masking stats::loadings); use pls::plsr() via namespace only.

if (is.null(pandora$handle$plots$exploration)) {
    pandora$handle$plots$exploration <- list()
}

perm_server_name <- if (exists("SERVER_NAME", inherits = TRUE) && dir.exists(paste0("server/", SERVER_NAME, "/permutationChance"))) {
    SERVER_NAME
} else {
    "plots"
}

source(paste0("server/", perm_server_name, "/permutationChance/functions/index.R"))
source(paste0("server/", perm_server_name, "/permutationChance/functions/learning_curve.R"))
source(paste0("server/", perm_server_name, "/permutationChance/api/index.R"))
source(paste0("server/", perm_server_name, "/permutationChance/api/learning_curve_api.R"))
