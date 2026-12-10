SURVIVAL_ENGINES <- c("coxnet_lasso", "coxnet_elastic", "coxnet_ridge", "coxph")

isSurvivalEngine <- function(model_name) {
    !is.null(model_name) && length(model_name) == 1L && as.character(model_name) %in% SURVIVAL_ENGINES
}

#' @title Build event-stratified or donor-blocked CV fold IDs for glmnet::cv.glmnet
#' @keywords internal
buildSurvivalFoldIds <- function(train_event, train_groups = NULL, n_obs = length(train_event)) {
    ev <- as.integer(train_event)
    n_events <- sum(ev == 1L, na.rm = TRUE)
    nfolds <- max(3L, min(10L, as.integer(floor(n_obs / 3L)), as.integer(n_events)))

    has_grp <- !is.null(train_groups) && length(train_groups) == n_obs
    if (has_grp) {
        g_chr <- as.character(train_groups)
        u_g <- unique(g_chr)
        if (length(u_g) < 3L) {
            stop(sprintf("Donor-blocked Coxnet CV requires >= 3 unique donors in training partition (got %d)", length(u_g)))
        }
        nfolds <- max(3L, min(nfolds, length(u_g)))
        gkf <- if (exists("pandoraGroupFolds", mode = "function")) {
            pandoraGroupFolds(group = g_chr, y = factor(ev), k = nfolds, repeats = 1L)
        } else {
            caret::groupKFold(group = g_chr, k = nfolds)
        }
        foldid <- integer(n_obs)
        for (k in seq_along(gkf)) {
            val_idx <- setdiff(seq_len(n_obs), gkf[[k]])
            foldid[val_idx] <- k
        }
        if (all(foldid >= 1L) && length(unique(foldid)) >= 2L) {
            return(foldid)
        }
    }

    set.seed(1337)
    f_list <- caret::createFolds(factor(ev), k = nfolds, list = TRUE, returnTrain = FALSE)
    foldid <- integer(n_obs)
    for (k in seq_along(f_list)) {
        foldid[f_list[[k]]] <- k
    }
    if (any(foldid == 0L)) {
        foldid[foldid == 0L] <- ((seq_len(sum(foldid == 0L)) - 1L) %% nfolds) + 1L
    }
    foldid
}

#' @title Prepare leak-free survival training design matrix & preprocessing pipeline
#' @keywords internal
prepareSurvivalTrainDesign <- function(train_df, features, outcome_col, time_col, preProcess = NULL, batch_spec = NULL) {
    raw_pred_cols <- setdiff(intersect(as.character(features), names(train_df)), c(outcome_col, time_col))
    if (length(raw_pred_cols) == 0L) {
        stop("No valid predictor columns available for survival modeling")
    }

    X_raw <- train_df[, raw_pred_cols, drop = FALSE]
    for (cn in raw_pred_cols) {
        if (!is.numeric(X_raw[[cn]])) {
            X_raw[[cn]] <- suppressWarnings(as.numeric(as.character(X_raw[[cn]])))
        }
        X_raw[[cn]] <- as.numeric(X_raw[[cn]])
    }

    all_na_cols <- raw_pred_cols[vapply(X_raw, function(v) all(!is.finite(v)), logical(1))]
    if (length(all_na_cols) > 0L) {
        raw_pred_cols <- setdiff(raw_pred_cols, all_na_cols)
        X_raw <- X_raw[, raw_pred_cols, drop = FALSE]
    }
    if (ncol(X_raw) == 0L) {
        stop("All predictor columns are non-finite/all-NA in training partition")
    }

    has_batch <- !is.null(batch_spec) && isTRUE(batch_spec$enabled)
    bs_local <- NULL
    if (has_batch) {
        tr_keys <- sprintf("tr_%d", seq_len(nrow(X_raw)))
        rownames(X_raw) <- tr_keys
        bs_local <- batch_spec
        if (!is.null(bs_local$meta_lookup) && is.data.frame(bs_local$meta_lookup) && nrow(bs_local$meta_lookup) == nrow(X_raw)) {
            rownames(bs_local$meta_lookup) <- tr_keys
        } else if (!is.null(bs_local$meta_df) && is.data.frame(bs_local$meta_df) && nrow(bs_local$meta_df) == nrow(X_raw)) {
            bs_local$meta_lookup <- bs_local$meta_df
            rownames(bs_local$meta_lookup) <- tr_keys
        }
    }

    pp_split <- if (exists("splitPreProcessMethods", mode = "function")) {
        splitPreProcessMethods(preProcess)
    } else {
        m <- normalizePreProcessMethods(preProcess)
        list(all = m, assay_all = character(0), assay_stage1 = character(0), caret_stage2 = m, assay_stage3 = character(0), caret_stage4 = character(0), caret_all = m)
    }
    # Drop outcome-dependent conditionalX in survival design
    if ("conditionalX" %in% pp_split$caret_stage2) {
        pp_split <- splitPreProcessMethods(setdiff(pp_split$all, "conditionalX"))
    }
    if (ncol(X_raw) < 2L && length(pp_split$all) > 0L) {
        pp_split <- splitPreProcessMethods(setdiff(pp_split$all, c("pca", "ica", "corr", "knnImpute", "bagImpute", "spatialSign")))
    }

    fold_pp <- NULL
    X_proc <- X_raw
    if (length(pp_split$all) > 0L || has_batch) {
        fold_res <- pandoraFitFoldPP(X_raw, y = NULL, pp_split = pp_split, batch_spec = bs_local)
        X_proc <- as.data.frame(fold_res$x_proc, stringsAsFactors = FALSE, check.names = FALSE)
        fold_pp <- fold_res$fold_pp
    }

    proc_cols <- names(X_proc)
    train_medians <- vapply(X_proc, function(v) {
        fv <- v[is.finite(v)]
        if (length(fv) > 0L) stats::median(fv) else 0.0
    }, numeric(1))

    for (cn in proc_cols) {
        bad <- !is.finite(X_proc[[cn]])
        if (any(bad)) {
            X_proc[[cn]][bad] <- train_medians[[cn]]
        }
    }

    active_mask <- vapply(X_proc, function(v) {
        s <- stats::sd(v)
        is.finite(s) && s > 0 && length(unique(v)) >= 2L
    }, logical(1))
    active_features <- proc_cols[active_mask]
    if (length(active_features) == 0L) {
        stop("All survival predictors have zero variance on training partition")
    }
    X_proc <- X_proc[, active_features, drop = FALSE]

    assay_fit <- NULL
    if (!is.null(fold_pp)) {
        if (!is.null(fold_pp$fit1) && !is.null(fold_pp$fit3)) {
            assay_fit <- list(
                methods = c(fold_pp$fit1$methods, fold_pp$fit3$methods),
                feature_cols = fold_pp$fit1$feature_cols,
                lod = fold_pp$fit1$lod,
                clr_pseudocount = fold_pp$fit1$clr_pseudocount,
                pareto_mean = fold_pp$fit3$pareto_mean,
                pareto_scale = fold_pp$fit3$pareto_scale,
                version = 1L
            )
        } else if (!is.null(fold_pp$fit1)) {
            assay_fit <- fold_pp$fit1
        } else if (!is.null(fold_pp$fit3)) {
            assay_fit <- fold_pp$fit3
        }
    }

    list(
        X_proc = X_proc,
        X_raw = X_raw,
        raw_input_cols = raw_pred_cols,
        active_features = active_features,
        train_medians = train_medians,
        fold_pp = fold_pp,
        assay_fit = assay_fit
    )
}

#' @title Fit one of the 4 built-in Cox survival engines (coxnet_lasso, coxnet_elastic, coxnet_ridge, coxph)
trainSurvivalModel <- function(train_df, model_name, outcome_col, time_col, features, preProcess = NULL, groupVec = NULL, timeout_sec = 300, batch_spec = NULL) {
    results <- list(status = FALSE, data = NULL)
    tr_batch_meta <- NULL
    on.exit({
        batch_spec <- NULL
        tr_batch_meta <- NULL
    }, add = TRUE)
    t_start <- Sys.time()

    if (!isSurvivalEngine(model_name)) {
        results$data <- paste0("Unsupported survival engine: ", model_name)
        return(results)
    }
    if (!(outcome_col %in% names(train_df)) || !(time_col %in% names(train_df))) {
        results$data <- "Missing outcome or survivalTime column in training data"
        return(results)
    }

    train_event <- as.integer(suppressWarnings(as.numeric(as.character(train_df[[outcome_col]]))))
    train_time <- suppressWarnings(as.numeric(as.character(train_df[[time_col]])))
    if (any(!is.finite(train_event) | !(train_event %in% c(0L, 1L))) || any(!is.finite(train_time) | train_time <= 0)) {
        results$data <- "Survival training data contains invalid event (0/1) or non-positive time values"
        return(results)
    }

    design <- tryCatch(
        prepareSurvivalTrainDesign(train_df, features, outcome_col, time_col, preProcess = preProcess, batch_spec = batch_spec),
        error = function(e) e
    )
    if (inherits(design, "error")) {
        results$data <- conditionMessage(design)
        return(results)
    }

    X_df <- design$X_proc
    active_features <- design$active_features
    y_surv <- survival::Surv(time = train_time, event = train_event)

    fit_result <- tryCatch(
        R.utils::withTimeout({
            if (model_name %in% c("coxnet_lasso", "coxnet_elastic", "coxnet_ridge") && ncol(X_df) >= 2L) {
                alpha_val <- if (model_name == "coxnet_lasso") 1.0 else if (model_name == "coxnet_elastic") 0.5 else 0.0
                foldid <- buildSurvivalFoldIds(train_event, train_groups = groupVec, n_obs = nrow(X_df))
                nfolds <- length(unique(foldid))
                X_mat <- as.matrix(X_df)

                cv_fit <- glmnet::cv.glmnet(
                    x = X_mat,
                    y = y_surv,
                    family = "cox",
                    alpha = alpha_val,
                    foldid = foldid,
                    nfolds = nfolds,
                    type.measure = "deviance",
                    cox.ties = "efron",
                    grouped = TRUE,
                    standardize = TRUE
                )

                selected_lambda <- cv_fit$lambda.min
                beta_min <- as.numeric(stats::coef(cv_fit, s = "lambda.min"))
                if (all(abs(beta_min) == 0)) {
                    bmat <- as.matrix(cv_fit$glmnet.fit$beta)
                    nz_cols <- which(colSums(abs(bmat) > 0) > 0L)
                    if (length(nz_cols) > 0L) {
                        selected_lambda <- cv_fit$lambda[nz_cols[1L]]
                    }
                }
                beta_vec <- stats::setNames(as.numeric(stats::coef(cv_fit, s = selected_lambda)), active_features)
                coef_tbl <- data.frame(
                    feature = active_features,
                    beta = beta_vec,
                    hr = exp(pmax(pmin(beta_vec, 20), -20)),
                    se = NA_real_,
                    z = NA_real_,
                    pvalue = NA_real_,
                    stringsAsFactors = FALSE
                )

                list(
                    engine = model_name,
                    backend = "glmnet",
                    fit = cv_fit,
                    alpha = alpha_val,
                    selectedLambda = selected_lambda,
                    screenedFeatures = active_features,
                    coefTable = coef_tbl
                )
            } else {
                # Multivariable survival::coxph (also fallback for 1-feature coxnet)
                n_events <- sum(train_event == 1L)
                n_obs <- nrow(X_df)
                max_p <- max(1L, min(ncol(X_df), as.integer(floor(n_events / 5L)), as.integer(floor((n_obs - 2L) / 3L)), 25L))

                uni_stats <- lapply(active_features, function(fn) {
                    xv <- X_df[[fn]]
                    if (length(unique(xv)) < 2L || stats::sd(xv) <= 0) {
                        return(c(z = 0, p = 1, beta = 0))
                    }
                    u_fit <- tryCatch(
                        suppressWarnings(survival::coxph(y_surv ~ xv, ties = "efron")),
                        error = function(e) NULL
                    )
                    if (is.null(u_fit)) return(c(z = 0, p = 1, beta = 0))
                    sm <- tryCatch(summary(u_fit)$coefficients, error = function(e) NULL)
                    if (is.null(sm) || nrow(sm) < 1L) return(c(z = 0, p = 1, beta = 0))
                    z_v <- suppressWarnings(abs(as.numeric(sm[1L, "z"])))
                    p_v <- suppressWarnings(as.numeric(sm[1L, "Pr(>|z|)"]))
                    b_v <- suppressWarnings(as.numeric(sm[1L, "coef"]))
                    if (!is.finite(z_v)) z_v <- 0
                    if (!is.finite(p_v)) p_v <- 1
                    if (!is.finite(b_v)) b_v <- 0
                    c(z = z_v, p = p_v, beta = b_v)
                })
                uni_mat <- do.call(rbind, uni_stats)
                rownames(uni_mat) <- active_features
                ord_idx <- order(-uni_mat[, "z"], uni_mat[, "p"])
                ordered_feats <- active_features[ord_idx]
                screened <- ordered_feats[seq_len(min(length(ordered_feats), max_p))]

                # Collinearity pruning on screened features
                if (length(screened) >= 2L) {
                    lc <- tryCatch(caret::findLinearCombos(as.matrix(X_df[, screened, drop = FALSE])), error = function(e) NULL)
                    if (!is.null(lc) && length(lc$remove) > 0L) {
                        keep_s <- setdiff(seq_along(screened), lc$remove)
                        if (length(keep_s) >= 1L) screened <- screened[keep_s]
                    }
                    if (length(screened) >= 2L) {
                        cmat <- suppressWarnings(stats::cor(as.matrix(X_df[, screened, drop = FALSE])))
                        drop_c <- character(0)
                        for (i in seq_len(length(screened) - 1L)) {
                            if (screened[i] %in% drop_c) next
                            for (j in (i + 1L):length(screened)) {
                                if (screened[j] %in% drop_c) next
                                r_ij <- cmat[i, j]
                                if (is.finite(r_ij) && abs(r_ij) > 0.99) {
                                    drop_c <- c(drop_c, screened[j])
                                }
                            }
                        }
                        screened <- setdiff(screened, drop_c)
                    }
                }
                if (length(screened) == 0L) screened <- ordered_feats[1L]

                fit_coxph_safe <- function(cand_feats) {
                    cand_feats <- as.character(cand_feats)
                    if (length(cand_feats) == 0L || any(is.na(cand_feats) | !grepl("^[A-Za-z0-9_.]+$", cand_feats)) || !all(cand_feats %in% colnames(X_df))) {
                        return(NULL)
                    }
                    df_sub <- X_df[, cand_feats, drop = FALSE]
                    df_sub$.surv_time <- train_time
                    df_sub$.surv_event <- train_event
                    rhs_expr <- Reduce(function(a, b) call("+", a, b), lapply(cand_feats, as.name))
                    frm <- stats::as.formula(bquote(survival::Surv(.surv_time, .surv_event) ~ .(rhs_expr)), env = environment())
                    has_sep <- FALSE
                    cph <- tryCatch(
                        withCallingHandlers(
                            survival::coxph(frm, data = df_sub, ties = "efron", control = survival::coxph.control(iter.max = 50)),
                            warning = function(w) {
                                msg <- conditionMessage(w)
                                if (grepl("converged before variable|infinite", msg, ignore.case = TRUE)) {
                                    has_sep <<- TRUE
                                }
                                invokeRestart("muffleWarning")
                            }
                        ),
                        error = function(e) e
                    )
                    if (inherits(cph, "error") || is.null(cph)) return(NULL)
                    cf <- stats::coef(cph)
                    if (has_sep || any(!is.finite(cf)) || any(abs(cf) > 20)) return(NULL)
                    cph
                }

                cph_fit <- fit_coxph_safe(screened)
                if (is.null(cph_fit) && length(screened) > 1L) {
                    screened <- screened[seq_len(min(3L, length(screened) - 1L))]
                    cph_fit <- fit_coxph_safe(screened)
                }
                if (is.null(cph_fit)) {
                    screened <- screened[1L]
                    df_sub <- X_df[, screened, drop = FALSE]
                    df_sub$.surv_time <- train_time
                    df_sub$.surv_event <- train_event
                    if (is.na(screened[1L]) || !grepl("^[A-Za-z0-9_.]+$", screened[1L]) || !(screened[1L] %in% colnames(X_df))) {
                        stop("Invalid feature column identifier for survival formula")
                    }
                    frm <- stats::as.formula(bquote(survival::Surv(.surv_time, .surv_event) ~ .(as.name(screened[1L]))), env = environment())
                    cph_fit <- suppressWarnings(survival::coxph(frm, data = df_sub, ties = "efron", control = survival::coxph.control(iter.max = 50)))
                }

                sm <- summary(cph_fit)$coefficients
                cf_names <- gsub("^`|`$", "", rownames(sm))
                beta_v <- as.numeric(sm[, "coef"])
                se_v <- as.numeric(sm[, "se(coef)"])
                z_v <- as.numeric(sm[, "z"])
                p_v <- as.numeric(sm[, "Pr(>|z|)"])
                coef_tbl <- data.frame(
                    feature = cf_names,
                    beta = beta_v,
                    hr = exp(pmax(pmin(beta_v, 20), -20)),
                    se = se_v,
                    z = z_v,
                    pvalue = p_v,
                    stringsAsFactors = FALSE
                )

                list(
                    engine = model_name,
                    backend = "coxph",
                    fit = cph_fit,
                    alpha = NA_real_,
                    selectedLambda = NA_real_,
                    screenedFeatures = cf_names,
                    coefTable = coef_tbl
                )
            }
        }, elapsed = as.numeric(timeout_sec), cpu = Inf, onTimeout = "error"),
        error = function(e) e
    )

    if (inherits(fit_result, "error") || is.null(fit_result)) {
        results$data <- if (inherits(fit_result, "error")) conditionMessage(fit_result) else "Survival model fit failed"
        return(results)
    }

    t_elapsed <- as.numeric(difftime(Sys.time(), t_start, units = "secs"))

    fit_obj <- list(
        isSurvival = TRUE,
        modelType = "Survival",
        method = model_name,
        engine = fit_result$engine,
        backend = fit_result$backend,
        fit = fit_result$fit,
        alpha = fit_result$alpha,
        selectedLambda = fit_result$selectedLambda,
        activeFeatures = active_features,
        screenedFeatures = fit_result$screenedFeatures,
        rawInputCols = design$raw_input_cols,
        trainMedians = design$train_medians,
        foldPP = design$fold_pp,
        pandora_assay_fit = design$assay_fit,
        trainingData = design$X_raw,
        coefTable = fit_result$coefTable,
        outcomeCol = outcome_col,
        timeCol = time_col,
        riskMedianTrain = NA_real_,
        times = list(everything = c(0, 0, t_elapsed))
    )

    # Compute strictly training-partition linear predictor & median cutpoint
    tr_batch_meta <- if (!is.null(batch_spec) && isTRUE(batch_spec$enabled)) {
        if (!is.null(batch_spec$meta_lookup)) batch_spec$meta_lookup else batch_spec$meta_df
    } else {
        NULL
    }
    tr_pred <- predictSurvivalModel(fit_obj, train_df, batch_meta = tr_batch_meta)
    if (!isTRUE(tr_pred$status)) {
        results$data <- tr_pred$error %||% "Failed predicting survival risk on training set"
        return(results)
    }
    risk_median <- as.numeric(stats::median(tr_pred$predictions, na.rm = TRUE))
    fit_obj$riskMedianTrain <- risk_median

    tr_cidx <- tryCatch(
        as.numeric(survival::concordance(y_surv ~ tr_pred$predictions, reverse = TRUE)$concordance),
        error = function(e) NA_real_
    )
    fit_obj$trainPerf <- data.frame(TrainCIndex = tr_cidx, stringsAsFactors = FALSE)

    results$status <- TRUE
    results$data <- fit_obj
    results
}

#' @title Predict linear predictor risk scores for a fitted PANDORA survival model
predictSurvivalModel <- function(survivalFitObj, newdata, batch_meta = NULL) {
    results <- list(status = FALSE, type = "risk", predictions = NULL, riskGroup = NULL, riskMedianTrain = NULL, error = NULL)
    if (is.null(survivalFitObj) || !isTRUE(survivalFitObj$isSurvival)) {
        results$error <- "Invalid survival model object"
        return(results)
    }
    if (is.null(newdata) || !is.data.frame(newdata) || nrow(newdata) == 0L) {
        results$error <- "Empty newdata for survival prediction"
        return(results)
    }

    raw_cols <- survivalFitObj$rawInputCols
    cur <- data.frame(matrix(NA_real_, nrow = nrow(newdata), ncol = length(raw_cols)), check.names = FALSE)
    colnames(cur) <- raw_cols
    for (cn in intersect(raw_cols, names(newdata))) {
        v <- newdata[[cn]]
        cur[[cn]] <- if (is.numeric(v)) as.numeric(v) else suppressWarnings(as.numeric(as.character(v)))
    }

    ml <- NULL
    if (!is.null(batch_meta) && is.data.frame(batch_meta) && nrow(batch_meta) == nrow(cur)) {
        te_keys <- sprintf("te_%d", seq_len(nrow(cur)))
        rownames(cur) <- te_keys
        ml <- batch_meta
        rownames(ml) <- te_keys
    }

    if (!is.null(survivalFitObj$foldPP) && exists("pandoraApplyFoldPP", mode = "function")) {
        cur <- pandoraApplyFoldPP(cur, survivalFitObj$foldPP, meta_lookup = ml)
    } else if (!is.null(survivalFitObj$pandora_assay_fit) && exists("pandoraAssayTransformApply", mode = "function")) {
        cur <- pandoraAssayTransformApply(cur, survivalFitObj$pandora_assay_fit)
    }

    active_feats <- survivalFitObj$activeFeatures
    train_meds <- survivalFitObj$trainMedians
    out_df <- data.frame(matrix(0.0, nrow = nrow(cur), ncol = length(active_feats)), check.names = FALSE)
    colnames(out_df) <- active_feats
    for (cn in active_feats) {
        if (cn %in% names(cur)) {
            v <- as.numeric(cur[[cn]])
            med_v <- if (!is.null(train_meds) && cn %in% names(train_meds) && is.finite(train_meds[[cn]])) train_meds[[cn]] else 0.0
            v[!is.finite(v)] <- med_v
            out_df[[cn]] <- v
        } else {
            med_v <- if (!is.null(train_meds) && cn %in% names(train_meds) && is.finite(train_meds[[cn]])) train_meds[[cn]] else 0.0
            out_df[[cn]] <- rep(med_v, nrow(cur))
        }
    }

    lp <- tryCatch({
        if (identical(survivalFitObj$backend, "glmnet")) {
            as.numeric(stats::predict(
                survivalFitObj$fit,
                newx = as.matrix(out_df[, active_feats, drop = FALSE]),
                s = survivalFitObj$selectedLambda,
                type = "link"
            ))
        } else {
            sf <- survivalFitObj$screenedFeatures
            as.numeric(stats::predict(
                survivalFitObj$fit,
                newdata = out_df[, sf, drop = FALSE],
                type = "lp"
            ))
        }
    }, error = function(e) e)

    if (inherits(lp, "error") || is.null(lp) || all(!is.finite(lp))) {
        results$error <- if (inherits(lp, "error")) conditionMessage(lp) else "Survival prediction returned non-finite values"
        return(results)
    }

    results$status <- TRUE
    results$predictions <- lp
    results$riskMedianTrain <- survivalFitObj$riskMedianTrain
    if (!is.null(survivalFitObj$riskMedianTrain) && is.finite(survivalFitObj$riskMedianTrain)) {
        results$riskGroup <- factor(ifelse(lp >= survivalFitObj$riskMedianTrain, "High", "Low"), levels = c("Low", "High"))
    }
    results
}

#' @title Compute survival evaluation metrics using strictly training-median dichotomization
computeSurvivalMetrics <- function(survivalFitObj, train_df, test_df, outcome_col, time_col, train_batch_meta = NULL, test_batch_meta = NULL) {
    tr_ev <- as.integer(suppressWarnings(as.numeric(as.character(train_df[[outcome_col]]))))
    tr_tm <- suppressWarnings(as.numeric(as.character(train_df[[time_col]])))
    te_ev <- as.integer(suppressWarnings(as.numeric(as.character(test_df[[outcome_col]]))))
    te_tm <- suppressWarnings(as.numeric(as.character(test_df[[time_col]])))

    tr_pred <- predictSurvivalModel(survivalFitObj, train_df, batch_meta = train_batch_meta)$predictions
    te_pred <- predictSurvivalModel(survivalFitObj, test_df, batch_meta = test_batch_meta)$predictions

    risk_med <- survivalFitObj$riskMedianTrain
    if (is.null(risk_med) || !is.finite(risk_med)) {
        risk_med <- as.numeric(stats::median(tr_pred, na.rm = TRUE))
    }

    tr_grp <- factor(ifelse(tr_pred >= risk_med, "High", "Low"), levels = c("Low", "High"))
    te_grp <- factor(ifelse(te_pred >= risk_med, "High", "Low"), levels = c("Low", "High"))

    tr_cidx <- tryCatch(
        as.numeric(survival::concordance(survival::Surv(tr_tm, tr_ev) ~ tr_pred, reverse = TRUE)$concordance),
        error = function(e) NA_real_
    )
    te_cidx <- tryCatch(
        as.numeric(survival::concordance(survival::Surv(te_tm, te_ev) ~ te_pred, reverse = TRUE)$concordance),
        error = function(e) NA_real_
    )

    lr_p <- NA_real_
    hr_val <- NA_real_
    hr_lo <- NA_real_
    hr_hi <- NA_real_

    te_grp_drop <- droplevels(te_grp[!is.na(te_grp)])
    if (nlevels(te_grp_drop) == 2L && length(te_tm) >= 2L) {
        lr_p <- tryCatch(
            as.numeric(survival::survdiff(survival::Surv(te_tm, te_ev) ~ te_grp)$pvalue),
            error = function(e) NA_real_
        )
        hr_fit <- tryCatch(
            suppressWarnings(survival::coxph(survival::Surv(te_tm, te_ev) ~ te_grp)),
            error = function(e) NULL
        )
        if (!is.null(hr_fit)) {
            b <- suppressWarnings(as.numeric(stats::coef(hr_fit)[1L]))
            if (is.finite(b) && abs(b) < 15) {
                hr_val <- exp(b)
                ci <- tryCatch(suppressWarnings(stats::confint(hr_fit)), error = function(e) NULL)
                if (!is.null(ci) && nrow(ci) >= 1L && all(is.finite(ci[1L, ]))) {
                    hr_lo <- exp(as.numeric(ci[1L, 1L]))
                    hr_hi <- exp(as.numeric(ci[1L, 2L]))
                }
            }
        }
    }

    if (!is.finite(hr_val) && length(te_pred) >= 3L && stats::sd(te_pred, na.rm = TRUE) > 0) {
        sc_lp <- as.numeric(scale(te_pred))
        hr_cont <- tryCatch(
            suppressWarnings(survival::coxph(survival::Surv(te_tm, te_ev) ~ sc_lp)),
            error = function(e) NULL
        )
        if (!is.null(hr_cont)) {
            b <- suppressWarnings(as.numeric(stats::coef(hr_cont)[1L]))
            if (is.finite(b) && abs(b) < 15) {
                hr_val <- exp(b)
                ci <- tryCatch(suppressWarnings(stats::confint(hr_cont)), error = function(e) NULL)
                if (!is.null(ci) && nrow(ci) >= 1L && all(is.finite(ci[1L, ]))) {
                    hr_lo <- exp(as.numeric(ci[1L, 1L]))
                    hr_hi <- exp(as.numeric(ci[1L, 2L]))
                }
            }
        }
    }

    list(
        metrics = c(
            TrainCIndex = tr_cidx,
            CIndex = te_cidx,
            LogRankPValue = lr_p,
            HazardRatio = hr_val
        ),
        hrCI = c(lower95 = hr_lo, upper95 = hr_hi),
        riskMedianTrain = risk_med,
        trainRiskScores = tr_pred,
        testRiskScores = te_pred,
        trainRiskGroup = tr_grp,
        testRiskGroup = te_grp,
        trainData = data.frame(time = tr_tm, event = tr_ev, riskScore = tr_pred, riskGroup = as.character(tr_grp), stringsAsFactors = FALSE),
        testData = data.frame(time = te_tm, event = te_ev, riskScore = te_pred, riskGroup = as.character(te_grp), stringsAsFactors = FALSE)
    )
}

#' @title Extract normalized variable importance table compatible with models_variables
extractSurvivalVarImportance <- function(survivalFitObj) {
    if (is.null(survivalFitObj) || is.null(survivalFitObj$coefTable) || nrow(survivalFitObj$coefTable) == 0L) {
        return(NULL)
    }
    ct <- survivalFitObj$coefTable
    raw_score <- if (identical(survivalFitObj$backend, "coxph") && "z" %in% names(ct) && any(is.finite(ct$z))) {
        ifelse(is.finite(ct$z), abs(ct$z), abs(ct$beta))
    } else {
        abs(ct$beta)
    }
    raw_score[!is.finite(raw_score)] <- 0.0
    max_s <- max(raw_score, na.rm = TRUE)
    min_s <- min(raw_score, na.rm = TRUE)
    score_perc <- if (length(raw_score) >= 2L && is.finite(max_s) && (max_s - min_s) > 0) {
        ((raw_score - min_s) / (max_s - min_s)) * 100
    } else if (is.finite(max_s) && max_s > 0) {
        (raw_score / max_s) * 100
    } else {
        rep(0.0, length(raw_score))
    }

    data.frame(
        feature_name = as.character(ct$feature),
        score_perc = round(as.numeric(score_perc), 6),
        score_no = round(as.numeric(raw_score), 6),
        rank = as.integer(rank(-raw_score, ties.method = "first")),
        drm_id = 0L,
        stringsAsFactors = FALSE
    )
}
