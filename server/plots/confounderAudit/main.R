# Point 2C: Confounder & Clinical Covariate Independence Auditor module loader
# Keep arm, car, sandwich, lmtest, nnet, pROC, survival, and stringr unattached to avoid masking
# dplyr/stats verbs and minimize idle worker RSS; invoke them strictly via pkg::fn() at request time.

if (is.null(pandora$handle$plots$exploration)) {
    pandora$handle$plots$exploration <- list()
}

conf_server_name <- if (exists("SERVER_NAME", inherits = TRUE) && dir.exists(paste0("server/", SERVER_NAME, "/confounderAudit"))) {
    SERVER_NAME
} else {
    "plots"
}

source(paste0("server/", conf_server_name, "/confounderAudit/functions/index.R"))
source(paste0("server/", conf_server_name, "/confounderAudit/api/index.R"))
