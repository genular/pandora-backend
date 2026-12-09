require(ggplot2);
## POST & GET Declarations
pandora$handle$plots$variableImportance = list()
vi_server_name <- if (exists("SERVER_NAME", inherits = TRUE) && dir.exists(paste0("server/", SERVER_NAME, "/variableImportance"))) {
    SERVER_NAME
} else {
    "plots"
}
source(paste0("server/", vi_server_name, "/variableImportance/api/index.R"))
source(paste0("server/", vi_server_name, "/variableImportance/functions/consensus.R"))
source(paste0("server/", vi_server_name, "/variableImportance/api/consensus.R"))
