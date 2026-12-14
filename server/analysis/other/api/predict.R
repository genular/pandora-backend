#' @get /analysis/other/predict/catboost/renderOptions
pandora$handle$analysis$other$predict$catboost$renderOptions <- expression(
    function(req = NULL, res = NULL, ...){
        data <- list()

        data$kFolds <-list(value= 5, min= 1, max= 10, step= 1)
        data$cvRepeats <-list(value= 3, min= 1, max= 10, step= 1)
        data$tuneLength <-list(value= 5, min= 1, max= 10, step= 1)
        data$random_seed <- sample(1000:10000, 1)

        return(list(
            status = "success",
            message = data
        ))
    }
)

#' @get /analysis/other/predict/catboost/submit
pandora$handle$analysis$other$predict$catboost$submit <- expression(
    function(req, res, ...){
        suppressPackageStartupMessages({
            p_load(caret, dplyr, tibble, tidyr, pROC, PRROC)
        })
        args <- as.list(match.call())

        null_payload <- function(status = FALSE, message = "", error = NULL) {
            out <- list(
                status = status,
                message = message,
                training_model = NULL,
                prediction = NULL,
                importance = NULL,
                roc = NULL,
                auc = NULL
            )
            if (!is.null(error)) {
                out$error <- error
            }
            out
        }

        extract_setting_int <- function(val, default_v, min_v, max_v) {
            if (is.list(val) && !is.null(val$value)) {
                val <- val$value
            }
            num <- suppressWarnings(as.integer(val)[1])
            if (is.na(num)) {
                return(as.integer(default_v))
            }
            max(as.integer(min_v), min(as.integer(max_v), num))
        }

        resampleID <- suppressWarnings(as.integer(if ("resampleID" %in% names(args)) args$resampleID else 0)[1])
        if (!pandora_assert_owns_resamples(req, res, resampleID)) {
            return(null_payload(FALSE, if (identical(res$status, 401L)) "Authentication required" else "Forbidden"))
        }

        settings <- list()
        if ("settings" %in% names(args) && !is.null(args$settings) && nzchar(as.character(args$settings)[1])) {
            parsed_settings <- tryCatch(
                jsonlite::fromJSON(RCurl::base64Decode(URLdecode(as.character(args$settings)[1]))),
                error = function(e) list()
            )
            if (is.list(parsed_settings)) {
                settings <- parsed_settings
            }
        }

        if (!requireNamespace("catboost", quietly = TRUE) ||
            !suppressPackageStartupMessages(require("catboost", character.only = TRUE, quietly = TRUE))) {
            return(null_payload(
                status = FALSE,
                message = "catboost package is not installed",
                error = "catboost package is not installed"
            ))
        }

        k_folds <- extract_setting_int(settings$kFolds, 5L, 2L, 10L)
        cv_repeats <- extract_setting_int(settings$cvRepeats, 1L, 1L, 10L)
        tune_length <- extract_setting_int(settings$tuneLength, 3L, 1L, 10L)
        seed_val <- extract_setting_int(settings$random_seed, 1337L, 1L, 2147483647L)
        set.seed(seed_val)

        ## Get JOB and its Info from database (resolve RFE shadow parent to child resample if needed)
        resampleDetails <- db.apps.getFeatureSetData(resampleID)
        if (is.null(resampleDetails) || length(resampleDetails) == 0L) {
            return(null_payload(FALSE, "Resample not found"))
        }
        if (!is.null(resampleDetails[[1]]$resampleChildID)) {
            childDetails <- db.apps.getFeatureSetData(resampleDetails[[1]]$resampleChildID)
            if (!is.null(childDetails) && length(childDetails) > 0L) {
                resampleDetails <- childDetails
            }
        }

        dataset <- resampleDetails[[1]]
        req_uid <- suppressWarnings(as.integer(if (!is.null(req$uid)) req$uid else NA_integer_)[1L])
        ds_uid <- suppressWarnings(as.integer(if (!is.null(dataset$userID)) dataset$userID else NA_integer_)[1L])
        if (is.na(req_uid) || req_uid <= 0L) {
            res$status <- 401L
            return(null_payload(FALSE, "Authentication required"))
        }
        if (is.na(ds_uid) || ds_uid != req_uid) {
            res$status <- 403L
            return(null_payload(FALSE, "Forbidden"))
        }

        if (is.null(dataset$remotePathTrain) || is.na(dataset$remotePathTrain) || !nzchar(as.character(dataset$remotePathTrain)) ||
            is.null(dataset$remotePathTest) || is.na(dataset$remotePathTest) || !nzchar(as.character(dataset$remotePathTest))) {
            return(null_payload(FALSE, "Training/testing files are not available for this resample"))
        }

        filePathTraining <- downloadDataset(dataset$remotePathTrain)
        filePathTesting <- downloadDataset(dataset$remotePathTest)
        if (isFALSE(filePathTraining) || is.na(filePathTraining) || isFALSE(filePathTesting) || is.na(filePathTesting)) {
            return(null_payload(FALSE, "Cannot locate and load training/testing files"))
        }

        ## Load train/test splits and coerce to data.frame
        train_df <- base::as.data.frame(loadDataFromFileSystem(filePathTraining, retype = FALSE), stringsAsFactors = FALSE)
        test_df <- base::as.data.frame(loadDataFromFileSystem(filePathTesting, retype = FALSE), stringsAsFactors = FALSE)

        outcome_col <- as.character(dataset$outcome$remapped[1])
        feat_remapped <- as.character(dataset$features$remapped)
        keep_cols <- intersect(c(feat_remapped, outcome_col), intersect(names(train_df), names(test_df)))
        if (!(outcome_col %in% keep_cols)) {
            return(null_payload(FALSE, "Outcome column not found in training/testing splits"))
        }

        train_df <- train_df[, keep_cols, drop = FALSE]
        test_df <- test_df[, keep_cols, drop = FALSE]

        ## Filter missing outcomes and coerce predictors to numeric, dropping 100%-NA training predictors
        train_df <- train_df[!is.na(train_df[[outcome_col]]) & nzchar(trimws(as.character(train_df[[outcome_col]]))), , drop = FALSE]
        test_df <- test_df[!is.na(test_df[[outcome_col]]) & nzchar(trimws(as.character(test_df[[outcome_col]]))), , drop = FALSE]
        if (nrow(train_df) < 4L || nrow(test_df) < 1L) {
            return(null_payload(FALSE, "Insufficient training or testing samples"))
        }

        pred_cols <- setdiff(keep_cols, outcome_col)
        valid_pred_cols <- character(0)
        for (pc in pred_cols) {
            tr_num <- suppressWarnings(as.numeric(as.character(train_df[[pc]])))
            te_num <- suppressWarnings(as.numeric(as.character(test_df[[pc]])))
            if (any(is.finite(tr_num))) {
                train_df[[pc]] <- tr_num
                test_df[[pc]] <- te_num
                valid_pred_cols <- c(valid_pred_cols, pc)
            }
        }
        if (length(valid_pred_cols) < 1L) {
            return(null_payload(FALSE, "No valid numeric predictors available in training data"))
        }

        train_df <- train_df[, c(valid_pred_cols, outcome_col), drop = FALSE]
        test_df <- test_df[, c(valid_pred_cols, outcome_col), drop = FALSE]
        modelData <- list(training = train_df, testing = test_df)

        ## Establish identical factor levels from training on BOTH training and testing outcome columns
        train_levels <- base::sort(base::unique(base::as.character(modelData$training[[outcome_col]])))
        if (length(train_levels) < 2L) {
            return(null_payload(FALSE, "At least 2 outcome classes are required for classification"))
        }
        modelData$training[[outcome_col]] <- base::factor(base::as.character(modelData$training[[outcome_col]]), levels = train_levels)
        modelData$testing[[outcome_col]] <- base::factor(base::as.character(modelData$testing[[outcome_col]]), levels = train_levels)

        all_mappings <- db.apps.getDatasetResamplesMappings(dataset$resampleID)
        outcome_mapping <- if (!is.null(all_mappings) && nrow(all_mappings) > 0L && "class_column" %in% names(all_mappings)) {
            all_mappings[as.character(all_mappings$class_column) == outcome_col, , drop = FALSE]
        } else {
            data.frame()
        }
        if (is.null(outcome_mapping) || nrow(outcome_mapping) == 0L) {
            outcome_mapping <- data.frame(
                id = seq_along(train_levels),
                class_remapped = train_levels,
                class_original = train_levels,
                stringsAsFactors = FALSE
            )
        }

        map_class_original <- function(cls_remapped) {
            idx <- match(as.character(cls_remapped), as.character(outcome_mapping$class_remapped))
            if (!is.na(idx) && "class_original" %in% names(outcome_mapping)) {
                as.character(outcome_mapping$class_original[idx])
            } else {
                as.character(cls_remapped)
            }
        }

        JOB_DIR <- initilizeDatasetDirectory(dataset)

        model_details <- list(
            internal_id = "catboost.caret",
            interface = "matrix",
            prob = TRUE,
            tuneLength = tune_length,
            trControl = list(
                method = if (cv_repeats > 1L) "repeatedcv" else "cv",
                number = k_folds,
                repeats = cv_repeats,
                allowParallel = FALSE,
                verboseIter = FALSE
            ),
            process_timeout = 300,
            ## https://github.com/catboost/catboost/blob/master/catboost/R-package/R/catboost.R
            model_specific_args = list(
                logging_level = "Silent",
                train_dir = JOB_DIR,
                save_snapshot = FALSE,
                allow_writing_files = FALSE,
                thread_count = 1
            )
        )

        # Pass dataset$preProcess so preprocessing is fitted inside resampling folds (leak-free Option B)
        trainModel <- caretTrainModel(
            modelData$training,
            model_details,
            "classification",
            outcome_col,
            dataset$preProcess,
            dataset$resampleID,
            JOB_DIR
        )
        if (!isTRUE(trainModel$status)) {
            return(null_payload(FALSE, paste0("CatBoost training failed: ", as.character(trainModel$data)[1])))
        }

        ## Variable importance enriched with original feature and class names
        imp_df <- prepareVariableImportance(trainModel$data, outcome_mapping)
        if (!is.null(imp_df) && is.data.frame(imp_df) && nrow(imp_df) > 0L) {
            feat_map <- dataset$features
            if (!is.null(feat_map) && is.data.frame(feat_map) && all(c("remapped", "original") %in% names(feat_map))) {
                f_idx <- match(as.character(imp_df$feature_name), as.character(feat_map$remapped))
                imp_df$feature_original <- ifelse(!is.na(f_idx), as.character(feat_map$original[f_idx]), as.character(imp_df$feature_name))
            } else {
                imp_df$feature_original <- as.character(imp_df$feature_name)
            }
            if ("drm_id" %in% names(imp_df)) {
                c_idx <- match(as.integer(imp_df$drm_id), as.integer(outcome_mapping$id))
                imp_df$class_original <- ifelse(
                    as.integer(imp_df$drm_id) == 0L,
                    "Overall",
                    ifelse(!is.na(c_idx), as.character(outcome_mapping$class_original[c_idx]), as.character(imp_df$drm_id))
                )
            }
        }

        ## Test-set prediction
        pred_obj <- caretPredict(trainModel$data, modelData$testing, outcome_col, model_details)
        if (!isTRUE(pred_obj$status)) {
            return(null_payload(FALSE, paste0("CatBoost prediction failed: ", as.character(pred_obj$error)[1])))
        }

        prob_df <- NULL
        if (identical(pred_obj$type, "prob")) {
            prob_df <- as.data.frame(pred_obj$predictions, check.names = FALSE)
            pred_chr <- apply(as.matrix(prob_df), 1, function(r) {
                if (all(is.na(r))) return(NA_character_)
                colnames(prob_df)[which.max(r)]
            })
            predictionProcessed <- factor(pred_chr, levels = train_levels)
        } else {
            predictionProcessed <- factor(as.character(pred_obj$predictions), levels = train_levels)
        }

        cm_res <- getConfusionMatrix(predictionProcessed, modelData$testing[[outcome_col]], model_details)
        pr_res <- getPostResample(predictionProcessed, modelData$testing[[outcome_col]], model_details)

        roc_curves_list <- list()
        auc_per_class <- list()
        multiclass_auc_val <- NULL
        pr_auc_per_class <- list()

        if (identical(pred_obj$type, "prob") && !is.null(prob_df)) {
            for (cls in train_levels) {
                if (!(cls %in% colnames(prob_df))) {
                    next
                }
                cls_orig <- map_class_original(cls)
                auc_res <- compute_auc_for_class(cls, prob_df, modelData$testing[[outcome_col]])
                if (isTRUE(auc_res$status) && !is.null(auc_res$data)) {
                    ci_vals <- tryCatch(
                        as.numeric(pROC::ci.auc(auc_res$data$ROC, method = "delong")),
                        error = function(e) c(NA_real_, NA_real_, NA_real_)
                    )
                    auc_per_class[[cls]] <- list(
                        class = cls,
                        class_original = cls_orig,
                        auc = as.numeric(auc_res$data$AUC),
                        ci_lower = as.numeric(ci_vals[1]),
                        ci_upper = as.numeric(ci_vals[3])
                    )
                }
                roc_res <- compute_roc_df(cls, prob_df, modelData$testing[[outcome_col]])
                if (is.null(roc_res$error) && !is.null(roc_res$roc_df)) {
                    roc_curves_list[[cls]] <- data.frame(
                        class = rep(cls, nrow(roc_res$roc_df)),
                        class_original = rep(cls_orig, nrow(roc_res$roc_df)),
                        fpr = as.numeric(roc_res$roc_df$spec),
                        tpr = as.numeric(roc_res$roc_df$sens),
                        stringsAsFactors = FALSE
                    )
                }
            }
            if (length(train_levels) >= 3L) {
                mc_res <- compute_multiclass_auc(modelData$testing[[outcome_col]], prob_df)
                if (isTRUE(mc_res$status) && !is.null(mc_res$data$AUC)) {
                    multiclass_auc_val <- as.numeric(mc_res$data$AUC)
                }
            }
            pr_auc_res <- getPrAUC(prob_df, modelData$testing[[outcome_col]], modelData, outcome_mapping, model_details)
            if (isTRUE(pr_auc_res$status) && length(pr_auc_res$data) > 0L) {
                for (cls_nm in names(pr_auc_res$data)) {
                    pr_obj <- pr_auc_res$data[[cls_nm]]
                    if (!is.null(pr_obj$auc.integral)) {
                        pr_auc_per_class[[cls_nm]] <- as.numeric(pr_obj$auc.integral)
                    }
                }
            }
        }

        cache_dir <- if (exists("resolve_plots_cache_dir", mode = "function")) {
            resolve_plots_cache_dir()
        } else if (exists("get_plots_cache_dir", mode = "function")) {
            get_plots_cache_dir()
        } else {
            tempdir(check = TRUE)
        }
        save_hash <- pandora_make_scoped_hash(
            list(tag = "catboost", rid = dataset$resampleID, k = k_folds, r = cv_repeats, t = tune_length, s = seed_val),
            uid = req_uid,
            prefix = "catboost_",
            hex_len = 40L
        )
        bundle <- list(
            trainModel = trainModel,
            prediction = pred_obj,
            importance = imp_df,
            outcome_mapping = outcome_mapping
        )
        rds_out <- file.path(cache_dir, paste0(save_hash, ".rds"))
        rdata_out <- file.path(cache_dir, paste0(save_hash, ".Rdata"))
        if (exists("atomicSaveRDS", mode = "function")) {
            tryCatch(atomicSaveRDS(bundle, rds_out), error = function(e) NULL)
        }
        if (exists("saveCachedList", mode = "function")) {
            tryCatch(saveCachedList(rdata_out, bundle), error = function(e) NULL)
            try(pandora_register_temp_artifact(req_uid, rdata_out, "application/octet-stream", save_hash), silent = TRUE)
        }

        sanitize_non_finite <- function(x) {
            if (is.null(x)) {
                return(NULL)
            }
            if (is.data.frame(x)) {
                for (cn in names(x)) {
                    col <- x[[cn]]
                    if (is.numeric(col)) {
                        bad <- !is.finite(col)
                        if (any(bad)) {
                            x[[cn]][bad] <- if (is.integer(col)) NA_integer_ else NA_real_
                        }
                    }
                }
                return(x)
            }
            if (is.matrix(x)) {
                if (is.numeric(x)) {
                    bad <- !is.finite(x)
                    if (any(bad)) {
                        x[bad] <- if (is.integer(x)) NA_integer_ else NA_real_
                    }
                }
                return(x)
            }
            if (is.list(x)) {
                out <- lapply(x, sanitize_non_finite)
                names(out) <- names(x)
                return(out)
            }
            if (is.numeric(x) && length(x) > 0L) {
                bad <- !is.finite(x)
                if (any(bad)) {
                    x[bad] <- if (is.integer(x)) NA_integer_ else NA_real_
                }
            }
            x
        }

        cm_payload <- NULL
        if (isTRUE(cm_res$status) && !is.null(cm_res$data)) {
            by_cls <- if (is.matrix(cm_res$data$byClass)) {
                as.data.frame(cm_res$data$byClass, check.names = FALSE)
            } else {
                as.list(cm_res$data$byClass)
            }
            cm_payload <- sanitize_non_finite(list(
                overall = as.list(cm_res$data$overall),
                byClass = by_cls,
                table = as.data.frame.matrix(cm_res$data$table)
            ))
        }

        cb_acc <- if (isTRUE(pr_res$status) && !is.null(pr_res$data["Accuracy"])) suppressWarnings(as.numeric(pr_res$data["Accuracy"])) else NA_real_
        cb_acc_txt <- if (is.finite(cb_acc)) sprintf(" - Holdout Accuracy: %.1f%%", cb_acc * 100) else ""
        pandora_log_user(
            uid = req$uid,
            channel = "analysis",
            level = "SUCCESS",
            scope = pandora_resolve_resample_scope(dataset$resampleID),
            event = "analysis.catboost.done",
            message = sprintf(
                "Trained & evaluated CatBoost (%d-fold x %d-repeat CV, %d train / %d test samples)%s",
                as.integer(k_folds),
                as.integer(cv_repeats),
                nrow(modelData$training),
                nrow(modelData$testing),
                cb_acc_txt
            ),
            duration_ms = if (!is.null(req$t0_elapsed)) round((proc.time()[["elapsed"]] - req$t0_elapsed) * 1000) else NULL
        )
        req$.pandora_logged_custom <- TRUE

        return(sanitize_non_finite(list(
            status = TRUE,
            message = "CatBoost model trained and evaluated successfully",
            training_model = list(
                method = "catboost.caret",
                modelType = trainModel$data$modelType,
                metric = trainModel$data$metric,
                bestTune = as.list(trainModel$data$bestTune),
                results = trainModel$data$results,
                levels = train_levels,
                kFolds = k_folds,
                cvRepeats = cv_repeats,
                tuneLength = tune_length,
                saveObjectHash = save_hash
            ),
            prediction = list(
                type = pred_obj$type,
                predicted = as.character(predictionProcessed),
                observed = as.character(modelData$testing[[outcome_col]]),
                probabilities = prob_df,
                postResample = if (isTRUE(pr_res$status)) as.list(pr_res$data) else NULL,
                confusionMatrix = cm_payload
            ),
            importance = imp_df,
            roc = roc_curves_list,
            auc = list(
                per_class = auc_per_class,
                multiclass = multiclass_auc_val,
                pr_auc = pr_auc_per_class
            )
        )))
    }
)
