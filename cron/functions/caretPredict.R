#' @title Generate a specification for fitting a caret model
#' @description A caret model specificaiton consists of 2 parts: a model (as a string) and the argments to the train call for fitting that model
#' @param method the modeling method to pass to caret::train
#' @return a list of lists
#' @examples
#' caretModelSpec("rf", tuneLength=5, preProcess="ica")
caretModelSpec <- function(methodInclude="rf", ...){
    if (identical(methodInclude, "catboost.caret")) {
        ## Return R list/model definition via namespace lookup without requiring attached search path
        if (requireNamespace("catboost", quietly = TRUE)) {
            methodInclude <- utils::getFromNamespace("catboost.caret", "catboost")
        } else if (exists("catboost.caret", mode = "list")) {
            methodInclude <- base::get("catboost.caret")
        } else {
            stop("catboost package is not installed")
        }
    }
    out <- c(list(method=methodInclude), list(...))
    return(out)
}

#' @title Check that the trainControl object supplied by the user is valid
#' @description This function checks the user-supplied trainControl object and makes sure it has all the required fields.
#' @param x a trainControl object.
#' @param y the target for the model. Used to determine resampling indexes.
#' @return trControl
trControlCheck <- function(x, y) {
    if (!length(x$savePredictions) == 1) {
        stop("Please pass exactly 1 argument to savePredictions, e.g. savePredictions='final'")
    }

    if (x$savePredictions == TRUE) {
        x$savePredictions <- "final"
    }

    if (!(x$savePredictions %in% c("all", "final"))) {
        x$savePredictions <- "final"
    }

    return(x)
}
#' @title Check that the trainControl has defined re-sampling indexes.
#' @description This function checks If the resampling indexes are missing, it adds them to the model.
#' @param x a trainControl object.
#' @param y the target for the model.  Used to determine resampling indexes.
#' @importFrom caret createResample createFolds createMultiFolds createDataPartition
#' @return trControl
trControlFolds <- function(x, y){
    set.seed(1337)

    if (is.null(x$index)) {
        if (x$method == "boot" | x$method == "adaptive_boot") {
            x$index <- caret::createResample(y, times = x$number, list = TRUE)
        } else if (x$method == "cv" | x$method == "adaptive_cv") {
            x$index <- caret::createFolds(y, k = x$number, list = TRUE, returnTrain = TRUE)
        } else if (x$method == "repeatedcv") {
            x$index <- caret::createMultiFolds(y, k = x$number, times = x$repeats) 

        } else if (x$method == "LGOCV" | x$method == "adaptive_LGOCV") {
            x$index <- caret::createDataPartition(y, times = x$number, p = 0.5, list = TRUE,
                groups = min(5, length(y)))
        } else {
            stop(paste0("caretList does not currently know how to handle cross-validation method='",
                x$method, "'. Please specify trControl$index manually"))
        }
    }
    return(x)
}

#' @title Create uniform seeds across model fits
#' @description Currently the seed structure is determined with the length of the 
#' seed list being number * repeats +1 and the length of all vectors B -1 being 
#' 20 * tuneLength^2 with the final vector being a single seed
#' @param ctrl trainControl object passed by the user
#' @param resampNumb the maximum number of resamples necessary
#' @return trControl
setSeeds <- function(ctrl, resampNumb){
    # resampNumb is the square of the tune-length
    B <- ctrl$number * ctrl$repeats 
    mseeds <- vector(mode = "list", length = B + 1) #length is = (n_repeats*nresampling)+1
    if(length(resampNumb) > 1){resampNumb <- max(resampNumb)}
    resampNumb <- resampNumb * 20 # hack for arbitrary scalar
    for(i in 1:B) mseeds[[i]] <- sample.int(n=resampNumb, resampNumb, replace = FALSE, prob = NULL)
    mseeds[[B+1]] <- sample.int(n=resampNumb, 1, replace = FALSE, prob = NULL)
    return(mseeds)
}

#' @title Create a list of several train models from the caret package
#' @param x a character vector of caret models
#' @return A list of train objects
tmpExtract <- function(x){
  if(is.null(names(x))){
    tmp <- 0
  } else if("tuneGrid" %in% names(x)){
    tmp <- nrow(x$tuneGrid)
  } else{
    tmp <- max(x$tuneLength)
  }
  return(tmp)
}

#' @title Calculate maximum number of resamples necessary
#' @param tuneList trainControl object passed by the user
#' @param model the maximum number of resamples necessary
#' @return integer
getResamplesNumber <- function(tuneList){
    suppressWarnings(tmp <- tmpExtract(tuneList))
    tmp2 <- length(unique(caret::modelLookup(tuneList$method)$parameter))

    tmp <- as.numeric(tmp)
    tmp2 <- as.numeric(tmp2)

    resamplesNumber <- max(tmp^tmp2)

    return(resamplesNumber)
}

#' @title Extracts the target variable from a set of arguments headed to the caret::train function.
#' @description This function extracts the y variable from a set of arguments headed to a caret::train model.  Since there are 2 methods to call caret::train, this function also has 2 methods.
#' @param ... a set of arguments, as in the caret::train function
extractCaretTarget <- function(...){
    UseMethod("extractCaretTarget")
}

#' @title Extracts the target variable from a set of arguments headed to the caret::train.default function.
#' @description This function extracts the y variable from a set of arguments headed to a caret::train.default model.
#' @param x an object where samples are in rows and features are in columns. This could be a simple matrix, data frame or other type (e.g. sparse matrix). See Details below.
#' @param y a numeric or factor vector containing the outcome for each sample.
#' @param ... ignored
#' @method extractCaretTarget default
extractCaretTarget.default <- function(x, y, ...){
    return(y)
}

#' @title Extracts the target variable from a set of arguments headed to the caret::train.formula function.
#' @description This function extracts the y variable from a set of arguments headed to a caret::train.formula model.
#' @param form A formula of the form y ~ x1 + x2 + ...
#' @param data Data frame from which variables specified in formula are preferentially to be taken.
#' @param ... ignored
#' @method extractCaretTarget formula
extractCaretTarget.formula <- function(form, data, ...){
    y <- stats::model.response(stats::model.frame(form, data))
    names(y) <- NULL
    return(y)
}

#' @title Pure-R SMOTE sampler using RANN::nn2 with n < 5 upsampling fallback
#' @keywords internal
pandoraSmoteSampling <- function(k_neighbors = 5L) {
    list(
        name = "pandora_smote",
        first = FALSE,
        func = function(x, y) {
            was_mat <- is.matrix(x)
            x_df <- as.data.frame(x, stringsAsFactors = FALSE, check.names = FALSE)
            y_fac <- factor(y)
            cls_tbl <- table(y_fac)
            if (length(cls_tbl) < 2L || max(cls_tbl) == min(cls_tbl)) {
                return(list(x = x, y = y))
            }

            max_n <- max(cls_tbl)
            num_cols <- names(x_df)[vapply(x_df, is.numeric, logical(1))]
            synth_x_list <- list()
            synth_y_list <- character(0)

            for (cl in names(cls_tbl)) {
                idx_cl <- which(as.character(y_fac) == cl)
                n_cur <- length(idx_cl)
                if (n_cur == 0L || n_cur >= max_n) next
                n_needed <- max_n - n_cur

                if (n_cur < 5L || length(num_cols) == 0L) {
                    up_idx <- idx_cl[sample.int(n_cur, size = n_needed, replace = TRUE)]
                    synth_x_list[[length(synth_x_list) + 1L]] <- x_df[up_idx, , drop = FALSE]
                    synth_y_list <- c(synth_y_list, rep(cl, n_needed))
                    next
                }

                X_min <- as.matrix(x_df[idx_cl, num_cols, drop = FALSE])
                storage.mode(X_min) <- "double"

                # Scratch matrix for kNN search only (original X_min NAs preserved for interpolation)
                X_knn <- X_min
                for (j in seq_len(ncol(X_knn))) {
                    col_v <- X_knn[, j]
                    fin <- is.finite(col_v)
                    if (!all(fin)) {
                        med_j <- if (any(fin)) stats::median(col_v[fin]) else 0.0
                        X_knn[!fin, j] <- med_j
                    }
                }
                col_sd <- apply(X_knn, 2L, stats::sd)
                X_scaled <- X_knn
                nz_sd <- which(is.finite(col_sd) & col_sd > 0)
                if (length(nz_sd) > 0L) {
                    X_scaled[, nz_sd] <- scale(X_knn[, nz_sd, drop = FALSE])
                }

                k_eff <- min(as.integer(k_neighbors) + 1L, n_cur)
                nn_res <- tryCatch(
                    RANN::nn2(data = X_scaled, query = X_scaled, k = k_eff),
                    error = function(e) NULL
                )
                if (is.null(nn_res) || is.null(nn_res$nn.idx)) {
                    up_idx <- idx_cl[sample.int(n_cur, size = n_needed, replace = TRUE)]
                    synth_x_list[[length(synth_x_list) + 1L]] <- x_df[up_idx, , drop = FALSE]
                    synth_y_list <- c(synth_y_list, rep(cl, n_needed))
                    next
                }

                nn_idx <- nn_res$nn.idx
                base_picks <- sample.int(n_cur, size = n_needed, replace = TRUE)
                synth_mat <- matrix(NA_real_, nrow = n_needed, ncol = ncol(X_min))
                colnames(synth_mat) <- num_cols

                for (s_i in seq_len(n_needed)) {
                    b <- base_picks[s_i]
                    cand_nns <- nn_idx[b, ]
                    cand_nns <- cand_nns[cand_nns != b]
                    if (length(cand_nns) == 0L) cand_nns <- nn_idx[b, ]
                    nb <- cand_nns[sample.int(length(cand_nns), 1L)]
                    lam <- stats::runif(1L)
                    v1 <- X_min[b, ]
                    v2 <- X_min[nb, ]
                    both_fin <- is.finite(v1) & is.finite(v2)
                    only1 <- is.finite(v1) & !is.finite(v2)
                    only2 <- !is.finite(v1) & is.finite(v2)
                    row_v <- rep(NA_real_, length(v1))
                    row_v[both_fin] <- v1[both_fin] + lam * (v2[both_fin] - v1[both_fin])
                    row_v[only1] <- v1[only1]
                    row_v[only2] <- v2[only2]
                    synth_mat[s_i, ] <- row_v
                }

                synth_df <- x_df[idx_cl[base_picks], , drop = FALSE]
                for (j in seq_along(num_cols)) {
                    synth_df[[num_cols[j]]] <- as.numeric(synth_mat[, j])
                }
                synth_x_list[[length(synth_x_list) + 1L]] <- synth_df
                synth_y_list <- c(synth_y_list, rep(cl, n_needed))
            }

            if (length(synth_x_list) == 0L) {
                return(list(x = x, y = y))
            }

            out_df <- do.call(base::rbind, c(list(x_df), synth_x_list))
            rownames(out_df) <- NULL
            out_y <- factor(c(as.character(y_fac), synth_y_list), levels = levels(y_fac))

            if (was_mat) {
                out_mat <- as.matrix(out_df)
                storage.mode(out_mat) <- "double"
                return(list(x = out_mat, y = out_y))
            }
            list(x = out_df, y = out_y)
        }
    )
}

#' @title Deterministic outcome-stratified donor/group-blocked CV folds
#' @keywords internal
pandoraGroupFolds <- function(group, y = NULL, k = 10L, repeats = 1L) {
    g_chr <- as.character(group)
    na_g <- is.na(g_chr) | !nzchar(trimws(g_chr))
    if (any(na_g)) {
        g_chr[na_g] <- paste0("__ungrouped_", seq_len(sum(na_g)))
    }
    u_groups <- unique(g_chr)
    m <- length(u_groups)
    if (m < 2L) {
        stop("Donor/group-blocked CV requires at least 2 unique groups in groupVec.")
    }
    k_eff <- max(2L, min(as.integer(k), m))
    reps <- max(1L, as.integer(repeats))

    if (!is.null(y) && length(y) == length(g_chr)) {
        if (is.numeric(y)) {
            g_means <- vapply(u_groups, function(g) {
                vals <- y[g_chr == g]
                vals <- vals[is.finite(vals)]
                if (length(vals) > 0L) mean(vals) else 0.0
            }, numeric(1))
            n_u <- length(unique(g_means))
            if (n_u >= 2L) {
                g_strata <- as.character(cut(g_means, breaks = min(5L, n_u), include.lowest = TRUE, labels = FALSE))
            } else {
                g_strata <- rep("1", m)
            }
        } else {
            y_chr <- as.character(y)
            g_strata <- vapply(u_groups, function(g) {
                vals <- y_chr[g_chr == g]
                vals <- vals[!is.na(vals)]
                if (length(vals) == 0L) return("__NA")
                tbl <- table(vals)
                names(tbl)[which.max(tbl)]
            }, character(1))
        }
    } else {
        g_strata <- rep("1", m)
    }

    index_list <- list()
    u_strata <- sort(unique(g_strata))

    for (r in seq_len(reps)) {
        set.seed(1337L + r)
        fold_assign <- integer(m)
        cursor <- 0L
        for (st in u_strata) {
            st_idx <- which(g_strata == st)
            if (length(st_idx) > 1L) {
                st_idx <- st_idx[sample.int(length(st_idx))]
            }
            for (gi in st_idx) {
                cursor <- (cursor %% k_eff) + 1L
                fold_assign[gi] <- cursor
            }
        }
        for (f in seq_len(k_eff)) {
            held_out <- u_groups[fold_assign == f]
            train_idx <- which(!(g_chr %in% held_out))
            if (length(train_idx) == 0L || length(train_idx) == length(g_chr)) {
                stop("pandoraGroupFolds produced an empty train or validation fold")
            }
            if (length(intersect(g_chr[train_idx], g_chr[-train_idx])) != 0L) {
                stop("pandoraGroupFolds detected group overlap across fold boundary")
            }
            nm <- if (reps > 1L) sprintf("Fold%02d.Rep%d", f, r) else sprintf("Fold%02d", f)
            index_list[[nm]] <- train_idx
        }
    }
    index_list
}

#' @title Wrap a caret modelInfo list to execute leak-free assay + caret + batch preprocessing inside each CV fold
#' @keywords internal
pandoraCaretWrap <- function(orig_model_info, pp_split, batch_spec = NULL) {
    wrapped <- orig_model_info
    orig_fit <- orig_model_info$fit
    orig_predict <- orig_model_info$predict
    orig_prob <- orig_model_info$prob
    orig_grid <- orig_model_info$grid
    orig_trim <- orig_model_info$trim

    # Hold transient fold metadata solely inside an isolated environment so callers can clear it before serializing .RData
    meta_env <- new.env(parent = emptyenv())
    meta_env$batch_spec <- batch_spec
    batch_spec <- NULL

    wrapped$fit <- function(x, y, wts, param, lev, last, classProbs, ...) {
        pp_res <- pandoraFitFoldPP(x, y = y, pp_split = pp_split, batch_spec = meta_env$batch_spec)
        mod_fit <- orig_fit(
            x = pp_res$x_proc, y = y, wts = wts, param = param,
            lev = lev, last = last, classProbs = classProbs, ...
        )
        attr(mod_fit, "pandora_fold_pp") <- pp_res$fold_pp
        mod_fit
    }

    wrapped$predict <- function(modelFit, newdata, preProc = NULL, submodels = NULL) {
        fold_pp <- attr(modelFit, "pandora_fold_pp")
        if (!is.null(newdata) && !is.null(fold_pp)) {
            ml <- if (!is.null(meta_env$batch_spec)) meta_env$batch_spec$meta_lookup else NULL
            newdata <- pandoraApplyFoldPP(newdata, fold_pp, meta_lookup = ml)
        }
        if ("preProc" %in% names(formals(orig_predict))) {
            orig_predict(modelFit = modelFit, newdata = newdata, preProc = preProc, submodels = submodels)
        } else {
            orig_predict(modelFit = modelFit, newdata = newdata, submodels = submodels)
        }
    }

    if (is.function(orig_prob)) {
        wrapped$prob <- function(modelFit, newdata, preProc = NULL, submodels = NULL) {
            fold_pp <- attr(modelFit, "pandora_fold_pp")
            if (!is.null(newdata) && !is.null(fold_pp)) {
                ml <- if (!is.null(meta_env$batch_spec)) meta_env$batch_spec$meta_lookup else NULL
                newdata <- pandoraApplyFoldPP(newdata, fold_pp, meta_lookup = ml)
            }
            if ("preProc" %in% names(formals(orig_prob))) {
                orig_prob(modelFit = modelFit, newdata = newdata, preProc = preProc, submodels = submodels)
            } else {
                orig_prob(modelFit = modelFit, newdata = newdata, submodels = submodels)
            }
        }
    }

    if (is.function(orig_grid)) {
        wrapped$grid <- function(x, y, len = NULL, search = "grid") {
            x_tmp <- tryCatch(pandoraFitFoldPP(x, y = y, pp_split = pp_split, batch_spec = meta_env$batch_spec)$x_proc, error = function(e) x)
            orig_grid(x = x_tmp, y = y, len = len, search = search)
        }
    }

    if (is.function(orig_trim)) {
        wrapped$trim <- function(x) {
            fpp <- attr(x, "pandora_fold_pp")
            out <- orig_trim(x)
            if (!is.null(fpp)) attr(out, "pandora_fold_pp") <- fpp
            out
        }
    }

    attr(wrapped, "pandora_meta_env") <- meta_env
    wrapped
}

#' @title Prepares and Trains Model with caret::train
#' @description This function prepares all parameters to use with caret::train function
#' @param data Data frame with features and outcome
#' @param model_details Details frame of current model
#' @param problemType classification or regression
#' @param outcomeColumn Name of the outcome column in data
#' @param preProcess c("pca")
#' @param resampleID Current Feature set ID
#' @param dataDir Data root save dir for current analysis (TEMP_DIR,"/cron_data/",dataset$userID,"/",dataset$queueID,"/",dataset$resampleID)
#' @param groupVec Optional donor/batch grouping vector aligned with nrow(data)
#' @param imbalanceSampling Optional fold-internal sampling mode: "none", "down", "up", "smote"
#' @param batch_spec Optional train-only batch/covariate adjustment specification list
#' @return model fit
caretTrainModel <- function(data, model_details, problemType, outcomeColumn, preProcess = NULL, resampleID, dataDir, groupVec = NULL, imbalanceSampling = "none", batch_spec = NULL){
    set.seed(1337)

    results <- list(status = FALSE, data = NULL)
    trControl <- NULL
    meta_env_ref <- NULL
    old_warn <- getOption("warn")
    on.exit({
        if (is.environment(meta_env_ref)) meta_env_ref$batch_spec <- NULL
        batch_spec <- NULL
        if (!is.null(model_details) && "batch_spec" %in% names(model_details)) {
            model_details[["batch_spec"]] <- NULL
        }
        options(warn = old_warn)
    }, add = TRUE)

    if (is.null(batch_spec) && !is.null(model_details[["batch_spec"]])) {
        bs_tmp <- model_details[["batch_spec"]]
        if (is.list(bs_tmp) && is.null(names(bs_tmp)) && length(bs_tmp) == 1L && is.list(bs_tmp[[1L]])) {
            bs_tmp <- bs_tmp[[1L]]
        }
        batch_spec <- bs_tmp
    }

    tc_cfg <- model_details[["trControl"]]
    if (is.list(tc_cfg) && is.null(names(tc_cfg)) && length(tc_cfg) == 1L && is.list(tc_cfg[[1L]])) {
        tc_cfg <- tc_cfg[[1L]]
    }
    tc_method_raw <- if (is.null(tc_cfg[["method"]])) "repeatedcv" else tolower(trimws(as.character(tc_cfg[["method"]])[1L]))
    tc_method <- if (tc_method_raw %in% c("repeatedcv", "cv")) tc_method_raw else "repeatedcv"
    tc_num_raw <- suppressWarnings(as.integer(if (is.null(tc_cfg[["number"]])) 10L else tc_cfg[["number"]])[1L])
    tc_number <- if (is.na(tc_num_raw)) 10L else max(3L, min(10L, tc_num_raw))
    tc_rep_raw <- suppressWarnings(as.integer(if (is.null(tc_cfg[["repeats"]])) 2L else tc_cfg[["repeats"]])[1L])
    tc_repeats <- if (is.na(tc_rep_raw)) 2L else max(1L, min(5L, tc_rep_raw))
    if (identical(tc_method, "cv")) tc_repeats <- 1L
    tc_save_preds <- if (is.null(tc_cfg[["savePredictions"]])) "final" else tc_cfg[["savePredictions"]]
    tc_class_probs <- if (is.null(tc_cfg[["classProbs"]])) isTRUE(model_details$prob) else isTRUE(tc_cfg[["classProbs"]])
    tc_summary_fn <- if (is.null(tc_cfg[["summaryFunction"]])) caret::multiClassSummary else tc_cfg[["summaryFunction"]]
    tc_verbose <- if (is.null(tc_cfg[["verboseIter"]])) TRUE else isTRUE(tc_cfg[["verboseIter"]])
    tc_parallel <- if (is.null(tc_cfg[["allowParallel"]])) TRUE else isTRUE(tc_cfg[["allowParallel"]])

    has_groups <- !is.null(groupVec) && length(groupVec) == nrow(data)
    group_hash_tag <- ""
    if (has_groups) {
        g_chr <- as.character(groupVec)
        na_g <- is.na(g_chr) | !nzchar(trimws(g_chr))
        if (any(na_g)) g_chr[na_g] <- paste0("__ungrouped_", seq_len(sum(na_g)))
        n_u_groups <- length(unique(g_chr))
        if (n_u_groups < 2L) {
            results$data <- "Donor/group-blocked CV requires at least 2 unique groups in training data."
            return(results)
        }
        groupVec <- g_chr
        group_hash_tag <- paste0("_grp_", substr(digest::digest(g_chr, algo = "md5", serialize = TRUE), 1L, 10L))
        if (tc_method %in% c("cv", "repeatedcv", "adaptive_cv") && n_u_groups < tc_number) {
            cat(paste0("===> WARNING: Only ", n_u_groups, " unique training donors (< ", tc_number, " folds); adjusting k-folds to ", n_u_groups, "\r\n"))
            tc_number <- as.integer(n_u_groups)
        }
    }

    # Guard k against very small training sets
    if (tc_method %in% c("cv", "repeatedcv", "adaptive_cv") && nrow(data) >= 2) {
        tc_number <- max(2L, min(tc_number, nrow(data)))
        if (problemType == "classification") {
            min_class_n <- min(table(data[[outcomeColumn]]))
            if (is.finite(min_class_n) && min_class_n >= 2 && min_class_n < tc_number) {
                cat(paste0("===> WARNING: Smallest training class has ", min_class_n, " samples (< ", tc_number, " folds); adjusting k-folds to ", min_class_n, "\r\n"))
                tc_number <- as.integer(min_class_n)
            }
        }
    }

    samp_mode <- tolower(trimws(as.character(imbalanceSampling %||% "none")[1]))
    if (!(samp_mode %in% c("none", "down", "up", "smote")) || problemType != "classification") {
        samp_mode <- "none"
    }
    tc_sampling <- if (samp_mode == "down") {
        "down"
    } else if (samp_mode == "up") {
        "up"
    } else if (samp_mode == "smote") {
        pandoraSmoteSampling()
    } else {
        NULL
    }

    if(problemType == "classification"){
        trControl <- caret::trainControl(
                method = tc_method,
                number = tc_number,
                repeats = tc_repeats,
                savePredictions = tc_save_preds,
                classProbs = tc_class_probs,
                summaryFunction = tc_summary_fn,
                sampling = tc_sampling,
                verboseIter = tc_verbose,
                allowParallel = tc_parallel
            )
    }else{
        trControl <- caret::trainControl(
                method = tc_method,
                number = tc_number,
                repeats = tc_repeats,
                savePredictions = tc_save_preds,
                classProbs = FALSE,
                summaryFunction = caret::defaultSummary,
                verboseIter = tc_verbose,
                allowParallel = tc_parallel
            )
    }

    pp_split <- if (exists("splitPreProcessMethods", mode = "function")) {
        splitPreProcessMethods(preProcess)
    } else {
        m <- if (!is.null(preProcess) && !is.logical(preProcess)) unique(as.character(unlist(preProcess))) else character(0)
        list(all = m, assay_all = character(0), assay_stage1 = character(0), caret_stage2 = m, assay_stage3 = character(0), caret_stage4 = character(0), caret_all = m)
    }

    n_pred_cols <- ncol(data) - 1L
    if (n_pred_cols < 2L && length(pp_split$all) > 0L) {
        filtered_m <- setdiff(pp_split$all, c("pca", "ica", "corr", "knnImpute", "bagImpute", "spatialSign"))
        pp_split <- splitPreProcessMethods(filtered_m)
    }

    has_batch <- !is.null(batch_spec) && isTRUE(batch_spec$enabled)
    tr_keys <- NULL
    if (has_batch) {
        tr_keys <- sprintf("tr_%d", seq_len(nrow(data)))
        rownames(data) <- tr_keys
        if (!is.null(batch_spec$meta_lookup) && is.data.frame(batch_spec$meta_lookup) && nrow(batch_spec$meta_lookup) == nrow(data)) {
            rownames(batch_spec$meta_lookup) <- tr_keys
        } else if (!is.null(batch_spec$meta_df) && is.data.frame(batch_spec$meta_df) && nrow(batch_spec$meta_df) == nrow(data)) {
            batch_spec$meta_lookup <- batch_spec$meta_df
            rownames(batch_spec$meta_lookup) <- tr_keys
        }
    }

    tune_len <- if (!is.null(model_details[["tuneLength"]])) as.integer(model_details$tuneLength) else 2L
    use_wrapped_pp <- (length(pp_split$assay_all) > 0L) || has_batch

    if (use_wrapped_pp) {
        orig_info <- if (identical(model_details$internal_id, "catboost.caret")) {
            if (requireNamespace("catboost", quietly = TRUE)) {
                utils::getFromNamespace("catboost.caret", "catboost")
            } else if (exists("catboost.caret", mode = "list")) {
                base::get("catboost.caret")
            } else {
                stop("catboost package is not installed")
            }
        } else {
            mi <- caret::getModelInfo(model_details$internal_id, regex = FALSE)
            if (is.null(mi) || length(mi) == 0L) stop(paste0("Unknown caret model: ", model_details$internal_id))
            mi[[1]]
        }
        wrapped_spec <- pandoraCaretWrap(orig_info, pp_split, batch_spec = if (has_batch) batch_spec else NULL)
        meta_env_ref <- attr(wrapped_spec, "pandora_meta_env")
        tuneList <- list(method = wrapped_spec, tuneLength = tune_len, preProcess = NULL)
    } else {
        caret_pp <- if (length(pp_split$caret_all) > 0L) pp_split$caret_all else NULL
        if (!is.null(caret_pp) && any(c("scale", "pca", "ica") %in% caret_pp) && !("zv" %in% caret_pp)) {
            caret_pp <- c("zv", caret_pp)
        }
        tuneList <- caretModelSpec(model_details$internal_id, tuneLength = tune_len, preProcess = caret_pp)
    }

    # Add model-specific arguments passed via `...` to the underlying engine
    model_specific_args <- list()
    if(!is.null(model_details[["model_specific_args"]])){
        model_specific_args <- model_details$model_specific_args
        if (!is.list(model_specific_args)) {
            model_specific_args <- as.list(model_specific_args)
        }
    }
    # ranger requires importance="impurity" via `...` (NOT trControl$importance) for caret::varImp()
    if (is.character(model_details$internal_id) && length(model_details$internal_id) == 1 && model_details$internal_id == "ranger") {
        if (is.null(model_specific_args$importance)) {
            model_specific_args$importance <- "impurity"
        }
    }
    # Pin internal C++/std::thread counts in BOTH parallel CV and sequential (cores == 1) modes
    active_cores <- if (exists("cores", inherits = TRUE)) {
        suppressWarnings(as.integer(base::get("cores", inherits = TRUE))[1L])
    } else if (exists("CORES", inherits = TRUE)) {
        suppressWarnings(as.integer(base::get("CORES", inherits = TRUE))[1L])
    } else {
        NA_integer_
    }
    if (is.na(active_cores) || active_cores < 1L) {
        active_cores <- if (requireNamespace("foreach", quietly = TRUE)) suppressWarnings(as.integer(foreach::getDoParWorkers())[1L]) else 1L
    }
    if (is.na(active_cores) || active_cores < 1L) {
        active_cores <- 1L
    }
    inner_threads <- if (isTRUE(tc_parallel) && active_cores > 1L) 1L else max(1L, as.integer(active_cores))
    if (is.character(model_details$internal_id) && length(model_details$internal_id) == 1L) {
        mid_id <- model_details$internal_id
        if (identical(mid_id, "ranger") &&
            is.null(model_specific_args[["num.threads"]]) && !("num.threads" %in% names(tuneList))) {
            model_specific_args[["num.threads"]] <- inner_threads
        } else if (mid_id %in% c("xgbTree", "xgbLinear", "xgbDART") &&
            is.null(model_specific_args[["nthread"]]) && !("nthread" %in% names(tuneList)) &&
            (!is.list(model_specific_args[["params"]]) || is.null(model_specific_args[["params"]][["nthread"]]))) {
            model_specific_args[["nthread"]] <- inner_threads
        } else if (identical(mid_id, "Rborist") &&
            is.null(model_specific_args[["nThread"]]) && !("nThread" %in% names(tuneList))) {
            model_specific_args[["nThread"]] <- inner_threads
        } else if (identical(mid_id, "catboost.caret") &&
            is.null(model_specific_args[["thread_count"]]) && !("thread_count" %in% names(tuneList))) {
            model_specific_args[["thread_count"]] <- inner_threads
        } else if (identical(mid_id, "lightgbm") &&
            is.null(model_specific_args[["num_threads"]]) && !("num_threads" %in% names(tuneList)) &&
            (!is.list(model_specific_args[["params"]]) || is.null(model_specific_args[["params"]][["num_threads"]]))) {
            model_specific_args[["num_threads"]] <- inner_threads
        }
    }

    if(length(model_specific_args) > 0){
        tuneList <- c(tuneList, model_specific_args)
    }

    # Add shared CV resampling indexes across all models in the same resample (classification AND regression)
    if (!is.null(trControl) && is.null(trControl$index)) {
        cat(paste0("===> INFO: Adding indexes to trControl \r\n"))

        effective_repeats <- if (trControl$method == "repeatedcv") trControl$repeats else 1L
        cachePath <- paste0(
            dataDir, "/folds/train_control_folds_", problemType, "_", trControl$method, "_",
            trControl$number, "x", effective_repeats, "_n", nrow(data), group_hash_tag, ".RData"
        )
        target <- if (identical(problemType, "regression")) {
            suppressWarnings(as.numeric(as.character(data[[outcomeColumn]])))
        } else {
            base::as.factor(base::make.names(as.character(data[[outcomeColumn]])))
        }
        folds <- checkCachedList(cachePath)

        expected_len <- if (trControl$method == "repeatedcv") trControl$number * trControl$repeats else trControl$number
        folds_valid <- !is.null(folds) && is.list(folds) && length(folds) == expected_len &&
            all(vapply(folds, function(idx) length(idx) > 0 && all(idx >= 1L & idx <= nrow(data)), logical(1)))

        if (folds_valid) {
            trControl$index <- folds
            rm(folds)
        } else {
            if (has_groups && trControl$method %in% c("cv", "repeatedcv", "adaptive_cv")) {
                trControl$index <- pandoraGroupFolds(group = groupVec, y = target, k = trControl$number, repeats = effective_repeats)
            } else {
                trControl$index <- trControlFolds(x = trControl, y = target)$index
            }
            dir.create(dirname(cachePath), recursive = TRUE, showWarnings = FALSE)
            saveCachedList(cachePath, trControl$index)
        }
        ## Check is Train Control is valid
        trControl <- trControlCheck(x = trControl, y = target)
    }

    ## Matrix vs formula target (numeric for regression, factor for classification)
    if(model_details$interface == "matrix"){
        data_x <- data[, !(names(data) %in% outcomeColumn), drop = FALSE]
        if (has_batch) rownames(data_x) <- tr_keys
        data_y <- data[[outcomeColumn]]
        y_arg <- if (identical(problemType, "regression")) {
            suppressWarnings(as.numeric(as.character(data_y)))
        } else {
            base::as.factor(base::make.names(as.character(data_y)))
        }
        train_args <- list(x = data_x, y = y_arg, trControl = trControl)

    }else if(model_details$interface == "formula"){
        data_train <- data
        if (has_batch) rownames(data_train) <- tr_keys
        if (identical(problemType, "regression")) {
            data_train[[outcomeColumn]] <- suppressWarnings(as.numeric(as.character(data_train[[outcomeColumn]])))
        }
        if (!is.character(outcomeColumn) || length(outcomeColumn) != 1L || is.na(outcomeColumn) ||
            !grepl("^[A-Za-z0-9_.]+$", outcomeColumn) || !(outcomeColumn %in% colnames(data_train))) {
            stop("Invalid outcomeColumn identifier for formula interface")
        }
        train_form <- stats::as.formula(bquote(.(as.name(outcomeColumn)) ~ .), env = environment())
        train_args <- list(form = train_form, data = data_train, trControl = trControl, na.action = quote(na.pass))
    }else{
        cat(paste0("===> ERROR: model_details$interface is not defined \r\n"))
        print(model_details)
        stop("model_details$interface is not defined")
    }

    train_args$metric <- if (identical(problemType, "regression")) "RMSE" else "Accuracy"

    model_time_start <- Sys.time()
    cat(paste0("===> INFO: Model RAW training start: ",model_time_start," Timeout: ",model_details$process_timeout,"s (elapsed)\r\n"))

    train_args <- c(train_args, tuneList)
    # Use wall-clock elapsed timeout (cpu = Inf) so multi-core doMC workers do not cut timeout by 1/CORES
    model.execution <- tryCatch(
        garbage <- R.utils::captureOutput(
            results$data <- R.utils::withTimeout(
                do.call(caret::train, train_args),
                elapsed = model_details$process_timeout,
                cpu = Inf,
                onTimeout = "error"
            )
        ),
        error = function(e){ return(e) }
    )

    model_time_end <- Sys.time()
    cat(paste0("===> INFO: Model RAW training end: ",model_time_end,"\r\n"))

    options(warn = -1)
    if(!inherits(model.execution, "error") && !inherits(results$data, 'try-error') && !is.null(results$data)){
        if (use_wrapped_pp) {
            results$data$method <- model_details$internal_id
            if (identical(model_details$internal_id, "pls") && !is.null(results$data$bestTune)) {
                results$data$finalModel$bestIter <- results$data$bestTune
            } else if (identical(model_details$internal_id, "glmnet") && !is.null(results$data$bestTune$lambda)) {
                results$data$finalModel$lambdaOpt <- results$data$bestTune$lambda
            }
            fold_pp <- attr(results$data$finalModel, "pandora_fold_pp")
            if (!is.null(fold_pp)) {
                if (!is.null(fold_pp$fit1) && !is.null(fold_pp$fit3)) {
                    results$data$pandora_assay_fit <- list(
                        methods = c(fold_pp$fit1$methods, fold_pp$fit3$methods),
                        feature_cols = fold_pp$fit1$feature_cols,
                        lod = fold_pp$fit1$lod,
                        clr_pseudocount = fold_pp$fit1$clr_pseudocount,
                        pareto_mean = fold_pp$fit3$pareto_mean,
                        pareto_scale = fold_pp$fit3$pareto_scale,
                        version = 1L
                    )
                } else if (!is.null(fold_pp$fit1)) {
                    results$data$pandora_assay_fit <- fold_pp$fit1
                } else if (!is.null(fold_pp$fit3)) {
                    results$data$pandora_assay_fit <- fold_pp$fit3
                }
            }
        } else {
            results$data$pandora_assay_fit <- NULL
        }
        results$data$pandora_group_blocked <- has_groups
        results$data$pandora_imbalance_sampling <- samp_mode

        params <- results$data$modelInfo$parameters$parameter
        params <- results$data$results[,params, drop = TRUE]
        if(length(params) > 0){   
            results$status <- TRUE
        }else{
            results$data <- "No performance parameters available"
        }
    }else{
        if(inherits(results$data, 'try-error')){
            message <- base::geterrmessage()
            model.execution$message <- message
        }
        results$data <- if (inherits(model.execution, "condition")) conditionMessage(model.execution) else as.character(model.execution)
    }
    options(warn = old_warn)

    model_time_end <- Sys.time()
    time_passed <- as.numeric(ceiling(difftime(model_time_end, model_time_start,  units = c("secs"))))

    cat(paste0("===> INFO: Model RAW training stop: ",model_time_end," Time passed (sec): ",time_passed,"\r\n"))

    return(results)
}

#' @title Predicts Testing data on previously trained model Fit
#' @description This function predicts Testing set if available, it returns class probabilities for predictions
#' There are two types of evaluation we can do here, raw or prob. Raw gives you a class prediction, yes and nope, 
#' while prob gives you the probability on how sure the model is about it’s choice.
#' @param trainingFit Model Fit from caret::train function
#' @param dataTesting Testing set data with features and outcomes
#' @param outcomeColumn Name of the outcome column
#' @param model_details model_details list
#' @param batch_meta Optional data.frame aligned row-for-row with dataTesting containing batch/nuisance covariate columns
#' @return list(status, type, predictions, error)
caretPredict <- function(trainingFit, dataTesting, outcomeColumn, model_details, batch_meta = NULL){
    if (isTRUE(trainingFit$isSurvival) || identical(trainingFit$modelType, "Survival")) {
        if (exists("predictSurvivalModel", mode = "function")) {
            return(predictSurvivalModel(trainingFit, dataTesting, batch_meta = batch_meta))
        }
        return(list(status = FALSE, type = "risk", predictions = NULL, error = "Survival predictor not loaded"))
    }

    results <- list(status = TRUE, type = NULL, predictions = NULL, error = NULL)
    predictOnData <- NULL

    if (is.null(dataTesting)) {
        dataTesting <- trainingFit$trainingData
        if (is.null(dataTesting)) {
            cat(paste0("===> ERROR: caretPredict: Could not find training data in the model \r\n"))
            results$status <- FALSE
            results$error <- "Missing testing and training data"
        }
    }

    ## Remove outcome column (preserving data.frame structure for single-feature datasets)
    if(results$status == TRUE){
        if(model_details$interface == "matrix"){
            predictOnData <- dataTesting[, !(names(dataTesting) %in% outcomeColumn), drop = FALSE]
        }else if(model_details$interface == "formula"){
            predictOnData <- dataTesting
        }else{
            predictOnData <- dataTesting[, !(names(dataTesting) %in% outcomeColumn), drop = FALSE]
        }

        # Anti-double-transform guard: wrapped models already apply Stage 1-4 inside wrapped$predict/$prob
        fold_pp <- if (!is.null(trainingFit$finalModel)) attr(trainingFit$finalModel, "pandora_fold_pp") else NULL
        has_wrapped_fold_pp <- !is.null(fold_pp)
        assay_fit <- trainingFit$pandora_assay_fit
        if (!has_wrapped_fold_pp && !is.null(assay_fit) && length(assay_fit$methods) > 0L) {
            predictOnData <- pandoraAssayTransformApply(predictOnData, assay_fit)
        }

        # caret::predict.train subsets/coerces newdata, which strips custom attributes like attr(newdata, "pandora_batch_meta").
        # Temporarily inject deterministic "te_<idx>"-keyed meta_lookup into the wrapper's isolated meta_env (cleared via on.exit())
        # so Stage 2.5 batch adjustment still executes strictly after pp2 imputation and before fit3 Pareto / pp4 PCA/ICA/corr.
        has_batch_meta <- !is.null(batch_meta) && is.data.frame(batch_meta) && nrow(batch_meta) == nrow(predictOnData)
        if (has_batch_meta) {
            te_keys <- sprintf("te_%d", seq_len(nrow(predictOnData)))
            bm_copy <- batch_meta
            rownames(bm_copy) <- te_keys
            rownames(predictOnData) <- te_keys
            attr(predictOnData, "pandora_batch_meta") <- bm_copy

            has_wrapped_batch <- has_wrapped_fold_pp && !is.null(fold_pp$batch_fit) && isTRUE(fold_pp$batch_fit$enabled)
            if (has_wrapped_batch) {
                meta_env <- attr(trainingFit$modelInfo, "pandora_meta_env")
                if (is.null(meta_env) && is.function(trainingFit$modelInfo$predict)) {
                    pe <- environment(trainingFit$modelInfo$predict)
                    if (!is.null(pe) && exists("meta_env", envir = pe, inherits = FALSE)) {
                        meta_env <- base::get("meta_env", envir = pe, inherits = FALSE)
                    }
                }
                if (is.environment(meta_env)) {
                    meta_env$batch_spec <- list(enabled = TRUE, meta_lookup = bm_copy)
                    on.exit({ meta_env$batch_spec <- NULL }, add = TRUE)
                } else if (exists("pandoraBatchAdjustApply", mode = "function")) {
                    # Fallback when modelInfo was serialized without pandora_meta_env
                    attr(predictOnData, "pandora_batch_meta") <- NULL
                    predictOnData <- pandoraBatchAdjustApply(predictOnData, bm_copy, fold_pp$batch_fit)
                    rownames(predictOnData) <- te_keys
                }
            }
        }
    }

    if(results$status == TRUE){
        if (trainingFit$modelType == "Classification") {
            ## Check if probabilities are supported by model
            if (isTRUE(trainingFit$control$classProbs)) {
                results$type <- "prob"
            } else {
                results$type <- "raw"
            }
        } else if (trainingFit$modelType == "Regression") {
            results$type <- "raw"
        } else {
            cat(paste0("===> ERROR: caretPredict: Unknown modelType:", trainingFit$modelType," \r\n"))
            results$status <- FALSE
            results$error <- paste0("Unknown modelType: ", trainingFit$modelType)
        }
        ## Finally make predictions (caret::predict.train applies trainingFit$preProcess automatically)
        if(results$status == TRUE){
            pred_out <- tryCatch(
                caret::predict.train(trainingFit, type = results$type, newdata = predictOnData, na.action = stats::na.pass),
                error = function(e){
                    cat(paste0("===> ERROR: caretPredict:caret::predict.train: ", conditionMessage(e), "\r\n"))
                    return(e)
                }
            )
            if (inherits(pred_out, "error") || is.null(pred_out)) {
                results$status <- FALSE
                results$predictions <- NULL
                results$error <- if (inherits(pred_out, "error")) conditionMessage(pred_out) else "predict.train returned NULL"
                return(results)
            }
            results$predictions <- pred_out

            # Do NOT silently impute NA test predictions using test-set column means (leaks test distribution & breaks probability simplex).
            if (results$type == "prob") {
                if (is.matrix(results$predictions)) {
                    results$predictions <- as.data.frame(results$predictions, check.names = FALSE)
                }
                if (is.data.frame(results$predictions)) {
                    for (cn in colnames(results$predictions)) {
                        if (is.numeric(results$predictions[[cn]])) {
                            results$predictions[[cn]][is.nan(results$predictions[[cn]]) | is.infinite(results$predictions[[cn]])] <- NA_real_
                        }
                    }
                    all_na_rows <- apply(results$predictions, 1, function(r) all(is.na(r)))
                    if (all(all_na_rows)) {
                        cat("===> ERROR: caretPredict produced all-NA/NaN probability predictions\r\n")
                        results$status <- FALSE
                        results$predictions <- NULL
                        results$error <- "All probability predictions were NA/NaN"
                    } else if (any(is.na(results$predictions))) {
                        n_na_rows <- sum(apply(results$predictions, 1, function(r) any(is.na(r))))
                        cat(paste0("===> WARNING: caretPredict returned NA/NaN probabilities for ", n_na_rows, " of ", nrow(results$predictions), " test rows (preserving NAs without test-set imputation)\r\n"))
                    }
                }
            } else if (results$type == "raw") {
                if (all(is.na(results$predictions))) {
                    cat("===> ERROR: caretPredict produced all-NA raw predictions\r\n")
                    results$status <- FALSE
                    results$predictions <- NULL
                    results$error <- "All raw predictions were NA"
                } else if (any(is.na(results$predictions))) {
                    cat(paste0("===> WARNING: caretPredict returned ", sum(is.na(results$predictions)), " NA raw predictions (preserving NAs)\r\n"))
                }
            }
        }
    }

    return(results)
}

#' @title Perform RFE with caret
#' @description Perform RFE with caret and return list of relevant predictors
#' @param data Data frame with features and outcome (training partition ONLY)
#' @param model_details Details frame of current model
#' @param outcomeColumn Name of the outcome column in data
#' @param preProcessMethods Optional preprocessing methods
#' @param outcomeMode "classification" or "regression"
#' @param group_vec Optional donor/subject grouping vector aligned with nrow(data) for group-blocked RFE resampling
#' @return list(status, modelData, modelPredictors)
recursiveFeatureElimination <- function(data, model_details, outcomeColumn, preProcessMethods = NULL, outcomeMode = "classification", group_vec = NULL){
    set.seed(1337)
    old_warn <- getOption("warn")
    on.exit(options(warn = old_warn), add = TRUE)

    # Initialize results list
    results <- list(status = FALSE, modelData = NULL, modelPredictors = NULL)

    # Separate predictor variables and outcome variable (drop = FALSE protects 1-feature datasets)
    data_x <- data[, !(names(data) %in% outcomeColumn), drop = FALSE]
    is_reg <- identical(tolower(trimws(as.character(outcomeMode)[1])), "regression")
    if (is_reg) {
        data_y <- suppressWarnings(as.numeric(as.character(data[[outcomeColumn]])))
    } else {
        data_y <- base::as.factor(base::make.names(as.character(data[[outcomeColumn]])))
    }

    if (ncol(data_x) < 1) {
        results$modelData <- "No predictor columns available for RFE"
        return(results)
    }

    k_folds <- max(2L, min(10L, nrow(data_x)))
    if (!is_reg) {
        min_class_n <- min(table(data_y))
        if (is.finite(min_class_n) && min_class_n >= 2 && min_class_n < k_folds) {
            k_folds <- as.integer(min_class_n)
        }
    }

    # Dimension-preserving inner-fold preprocessing (Stage 1 assay + Stage 2 caret + Stage 3 pareto fit strictly per RFE fold)
    dim_preserving_allowed <- c(
        "asinh5", "asinh150", "log2_lod", "clr",
        "medianImpute", "bagImpute", "knnImpute", "expoTrans", "YeoJohnson", "BoxCox",
        "center", "scale", "range", "pareto", "spatialSign"
    )
    fold_pp_raw <- intersect(dim_preserving_allowed, as.character(preProcessMethods))
    if (anyNA(data_x) && !any(c("medianImpute", "bagImpute", "knnImpute") %in% fold_pp_raw)) {
        fold_pp_raw <- c("medianImpute", fold_pp_raw)
    }
    fold_pp_split <- if (exists("splitPreProcessMethods", mode = "function")) {
        splitPreProcessMethods(fold_pp_raw)
    } else {
        list(all = fold_pp_raw, assay_all = character(0), assay_stage1 = character(0), caret_stage2 = fold_pp_raw, assay_stage3 = character(0), caret_stage4 = character(0))
    }

    rfe_funcs <- caret::rfFuncs
    if (length(fold_pp_split$all) > 0L) {
        rfe_funcs$fit <- function(x, y, first, last, ...) {
            x_df <- as.data.frame(x)
            pp_split_loc <- fold_pp_split
            if (ncol(x_df) < 2L) {
                keep_m <- setdiff(pp_split_loc$all, c("knnImpute", "bagImpute", "spatialSign"))
                pp_split_loc <- if (exists("splitPreProcessMethods", mode = "function")) splitPreProcessMethods(keep_m) else pp_split_loc
            }
            fold_pp_res <- if (exists("pandoraFitFoldPP", mode = "function")) {
                tryCatch(pandoraFitFoldPP(x_df, y = y, pp_split = pp_split_loc), error = function(e) NULL)
            } else {
                NULL
            }
            fold_pp_obj <- NULL
            if (!is.null(fold_pp_res)) {
                x_df <- fold_pp_res$x_proc
                fold_pp_obj <- fold_pp_res$fold_pp
            }
            # Fallback fold-training median imputation for any remaining NAs (randomForest rejects NA)
            fold_meds <- vapply(x_df, function(col) {
                if (is.numeric(col)) {
                    m <- stats::median(col, na.rm = TRUE)
                    if (is.finite(m)) m else 0
                } else {
                    NA_real_
                }
            }, numeric(1))
            if (anyNA(x_df)) {
                for (cn in names(x_df)) {
                    if (is.numeric(x_df[[cn]]) && anyNA(x_df[[cn]])) {
                        x_df[[cn]][is.na(x_df[[cn]])] <- fold_meds[[cn]]
                    }
                }
            }
            fit_obj <- caret::rfFuncs$fit(x_df, y, first, last, ...)
            attr(fit_obj, "pandora_rfe_fold_pp") <- fold_pp_obj
            attr(fit_obj, "pandora_rfe_meds") <- fold_meds
            fit_obj
        }
        rfe_funcs$pred <- function(object, x) {
            x_df <- as.data.frame(x)
            fold_pp_obj <- attr(object, "pandora_rfe_fold_pp")
            fold_meds <- attr(object, "pandora_rfe_meds")
            if (!is.null(fold_pp_obj) && exists("pandoraApplyFoldPP", mode = "function")) {
                x_df <- tryCatch(pandoraApplyFoldPP(x_df, fold_pp_obj), error = function(e) x_df)
            }
            if (anyNA(x_df) && !is.null(fold_meds)) {
                for (cn in intersect(names(x_df), names(fold_meds))) {
                    if (is.numeric(x_df[[cn]]) && anyNA(x_df[[cn]])) {
                        x_df[[cn]][is.na(x_df[[cn]])] <- fold_meds[[cn]]
                    }
                }
            }
            caret::rfFuncs$pred(object, x_df)
        }
    }

    rfe_index <- NULL
    if (!is.null(group_vec) && length(group_vec) == nrow(data)) {
        g_chr <- as.character(group_vec)
        na_g <- is.na(g_chr) | !nzchar(trimws(g_chr))
        if (any(na_g)) g_chr[na_g] <- paste0("__ungrouped_", seq_len(sum(na_g)))
        n_u_g <- length(unique(g_chr))
        if (n_u_g >= 2L && exists("pandoraGroupFolds", mode = "function")) {
            k_folds <- max(2L, min(k_folds, as.integer(n_u_g)))
            rfe_index <- pandoraGroupFolds(group = g_chr, y = data_y, k = k_folds, repeats = 5L)
        }
    }

    # Set up RFE control
    rfe_ctrl_args <- list(
        method = "repeatedcv",
        number = k_folds,
        repeats = 5,
        functions = rfe_funcs,
        returnResamp = "all",
        saveDetails = TRUE,
        allowParallel = TRUE
    )
    if (!is.null(rfe_index)) {
        rfe_ctrl_args$index <- rfe_index
    }
    rfeControl <- do.call(caret::rfeControl, rfe_ctrl_args)

    # Avoid evaluating 1..20000 subsets on high-dimensional omics datasets
    subset_sizes <- if (ncol(data_x) <= 50) {
        seq_len(ncol(data_x))
    } else if (exists("generateRFESizes", mode = "function")) {
        generateRFESizes(data_x)
    } else {
        unique(as.integer(round(seq(1, ncol(data_x), length.out = 25))))
    }

    # Set up training arguments
    train_args <- list(x = data_x, y = data_y, sizes = subset_sizes, rfeControl = rfeControl)

    model.execution <- tryCatch(
        garbage <- R.utils::captureOutput(
            results$modelData <- R.utils::withTimeout(
                do.call(caret::rfe, train_args),
                elapsed = model_details$process_timeout,
                cpu = Inf,
                onTimeout = "error"
            )
        ),
        error = function(e){ return(e) }
    )

    options(warn = -1)
    if(!inherits(model.execution, "error") && !inherits(results$modelData, 'try-error') && !is.null(results$modelData)){
        results$status <- TRUE
    }else{
        if(inherits(results$modelData, 'try-error')){
            message <- base::geterrmessage()
            model.execution$message <- message
        }
        results$modelData <- if (inherits(model.execution, "condition")) conditionMessage(model.execution) else as.character(model.execution)
    }
    options(warn = old_warn)

    if(results$status == TRUE){
        results$modelPredictors <- caret::predictors(results$modelData)
    }

    return(results)
}
