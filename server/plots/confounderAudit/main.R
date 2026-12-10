# Point 2C: Confounder & Clinical Covariate Independence Auditor module loader
p_load(ggplot2)
p_load(pROC)
p_load(survival)
p_load(digest)
p_load(data.table)

# Keep arm, car, sandwich, lmtest, nnet, and stringr unattached to avoid masking dplyr/stats verbs;
# invoke them strictly via pkg::fn() namespace qualification.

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
