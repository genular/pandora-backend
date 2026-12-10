# fcab084 Parallel Permuted-Label & Combrisson-Jerbi (2015) Multi-Family Chance Engine

`%||%` <- function(a, b) if (is.null(a)) b else a

perm_resolve_cache_dir <- function() {
    if (exists("get_plots_cache_dir", mode = "function")) {
        return(get_plots_cache_dir())
    }
    if (exists("resolve_plots_cache_dir", mode = "function")) {
        return(resolve_plots_cache_dir())
    }
    d <- file.path(tempdir(check = TRUE), "plots_cache")
    if (!dir.exists(d)) dir.create(d, recursive = TRUE, showWarnings = FALSE)
    d
}

perm_atomic_write_csv <- function(df, path) {
    if (exists("pandora_neutralize_csv_df", mode = "function")) {
        df <- pandora_neutralize_csv_df(df)
    }
    if (exists("atomicWriteCSV", mode = "function")) {
        return(atomicWriteCSV(df, path, row.names = FALSE))
    }
    dir.create(dirname(path), recursive = TRUE, showWarnings = FALSE, mode = "0770")
    tmp <- paste0(path, ".tmp.", Sys.getpid(), ".", sample.int(1e6, 1L))
    on.exit(if (file.exists(tmp)) unlink(tmp), add = TRUE)
    data.table::fwrite(df, file = tmp, row.names = FALSE)
    try(suppressWarnings(Sys.chmod(tmp, mode = "0660", use_umask = FALSE)), silent = TRUE)
    file.rename(tmp, path)
    try(suppressWarnings(Sys.chmod(path, mode = "0660", use_umask = FALSE)), silent = TRUE)
}

perm_atomic_save_rds <- function(obj, path) {
    if (exists("atomicSaveRDS", mode = "function")) {
        return(atomicSaveRDS(obj, path))
    }
    dir.create(dirname(path), recursive = TRUE, showWarnings = FALSE)
    tmp <- paste0(path, ".tmp.", Sys.getpid(), ".", sample.int(1e6, 1L))
    on.exit(if (file.exists(tmp)) unlink(tmp), add = TRUE)
    saveRDS(obj, file = tmp, compress = FALSE)
    file.rename(tmp, path)
}

perm_is_lower_better <- function(metric_name) {
    as.character(metric_name %||% "")[1L] %in% c("RMSE", "MAE", "MedAE", "logLoss", "LogLoss", "PredictLogLoss", "Brier")
}

perm_save_ggplot_pair <- function(p, prefix, cache_key, cache_dir, w = 10, h = 6.5) {
    svg_path <- file.path(cache_dir, paste0(prefix, "_", cache_key, ".svg"))
    tmp_svg <- paste0(svg_path, ".tmp.", Sys.getpid(), ".", sample.int(1e6, 1L))
    pandora_open_svg(tmp_svg, width = w, height = h, pointsize = 11, family = "Arial", bg = "white")
    dev_open <- TRUE
    on.exit({
        if (dev_open && grDevices::dev.cur() > 1L) try(grDevices::dev.off(), silent = TRUE)
        if (file.exists(tmp_svg)) unlink(tmp_svg)
    }, add = TRUE)
    suppressWarnings(print(p))
    grDevices::dev.off()
    dev_open <- FALSE
    file.rename(tmp_svg, svg_path)
    svg_b64 <- if (exists("optimizeSVGFile", mode = "function")) {
        optimizeSVGFile(svg_path)
    } else {
        RCurl::base64Encode(readBin(svg_path, "raw", n = file.info(svg_path)$size), "txt")
    }
    png_b64 <- if (exists("convertSVGtoPNG", mode = "function")) convertSVGtoPNG(svg_path, dpi = 150) else NULL
    list(svg = as.character(svg_b64), png = if (!is.null(png_b64)) as.character(png_b64) else NULL)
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

#' @title Evaluate a single selected classification caret model fold with fixed bestTune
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

#' @title Compute continuous regression fold metrics
compute_fold_reg_metrics <- function(y_true, y_pred) {
    ok <- is.finite(y_true) & is.finite(y_pred)
    yt <- as.numeric(y_true[ok])
    yp <- as.numeric(y_pred[ok])
    if (length(yt) < 2L) {
        return(list(Rsquared = NA_real_, RMSE = NA_real_, MAE = NA_real_))
    }
    rmse_v <- sqrt(mean((yt - yp)^2))
    mae_v <- mean(abs(yt - yp))
    r2_v <- if (stats::sd(yt) > 1e-12 && stats::sd(yp) > 1e-12) {
        suppressWarnings(stats::cor(yt, yp)^2)
    } else {
        0.0
    }
    if (!is.finite(r2_v)) r2_v <- 0.0
    list(Rsquared = r2_v, RMSE = rmse_v, MAE = mae_v)
}

#' @title Fast PLS-R continuous regression fold with VIP extraction
run_plsr_regression_fold <- function(X_tr, y_tr, X_te, y_te, ncomp = 3L, scale_mode = "standard") {
    p_total <- ncol(X_tr)
    feat_names <- colnames(X_tr) %||% paste0("V", seq_len(p_total))
    na_vip <- stats::setNames(rep(NA_real_, p_total), feat_names)
    na_res <- list(Rsquared = NA_real_, RMSE = NA_real_, MAE = NA_real_, Q2 = NA_real_, vip = na_vip)

    if (nrow(X_tr) < 4L || nrow(X_te) < 2L || stats::sd(y_tr) <= 1e-12) {
        return(na_res)
    }
    prep <- prepare_fold_matrices(X_tr, X_te, scale_mode = scale_mode)
    if (!isTRUE(prep$ok)) return(na_res)

    X_tr_s <- prep$X_tr_s
    X_te_s <- prep$X_te_s
    p_kept <- ncol(X_tr_s)
    Y_tr <- matrix(as.numeric(y_tr), ncol = 1L)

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
    if (is.null(fit) || ncomp_eff < 1L) return(na_res)

    T_mat <- unclass(fit$scores)[, seq_len(ncomp_eff), drop = FALSE]
    Q_mat <- unclass(fit$Yloadings)[, seq_len(ncomp_eff), drop = FALSE]
    W_mat <- unclass(fit$loading.weights)[, seq_len(ncomp_eff), drop = FALSE]
    ssy_a <- vapply(seq_len(ncomp_eff), function(a) {
        sum(tcrossprod(T_mat[, a, drop = FALSE], Q_mat[, a, drop = FALSE])^2)
    }, numeric(1))

    pred_arr <- tryCatch(stats::predict(fit, newdata = list(X = X_te_s), ncomp = ncomp_eff), error = function(e) NULL)
    if (is.null(pred_arr)) return(na_res)
    y_hat <- as.numeric(pred_arr[, 1L, 1L])

    tss_te <- sum((y_te - mean(y_tr))^2)
    q2 <- if (is.finite(tss_te) && tss_te > 0) 1.0 - sum((y_te - y_hat)^2) / tss_te else NA_real_
    reg_m <- compute_fold_reg_metrics(y_te, y_hat)

    vip_all <- na_vip
    ssy_sum <- sum(ssy_a)
    if (is.finite(ssy_sum) && ssy_sum > 0 && nrow(W_mat) == p_kept) {
        W_norm2 <- matrix(0.0, nrow = p_kept, ncol = ncomp_eff)
        for (a in seq_len(ncomp_eff)) {
            w <- W_mat[, a]
            s <- sum(w^2)
            if (is.finite(s) && s > 0) W_norm2[, a] <- (w^2) / s
        }
        vip_all[prep$keep_idx] <- sqrt(p_kept * as.numeric(W_norm2 %*% ssy_a) / ssy_sum)
    }

    list(Rsquared = reg_m$Rsquared, RMSE = reg_m$RMSE, MAE = reg_m$MAE, Q2 = q2, vip = vip_all)
}

#' @title Fast continuous regression fold runner (native glmnet/ranger/lm + caret fallback)
run_regression_model_fold <- function(X_tr, y_tr, X_te, y_te, model_spec, scale_mode = "standard") {
    na_res <- list(Rsquared = NA_real_, RMSE = NA_real_, MAE = NA_real_)
    if (nrow(X_tr) < 4L || nrow(X_te) < 2L || stats::sd(y_tr) <= 1e-12) {
        return(na_res)
    }
    prep <- prepare_fold_matrices(X_tr, X_te, scale_mode = scale_mode)
    if (!isTRUE(prep$ok)) return(na_res)

    X_tr_s <- prep$X_tr_s
    X_te_s <- prep$X_te_s
    meth <- tolower(as.character(model_spec$method %||% "glmnet")[1L])
    bt <- model_spec$bestTune

    fit_ridge_fallback <- function(alpha_val = 0.0, lambda_val = NULL) {
        if (ncol(X_tr_s) == 1L) {
            fit_lm <- stats::lm.fit(cbind(1.0, X_tr_s), y_tr)
            cf <- fit_lm$coefficients
            cf[!is.finite(cf)] <- 0.0
            return(as.numeric(cbind(1.0, X_te_s) %*% cf))
        }
        gfit <- tryCatch(
            suppressWarnings(glmnet::glmnet(X_tr_s, y_tr, family = "gaussian", alpha = alpha_val)),
            error = function(e) NULL
        )
        if (is.null(gfit) || length(gfit$lambda) == 0L) return(NULL)
        lam <- if (!is.null(lambda_val) && is.finite(lambda_val) && lambda_val > 0) {
            lambda_val
        } else {
            gfit$lambda[max(1L, ceiling(length(gfit$lambda) * 0.5))]
        }
        as.numeric(stats::predict(gfit, newx = X_te_s, s = lam))
    }

    y_hat <- NULL
    if (meth %in% c("glmnet", "ridge", "lasso", "enet")) {
        a_v <- if (is.data.frame(bt) && "alpha" %in% names(bt)) suppressWarnings(as.numeric(bt$alpha[1L])) else if (identical(meth, "lasso")) 1.0 else 0.0
        if (!is.finite(a_v)) a_v <- 0.0
        l_v <- if (is.data.frame(bt) && "lambda" %in% names(bt)) suppressWarnings(as.numeric(bt$lambda[1L])) else NULL
        y_hat <- fit_ridge_fallback(alpha_val = max(0.0, min(1.0, a_v)), lambda_val = l_v)
    } else if (meth %in% c("ranger", "rf", "parrf", "rborist", "cforest", "extraTrees")) {
        mtry_v <- if (is.data.frame(bt) && "mtry" %in% names(bt)) suppressWarnings(as.integer(bt$mtry[1L])) else max(1L, floor(ncol(X_tr_s) / 3L))
        if (is.na(mtry_v) || mtry_v < 1L) mtry_v <- 1L
        mtry_v <- min(ncol(X_tr_s), mtry_v)
        df_tr <- as.data.frame(X_tr_s, check.names = TRUE)
        df_te <- as.data.frame(X_te_s, check.names = TRUE)
        colnames(df_te) <- colnames(df_tr)
        df_tr$.y_target <- y_tr
        rfit <- tryCatch(
            ranger::ranger(.y_target ~ ., data = df_tr, num.trees = 150L, mtry = mtry_v, num.threads = 1L),
            error = function(e) NULL
        )
        if (!is.null(rfit)) {
            y_hat <- tryCatch(as.numeric(stats::predict(rfit, data = df_te)$predictions), error = function(e) NULL)
        }
    } else if (meth %in% c("lm", "glm") && ncol(X_tr_s) < (nrow(X_tr_s) - 2L)) {
        fit_lm <- tryCatch(stats::lm.fit(cbind(1.0, X_tr_s), y_tr), error = function(e) NULL)
        if (!is.null(fit_lm)) {
            cf <- fit_lm$coefficients
            cf[!is.finite(cf)] <- 0.0
            y_hat <- as.numeric(cbind(1.0, X_te_s) %*% cf)
        }
    } else {
        X_tr_df <- as.data.frame(X_tr_s, check.names = FALSE)
        X_te_df <- as.data.frame(X_te_s, check.names = FALSE)
        tc <- caret::trainControl(method = "none", allowParallel = FALSE)
        tr_args <- list(x = X_tr_df, y = y_tr, method = model_spec$method, trControl = tc)
        if (is.data.frame(bt) && nrow(bt) >= 1L) tr_args$tuneGrid <- bt[1L, , drop = FALSE]
        if (meth %in% c("nnet", "avnnet", "brnn")) tr_args$trace <- FALSE
        cmod <- tryCatch(
            R.utils::withTimeout(
                {
                    fit_r <- NULL
                    utils::capture.output(fit_r <- suppressWarnings(do.call(caret::train, tr_args)))
                    fit_r
                },
                elapsed = 8,
                cpu = Inf,
                onTimeout = "error"
            ),
            error = function(e) NULL
        )
        if (!is.null(cmod)) {
            y_hat <- tryCatch(as.numeric(stats::predict(cmod, newdata = X_te_df)), error = function(e) NULL)
        }
    }

    if (is.null(y_hat) || length(y_hat) != nrow(X_te_s) || !any(is.finite(y_hat))) {
        y_hat <- fit_ridge_fallback(alpha_val = 0.0, lambda_val = NULL)
    }
    if (is.null(y_hat) || length(y_hat) != nrow(X_te_s)) return(na_res)
    compute_fold_reg_metrics(y_te, y_hat)
}

#' @title Fast survival concordance fold runner (coxph / penalized Cox glmnet / ranger survival)
run_survival_model_fold <- function(X_tr, t_tr, s_tr, X_te, t_te, s_te, model_spec, scale_mode = "standard", uniform_null = FALSE) {
    if (nrow(X_tr) < 4L || nrow(X_te) < 2L || sum(s_tr == 1L) < 2L || sum(s_te == 1L) < 1L) {
        return(list(CIndex = NA_real_))
    }
    if (isTRUE(uniform_null)) {
        lp_u <- stats::runif(nrow(X_te))
        c_u <- tryCatch(
            as.numeric(survival::concordance(survival::Surv(t_te, s_te) ~ I(-lp_u))$concordance),
            error = function(e) NA_real_
        )
        return(list(CIndex = c_u))
    }

    prep <- prepare_fold_matrices(X_tr, X_te, scale_mode = scale_mode)
    if (!isTRUE(prep$ok)) return(list(CIndex = NA_real_))
    X_tr_s <- prep$X_tr_s
    X_te_s <- prep$X_te_s
    eng <- tolower(as.character((model_spec$engine %||% model_spec$method) %||% "coxnet")[1L])

    fit_coxnet_lp <- function(alpha_val = 0.0) {
        if (ncol(X_tr_s) == 1L) {
            df1_tr <- data.frame(time = pmax(t_tr, 1e-5), status = s_tr, x1 = X_tr_s[, 1L])
            df1_te <- data.frame(x1 = X_te_s[, 1L])
            cfit1 <- tryCatch(suppressWarnings(survival::coxph(survival::Surv(time, status) ~ x1, data = df1_tr)), error = function(e) NULL)
            if (is.null(cfit1)) return(NULL)
            return(tryCatch(as.numeric(stats::predict(cfit1, newdata = df1_te, type = "lp")), error = function(e) NULL))
        }
        y_surv <- survival::Surv(pmax(t_tr, 1e-5), s_tr)
        gfit <- tryCatch(
            suppressWarnings(glmnet::glmnet(X_tr_s, y_surv, family = "cox", alpha = alpha_val)),
            error = function(e) NULL
        )
        if (is.null(gfit) || length(gfit$lambda) == 0L) return(NULL)
        lam <- gfit$lambda[max(1L, ceiling(length(gfit$lambda) * 0.5))]
        tryCatch(as.numeric(stats::predict(gfit, newx = X_te_s, s = lam, type = "link")), error = function(e) NULL)
    }

    lp_te <- NULL
    if (grepl("ranger|rfsrc|rsf|forest", eng)) {
        df_tr <- as.data.frame(X_tr_s, check.names = TRUE)
        df_te <- as.data.frame(X_te_s, check.names = TRUE)
        colnames(df_te) <- colnames(df_tr)
        df_tr$.surv_time <- pmax(t_tr, 1e-5)
        df_tr$.surv_status <- s_tr
        rfit <- tryCatch(
            ranger::ranger(survival::Surv(.surv_time, .surv_status) ~ ., data = df_tr, num.trees = 100L, num.threads = 1L),
            error = function(e) NULL
        )
        if (!is.null(rfit)) {
            pr <- tryCatch(stats::predict(rfit, data = df_te), error = function(e) NULL)
            if (!is.null(pr) && !is.null(pr$chf)) {
                lp_te <- as.numeric(rowMeans(pr$chf, na.rm = TRUE))
            }
        }
    } else if (grepl("^coxph$", eng) && ncol(X_tr_s) <= min(10L, nrow(X_tr_s) - 4L)) {
        df_tr <- as.data.frame(X_tr_s, check.names = TRUE)
        df_te <- as.data.frame(X_te_s, check.names = TRUE)
        colnames(df_te) <- colnames(df_tr)
        df_tr$.surv_time <- pmax(t_tr, 1e-5)
        df_tr$.surv_status <- s_tr
        cfit <- tryCatch(
            suppressWarnings(survival::coxph(survival::Surv(.surv_time, .surv_status) ~ ., data = df_tr)),
            error = function(e) NULL
        )
        if (!is.null(cfit)) {
            lp_te <- tryCatch(as.numeric(stats::predict(cfit, newdata = df_te, type = "lp")), error = function(e) NULL)
        }
    }

    if (is.null(lp_te) || length(lp_te) != nrow(X_te_s) || !all(is.finite(lp_te))) {
        a_val <- suppressWarnings(as.numeric(model_spec$alpha)[1L])
        if (!is.finite(a_val)) {
            a_val <- if (grepl("lasso", eng)) 1.0 else if (grepl("elastic|enet", eng)) 0.5 else 0.0
        }
        lp_te <- fit_coxnet_lp(alpha_val = max(0.0, min(1.0, a_val)))
    }
    if (is.null(lp_te) || length(lp_te) != nrow(X_te_s) || !any(is.finite(lp_te))) {
        return(list(CIndex = NA_real_))
    }
    if (stats::sd(lp_te, na.rm = TRUE) <= 1e-12) {
        return(list(CIndex = 0.5))
    }
    c_val <- tryCatch(
        as.numeric(survival::concordance(survival::Surv(t_te, s_te) ~ I(-lp_te))$concordance),
        error = function(e) NA_real_
    )
    list(CIndex = c_val)
}

#' @title Shared summaryStats + structured empiricalDistributions builder
build_empirical_stats_and_distributions <- function(raw_folds_df, metrics_by_model_fn) {
    summary_rows <- list()
    emp_list <- list()
    models_present <- unique(as.character(raw_folds_df$model))

    for (mod in models_present) {
        metrics_to_eval <- metrics_by_model_fn(mod)
        sub_m <- raw_folds_df[raw_folds_df$model == mod, , drop = FALSE]
        by_metric_emp <- list()

        for (mc in metrics_to_eval) {
            if (!(mc %in% names(sub_m))) next
            sub_r <- sub_m[sub_m$labelType == "Real", , drop = FALSE]
            sub_p <- sub_m[sub_m$labelType == "Permuted", , drop = FALSE]
            if (nrow(sub_r) == 0L || nrow(sub_p) == 0L) next

            agg_r <- stats::aggregate(sub_r[[mc]], by = list(iter = sub_r$iter), FUN = function(z) if (any(is.finite(z))) mean(z, na.rm = TRUE) else NA_real_)
            agg_p <- stats::aggregate(sub_p[[mc]], by = list(iter = sub_p$iter), FUN = function(z) if (any(is.finite(z))) mean(z, na.rm = TRUE) else NA_real_)
            merged <- base::merge(agg_r, agg_p, by = "iter", suffixes = c("_real", "_rand"))
            merged <- merged[order(merged$iter), , drop = FALSE]
            r_v <- merged$x_real
            p_v <- merged$x_rand
            ok_pair <- is.finite(r_v) & is.finite(p_v)
            r_ok <- as.numeric(r_v[ok_pair])
            p_ok <- as.numeric(p_v[ok_pair])
            it_ok <- as.integer(merged$iter[ok_pair])
            n_val <- length(r_ok)
            if (n_val < 1L) next

            is_low <- perm_is_lower_better(mc)
            p_paired <- if (is_low) {
                (1.0 + sum(p_ok <= r_ok)) / (n_val + 1.0)
            } else {
                (1.0 + sum(p_ok >= r_ok)) / (n_val + 1.0)
            }
            p_unpaired <- if (is_low) {
                (1.0 + sum(p_ok <= mean(r_ok))) / (n_val + 1.0)
            } else {
                (1.0 + sum(p_ok >= mean(r_ok))) / (n_val + 1.0)
            }

            run_p_paired <- vapply(seq_len(n_val), function(m_i) {
                cnt <- if (is_low) sum(p_ok[seq_len(m_i)] <= r_ok[seq_len(m_i)]) else sum(p_ok[seq_len(m_i)] >= r_ok[seq_len(m_i)])
                (1.0 + cnt) / (m_i + 1.0)
            }, numeric(1L))

            run_p_unpaired <- vapply(seq_len(n_val), function(m_i) {
                mr <- mean(r_ok[seq_len(m_i)])
                cnt <- if (is_low) sum(p_ok[seq_len(m_i)] <= mr) else sum(p_ok[seq_len(m_i)] >= mr)
                (1.0 + cnt) / (m_i + 1.0)
            }, numeric(1L))

            w_p <- if (n_val >= 2L) {
                tryCatch(as.numeric(suppressWarnings(stats::wilcox.test(r_ok, p_ok, paired = TRUE, exact = FALSE))$p.value), error = function(e) 1.0)
            } else {
                1.0
            }
            if (!is.finite(w_p)) w_p <- 1.0

            d_diff <- if (is_low) (p_ok - r_ok) else (r_ok - p_ok)
            cohens_d <- if (n_val >= 2L && stats::sd(d_diff) > 0) mean(d_diff) / stats::sd(d_diff) else 0.0
            sp <- if (n_val >= 2L) sqrt(((n_val - 1L) * stats::var(r_ok) + (n_val - 1L) * stats::var(p_ok)) / max(1L, 2L * n_val - 2L)) else 0.0
            cohens_d_unpaired <- if (is.finite(sp) && sp > 0) {
                (if (is_low) (mean(p_ok) - mean(r_ok)) else (mean(r_ok) - mean(p_ok))) / sp
            } else {
                0.0
            }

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

            by_metric_emp[[mc]] <- list(
                metric = mc,
                lowerIsBetter = is_low,
                nIter = as.integer(n_val),
                iters = unname(as.list(it_ok)),
                realScores = unname(as.list(round(r_ok, 6))),
                nullScores = unname(as.list(round(p_ok, 6))),
                runningPValues = unname(as.list(round(run_p_paired, 6))),
                runningUnpairedPValues = unname(as.list(round(run_p_unpaired, 6))),
                realMean = round(mean(r_ok), 6),
                realSD = if (n_val >= 2L) round(stats::sd(r_ok), 6) else 0.0,
                nullMean = round(mean(p_ok), 6),
                nullSD = if (n_val >= 2L) round(stats::sd(p_ok), 6) else 0.0,
                pPermPaired = round(p_paired, 6),
                pPermUnpaired = round(p_unpaired, 6),
                wilcoxP = round(w_p, 6),
                cohensD = round(cohens_d, 6)
            )
        }

        if (length(by_metric_emp) > 0L) {
            prim_key <- names(by_metric_emp)[1L]
            prim_obj <- by_metric_emp[[prim_key]]
            emp_list[[length(emp_list) + 1L]] <- list(
                model = mod,
                primaryMetric = prim_key,
                lowerIsBetter = prim_obj$lowerIsBetter,
                nIter = prim_obj$nIter,
                iters = prim_obj$iters,
                realScores = prim_obj$realScores,
                nullScores = prim_obj$nullScores,
                runningPValues = prim_obj$runningPValues,
                runningUnpairedPValues = prim_obj$runningUnpairedPValues,
                realMean = prim_obj$realMean,
                realSD = prim_obj$realSD,
                nullMean = prim_obj$nullMean,
                nullSD = prim_obj$nullSD,
                pPermPaired = prim_obj$pPermPaired,
                pPermUnpaired = prim_obj$pPermUnpaired,
                wilcoxP = prim_obj$wilcoxP,
                cohensD = prim_obj$cohensD,
                byMetric = by_metric_emp
            )
        }
    }

    summary_df <- if (length(summary_rows) > 0L) {
        out_s <- do.call(rbind, summary_rows)
        rownames(out_s) <- NULL
        out_s
    } else {
        data.frame()
    }

    list(summaryStats = summary_df, empiricalDistributions = unname(emp_list))
}

build_vip_summary_df <- function(ok_res, feat_names, feature_orig_map = NULL) {
    vip_df <- data.frame(
        feature = character(0), original = character(0),
        vipMean = numeric(0), vipSD = numeric(0), vipMedian = numeric(0), vipIQR = numeric(0),
        pctAbove1 = numeric(0), rank = integer(0), stringsAsFactors = FALSE
    )
    vip_list <- lapply(ok_res, `[[`, "vip")
    vip_list <- vip_list[!vapply(vip_list, is.null, logical(1))]
    if (length(vip_list) > 0L) {
        vip_cum_mat <- do.call(cbind, vip_list)
        rownames(vip_cum_mat) <- feat_names
        vip_mean <- apply(vip_cum_mat, 1L, function(z) if (any(is.finite(z))) mean(z, na.rm = TRUE) else NA_real_)
        vip_sd <- apply(vip_cum_mat, 1L, function(z) if (sum(is.finite(z)) >= 2L) stats::sd(z, na.rm = TRUE) else 0.0)
        vip_med <- apply(vip_cum_mat, 1L, function(z) if (any(is.finite(z))) stats::median(z, na.rm = TRUE) else NA_real_)
        vip_iqr <- apply(vip_cum_mat, 1L, function(z) if (sum(is.finite(z)) >= 2L) stats::IQR(z, na.rm = TRUE) else 0.0)
        pct_gt1 <- apply(vip_cum_mat, 1L, function(z) if (any(is.finite(z))) 100.0 * mean(z[is.finite(z)] > 1.0) else 0.0)
        orig_lbls <- if (!is.null(feature_orig_map)) {
            m <- feature_orig_map[feat_names]
            ifelse(!is.na(m) & nzchar(m), m, feat_names)
        } else {
            feat_names
        }
        vip_df <- data.frame(
            feature = feat_names,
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
    vip_df
}

render_vip_boxplot_or_placeholder <- function(vip_df, include_plsda, cache_key, cache_dir, mode_label = "PLS-DA") {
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
                    title = paste0("Cumulative ", mode_label, " VIP Stability Across Permuted-Control Iterations"),
                    subtitle = "Top features ranked by mean VIPcum (red dashed threshold: VIP = 1.0)",
                    x = NULL, y = "VIPcum Score"
                ) +
                ggplot2::theme_bw(base_size = 11)
            return(perm_save_ggplot_pair(p4, "perm_vip", cache_key, cache_dir, w = 9.5, h = max(5.2, 0.26 * length(top_feats) + 2.2)))
        }
    }
    p4 <- ggplot2::ggplot() +
        ggplot2::annotate("text", x = 0.5, y = 0.5, label = paste0(mode_label, " VIPcum stability plot skipped."), size = 4.5, color = "#475569") +
        ggplot2::theme_void()
    perm_save_ggplot_pair(p4, "perm_vip", cache_key, cache_dir, w = 8, h = 4)
}

#' @title Generate 4 publication SVG + PNG plots for Classification Permutation & Chance Validation
render_perm_chance_plots <- function(raw_folds_df, summary_df, vip_df, cj_curve_df, n_bal, n_test, levels_y, include_plsda, cache_key, cache_dir) {
    plots <- list(
        distributions = NULL, distributions_png = NULL,
        chanceCurve = NULL, chanceCurve_png = NULL,
        stabilityTrace = NULL, stabilityTrace_png = NULL,
        vipStability = NULL, vipStability_png = NULL
    )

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
                title = "Real vs. Permuted Outer-Iteration Performance Distributions",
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
        res1 <- perm_save_ggplot_pair(p1, "perm_dist", cache_key, cache_dir, w = 10.5, h = max(5.5, 3.0 * length(unique(dist_df$model)) + 1.8))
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
    res2 <- perm_save_ggplot_pair(p2, "perm_cj_curve", cache_key, cache_dir, w = 9.5, h = 5.8)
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
        res3 <- perm_save_ggplot_pair(p3, "perm_trace", cache_key, cache_dir, w = 10, h = max(5.2, 2.8 * length(unique(trace_df$model)) + 1.5))
        plots$stabilityTrace <- res3$svg
        plots$stabilityTrace_png <- res3$png
    }

    res4 <- render_vip_boxplot_or_placeholder(vip_df, include_plsda, cache_key, cache_dir, mode_label = "PLS-DA")
    plots$vipStability <- res4$svg
    plots$vipStability_png <- res4$png
    plots
}

#' @title Publication plots for Regression Real vs. Permuted-y Validation
render_perm_regression_plots <- function(raw_folds_df, summary_df, emp_list, vip_df, include_plsda, cache_key, cache_dir) {
    plots <- list(
        distributions = NULL, distributions_png = NULL,
        chanceCurve = NULL, chanceCurve_png = NULL,
        stabilityTrace = NULL, stabilityTrace_png = NULL,
        vipStability = NULL, vipStability_png = NULL
    )

    metric_cols <- c("Rsquared", "RMSE", "MAE")
    long_list <- list()
    for (mc in metric_cols) {
        if (!(mc %in% names(raw_folds_df))) next
        agg <- stats::aggregate(raw_folds_df[[mc]], by = list(model = raw_folds_df$model, iter = raw_folds_df$iter, labelType = raw_folds_df$labelType), FUN = function(z) if (any(is.finite(z))) mean(z, na.rm = TRUE) else NA_real_)
        names(agg)[4] <- "value"
        agg$metric <- mc
        long_list[[length(long_list) + 1L]] <- agg
    }
    dist_df <- do.call(rbind, long_list)
    dist_df <- dist_df[is.finite(dist_df$value), , drop = FALSE]

    if (nrow(dist_df) > 0L) {
        dist_df$labelType <- factor(dist_df$labelType, levels = c("Real", "Permuted"))
        dist_df$metric <- factor(dist_df$metric, levels = metric_cols)
        sub_txt <- sprintf("Outer iterations = %d | Models: %s", length(unique(dist_df$iter)), paste(unique(dist_df$model), collapse = ", "))

        p1 <- ggplot2::ggplot(dist_df, ggplot2::aes(x = labelType, y = value, fill = labelType)) +
            ggplot2::geom_violin(alpha = 0.28, trim = FALSE, color = NA) +
            ggplot2::geom_boxplot(width = 0.26, outlier.shape = NA, alpha = 0.78) +
            ggplot2::geom_jitter(ggplot2::aes(color = labelType), width = 0.12, size = 1.2, alpha = 0.45) +
            ggplot2::facet_grid(metric ~ model, scales = "free_y") +
            ggplot2::scale_fill_manual(values = c(Real = "#2563eb", Permuted = "#dc2626")) +
            ggplot2::scale_color_manual(values = c(Real = "#1d4ed8", Permuted = "#b91c1c")) +
            ggplot2::labs(
                title = "Regression Real vs. Permuted-y Cross-Validation Distributions",
                subtitle = sub_txt,
                x = NULL, y = "Cross-Validated Metric (R^2 higher better | RMSE & MAE lower better)",
                fill = "Target Vector", color = "Target Vector"
            ) +
            ggplot2::theme_bw(base_size = 11) +
            ggplot2::theme(legend.position = "bottom", strip.text = ggplot2::element_text(face = "bold"))
        res1 <- perm_save_ggplot_pair(p1, "perm_reg_dist", cache_key, cache_dir, w = 10.2, h = 7.2)
        plots$distributions <- res1$svg
        plots$distributions_png <- res1$png
    }

    # Running paired permutation p-value convergence curve
    conv_rows <- list()
    for (emp in emp_list) {
        iters_v <- as.integer(unlist(emp$iters))
        pvals_v <- as.numeric(unlist(emp$runningPValues))
        if (length(iters_v) > 0L && length(iters_v) == length(pvals_v)) {
            conv_rows[[length(conv_rows) + 1L]] <- data.frame(
                model = emp$model,
                iter = iters_v,
                pVal = pvals_v,
                stringsAsFactors = FALSE
            )
        }
    }
    if (length(conv_rows) > 0L) {
        conv_df <- do.call(rbind, conv_rows)
        p2 <- ggplot2::ggplot(conv_df, ggplot2::aes(x = iter, y = pVal, color = model)) +
            ggplot2::geom_line(linewidth = 1.05) +
            ggplot2::geom_hline(yintercept = 0.05, linetype = "dashed", color = "#d97706", linewidth = 0.8) +
            ggplot2::geom_hline(yintercept = 0.01, linetype = "dotted", color = "#dc2626", linewidth = 0.8) +
            ggplot2::coord_cartesian(ylim = c(0, 1.02)) +
            ggplot2::labs(
                title = "Empirical Paired Permutation p-Value Convergence Trace",
                subtitle = "Dashed orange line: alpha = 0.05 | Dotted red line: alpha = 0.01",
                x = "Cumulative Permutations (1..M)", y = "Running Paired Permutation p-Value", color = "Model"
            ) +
            ggplot2::theme_bw(base_size = 11) +
            ggplot2::theme(legend.position = "bottom")
        res2 <- perm_save_ggplot_pair(p2, "perm_reg_pconv", cache_key, cache_dir, w = 9.5, h = 5.6)
        plots$chanceCurve <- res2$svg
        plots$chanceCurve_png <- res2$png
    }

    # Stability trace on R^2
    trace_df <- stats::aggregate(raw_folds_df$Rsquared, by = list(model = raw_folds_df$model, iter = raw_folds_df$iter, labelType = raw_folds_df$labelType), FUN = function(z) if (any(is.finite(z))) mean(z, na.rm = TRUE) else NA_real_)
    names(trace_df)[4] <- "Rsquared"
    trace_df <- trace_df[is.finite(trace_df$Rsquared), , drop = FALSE]
    if (nrow(trace_df) > 0L) {
        trace_df$labelType <- factor(trace_df$labelType, levels = c("Real", "Permuted"))
        p3 <- ggplot2::ggplot(trace_df, ggplot2::aes(x = iter, y = Rsquared, color = labelType)) +
            ggplot2::geom_line(linewidth = 0.8, alpha = 0.85) +
            ggplot2::geom_point(size = 1.3, alpha = 0.7) +
            ggplot2::facet_wrap(~model, ncol = 1L) +
            ggplot2::scale_color_manual(values = c(Real = "#2563eb", Permuted = "#dc2626")) +
            ggplot2::labs(
                title = "Paired Outer-Iteration R^2 Stability Trace (Real vs. Permuted-y)",
                subtitle = "Per-iteration mean cross-validated R^2 across repeated outer CV splits",
                x = "Outer Iteration (k)", y = "Mean CV R^2", color = "Target Vector"
            ) +
            ggplot2::theme_bw(base_size = 11) +
            ggplot2::theme(legend.position = "bottom", strip.text = ggplot2::element_text(face = "bold"))
        res3 <- perm_save_ggplot_pair(p3, "perm_reg_trace", cache_key, cache_dir, w = 10, h = max(5.2, 2.6 * length(unique(trace_df$model)) + 1.5))
        plots$stabilityTrace <- res3$svg
        plots$stabilityTrace_png <- res3$png
    }

    if (isTRUE(include_plsda) && !is.null(vip_df) && nrow(vip_df) > 0L) {
        res4 <- render_vip_boxplot_or_placeholder(vip_df, TRUE, cache_key, cache_dir, mode_label = "PLS-R")
        plots$vipStability <- res4$svg
        plots$vipStability_png <- res4$png
    }
    plots
}

#' @title Publication plots for Survival Real vs. Permuted-(time, status) Concordance Validation
render_perm_survival_plots <- function(raw_folds_df, summary_df, emp_list, cache_key, cache_dir) {
    plots <- list(
        distributions = NULL, distributions_png = NULL,
        chanceCurve = NULL, chanceCurve_png = NULL,
        stabilityTrace = NULL, stabilityTrace_png = NULL,
        vipStability = NULL, vipStability_png = NULL
    )

    agg <- stats::aggregate(raw_folds_df$CIndex, by = list(model = raw_folds_df$model, iter = raw_folds_df$iter, labelType = raw_folds_df$labelType), FUN = function(z) if (any(is.finite(z))) mean(z, na.rm = TRUE) else NA_real_)
    names(agg)[4] <- "CIndex"
    dist_df <- agg[is.finite(agg$CIndex), , drop = FALSE]

    if (nrow(dist_df) > 0L) {
        dist_df$labelType <- factor(dist_df$labelType, levels = c("Real", "Permuted"))
        ann_df <- summary_df[summary_df$metric == "CIndex", , drop = FALSE]
        if (nrow(ann_df) > 0L) {
            ann_df$label <- sprintf("p=%.3g | d=%.2f", ann_df$pPermPaired, ann_df$cohensD)
        }
        p1 <- ggplot2::ggplot(dist_df, ggplot2::aes(x = labelType, y = CIndex, fill = labelType)) +
            ggplot2::geom_violin(alpha = 0.28, trim = FALSE, color = NA) +
            ggplot2::geom_boxplot(width = 0.25, outlier.shape = NA, alpha = 0.78) +
            ggplot2::geom_jitter(ggplot2::aes(color = labelType), width = 0.12, size = 1.3, alpha = 0.48) +
            ggplot2::geom_hline(yintercept = 0.5, linetype = "dashed", color = "#64748b", linewidth = 0.7) +
            ggplot2::facet_wrap(~model, nrow = 1L) +
            ggplot2::scale_fill_manual(values = c(Real = "#2563eb", Permuted = "#dc2626")) +
            ggplot2::scale_color_manual(values = c(Real = "#1d4ed8", Permuted = "#b91c1c")) +
            ggplot2::coord_cartesian(ylim = c(0.15, 1.06)) +
            ggplot2::labs(
                title = "Survival Concordance Real vs. Permuted-(Time, Event) Distributions",
                subtitle = sprintf("Outer iterations = %d | Dashed line marks C-index = 0.50 random concordance", length(unique(dist_df$iter))),
                x = NULL, y = "Cross-Validated Harrell C-index", fill = "Survival Labels", color = "Survival Labels"
            ) +
            ggplot2::theme_bw(base_size = 11) +
            ggplot2::theme(legend.position = "bottom", strip.text = ggplot2::element_text(face = "bold"))
        if (nrow(ann_df) > 0L) {
            p1 <- p1 + ggplot2::geom_text(
                data = ann_df,
                ggplot2::aes(x = 1.5, y = 1.02, label = label),
                inherit.aes = FALSE, size = 3.1, color = "#0f172a", fontface = "bold"
            )
        }
        res1 <- perm_save_ggplot_pair(p1, "perm_surv_dist", cache_key, cache_dir, w = 9.8, h = 5.8)
        plots$distributions <- res1$svg
        plots$distributions_png <- res1$png

        p3 <- ggplot2::ggplot(dist_df, ggplot2::aes(x = iter, y = CIndex, color = labelType)) +
            ggplot2::geom_line(linewidth = 0.8, alpha = 0.85) +
            ggplot2::geom_point(size = 1.3, alpha = 0.7) +
            ggplot2::geom_hline(yintercept = 0.5, linetype = "dashed", color = "#64748b") +
            ggplot2::facet_wrap(~model, ncol = 1L) +
            ggplot2::scale_color_manual(values = c(Real = "#2563eb", Permuted = "#dc2626")) +
            ggplot2::coord_cartesian(ylim = c(0.15, 1.02)) +
            ggplot2::labs(
                title = "Paired Outer-Iteration Harrell C-index Stability Trace",
                subtitle = "Per-iteration mean cross-validated C-index across repeated outer CV splits",
                x = "Outer Iteration (k)", y = "Mean CV Harrell C-index", color = "Survival Labels"
            ) +
            ggplot2::theme_bw(base_size = 11) +
            ggplot2::theme(legend.position = "bottom", strip.text = ggplot2::element_text(face = "bold"))
        res3 <- perm_save_ggplot_pair(p3, "perm_surv_trace", cache_key, cache_dir, w = 10, h = max(5.2, 2.6 * length(unique(dist_df$model)) + 1.5))
        plots$stabilityTrace <- res3$svg
        plots$stabilityTrace_png <- res3$png
    }

    conv_rows <- list()
    for (emp in emp_list) {
        iters_v <- as.integer(unlist(emp$iters))
        pvals_v <- as.numeric(unlist(emp$runningPValues))
        if (length(iters_v) > 0L && length(iters_v) == length(pvals_v)) {
            conv_rows[[length(conv_rows) + 1L]] <- data.frame(
                model = emp$model,
                iter = iters_v,
                pVal = pvals_v,
                stringsAsFactors = FALSE
            )
        }
    }
    if (length(conv_rows) > 0L) {
        conv_df <- do.call(rbind, conv_rows)
        p2 <- ggplot2::ggplot(conv_df, ggplot2::aes(x = iter, y = pVal, color = model)) +
            ggplot2::geom_line(linewidth = 1.05) +
            ggplot2::geom_hline(yintercept = 0.05, linetype = "dashed", color = "#d97706", linewidth = 0.8) +
            ggplot2::geom_hline(yintercept = 0.01, linetype = "dotted", color = "#dc2626", linewidth = 0.8) +
            ggplot2::coord_cartesian(ylim = c(0, 1.02)) +
            ggplot2::labs(
                title = "Empirical Paired Permutation p-Value Convergence Trace",
                subtitle = "Dashed orange line: alpha = 0.05 | Dotted red line: alpha = 0.01",
                x = "Cumulative Permutations (1..M)", y = "Running Paired Permutation p-Value", color = "Model"
            ) +
            ggplot2::theme_bw(base_size = 11) +
            ggplot2::theme(legend.position = "bottom")
        res2 <- perm_save_ggplot_pair(p2, "perm_surv_pconv", cache_key, cache_dir, w = 9.5, h = 5.6)
        plots$chanceCurve <- res2$svg
        plots$chanceCurve_png <- res2$png
    }

    plots
}

#' @title Core fcab084 Parallel Multi-Family Permutation & Chance Validation Engine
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
    write_artifacts = TRUE,
    outcome_mode = "classification",
    outcome_display = NULL,
    time_col = NULL,
    time_display = NULL
) {
    warnings_vec <- character(0)
    outcome_mode <- tolower(trimws(as.character(outcome_mode %||% "classification")[1L]))
    if (!(outcome_mode %in% c("classification", "regression", "survival"))) {
        outcome_mode <- "classification"
    }
    outcome_display <- trimws(as.character(outcome_display %||% outcome_col)[1L])
    if (!nzchar(outcome_display)) outcome_display <- outcome_col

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

    max_c <- suppressWarnings(as.integer(Sys.getenv("PANDORA_MAX_CORES", "6"))[1])
    if (is.na(max_c) || max_c < 1L) max_c <- 6L
    avail_c <- suppressWarnings(parallel::detectCores(logical = FALSE))
    if (is.na(avail_c) || avail_c < 1L) avail_c <- 1L
    cpu_cores <- max(1L, min(max_c, avail_c, iter2))

    cache_dir <- perm_resolve_cache_dir()

    ## ========================================================================
    ## BRANCH A: REGRESSION MODE (Real vs. Permuted-y R^2 & RMSE)
    ## ========================================================================
    if (identical(outcome_mode, "regression")) {
        y_num <- suppressWarnings(as.numeric(as.character(data_df[[outcome_col]])))
        valid_rows <- is.finite(y_num)
        if (!all(valid_rows)) {
            X_mat <- X_mat[valid_rows, , drop = FALSE]
            y_num <- y_num[valid_rows]
            if (!is.null(group_vec)) group_vec <- group_vec[valid_rows]
        }
        n_total <- nrow(X_mat)
        if (n_total < 6L || stats::sd(y_num) <= 1e-12) {
            stop("Regression permutation validation requires at least 6 samples with non-zero outcome variance.")
        }

        use_group <- FALSE
        if (!is.null(group_vec) && length(group_vec) == n_total) {
            g_chr <- as.character(group_vec)
            na_g <- is.na(g_chr) | !nzchar(trimws(g_chr))
            if (any(na_g)) g_chr[na_g] <- paste0("__ungrouped_", seq_len(sum(na_g)))
            if (length(unique(g_chr)) >= 4L) {
                use_group <- TRUE
                group_vec <- g_chr
            }
        }

        if (length(caret_specs) == 0L && !isTRUE(include_plsda)) {
            caret_specs <- list(list(modelID = 0L, method = "glmnet", label = "Ridge (glmnet)", bestTune = NULL, library = "glmnet"))
        }
        if (length(caret_specs) > 0L) {
            for (ms in caret_specs) {
                for (pkg in (ms$library %||% character(0))) {
                    if (!identical(pkg, "pls")) {
                        suppressPackageStartupMessages(requireNamespace(pkg, quietly = TRUE))
                    }
                }
            }
        }

        run_reg_iter <- function(k) {
            set.seed(seed + as.integer(k))
            if (use_group) {
                u_g <- unique(group_vec)
                perm_g <- sample(u_g, length(u_g), replace = FALSE)
                y_rand <- numeric(n_total)
                if (identical(perm_mode, "uniform_rand")) {
                    y_rand <- stats::rnorm(n_total, mean = mean(y_num), sd = stats::sd(y_num))
                } else {
                    g_means <- vapply(u_g, function(g) mean(y_num[group_vec == g]), numeric(1L))
                    names(g_means) <- perm_g
                    for (gi in seq_along(u_g)) {
                        idx_g <- which(group_vec == u_g[gi])
                        y_rand[idx_g] <- y_num[idx_g] - mean(y_num[idx_g]) + g_means[[u_g[gi]]]
                    }
                }
                k_eff <- max(2L, min(iter, length(u_g)))
                gkf <- caret::groupKFold(group = group_vec, k = k_eff)
                val_folds <- lapply(gkf, function(tr_i) setdiff(seq_len(n_total), tr_i))
            } else {
                y_rand <- if (identical(perm_mode, "uniform_rand")) {
                    stats::rnorm(n_total, mean = mean(y_num), sd = stats::sd(y_num))
                } else {
                    sample(y_num, n_total, replace = FALSE)
                }
                k_eff <- max(2L, min(iter, floor(n_total / 2L)))
                val_folds <- caret::createFolds(y_num, k = k_eff, list = TRUE, returnTrain = FALSE)
            }

            fold_rows <- list()
            vip_mat <- if (isTRUE(include_plsda)) matrix(NA_real_, nrow = ncol(X_mat), ncol = length(val_folds), dimnames = list(colnames(X_mat), NULL)) else NULL

            for (f_i in seq_along(val_folds)) {
                te_idx <- val_folds[[f_i]]
                tr_idx <- setdiff(seq_len(n_total), te_idx)
                if (length(tr_idx) < 4L || length(te_idx) < 2L) next

                X_tr <- X_mat[tr_idx, , drop = FALSE]
                X_te <- X_mat[te_idx, , drop = FALSE]
                y_tr <- y_num[tr_idx]
                y_te <- y_num[te_idx]
                y_tr_r <- y_rand[tr_idx]
                y_te_r <- y_rand[te_idx]

                if (isTRUE(include_plsda)) {
                    pr_real <- run_plsr_regression_fold(X_tr, y_tr, X_te, y_te, ncomp = ncomp, scale_mode = scale_mode)
                    pr_rand <- run_plsr_regression_fold(X_tr, y_tr_r, X_te, y_te_r, ncomp = ncomp, scale_mode = scale_mode)
                    vip_mat[, f_i] <- pr_real$vip
                    fold_rows[[length(fold_rows) + 1L]] <- data.frame(
                        iter = k, fold = f_i, model = "PLS-R", labelType = "Real",
                        Rsquared = pr_real$Rsquared, RMSE = pr_real$RMSE, MAE = pr_real$MAE, Q2 = pr_real$Q2,
                        stringsAsFactors = FALSE
                    )
                    fold_rows[[length(fold_rows) + 1L]] <- data.frame(
                        iter = k, fold = f_i, model = "PLS-R", labelType = "Permuted",
                        Rsquared = pr_rand$Rsquared, RMSE = pr_rand$RMSE, MAE = pr_rand$MAE, Q2 = pr_rand$Q2,
                        stringsAsFactors = FALSE
                    )
                }

                for (ms in caret_specs) {
                    m_lbl <- ms$label %||% ms$method
                    cr_real <- run_regression_model_fold(X_tr, y_tr, X_te, y_te, ms, scale_mode = scale_mode)
                    cr_rand <- run_regression_model_fold(X_tr, y_tr_r, X_te, y_te_r, ms, scale_mode = scale_mode)
                    fold_rows[[length(fold_rows) + 1L]] <- data.frame(
                        iter = k, fold = f_i, model = m_lbl, labelType = "Real",
                        Rsquared = cr_real$Rsquared, RMSE = cr_real$RMSE, MAE = cr_real$MAE, Q2 = NA_real_,
                        stringsAsFactors = FALSE
                    )
                    fold_rows[[length(fold_rows) + 1L]] <- data.frame(
                        iter = k, fold = f_i, model = m_lbl, labelType = "Permuted",
                        Rsquared = cr_rand$Rsquared, RMSE = cr_rand$RMSE, MAE = cr_rand$MAE, Q2 = NA_real_,
                        stringsAsFactors = FALSE
                    )
                }
            }

            vip_cum_k <- if (!is.null(vip_mat)) {
                apply(vip_mat, 1L, function(v) if (any(is.finite(v))) mean(v, na.rm = TRUE) else NA_real_)
            } else {
                NULL
            }
            list(folds = do.call(rbind, fold_rows), vip = vip_cum_k)
        }

        raw_res <- if (cpu_cores > 1L) {
            parallel::mclapply(seq_len(iter2), run_reg_iter, mc.cores = cpu_cores, mc.set.seed = FALSE)
        } else {
            lapply(seq_len(iter2), run_reg_iter)
        }
        ok_mask <- vapply(raw_res, function(el) is.list(el) && !inherits(el, "try-error") && !is.null(el$folds) && nrow(el$folds) > 0L, logical(1))
        if (!any(ok_mask)) stop("All regression permutation iterations failed without producing fold metrics.")
        if (sum(!ok_mask) > 0L) warnings_vec <- c(warnings_vec, sprintf("%d of %d outer iterations failed and were excluded.", sum(!ok_mask), iter2))
        ok_res <- raw_res[ok_mask]
        raw_folds_df <- do.call(rbind, lapply(ok_res, `[[`, "folds"))
        rownames(raw_folds_df) <- NULL

        emp_built <- build_empirical_stats_and_distributions(raw_folds_df, function(mod) {
            if (identical(mod, "PLS-R")) c("Rsquared", "RMSE", "MAE", "Q2") else c("Rsquared", "RMSE", "MAE")
        })
        vip_df <- if (isTRUE(include_plsda)) build_vip_summary_df(ok_res, colnames(X_mat), feature_orig_map) else data.frame()

        if (is.null(cache_key) || !nzchar(cache_key)) {
            cache_key <- digest::digest(list(rid = resample_id, mode = "regression", iter = iter, iter2 = iter2, seed = seed, n = n_total), algo = "md5")
        }
        raw_csv_hash <- paste0("perm_raw_folds_", cache_key)
        raw_csv_path <- file.path(cache_dir, paste0(raw_csv_hash, ".csv"))
        vip_csv_hash <- if (nrow(vip_df) > 0L) paste0("perm_vipcum_", cache_key) else ""
        vip_csv_path <- if (nzchar(vip_csv_hash)) file.path(cache_dir, paste0(vip_csv_hash, ".csv")) else ""

        plots <- list()
        if (isTRUE(write_artifacts)) {
            perm_atomic_write_csv(raw_folds_df, raw_csv_path)
            if (nzchar(vip_csv_path)) {
                vip_export_df <- vip_df
                attr(vip_export_df, "vip_cum_mat") <- NULL
                perm_atomic_write_csv(vip_export_df, vip_csv_path)
            }
            plots <- render_perm_regression_plots(
                raw_folds_df = raw_folds_df,
                summary_df = emp_built$summaryStats,
                emp_list = emp_built$empiricalDistributions,
                vip_df = vip_df,
                include_plsda = include_plsda,
                cache_key = cache_key,
                cache_dir = cache_dir
            )
        }
        attr(vip_df, "vip_cum_mat") <- NULL

        return(list(
            resampleID = as.integer(resample_id),
            outcomeMode = "regression",
            outcomeColumn = outcome_col,
            outcomeDisplay = outcome_display,
            outcomeClasses = list(),
            nTotal = as.integer(n_total),
            nBalanced = as.integer(n_total),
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
            chanceThresholds = NULL,
            summaryStats = emp_built$summaryStats,
            empiricalDistributions = emp_built$empiricalDistributions,
            vipSummary = vip_df,
            plots = plots,
            rawFoldsCsvHash = raw_csv_hash,
            vipCumCsvHash = if (nzchar(vip_csv_hash)) vip_csv_hash else NULL,
            warnings = I(as.character(warnings_vec))
        ))
    }

    ## ========================================================================
    ## BRANCH B: SURVIVAL MODE (Real vs. Permuted-(time, status) Harrell C-Index)
    ## ========================================================================
    if (identical(outcome_mode, "survival")) {
        if (is.null(time_col) || !nzchar(time_col) || !(time_col %in% names(data_df))) {
            stop("Survival time column is required for survival permutation validation.")
        }
        t_raw <- suppressWarnings(as.numeric(as.character(data_df[[time_col]])))
        s_raw <- suppressWarnings(as.numeric(as.character(data_df[[outcome_col]])))
        s_fin <- s_raw[is.finite(s_raw)]
        s_norm <- if (length(s_fin) > 0L && all(s_fin %in% c(1, 2)) && !any(s_fin == 0)) {
            as.integer(s_raw - 1L)
        } else {
            as.integer(ifelse(s_raw > 0, 1L, 0L))
        }
        valid_rows <- is.finite(t_raw) & t_raw >= 0 & !is.na(s_norm) & (s_norm %in% c(0L, 1L))
        if (!all(valid_rows)) {
            X_mat <- X_mat[valid_rows, , drop = FALSE]
            t_raw <- t_raw[valid_rows]
            s_norm <- s_norm[valid_rows]
            if (!is.null(group_vec)) group_vec <- group_vec[valid_rows]
        }
        n_total <- nrow(X_mat)
        n_events <- sum(s_norm == 1L)
        if (n_total < 6L || n_events < 3L) {
            stop("Survival permutation validation requires at least 6 samples and 3 observed events.")
        }
        t_vec <- pmax(t_raw, 1e-5)

        if (length(caret_specs) == 0L) {
            caret_specs <- list(list(modelID = 0L, method = "coxnet", engine = "coxnet", alpha = 0.0, label = "Ridge Cox (coxnet)", library = c("survival", "glmnet")))
        }
        suppressPackageStartupMessages(requireNamespace("survival", quietly = TRUE))
        suppressPackageStartupMessages(requireNamespace("glmnet", quietly = TRUE))

        # Donor/group-disjoint survival folding when >= 3 unique non-NA groups match row count
        g_raw_surv <- if (!is.null(group_vec) && length(group_vec) == nrow(X_mat)) {
            gc <- trimws(as.character(group_vec))
            gc[!nzchar(gc)] <- NA_character_
            gc
        } else {
            NULL
        }
        u_non_na_g_surv <- if (!is.null(g_raw_surv)) unique(g_raw_surv[!is.na(g_raw_surv)]) else character(0)
        use_group_surv <- isTRUE(!is.null(g_raw_surv) && length(u_non_na_g_surv) >= 3L)
        g_eff_surv <- NULL
        u_all_g_surv <- character(0)
        donor_const_surv <- FALSE
        if (use_group_surv) {
            g_eff_surv <- g_raw_surv
            na_mask_g <- is.na(g_eff_surv)
            if (any(na_mask_g)) {
                g_eff_surv[na_mask_g] <- paste0("__ungrouped_", seq_len(sum(na_mask_g)))
            }
            u_all_g_surv <- unique(g_eff_surv)
            donor_const_surv <- all(vapply(u_all_g_surv, function(g) {
                ig <- which(g_eff_surv == g)
                length(unique(t_vec[ig])) == 1L && length(unique(s_norm[ig])) == 1L
            }, logical(1)))
        }
        has_pandora_group_folds <- exists("pandoraGroupFolds", mode = "function")

        run_surv_iter <- function(k) {
            set.seed(seed + as.integer(k))
            is_unif <- identical(perm_mode, "uniform_rand")

            if (use_group_surv) {
                if (donor_const_surv) {
                    perm_g <- sample(u_all_g_surv, length(u_all_g_surv), replace = FALSE)
                    rep_idx <- match(perm_g, g_eff_surv)
                    g_pos <- match(g_eff_surv, u_all_g_surv)
                    t_rand <- t_vec[rep_idx[g_pos]]
                    s_rand <- s_norm[rep_idx[g_pos]]
                } else {
                    perm_idx <- sample.int(n_total, replace = FALSE)
                    t_rand <- t_vec[perm_idx]
                    s_rand <- s_norm[perm_idx]
                }
                k_eff <- max(2L, min(iter, length(u_all_g_surv), n_events))
                ord_k <- sample.int(n_total, replace = FALSE)
                g_ord <- g_eff_surv[ord_k]
                y_ev_ord <- factor(s_norm[ord_k], levels = c(0L, 1L))
                gkf <- if (has_pandora_group_folds) {
                    tryCatch(
                        pandoraGroupFolds(group = g_ord, y = y_ev_ord, k = k_eff, repeats = 1L),
                        error = function(e) caret::groupKFold(group = g_ord, k = k_eff)
                    )
                } else {
                    caret::groupKFold(group = g_ord, k = k_eff)
                }
                # Restore per-iteration RNG independence since pandoraGroupFolds seeds internally
                set.seed(seed + as.integer(k) * 997L + 17L)
                val_folds <- lapply(gkf, function(tr_i) {
                    tr_orig <- ord_k[tr_i]
                    setdiff(seq_len(n_total), tr_orig)
                })
                val_folds <- val_folds[vapply(val_folds, length, integer(1)) >= 2L]
            } else {
                perm_idx <- sample.int(n_total, replace = FALSE)
                t_rand <- t_vec[perm_idx]
                s_rand <- s_norm[perm_idx]
                k_eff <- max(2L, min(iter, n_events))
                val_folds <- caret::createFolds(factor(s_norm, levels = c(0L, 1L)), k = k_eff, list = TRUE, returnTrain = FALSE)
            }

            fold_rows <- list()
            for (f_i in seq_along(val_folds)) {
                te_idx <- val_folds[[f_i]]
                tr_idx <- setdiff(seq_len(n_total), te_idx)
                if (length(tr_idx) < 4L || length(te_idx) < 2L) next

                X_tr <- X_mat[tr_idx, , drop = FALSE]
                X_te <- X_mat[te_idx, , drop = FALSE]
                for (ms in caret_specs) {
                    m_lbl <- ms$label %||% ms$method
                    sv_real <- run_survival_model_fold(X_tr, t_vec[tr_idx], s_norm[tr_idx], X_te, t_vec[te_idx], s_norm[te_idx], ms, scale_mode = scale_mode, uniform_null = FALSE)
                    sv_rand <- if (is_unif) {
                        run_survival_model_fold(X_tr, t_vec[tr_idx], s_norm[tr_idx], X_te, t_vec[te_idx], s_norm[te_idx], ms, scale_mode = scale_mode, uniform_null = TRUE)
                    } else {
                        run_survival_model_fold(X_tr, t_rand[tr_idx], s_rand[tr_idx], X_te, t_rand[te_idx], s_rand[te_idx], ms, scale_mode = scale_mode, uniform_null = FALSE)
                    }
                    fold_rows[[length(fold_rows) + 1L]] <- data.frame(
                        iter = k, fold = f_i, model = m_lbl, labelType = "Real",
                        CIndex = sv_real$CIndex, stringsAsFactors = FALSE
                    )
                    fold_rows[[length(fold_rows) + 1L]] <- data.frame(
                        iter = k, fold = f_i, model = m_lbl, labelType = "Permuted",
                        CIndex = sv_rand$CIndex, stringsAsFactors = FALSE
                    )
                }
            }
            list(folds = do.call(rbind, fold_rows), vip = NULL)
        }

        raw_res <- if (cpu_cores > 1L) {
            parallel::mclapply(seq_len(iter2), run_surv_iter, mc.cores = cpu_cores, mc.set.seed = FALSE)
        } else {
            lapply(seq_len(iter2), run_surv_iter)
        }
        ok_mask <- vapply(raw_res, function(el) is.list(el) && !inherits(el, "try-error") && !is.null(el$folds) && nrow(el$folds) > 0L, logical(1))
        if (!any(ok_mask)) stop("All survival permutation iterations failed without producing fold metrics.")
        if (sum(!ok_mask) > 0L) warnings_vec <- c(warnings_vec, sprintf("%d of %d outer iterations failed and were excluded.", sum(!ok_mask), iter2))
        ok_res <- raw_res[ok_mask]
        raw_folds_df <- do.call(rbind, lapply(ok_res, `[[`, "folds"))
        rownames(raw_folds_df) <- NULL

        emp_built <- build_empirical_stats_and_distributions(raw_folds_df, function(mod) c("CIndex"))

        if (is.null(cache_key) || !nzchar(cache_key)) {
            cache_key <- digest::digest(list(rid = resample_id, mode = "survival", iter = iter, iter2 = iter2, seed = seed, n = n_total), algo = "md5")
        }
        raw_csv_hash <- paste0("perm_raw_folds_", cache_key)
        raw_csv_path <- file.path(cache_dir, paste0(raw_csv_hash, ".csv"))

        plots <- list()
        if (isTRUE(write_artifacts)) {
            perm_atomic_write_csv(raw_folds_df, raw_csv_path)
            plots <- render_perm_survival_plots(
                raw_folds_df = raw_folds_df,
                summary_df = emp_built$summaryStats,
                emp_list = emp_built$empiricalDistributions,
                cache_key = cache_key,
                cache_dir = cache_dir
            )
        }

        td_clean <- trimws(as.character(time_display %||% time_col)[1L])
        disp_full <- if (nzchar(td_clean)) paste0(outcome_display, " (Time: ", td_clean, ")") else outcome_display

        return(list(
            resampleID = as.integer(resample_id),
            outcomeMode = "survival",
            outcomeColumn = outcome_col,
            outcomeDisplay = disp_full,
            timeColumn = time_col,
            timeDisplay = td_clean,
            outcomeClasses = list(),
            nTotal = as.integer(n_total),
            nEvents = as.integer(n_events),
            nBalanced = as.integer(n_total),
            nTest = if (is.finite(n_test)) as.integer(n_test) else NULL,
            params = list(
                iter = as.integer(iter),
                iter2 = as.integer(iter2),
                permMode = perm_mode,
                scaleMode = scale_mode,
                ncomp = as.integer(ncomp),
                includePlsda = FALSE,
                seed = as.integer(seed),
                groupBlocked = isTRUE(use_group_surv)
            ),
            chanceThresholds = list(theoreticalChance = 0.5),
            summaryStats = emp_built$summaryStats,
            empiricalDistributions = emp_built$empiricalDistributions,
            vipSummary = data.frame(),
            plots = plots,
            rawFoldsCsvHash = raw_csv_hash,
            vipCumCsvHash = NULL,
            warnings = I(as.character(warnings_vec))
        ))
    }

    ## ========================================================================
    ## BRANCH C: CLASSIFICATION MODE (100% existing behavior + empiricalDistributions + outcomeDisplay)
    ## ========================================================================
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

    emp_built <- build_empirical_stats_and_distributions(raw_folds_df, function(mod) {
        if (identical(mod, "PLS-DA")) c("Accuracy", "Sensitivity", "Specificity", "AUROC", "R2Y", "Q2") else c("Accuracy", "Sensitivity", "Specificity", "AUROC")
    })
    summary_df <- emp_built$summaryStats

    vip_df <- if (isTRUE(include_plsda)) build_vip_summary_df(ok_res, colnames(X_mat), feature_orig_map) else data.frame(
        feature = character(0), original = character(0),
        vipMean = numeric(0), vipSD = numeric(0), vipMedian = numeric(0), vipIQR = numeric(0),
        pctAbove1 = numeric(0), rank = integer(0), stringsAsFactors = FALSE
    )

    nir_full <- max(as.numeric(cls_counts)) / n_total
    primary_acc_row <- summary_df[summary_df$metric == "Accuracy", , drop = FALSE]
    obs_acc_bal <- if (nrow(primary_acc_row) > 0L) primary_acc_row$realMean[1L] else NA_real_

    cj_bal <- compute_cj_thresholds(n_balanced, length(levels_y), nir = 1.0 / length(levels_y), observed_acc = obs_acc_bal)
    cj_test <- if (is.finite(n_test) && n_test >= 2L) compute_cj_thresholds(n_test, length(levels_y), nir = nir_full) else NULL
    cj_curve_df <- build_cj_curve(max(n_balanced, n_total), length(levels_y), nir = nir_full)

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
        outcomeMode = "classification",
        outcomeColumn = outcome_col,
        outcomeDisplay = outcome_display,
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
        empiricalDistributions = emp_built$empiricalDistributions,
        vipSummary = vip_df,
        plots = plots,
        rawFoldsCsvHash = raw_csv_hash,
        vipCumCsvHash = if (nrow(vip_df) > 0L) vip_csv_hash else NULL,
        warnings = I(as.character(warnings_vec))
    )
}
