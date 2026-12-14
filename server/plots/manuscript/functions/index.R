# Manuscript Methods, TRIPOD+AI Checklist, Deduplicated BibTeX, Reproducible .R & Offline HTML Generator

`%||%` <- function(a, b) if (is.null(a)) b else a

ms_resolve_cache_dir <- function() {
    if (exists("resolve_plots_cache_dir", mode = "function")) {
        return(resolve_plots_cache_dir())
    }
    if (exists("get_plots_cache_dir", mode = "function")) {
        return(get_plots_cache_dir())
    }
    d <- file.path(tempdir(check = TRUE), "plots_cache")
    if (!dir.exists(d)) dir.create(d, recursive = TRUE, showWarnings = FALSE)
    d
}

ms_single_line <- function(x, default = "", max_chars = 512L) {
    if (is.null(x) || length(x) == 0L || is.na(x[1L])) {
        return(default)
    }
    s <- as.character(x[1L])
    s <- gsub("[[:cntrl:]]+", " ", s, perl = TRUE)
    s <- trimws(gsub("\\s+", " ", s, perl = TRUE))
    if (!nzchar(s)) return(default)
    if (is.finite(max_chars) && max_chars > 0L && nchar(s, type = "chars", allowNA = TRUE) > max_chars) {
        s <- substr(s, 1L, as.integer(max_chars))
    }
    s
}

ms_escape_md <- function(x, default = "", inline_code = FALSE, max_chars = 512L) {
    s <- ms_single_line(x, default = default, max_chars = max_chars)
    if (isTRUE(inline_code)) {
        s <- gsub("`", "'", s, fixed = TRUE)
        s <- gsub("|", "/", s, fixed = TRUE)
        return(s)
    }
    s <- gsub("\\", "\\\\", s, fixed = TRUE)
    s <- gsub("`", "\\`", s, fixed = TRUE)
    s <- gsub("<", "&lt;", s, fixed = TRUE)
    s <- gsub(">", "&gt;", s, fixed = TRUE)
    s <- gsub("|", "/", s, fixed = TRUE)
    s <- gsub("[", "\\[", s, fixed = TRUE)
    s <- gsub("]", "\\]", s, fixed = TRUE)
    s
}

ms_escape_r_string <- function(x, default = "") {
    s <- ms_single_line(x, default = default, max_chars = 2048L)
    paste(deparse(s), collapse = "")
}

ms_safe_fence <- function(text, lang = "") {
    txt <- if (is.null(text) || length(text) == 0L) "" else paste(as.character(text), collapse = "\n")
    m <- regmatches(txt, gregexpr("`{3,}", txt, perl = TRUE))[[1L]]
    fence_len <- if (length(m) > 0L) max(nchar(m)) + 1L else 3L
    fence <- paste(rep("`", fence_len), collapse = "")
    c(paste0(fence, lang), txt, fence)
}

ms_atomic_write_text <- function(txt, path) {
    if (exists("create_directory", mode = "function")) {
        create_directory(dirname(path))
    } else {
        dir.create(dirname(path), recursive = TRUE, showWarnings = FALSE, mode = "0770")
    }
    tmp <- paste0(path, ".tmp.", Sys.getpid(), ".", sample.int(1e6, 1L))
    on.exit(if (file.exists(tmp)) unlink(tmp), add = TRUE)
    writeLines(txt, con = tmp, useBytes = TRUE)
    invisible(try(suppressWarnings(Sys.chmod(tmp, mode = "0660", use_umask = FALSE)), silent = TRUE))
    file.rename(tmp, path)
    invisible(try(suppressWarnings(Sys.chmod(path, mode = "0660", use_umask = FALSE)), silent = TRUE))
    invisible(TRUE)
}

ms_atomic_save_rds <- function(obj, path) {
    if (exists("atomicSaveRDS", mode = "function")) {
        return(atomicSaveRDS(obj, path))
    }
    dir.create(dirname(path), recursive = TRUE, showWarnings = FALSE)
    tmp <- paste0(path, ".tmp.", Sys.getpid(), ".", sample.int(1e6, 1L))
    on.exit(if (file.exists(tmp)) unlink(tmp), add = TRUE)
    saveRDS(obj, file = tmp, compress = FALSE)
    file.rename(tmp, path)
}

ms_fmt_num <- function(x, digits = 3L) {
    v <- suppressWarnings(as.numeric(x)[1])
    if (is.na(v) || !is.finite(v)) return("NA")
    formatC(v, digits = digits, format = "f")
}

ms_fmt_pval <- function(x) {
    v <- suppressWarnings(as.numeric(x)[1])
    if (is.na(v) || !is.finite(v)) return("NA")
    if (v < 0.0001) return(formatC(v, digits = 2L, format = "e"))
    formatC(v, digits = 4L, format = "f")
}

#' @title Build copy-ready STAR Methods / Nature Immunology prose
build_star_methods_prose <- function(ctx) {
    mode_chr <- tolower(ms_single_line(ctx$outcomeMode, default = "classification", max_chars = 32L))
    if (!(mode_chr %in% c("classification", "regression", "survival"))) mode_chr <- "classification"
    q_name <- ms_escape_md(ctx$queueName, default = paste0("Queue #", as.integer(ctx$queueID %||% 0L)), inline_code = TRUE)
    out_col <- ms_escape_md(ctx$outcomeOrig %||% ctx$outcomeCol, default = "Outcome", inline_code = TRUE)
    n_tot <- suppressWarnings(as.integer(ctx$nTotal %||% 0L)[1L]); if (is.na(n_tot)) n_tot <- 0L
    n_tr <- suppressWarnings(as.integer(ctx$nTrain %||% 0L)[1L]); if (is.na(n_tr)) n_tr <- 0L
    n_te <- suppressWarnings(as.integer(ctx$nTest %||% 0L)[1L]); if (is.na(n_te)) n_te <- 0L
    split_pct <- if (!is.null(ctx$partitionSplit) && is.finite(suppressWarnings(as.numeric(ctx$partitionSplit)[1L]))) {
        pct <- suppressWarnings(as.numeric(ctx$partitionSplit)[1L])
        if (pct <= 1) round(pct * 100) else round(pct)
    } else if (n_tot > 0L && n_tr > 0L) {
        round(100 * n_tr / n_tot)
    } else {
        75L
    }
    n_feat <- suppressWarnings(as.integer(ctx$nFeatures %||% 0L)[1L]); if (is.na(n_feat)) n_feat <- 0L
    grp_col_raw <- ms_single_line(ctx$groupColumnOrig %||% ctx$groupColumn, default = "")
    has_grp <- nzchar(grp_col_raw)
    grp_col <- ms_escape_md(grp_col_raw, inline_code = TRUE)
    surv_col <- ms_escape_md(ctx$survivalTimeOrig %||% ctx$survivalTimeColumn, default = "time", inline_code = TRUE)
    classes_vec <- vapply(as.character(unlist(ctx$outcomeClasses %||% character(0))), function(v) ms_escape_md(v, default = ""), character(1))
    classes_vec <- classes_vec[nzchar(classes_vec)]

    # 1. Cohort & Partitioning
    mode_desc <- if (identical(mode_chr, "regression")) {
        sprintf("continuous outcome regression modeling of `%s`", out_col)
    } else if (identical(mode_chr, "survival")) {
        sprintf("time-to-event survival risk modeling (event status `%s`, follow-up time `%s`)", out_col, as.character(surv_col %||% "time"))
    } else {
        cls_txt <- if (length(classes_vec) >= 2L) paste0(" (", paste(classes_vec, collapse = " vs. "), ")") else ""
        sprintf("supervised classification of `%s`%s", out_col, cls_txt)
    }

    part_txt <- if (has_grp) {
        sprintf(
            "Samples were partitioned into training (n = %d) and held-out testing (n = %d) sets (%d%%/%d%%) using outcome-stratified, donor/batch-disjoint grouping on `%s` so that all longitudinal or technical replicates from any subject remained strictly within a single partition, and `%s` was excluded from all model predictors.",
            n_tr, n_te, split_pct, 100L - split_pct, as.character(grp_col), as.character(grp_col)
        )
    } else {
        strat_note <- if (identical(mode_chr, "regression")) "quantile-stratified" else if (identical(mode_chr, "survival")) "event-stratified" else "class-stratified"
        sprintf(
            "Samples were partitioned into training (n = %d) and held-out testing (n = %d) sets (%d%%/%d%%) using %s splitting (`caret::createDataPartition`).",
            n_tr, n_te, split_pct, 100L - split_pct, strat_note
        )
    }
    rfe_txt <- if (isTRUE(ctx$backwardSelection)) {
        " Recursive feature elimination (RFE) was executed prior to final model comparison to isolate an informative subset of predictors."
    } else {
        ""
    }
    s1 <- sprintf(
        "#### Study Design, Cohort & Data Partitioning\n\nAnalyses were performed on cohort `%s` (N = %d total samples, %d predictor features) using PANDORA for %s. %s%s",
        q_name, n_tot, n_feat, mode_desc, part_txt, rfe_txt
    )

    # 2. Preprocessing & Imbalance
    pp_vec <- as.character(unlist(ctx$preProcess %||% character(0)))
    pp_vec <- pp_vec[nzchar(pp_vec)]
    pp_map <- c(
        asinh5 = "CyTOF arcsinh cofactor-5 (`asinh(x/5)`)",
        asinh150 = "flow cytometry arcsinh cofactor-150 (`asinh(x/150)`)",
        log2_lod = "left-censored `log2(max(x, LOD_j/2))` with per-feature LOD learned strictly from positive training values",
        clr = "compositional centered log-ratio (`clr`) with training-learned positive pseudocount",
        pareto = "Pareto scaling (`(x - mean_train) / sqrt(sd_train)`)",
        YeoJohnson = "Yeo-Johnson power transformation",
        BoxCox = "Box-Cox power transformation",
        range = "min-max `[0, 1]` range scaling",
        center = "mean centering",
        scale = "unit-variance scaling",
        knnImpute = "k-nearest-neighbor imputation",
        bagImpute = "bagged-tree imputation",
        medianImpute = "training-median imputation",
        zv = "zero-variance pruning",
        nzv = "near-zero-variance pruning",
        corr = "high-collinearity pruning",
        pca = "PCA projection",
        ica = "ICA projection"
    )
    pp_desc <- if (length(pp_vec) > 0L) {
        pp_clean <- vapply(pp_vec, function(v) ms_escape_md(v, inline_code = TRUE, max_chars = 64L), character(1))
        labels <- ifelse(pp_vec %in% names(pp_map), pp_map[pp_vec], paste0("`", pp_clean, "`"))
        paste0("Feature preprocessing applied ", paste(labels, collapse = ", "), ". All transformation parameters (LOD floors, pseudocounts, centering/scaling moments, and imputation statistics) were fitted strictly inside training data and cross-validation folds without accessing held-out test or external validation cohorts.")
    } else {
        "Features were analyzed on their native scale without additional parametric transformations; fold-internal missing-value safeguards were restricted strictly to training statistics."
    }
    imb_mode <- tolower(trimws(as.character(ctx$imbalanceSampling %||% "none")[1]))
    imb_desc <- if (identical(mode_chr, "classification") && imb_mode %in% c("down", "up", "smote")) {
        imb_lbl <- if (imb_mode == "smote") "pure-R nearest-neighbor SMOTE synthesis (`RANN::nn2`, with automatic upsampling fallback for minority classes < 5)" else if (imb_mode == "down") "random majority-class down-sampling" else "random minority-class up-sampling"
        sprintf(" Class imbalance was addressed via %s executed strictly inside each cross-validation training fold, leaving held-out validation folds and the testing partition untouched.", imb_lbl)
    } else if (identical(mode_chr, "survival")) {
        " Continuous linear-predictor risk scores were dichotomized into High- vs. Low-risk strata using the training-partition median risk cutpoint (`riskMedianTrain`) to ensure zero test-set threshold leakage."
    } else {
        ""
    }
    s2 <- sprintf("#### Assay-Aware Preprocessing & Resampling Controls\n\n%s%s", pp_desc, imb_desc)

    # 3. Model Training & CV
    pkg_labels <- vapply(ctx$packages %||% list(), function(p) sprintf("%s (`%s`)", ms_escape_md(p$label %||% p$internal_id, default = "model"), ms_escape_md(p$internal_id, default = "model", inline_code = TRUE)), character(1))
    pkg_txt <- if (length(pkg_labels) > 0L) paste(pkg_labels, collapse = "; ") else "configured PANDORA estimators"
    cv_method_safe <- ms_escape_md(ctx$cvMethod, default = "", inline_code = TRUE, max_chars = 64L)
    cv_txt <- if (nzchar(cv_method_safe)) {
        if (has_grp) {
            sprintf("group-blocked %d-fold cross-validation (`caret::groupKFold`, %d repeat(s))", as.integer(ctx$cvFolds %||% 10L), as.integer(ctx$cvRepeats %||% 1L))
        } else {
            sprintf("%d-fold cross-validation (`%s`, %d repeat(s))", as.integer(ctx$cvFolds %||% 10L), cv_method_safe, as.integer(ctx$cvRepeats %||% 2L))
        }
    } else {
        if (has_grp) "group-blocked cross-validation (`caret::groupKFold`)" else "repeated stratified k-fold cross-validation"
    }
    opt_metric <- if (identical(mode_chr, "regression")) "root mean squared error (`RMSE`)" else if (identical(mode_chr, "survival")) "Cox partial-likelihood deviance / Harrell's concordance index (`C-index`)" else "classification `Accuracy`"
    s3 <- sprintf(
        "#### Machine Learning & Statistical Modeling\n\nModels were trained in %s (caret v%s, glmnet v%s, survival v%s) using %s optimizing %s. Evaluated algorithms comprised: %s.",
        as.character(ctx$rVersion %||% R.version.string),
        as.character(ctx$caretVersion %||% as.character(utils::packageVersion("caret"))),
        as.character(ctx$glmnetVersion %||% as.character(utils::packageVersion("glmnet"))),
        as.character(ctx$survivalVersion %||% as.character(utils::packageVersion("survival"))),
        cv_txt, opt_metric, pkg_txt
    )

    # 4. Statistical Chance & Permuted-Label Control
    s4 <- ""
    if (identical(mode_chr, "classification")) {
        n_cls <- max(2L, length(classes_vec))
        cj <- ctx$chanceStats
        cj_txt <- if (!is.null(cj) && !is.null(cj$thresholds$theoretical)) {
            sprintf(
                "To guard against small-sample decoding optimism, empirical test-set accuracies were evaluated against exact inverse-binomial Combrisson & Jerbi (2015) statistical chance thresholds at N_test = %d (theoretical chance 1/%d = %s; alpha = 0.05 threshold = %s, alpha = 0.01 = %s, alpha = 0.001 = %s; majority-class No-Information Rate = %s, alpha = 0.05 = %s).",
                n_te, n_cls, ms_fmt_num(cj$theoreticalChance),
                ms_fmt_num(cj$thresholds$theoretical$alpha05),
                ms_fmt_num(cj$thresholds$theoretical$alpha01),
                ms_fmt_num(cj$thresholds$theoretical$alpha001),
                ms_fmt_num(cj$majorityClassNIR),
                ms_fmt_num(cj$thresholds$nir$alpha05)
            )
        } else {
            sprintf("Empirical test-set accuracies were benchmarked against exact inverse-binomial Combrisson & Jerbi (2015) small-sample chance thresholds for N_test = %d and %d classes.", n_te, n_cls)
        }
        null_txt <- if (isTRUE(ctx$hasPermutedTwin) && !is.null(ctx$nullComparison)) {
            nc <- ctx$nullComparison
            sprintf(
                " In addition, a paired permuted-label null control resample (`data_source = 3`) sharing the exact train/test row partition and feature subset was trained in parallel across all selected algorithms; the top real model outperformed its paired permuted twin by delta Accuracy = %s, delta Balanced Accuracy = %s, and delta Test AUROC = %s.",
                ms_fmt_num(nc$deltaAccuracy), ms_fmt_num(nc$deltaBalancedAccuracy), ms_fmt_num(nc$deltaPredictAUC)
            )
        } else {
            ""
        }
        s4 <- sprintf("#### Small-Sample Statistical Chance & Null Validation\n\n%s%s", cj_txt, null_txt)
    }

    # 5. Performance, Biomarkers & External Validation
    best <- ctx$bestModel
    best_name_safe <- if (!is.null(best)) ms_escape_md(best$modelName, default = "model", inline_code = TRUE) else "model"
    perf_txt <- if (!is.null(best)) {
        if (identical(mode_chr, "regression")) {
            sprintf(
                "The top-performing model (`%s`) achieved held-out testing RMSE = %s, R^2 = %s, MAE = %s, Pearson r = %s, and Spearman rho = %s.",
                best_name_safe, ms_fmt_num(best$RMSE), ms_fmt_num(best$Rsquared), ms_fmt_num(best$MAE), ms_fmt_num(best$PearsonR), ms_fmt_num(best$SpearmanRho)
            )
        } else if (identical(mode_chr, "survival")) {
            sprintf(
                "The top-performing Cox model (`%s`) achieved training C-index = %s, held-out testing C-index = %s, log-rank p = %s, and High- vs. Low-risk Hazard Ratio = %s.",
                best_name_safe, ms_fmt_num(best$TrainCIndex), ms_fmt_num(best$CIndex), ms_fmt_pval(best$LogRankPValue), ms_fmt_num(best$HazardRatio)
            )
        } else {
            sprintf(
                "The top-performing classifier (`%s`) achieved held-out testing Accuracy = %s, Balanced Accuracy = %s, and AUROC = %s (binomial p vs. theoretical chance = %s).",
                best_name_safe, ms_fmt_num(best$Accuracy), ms_fmt_num(best$BalancedAccuracy), ms_fmt_num(best$PredictAUC), ms_fmt_pval(best$binomPValueTheoretical)
            )
        }
    } else {
        "No completed model metrics were available at report generation time."
    }

    top_feats <- ctx$topFeatures
    feat_txt <- if (is.data.frame(top_feats) && nrow(top_feats) > 0L) {
        top_n <- utils::head(top_feats, 8L)
        safe_fn <- vapply(as.character(top_n$original), function(v) ms_escape_md(v, default = "feature"), character(1))
        items <- sprintf("%s (mean importance %.1f, rank %.1f)", safe_fn, suppressWarnings(as.numeric(top_n$meanImportance)), suppressWarnings(as.numeric(top_n$meanRank)))
        paste0(" Top consensus predictive biomarkers across evaluated models included ", paste(items, collapse = "; "), ".")
    } else {
        ""
    }

    ext_txt <- ""
    if (!is.null(ctx$externalCohortResult) && is.list(ctx$externalCohortResult)) {
        ext <- ctx$externalCohortResult
        n_ext_raw <- ext$summary$nSamples %||% ext$nSamples %||% ext$preflight$nSamples %||% NA
        n_ext_int <- suppressWarnings(as.integer(if (length(n_ext_raw) >= 1L) n_ext_raw[1L] else NA_integer_))
        ext_txt <- sprintf(
            " External cohort validation was performed on an independent dataset%s using saved training-fitted preprocessing parameters.",
            if (!is.na(n_ext_int) && n_ext_int >= 0L) sprintf(" (n = %d samples)", n_ext_int) else ""
        )
    }

    s5 <- sprintf("#### Model Performance, Biomarkers & External Validation\n\n%s%s%s", perf_txt, feat_txt, ext_txt)

    parts <- c(s1, s2, s3, if (nzchar(s4)) s4 else NULL, s5)
    paste(parts, collapse = "\n\n")
}

#' @title Build honest 14-item TRIPOD+AI completeness checklist
build_tripod_ai_checklist <- function(ctx) {
    mode_chr <- tolower(trimws(as.character(ctx$outcomeMode %||% "classification")[1]))
    has_grp <- !is.null(ctx$groupColumn) && length(ctx$groupColumn) > 0L && !is.na(ctx$groupColumn[1]) && nzchar(trimws(as.character(ctx$groupColumn)[1]))
    pp_vec <- as.character(unlist(ctx$preProcess %||% character(0)))
    has_imp <- any(pp_vec %in% c("knnImpute", "bagImpute", "medianImpute")) || isTRUE(as.integer(ctx$impute %||% 0L) > 0L)
    has_ext <- !is.null(ctx$externalCohortResult) && is.list(ctx$externalCohortResult) && length(ctx$externalCohortResult) > 0L
    has_null <- isTRUE(ctx$hasPermutedTwin) || isTRUE(ctx$permuteLabels)
    has_best <- !is.null(ctx$bestModel)
    has_feats <- is.data.frame(ctx$topFeatures) && nrow(ctx$topFeatures) > 0L
    imb_mode <- tolower(trimws(as.character(ctx$imbalanceSampling %||% "none")[1]))

    ms_out_c <- ms_escape_md(ctx$outcomeOrig %||% ctx$outcomeCol, default = "Outcome", inline_code = TRUE)
    ms_q_c <- ms_escape_md(ctx$queueName, default = "Dataset")
    ms_grp_c <- ms_escape_md(ctx$groupColumnOrig %||% ctx$groupColumn, default = "", inline_code = TRUE)
    ms_surv_c <- ms_escape_md(ctx$survivalTimeOrig %||% ctx$survivalTimeColumn, default = "time", inline_code = TRUE)
    ms_pp_c <- paste(vapply(pp_vec, function(v) ms_escape_md(v, default = "", max_chars = 64L), character(1)), collapse = ", ")
    ms_cv_c <- ms_escape_md(ctx$cvMethod, default = "repeatedcv", max_chars = 64L)
    ms_best_c <- if (has_best) ms_escape_md(ctx$bestModel$modelName, default = "model") else ""

    items <- list(
        list(id = 1L, domain = "Title & Abstract", item = "Specify prediction task, outcome mode, and study cohort", status = "Reported",
             evidence = sprintf("%s modeling on `%s` (%s)", mode_chr, ms_out_c, ms_q_c)),
        list(id = 2L, domain = "Source of Data", item = "Describe cohort size and train/test partition counts",
             status = if (isTRUE(as.integer(ctx$nTotal %||% 0L) > 0L) && isTRUE(as.integer(ctx$nTest %||% 0L) > 0L)) "Reported" else "Partial",
             evidence = sprintf("N = %d (Train = %d, Test = %d)", as.integer(ctx$nTotal %||% 0L), as.integer(ctx$nTrain %||% 0L), as.integer(ctx$nTest %||% 0L))),
        list(id = 3L, domain = "Participants", item = "Account for subject/donor/batch clustering across splits",
             status = if (has_grp) "Reported" else "Partial",
             evidence = if (has_grp) sprintf("Donor/batch column `%s` enforced via group-disjoint split & groupKFold", ms_grp_c) else "No subject/batch grouping column specified; independent samples assumed"),
        list(id = 4L, domain = "Outcome", item = "Define outcome variable, classes/units, or survival censoring time",
             status = "Reported",
             evidence = if (identical(mode_chr, "survival")) sprintf("Event `%s`, Time `%s`", ms_out_c, ms_surv_c) else sprintf("Outcome `%s` (%s)", ms_out_c, mode_chr)),
        list(id = 5L, domain = "Predictors", item = "Specify candidate predictor count and feature selection/RFE",
             status = if (isTRUE(as.integer(ctx$nFeatures %||% 0L) > 0L)) "Reported" else "Partial",
             evidence = sprintf("%d features; RFE = %s", as.integer(ctx$nFeatures %||% 0L), if (isTRUE(ctx$backwardSelection)) "Enabled" else "Disabled")),
        list(id = 6L, domain = "Sample Size", item = "Evaluate statistical power / small-sample chance thresholds",
             status = if (identical(mode_chr, "classification") && !is.null(ctx$chanceStats)) "Reported" else if (isTRUE(as.integer(ctx$nTest %||% 0L) >= 5L)) "Partial" else "Missing / User Action",
             evidence = if (identical(mode_chr, "classification") && !is.null(ctx$chanceStats)) sprintf("Combrisson & Jerbi (2015) alpha=0.05 threshold = %s at N_test=%d", ms_fmt_num(ctx$chanceStats$thresholds$theoretical$alpha05), as.integer(ctx$nTest %||% 0L)) else sprintf("N_test = %d", as.integer(ctx$nTest %||% 0L))),
        list(id = 7L, domain = "Missing Data", item = "Report missing-value handling without test-set leakage",
             status = if (has_imp) "Reported" else "Partial",
             evidence = if (has_imp) sprintf("Fold-internal imputation enabled (%s)", paste(intersect(pp_vec, c("knnImpute", "bagImpute", "medianImpute")), collapse = ", ")) else "No explicit imputation transform configured; complete/median fallback used where required"),
        list(id = 8L, domain = "Analytical Methods", item = "Specify assay preprocessing, CV resampling, and tuning metric",
             status = "Reported",
             evidence = sprintf("preProcess = [%s]; CV = %s; %d model(s)", ms_pp_c, ms_cv_c, length(ctx$packages %||% list()))),
        list(id = 9L, domain = "Class Imbalance / Risk", item = "Detail fold-internal imbalance sampling or survival risk cutpoint",
             status = if (identical(mode_chr, "regression")) "Not Applicable" else "Reported",
             evidence = if (identical(mode_chr, "classification")) sprintf("imbalanceSampling = `%s` (fold-internal)", ms_escape_md(imb_mode, default = "none", inline_code = TRUE)) else if (identical(mode_chr, "survival")) "Training-median linear predictor cutoff (zero test leakage)" else "Continuous regression"),
        list(id = 10L, domain = "Null Control", item = "Benchmark models against permuted-label null controls",
             status = if (has_null) "Reported" else "Partial",
             evidence = if (has_null) "Paired permuted-label twin resample (data_source = 3) evaluated in parallel" else "Permuted-label null control not enabled for this queue (available via Permutation & Chance tab)"),
        list(id = 11L, domain = "Model Performance", item = "Report held-out test discrimination, error, or survival metrics",
             status = if (has_best) "Reported" else "Missing / User Action",
             evidence = if (has_best) sprintf("Top model: %s", ms_best_c) else "No succeeded model metrics found"),
        list(id = 12L, domain = "Interpretability", item = "Report top predictive biomarkers and directionality",
             status = if (has_feats) "Reported" else "Partial",
             evidence = if (has_feats) sprintf("%d ranked biomarkers in models_variables", nrow(ctx$topFeatures)) else "Variable importance table unavailable for selected models"),
        list(id = 13L, domain = "External Validation", item = "Validate frozen models on an independent external cohort",
             status = if (has_ext) "Reported" else "Missing / User Action",
             evidence = if (has_ext) "External cohort prediction payload supplied and summarized" else "No external validation cohort evaluated yet (use Predict on CSV)"),
        list(id = 14L, domain = "Open Science", item = "Provide software versions, BibTeX citations, and reproducible code",
             status = "Reported",
             evidence = sprintf("%s + reproducible .R script + deduplicated BibTeX exported", as.character(ctx$rVersion %||% R.version.string)))
    )

    statuses <- vapply(items, `[[`, character(1), "status")
    summary <- list(
        reported = sum(statuses == "Reported"),
        partial = sum(statuses == "Partial"),
        missing = sum(statuses == "Missing / User Action"),
        notApplicable = sum(statuses == "Not Applicable"),
        total = length(items)
    )
    list(items = items, summary = summary)
}

#' @title Parse raw BibTeX text into individual @Type{key, ...} entry strings
split_bibtex_entries <- function(raw_lines) {
    txt <- paste(raw_lines, collapse = "\n")
    lines <- unlist(strsplit(txt, "\n", fixed = TRUE))
    entries <- character(0)
    cur <- character(0)
    depth <- 0L
    in_entry <- FALSE
    for (ln in lines) {
        if (!in_entry && grepl("^\\s*@[A-Za-z]+\\s*\\{", ln)) {
            in_entry <- TRUE
            cur <- ln
            depth <- lengths(regmatches(ln, gregexpr("\\{", ln))) - lengths(regmatches(ln, gregexpr("\\}", ln)))
            if (depth <= 0L) {
                entries <- c(entries, paste(cur, collapse = "\n"))
                in_entry <- FALSE
                cur <- character(0)
            }
        } else if (in_entry) {
            cur <- c(cur, ln)
            depth <- depth + lengths(regmatches(ln, gregexpr("\\{", ln))) - lengths(regmatches(ln, gregexpr("\\}", ln)))
            if (depth <= 0L) {
                entries <- c(entries, paste(cur, collapse = "\n"))
                in_entry <- FALSE
                cur <- character(0)
            }
        }
    }
    if (in_entry && length(cur) > 0L) entries <- c(entries, paste(cur, collapse = "\n"))
    entries
}

extract_bib_field <- function(entry_str, field_name) {
    pat <- paste0("(?is)\\b", field_name, "\\s*=\\s*(\\{(?:[^{}]|\\{[^{}]*\\})*\\}|\"[^\"]*\")")
    m <- regexpr(pat, entry_str, perl = TRUE)
    if (m <= 0L) return("")
    raw <- regmatches(entry_str, m)
    val <- sub(paste0("(?is)^\\s*", field_name, "\\s*=\\s*"), "", raw, perl = TRUE)
    val <- trimws(val)
    if (startsWith(val, "{") && endsWith(val, "}")) val <- substr(val, 2L, nchar(val) - 1L)
    if (startsWith(val, "\"") && endsWith(val, "\"")) val <- substr(val, 2L, nchar(val) - 1L)
    trimws(gsub("\\s+", " ", val))
}

#' @title Build deduplicated BibTeX references from DB citations/dependencies + core methodology
build_deduplicated_bibtex <- function(ctx) {
    mode_chr <- tolower(trimws(as.character(ctx$outcomeMode %||% "classification")[1]))
    raw_entries <- character(0)

    # Core methodology BibTeX entries
    core_entries <- c(
        "@Manual{R_Core_Team,\n  title = {R: A Language and Environment for Statistical Computing},\n  author = {{R Core Team}},\n  organization = {R Foundation for Statistical Computing},\n  address = {Vienna, Austria},\n  year = {2025},\n  url = {https://www.R-project.org/}\n}",
        "@Article{Kuhn_2008_caret,\n  title = {Building Predictive Models in R Using the caret Package},\n  author = {Max Kuhn},\n  journal = {Journal of Statistical Software},\n  year = {2008},\n  volume = {28},\n  number = {5},\n  pages = {1--26},\n  doi = {10.18637/jss.v028.i05}\n}",
        "@Article{Robin_2011_pROC,\n  title = {pROC: an open-source package for R and S+ to analyze and compare ROC curves},\n  author = {Xavier Robin and Natacha Turck and Alexandre Hainard and Natalia Tiberti and Fr{\\'e}d{\\'e}rique Lisacek and Jean-Charles Sanchez and Markus M{\\\"u}ller},\n  journal = {BMC Bioinformatics},\n  year = {2011},\n  volume = {12},\n  pages = {77},\n  doi = {10.1186/1471-2105-12-77}\n}",
        "@Article{Grau_2015_PRROC,\n  title = {PRROC: computing and visualizing precision-recall and receiver operating characteristic curves in R},\n  author = {Jan Grau and Ivo Grosse and Jens Keilwagen},\n  journal = {Bioinformatics},\n  year = {2015},\n  volume = {31},\n  number = {15},\n  pages = {2595--2597},\n  doi = {10.1093/bioinformatics/btv153}\n}",
        "@Article{Combrisson_Jerbi_2015,\n  title = {Exceeding chance level by chance: The caveat of theoretical chance levels in brain signal classification and statistical assessment of decoding accuracy},\n  author = {Etienne Combrisson and Karim Jerbi},\n  journal = {Journal of Neuroscience Methods},\n  year = {2015},\n  volume = {250},\n  pages = {126--136},\n  doi = {10.1016/j.jneumeth.2015.01.010}\n}",
        "@Article{Benjamini_Hochberg_1995,\n  title = {Controlling the False Discovery Rate: A Practical and Powerful Approach to Multiple Testing},\n  author = {Yoav Benjamini and Yosef Hochberg},\n  journal = {Journal of the Royal Statistical Society: Series B (Methodological)},\n  year = {1995},\n  volume = {57},\n  number = {1},\n  pages = {289--300},\n  doi = {10.1111/j.2517-6161.1995.tb02031.x}\n}",
        "@Book{Wickham_2016_ggplot2,\n  title = {ggplot2: Elegant Graphics for Data Analysis},\n  author = {Hadley Wickham},\n  publisher = {Springer-Verlag New York},\n  year = {2016},\n  isbn = {978-3-319-24277-4}\n}",
        "@Article{Collins_2024_TRIPOD_AI,\n  title = {TRIPOD+AI statement: updated guidance for reporting clinical prediction models that use regression or machine learning methods},\n  author = {Gary S. Collins and Karel G. M. Moons and Paula Dhiman and Richard D. Riley and Andrew L. Beam and Ben Van Calster and others},\n  journal = {BMJ},\n  year = {2024},\n  volume = {385},\n  pages = {e078378},\n  doi = {10.1136/bmj-2023-078378}\n}"
    )
    raw_entries <- c(raw_entries, core_entries)

    if (identical(mode_chr, "survival") || any(vapply(ctx$packages %||% list(), function(p) grepl("cox|glmnet", tolower(p$internal_id %||% "")), logical(1)))) {
        raw_entries <- c(
            raw_entries,
            "@Article{Friedman_2010_glmnet,\n  title = {Regularization Paths for Generalized Linear Models via Coordinate Descent},\n  author = {Jerome Friedman and Trevor Hastie and Robert Tibshirani},\n  journal = {Journal of Statistical Software},\n  year = {2010},\n  volume = {33},\n  number = {1},\n  pages = {1--22},\n  doi = {10.18637/jss.v033.i01}\n}",
            "@Article{Simon_2011_Coxnet,\n  title = {Regularization Paths for Cox's Proportional Hazards Model via Coordinate Descent},\n  author = {Noah Simon and Jerome Friedman and Trevor Hastie and Rob Tibshirani},\n  journal = {Journal of Statistical Software},\n  year = {2011},\n  volume = {39},\n  number = {5},\n  pages = {1--13},\n  doi = {10.18637/jss.v039.i05}\n}",
            "@Book{Therneau_Grambsch_2000_Survival,\n  title = {Modeling Survival Data: Extending the Cox Model},\n  author = {Terry M. Therneau and Patricia M. Grambsch},\n  publisher = {Springer},\n  address = {New York},\n  year = {2000},\n  doi = {10.1007/978-1-4757-3294-8}\n}"
        )
    }

    # Package dependencies & DB citations
    pkgs_seen <- character(0)
    idx_counter <- 0L
    for (pkg_item in (ctx$packages %||% list())) {
        deps <- as.character(unlist(pkg_item$dependencies %||% character(0)))
        c_map <- pkg_item$citations
        dep_names <- unique(c(deps, if (is.list(c_map) && length(names(c_map)) > 0L) names(c_map) else character(0)))
        dep_names <- dep_names[nzchar(trimws(dep_names))]
        for (dp in dep_names) {
            if (dp %in% pkgs_seen) next
            pkgs_seen <- c(pkgs_seen, dp)
            cit_obj <- tryCatch(suppressWarnings(utils::citation(dp)), error = function(e) NULL)
            added_from_r <- FALSE
            if (!is.null(cit_obj)) {
                bib_lines <- tryCatch(as.character(utils::toBibtex(cit_obj)), error = function(e) character(0))
                if (length(bib_lines) > 0L) {
                    parsed_e <- split_bibtex_entries(bib_lines)
                    if (length(parsed_e) > 0L) {
                        for (pe in parsed_e) {
                            idx_counter <- idx_counter + 1L
                            yr <- extract_bib_field(pe, "year")
                            yr_clean <- gsub("[^0-9]", "", yr)
                            if (!nzchar(yr_clean)) yr_clean <- "ND"
                            key_safe <- sprintf("%s_%s_%d", gsub("[^A-Za-z0-9]", "", dp), yr_clean, idx_counter)
                            # Always populate empty key or normalize existing key
                            pe_fixed <- sub("^(\\s*@[A-Za-z]+\\{)\\s*,", paste0("\\1", key_safe, ","), pe, perl = TRUE)
                            raw_entries <- c(raw_entries, pe_fixed)
                        }
                        added_from_r <- TRUE
                    }
                }
            }
            if (!added_from_r && is.list(c_map) && !is.null(c_map[[dp]])) {
                idx_counter <- idx_counter + 1L
                dp_safe <- gsub("[{}\\\\]", "", ms_single_line(dp, default = "pkg", max_chars = 128L))
                note_txt <- gsub("[{}\\\\]", "", ms_single_line(c_map[[dp]], default = "", max_chars = 1024L))
                key_safe <- sprintf("%s_DB_%d", gsub("[^A-Za-z0-9]", "", dp_safe), idx_counter)
                raw_entries <- c(raw_entries, sprintf("@Misc{%s,\n  title = {%s: R package citation},\n  author = {{%s Contributors}},\n  note = {%s}\n}", key_safe, dp_safe, dp_safe, note_txt))
            }
        }
    }

    # Deduplicate by normalized DOI or normalized title AND guarantee unique keys
    seen_dois <- character(0)
    seen_titles <- character(0)
    seen_keys <- character(0)
    kept <- character(0)

    for (ent in raw_entries) {
        ent_trim <- trimws(ent)
        if (!nzchar(ent_trim)) next

        doi_raw <- tolower(trimws(extract_bib_field(ent_trim, "doi")))
        doi_norm <- sub("^https?://(dx\\.)?doi\\.org/", "", doi_raw)
        title_norm <- tolower(gsub("[^a-z0-9]", "", extract_bib_field(ent_trim, "title")))

        if (nzchar(doi_norm) && (doi_norm %in% seen_dois)) next
        if (nzchar(title_norm) && (title_norm %in% seen_titles)) next

        # Extract & ensure unique key
        m_key <- regexpr("^\\s*@[A-Za-z]+\\{\\s*([^,\\s}]+)\\s*,", ent_trim, perl = TRUE)
        if (m_key > 0L) {
            hdr <- regmatches(ent_trim, m_key)
            cur_key <- sub("^\\s*@[A-Za-z]+\\{\\s*([^,\\s}]+)\\s*,$", "\\1", hdr, perl = TRUE)
        } else {
            cur_key <- paste0("Ref_", length(kept) + 1L)
            ent_trim <- sub("^(\\s*@[A-Za-z]+\\{)\\s*,", paste0("\\1", cur_key, ","), ent_trim, perl = TRUE)
        }

        uniq_key <- cur_key
        suffix <- 2L
        while (uniq_key %in% seen_keys) {
            uniq_key <- paste0(cur_key, "_", suffix)
            suffix <- suffix + 1L
        }
        if (!identical(uniq_key, cur_key)) {
            ent_trim <- sub(paste0("^(\\s*@[A-Za-z]+\\{\\s*)", gsub("([.^$|()*+?\\[\\]{}\\\\])", "\\\\\\1", cur_key), "(\\s*,)"),
                            paste0("\\1", uniq_key, "\\2"), ent_trim, perl = TRUE)
        }

        seen_keys <- c(seen_keys, uniq_key)
        if (nzchar(doi_norm)) seen_dois <- c(seen_dois, doi_norm)
        if (nzchar(title_norm)) seen_titles <- c(seen_titles, title_norm)
        kept <- c(kept, ent_trim)
    }

    paste(kept, collapse = "\n\n")
}

#' @title Build syntactically valid standalone reproducible .R script
build_reproducible_r_script <- function(ctx) {
    q_lit <- function(x) ms_escape_r_string(x, default = "")
    q_vec <- function(x) {
        v <- as.character(unlist(x))
        if (length(v) == 0L) return("character(0)")
        paste0("c(", paste(vapply(v, q_lit, character(1)), collapse = ", "), ")")
    }

    mode_chr <- tolower(ms_single_line(ctx$outcomeMode, default = "classification", max_chars = 32L))
    if (!(mode_chr %in% c("classification", "regression", "survival"))) mode_chr <- "classification"
    q_title_line <- ms_single_line(ctx$queueName, default = paste0("Queue_", as.integer(ctx$queueID %||% 0L)), max_chars = 256L)
    out_col <- ms_single_line(ctx$outcomeCol, default = "Outcome", max_chars = 256L)
    surv_col <- ms_single_line(ctx$survivalTimeColumn, default = "", max_chars = 256L)
    grp_col <- ms_single_line(ctx$groupColumn, default = "", max_chars = 256L)
    pp_vec <- vapply(as.character(unlist(ctx$preProcess %||% character(0))), function(z) ms_single_line(z, default = "", max_chars = 64L), character(1))
    pp_vec <- pp_vec[nzchar(pp_vec)]
    feat_vec <- if (is.data.frame(ctx$features) && "remapped" %in% names(ctx$features)) {
        as.character(ctx$features$remapped)
    } else if (!is.null(ctx$featureCols)) {
        as.character(unlist(ctx$featureCols))
    } else {
        character(0)
    }
    feat_vec <- vapply(feat_vec, function(z) ms_single_line(z, default = "", max_chars = 256L), character(1))
    feat_vec <- feat_vec[nzchar(feat_vec)]
    pkg_ids <- vapply(ctx$packages %||% list(), function(p) ms_single_line(p$internal_id, default = "rf", max_chars = 64L), character(1))
    pkg_ids <- pkg_ids[grepl("^[A-Za-z0-9._-]+$", pkg_ids)]
    if (length(pkg_ids) == 0L) pkg_ids <- "rf"
    imb_mode <- tolower(ms_single_line(ctx$imbalanceSampling, default = "none", max_chars = 32L))
    if (!(imb_mode %in% c("none", "down", "up", "smote"))) imb_mode <- "none"
    split_val <- suppressWarnings(as.numeric(ctx$partitionSplit %||% 0.75)[1])
    if (is.na(split_val) || split_val <= 0 || split_val >= 1) split_val <- if (!is.na(split_val) && split_val > 1 && split_val < 100) split_val / 100 else 0.75

    lines <- c(
        sprintf("# Reproducible PANDORA Analysis Script -- %s", q_title_line),
        sprintf("# Outcome Mode: %s | Generated: %s", mode_chr, format(Sys.time(), "%Y-%m-%dT%H:%M:%SZ", tz = "UTC")),
        "",
        "library(caret)",
        "library(pROC)",
        "library(PRROC)",
        if (identical(mode_chr, "survival") || any(grepl("glmnet|cox", pkg_ids))) "library(glmnet)" else NULL,
        if (identical(mode_chr, "survival")) "library(survival)" else NULL,
        "",
        "set.seed(1337)",
        "input_csv <- \"dataset.csv\"  # Replace with your exported dataset CSV path",
        "df <- read.csv(input_csv, stringsAsFactors = FALSE, check.names = FALSE)",
        "",
        sprintf("outcome_mode <- %s", q_lit(mode_chr)),
        sprintf("outcome_col <- %s", q_lit(out_col)),
        sprintf("survival_time_col <- %s", q_lit(surv_col)),
        sprintf("group_col <- %s", q_lit(grp_col)),
        sprintf("feature_cols <- %s", q_vec(feat_vec)),
        sprintf("preprocess_methods <- %s", q_vec(pp_vec)),
        sprintf("imbalance_sampling <- %s", q_lit(imb_mode)),
        sprintf("split_ratio <- %.4f", split_val),
        sprintf("selected_models <- %s", q_vec(pkg_ids)),
        "",
        "# Leak-free assay transform helpers (fitted strictly on training data)",
        "fit_assay_transforms <- function(tr_df, methods, cols) {",
        "  fit <- list(methods = methods, cols = cols, lod = list(), clr_eps = 1e-6, p_mean = list(), p_scale = list())",
        "  cur <- tr_df[, cols, drop = FALSE]",
        "  for (m in intersect(methods, c(\"asinh5\", \"asinh150\", \"log2_lod\", \"clr\"))) {",
        "    if (m == \"asinh5\") cur[] <- lapply(cur, function(v) asinh(as.numeric(v) / 5))",
        "    if (m == \"asinh150\") cur[] <- lapply(cur, function(v) asinh(as.numeric(v) / 150))",
        "    if (m == \"log2_lod\") {",
        "      for (cn in cols) {",
        "        v <- as.numeric(cur[[cn]]); pos <- v[is.finite(v) & v > 0]",
        "        lod_j <- if (length(pos) > 0L) min(pos) else 1.0",
        "        fit$lod[[cn]] <- lod_j",
        "        cur[[cn]] <- log2(pmax(v, lod_j / 2))",
        "      }",
        "    }",
        "    if (m == \"clr\") {",
        "      mat <- as.matrix(cur); pos <- mat[is.finite(mat) & mat > 0]",
        "      fit$clr_eps <- if (length(pos) > 0L) max(min(pos) / 2, 1e-12) else 1e-6",
        "      L <- log(pmax(mat, fit$clr_eps))",
        "      L <- sweep(L, 1L, rowMeans(L, na.rm = TRUE), \"-\")",
        "      cur <- as.data.frame(L, check.names = FALSE)",
        "    }",
        "  }",
        "  if (\"pareto\" %in% methods) {",
        "    for (cn in cols) {",
        "      v <- as.numeric(cur[[cn]])",
        "      fit$p_mean[[cn]] <- mean(v[is.finite(v)])",
        "      sd_j <- stats::sd(v[is.finite(v)])",
        "      fit$p_scale[[cn]] <- if (is.finite(sd_j) && sd_j > 0) sqrt(sd_j) else 1.0",
        "    }",
        "  }",
        "  fit",
        "}",
        "",
        "apply_assay_transforms <- function(new_df, fit) {",
        "  cur <- new_df",
        "  for (m in fit$methods) {",
        "    if (m == \"asinh5\") for (cn in fit$cols) cur[[cn]] <- asinh(as.numeric(cur[[cn]]) / 5)",
        "    if (m == \"asinh150\") for (cn in fit$cols) cur[[cn]] <- asinh(as.numeric(cur[[cn]]) / 150)",
        "    if (m == \"log2_lod\") for (cn in fit$cols) cur[[cn]] <- log2(pmax(as.numeric(cur[[cn]]), fit$lod[[cn]] / 2))",
        "    if (m == \"clr\") {",
        "      L <- log(pmax(as.matrix(cur[, fit$cols, drop = FALSE]), fit$clr_eps))",
        "      L <- sweep(L, 1L, rowMeans(L, na.rm = TRUE), \"-\")",
        "      for (j in seq_along(fit$cols)) cur[[fit$cols[j]]] <- L[, j]",
        "    }",
        "    if (m == \"pareto\") for (cn in fit$cols) cur[[cn]] <- (as.numeric(cur[[cn]]) - fit$p_mean[[cn]]) / fit$p_scale[[cn]]",
        "  }",
        "  cur",
        "}",
        "",
        "if (length(feature_cols) == 0L) {",
        "  feature_cols <- setdiff(names(df), c(outcome_col, survival_time_col, group_col))",
        "}",
        "if (nzchar(group_col) && (group_col %in% names(df))) {",
        "  u_grp <- unique(as.character(df[[group_col]]))",
        "  tr_grp <- sample(u_grp, size = max(1L, floor(split_ratio * length(u_grp))))",
        "  in_train <- which(as.character(df[[group_col]]) %in% tr_grp)",
        "} else {",
        "  in_train <- as.integer(caret::createDataPartition(df[[outcome_col]], p = split_ratio, list = FALSE))",
        "}",
        "train_df <- df[in_train, , drop = FALSE]",
        "test_df  <- df[-in_train, , drop = FALSE]",
        "",
        "assay_fit <- fit_assay_transforms(train_df, intersect(preprocess_methods, c(\"asinh5\", \"asinh150\", \"log2_lod\", \"clr\", \"pareto\")), feature_cols)",
        "train_proc <- apply_assay_transforms(train_df, assay_fit)",
        "test_proc  <- apply_assay_transforms(test_df, assay_fit)",
        ""
    )

    if (identical(mode_chr, "survival")) {
        lines <- c(
            lines,
            "x_tr <- as.matrix(train_proc[, feature_cols, drop = FALSE])",
            "x_te <- as.matrix(test_proc[, feature_cols, drop = FALSE])",
            "y_tr <- survival::Surv(as.numeric(train_proc[[survival_time_col]]), as.integer(train_proc[[outcome_col]]))",
            "y_te <- survival::Surv(as.numeric(test_proc[[survival_time_col]]), as.integer(test_proc[[outcome_col]]))",
            "cv_cox <- glmnet::cv.glmnet(x_tr, y_tr, family = \"cox\", alpha = 1)",
            "lp_tr <- as.numeric(predict(cv_cox, newx = x_tr, s = \"lambda.min\", type = \"link\"))",
            "lp_te <- as.numeric(predict(cv_cox, newx = x_te, s = \"lambda.min\", type = \"link\"))",
            "risk_cutoff <- stats::median(lp_tr, na.rm = TRUE)",
            "risk_group <- factor(ifelse(lp_te >= risk_cutoff, \"High\", \"Low\"), levels = c(\"Low\", \"High\"))",
            "print(survival::concordance(y_te ~ lp_te, reverse = TRUE))",
            "print(survival::survdiff(y_te ~ risk_group))"
        )
    } else if (identical(mode_chr, "regression")) {
        lines <- c(
            lines,
            "ctrl <- caret::trainControl(method = \"repeatedcv\", number = 10, repeats = 2)",
            "if (nzchar(group_col) && (group_col %in% names(train_df))) ctrl$index <- caret::groupKFold(train_df[[group_col]], k = max(2L, min(10L, length(unique(train_df[[group_col]])))))",
            "caret_pp <- intersect(preprocess_methods, c(\"zv\", \"nzv\", \"medianImpute\", \"YeoJohnson\", \"BoxCox\", \"center\", \"scale\", \"range\", \"pca\"))",
            "for (m_id in selected_models) {",
            "  fit <- caret::train(x = train_proc[, feature_cols, drop = FALSE], y = as.numeric(train_proc[[outcome_col]]), method = m_id, trControl = ctrl, preProcess = if (length(caret_pp) > 0L) caret_pp else NULL, metric = \"RMSE\")",
            "  preds <- as.numeric(predict(fit, newdata = test_proc[, feature_cols, drop = FALSE]))",
            "  obs <- as.numeric(test_proc[[outcome_col]])",
            "  cat(m_id, \"RMSE:\", sqrt(mean((obs - preds)^2)), \"Pearson r:\", cor(obs, preds), \"\\n\")",
            "}"
        )
    } else {
        lines <- c(
            lines,
            "y_tr_fac <- factor(make.names(as.character(train_proc[[outcome_col]])))",
            "y_te_fac <- factor(make.names(as.character(test_proc[[outcome_col]])), levels = levels(y_tr_fac))",
            "samp_arg <- if (imbalance_sampling %in% c(\"down\", \"up\")) imbalance_sampling else NULL",
            "ctrl <- caret::trainControl(method = \"repeatedcv\", number = 10, repeats = 2, classProbs = TRUE, sampling = samp_arg)",
            "if (nzchar(group_col) && (group_col %in% names(train_df))) ctrl$index <- caret::groupKFold(train_df[[group_col]], k = max(2L, min(10L, length(unique(train_df[[group_col]])))))",
            "caret_pp <- intersect(preprocess_methods, c(\"zv\", \"nzv\", \"medianImpute\", \"YeoJohnson\", \"BoxCox\", \"center\", \"scale\", \"range\", \"pca\"))",
            "for (m_id in selected_models) {",
            "  fit <- caret::train(x = train_proc[, feature_cols, drop = FALSE], y = y_tr_fac, method = m_id, trControl = ctrl, preProcess = if (length(caret_pp) > 0L) caret_pp else NULL, metric = \"Accuracy\")",
            "  pred_cls <- predict(fit, newdata = test_proc[, feature_cols, drop = FALSE])",
            "  cm <- caret::confusionMatrix(pred_cls, y_te_fac)",
            "  print(cm)",
            "  acc <- as.numeric(cm$overall[\"Accuracy\"])",
            "  print(stats::binom.test(round(acc * length(y_te_fac)), length(y_te_fac), p = 1 / nlevels(y_te_fac), alternative = \"greater\"))",
            "}"
        )
    }

    lines <- c(lines, "", "sessionInfo()")
    paste(lines, collapse = "\n")
}

#' @title Build Markdown report and self-contained offline HTML report (strictly non-executing Pandoc conversion)
build_markdown_and_html_report <- function(ctx, star_methods, tripod_res, bibtex_str, repro_r) {
    mode_chr <- tolower(ms_single_line(ctx$outcomeMode, default = "classification", max_chars = 32L))
    if (!(mode_chr %in% c("classification", "regression", "survival"))) mode_chr <- "classification"
    q_name_plain <- ms_single_line(ctx$queueName, default = paste0("Queue #", as.integer(ctx$queueID %||% 0L)), max_chars = 256L)
    q_name_md <- ms_escape_md(q_name_plain, default = paste0("Queue #", as.integer(ctx$queueID %||% 0L)))
    out_col_md <- ms_escape_md(ctx$outcomeOrig %||% ctx$outcomeCol, default = "Outcome", inline_code = TRUE)
    pp_items <- vapply(as.character(unlist(ctx$preProcess %||% "none")), function(v) ms_escape_md(v, default = "none", max_chars = 64L), character(1))

    md_parts <- c(
        sprintf("# PANDORA Reproducible Analysis & TRIPOD+AI Report: %s", q_name_md),
        "",
        sprintf("- **Outcome Mode:** `%s`", mode_chr),
        sprintf("- **Outcome Column:** `%s`", out_col_md),
        sprintf("- **Sample Counts:** Total = %d | Train = %d | Test = %d", as.integer(ctx$nTotal %||% 0L), as.integer(ctx$nTrain %||% 0L), as.integer(ctx$nTest %||% 0L)),
        sprintf("- **Predictors:** %d features", as.integer(ctx$nFeatures %||% 0L)),
        sprintf("- **Preprocessing:** %s", paste(pp_items, collapse = ", ")),
        sprintf("- **Generated (UTC):** %s", format(Sys.time(), "%Y-%m-%d %H:%M:%S UTC", tz = "UTC")),
        "",
        "## 1. STAR Methods",
        "",
        star_methods,
        ""
    )

    if (is.data.frame(ctx$modelsTable) && nrow(ctx$modelsTable) > 0L) {
        md_parts <- c(md_parts, "## 2. Model Performance Summary", "")
        mt <- ctx$modelsTable
        safe_cols <- vapply(colnames(mt), function(cn) ms_escape_md(cn, default = "col"), character(1))
        hdr <- paste0("| ", paste(safe_cols, collapse = " | "), " |")
        sep <- paste0("| ", paste(rep("---", ncol(mt)), collapse = " | "), " |")
        rows_md <- vapply(seq_len(nrow(mt)), function(r) {
            vals <- vapply(mt[r, , drop = FALSE], function(v) {
                if (is.numeric(v)) ms_fmt_num(v, 4L) else ms_escape_md(v, default = "NA")
            }, character(1))
            paste0("| ", paste(vals, collapse = " | "), " |")
        }, character(1))
        md_parts <- c(md_parts, hdr, sep, rows_md, "")
    }

    if (is.data.frame(ctx$topFeatures) && nrow(ctx$topFeatures) > 0L) {
        md_parts <- c(md_parts, "## 3. Top Consensus Biomarkers", "", "| Feature | Mean Importance | Median Rank | Models |", "| --- | --- | --- | --- |")
        tf <- utils::head(ctx$topFeatures, 20L)
        f_rows <- vapply(seq_len(nrow(tf)), function(r) {
            sprintf("| %s | %.2f | %.1f | %d |", ms_escape_md(tf$original[r], default = "feature"), suppressWarnings(as.numeric(tf$meanImportance[r])), suppressWarnings(as.numeric(tf$meanRank[r])), suppressWarnings(as.integer(tf$nModels[r])))
        }, character(1))
        md_parts <- c(md_parts, f_rows, "")
    }

    md_parts <- c(
        md_parts,
        sprintf("## 4. TRIPOD+AI Checklist (%d/%d Reported, %d Partial, %d Missing)",
                as.integer(tripod_res$summary$reported), as.integer(tripod_res$summary$total), as.integer(tripod_res$summary$partial), as.integer(tripod_res$summary$missing)),
        "",
        "| # | Domain | Requirement | Status | Evidence |",
        "| --- | --- | --- | --- | --- |"
    )
    t_rows <- vapply(tripod_res$items, function(it) {
        sprintf("| %d | %s | %s | **%s** | %s |",
                as.integer(it$id),
                ms_escape_md(it$domain),
                ms_escape_md(it$item),
                ms_escape_md(it$status),
                gsub("\\|", "/", ms_single_line(it$evidence, default = "", max_chars = 1024L)))
    }, character(1))
    md_parts <- c(md_parts, t_rows, "")

    if (!is.null(ctx$externalCohortResult) && is.list(ctx$externalCohortResult)) {
        cohort_lbl <- ms_escape_md(ctx$externalCohortResult$summary$cohortName %||% ctx$externalCohortResult$cohortName, default = "Independent Cohort", inline_code = TRUE)
        md_parts <- c(
            md_parts,
            "## 5. External Cohort Validation",
            "",
            sprintf("External validation payload recorded (`%s`).", cohort_lbl),
            ""
        )
    }

    md_parts <- c(
        md_parts,
        "## 6. BibTeX Citations",
        "",
        ms_safe_fence(bibtex_str, "bibtex"),
        "",
        "## 7. Reproducible R Script",
        "",
        ms_safe_fence(repro_r, "r")
    )
    markdown_str <- paste(md_parts, collapse = "\n")

    # Convert pure Markdown directly via Pandoc in --sandbox mode (NEVER knitr / rmarkdown::render).
    # Note: Pandoc 2.17 ignores -raw_html under gfm, whereas markdown-raw_html-raw_attribute-... escapes all raw HTML while keeping tables & fenced code.
    uid_tag <- paste0(Sys.getpid(), "_", sample.int(1e6, 1L))
    base_tmp <- if (exists("TEMP_DIR", inherits = TRUE) && dir.exists(file.path(base::get("TEMP_DIR", inherits = TRUE), "extract"))) {
        file.path(base::get("TEMP_DIR", inherits = TRUE), "extract")
    } else {
        tempdir(check = TRUE)
    }
    tmp_dir <- file.path(base_tmp, paste0("ms_md_", uid_tag))
    dir.create(tmp_dir, recursive = TRUE, showWarnings = FALSE, mode = "0700")
    md_path <- file.path(tmp_dir, "report.md")
    css_path <- file.path(tmp_dir, "report.css")
    html_path <- file.path(tmp_dir, "report.html")
    on.exit(if (dir.exists(tmp_dir)) unlink(tmp_dir, recursive = TRUE), add = TRUE)

    css_rules <- paste(
        "body { font-family: -apple-system, BlinkMacSystemFont, 'Segoe UI', Roboto, Arial, sans-serif; line-height: 1.6; max-width: 1020px; margin: 2rem auto; padding: 0 1.25rem; color: #0f172a; background: #ffffff; }",
        "h1, h2, h3, h4 { color: #1e293b; border-bottom: 1px solid #e2e8f0; padding-bottom: 0.25rem; }",
        "table { border-collapse: collapse; width: 100%; margin: 1rem 0; font-size: 0.92rem; }",
        "th, td { border: 1px solid #cbd5e1; padding: 0.45rem 0.65rem; text-align: left; }",
        "th { background: #f1f5f9; font-weight: 600; }",
        "pre, code { background: #f8fafc; border: 1px solid #e2e8f0; border-radius: 4px; font-family: ui-monospace, SFMono-Regular, Menlo, monospace; font-size: 0.85rem; }",
        "pre { padding: 0.85rem; overflow-x: auto; }",
        sep = "\n"
    )
    safe_title <- gsub("[<>\"'`]", "", paste("PANDORA Manuscript Report -", q_name_plain))
    writeLines(css_rules, con = css_path, useBytes = TRUE)
    writeLines(markdown_str, con = md_path, useBytes = TRUE)

    html_str <- tryCatch({
        if (!requireNamespace("rmarkdown", quietly = TRUE)) {
            stop("Package 'rmarkdown' is required for Pandoc HTML conversion.")
        }
        rmarkdown::pandoc_convert(
            input = md_path,
            from = "markdown-raw_html-raw_attribute-raw_tex-native_divs-native_spans-yaml_metadata_block-tex_math_dollars",
            to = "html5",
            output = html_path,
            options = c(
                "--standalone",
                "--self-contained",
                "--sandbox",
                "--no-highlight",
                "--css", css_path,
                "--metadata", paste0("title=", safe_title)
            ),
            verbose = FALSE
        )
        if (!file.exists(html_path)) stop("Rendered HTML file missing.")
        paste(readLines(html_path, warn = FALSE, encoding = "UTF-8"), collapse = "\n")
    }, error = function(e) {
        esc <- function(s) {
            s <- gsub("&", "&amp;", s, fixed = TRUE)
            s <- gsub("<", "&lt;", s, fixed = TRUE)
            gsub(">", "&gt;", s, fixed = TRUE)
        }
        paste0(
            "<!DOCTYPE html><html><head><meta charset=\"utf-8\"><title>", esc(safe_title), "</title><style>",
            css_rules,
            "</style></head><body><pre>", esc(markdown_str), "</pre></body></html>"
        )
    })

    list(markdownReport = markdown_str, htmlReport = html_str)
}
