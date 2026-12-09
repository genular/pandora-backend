#' @get /analysis/other/sam/renderOptions
pandora$handle$analysis$other$sam$renderOptions <- expression(
    function(){
        data <- list()

        data$deltaInput <- list(value = 0.01, min = 0.01, max = 10, step = 0.01)

        data$responseType_array <- list(
            list(title = "Two class unpaired", value="Two class unpaired"),
            list(title = "Multiclass", value="Multiclass"),
            list(title = "Quantitative", value="Quantitative"),
            list(title = "One class", value="One class"),
            list(title = "Pattern discovery", value="Pattern discovery")
        )

        data$testStatistic <- list(
            list(title="T-statistic", value="standard"),
            list(title="Wilcoxon", value="wilcoxon")
        )

        data$centerArrays <- list(
             list(title="Yes", value="Yes"),
             list(title="No", value="No")
        )

        data$analysisType <- list(
            list(title="Standard (genes)", value="Standard")
        )
        data$timeSummaryType <- list(
             list(title="Slope", value="slope"),
             list(title="Signed Area", value="signed.area")
        )

        data$numberOfNeighbors <- list(value = 10, min = 1, max = 50, step = 1)
        data$nperms <- list(value = 100, min = 25, max = 5000, step = 5)
        data$random_seed <- sample(1000:10000, 1)

        return(list(
            status = "success",
            message = data
        ))
    }
)

#' @get /analysis/other/sam/renderPlot
pandora$handle$analysis$other$sam$renderPlot <- expression(
    function(req, res, ...){
        args <- as.list(match.call())

        resampleID <- 0
        if("resampleID" %in% names(args)){
            resampleID <- as.numeric(args$resampleID)
        }

        settings <- NULL
        if("settings" %in% names(args)){
            settings <- jsonlite::fromJSON(RCurl::base64Decode(URLdecode(args$settings)))
        }

        ## Get JOB and its Info from database (resolve RFE shadow parent to child resample if needed)
        resampleDetails <- db.apps.getFeatureSetData(resampleID)
        if (is.null(resampleDetails) || length(resampleDetails) == 0L) {
            return(list(status = "error", message = "Resample not found."))
        }
        if (!is.null(resampleDetails[[1]]$resampleChildID)) {
            childDetails <- db.apps.getFeatureSetData(resampleDetails[[1]]$resampleChildID)
            if (!is.null(childDetails) && length(childDetails) > 0L) {
                resampleDetails <- childDetails
            }
        }

        ## Download dataset if not downloaded already
        resamplePath <- downloadDataset(resampleDetails[[1]]$remotePathMain)
        if (isFALSE(resamplePath) || is.na(resamplePath)) {
            return(list(status = "error", message = "Cannot locate and load dataset file."))
        }

        dataset <- loadDataFromFileSystem(resamplePath, retype = FALSE)
        outcome_col <- as.character(resampleDetails[[1]]$outcome$remapped[1])
        feat_remapped <- as.character(resampleDetails[[1]]$features$remapped)
        feat_original <- as.character(resampleDetails[[1]]$features$original)

        raw_y <- dataset[[outcome_col]]
        n <- nrow(dataset)
        rownames(dataset) <- paste0(seq_len(n), "_", as.character(raw_y))

        ## Drop all columns that are not in analyzed feature set of the resample (preserve data.frame)
        keep_feats <- intersect(feat_remapped, names(dataset))
        if (length(keep_feats) < 1L) {
            return(list(status = "error", message = "No analyzed features found in dataset."))
        }
        data <- dataset[, keep_feats, drop = FALSE]

        ## Coerce features to numeric and drop all-NA / constant (zero-variance) columns so samr::samr never divides 0/0
        for (cn in names(data)) {
            if (!is.numeric(data[[cn]])) {
                data[[cn]] <- suppressWarnings(as.numeric(as.character(data[[cn]])))
            }
        }
        valid_num_cols <- vapply(data, function(col) {
            vx <- stats::var(col, na.rm = TRUE)
            is.finite(vx) && vx > 0
        }, logical(1))
        data <- data[, valid_num_cols, drop = FALSE]
        if (ncol(data) < 1L) {
            return(list(status = "error", message = "No valid non-constant numeric features available for SAM."))
        }

        ## Rename columns back to original names
        names(data) <- plyr::mapvalues(names(data), from = feat_remapped, to = feat_original, warn_missing = FALSE)

        x_mat <- t(as.matrix(data))
        storage.mode(x_mat) <- "double"

        resp_type <- if (!is.null(settings$responseType_array)) as.character(settings$responseType_array) else "Two class unpaired"
        supported_resp_types <- c("Two class unpaired", "Multiclass", "Quantitative", "One class", "Pattern discovery")
        if (!(resp_type %in% supported_resp_types)) {
            return(list(status = "error", message = paste0("Unsupported SAM response type '", resp_type, "' for single-outcome dataset.")))
        }

        non_na_raw_y <- raw_y[!is.na(raw_y) & trimws(as.character(raw_y)) != ""]
        n_distinct_classes <- length(unique(as.character(non_na_raw_y)))

        # Auto-harmonize Two class unpaired <-> Multiclass with actual outcome class count so defaults never crash
        if (resp_type == "Two class unpaired" && n_distinct_classes >= 3L) {
            resp_type <- "Multiclass"
            settings$responseType_array <- "Multiclass"
        } else if (resp_type == "Multiclass" && n_distinct_classes == 2L) {
            resp_type <- "Two class unpaired"
            settings$responseType_array <- "Two class unpaired"
        }

        # Encode y according to samr::samr() specification for resp.type (factors cause errors in samr)
        raw_y_clean <- ifelse(is.na(raw_y) | trimws(as.character(raw_y)) == "", NA_character_, as.character(raw_y))
        class_levels <- stringr::str_sort(unique(raw_y_clean[!is.na(raw_y_clean)]), numeric = TRUE)

        sam_y <- if (resp_type == "Quantitative") {
            suppressWarnings(as.numeric(raw_y_clean))
        } else if (resp_type %in% c("Two class unpaired", "Multiclass")) {
            if (length(class_levels) < 2L) {
                return(list(status = "error", message = "Outcome column must have at least 2 distinct classes for SAM."))
            }
            as.integer(factor(raw_y_clean, levels = class_levels))
        } else if (resp_type == "One class") {
            rep(1L, ncol(x_mat))
        } else if (resp_type == "Pattern discovery") {
            NULL
        } else {
            raw_y_clean
        }

        # Filter samples with NA outcome for supervised SAM response types
        if (!is.null(sam_y) && any(is.na(sam_y))) {
            keep_samples <- !is.na(sam_y)
            x_mat <- x_mat[, keep_samples, drop = FALSE]
            sam_y <- sam_y[keep_samples]
        }

        if (resp_type == "Quantitative" && (length(sam_y) < 3L || length(unique(sam_y)) < 2L)) {
            return(list(status = "error", message = "Quantitative SAM requires a numeric outcome column with at least 2 distinct numeric values."))
        }

        center_arrays <- identical(settings$centerArrays, "Yes") || isTRUE(settings$centerArrays)
        nperms_val <- if (is.list(settings$nperms)) settings$nperms$value else settings$nperms
        knn_val <- if (is.list(settings$numberOfNeighbors)) settings$numberOfNeighbors$value else settings$numberOfNeighbors
        delta_val <- if (is.list(settings$deltaInput)) settings$deltaInput$value else settings$deltaInput

        # Use logged2 = TRUE automatically when negative/centered feature values exist so fold-change never divides across negative numbers
        use_logged2 <- isTRUE(center_arrays) || any(x_mat < 0, na.rm = TRUE)

        contrast_info <- list(
            response_type = resp_type,
            logged2_used = use_logged2,
            classes = class_levels,
            direction_note = if (resp_type == "Two class unpaired" && length(class_levels) >= 2L) {
                paste0("UP = higher in '", class_levels[2], "' vs '", class_levels[1], "'  |  DOWN = lower in '", class_levels[2], "' vs '", class_levels[1], "'")
            } else if (resp_type == "Multiclass") {
                paste0("Multiclass SAM contrast across ", length(class_levels), " groups (", paste(class_levels, collapse = ", "), ")")
            } else if (resp_type == "Quantitative") {
                "UP = positive association with outcome  |  DOWN = negative association with outcome"
            } else {
                paste0("SAM response mode: ", resp_type)
            }
        )

        sam_data <- list(
            x = x_mat,
            y = sam_y,
            geneid = row.names(x_mat),
            genenames = row.names(x_mat),
            logged2 = use_logged2,
            censoring.status = NULL,
            ## Eigengene to be used (just for resp.type="Pattern discovery")
            eigengene.number = if (resp_type == "Pattern discovery") 1L else NULL,
            imputedX = NULL,
            originalX = NULL
        )

        ## Correlates a large number of features (eg genes) with an outcome variable
        ## https://cran.r-project.org/web/packages/samr/samr.pdf
        SAM <- samr::samr(
            sam_data,
            resp.type = resp_type,
            s0.perc = NULL,
            nperms = as.integer(nperms_val),
            center.arrays = center_arrays,
            testStatistic = if (!is.null(settings$testStatistic) && nzchar(as.character(settings$testStatistic)[1])) as.character(settings$testStatistic)[1] else "standard",
            time.summary.type = if (!is.null(settings$timeSummaryType) && nzchar(as.character(settings$timeSummaryType)[1])) as.character(settings$timeSummaryType)[1] else "slope",
            regression.method = "standard",
            random.seed = settings$random_seed,
            knn.neighbors = min(as.integer(knn_val), max(1L, nrow(x_mat) - 1L))
        )

        pv <- samr::samr.pvalues.from.perms(SAM$tt, SAM$ttstar)
        delta.table <- samr::samr.compute.delta.table(SAM, min.foldchange = 0)
        siggenes.table <- samr::samr.compute.siggenes.table(SAM, as.numeric(delta_val), sam_data, delta.table)

        to_gene_df <- function(g_obj, status_lbl) {
            if (is.null(g_obj) || length(g_obj) == 0L) return(NULL)
            if (!is.matrix(g_obj) && !is.data.frame(g_obj)) {
                g_obj <- matrix(g_obj, nrow = 1L, dimnames = list(NULL, names(g_obj)))
            }
            df <- as.data.frame(g_obj, stringsAsFactors = FALSE)
            if (nrow(df) == 0L) return(NULL)
            df$status <- status_lbl
            return(df)
        }

        data_up <- if (!is.null(siggenes.table$ngenes.up) && siggenes.table$ngenes.up > 0L) {
            to_gene_df(siggenes.table$genes.up, "UP")
        } else {
            NULL
        }
        data_down <- if (!is.null(siggenes.table$ngenes.lo) && siggenes.table$ngenes.lo > 0L) {
            to_gene_df(siggenes.table$genes.lo, "DOWN")
        } else {
            NULL
        }

        rename_from <- c("Row", "Gene ID", "Gene Name", "Score(d)", "Numerator(r)", "Denominator(s+s0)", "Fold Change", "q-value(%)", "status")
        rename_to <- c("row", "gene_id", "gene_name", "score", "numerator", "denominator", "fold_change", "q_value", "status")

        if (is.null(data_up) && is.null(data_down)) {
            output <- data.frame(
                row = numeric(0),
                gene_id = character(0),
                gene_name = character(0),
                score = numeric(0),
                numerator = numeric(0),
                denominator = numeric(0),
                fold_change = numeric(0),
                q_value = numeric(0),
                status = character(0),
                stringsAsFactors = FALSE
            )
        } else {
            output <- dplyr::bind_rows(data_up, data_down)
            names(output) <- plyr::mapvalues(names(output), from = rename_from, to = rename_to, warn_missing = FALSE)
            numeric_cols <- intersect(c("row", "score", "numerator", "denominator", "fold_change", "q_value"), names(output))
            for (col_nm in numeric_cols) {
                output[[col_nm]] <- suppressWarnings(as.numeric(output[[col_nm]]))
            }
        }

        n_up <- if (!is.null(data_up) && is.data.frame(data_up)) nrow(data_up) else 0L
        n_down <- if (!is.null(data_down) && is.data.frame(data_down)) nrow(data_down) else 0L
        pandora_log_user(
            uid = req$uid,
            channel = "analysis",
            level = "SUCCESS",
            scope = if (!is.null(selectedFileID)) pandora_resolve_file_label(selectedFileID) else "SAM",
            event = "analysis.sam.done",
            message = sprintf(
                "Completed SAM differential analysis - %d significant features (%d up-regulated, %d down-regulated)",
                n_up + n_down,
                n_up,
                n_down
            ),
            duration_ms = if (!is.null(req$t0_elapsed)) round((proc.time()[["elapsed"]] - req$t0_elapsed) * 1000) else NULL
        )
        req$.pandora_logged_custom <- TRUE

        return(list(
            status = "success",
            message = list(
                pv = pv,
                sig_table = output,
                request = settings,
                contrast_info = contrast_info
            )
        ))
    }
)
