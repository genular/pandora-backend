#' @get /apps/pandora/dataset/multiClass
pandora$handle$plots$stats$multiClass <- expression(
    function(req, res, ...){
        if (!pandora_require_admin(req, res)) {
            return(list(status = "error", message = "Forbidden"))
        }
        status <- "success"
        args <- as.list(match.call())

        resampleID <- NULL 
        if("resampleID" %in% names(args)){
            resampleID <- as.numeric(args$resampleID)
        }
        
        column_name <- NULL 
        if("column_name" %in% names(args)){
            column_name <- as.numeric(args$column_name)
        }

        return(list(
            status = status,
            data = resampleID
        ))
    }
)

#' @get /apps/pandora/dataset/twoClass
pandora$handle$plots$stats$twoClass <- expression(
    function(req, res, ...){
        if (!pandora_require_admin(req, res)) {
            return(list(status = "error", message = "Forbidden"))
        }
        return(list(
            status = "error",
            message = "Deprecated legacy endpoint; use /plots/distribution/render-plot.",
            data = list(categories = c("Training", "Testing"), series = list())
        ))
    }
)
