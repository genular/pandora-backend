# Pure base-R strictly train-only Empirical-Bayes location-scale ComBat
# (Johnson, Li & Rabinovic, Biostatistics 2007, 8(1):118-127), additive batch
# mean-centering, and ridge-stabilized OLS covariate residualization.
#
# Zero Bioconductor/external dependencies; zero formula parsing of user headers;
# zero raw training rows or outcomes retained in the fitted artifact.

pandoraNormalizeBatchMethod <- function(method) {
    if (is.null(method) || length(method) == 0L || is.na(method[1])) {
        return("none")
    }
    m <- tolower(trimws(as.character(method[1])))
    allowed <- c("none", "eb_combat", "location_only", "ols_residualize", "combat_plus_ols")
    if (m %in% allowed) m else "none"
}

#' @title Build leak-free numeric covariate design matrix without R formula parsing
#' @keywords internal
pandoraBuildCovDesign <- function(meta_df, cov_cols, ref_spec = NULL) {
    n <- if (is.data.frame(meta_df)) nrow(meta_df) else 0L
    cols_clean <- unique(as.character(cov_cols))
    cols_clean <- cols_clean[!is.na(cols_clean) & nzchar(trimws(cols_clean))]

    if (n == 0L || length(cols_clean) == 0L) {
        return(list(
            mat = matrix(numeric(0), nrow = n, ncol = 0L),
            spec = list(terms = list(), col_means = numeric(0), colnames = character(0)),
            unseen_levels = list()
        ))
    }

    is_fit <- is.null(ref_spec)
    blocks <- list()
    term_specs <- list()
    out_names <- character(0)
    unseen_levels <- list()

    iter_cols <- if (is_fit) intersect(cols_clean, names(meta_df)) else names(ref_spec$terms)

    for (cn in iter_cols) {
        raw_v <- if (!is.null(meta_df) && is.data.frame(meta_df) && cn %in% names(meta_df)) {
            meta_df[[cn]]
        } else {
            rep(NA, n)
        }

        if (is_fit) {
            is_num <- is.numeric(raw_v)
            if (!is_num) {
                chr_v <- trimws(as.character(raw_v))
                chr_v[!nzchar(chr_v)] <- NA_character_
                non_na <- chr_v[!is.na(chr_v)]
                num_try <- suppressWarnings(as.numeric(non_na))
                if (length(non_na) > 0L && all(is.finite(num_try)) && length(unique(num_try)) > 6L) {
                    raw_v <- suppressWarnings(as.numeric(chr_v))
                    is_num <- TRUE
                }
            }
            if (is_num) {
                v <- suppressWarnings(as.numeric(raw_v))
                fin <- v[is.finite(v)]
                if (length(fin) < 2L) next
                mu <- mean(fin)
                sdv <- stats::sd(fin)
                if (!is.finite(sdv) || sdv < 1e-12) next
                v[!is.finite(v)] <- mu
                z <- (v - mu) / sdv
                tname <- paste0("num__", length(out_names) + 1L)
                blocks[[tname]] <- matrix(z, ncol = 1L)
                out_names <- c(out_names, tname)
                term_specs[[cn]] <- list(type = "numeric", mean = mu, sd = sdv, cols = tname)
            } else {
                chr_v <- trimws(as.character(raw_v))
                chr_v[!nzchar(chr_v)] <- NA_character_
                lvls <- sort(unique(chr_v[!is.na(chr_v)]))
                if (length(lvls) < 2L) next
                # Most frequent level becomes reference baseline
                tab <- table(chr_v[!is.na(chr_v)])
                ref_lvl <- names(tab)[which.max(as.numeric(tab))][1L]
                non_ref <- setdiff(lvls, ref_lvl)
                # Guard extreme cardinality inside fold
                if (length(non_ref) > 49L) {
                    keep_ord <- names(sort(tab[non_ref], decreasing = TRUE))[seq_len(49L)]
                    non_ref <- keep_ord
                }
                chr_v[is.na(chr_v)] <- ref_lvl
                bmat <- matrix(0.0, nrow = n, ncol = length(non_ref))
                cnames <- character(length(non_ref))
                for (j in seq_along(non_ref)) {
                    bmat[, j] <- ifelse(chr_v == non_ref[j], 1.0, 0.0)
                    cnames[j] <- paste0("fac__", length(out_names) + j)
                }
                blocks[[paste0("blk_", cn)]] <- bmat
                out_names <- c(out_names, cnames)
                term_specs[[cn]] <- list(type = "factor", ref = ref_lvl, levels = non_ref, all_levels = c(ref_lvl, non_ref), cols = cnames)
            }
        } else {
            ts <- ref_spec$terms[[cn]]
            if (identical(ts$type, "numeric")) {
                v <- suppressWarnings(as.numeric(as.character(raw_v)))
                v[!is.finite(v)] <- ts$mean
                z <- (v - ts$mean) / ts$sd
                blocks[[ts$cols]] <- matrix(z, ncol = 1L)
                out_names <- c(out_names, ts$cols)
            } else {
                chr_v <- trimws(as.character(raw_v))
                chr_v[!nzchar(chr_v)] <- NA_character_
                unseen <- setdiff(unique(chr_v[!is.na(chr_v)]), ts$all_levels)
                if (length(unseen) > 0L) {
                    unseen_levels[[cn]] <- I(as.character(unseen))
                }
                bmat <- matrix(0.0, nrow = n, ncol = length(ts$levels))
                for (j in seq_along(ts$levels)) {
                    bmat[, j] <- ifelse(!is.na(chr_v) & chr_v == ts$levels[j], 1.0, 0.0)
                }
                blocks[[paste0("blk_", cn)]] <- bmat
                out_names <- c(out_names, ts$cols)
            }
        }
    }

    if (length(blocks) == 0L) {
        return(list(
            mat = matrix(numeric(0), nrow = n, ncol = 0L),
            spec = list(terms = list(), col_means = numeric(0), colnames = character(0)),
            unseen_levels = unseen_levels
        ))
    }

    mat <- do.call(cbind, blocks)
    colnames(mat) <- out_names

    if (is_fit) {
        col_means <- colMeans(mat)
        mat_c <- sweep(mat, 2L, col_means, "-")
        spec <- list(terms = term_specs, col_means = col_means, colnames = out_names)
    } else {
        col_means <- ref_spec$col_means
        mat_c <- sweep(mat, 2L, col_means, "-")
        spec <- ref_spec
    }

    list(mat = mat_c, spec = spec, unseen_levels = unseen_levels)
}

#' @title Empirical-Bayes parametric posterior solver for one batch (Johnson et al. 2007)
#' @keywords internal
.pandora_combat_it_sol <- function(sdat_b, g_hat, d_hat, g_bar, t2, a, b, conv = 1e-4, max_iter = 100L) {
    n_vec <- rowSums(is.finite(sdat_b))
    g_old <- g_hat
    d_old <- pmax(d_hat, 1e-6)
    change <- 1.0
    iter <- 0L

    t2_safe <- if (is.finite(t2) && t2 > 1e-8) t2 else 1e-8
    a_safe <- if (is.finite(a) && a > 0.01) a else 1.0
    b_safe <- if (is.finite(b) && b > 1e-6) b else 1.0

    while (is.finite(change) && change > conv && iter < max_iter) {
        g_new <- (t2_safe * n_vec * g_hat + d_old * g_bar) / pmax(t2_safe * n_vec + d_old, 1e-10)
        resid_mat <- sweep(sdat_b, 1L, g_new, "-")
        sum2 <- rowSums(resid_mat * resid_mat, na.rm = TRUE)
        d_new <- pmax((0.5 * sum2 + b_safe) / pmax(n_vec / 2.0 + a_safe - 1.0, 0.5), 1e-6)

        chg_g <- max(abs(g_new - g_old) / pmax(abs(g_old), 1e-4), na.rm = TRUE)
        chg_d <- max(abs(d_new - d_old) / pmax(abs(d_old), 1e-4), na.rm = TRUE)
        change <- max(c(chg_g, chg_d, 0.0), na.rm = TRUE)
        g_old <- g_new
        d_old <- d_new
        iter <- iter + 1L
    }

    g_old[!is.finite(g_old)] <- 0.0
    d_old[!is.finite(d_old) | d_old < 1e-6] <- 1.0
    list(gamma = g_old, delta2 = d_old, iterations = iter)
}

#' @title Fit strictly train-only batch / covariate adjustment parameters
#' @param X_df numeric predictor data.frame or matrix (training fold only)
#' @param meta_df data.frame aligned row-for-row with X_df containing batch_col and/or cov_cols
#' @param batch_col character(1) optional batch column name
#' @param cov_cols character vector optional nuisance covariate column names
#' @param method "none"|"eb_combat"|"location_only"|"ols_residualize"|"combat_plus_ols"
#' @param ridge_lambda positive ridge penalty for numerical stability in OLS residualization
#' @return lightweight fitted parameter list (contains zero raw training data)
pandoraBatchAdjustFit <- function(X_df, meta_df, batch_col = NULL, cov_cols = NULL, method = "eb_combat", ridge_lambda = 1e-6) {
    m <- pandoraNormalizeBatchMethod(method)
    if (identical(m, "none") || is.null(X_df) || is.null(meta_df)) {
        return(list(enabled = FALSE, method = "none", effective_method = "none", warnings = character(0)))
    }

    cur <- if (is.matrix(X_df)) as.data.frame(X_df, check.names = FALSE) else as.data.frame(X_df, stringsAsFactors = FALSE, check.names = FALSE)
    n <- nrow(cur)
    if (n < 2L || nrow(meta_df) != n) {
        return(list(enabled = FALSE, method = m, effective_method = "none", warnings = c("Batch adjuster skipped: insufficient rows or metadata alignment mismatch.")))
    }

    b_col <- if (!is.null(batch_col) && length(batch_col) >= 1L && !is.na(batch_col[1]) && nzchar(trimws(as.character(batch_col[1])))) {
        trimws(as.character(batch_col[1]))
    } else {
        NULL
    }
    if (!is.null(b_col) && !(b_col %in% names(meta_df))) {
        b_col <- NULL
    }

    c_cols <- if (!is.null(cov_cols) && length(cov_cols) > 0L) {
        cc <- unique(trimws(as.character(cov_cols)))
        cc <- cc[!is.na(cc) & nzchar(cc) & (cc %in% names(meta_df))]
        if (!is.null(b_col) && m %in% c("combat_plus_ols", "eb_combat", "location_only")) {
            cc <- setdiff(cc, b_col)
        }
        cc
    } else {
        character(0)
    }

    num_mask <- vapply(cur, is.numeric, logical(1))
    feat_cols <- names(cur)[num_mask]
    if (length(feat_cols) == 0L) {
        return(list(enabled = FALSE, method = m, effective_method = "none", warnings = c("Batch adjuster skipped: no numeric predictor columns.")))
    }

    X_mat <- as.matrix(cur[, feat_cols, drop = FALSE])
    storage.mode(X_mat) <- "double"
    p <- ncol(X_mat)

    alpha_hat <- apply(X_mat, 2L, function(v) {
        fin <- v[is.finite(v)]
        if (length(fin) > 0L) mean(fin) else 0.0
    })
    var_pooled <- apply(X_mat, 2L, function(v) {
        fin <- v[is.finite(v)]
        if (length(fin) >= 2L) stats::var(fin) * (length(fin) - 1.0) / length(fin) else 0.0
    })
    var_mask <- is.finite(var_pooled) & (var_pooled >= 1e-12)
    sd_pooled <- ifelse(var_mask, sqrt(var_pooled), 1.0)

    names(alpha_hat) <- feat_cols
    names(sd_pooled) <- feat_cols
    names(var_mask) <- feat_cols

    warnings_out <- character(0)
    fallback_reason <- NULL
    eff_method <- m

    # Stage A: ComBat / location-only batch estimation
    batch_levels <- character(0)
    batch_counts <- integer(0)
    gamma_star <- NULL
    delta_star <- NULL

    X_work <- X_mat
    run_batch_eb <- eff_method %in% c("eb_combat", "location_only", "combat_plus_ols")
    if (run_batch_eb) {
        if (is.null(b_col)) {
            if (identical(eff_method, "combat_plus_ols") && length(c_cols) > 0L) {
                eff_method <- "ols_residualize"
                fallback_reason <- "no_batch_column"
                warnings_out <- c(warnings_out, "No batch column available; fell back to OLS covariate residualization.")
                run_batch_eb <- FALSE
            } else {
                return(list(enabled = FALSE, method = m, effective_method = "none", warnings = c("Batch adjuster skipped: batch column not found in training metadata.")))
            }
        }
    }

    if (run_batch_eb) {
        b_raw <- trimws(as.character(meta_df[[b_col]]))
        b_raw[!nzchar(b_raw)] <- NA_character_
        batch_levels <- sort(unique(b_raw[!is.na(b_raw)]))
        if (length(batch_levels) < 2L) {
            warnings_out <- c(warnings_out, "Fewer than 2 training batch levels found; batch shift set to identity for this fold.")
            if (identical(eff_method, "combat_plus_ols") && length(c_cols) > 0L) {
                eff_method <- "ols_residualize"
                fallback_reason <- "single_training_batch"
                run_batch_eb <- FALSE
            } else {
                gamma_star <- matrix(0.0, nrow = length(batch_levels), ncol = p, dimnames = list(batch_levels, feat_cols))
                delta_star <- matrix(1.0, nrow = length(batch_levels), ncol = p, dimnames = list(batch_levels, feat_cols))
                batch_counts <- vapply(batch_levels, function(lv) sum(!is.na(b_raw) & b_raw == lv), integer(1))
                run_batch_eb <- FALSE
            }
        }
    }

    if (run_batch_eb) {
        batch_counts <- vapply(batch_levels, function(lv) sum(!is.na(b_raw) & b_raw == lv), integer(1))
        names(batch_counts) <- batch_levels
        v_idx <- which(var_mask)
        n_var <- length(v_idx)

        use_scale <- eff_method %in% c("eb_combat", "combat_plus_ols")
        if (use_scale && n_var < 3L) {
            use_scale <- FALSE
            fallback_reason <- "too_few_variable_features_for_eb"
            if (identical(eff_method, "eb_combat")) eff_method <- "location_only"
            warnings_out <- c(warnings_out, "Fewer than 3 variable features; fell back from Empirical-Bayes ComBat to additive batch mean-centering.")
        }

        gamma_star <- matrix(0.0, nrow = length(batch_levels), ncol = p, dimnames = list(batch_levels, feat_cols))
        delta_star <- matrix(1.0, nrow = length(batch_levels), ncol = p, dimnames = list(batch_levels, feat_cols))

        if (n_var >= 1L) {
            # Pooled within-batch variance keeps genuine batch separation from inflating sd_pooled
            Z_sub <- X_mat[, v_idx, drop = FALSE]
            b_idx_list <- lapply(batch_levels, function(lv) which(!is.na(b_raw) & b_raw == lv))
            names(b_idx_list) <- batch_levels

            # Grand mean weighted by training sample counts across non-missing batch rows
            non_na_b <- which(!is.na(b_raw))
            for (k in seq_along(v_idx)) {
                gj <- v_idx[k]
                col_v <- X_mat[non_na_b, gj]
                fin <- col_v[is.finite(col_v)]
                if (length(fin) >= 2L) {
                    alpha_hat[gj] <- mean(fin)
                    # Estimate residual variance removing OLS batch means so standardization follows Johnson et al. (2007)
                    resid_v <- rep(NA_real_, length(non_na_b))
                    for (lv in batch_levels) {
                        loc <- which(b_raw[non_na_b] == lv)
                        vals_lv <- col_v[loc]
                        if (sum(is.finite(vals_lv)) >= 2L) {
                            resid_v[loc] <- vals_lv - mean(vals_lv[is.finite(vals_lv)])
                        } else if (sum(is.finite(vals_lv)) == 1L) {
                            resid_v[loc] <- 0.0
                        }
                    }
                    rfin <- resid_v[is.finite(resid_v)]
                    vp <- if (length(rfin) >= 2L) mean(rfin * rfin) else stats::var(fin)
                    if (is.finite(vp) && vp >= 1e-12) {
                        sd_pooled[gj] <- sqrt(vp)
                    } else {
                        # Fallback to total SD if every batch is internally constant
                        vp_tot <- mean((fin - mean(fin))^2)
                        sd_pooled[gj] <- if (is.finite(vp_tot) && vp_tot >= 1e-12) sqrt(vp_tot) else 1.0
                    }
                }
            }

            sdat <- t(sweep(sweep(X_mat[, v_idx, drop = FALSE], 2L, alpha_hat[v_idx], "-"), 2L, sd_pooled[v_idx], "/"))
            # sdat is n_var x n

            singleton_batches <- character(0)
            for (bi in seq_along(batch_levels)) {
                lv <- batch_levels[bi]
                cols_b <- b_idx_list[[lv]]
                nb <- length(cols_b)
                if (nb < 2L) {
                    singleton_batches <- c(singleton_batches, lv)
                    gamma_star[bi, v_idx] <- 0.0
                    delta_star[bi, v_idx] <- 1.0
                    next
                }
                s_b <- sdat[, cols_b, drop = FALSE]
                g_hat <- rowMeans(s_b, na.rm = TRUE)
                g_hat[!is.finite(g_hat)] <- 0.0

                if (!use_scale) {
                    gamma_star[bi, v_idx] <- g_hat
                    delta_star[bi, v_idx] <- 1.0
                } else {
                    d_hat <- apply(s_b, 1L, function(r) {
                        rf <- r[is.finite(r)]
                        if (length(rf) >= 2L) stats::var(rf) else 1.0
                    })
                    d_hat[!is.finite(d_hat) | d_hat < 1e-6] <- 1e-6

                    g_bar <- mean(g_hat, na.rm = TRUE)
                    t2 <- stats::var(g_hat, na.rm = TRUE)
                    m_d <- mean(d_hat, na.rm = TRUE)
                    s2_d <- stats::var(d_hat, na.rm = TRUE)

                    if (!is.finite(s2_d) || s2_d < 1e-10) {
                        # All features have identical batch variance; skip IG shrinkage distortion
                        a_prior <- 10.0
                        b_prior <- m_d * (a_prior - 1.0)
                    } else {
                        a_prior <- (2.0 * s2_d + m_d * m_d) / s2_d
                        b_prior <- (m_d * s2_d + m_d * m_d * m_d) / s2_d
                    }

                    post <- .pandora_combat_it_sol(s_b, g_hat, d_hat, g_bar, t2, a_prior, b_prior)
                    gamma_star[bi, v_idx] <- post$gamma
                    delta_star[bi, v_idx] <- post$delta2
                }
            }

            if (length(singleton_batches) > 0L) {
                warnings_out <- c(
                    warnings_out,
                    paste0("Singleton training batch level(s) left unshifted (n=1): ", paste(singleton_batches, collapse = ", "))
                )
            }

            # Apply fitted batch shift to X_work when chaining OLS covariate residualization
            if (identical(eff_method, "combat_plus_ols") && length(c_cols) > 0L) {
                for (bi in seq_along(batch_levels)) {
                    cols_b <- b_idx_list[[bi]]
                    if (length(cols_b) == 0L) next
                    z_b <- sweep(sweep(X_mat[cols_b, v_idx, drop = FALSE], 2L, alpha_hat[v_idx], "-"), 2L, sd_pooled[v_idx], "/")
                    z_adj <- sweep(sweep(z_b, 2L, gamma_star[bi, v_idx], "-"), 2L, sqrt(delta_star[bi, v_idx]), "/")
                    X_work[cols_b, v_idx] <- sweep(sweep(z_adj, 2L, sd_pooled[v_idx], "*"), 2L, alpha_hat[v_idx], "+")
                }
            }
        }
    }

    # Stage B: Ridge-stabilized OLS residualization
    cov_spec <- NULL
    beta_cov <- NULL
    ols_cols <- character(0)
    if (identical(eff_method, "ols_residualize")) {
        ols_cols <- unique(c(b_col, c_cols))
    } else if (identical(eff_method, "combat_plus_ols")) {
        ols_cols <- unique(c_cols)
    }

    if (length(ols_cols) > 0L) {
        des <- pandoraBuildCovDesign(meta_df, ols_cols, ref_spec = NULL)
        C_mat <- des$mat
        if (ncol(C_mat) > 0L) {
            cov_spec <- des$spec
            q <- ncol(C_mat)
            beta_cov <- matrix(0.0, nrow = q, ncol = p, dimnames = list(colnames(C_mat), feat_cols))
            v_idx <- which(var_mask)
            lam <- if (is.finite(ridge_lambda) && ridge_lambda > 0) as.numeric(ridge_lambda) else 1e-6
            # Fast vectorized solve if X_work has no NAs; per-column complete-row solve otherwise
            if (!anyNA(X_work[, v_idx, drop = FALSE]) && all(is.finite(X_work[, v_idx, drop = FALSE]))) {
                mu_w <- colMeans(X_work[, v_idx, drop = FALSE])
                Y_c <- sweep(X_work[, v_idx, drop = FALSE], 2L, mu_w, "-")
                XtX <- crossprod(C_mat) + diag(lam, q)
                XtY <- crossprod(C_mat, Y_c)
                B_sub <- tryCatch(base::solve(XtX, XtY), error = function(e) base::qr.solve(XtX, XtY))
                B_sub[!is.finite(B_sub)] <- 0.0
                beta_cov[, v_idx] <- B_sub
            } else {
                for (gj in v_idx) {
                    yv <- X_work[, gj]
                    ok <- is.finite(yv)
                    if (sum(ok) < max(3L, q + 1L)) next
                    Cc <- C_mat[ok, , drop = FALSE]
                    Cc <- sweep(Cc, 2L, colMeans(Cc), "-")
                    yc <- yv[ok] - mean(yv[ok])
                    XtX <- crossprod(Cc) + diag(lam, q)
                    bj <- tryCatch(as.numeric(base::solve(XtX, crossprod(Cc, yc))), error = function(e) rep(0.0, q))
                    bj[!is.finite(bj)] <- 0.0
                    beta_cov[, gj] <- bj
                }
            }
        } else {
            warnings_out <- c(warnings_out, "No non-constant nuisance covariates available for OLS residualization.")
        }
    }

    list(
        enabled = TRUE,
        method = m,
        effective_method = eff_method,
        batch_col = b_col,
        cov_cols = c_cols,
        feature_cols = feat_cols,
        var_mask = var_mask,
        alpha_hat = alpha_hat,
        sd_pooled = sd_pooled,
        batch_levels = batch_levels,
        batch_counts = batch_counts,
        gamma_star = gamma_star,
        delta_star = delta_star,
        cov_spec = cov_spec,
        beta_cov = beta_cov,
        fallback_reason = fallback_reason,
        warnings = warnings_out
    )
}

#' @title Apply fitted train-only batch / covariate adjustment to new observations
#' @param X_new numeric predictor data.frame or matrix
#' @param meta_new optional data.frame aligned row-for-row with X_new (falls back to attr(X_new, "pandora_batch_meta"))
#' @param fit object returned by pandoraBatchAdjustFit()
#' @return adjusted data.frame or matrix (matching input type) with attr(..., "batch_report")
pandoraBatchAdjustApply <- function(X_new, meta_new = NULL, fit = NULL) {
    if (is.null(X_new) || is.null(fit) || !isTRUE(fit$enabled)) {
        return(X_new)
    }
    was_mat <- is.matrix(X_new)
    orig_rn <- rownames(X_new)
    orig_cn <- colnames(X_new)

    if (is.null(meta_new)) {
        meta_new <- attr(X_new, "pandora_batch_meta")
    }

    cur <- if (was_mat) as.data.frame(X_new, check.names = FALSE) else as.data.frame(X_new, stringsAsFactors = FALSE, check.names = FALSE)
    n <- nrow(cur)
    shared_cols <- intersect(fit$feature_cols, names(cur))
    shared_var <- shared_cols[fit$var_mask[shared_cols]]

    matched_batches <- character(0)
    unseen_batches <- character(0)
    unseen_row_count <- 0L
    missing_batch_rows <- 0L
    unseen_cov_levels <- list()
    warnings_out <- character(0)

    if (n == 0L || length(shared_var) == 0L) {
        report <- list(
            applied = FALSE,
            method = fit$effective_method,
            batchColumn = fit$batch_col,
            matchedBatches = I(character(0)),
            unseenBatches = I(character(0)),
            unseenRowCount = 0L,
            missingBatchRows = 0L,
            unseenCovLevels = list(),
            policy = "unseen_passthrough",
            warnings = I(c("No shared variable feature columns to adjust."))
        )
        attr(X_new, "batch_report") <- report
        return(X_new)
    }

    X_sub <- as.matrix(cur[, shared_var, drop = FALSE])
    storage.mode(X_sub) <- "double"

    # Stage A: Apply frozen ComBat / location-only parameters
    if (!is.null(fit$gamma_star) && !is.null(fit$delta_star) && !is.null(fit$batch_col)) {
        if (is.data.frame(meta_new) && nrow(meta_new) == n && (fit$batch_col %in% names(meta_new))) {
            b_raw <- trimws(as.character(meta_new[[fit$batch_col]]))
            b_raw[!nzchar(b_raw)] <- NA_character_
            missing_mask <- is.na(b_raw)
            missing_batch_rows <- as.integer(sum(missing_mask))
            obs_lvls <- unique(b_raw[!missing_mask])
            matched_batches <- sort(intersect(obs_lvls, fit$batch_levels))
            unseen_batches <- sort(setdiff(obs_lvls, fit$batch_levels))
            if (length(unseen_batches) > 0L) {
                unseen_row_count <- as.integer(sum(!missing_mask & (b_raw %in% unseen_batches)))
                warnings_out <- c(
                    warnings_out,
                    paste0(
                        unseen_row_count, " row(s) belong to unseen batch level(s) (",
                        paste(unseen_batches, collapse = ", "),
                        ") and were passed through unshifted using training grand scale (zero leakage)."
                    )
                )
            }
            if (missing_batch_rows > 0L) {
                warnings_out <- c(
                    warnings_out,
                    paste0(missing_batch_rows, " row(s) had missing batch values and were passed through unshifted.")
                )
            }

            a_vec <- fit$alpha_hat[shared_var]
            s_vec <- fit$sd_pooled[shared_var]
            for (lv in matched_batches) {
                r_idx <- which(!missing_mask & b_raw == lv)
                if (length(r_idx) == 0L) next
                g_vec <- as.numeric(fit$gamma_star[lv, shared_var])
                d_vec <- sqrt(pmax(as.numeric(fit$delta_star[lv, shared_var]), 1e-6))
                z_b <- sweep(sweep(X_sub[r_idx, , drop = FALSE], 2L, a_vec, "-"), 2L, s_vec, "/")
                z_adj <- sweep(sweep(z_b, 2L, g_vec, "-"), 2L, d_vec, "/")
                X_sub[r_idx, ] <- sweep(sweep(z_adj, 2L, s_vec, "*"), 2L, a_vec, "+")
            }
        } else {
            missing_batch_rows <- as.integer(n)
            warnings_out <- c(warnings_out, "Batch column was absent from prediction metadata; batch shift skipped (identity pass-through).")
        }
    }

    # Stage B: Apply frozen OLS covariate residualization
    if (!is.null(fit$cov_spec) && !is.null(fit$beta_cov) && nrow(fit$beta_cov) > 0L) {
        if (is.data.frame(meta_new) && nrow(meta_new) == n) {
            des_new <- pandoraBuildCovDesign(meta_new, names(fit$cov_spec$terms), ref_spec = fit$cov_spec)
            unseen_cov_levels <- des_new$unseen_levels
            if (ncol(des_new$mat) == nrow(fit$beta_cov)) {
                B_sub <- fit$beta_cov[, shared_var, drop = FALSE]
                X_sub <- X_sub - (des_new$mat %*% B_sub)
            }
            if (length(unseen_cov_levels) > 0L) {
                warnings_out <- c(
                    warnings_out,
                    paste0("Unseen nuisance covariate level(s) mapped to training reference baseline: ", paste(names(unseen_cov_levels), collapse = ", "))
                )
            }
        } else {
            warnings_out <- c(warnings_out, "Nuisance covariate metadata absent at prediction time; OLS residualization skipped.")
        }
    }

    for (j in seq_along(shared_var)) {
        cur[[shared_var[j]]] <- as.numeric(X_sub[, j])
    }

    report <- list(
        applied = TRUE,
        method = fit$effective_method,
        requestedMethod = fit$method,
        batchColumn = fit$batch_col,
        covariateColumns = I(as.character(fit$cov_cols)),
        matchedBatches = I(as.character(matched_batches)),
        unseenBatches = I(as.character(unseen_batches)),
        unseenRowCount = as.integer(unseen_row_count),
        missingBatchRows = as.integer(missing_batch_rows),
        unseenCovLevels = unseen_cov_levels,
        policy = "unseen_passthrough",
        fallbackReason = fit$fallback_reason,
        warnings = I(as.character(unique(c(fit$warnings, warnings_out))))
    )

    if (was_mat) {
        out_mat <- as.matrix(cur[, orig_cn, drop = FALSE])
        storage.mode(out_mat) <- "double"
        rownames(out_mat) <- orig_rn
        attr(out_mat, "batch_report") <- report
        return(out_mat)
    }
    rownames(cur) <- orig_rn
    attr(cur, "batch_report") <- report
    cur
}

#' @title Compact serializable summary of a fitted batch adjustment artifact
#' @keywords internal
pandoraBatchAdjustSummary <- function(fit) {
    if (is.null(fit) || !isTRUE(fit$enabled)) {
        return(NULL)
    }
    list(
        enabled = TRUE,
        method = fit$method,
        effectiveMethod = fit$effective_method,
        batchColumn = fit$batch_col,
        covariateColumns = I(as.character(fit$cov_cols)),
        batchLevels = I(as.character(fit$batch_levels)),
        batchCounts = as.list(fit$batch_counts),
        featuresAdjusted = as.integer(sum(fit$var_mask)),
        fallbackReason = fit$fallback_reason,
        warnings = I(as.character(fit$warnings))
    )
}
