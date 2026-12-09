# fcab084 Parallel Permuted-Label & Combrisson-Jerbi (2015) Small-Sample Chance Engine

`%||%` <- function(a, b) if (is.null(a)) b else a

perm_resolve_cache_dir <- function() {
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

perm_atomic_write_csv <- function(df, path) {
    if (exists("atomicWriteCSV", mode = "function")) {
        return(atomicWriteCSV(df, path, row.names = FALSE))
    }
    dir.create(dirname(path), recursive = TRUE, showWarnings = FALSE)
    tmp <- paste0(path, ".tmp.", Sys.getpid(), ".", sample.int(1e6, 1L))
    on.exit(if (file.exists(tmp)) unlink(tmp), add = TRUE)
    data.table::fwrite(df, file = tmp, row.names = FALSE)
    file.rename(tmp, path)
}

perm_atomic_save_rds <- function(obj, path) {
    if (exists("atomicSaveRDS", mode = "function")) {
        return(atomicSaveRDS(obj, path))
    }
    dir.create(dirname(path), recursive = TRUE, showWarnings = FALSE)
    tmp <- paste0(path, ".tmp.", Sys.getpid(), ".", sample.int(1e6, 1L))
    on.exit(if (file.exists(tmp)) unlink(tmp), add = TRUE)
    saveRDS(obj, file = tmp)
    file.rename(tmp, path)
}

#' @title Combrisson & Jerbi (2015) inverse-binomial statistical chance thresholds
compute_cj_thresholds <- function(N, C, nir = NULL, observed_acc = NA_real_) {
    N_int <- suppressWarnings(as.integer(N)[1])
    C_int <- suppressWarnings(as.integer(C)[1])
    if (is.na(N_int) || N_int < 1L || is.na(C_int) || C_int < 2L) {
        return(NULL)
    }
    p_theo <- 1.0 / C_int
    p_nir <- suppressWarnings(as.numeric(nir)[1])
    if (is.na(p_nir) || !is.finite(p_nir) || p_nir <= 0 || p_nir > 1) {
        p_nir <- p_theo
    }

    thr_for_p <- function(p0) {
        list(
            alpha05 = round(stats::qbinom(0.95, size = N_int, prob = p0) / N_int, 6),
            alpha01 = round(stats::qbinom(0.99, size = N_int, prob = p0) / N_int, 6),
            alpha001 = round(stats::qbinom(0.999, size = N_int, prob = p0) / N_int, 6)
        )
    }

    binom_p <- function(acc, p0) {
        if (!is.finite(acc) || acc < 0 || acc > 1) return(NA_real_)
        k_ok <- max(0L, min(N_int, as.integer(round(acc * N_int))))
        tryCatch(
            as.numeric(stats::binom.test(k_ok, N_int, p = p0, alternative = "greater")$p.value),
            error = function(e) NA_real_
        )
    }

    theo_thr <- thr_for_p(p_theo)
    nir_thr <- thr_for_p(p_nir)
    obs_acc <- suppressWarnings(as.numeric(observed_acc)[1])

    list(
        n = N_int,
        numClasses = C_int,
        theoreticalChance = round(p_theo, 6),
        majorityClassNIR = round(p_nir, 6),
        thresholds = list(
            theoretical = theo_thr,
            nir = nir_thr
        ),
        observedAccuracy = if (is.finite(obs_acc)) round(obs_acc, 6) else NULL,
        binomPValueTheoretical = binom_p(obs_acc, p_theo),
        binomPValueNIR = binom_p(obs_acc, p_nir),
        exceedsTheoreticalChance = if (is.finite(obs_acc)) (obs_acc > p_theo) else NULL,
        passesAlpha05Theoretical = if (is.finite(obs_acc)) (obs_acc >= theo_thr$alpha05) else NULL,
        passesAlpha05NIR = if (is.finite(obs_acc)) (obs_acc >= nir_thr$alpha05) else NULL
    )
}

build_cj_curve <- function(N_max, C, nir = NULL) {
    C_int <- max(2L, as.integer(C))
    p_theo <- 1.0 / C_int
    p_nir <- suppressWarnings(as.numeric(nir)[1])
    if (is.na(p_nir) || !is.finite(p_nir) || p_nir <= 0 || p_nir > 1) {
        p_nir <- p_theo
    }
    upper_n <- max(100L, as.integer(round(1.25 * max(10L, as.integer(N_max)))))
    n_grid <- sort(unique(as.integer(round(seq(5, upper_n, length.out = 60L)))))
    data.frame(
        n = n_grid,
        theoreticalChance = round(rep(p_theo, length(n_grid)), 6),
        majorityClassNIR = round(rep(p_nir, length(n_grid)), 6),
        theoAlpha05 = round(stats::qbinom(0.95, size = n_grid, prob = p_theo) / n_grid, 6),
        theoAlpha01 = round(stats::qbinom(0.99, size = n_grid, prob = p_theo) / n_grid, 6),
        theoAlpha001 = round(stats::qbinom(0.999, size = n_grid, prob = p_theo) / n_grid, 6),
        nirAlpha05 = round(stats::qbinom(0.95, size = n_grid, prob = p_nir) / n_grid, 6),
        nirAlpha01 = round(stats::qbinom(0.99, size = n_grid, prob = p_nir) / n_grid, 6),
        nirAlpha001 = round(stats::qbinom(0.999, size = n_grid, prob = p_nir) / n_grid, 6),
        stringsAsFactors = FALSE
    )
}

#' @title Compute classification metrics for a single CV fold
compute_fold_class_metrics <- function(y_true_chr, y_pred_chr, prob_mat, levels_y) {
    n <- length(y_true_chr)
    if (n == 0L || length(y_pred_chr) != n) {
        return(list(Acc = NA_real_, Sens = NA_real_, Spec = NA_real_, AUROC = NA_real_))
    }
    acc <- mean(as.character(y_true_chr) == as.character(y_pred_chr))
    k <- length(levels_y)

    if (k == 2L) {
        neg_cls <- levels_y[1L]
        pos_cls <- levels_y[2L]
        tp <- sum(y_true_chr == pos_cls & y_pred_chr == pos_cls)
        fn <- sum(y_true_chr == pos_cls & y_pred_chr != pos_cls)
        tn <- sum(y_true_chr == neg_cls & y_pred_chr == neg_cls)
        fp <- sum(y_true_chr == neg_cls & y_pred_chr != neg_cls)
        sens <- if ((tp + fn) > 0L) tp / (tp + fn) else NA_real_
        spec <- if ((tn + fp) > 0L) tn / (tn + fp) else NA_real_

        auroc <- NA_real_
        if (!is.null(prob_mat) && (pos_cls %in% colnames(prob_mat)) &&
            sum(y_true_chr == pos_cls) >= 1L && sum(y_true_chr == neg_cls) >= 1L) {
            y_bin <- ifelse(y_true_chr == pos_cls, 1L, 0L)
            p_pos <- suppressWarnings(as.numeric(prob_mat[, pos_cls]))
            if (all(is.finite(p_pos))) {
                auroc <- tryCatch(
                    as.numeric(pROC::auc(pROC::roc(response = y_bin, predictor = p_pos, levels = c(0L, 1L), direction = "<", quiet = TRUE))),
                    error = function(e) NA_real_
                )
            }
        }
        return(list(Acc = acc, Sens = sens, Spec = spec, AUROC = auroc))
    }

    sens_vec <- vapply(levels_y, function(cl) {
        pos_n <- sum(y_true_chr == cl)
        if (pos_n == 0L) return(NA_real_)
        sum(y_true_chr == cl & y_pred_chr == cl) / pos_n
    }, numeric(1))
    spec_vec <- vapply(levels_y, function(cl) {
        neg_n <- sum(y_true_chr != cl)
        if (neg_n == 0L) return(NA_real_)
        sum(y_true_chr != cl & y_pred_chr != cl) / neg_n
    }, numeric(1))
    sens <- if (any(is.finite(sens_vec))) mean(sens_vec, na.rm = TRUE) else NA_real_
    spec <- if (any(is.finite(spec_vec))) mean(spec_vec, na.rm = TRUE) else NA_real_

    auroc <- NA_real_
    present_lvls <- levels_y[levels_y %in% unique(y_true_chr)]
    if (!is.null(prob_mat) && length(present_lvls) >= 2L && all(present_lvls %in% colnames(prob_mat))) {
        p_sub <- as.data.frame(prob_mat[, present_lvls, drop = FALSE], check.names = FALSE)
        if (all(vapply(p_sub, function(v) all(is.finite(v)), logical(1)))) {
            auroc <- tryCatch(
                as.numeric(pROC::multiclass.roc(factor(y_true_chr, levels = present_lvls), p_sub, quiet = TRUE)$auc),
                error = function(e) NA_real_
            )
        }
    }
    list(Acc = acc, Sens = sens, Spec = spec, AUROC = auroc)
}

#' @title Leak-free per-fold imputation, zero-variance pruning, and UV/Pareto scaling
prepare_fold_matrices <- function(X_tr, X_te, scale_mode = "standard") {
    X_tr_m <- as.matrix(X_tr)
    X_te_m <- as.matrix(X_te)
    storage.mode(X_tr_m) <- "double"
    storage.mode(X_te_m) <- "double"
    feat_names <- colnames(X_tr_m)
    if (is.null(feat_names)) {
        feat_names <- paste0("V", seq_len(ncol(X_tr_m)))
        colnames(X_tr_m) <- feat_names
        colnames(X_te_m) <- feat_names
    }

    # Impute strictly from X_tr medians
    for (j in seq_len(ncol(X_tr_m))) {
        tr_col <- X_tr_m[, j]
        fin_tr <- is.finite(tr_col)
        med_j <- if (any(fin_tr)) stats::median(tr_col[fin_tr]) else 0.0
        if (!is.finite(med_j)) med_j <- 0.0
        if (!all(fin_tr)) X_tr_m[!fin_tr, j] <- med_j
        te_col <- X_te_m[, j]
        fin_te <- is.finite(te_col)
        if (!all(fin_te)) X_te_m[!fin_te, j] <- med_j
    }

    sds <- vapply(seq_len(ncol(X_tr_m)), function(j) stats::sd(X_tr_m[, j]), numeric(1))
    keep_idx <- which(is.finite(sds) & sds > 1e-12)
    if (length(keep_idx) == 0L) {
        return(list(ok = FALSE, feat_names = feat_names, keep_idx = integer(0)))
    }

    X_tr_k <- X_tr_m[, keep_idx, drop = FALSE]
    X_te_k <- X_te_m[, keep_idx, drop = FALSE]
    mu <- colMeans(X_tr_k)
    sds_k <- sds[keep_idx]
    sc <- if (identical(scale_mode, "pareto")) sqrt(sds_k) else sds_k
    sc[!is.finite(sc) | sc <= 1e-12] <- 1.0

    X_tr_s <- sweep(sweep(X_tr_k, 2L, mu, "-"), 2L, sc, "/")
    X_te_s <- sweep(sweep(X_te_k, 2L, mu, "-"), 2L, sc, "/")

    list(
        ok = TRUE,
        feat_names = feat_names,
        keep_idx = keep_idx,
        X_tr_s = X_tr_s,
        X_te_s = X_te_s
    )
}

#' @title Evaluate a single PLS-DA CV fold via pls::plsr (no library(pls) attachment)
run_plsda_fold <- function(X_tr, y_tr_chr, X_te, y_te_chr, levels_y, ncomp = 3L, scale_mode = "standard") {
    p_total <- ncol(X_tr)
    feat_names <- colnames(X_tr) %||% paste0("V", seq_len(p_total))
    na_vip <- stats::setNames(rep(NA_real_, p_total), feat_names)
    na_res <- list(
        Acc = NA_real_, Sens = NA_real_, Spec = NA_real_, AUROC = NA_real_,
        R2X = NA_real_, R2Y = NA_real_, Q2 = NA_real_, vip = na_vip
    )

    y_tr_chr <- as.character(y_tr_chr)
    y_te_chr <- as.character(y_te_chr)
    active_lvls <- levels_y[levels_y %in% unique(y_tr_chr)]
    if (length(active_lvls) < 2L || nrow(X_tr) < 3L || nrow(X_te) < 1L) {
        return(na_res)
    }

    prep <- prepare_fold_matrices(X_tr, X_te, scale_mode = scale_mode)
    if (!isTRUE(prep$ok)) {
        return(na_res)
    }

    X_tr_s <- prep$X_tr_s
    X_te_s <- prep$X_te_s
    p_kept <- ncol(X_tr_s)

    # One-hot Y for active training classes
    Y_tr <- matrix(0.0, nrow = nrow(X_tr_s), ncol = length(active_lvls))
    colnames(Y_tr) <- active_lvls
    for (j in seq_along(active_lvls)) {
        Y_tr[y_tr_chr == active_lvls[j], j] <- 1.0
    }
    Y_te <- matrix(0.0, nrow = nrow(X_te_s), ncol = length(active_lvls))
    colnames(Y_te) <- active_lvls
    for (j in seq_along(active_lvls)) {
        Y_te[y_te_chr == active_lvls[j], j] <- 1.0
    }

    max_comp <- max(1L, min(as.integer(ncomp), p_kept, nrow(X_tr_s) - 2L))
    fit <- NULL
    ncomp_eff <- max_comp
    for (nc in seq(from = max_comp, to = 1L, by = -1L)) {
        attempt <- tryCatch(
            suppressWarnings(pls::plsr(
                Y ~ X,
                data = list(Y = Y_tr, X = X_tr_s),
                ncomp = nc,
                scale = FALSE,
                center = TRUE,
                method = "oscorespls"
            )),
            error = function(e) NULL
        )
        if (!is.null(attempt) && !is.null(attempt$scores) && !is.null(attempt$Yloadings) && !is.null(attempt$loading.weights)) {
            fit <- attempt
            ncomp_eff <- min(nc, ncol(unclass(attempt$scores)))
            break
        }
    }
    if (is.null(fit) || ncomp_eff < 1L) {
        return(na_res)
    }

    T_mat <- unclass(fit$scores)[, seq_len(ncomp_eff), drop = FALSE]
    Q_mat <- unclass(fit$Yloadings)[, seq_len(ncomp_eff), drop = FALSE]
    W_mat <- unclass(fit$loading.weights)[, seq_len(ncomp_eff), drop = FALSE]

    r2x <- if (!is.null(fit$Xtotvar) && is.finite(fit$Xtotvar) && fit$Xtotvar > 0 && length(fit$Xvar) >= ncomp_eff) {
        sum(fit$Xvar[seq_len(ncomp_eff)]) / fit$Xtotvar
    } else {
        NA_real_
    }

    ssy_a <- vapply(seq_len(ncomp_eff), function(a) {
        sum(tcrossprod(T_mat[, a, drop = FALSE], Q_mat[, a, drop = FALSE])^2)
    }, numeric(1))
    tss_tr <- sum(sweep(Y_tr, 2L, colMeans(Y_tr), "-")^2)
    r2y <- if (is.finite(tss_tr) && tss_tr > 0) sum(ssy_a) / tss_tr else NA_real_

    pred_arr <- tryCatch(
        stats::predict(fit, newdata = list(X = X_te_s), ncomp = ncomp_eff),
        error = function(e) NULL
    )
    if (is.null(pred_arr)) {
        return(na_res)
    }
    pred_mat <- matrix(pred_arr[, , 1L, drop = FALSE], nrow = nrow(X_te_s), ncol = length(active_lvls), dimnames = list(NULL, active_lvls))

    tss_te <- sum(sweep(Y_te, 2L, colMeans(Y_tr), "-")^2)
    q2 <- if (is.finite(tss_te) && tss_te > 0) 1.0 - sum((Y_te - pred_mat)^2) / tss_te else NA_real_

    y_pred_chr <- active_lvls[max.col(pred_mat, ties.method = "first")]
    row_max <- apply(pred_mat, 1L, max)
    exp_p <- exp(sweep(pred_mat, 1L, row_max, "-"))
    prob_active <- sweep(exp_p, 1L, rowSums(exp_p), "/")
    prob_full <- matrix(0.0, nrow = nrow(X_te_s), ncol = length(levels_y), dimnames = list(NULL, levels_y))
    prob_full[, active_lvls] <- prob_active

    cls_m <- compute_fold_class_metrics(y_te_chr, y_pred_chr, prob_full, levels_y)

    vip_all <- na_vip
    ssy_sum <- sum(ssy_a)
    if (is.finite(ssy_sum) && ssy_sum > 0 && nrow(W_mat) == p_kept) {
        W_norm2 <- matrix(0.0, nrow = p_kept, ncol = ncomp_eff)
        for (a in seq_len(ncomp_eff)) {
            w <- W_mat[, a]
            s <- sum(w^2)
            if (is.finite(s) && s > 0) {
                W_norm2[, a] <- (w^2) / s
            }
        }
        vip_kept <- sqrt(p_kept * as.numeric(W_norm2 %*% ssy_a) / ssy_sum)
        vip_all[prep$keep_idx] <- vip_kept
    }

    list(
        Acc = cls_m$Acc,
        Sens = cls_m$Sens,
        Spec = cls_m$Spec,
        AUROC = cls_m$AUROC,
        R2X = r2x,
        R2Y = r2y,
        Q2 = q2,
        vip = vip_all
    )
}

#' @title Evaluate a single selected caret model fold with fixed bestTune (no inner CV)
run_caret_fold <- function(X_tr, y_tr_chr, X_te, y_te_chr, levels_y, model_spec, scale_mode = "standard") {
    na_res <- list(Acc = NA_real_, Sens = NA_real_, Spec = NA_real_, AUROC = NA_real_)
    y_tr_chr <- as.character(y_tr_chr)
    y_te_chr <- as.character(y_te_chr)
    active_lvls <- levels_y[levels_y %in% unique(y_tr_chr)]
    if (length(active_lvls) < 2L || nrow(X_tr) < 3L || nrow(X_te) < 1L) {
        return(na_res)
    }

    prep <- prepare_fold_matrices(X_tr, X_te, scale_mode = scale_mode)
    if (!isTRUE(prep$ok)) {
        return(na_res)
    }

    mn_map <- stats::setNames(active_lvls, base::make.names(active_lvls))
    y_tr_mn <- base::make.names(y_tr_chr)
    y_tr_fac <- factor(y_tr_mn, levels = base::make.names(active_lvls))

    X_tr_df <- as.data.frame(prep$X_tr_s, check.names = FALSE)
    X_te_df <- as.data.frame(prep$X_te_s, check.names = FALSE)

    tc <- caret::trainControl(
        method = "none",
        classProbs = isTRUE(model_spec$hasProb),
        allowParallel = FALSE
    )

    train_args <- list(
        x = X_tr_df,
        y = y_tr_fac,
        method = model_spec$method,
        trControl = tc
    )
    if (!is.null(model_spec$bestTune) && is.data.frame(model_spec$bestTune) && nrow(model_spec$bestTune) >= 1L) {
        train_args$tuneGrid <- model_spec$bestTune[1L, , drop = FALSE]
    }
    if (identical(model_spec$method, "ranger")) {
        train_args$importance <- "impurity"
        train_args$num.threads <- 1L
    } else if (model_spec$method %in% c("nnet", "multinom", "avNNet")) {
        train_args$trace <- FALSE
    }

    mod <- tryCatch(
        R.utils::withTimeout(
            {
                fit_res <- NULL
                utils::capture.output(fit_res <- suppressWarnings(do.call(caret::train, train_args)))
                fit_res
            },
            elapsed = 15,
            cpu = Inf,
            onTimeout = "error"
        ),
        error = function(e) NULL
    )
    if (is.null(mod)) {
        return(na_res)
    }

    raw_pred <- tryCatch(
        as.character(stats::predict(mod, newdata = X_te_df, type = "raw")),
        error = function(e) NULL
    )
    if (is.null(raw_pred) || length(raw_pred) != nrow(X_te_df)) {
        return(na_res)
    }
    y_pred_chr <- unname(mn_map[raw_pred])
    y_pred_chr[is.na(y_pred_chr)] <- raw_pred[is.na(y_pred_chr)]

    prob_full <- NULL
    if (isTRUE(model_spec$hasProb)) {
        prob_raw <- tryCatch(
            stats::predict(mod, newdata = X_te_df, type = "prob"),
            error = function(e) NULL
        )
        if (!is.null(prob_raw) && is.data.frame(prob_raw)) {
            prob_full <- matrix(0.0, nrow = nrow(X_te_df), ncol = length(levels_y), dimnames = list(NULL, levels_y))
            for (mn_col in colnames(prob_raw)) {
                orig_lvl <- if (mn_col %in% names(mn_map)) mn_map[[mn_col]] else mn_col
                if (orig_lvl %in% levels_y) {
                    prob_full[, orig_lvl] <- suppressWarnings(as.numeric(prob_raw[[mn_col]]))
                }
            }
        }
    }

    compute_fold_class_metrics(y_te_chr, y_pred_chr, prob_full, levels_y)
}

#' @title Generate 4 publication SVG + PNG plots for Permutation & Chance Validation
render_perm_chance_plots <- function(raw_folds_df, summary_df, vip_df, cj_curve_df, n_bal, n_test, levels_y, include_plsda, cache_key, cache_dir) {
    plots <- list(
        distributions = NULL, distributions_png = NULL,
        chanceCurve = NULL, chanceCurve_png = NULL,
        stabilityTrace = NULL, stabilityTrace_png = NULL,
        vipStability = NULL, vipStability_png = NULL
    )

    save_ggplot_pair <- function(p, prefix, w = 10, h = 6.5) {
        svg_path <- file.path(cache_dir, paste0(prefix, "_", cache_key, ".svg"))
        tmp_svg <- paste0(svg_path, ".tmp.", Sys.getpid(), ".", sample.int(1e6, 1L))
        grDevices::svg(tmp_svg, width = w, height = h, pointsize = 11, onefile = TRUE, family = "Arial", bg = "white")
        dev_open <- TRUE
        on.exit({
            if (dev_open && grDevices::dev.cur() > 1L) try(grDevices::dev.off(), silent = TRUE)
            if (file.exists(tmp_svg)) unlink(tmp_svg)
        }, add = TRUE)
        suppressWarnings(print(p))
        grDevices::dev.off()
        dev_open <- FALSE
        file.rename(tmp_svg, svg_path)
        svg_b64 <- if (exists("optimizeSVGFile", mode = "function")) optimizeSVGFile(svg_path) else RCurl::base64Encode(readBin(svg_path, "raw", n = file.info(svg_path)$size), "txt")
        png_b64 <- if (exists("convertSVGtoPNG", mode = "function")) convertSVGtoPNG(svg_path, dpi = 150) else NULL
        list(svg = as.character(svg_b64), png = if (!is.null(png_b64)) as.character(png_b64) else NULL)
    }

    theo_chance <- 1.0 / max(2L, length(levels_y))

    # 1. Real vs Permuted distributions (Accuracy, Sensitivity, Specificity, AUROC)
    iter_means <- raw_folds_df
    metric_cols <- c("Accuracy", "Sensitivity", "Specificity", "AUROC")
    long_list <- list()
    for (mc in metric_cols) {
        if (!(mc %in% names(iter_means))) next
        agg <- stats::aggregate(iter_means[[mc]], by = list(model = iter_means$model, iter = iter_means$iter, labelType = iter_means$labelType), FUN = function(z) if (any(is.finite(z))) mean(z, na.rm = TRUE) else NA_real_)
        names(agg)[4] <- "value"
        agg$metric <- mc
        long_list[[length(long_list) + 1L]] <- agg
    }
    dist_df <- do.call(rbind, long_list)
    dist_df <- dist_df[is.finite(dist_df$value), , drop = FALSE]
    if (nrow(dist_df) > 0L) {
        dist_df$labelType <- factor(dist_df$labelType, levels = c("Real", "Permuted"))
        dist_df$metric <- factor(dist_df$metric, levels = metric_cols)
        models_lbl <- paste(unique(dist_df$model), collapse = ", ")
        sub_txt <- sprintf("Outer iterations = %d | Models: %s | Theoretical chance = %.3f", length(unique(dist_df$iter)), models_lbl, theo_chance)
        ann_df <- summary_df[summary_df$metric %in% metric_cols, , drop = FALSE]
        if (nrow(ann_df) > 0L) {
            ann_df$metric <- factor(ann_df$metric, levels = metric_cols)
            ann_df$label <- sprintf("p=%.3g | d=%.2f", ann_df$pPermPaired, ann_df$cohensD)
        }
        p1 <- ggplot2::ggplot(dist_df, ggplot2::aes(x = labelType, y = value, fill = labelType)) +
            ggplot2::geom_violin(alpha = 0.28, trim = FALSE, color = NA) +
            ggplot2::geom_boxplot(width = 0.25, outlier.shape = NA, alpha = 0.75) +
            ggplot2::geom_jitter(ggplot2::aes(color = labelType), width = 0.12, size = 1.2, alpha = 0.45) +
            ggplot2::geom_hline(yintercept = theo_chance, linetype = "dashed", color = "#64748b", linewidth = 0.6) +
            ggplot2::facet_grid(model ~ metric) +
            ggplot2::scale_fill_manual(values = c(Real = "#2563eb", Permuted = "#dc2626")) +
            ggplot2::scale_color_manual(values = c(Real = "#1d4ed8", Permuted = "#b91c1c")) +
            ggplot2::coord_cartesian(ylim = c(0, 1.08)) +
            ggplot2::labs(
                title = "fcab084 Real vs. Permuted Outer-Iteration Performance Distributions",
                subtitle = sub_txt,
                x = NULL, y = "Cross-Validated Score", fill = "Cohort Labels", color = "Cohort Labels"
            ) +
            ggplot2::theme_bw(base_size = 11) +
            ggplot2::theme(legend.position = "bottom", strip.text = ggplot2::element_text(face = "bold"))
        if (nrow(ann_df) > 0L) {
            p1 <- p1 + ggplot2::geom_text(
                data = ann_df,
                ggplot2::aes(x = 1.5, y = 1.03, label = label),
                inherit.aes = FALSE, size = 2.9, color = "#0f172a", fontface = "bold"
            )
        }
        res1 <- save_ggplot_pair(p1, "perm_dist", w = 10.5, h = max(5.5, 3.0 * length(unique(dist_df$model)) + 1.8))
        plots$distributions <- res1$svg
        plots$distributions_png <- res1$png
    }

    # 2. Combrisson & Jerbi (2015) small-sample chance curve vs N
    cj_long <- rbind(
        data.frame(n = cj_curve_df$n, acc = cj_curve_df$theoAlpha05, Threshold = "alpha = 0.05", stringsAsFactors = FALSE),
        data.frame(n = cj_curve_df$n, acc = cj_curve_df$theoAlpha01, Threshold = "alpha = 0.01", stringsAsFactors = FALSE),
        data.frame(n = cj_curve_df$n, acc = cj_curve_df$theoAlpha001, Threshold = "alpha = 0.001", stringsAsFactors = FALSE)
    )
    cj_long$Threshold <- factor(cj_long$Threshold, levels = c("alpha = 0.05", "alpha = 0.01", "alpha = 0.001"))
    acc_sum <- summary_df[summary_df$metric == "Accuracy", , drop = FALSE]
    pts_df <- data.frame(n = numeric(0), acc = numeric(0), label = character(0), type = character(0), stringsAsFactors = FALSE)
    if (nrow(acc_sum) > 0L) {
        for (r_i in seq_len(nrow(acc_sum))) {
            pts_df <- rbind(pts_df, data.frame(
                n = n_bal, acc = acc_sum$realMean[r_i],
                label = paste0(acc_sum$model[r_i], " Real"), type = "Real", stringsAsFactors = FALSE
            ))
            pts_df <- rbind(pts_df, data.frame(
                n = n_bal, acc = acc_sum$randMean[r_i],
                label = paste0(acc_sum$model[r_i], " Permuted"), type = "Permuted", stringsAsFactors = FALSE
            ))
        }
    }
    p2 <- ggplot2::ggplot(cj_long, ggplot2::aes(x = n, y = acc, color = Threshold)) +
        ggplot2::geom_line(linewidth = 1.0) +
        ggplot2::geom_hline(yintercept = theo_chance, linetype = "dashed", color = "#64748b") +
        ggplot2::scale_color_manual(values = c("alpha = 0.05" = "#f59e0b", "alpha = 0.01" = "#ea580c", "alpha = 0.001" = "#dc2626")) +
        ggplot2::coord_cartesian(ylim = c(max(0, theo_chance - 0.1), 1.02)) +
        ggplot2::labs(
            title = "Combrisson & Jerbi (2015) Small-Sample Statistical Chance Thresholds",
            subtitle = sprintf("Exact binomial decoding threshold vs sample size N (C = %d, theoretical chance = %.3f)", length(levels_y), theo_chance),
            x = "Sample Size (N)", y = "Decoding Accuracy Threshold"
        ) +
        ggplot2::theme_bw(base_size = 11) +
        ggplot2::theme(legend.position = "bottom")
    if (nrow(pts_df) > 0L) {
        p2 <- p2 +
            ggplot2::geom_point(data = pts_df, ggplot2::aes(x = n, y = acc, shape = type), inherit.aes = FALSE, size = 3.5, color = "#0f172a") +
            ggplot2::geom_text(data = pts_df, ggplot2::aes(x = n, y = acc, label = label), inherit.aes = FALSE, hjust = -0.1, vjust = -0.4, size = 3.1, color = "#0f172a")
    }
    if (is.finite(n_test) && n_test >= 2L) {
        p2 <- p2 + ggplot2::geom_vline(xintercept = n_test, linetype = "dotted", color = "#0284c7", linewidth = 0.8)
    }
    res2 <- save_ggplot_pair(p2, "perm_cj_curve", w = 9.5, h = 5.8)
    plots$chanceCurve <- res2$svg
    plots$chanceCurve_png <- res2$png

    # 3. Paired iteration stability trace
    trace_df <- stats::aggregate(raw_folds_df$Accuracy, by = list(model = raw_folds_df$model, iter = raw_folds_df$iter, labelType = raw_folds_df$labelType), FUN = function(z) if (any(is.finite(z))) mean(z, na.rm = TRUE) else NA_real_)
    names(trace_df)[4] <- "Accuracy"
    trace_df <- trace_df[is.finite(trace_df$Accuracy), , drop = FALSE]
    if (nrow(trace_df) > 0L) {
        trace_df$labelType <- factor(trace_df$labelType, levels = c("Real", "Permuted"))
        p3 <- ggplot2::ggplot(trace_df, ggplot2::aes(x = iter, y = Accuracy, color = labelType)) +
            ggplot2::geom_line(linewidth = 0.8, alpha = 0.85) +
            ggplot2::geom_point(size = 1.3, alpha = 0.7) +
            ggplot2::geom_hline(yintercept = theo_chance, linetype = "dashed", color = "#64748b") +
            ggplot2::facet_wrap(~model, ncol = 1L) +
            ggplot2::scale_color_manual(values = c(Real = "#2563eb", Permuted = "#dc2626")) +
            ggplot2::coord_cartesian(ylim = c(0, 1.02)) +
            ggplot2::labs(
                title = "Paired Outer-Iteration Stability Trace (Real vs. Permuted)",
                subtitle = "Per-iteration mean cross-validated accuracy across repeated size-matched subsamples",
                x = "Outer Iteration (k)", y = "Mean CV Accuracy", color = "Cohort Labels"
            ) +
            ggplot2::theme_bw(base_size = 11) +
            ggplot2::theme(legend.position = "bottom", strip.text = ggplot2::element_text(face = "bold"))
        res3 <- save_ggplot_pair(p3, "perm_trace", w = 10, h = max(5.2, 2.8 * length(unique(trace_df$model)) + 1.5))
        plots$stabilityTrace <- res3$svg
        plots$stabilityTrace_png <- res3$png
    }

    # 4. VIPcum stability boxplot (top 25 features) or clean placeholder if includePlsda == FALSE
    if (isTRUE(include_plsda) && !is.null(vip_df) && nrow(vip_df) > 0L) {
        top_feats <- utils::head(vip_df$feature, 25L)
        vip_long_attr <- attr(vip_df, "vip_cum_mat")
        if (!is.null(vip_long_attr) && is.matrix(vip_long_attr)) {
            sub_m <- vip_long_attr[top_feats, , drop = FALSE]
            df_v <- expand.grid(feature = rownames(sub_m), iter = seq_len(ncol(sub_m)), stringsAsFactors = FALSE)
            df_v$vip <- as.numeric(sub_m)
            df_v <- df_v[is.finite(df_v$vip), , drop = FALSE]
            lbl_map <- stats::setNames(vip_df$original, vip_df$feature)
            df_v$label <- ifelse(df_v$feature %in% names(lbl_map), lbl_map[df_v$feature], df_v$feature)
            ord_lbls <- rev(ifelse(top_feats %in% names(lbl_map), lbl_map[top_feats], top_feats))
            df_v$label <- factor(df_v$label, levels = unique(ord_lbls))
            p4 <- ggplot2::ggplot(df_v, ggplot2::aes(x = label, y = vip)) +
                ggplot2::geom_boxplot(fill = "#3b82f6", alpha = 0.55, outlier.size = 1.0) +
                ggplot2::geom_hline(yintercept = 1.0, linetype = "dashed", color = "#dc2626", linewidth = 0.8) +
                ggplot2::coord_flip() +
                ggplot2::labs(
                    title = "Cumulative PLS-DA VIP Stability Across Permuted-Control Iterations",
                    subtitle = "Top features ranked by mean VIPcum (red dashed threshold: VIP = 1.0)",
                    x = NULL, y = "VIPcum Score"
                ) +
                ggplot2::theme_bw(base_size = 11)
            res4 <- save_ggplot_pair(p4, "perm_vip", w = 9.5, h = max(5.2, 0.26 * length(top_feats) + 2.2))
            plots$vipStability <- res4$svg
            plots$vipStability_png <- res4$png
        }
    } else {
        p4 <- ggplot2::ggplot() +
            ggplot2::annotate("text", x = 0.5, y = 0.5, label = "PLS-DA VIPcum stability plot skipped (includePlsda = FALSE).", size = 4.5, color = "#475569") +
            ggplot2::theme_void()
        res4 <- save_ggplot_pair(p4, "perm_vip", w = 8, h = 4)
        plots$vipStability <- res4$svg
        plots$vipStability_png <- res4$png
    }

    plots
}

#' @title Core fcab084 Parallel Permutation & Chance Validation Engine
run_permutation_chance_engine <- function(
    data_df,
    outcome_col,
    levels_y,
    feature_cols,
    feature_orig_map = NULL,
    group_vec = NULL,
    n_test = NA_integer_,
    caret_specs = list(),
    iter = 10L,
    iter2 = 100L,
    perm_mode = "permute",
    scale_mode = "standard",
    include_plsda = TRUE,
    ncomp = 3L,
    seed = 34L,
    resample_id = 0L,
    cache_key = NULL,
    write_artifacts = TRUE
) {
    warnings_vec <- character(0)

    iter <- if (as.integer(iter) == 5L) 5L else 10L
    iter2 <- max(20L, min(200L, as.integer(iter2)))
    perm_mode <- if (identical(tolower(perm_mode), "uniform_rand")) "uniform_rand" else "permute"
    scale_mode <- if (identical(tolower(scale_mode), "pareto")) "pareto" else "standard"
    ncomp <- max(1L, min(5L, as.integer(ncomp)))
    seed <- as.integer(seed)

    feature_cols <- intersect(as.character(feature_cols), names(data_df))
    if (length(feature_cols) == 0L) stop("No valid predictor columns available for Permutation & Chance Validation.")

    # Coerce predictors to numeric and prune 100% NA or <2 unique finite values
    X_all <- data_df[, feature_cols, drop = FALSE]
    keep_f <- character(0)
    for (fn in feature_cols) {
        v <- suppressWarnings(as.numeric(as.character(X_all[[fn]])))
        fin <- v[is.finite(v)]
        if (length(fin) >= 2L && length(unique(fin)) >= 2L) {
            X_all[[fn]] <- v
            keep_f <- c(keep_f, fn)
        }
    }
    if (length(keep_f) == 0L) stop("All predictor columns have zero variance or fewer than 2 finite values.")
    X_mat <- as.matrix(X_all[, keep_f, drop = FALSE])
    storage.mode(X_mat) <- "double"

    y_vec <- as.character(data_df[[outcome_col]])
    valid_rows <- !is.na(y_vec) & nzchar(trimws(y_vec)) & (y_vec %in% levels_y)
    if (!all(valid_rows)) {
        X_mat <- X_mat[valid_rows, , drop = FALSE]
        y_vec <- y_vec[valid_rows]
        if (!is.null(group_vec)) group_vec <- group_vec[valid_rows]
    }
    levels_y <- levels_y[levels_y %in% unique(y_vec)]
    if (length(levels_y) < 2L) stop("At least 2 outcome classes are required.")

    cls_counts <- table(factor(y_vec, levels = levels_y))
    n_min <- min(as.integer(cls_counts))
    if (n_min < 2L) stop("Smallest class has fewer than 2 samples; cannot run size-matched CV.")
    n_total <- nrow(X_mat)
    n_balanced <- n_min * length(levels_y)

    # Check donor grouping compatibility
    use_group <- FALSE
    donor_class_map <- NULL
    if (!is.null(group_vec) && length(group_vec) == n_total) {
        g_chr <- as.character(group_vec)
        na_g <- is.na(g_chr) | !nzchar(trimws(g_chr))
        if (any(na_g)) g_chr[na_g] <- paste0("__ungrouped_", seq_len(sum(na_g)))
        u_g <- unique(g_chr)
        g_cls <- vapply(u_g, function(g) {
            ys <- unique(y_vec[g_chr == g])
            if (length(ys) == 1L) ys[1L] else names(which.max(table(y_vec[g_chr == g])))
        }, character(1))
        min_g_cls <- min(as.integer(table(factor(g_cls, levels = levels_y))))
        if (length(u_g) >= 4L && min_g_cls >= 2L) {
            use_group <- TRUE
            donor_class_map <- stats::setNames(g_cls, u_g)
            group_vec <- g_chr
        } else {
            warnings_vec <- c(warnings_vec, "Group column had <2 donors in at least one class; falling back to sample-level size-matching.")
        }
    }

    # Pre-attach caret model dependencies BEFORE mclapply forks
    if (length(caret_specs) > 0L) {
        for (ms in caret_specs) {
            for (pkg in (ms$library %||% character(0))) {
                if (!identical(pkg, "pls")) {
                    suppressPackageStartupMessages(requireNamespace(pkg, quietly = TRUE))
                }
            }
        }
    }

    if (!isTRUE(include_plsda) && length(caret_specs) == 0L) {
        include_plsda <- TRUE
        warnings_vec <- c(warnings_vec, "No caret models selected and includePlsda was FALSE; enabled PLS-DA automatically.")
    }

    run_one_iter <- function(k) {
        set.seed(seed + as.integer(k))

        if (use_group) {
            u_g <- names(donor_class_map)
            min_g <- min(as.integer(table(factor(donor_class_map, levels = levels_y))))
            sel_donors <- unlist(lapply(levels_y, function(cl) {
                dg <- u_g[donor_class_map == cl]
                if (length(dg) == min_g) dg else sample(dg, min_g, replace = FALSE)
            }), use.names = FALSE)
            sel_idx <- which(group_vec %in% sel_donors)
            sel_idx <- sel_idx[sample.int(length(sel_idx))]
            X_bal <- X_mat[sel_idx, , drop = FALSE]
            y_bal <- y_vec[sel_idx]
            g_bal <- group_vec[sel_idx]

            # Donor-level random label assignment
            u_bal_g <- unique(g_bal)
            orig_g_lbl <- vapply(u_bal_g, function(g) donor_class_map[[g]], character(1))
            rand_g_lbl <- if (identical(perm_mode, "uniform_rand")) {
                sample(levels_y, length(u_bal_g), replace = TRUE)
            } else {
                sample(orig_g_lbl, length(u_bal_g), replace = FALSE)
            }
            names(rand_g_lbl) <- u_bal_g
            y_rand <- unname(rand_g_lbl[g_bal])

            k_eff <- max(2L, min(iter, length(u_bal_g)))
            gkf <- if (exists("pandoraGroupFolds", mode = "function")) {
                pandoraGroupFolds(group = g_bal, y = factor(y_bal, levels = levels_y), k = k_eff, repeats = 1L)
            } else {
                caret::groupKFold(group = g_bal, k = k_eff)
            }
            val_folds <- lapply(gkf, function(tr_i) setdiff(seq_len(nrow(X_bal)), tr_i))
        } else {
            sel_idx <- unlist(lapply(levels_y, function(cl) {
                idx_c <- which(y_vec == cl)
                if (length(idx_c) == n_min) idx_c else sample(idx_c, n_min, replace = FALSE)
            }), use.names = FALSE)
            sel_idx <- sel_idx[sample.int(length(sel_idx))]
            X_bal <- X_mat[sel_idx, , drop = FALSE]
            y_bal <- y_vec[sel_idx]
            y_rand <- if (identical(perm_mode, "uniform_rand")) {
                sample(levels_y, length(y_bal), replace = TRUE)
            } else {
                sample(y_bal, length(y_bal), replace = FALSE)
            }
            k_eff <- max(2L, min(iter, floor(length(y_bal) / length(levels_y))))
            val_folds <- caret::createFolds(factor(y_bal, levels = levels_y), k = k_eff, list = TRUE, returnTrain = FALSE)
        }

        fold_rows <- list()
        vip_mat <- if (isTRUE(include_plsda)) matrix(NA_real_, nrow = ncol(X_bal), ncol = length(val_folds), dimnames = list(colnames(X_bal), NULL)) else NULL

        for (f_i in seq_along(val_folds)) {
            te_idx <- val_folds[[f_i]]
            tr_idx <- setdiff(seq_len(nrow(X_bal)), te_idx)
            if (length(tr_idx) < 3L || length(te_idx) < 1L) next

            X_tr <- X_bal[tr_idx, , drop = FALSE]
            X_te <- X_bal[te_idx, , drop = FALSE]
            y_tr <- y_bal[tr_idx]
            y_te <- y_bal[te_idx]
            y_tr_r <- y_rand[tr_idx]
            y_te_r <- y_rand[te_idx]

            if (isTRUE(include_plsda)) {
                res_real <- run_plsda_fold(X_tr, y_tr, X_te, y_te, levels_y, ncomp = ncomp, scale_mode = scale_mode)
                res_rand <- run_plsda_fold(X_tr, y_tr_r, X_te, y_te_r, levels_y, ncomp = ncomp, scale_mode = scale_mode)
                vip_mat[, f_i] <- res_real$vip
                fold_rows[[length(fold_rows) + 1L]] <- data.frame(
                    iter = k, fold = f_i, model = "PLS-DA", labelType = "Real",
                    Accuracy = res_real$Acc, Sensitivity = res_real$Sens, Specificity = res_real$Spec,
                    AUROC = res_real$AUROC, R2X = res_real$R2X, R2Y = res_real$R2Y, Q2 = res_real$Q2,
                    stringsAsFactors = FALSE
                )
                fold_rows[[length(fold_rows) + 1L]] <- data.frame(
                    iter = k, fold = f_i, model = "PLS-DA", labelType = "Permuted",
                    Accuracy = res_rand$Acc, Sensitivity = res_rand$Sens, Specificity = res_rand$Spec,
                    AUROC = res_rand$AUROC, R2X = res_rand$R2X, R2Y = res_rand$R2Y, Q2 = res_rand$Q2,
                    stringsAsFactors = FALSE
                )
            }

            if (length(caret_specs) > 0L) {
                for (ms in caret_specs) {
                    m_lbl <- ms$label %||% ms$method
                    c_real <- run_caret_fold(X_tr, y_tr, X_te, y_te, levels_y, ms, scale_mode = scale_mode)
                    c_rand <- run_caret_fold(X_tr, y_tr_r, X_te, y_te_r, levels_y, ms, scale_mode = scale_mode)
                    fold_rows[[length(fold_rows) + 1L]] <- data.frame(
                        iter = k, fold = f_i, model = m_lbl, labelType = "Real",
                        Accuracy = c_real$Acc, Sensitivity = c_real$Sens, Specificity = c_real$Spec,
                        AUROC = c_real$AUROC, R2X = NA_real_, R2Y = NA_real_, Q2 = NA_real_,
                        stringsAsFactors = FALSE
                    )
                    fold_rows[[length(fold_rows) + 1L]] <- data.frame(
                        iter = k, fold = f_i, model = m_lbl, labelType = "Permuted",
                        Accuracy = c_rand$Acc, Sensitivity = c_rand$Sens, Specificity = c_rand$Spec,
                        AUROC = c_rand$AUROC, R2X = NA_real_, R2Y = NA_real_, Q2 = NA_real_,
                        stringsAsFactors = FALSE
                    )
                }
            }
        }

        vip_cum_k <- if (!is.null(vip_mat)) {
            apply(vip_mat, 1L, function(v) if (any(is.finite(v))) mean(v, na.rm = TRUE) else NA_real_)
        } else {
            NULL
        }
        list(folds = do.call(rbind, fold_rows), vip = vip_cum_k)
    }

    max_c <- suppressWarnings(as.integer(Sys.getenv("PANDORA_MAX_CORES", "6"))[1])
    if (is.na(max_c) || max_c < 1L) max_c <- 6L
    avail_c <- suppressWarnings(parallel::detectCores(logical = FALSE))
    if (is.na(avail_c) || avail_c < 1L) avail_c <- 1L
    cpu_cores <- max(1L, min(max_c, avail_c, iter2))

    raw_res <- if (cpu_cores > 1L) {
        parallel::mclapply(seq_len(iter2), run_one_iter, mc.cores = cpu_cores, mc.set.seed = FALSE)
    } else {
        lapply(seq_len(iter2), run_one_iter)
    }

    ok_mask <- vapply(raw_res, function(el) is.list(el) && !inherits(el, "try-error") && !is.null(el$folds) && nrow(el$folds) > 0L, logical(1))
    if (!any(ok_mask)) {
        stop("All permutation iterations failed cleanly without producing fold metrics.")
    }
    if (sum(!ok_mask) > 0L) {
        warnings_vec <- c(warnings_vec, sprintf("%d of %d outer iterations failed and were excluded.", sum(!ok_mask), iter2))
    }
    ok_res <- raw_res[ok_mask]

    raw_folds_df <- do.call(rbind, lapply(ok_res, `[[`, "folds"))
    rownames(raw_folds_df) <- NULL

    # Aggregate statistics per model x metric
    summary_rows <- list()
    models_present <- unique(raw_folds_df$model)
    for (mod in models_present) {
        metrics_to_eval <- if (identical(mod, "PLS-DA")) c("Accuracy", "Sensitivity", "Specificity", "AUROC", "R2Y", "Q2") else c("Accuracy", "Sensitivity", "Specificity", "AUROC")
        sub_m <- raw_folds_df[raw_folds_df$model == mod, , drop = FALSE]
        for (mc in metrics_to_eval) {
            if (!(mc %in% names(sub_m))) next
            agg_r <- stats::aggregate(sub_m[[mc]][sub_m$labelType == "Real"], by = list(iter = sub_m$iter[sub_m$labelType == "Real"]), FUN = function(z) if (any(is.finite(z))) mean(z, na.rm = TRUE) else NA_real_)
            agg_p <- stats::aggregate(sub_m[[mc]][sub_m$labelType == "Permuted"], by = list(iter = sub_m$iter[sub_m$labelType == "Permuted"]), FUN = function(z) if (any(is.finite(z))) mean(z, na.rm = TRUE) else NA_real_)
            merged <- base::merge(agg_r, agg_p, by = "iter", suffixes = c("_real", "_rand"))
            r_v <- merged$x_real
            p_v <- merged$x_rand
            ok_pair <- is.finite(r_v) & is.finite(p_v)
            r_ok <- r_v[ok_pair]
            p_ok <- p_v[ok_pair]
            n_val <- length(r_ok)
            if (n_val < 1L) next

            p_paired <- (1.0 + sum(p_ok >= r_ok)) / (n_val + 1.0)
            p_unpaired <- (1.0 + sum(p_ok >= mean(r_ok))) / (n_val + 1.0)
            w_p <- if (n_val >= 2L) tryCatch(as.numeric(stats::wilcox.test(r_ok, p_ok, paired = TRUE, exact = FALSE)$p.value), error = function(e) 1.0) else 1.0
            if (!is.finite(w_p)) w_p <- 1.0
            d_diff <- r_ok - p_ok
            cohens_d <- if (n_val >= 2L && stats::sd(d_diff) > 0) mean(d_diff) / stats::sd(d_diff) else 0.0
            sp <- if (n_val >= 2L) sqrt(((n_val - 1L) * stats::var(r_ok) + (n_val - 1L) * stats::var(p_ok)) / max(1L, 2L * n_val - 2L)) else 0.0
            cohens_d_unpaired <- if (is.finite(sp) && sp > 0) (mean(r_ok) - mean(p_ok)) / sp else 0.0

            summary_rows[[length(summary_rows) + 1L]] <- data.frame(
                model = mod,
                metric = mc,
                realMean = round(mean(r_ok), 6),
                realSD = if (n_val >= 2L) round(stats::sd(r_ok), 6) else 0.0,
                realMedian = round(stats::median(r_ok), 6),
                realIQR = round(stats::IQR(r_ok), 6),
                randMean = round(mean(p_ok), 6),
                randSD = if (n_val >= 2L) round(stats::sd(p_ok), 6) else 0.0,
                randMedian = round(stats::median(p_ok), 6),
                randIQR = round(stats::IQR(p_ok), 6),
                pPermPaired = round(p_paired, 6),
                pPermUnpaired = round(p_unpaired, 6),
                wilcoxP = round(w_p, 6),
                cohensD = round(cohens_d, 6),
                cohensDUnpaired = round(cohens_d_unpaired, 6),
                nValidIter = n_val,
                stringsAsFactors = FALSE
            )
        }
    }
    summary_df <- do.call(rbind, summary_rows)
    rownames(summary_df) <- NULL

    # VIPcum summary
    vip_df <- data.frame(
        feature = character(0), original = character(0),
        vipMean = numeric(0), vipSD = numeric(0), vipMedian = numeric(0), vipIQR = numeric(0),
        pctAbove1 = numeric(0), rank = integer(0), stringsAsFactors = FALSE
    )
    if (isTRUE(include_plsda)) {
        vip_list <- lapply(ok_res, `[[`, "vip")
        vip_list <- vip_list[!vapply(vip_list, is.null, logical(1))]
        if (length(vip_list) > 0L) {
            vip_cum_mat <- do.call(cbind, vip_list)
            rownames(vip_cum_mat) <- colnames(X_mat)
            vip_mean <- apply(vip_cum_mat, 1L, function(z) if (any(is.finite(z))) mean(z, na.rm = TRUE) else NA_real_)
            vip_sd <- apply(vip_cum_mat, 1L, function(z) if (sum(is.finite(z)) >= 2L) stats::sd(z, na.rm = TRUE) else 0.0)
            vip_med <- apply(vip_cum_mat, 1L, function(z) if (any(is.finite(z))) stats::median(z, na.rm = TRUE) else NA_real_)
            vip_iqr <- apply(vip_cum_mat, 1L, function(z) if (sum(is.finite(z)) >= 2L) stats::IQR(z, na.rm = TRUE) else 0.0)
            pct_gt1 <- apply(vip_cum_mat, 1L, function(z) if (any(is.finite(z))) 100.0 * mean(z[is.finite(z)] > 1.0) else 0.0)
            orig_lbls <- if (!is.null(feature_orig_map)) {
                m <- feature_orig_map[colnames(X_mat)]
                ifelse(!is.na(m) & nzchar(m), m, colnames(X_mat))
            } else {
                colnames(X_mat)
            }
            vip_df <- data.frame(
                feature = colnames(X_mat),
                original = unname(orig_lbls),
                vipMean = round(as.numeric(vip_mean), 6),
                vipSD = round(as.numeric(vip_sd), 6),
                vipMedian = round(as.numeric(vip_med), 6),
                vipIQR = round(as.numeric(vip_iqr), 6),
                pctAbove1 = round(as.numeric(pct_gt1), 2),
                stringsAsFactors = FALSE
            )
            vip_df <- vip_df[order(-ifelse(is.finite(vip_df$vipMean), vip_df$vipMean, -Inf)), , drop = FALSE]
            vip_df$rank <- seq_len(nrow(vip_df))
            rownames(vip_df) <- NULL
            attr(vip_df, "vip_cum_mat") <- vip_cum_mat
        }
    }

    nir_full <- max(as.numeric(cls_counts)) / n_total
    primary_acc_row <- summary_df[summary_df$metric == "Accuracy", , drop = FALSE]
    obs_acc_bal <- if (nrow(primary_acc_row) > 0L) primary_acc_row$realMean[1L] else NA_real_

    cj_bal <- compute_cj_thresholds(n_balanced, length(levels_y), nir = 1.0 / length(levels_y), observed_acc = obs_acc_bal)
    cj_test <- if (is.finite(n_test) && n_test >= 2L) compute_cj_thresholds(n_test, length(levels_y), nir = nir_full) else NULL
    cj_curve_df <- build_cj_curve(max(n_balanced, n_total), length(levels_y), nir = nir_full)

    cache_dir <- perm_resolve_cache_dir()
    if (is.null(cache_key) || !nzchar(cache_key)) {
        cache_key <- digest::digest(list(rid = resample_id, iter = iter, iter2 = iter2, perm_mode = perm_mode, scale_mode = scale_mode, seed = seed, n = n_total, p = ncol(X_mat)), algo = "md5")
    }

    raw_csv_hash <- paste0("perm_raw_folds_", cache_key)
    raw_csv_path <- file.path(cache_dir, paste0(raw_csv_hash, ".csv"))
    vip_csv_hash <- paste0("perm_vipcum_", cache_key)
    vip_csv_path <- file.path(cache_dir, paste0(vip_csv_hash, ".csv"))

    plots <- list()
    if (isTRUE(write_artifacts)) {
        perm_atomic_write_csv(raw_folds_df, raw_csv_path)
        vip_export_df <- vip_df
        attr(vip_export_df, "vip_cum_mat") <- NULL
        perm_atomic_write_csv(vip_export_df, vip_csv_path)
        plots <- render_perm_chance_plots(
            raw_folds_df = raw_folds_df,
            summary_df = summary_df,
            vip_df = vip_df,
            cj_curve_df = cj_curve_df,
            n_bal = n_balanced,
            n_test = n_test,
            levels_y = levels_y,
            include_plsda = include_plsda,
            cache_key = cache_key,
            cache_dir = cache_dir
        )
    }

    attr(vip_df, "vip_cum_mat") <- NULL

    list(
        resampleID = as.integer(resample_id),
        outcomeColumn = outcome_col,
        outcomeClasses = I(as.character(levels_y)),
        nTotal = as.integer(n_total),
        nBalanced = as.integer(n_balanced),
        nTest = if (is.finite(n_test)) as.integer(n_test) else NULL,
        params = list(
            iter = as.integer(iter),
            iter2 = as.integer(iter2),
            permMode = perm_mode,
            scaleMode = scale_mode,
            ncomp = as.integer(ncomp),
            includePlsda = isTRUE(include_plsda),
            seed = as.integer(seed),
            groupBlocked = isTRUE(use_group)
        ),
        chanceThresholds = list(
            nBalanced = cj_bal,
            nTest = cj_test,
            curve = cj_curve_df
        ),
        summaryStats = summary_df,
        vipSummary = vip_df,
        plots = plots,
        rawFoldsCsvHash = raw_csv_hash,
        rawFoldsCsvPath = raw_csv_path,
        vipCumCsvHash = vip_csv_hash,
        vipCumCsvPath = vip_csv_path,
        warnings = I(as.character(warnings_vec))
    )
}
