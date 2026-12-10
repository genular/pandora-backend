# Point 7A: Learning-Curve Sample-Size Forecaster - Power-Law Fitting, Power Solver & Subsampling Engine

`%||%` <- function(a, b) if (is.null(a)) b else a

if (!exists("pandoraGroupFolds", mode = "function")) {
    if (file.exists("cron/functions/caretPredict.R")) {
        try(source("cron/functions/caretPredict.R"), silent = TRUE)
    }
}
if (!exists("pandoraBatchAdjustFit", mode = "function")) {
    if (file.exists("cron/functions/batchAdjust.R")) {
        try(source("cron/functions/batchAdjust.R"), silent = TRUE)
    }
}

lc_strip_paths <- function(msg) {
    txt <- as.character(msg %||% "Unexpected error.")[1L]
    if (is.na(txt) || !nzchar(txt)) return("Unexpected error.")
    txt <- gsub("[A-Za-z]:\\\\[^\\s'\"()]+", "[redacted-path]", txt, perl = TRUE)
    txt <- gsub("(?<=^|[\\s'\"(=:,])/(?:[A-Za-z0-9_.+-]+/)+[A-Za-z0-9_.+-]*", "[redacted-path]", txt, perl = TRUE)
    trimws(txt)
}

lc_round_scalar <- function(x, digits = 6L) {
    v <- suppressWarnings(as.numeric(x)[1L])
    if (length(v) == 0L || is.na(v) || !is.finite(v)) return(NULL)
    round(v, as.integer(digits))
}

lc_round_num <- function(x, digits = 6L) {
    v <- suppressWarnings(as.numeric(x))
    v[!is.finite(v)] <- NA_real_
    round(v, as.integer(digits))
}

lc_clamp_metric <- function(vals, metric = "AUROC", lower_is_better = FALSE) {
    v <- as.numeric(vals)
    if (isTRUE(lower_is_better) || identical(metric, "RMSE")) {
        return(pmax(0.0, v))
    }
    pmin(1.0, pmax(0.0, v))
}

lc_power_law_bounds <- function(y_vals, lower_is_better = FALSE, metric = "AUROC", y_sd = 1.0) {
    y_fin <- y_vals[is.finite(y_vals)]
    y_min <- if (length(y_fin) > 0L) min(y_fin) else 0.0
    y_max <- if (length(y_fin) > 0L) max(y_fin) else 1.0
    ys <- suppressWarnings(as.numeric(y_sd)[1L])
    if (!is.finite(ys) || ys <= 0) ys <- max(1e-3, y_max - y_min, abs(y_max) * 0.25)

    if (isTRUE(lower_is_better) || identical(metric, "RMSE")) {
        a_hi <- max(1e-3, y_max * 1.5)
        b_hi <- max(1.0, y_max * 5.0, ys * 4.0)
        return(list(lower = c(0.0, 0.0, 0.05), upper = c(a_hi, b_hi, 2.0)))
    }
    if (identical(metric, "R2")) {
        return(list(lower = c(0.0, 0.0, 0.05), upper = c(1.0, 2.0, 2.0)))
    }
    min_bound <- if (metric %in% c("AUROC", "CIndex")) {
        max(0.0, min(0.5, y_min))
    } else {
        0.0
    }
    list(lower = c(min_bound, 0.0, 0.05), upper = c(1.0, 1.0, 2.0))
}

lc_optim_power_law <- function(n_vals, y_vals, w_vals, lower_is_better, lower, upper, starts_mat) {
    dir_sign <- if (isTRUE(lower_is_better)) 1.0 else -1.0
    log_n <- log(pmax(1.0, as.numeric(n_vals)))
    yv <- as.numeric(y_vals)
    wv <- as.numeric(w_vals)

    obj_fn <- function(par) {
        pred <- par[1L] + dir_sign * par[2L] * exp(-par[3L] * log_n)
        diff_v <- yv - pred
        val <- sum(wv * diff_v * diff_v)
        if (!is.finite(val)) 1e30 else val
    }

    best_par <- NULL
    best_val <- Inf
    best_conv <- FALSE
    for (si in seq_len(nrow(starts_mat))) {
        p0 <- pmin(upper - 1e-7, pmax(lower + 1e-7, as.numeric(starts_mat[si, ])))
        fit <- tryCatch(
            suppressWarnings(stats::nlminb(
                start = p0,
                objective = obj_fn,
                lower = lower,
                upper = upper,
                control = list(eval.max = 350L, iter.max = 200L)
            )),
            error = function(e) NULL
        )
        if (!is.null(fit) && is.finite(fit$objective) && fit$objective < best_val) {
            best_val <- fit$objective
            best_par <- as.numeric(fit$par)
            best_conv <- identical(as.integer(fit$convergence), 0L)
        }
    }
    list(par = best_par, objective = best_val, converged = best_conv)
}

#' @title Fit bounded inverse power-law learning curve a +/- b * N^(-c) with bootstrap 95% CI
fit_inverse_power_law <- function(
    n_vals,
    y_vals,
    w_vals = NULL,
    lower_is_better = FALSE,
    metric = "AUROC",
    y_sd = 1.0,
    repeat_scores_by_n = NULL,
    grid_n = NULL,
    target_sizes = NULL,
    B = 200L,
    seed = 42L
) {
    nv <- suppressWarnings(as.numeric(n_vals))
    yv <- suppressWarnings(as.numeric(y_vals))
    if (is.null(w_vals)) {
        wv <- rep(1.0, length(nv))
    } else {
        wv <- suppressWarnings(as.numeric(w_vals))
    }
    ok <- is.finite(nv) & nv >= 2 & is.finite(yv) & is.finite(wv) & wv > 0
    nv <- nv[ok]
    yv <- yv[ok]
    wv <- wv[ok]
    rep_list <- if (!is.null(repeat_scores_by_n) && length(repeat_scores_by_n) == length(ok)) {
        repeat_scores_by_n[ok]
    } else {
        NULL
    }

    dir_sign <- if (isTRUE(lower_is_better)) 1.0 else -1.0
    dir_str <- if (isTRUE(lower_is_better)) "lower_is_better" else "higher_is_better"

    if (is.null(grid_n) && length(nv) >= 1L) {
        hi_g <- max(c(nv, suppressWarnings(as.numeric(target_sizes))), na.rm = TRUE)
        lo_g <- min(nv, na.rm = TRUE)
        grid_n <- sort(unique(as.integer(round(exp(seq(log(max(4, lo_g)), log(max(hi_g, lo_g + 4)), length.out = 40L))))))
    } else if (!is.null(grid_n)) {
        grid_n <- as.numeric(grid_n)
    } else {
        grid_n <- numeric(0)
    }
    t_vec <- if (!is.null(target_sizes)) as.numeric(target_sizes) else numeric(0)

    if (length(unique(nv)) < 3L) {
        y_bar <- if (length(yv) > 0L) mean(yv) else NA_real_
        const_fn <- function(n) rep(y_bar, length(n))
        return(list(
            fitStatus = "insufficient_points",
            status = "insufficient_points",
            a = y_bar,
            b = NA_real_,
            c = NA_real_,
            rSquared = NA_real_,
            fitRmse = NA_real_,
            rmse = NA_real_,
            direction = dir_str,
            nBootOk = 0L,
            curveFn = const_fn,
            lo95Fn = const_fn,
            hi95Fn = const_fn,
            gridN = grid_n,
            gridPred = const_fn(grid_n),
            gridLo95 = rep(NA_real_, length(grid_n)),
            gridHi95 = rep(NA_real_, length(grid_n)),
            targetPred = const_fn(t_vec),
            targetLo95 = rep(NA_real_, length(t_vec)),
            targetHi95 = rep(NA_real_, length(t_vec))
        ))
    }

    bnds <- lc_power_law_bounds(yv, lower_is_better = lower_is_better, metric = metric, y_sd = y_sd)
    lower <- bnds$lower
    upper <- bnds$upper
    y_rng <- max(1e-3, max(yv) - min(yv))
    n_min_v <- min(nv)
    n_max_v <- max(nv)

    # 12 deterministic starts: 4 decay exponents x 3 (asymptote, gap) pairs
    c0_vals <- c(0.15, 0.35, 0.65, 1.15)
    starts_rows <- list()
    for (c0 in c0_vals) {
        denom <- max(1e-4, n_min_v^(-c0) - n_max_v^(-c0))
        b_est <- min(upper[2L] * 0.85, max(1e-4, y_rng / denom))
        a_candidates <- if (isTRUE(lower_is_better)) {
            c(max(lower[1L], min(yv) - 0.1 * y_rng), max(lower[1L], min(yv) * 0.85), mean(yv))
        } else {
            c(min(upper[1L], max(yv) + 0.08 * y_rng), min(upper[1L], max(yv) + 0.25 * (upper[1L] - max(yv))), mean(yv))
        }
        b_candidates <- c(b_est, b_est * 0.5, min(upper[2L] * 0.5, max(0.02, b_est * 1.6)))
        for (j in 1:3) {
            starts_rows[[length(starts_rows) + 1L]] <- c(a_candidates[j], b_candidates[j], c0)
        }
    }
    starts_12 <- do.call(rbind, starts_rows)

    best <- lc_optim_power_law(nv, yv, wv, lower_is_better, lower, upper, starts_12)
    if (is.null(best$par)) {
        y_bar <- stats::weighted.mean(yv, wv)
        const_fn <- function(n) rep(y_bar, length(n))
        return(list(
            fitStatus = "flat_signal",
            status = "flat_signal",
            a = y_bar,
            b = 0.0,
            c = 0.5,
            rSquared = 0.0,
            fitRmse = sqrt(mean((yv - y_bar)^2)),
            rmse = sqrt(mean((yv - y_bar)^2)),
            direction = dir_str,
            nBootOk = 0L,
            curveFn = const_fn,
            lo95Fn = const_fn,
            hi95Fn = const_fn,
            gridN = grid_n,
            gridPred = const_fn(grid_n),
            gridLo95 = rep(NA_real_, length(grid_n)),
            gridHi95 = rep(NA_real_, length(grid_n)),
            targetPred = const_fn(t_vec),
            targetLo95 = rep(NA_real_, length(t_vec)),
            targetHi95 = rep(NA_real_, length(t_vec))
        ))
    }

    a_hat <- best$par[1L]
    b_hat <- best$par[2L]
    c_hat <- best$par[3L]
    eval_par <- function(par, n) {
        lc_clamp_metric(par[1L] + dir_sign * par[2L] * (pmax(1.0, as.numeric(n))^(-par[3L])), metric = metric, lower_is_better = lower_is_better)
    }
    y_hat <- eval_par(best$par, nv)
    sse <- sum((yv - y_hat)^2)
    sst <- sum((yv - mean(yv))^2)
    r2_fit <- if (is.finite(sst) && sst > 1e-12) max(-1.0, min(1.0, 1.0 - sse / sst)) else 0.0
    rmse_fit <- sqrt(mean((yv - y_hat)^2))

    span_hi <- max(c(nv, grid_n, n_max_v * 2.0), na.rm = TRUE)
    total_gain <- abs(eval_par(best$par, span_hi) - eval_par(best$par, n_min_v))
    gain_thr <- if (isTRUE(lower_is_better) || identical(metric, "RMSE")) {
        0.003 * max(as.numeric(y_sd)[1L], mean(yv), 1e-3)
    } else {
        0.003
    }
    fit_status <- if (b_hat < 1e-4 || total_gain < gain_thr) "flat_signal" else "converged"

    # Nonparametric bootstrap (B = 200) resampling repeat scores per empirical n_total
    B_eff <- max(0L, as.integer(B))
    boot_pars <- matrix(NA_real_, nrow = B_eff, ncol = 3L)
    if (B_eff > 0L) {
        set.seed(as.integer(seed))
        warm_starts <- rbind(
            best$par,
            c(a_hat, max(1e-4, b_hat * 0.6), 0.25),
            c(a_hat, max(1e-4, b_hat * 1.3), 0.65),
            c(a_hat, max(1e-4, b_hat * 0.9), 1.15)
        )
        has_rep <- !is.null(rep_list) && all(vapply(rep_list, function(v) length(v[is.finite(v)]) >= 2L, logical(1)))
        resids <- yv - y_hat
        for (bi in seq_len(B_eff)) {
            if (has_rep) {
                yb <- vapply(rep_list, function(rv) {
                    rf <- rv[is.finite(rv)]
                    mean(sample(rf, length(rf), replace = TRUE))
                }, numeric(1))
                nb <- nv
                wb <- wv
            } else {
                yb <- lc_clamp_metric(y_hat + sample(resids, length(resids), replace = TRUE), metric = metric, lower_is_better = lower_is_better)
                nb <- nv
                wb <- wv
            }
            bf <- lc_optim_power_law(nb, yb, wb, lower_is_better, lower, upper, warm_starts)
            if (!is.null(bf$par) && all(is.finite(bf$par))) {
                boot_pars[bi, ] <- bf$par
            }
        }
        ok_b <- stats::complete.cases(boot_pars)
        boot_pars <- boot_pars[ok_b, , drop = FALSE]
    }
    n_boot_ok <- nrow(boot_pars)

    curve_fn <- function(n) eval_par(c(a_hat, b_hat, c_hat), n)
    quant_fn <- function(n, prob) {
        nv_q <- as.numeric(n)
        if (length(nv_q) == 0L) return(numeric(0))
        if (n_boot_ok < 10L) return(rep(NA_real_, length(nv_q)))
        log_q <- log(pmax(1.0, nv_q))
        # Chunk for bounded peak memory if queried on large integer sequence (e.g., 10..5000)
        out_q <- numeric(length(nv_q))
        chunk_sz <- 512L
        starts_c <- seq.int(1L, length(nv_q), by = chunk_sz)
        a_b <- boot_pars[, 1L]
        b_b <- boot_pars[, 2L]
        c_b <- boot_pars[, 3L]
        for (st in starts_c) {
            en <- min(length(nv_q), st + chunk_sz - 1L)
            decay <- exp(-tcrossprod(c_b, log_q[st:en]))
            mat <- a_b + dir_sign * (b_b * decay)
            if (isTRUE(lower_is_better) || identical(metric, "RMSE")) {
                mat[mat < 0.0] <- 0.0
            } else {
                mat[mat < 0.0] <- 0.0
                mat[mat > 1.0] <- 1.0
            }
            out_q[st:en] <- apply(mat, 2L, stats::quantile, probs = prob, na.rm = TRUE, names = FALSE)
        }
        out_q
    }
    lo95_fn <- function(n) quant_fn(n, 0.025)
    hi95_fn <- function(n) quant_fn(n, 0.975)

    list(
        fitStatus = fit_status,
        status = fit_status,
        a = a_hat,
        b = b_hat,
        c = c_hat,
        rSquared = r2_fit,
        fitRmse = rmse_fit,
        rmse = rmse_fit,
        direction = dir_str,
        nBootOk = as.integer(n_boot_ok),
        curveFn = curve_fn,
        lo95Fn = lo95_fn,
        hi95Fn = hi95_fn,
        gridN = grid_n,
        gridPred = curve_fn(grid_n),
        gridLo95 = lo95_fn(grid_n),
        gridHi95 = hi95_fn(grid_n),
        targetPred = curve_fn(t_vec),
        targetLo95 = lo95_fn(t_vec),
        targetHi95 = hi95_fn(t_vec)
    )
}

lc_chance_threshold <- function(n_vec, metric, alpha = 0.05, p0 = 0.5) {
    nv <- pmax(1L, as.integer(round(n_vec)))
    if (metric %in% c("Accuracy", "BalancedAccuracy")) {
        p_use <- min(1.0 - 1e-9, max(1e-9, as.numeric(p0)))
        return(stats::qbinom(1.0 - alpha, size = nv, prob = p_use) / nv)
    }
    if (metric %in% c("AUROC", "CIndex")) {
        return(rep(0.5, length(nv)))
    }
    if (identical(metric, "R2")) {
        return(rep(0.0, length(nv)))
    }
    rep(NA_real_, length(nv))
}

lc_power_at_n <- function(n_vec, eff_vec, metric, alpha = 0.05, p0 = 0.5, prevalence = 0.5,
                          pilot_n = 50, pilot_se = NA_real_, event_rate = NA_real_) {
    nv <- as.numeric(n_vec)
    ev <- as.numeric(eff_vec)
    out <- rep(NA_real_, length(nv))
    ok <- is.finite(nv) & nv >= 2 & is.finite(ev)
    if (!any(ok)) return(out)
    n_ok <- nv[ok]
    e_ok <- ev[ok]
    z_alpha <- stats::qnorm(1.0 - alpha)

    if (metric %in% c("Accuracy", "BalancedAccuracy")) {
        n_int <- pmax(1L, as.integer(round(n_ok)))
        p_null <- min(1.0 - 1e-9, max(1e-9, as.numeric(p0)))
        t_alpha <- stats::qbinom(1.0 - alpha, size = n_int, prob = p_null) / n_int
        k_crit <- as.integer(floor(n_int * t_alpha + 1e-12))
        p_hat <- pmin(1.0, pmax(0.0, e_ok))
        out[ok] <- 1.0 - stats::pbinom(k_crit, size = n_int, prob = p_hat)
    } else if (identical(metric, "AUROC")) {
        prev <- suppressWarnings(as.numeric(prevalence)[1L])
        if (!is.finite(prev) || prev <= 0 || prev >= 1) prev <- 0.5
        prev <- min(0.95, max(0.05, prev))
        n1 <- pmax(1.0, n_ok * prev)
        n2 <- pmax(1.0, n_ok * (1.0 - prev))
        auc_c <- pmin(0.9999, pmax(0.0001, e_ok))
        q1 <- auc_c / (2.0 - auc_c)
        q2 <- (2.0 * auc_c * auc_c) / (1.0 + auc_c)
        var_hm <- (auc_c * (1.0 - auc_c) + (n1 - 1.0) * (q1 - auc_c * auc_c) + (n2 - 1.0) * (q2 - auc_c * auc_c)) / (n1 * n2)
        se_hm <- sqrt(pmax(1e-12, var_hm))
        out[ok] <- stats::pnorm((auc_c - 0.5) / se_hm - z_alpha)
    } else if (identical(metric, "R2")) {
        r_hat <- sqrt(pmax(0.0, pmin(0.9999, e_ok)))
        z_r <- 0.5 * log((1.0 + r_hat) / (1.0 - r_hat))
        se_z <- 1.0 / sqrt(pmax(1.0, n_ok - 3.0))
        out[ok] <- ifelse(n_ok <= 3.0, 0.0, stats::pnorm(z_r / se_z - z_alpha))
    } else if (identical(metric, "CIndex")) {
        pse <- suppressWarnings(as.numeric(pilot_se)[1L])
        pn <- max(2.0, suppressWarnings(as.numeric(pilot_n)[1L]))
        if (is.finite(pse) && pse > 1e-5) {
            se_c <- pmax(1e-6, pse * sqrt(pn / n_ok))
        } else {
            er <- suppressWarnings(as.numeric(event_rate)[1L])
            prev <- if (is.finite(er) && er > 0 && er < 1) min(0.95, max(0.05, er)) else 0.5
            n1 <- pmax(1.0, n_ok * prev)
            n2 <- pmax(1.0, n_ok * (1.0 - prev))
            cc <- pmin(0.9999, pmax(0.0001, e_ok))
            q1 <- cc / (2.0 - cc)
            q2 <- (2.0 * cc * cc) / (1.0 + cc)
            se_c <- sqrt(pmax(1e-12, (cc * (1.0 - cc) + (n1 - 1.0) * (q1 - cc * cc) + (n2 - 1.0) * (q2 - cc * cc)) / (n1 * n2)))
        }
        out[ok] <- stats::pnorm((e_ok - 0.5) / se_c - z_alpha)
    }
    pmin(1.0, pmax(0.0, out))
}

#' @title Solve minimum required cohort sample size N* across target power levels
solve_min_sample_size <- function(
    curve_fn,
    lo95_fn,
    metric,
    alpha = 0.05,
    power_levels = c(0.80, 0.90),
    n_classes = 2L,
    nir = 0.5,
    prevalence = 0.5,
    pilot_n = 50,
    pilot_se = NA_real_,
    event_rate = NA_real_,
    n_min = 10L,
    n_max = 5000L,
    pilot_current_units = NULL
) {
    n_lo <- max(6L, as.integer(n_min))
    n_hi <- max(n_lo + 10L, as.integer(n_max))
    ns <- seq.int(n_lo, n_hi)
    p_unif <- 1.0 / max(2L, as.integer(n_classes))
    p_nir <- suppressWarnings(as.numeric(nir)[1L])
    if (!is.finite(p_nir) || p_nir <= 0 || p_nir >= 1) p_nir <- p_unif
    er <- suppressWarnings(as.numeric(event_rate)[1L])
    cur_n <- as.numeric(pilot_current_units %||% pilot_n)

    if (identical(metric, "RMSE")) {
        return(lapply(power_levels, function(pw) {
            list(
                power = round(as.numeric(pw), 4L),
                nStarUniform = NULL,
                nStarUniformConservative = NULL,
                nStarUniformDisplay = "N/A (scale-dependent)",
                nStarNir = NULL,
                nStarNirConservative = NULL,
                nStarNirDisplay = NULL,
                requiredEvents = NULL,
                alreadyAchieved = FALSE
            )
        }))
    }

    pt_eff <- as.numeric(curve_fn(ns))
    lo_eff <- as.numeric(lo95_fn(ns))
    has_lo <- any(is.finite(lo_eff))

    pw_unif <- lc_power_at_n(ns, pt_eff, metric, alpha = alpha, p0 = p_unif, prevalence = prevalence, pilot_n = pilot_n, pilot_se = pilot_se, event_rate = er)
    pw_unif_lo <- if (has_lo) {
        lc_power_at_n(ns, lo_eff, metric, alpha = alpha, p0 = p_unif, prevalence = prevalence, pilot_n = pilot_n, pilot_se = pilot_se, event_rate = er)
    } else {
        rep(NA_real_, length(ns))
    }

    is_acc_metric <- metric %in% c("Accuracy", "BalancedAccuracy")
    pw_nir <- if (is_acc_metric) {
        lc_power_at_n(ns, pt_eff, metric, alpha = alpha, p0 = p_nir, prevalence = prevalence)
    } else {
        NULL
    }
    pw_nir_lo <- if (is_acc_metric && has_lo) {
        lc_power_at_n(ns, lo_eff, metric, alpha = alpha, p0 = p_nir, prevalence = prevalence)
    } else {
        NULL
    }

    first_n <- function(pw_vec, target_pw) {
        if (is.null(pw_vec) || !any(is.finite(pw_vec))) return(NA_integer_)
        hit <- which(is.finite(pw_vec) & pw_vec >= target_pw)
        if (length(hit) == 0L) return(NA_integer_)
        as.integer(ns[hit[1L]])
    }

    lapply(power_levels, function(pw) {
        pw_val <- as.numeric(pw)
        nu <- first_n(pw_unif, pw_val)
        nu_lo <- if (has_lo) first_n(pw_unif_lo, pw_val) else NA_integer_
        nu_disp <- if (!is.na(nu)) as.character(nu) else paste0(">", n_hi)

        nn <- if (is_acc_metric) first_n(pw_nir, pw_val) else NA_integer_
        nn_lo <- if (is_acc_metric && has_lo) first_n(pw_nir_lo, pw_val) else NA_integer_
        nn_disp <- if (is_acc_metric) {
            if (!is.na(nn)) as.character(nn) else paste0(">", n_hi)
        } else {
            NULL
        }
        req_ev <- if (identical(metric, "CIndex") && !is.na(nu) && is.finite(er) && er > 0) {
            as.integer(ceiling(nu * er))
        } else {
            NULL
        }
        list(
            power = round(pw_val, 4L),
            nStarUniform = if (!is.na(nu)) nu else NULL,
            nStarUniformConservative = if (!is.na(nu_lo)) nu_lo else NULL,
            nStarUniformDisplay = nu_disp,
            nStarNir = if (is_acc_metric && !is.na(nn)) nn else NULL,
            nStarNirConservative = if (is_acc_metric && !is.na(nn_lo)) nn_lo else NULL,
            nStarNirDisplay = nn_disp,
            requiredEvents = req_ev,
            alreadyAchieved = isTRUE(!is.na(nu) && nu <= cur_n)
        )
    })
}

lc_make_stratified_split_and_order <- function(unit_strata, eval_split, min_eval = 2L, min_pool = 4L) {
    m <- length(unit_strata)
    u_st <- sort(unique(unit_strata))
    eval_u <- integer(0)
    pool_u <- integer(0)

    # First guarantee stratum coverage when a stratum has >= 2 units
    by_st <- lapply(u_st, function(st) {
        idx <- which(unit_strata == st)
        if (length(idx) > 1L) idx[sample.int(length(idx))] else idx
    })
    for (idx in by_st) {
        ns <- length(idx)
        if (ns == 1L) {
            pool_u <- c(pool_u, idx)
        } else {
            n_ev_s <- max(1L, min(ns - 1L, as.integer(round(ns * eval_split))))
            eval_u <- c(eval_u, idx[seq_len(n_ev_s)])
            pool_u <- c(pool_u, idx[seq.int(n_ev_s + 1L, ns)])
        }
    }
    target_eval <- max(as.integer(min_eval), min(m - as.integer(min_pool), as.integer(round(m * eval_split))))
    while (length(eval_u) > target_eval) {
        st_cnt <- table(unit_strata[eval_u])
        elig <- names(st_cnt[st_cnt >= 2L])
        if (length(elig) == 0L) break
        pick_st <- elig[which.max(st_cnt[elig])]
        cand <- eval_u[unit_strata[eval_u] == pick_st]
        mv <- cand[length(cand)]
        eval_u <- setdiff(eval_u, mv)
        pool_u <- c(pool_u, mv)
    }
    while (length(eval_u) < target_eval) {
        st_cnt <- table(unit_strata[pool_u])
        elig <- names(st_cnt[st_cnt >= 3L])
        if (length(elig) == 0L) elig <- names(st_cnt[st_cnt >= 2L])
        if (length(elig) == 0L) break
        pick_st <- elig[which.max(st_cnt[elig])]
        cand <- pool_u[unit_strata[pool_u] == pick_st]
        mv <- cand[length(cand)]
        pool_u <- setdiff(pool_u, mv)
        eval_u <- c(eval_u, mv)
    }

    # Build nested proportional-stratified prefix order of pool_u
    p_by_st <- lapply(u_st, function(st) {
        idx <- pool_u[unit_strata[pool_u] == st]
        if (length(idx) > 1L) idx[sample.int(length(idx))] else idx
    })
    p_by_st <- Filter(function(v) length(v) > 0L, p_by_st)
    # Assign evenly spaced progress ranks within each stratum so any prefix matches cohort proportions
    all_items <- integer(0)
    all_keys <- numeric(0)
    seed_items <- integer(0)
    for (idx in p_by_st) {
        seed_items <- c(seed_items, idx[1L])
        if (length(idx) > 1L) {
            rem <- idx[-1L]
            nr <- length(rem)
            keys <- (seq_len(nr) - 0.5) / nr + stats::runif(nr, -1e-4, 1e-4)
            all_items <- c(all_items, rem)
            all_keys <- c(all_keys, keys)
        }
    }
    if (length(seed_items) > 1L) seed_items <- seed_items[sample.int(length(seed_items))]
    pool_ordered <- c(seed_items, all_items[order(all_keys)])
    list(pool = pool_ordered, eval = eval_u)
}

lc_render_plot <- function(models_out, metric, unit_label, pilot_units, alpha, outcome_display, cache_key, cache_dir) {
    emp_rows <- list()
    grid_rows <- list()
    chance_rows <- list()

    for (mo in models_out) {
        ep <- mo$empiricalPoints
        if (is.data.frame(ep) && nrow(ep) > 0L) {
            emp_rows[[length(emp_rows) + 1L]] <- data.frame(
                model = mo$label,
                nTotal = as.numeric(ep$nTotal),
                mean = as.numeric(ep$mean),
                q25 = as.numeric(ep$q25),
                q75 = as.numeric(ep$q75),
                stringsAsFactors = FALSE
            )
        }
        cg <- mo$curveGrid
        if (is.data.frame(cg) && nrow(cg) > 0L) {
            grid_rows[[length(grid_rows) + 1L]] <- data.frame(
                model = mo$label,
                nTotal = as.numeric(cg$nTotal),
                projected = as.numeric(cg$projected),
                lower95 = as.numeric(cg$lower95),
                upper95 = as.numeric(cg$upper95),
                segment = ifelse(as.numeric(cg$nTotal) <= pilot_units, "Observed", "Projected"),
                stringsAsFactors = FALSE
            )
            if (length(chance_rows) == 0L && any(is.finite(cg$chanceUniform))) {
                chance_rows[[1L]] <- data.frame(
                    nTotal = as.numeric(cg$nTotal),
                    chanceUniform = as.numeric(cg$chanceUniform),
                    chanceNir = if ("chanceNir" %in% names(cg)) as.numeric(cg$chanceNir) else NA_real_,
                    stringsAsFactors = FALSE
                )
            }
        }
    }

    emp_df <- if (length(emp_rows) > 0L) do.call(rbind, emp_rows) else data.frame()
    grid_df <- if (length(grid_rows) > 0L) do.call(rbind, grid_rows) else data.frame()
    ch_df <- if (length(chance_rows) > 0L) chance_rows[[1L]] else data.frame()

    if (nrow(emp_df) == 0L && nrow(grid_df) == 0L) {
        p_empty <- ggplot2::ggplot() +
            ggplot2::annotate("text", x = 0.5, y = 0.5, label = "No valid subsample evaluations produced.", size = 4.2, color = "#475569") +
            ggplot2::theme_void()
        return(perm_save_ggplot_pair(p_empty, "lc_curve", cache_key, cache_dir, w = 9.5, h = 5.5))
    }

    palette_vals <- c("#0F766E", "#2563EB", "#D97706", "#7C3AED")
    mod_lvls <- unique(c(as.character(emp_df$model), as.character(grid_df$model)))
    col_map <- stats::setNames(palette_vals[seq_along(mod_lvls)], mod_lvls)

    x_max <- max(c(emp_df$nTotal, grid_df$nTotal, pilot_units), na.rm = TRUE)
    show_extrap <- x_max > (3.0 * pilot_units)
    metric_lbl <- if (identical(metric, "R2")) "R^2" else if (identical(metric, "CIndex")) "C-Index" else if (identical(metric, "BalancedAccuracy")) "Balanced Accuracy" else metric

    p <- ggplot2::ggplot()
    if (show_extrap) {
        p <- p + ggplot2::annotate(
            "rect",
            xmin = 3.0 * pilot_units, xmax = Inf, ymin = -Inf, ymax = Inf,
            fill = "#FEF3C7", alpha = 0.28
        )
    }
    if (nrow(grid_df) > 0L && any(is.finite(grid_df$lower95) & is.finite(grid_df$upper95))) {
        rib_df <- grid_df[is.finite(grid_df$lower95) & is.finite(grid_df$upper95), , drop = FALSE]
        p <- p + ggplot2::geom_ribbon(
            data = rib_df,
            ggplot2::aes(x = nTotal, ymin = lower95, ymax = upper95, fill = model),
            alpha = 0.14, color = NA
        )
    }
    if (nrow(grid_df) > 0L) {
        obs_g <- grid_df[grid_df$segment == "Observed" & is.finite(grid_df$projected), , drop = FALSE]
        prj_g <- grid_df[grid_df$segment == "Projected" & is.finite(grid_df$projected), , drop = FALSE]
        if (nrow(obs_g) > 0L) {
            p <- p + ggplot2::geom_line(data = obs_g, ggplot2::aes(x = nTotal, y = projected, color = model), linewidth = 1.0, linetype = "solid")
        }
        if (nrow(prj_g) > 0L) {
            p <- p + ggplot2::geom_line(data = prj_g, ggplot2::aes(x = nTotal, y = projected, color = model), linewidth = 0.9, linetype = "dashed")
        }
    }
    if (nrow(ch_df) > 0L && any(is.finite(ch_df$chanceUniform))) {
        p <- p + ggplot2::geom_line(
            data = ch_df[is.finite(ch_df$chanceUniform), , drop = FALSE],
            ggplot2::aes(x = nTotal, y = chanceUniform),
            color = "#DC2626", linetype = "dotted", linewidth = 0.75
        )
    }
    if (nrow(ch_df) > 0L && metric %in% c("Accuracy", "BalancedAccuracy") && any(is.finite(ch_df$chanceNir))) {
        if (max(abs(ch_df$chanceNir - ch_df$chanceUniform), na.rm = TRUE) > 1e-3) {
            p <- p + ggplot2::geom_line(
                data = ch_df[is.finite(ch_df$chanceNir), , drop = FALSE],
                ggplot2::aes(x = nTotal, y = chanceNir),
                color = "#9333EA", linetype = "dotdash", linewidth = 0.65
            )
        }
    }
    p <- p + ggplot2::geom_vline(xintercept = pilot_units, linetype = "longdash", color = "#334155", linewidth = 0.6)
    if (show_extrap) {
        p <- p + ggplot2::geom_vline(xintercept = 3.0 * pilot_units, linetype = "dotted", color = "#B45309", linewidth = 0.55)
    }
    if (nrow(emp_df) > 0L) {
        iqr_df <- emp_df[is.finite(emp_df$q25) & is.finite(emp_df$q75), , drop = FALSE]
        if (nrow(iqr_df) > 0L) {
            p <- p + ggplot2::geom_errorbar(
                data = iqr_df,
                ggplot2::aes(x = nTotal, ymin = q25, ymax = q75, color = model),
                width = max(1.0, x_max * 0.012), linewidth = 0.6, alpha = 0.85
            )
        }
        p <- p + ggplot2::geom_point(
            data = emp_df[is.finite(emp_df$mean), , drop = FALSE],
            ggplot2::aes(x = nTotal, y = mean, color = model),
            size = 2.6
        )
    }

    chance_note <- if (metric %in% c("Accuracy", "BalancedAccuracy")) {
        sprintf("Red dotted: Combrisson-Jerbi uniform alpha = %.3g threshold (purple: NIR).", alpha)
    } else if (metric %in% c("AUROC", "CIndex")) {
        "Red dotted: chance reference (0.50)."
    } else if (identical(metric, "R2")) {
        "Red dotted: null reference (R^2 = 0.00)."
    } else {
        "Lower RMSE indicates better predictive error."
    }
    cap_txt <- paste0(
        "Points: subsample mean with IQR bars. Shaded band: 95% bootstrap CI (B = 200). ",
        "Vertical line: current pilot cohort (N = ", pilot_units, " ", unit_label, "). ",
        if (show_extrap) "Shaded amber zone marks >3x pilot extrapolation. " else "",
        chance_note
    )

    p <- p +
        ggplot2::scale_color_manual(values = col_map, name = "Model") +
        ggplot2::scale_fill_manual(values = col_map, name = "Model") +
        ggplot2::labs(
            title = paste0("Learning-Curve Sample-Size Forecast - ", outcome_display),
            subtitle = sprintf("Metric: %s | Inverse power-law projection from pilot N = %d %s (solid: fitted, dashed: projected)", metric_lbl, pilot_units, unit_label),
            x = sprintf("Total Cohort Size (N, %s)", unit_label),
            y = sprintf("Out-of-Subsample %s", metric_lbl),
            caption = cap_txt
        ) +
        ggplot2::theme_minimal(base_size = 11) +
        ggplot2::theme(
            plot.title = ggplot2::element_text(face = "bold", size = 12.5, color = "#0F172A"),
            plot.subtitle = ggplot2::element_text(size = 9.4, color = "#475569", margin = ggplot2::margin(b = 8)),
            plot.caption = ggplot2::element_text(size = 8.0, color = "#64748B", hjust = 0),
            panel.grid.minor = ggplot2::element_blank(),
            legend.position = "top",
            legend.justification = "left",
            plot.margin = ggplot2::margin(12, 16, 10, 12)
        )

    perm_save_ggplot_pair(p, "lc_curve", cache_key, cache_dir, w = 10.0, h = 6.2)
}

lc_build_grant_statement <- function(model_lbl, metric, unit_label, pilot_units, fit_obj, last_pt, power_targets, alpha, event_rate = NA_real_) {
    m_lbl <- if (identical(metric, "R2")) "R^2" else if (identical(metric, "CIndex")) "Harrell C-index" else if (identical(metric, "BalancedAccuracy")) "balanced accuracy" else metric
    cur_txt <- if (is.data.frame(last_pt) && nrow(last_pt) >= 1L && is.finite(last_pt$mean[1L])) {
        sprintf("%.3f (SD %.3f, n_train = %d %s)", last_pt$mean[1L], ifelse(is.finite(last_pt$sd[1L]), last_pt$sd[1L], 0), as.integer(last_pt$nTrain[1L]), unit_label)
    } else {
        "not estimable"
    }
    if (identical(fit_obj$fitStatus, "insufficient_points")) {
        return(sprintf("Pilot learning-curve analysis for %s (N = %d %s; %s = %s) had fewer than 3 estimable subsample points, so inverse power-law forecasting was not performed.", model_lbl, pilot_units, unit_label, m_lbl, cur_txt))
    }
    sgn <- if (identical(fit_obj$direction, "lower_is_better")) "+" else "-"
    fit_txt <- sprintf(
        "f(N) = %.3f %s %.3f * N^(-%.2f) (R^2 = %.2f)",
        fit_obj$a, sgn, fit_obj$b, fit_obj$c, ifelse(is.finite(fit_obj$rSquared), fit_obj$rSquared, 0)
    )
    if (identical(metric, "RMSE")) {
        return(sprintf("Based on repeated stratified nested subsampling of N = %d %s, %s achieved RMSE = %s and followed %s. Because RMSE is scale-dependent, review projected cohort targets directly.", pilot_units, unit_label, model_lbl, cur_txt, fit_txt))
    }
    pt_strs <- vapply(power_targets, function(pt) {
        pw_pct <- as.integer(round(pt$power * 100))
        cons_txt <- if (!is.null(pt$nStarUniformConservative)) sprintf(" (conservative 95%% lower bound: %d)", as.integer(pt$nStarUniformConservative)) else ""
        ev_txt <- if (!is.null(pt$requiredEvents)) sprintf(" [~%d events at %.0f%% event rate]", as.integer(pt$requiredEvents), 100 * event_rate) else ""
        nir_txt <- if (!is.null(pt$nStarNirDisplay)) sprintf("; vs majority-class NIR: %s", pt$nStarNirDisplay) else ""
        sprintf("%d%% power: N* = %s %s%s%s%s", pw_pct, pt$nStarUniformDisplay, unit_label, cons_txt, ev_txt, nir_txt)
    }, character(1))
    any_high <- any(vapply(power_targets, function(pt) is.null(pt$nStarUniform) || pt$nStarUniform > (3.0 * pilot_units), logical(1)))
    flat_note <- if (identical(fit_obj$fitStatus, "flat_signal")) " The empirical curve was relatively flat over the observed range, indicating limited gain from sample size alone without stronger signal or features." else ""
    ext_note <- if (any_high) sprintf(" Projections beyond 3x the pilot size (>%d %s) carry elevated extrapolation uncertainty and should be treated as planning bounds.", as.integer(3L * pilot_units), unit_label) else ""
    sprintf(
        "In repeated stratified nested subsampling of N = %d %s, %s reached out-of-subsample %s of %s, fitting inverse power law %s. At one-sided alpha = %.3g against chance, projected total cohort sizes are %s.%s%s",
        pilot_units, unit_label, model_lbl, m_lbl, cur_txt, fit_txt, alpha,
        paste(pt_strs, collapse = "; "),
        flat_note, ext_note
    )
}

lc_apply_train_batch_adjust <- function(X_tr, X_te, meta_tr, meta_te, batch_config) {
    if (is.null(meta_tr) || is.null(meta_te) || is.null(batch_config) || !isTRUE(batch_config$enabled)) {
        return(list(X_tr = X_tr, X_te = X_te, applied = FALSE))
    }
    if (!exists("pandoraBatchAdjustFit", mode = "function") || !exists("pandoraBatchAdjustApply", mode = "function")) {
        return(list(X_tr = X_tr, X_te = X_te, applied = FALSE))
    }
    res <- tryCatch({
        bfit <- pandoraBatchAdjustFit(
            X_df = as.data.frame(X_tr, check.names = FALSE),
            meta_df = meta_tr,
            batch_col = batch_config$batch_col,
            cov_cols = batch_config$cov_cols,
            method = batch_config$method %||% "eb_combat"
        )
        if (is.null(bfit) || !isTRUE(bfit$enabled)) {
            return(list(X_tr = X_tr, X_te = X_te, applied = FALSE))
        }
        tr_adj <- as.matrix(pandoraBatchAdjustApply(as.data.frame(X_tr, check.names = FALSE), meta_new = meta_tr, fit = bfit))
        te_adj <- as.matrix(pandoraBatchAdjustApply(as.data.frame(X_te, check.names = FALSE), meta_new = meta_te, fit = bfit))
        storage.mode(tr_adj) <- "double"
        storage.mode(te_adj) <- "double"
        if (!all(dim(tr_adj) == dim(X_tr)) || !all(dim(te_adj) == dim(X_te))) {
            return(list(X_tr = X_tr, X_te = X_te, applied = FALSE))
        }
        list(X_tr = tr_adj, X_te = te_adj, applied = TRUE)
    }, error = function(e) list(X_tr = X_tr, X_te = X_te, applied = FALSE))
    res
}

#' @title Run repeated stratified nested subsampling learning-curve & sample-size forecaster
#' @details Caller must complete all DB and disk reads strictly BEFORE calling this function.
run_learning_curve_engine <- function(
    data_df,
    outcome_col,
    levels_y = character(0),
    feature_cols,
    group_vec = NULL,
    caret_specs = list(),
    outcome_mode = "classification",
    outcome_display = NULL,
    time_col = NULL,
    time_display = NULL,
    metric = NULL,
    fractions = c(0.25, 0.40, 0.55, 0.70, 0.85, 1.00),
    repeats = 15L,
    eval_split = 0.25,
    alpha = 0.05,
    power_levels = c(0.80, 0.90),
    target_sizes = c(50L, 100L, 150L, 200L, 300L, 500L),
    scale_mode = "standard",
    seed = 42L,
    batch_meta = NULL,
    batch_config = NULL,
    resample_id = 0L,
    cache_key = NULL,
    cache_dir = NULL,
    write_artifacts = TRUE,
    wall_budget_sec = 60,
    fit_timeout_sec = 10
) {
    t_start <- proc.time()[["elapsed"]]
    warnings_vec <- character(0)

    mode_str <- tolower(trimws(as.character(outcome_mode %||% "classification")[1L]))
    if (!(mode_str %in% c("classification", "regression", "survival"))) mode_str <- "classification"
    outcome_display <- trimws(as.character(outcome_display %||% outcome_col)[1L])
    if (!nzchar(outcome_display)) outcome_display <- outcome_col

    raw_metric <- trimws(as.character(metric %||% "")[1L])
    if (identical(tolower(raw_metric), "rsquared") || identical(raw_metric, "R^2")) raw_metric <- "R2"
    if (identical(tolower(raw_metric), "c-index") || identical(tolower(raw_metric), "c_index") || identical(tolower(raw_metric), "cindex")) raw_metric <- "CIndex"
    if (identical(tolower(raw_metric), "balanced_accuracy") || identical(tolower(raw_metric), "balacc")) raw_metric <- "BalancedAccuracy"
    if (identical(tolower(raw_metric), "acc") || identical(tolower(raw_metric), "accuracy")) raw_metric <- "Accuracy"
    if (identical(tolower(raw_metric), "auroc") || identical(tolower(raw_metric), "auc")) raw_metric <- "AUROC"
    if (identical(tolower(raw_metric), "rmse")) raw_metric <- "RMSE"

    metric_eff <- if (identical(mode_str, "classification")) {
        if (raw_metric %in% c("AUROC", "Accuracy", "BalancedAccuracy")) raw_metric else "AUROC"
    } else if (identical(mode_str, "regression")) {
        if (raw_metric %in% c("R2", "RMSE")) raw_metric else "R2"
    } else {
        "CIndex"
    }
    lower_is_better <- identical(metric_eff, "RMSE")

    repeats <- max(5L, min(30L, as.integer(repeats %||% 15L)[1L]))
    eval_split <- max(0.15, min(0.45, as.numeric(eval_split %||% 0.25)[1L]))
    alpha <- max(0.001, min(0.20, as.numeric(alpha %||% 0.05)[1L]))
    scale_mode <- if (identical(tolower(scale_mode), "pareto")) "pareto" else "standard"
    seed <- as.integer(seed %||% 42L)[1L]

    power_levels <- sort(unique(as.numeric(power_levels)))
    power_levels <- power_levels[is.finite(power_levels) & power_levels >= 0.50 & power_levels <= 0.99]
    if (length(power_levels) == 0L) power_levels <- c(0.80, 0.90)
    if (length(power_levels) > 4L) power_levels <- power_levels[seq_len(4L)]

    target_sizes <- sort(unique(as.integer(round(as.numeric(target_sizes)))))
    target_sizes <- target_sizes[is.finite(target_sizes) & target_sizes >= 10L & target_sizes <= 5000L]
    if (length(target_sizes) == 0L) target_sizes <- c(50L, 100L, 150L, 200L, 300L, 500L)
    if (length(target_sizes) > 10L) target_sizes <- target_sizes[seq_len(10L)]

    feature_cols <- intersect(as.character(feature_cols), names(data_df))
    if (length(feature_cols) == 0L) stop("No valid predictor columns available for learning-curve forecasting.")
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

    has_batch <- !is.null(batch_meta) && is.data.frame(batch_meta) && nrow(batch_meta) == nrow(X_mat) &&
        !is.null(batch_config) && isTRUE(batch_config$enabled)
    g_raw <- if (!is.null(group_vec) && length(group_vec) == nrow(X_mat)) {
        gc <- trimws(as.character(group_vec))
        gc[!nzchar(gc)] <- NA_character_
        gc
    } else {
        NULL
    }

    y_cls <- NULL
    y_num <- NULL
    t_vec <- NULL
    s_norm <- NULL
    n_classes <- 2L
    nir <- 0.5
    prevalence <- 0.5
    event_rate <- NA_real_
    y_sd <- 1.0

    if (identical(mode_str, "classification")) {
        yc <- trimws(as.character(data_df[[outcome_col]]))
        valid_rows <- !is.na(yc) & nzchar(yc)
        X_mat <- X_mat[valid_rows, , drop = FALSE]
        y_cls <- yc[valid_rows]
        if (!is.null(g_raw)) g_raw <- g_raw[valid_rows]
        if (has_batch) batch_meta <- batch_meta[valid_rows, , drop = FALSE]
        present <- unique(y_cls)
        levels_y <- if (length(levels_y) > 0L) unique(c(intersect(as.character(levels_y), present), setdiff(sort(present), as.character(levels_y)))) else sort(present)
        n_classes <- length(levels_y)
        if (n_classes < 2L) stop("Classification learning curve requires at least 2 outcome classes.")
        cnts <- table(factor(y_cls, levels = levels_y))
        nir <- max(as.numeric(cnts)) / sum(as.numeric(cnts))
        prevalence <- if (n_classes == 2L) as.numeric(cnts[levels_y[2L]]) / sum(as.numeric(cnts)) else 1.0 / n_classes
        if (length(caret_specs) == 0L) {
            caret_specs <- list(list(
                modelID = 0L,
                method = "glmnet",
                label = "Ridge (glmnet)",
                bestTune = data.frame(alpha = 0.0, lambda = 0.05),
                hasProb = TRUE,
                library = c("glmnet")
            ))
        }
        if (identical(metric_eff, "AUROC") && !any(vapply(caret_specs, function(ms) isTRUE(ms$hasProb), logical(1)))) {
            metric_eff <- "BalancedAccuracy"
            warnings_vec <- c(warnings_vec, "Selected model(s) do not emit class probabilities; switched learning-curve metric from AUROC to BalancedAccuracy.")
        }
    } else if (identical(mode_str, "regression")) {
        yn <- suppressWarnings(as.numeric(as.character(data_df[[outcome_col]])))
        valid_rows <- is.finite(yn)
        X_mat <- X_mat[valid_rows, , drop = FALSE]
        y_num <- yn[valid_rows]
        if (!is.null(g_raw)) g_raw <- g_raw[valid_rows]
        if (has_batch) batch_meta <- batch_meta[valid_rows, , drop = FALSE]
        y_sd <- stats::sd(y_num)
        if (!is.finite(y_sd) || y_sd <= 1e-12) stop("Regression outcome has zero variance.")
        if (length(caret_specs) == 0L) {
            caret_specs <- list(list(
                modelID = 0L,
                method = "glmnet",
                label = "Ridge (glmnet)",
                bestTune = data.frame(alpha = 0.0, lambda = 0.1),
                hasProb = FALSE,
                library = c("glmnet")
            ))
        }
    } else {
        if (is.null(time_col) || !nzchar(time_col) || !(time_col %in% names(data_df))) {
            stop("Survival time column is required for survival learning-curve forecasting.")
        }
        tr <- suppressWarnings(as.numeric(as.character(data_df[[time_col]])))
        sr <- suppressWarnings(as.numeric(as.character(data_df[[outcome_col]])))
        sf <- sr[is.finite(sr)]
        sn <- if (length(sf) > 0L && all(sf %in% c(1, 2)) && !any(sf == 0)) as.integer(sr - 1L) else as.integer(ifelse(sr > 0, 1L, 0L))
        valid_rows <- is.finite(tr) & tr >= 0 & !is.na(sn) & (sn %in% c(0L, 1L))
        X_mat <- X_mat[valid_rows, , drop = FALSE]
        t_vec <- pmax(tr[valid_rows], 1e-5)
        s_norm <- sn[valid_rows]
        if (!is.null(g_raw)) g_raw <- g_raw[valid_rows]
        if (has_batch) batch_meta <- batch_meta[valid_rows, , drop = FALSE]
        n_ev_tot <- sum(s_norm == 1L)
        if (n_ev_tot < 4L) stop("Survival learning-curve forecasting requires at least 4 observed events.")
        event_rate <- mean(s_norm == 1L)
        if (length(caret_specs) == 0L) {
            caret_specs <- list(list(
                modelID = 0L,
                method = "coxnet",
                engine = "coxnet",
                alpha = 0.0,
                label = "Ridge Cox (coxnet)",
                library = c("survival", "glmnet")
            ))
        }
    }

    pilot_rows <- nrow(X_mat)
    u_non_na_g <- if (!is.null(g_raw)) unique(g_raw[!is.na(g_raw)]) else character(0)
    use_group <- isTRUE(!is.null(g_raw) && length(u_non_na_g) >= 3L)
    if (use_group) {
        na_m <- is.na(g_raw)
        if (any(na_m)) g_raw[na_m] <- paste0("__ungrouped_", seq_len(sum(na_m)))
        unit_ids <- unique(g_raw)
        unit_rows_list <- lapply(unit_ids, function(u) which(g_raw == u))
        unit_label <- "donors"
    } else {
        unit_ids <- as.character(seq_len(pilot_rows))
        unit_rows_list <- as.list(seq_len(pilot_rows))
        unit_label <- "samples"
    }
    pilot_units <- length(unit_ids)
    avg_rows_per_unit <- round(pilot_rows / max(1L, pilot_units), 3L)
    if (pilot_units < 8L) {
        stop(sprintf("Learning-curve forecasting requires at least 8 %s (found %d).", unit_label, pilot_units))
    }

    # Unit-level stratification label
    unit_strata <- if (identical(mode_str, "classification")) {
        vapply(unit_rows_list, function(ri) {
            tb <- table(y_cls[ri])
            names(tb)[which.max(tb)]
        }, character(1))
    } else if (identical(mode_str, "survival")) {
        vapply(unit_rows_list, function(ri) {
            if (any(s_norm[ri] == 1L)) "1" else "0"
        }, character(1))
    } else {
        um <- vapply(unit_rows_list, function(ri) mean(y_num[ri]), numeric(1))
        nu <- length(unique(um))
        if (nu >= 3L) {
            br <- unique(stats::quantile(um, probs = seq(0, 1, length.out = min(5L, max(3L, floor(pilot_units / 4L)))), names = FALSE))
            if (length(br) >= 2L) as.character(cut(um, breaks = br, include.lowest = TRUE, labels = FALSE)) else rep("1", pilot_units)
        } else {
            rep("1", pilot_units)
        }
    }

    min_eval_u <- if (identical(mode_str, "classification")) max(2L, n_classes) else 2L
    min_pool_u <- if (identical(mode_str, "classification")) max(4L, 2L * n_classes) else 4L
    if (pilot_units < (min_eval_u + min_pool_u)) {
        stop(sprintf("Cohort size (%d %s) is too small to allocate stratified training and evaluation slices.", pilot_units, unit_label))
    }
    n_eval_units <- max(min_eval_u, min(pilot_units - min_pool_u, as.integer(round(pilot_units * eval_split))))
    n_pool_units <- pilot_units - n_eval_units

    fracs_in <- sort(unique(as.numeric(fractions)))
    fracs_in <- fracs_in[is.finite(fracs_in) & fracs_in > 0.1 & fracs_in <= 1.0]
    if (length(fracs_in) == 0L) fracs_in <- c(0.25, 0.40, 0.55, 0.70, 0.85, 1.00)
    if (pilot_units < 16L) {
        fracs_in <- c(0.50, 0.65, 0.80, 1.00)
        warnings_vec <- c(warnings_vec, sprintf("Small cohort (%d %s < 16): adjusted subsampling fractions to c(0.50, 0.65, 0.80, 1.00).", pilot_units, unit_label))
    }

    min_tr_u <- if (identical(mode_str, "classification")) {
        max(4L, 2L * n_classes)
    } else if (identical(mode_str, "survival")) {
        max(4L, min(n_pool_units - 2L, as.integer(ceiling(2.5 / max(event_rate, 0.15)))))
    } else {
        4L
    }
    raw_n_tr <- as.integer(round(n_pool_units * fracs_in))
    raw_n_tr[abs(fracs_in - 1.0) < 1e-6] <- n_pool_units
    feas_mask <- raw_n_tr >= min_tr_u & raw_n_tr <= n_pool_units
    grid_n_tr <- raw_n_tr[feas_mask]
    grid_frac <- fracs_in[feas_mask]
    keep_dup <- !duplicated(grid_n_tr)
    grid_n_tr <- grid_n_tr[keep_dup]
    grid_frac <- grid_frac[keep_dup]
    if (length(grid_n_tr) < 3L) {
        grid_n_tr <- sort(unique(as.integer(round(seq(min(min_tr_u, n_pool_units), n_pool_units, length.out = min(4L, max(1L, n_pool_units - min_tr_u + 1L)))))))
        grid_frac <- round(grid_n_tr / n_pool_units, 4L)
    }
    grid_n_tot <- as.integer(round(grid_n_tr / (1.0 - eval_split)))
    grid_n_tot[grid_n_tr == n_pool_units] <- pilot_units

    # Enforce group-disjointness via pandoraGroupFolds compatibility check metadata
    if (use_group && exists("pandoraGroupFolds", mode = "function")) {
        invisible(tryCatch(
            pandoraGroupFolds(group = g_raw, y = if (identical(mode_str, "classification")) factor(y_cls, levels = levels_y) else if (identical(mode_str, "survival")) factor(s_norm) else y_num, k = max(2L, min(3L, pilot_units)), repeats = 1L),
            error = function(e) NULL
        ))
    }

    eval_single_model <- function(X_tr, tr_rows, X_te, te_rows, ms) {
        res_m <- tryCatch(
            R.utils::withTimeout(
                {
                    if (identical(mode_str, "classification")) {
                        cf <- run_caret_fold(X_tr, y_cls[tr_rows], X_te, y_cls[te_rows], levels_y, ms, scale_mode = scale_mode)
                        val <- if (identical(metric_eff, "AUROC")) {
                            cf$AUROC
                        } else if (identical(metric_eff, "Accuracy")) {
                            cf$Acc
                        } else {
                            if (is.finite(cf$Sens) && is.finite(cf$Spec)) 0.5 * (cf$Sens + cf$Spec) else NA_real_
                        }
                        list(score = as.numeric(val)[1L], timed_out = FALSE)
                    } else if (identical(mode_str, "regression")) {
                        rf <- run_regression_model_fold(X_tr, y_num[tr_rows], X_te, y_num[te_rows], ms, scale_mode = scale_mode)
                        val <- if (identical(metric_eff, "RMSE")) rf$RMSE else rf$Rsquared
                        list(score = as.numeric(val)[1L], timed_out = FALSE)
                    } else {
                        sf <- run_survival_model_fold(X_tr, t_vec[tr_rows], s_norm[tr_rows], X_te, t_vec[te_rows], s_norm[te_rows], ms, scale_mode = scale_mode, uniform_null = FALSE)
                        list(score = as.numeric(sf$CIndex)[1L], timed_out = FALSE)
                    }
                },
                elapsed = fit_timeout_sec,
                cpu = Inf,
                onTimeout = "error"
            ),
            TimeoutException = function(e) list(score = NA_real_, timed_out = TRUE),
            error = function(e) list(score = NA_real_, timed_out = grepl("elapsed time limit|timeout", conditionMessage(e), ignore.case = TRUE))
        )
        res_m
    }

    run_one_repeat <- function(r_idx) {
        if ((proc.time()[["elapsed"]] - t_start) >= wall_budget_sec) {
            return(list(rows = NULL, truncated = TRUE, batch_applied = FALSE, timeouts = 0L))
        }
        set.seed(seed + as.integer(r_idx) * 1009L)
        sp <- lc_make_stratified_split_and_order(unit_strata, eval_split = eval_split, min_eval = min_eval_u, min_pool = min_pool_u)
        te_rows <- unlist(unit_rows_list[sp$eval], use.names = FALSE)
        pool_ord <- sp$pool
        truncated <- FALSE
        batch_used <- FALSE
        timeout_cnt <- 0L
        out_rows <- list()

        for (gi in seq_along(grid_n_tr)) {
            if ((proc.time()[["elapsed"]] - t_start) >= wall_budget_sec) {
                truncated <- TRUE
                break
            }
            n_tr_u <- min(grid_n_tr[gi], length(pool_ord))
            tr_units <- pool_ord[seq_len(n_tr_u)]
            tr_rows <- unlist(unit_rows_list[tr_units], use.names = FALSE)
            if (length(tr_rows) < 4L || length(te_rows) < 2L) next

            X_tr_cur <- X_mat[tr_rows, , drop = FALSE]
            X_te_cur <- X_mat[te_rows, , drop = FALSE]
            if (has_batch) {
                adj <- lc_apply_train_batch_adjust(
                    X_tr_cur, X_te_cur,
                    batch_meta[tr_rows, , drop = FALSE],
                    batch_meta[te_rows, , drop = FALSE],
                    batch_config
                )
                X_tr_cur <- adj$X_tr
                X_te_cur <- adj$X_te
                if (isTRUE(adj$applied)) batch_used <- TRUE
            }

            for (ms in caret_specs) {
                if ((proc.time()[["elapsed"]] - t_start) >= wall_budget_sec) {
                    truncated <- TRUE
                    break
                }
                ev <- eval_single_model(X_tr_cur, tr_rows, X_te_cur, te_rows, ms)
                if (isTRUE(ev$timed_out)) timeout_cnt <- timeout_cnt + 1L
                out_rows[[length(out_rows) + 1L]] <- data.frame(
                    repeatId = as.integer(r_idx),
                    modelID = as.integer(ms$modelID %||% 0L),
                    label = as.character(ms$label %||% ms$method),
                    fraction = as.numeric(grid_frac[gi]),
                    nTrain = as.integer(grid_n_tr[gi]),
                    nTotal = as.integer(grid_n_tot[gi]),
                    score = as.numeric(ev$score),
                    stringsAsFactors = FALSE
                )
            }
        }
        list(
            rows = if (length(out_rows) > 0L) do.call(rbind, out_rows) else NULL,
            truncated = truncated,
            batch_applied = batch_used,
            timeouts = timeout_cnt
        )
    }

    max_c <- suppressWarnings(as.integer(Sys.getenv("PANDORA_MAX_CORES", "6"))[1L])
    if (is.na(max_c) || max_c < 1L) max_c <- 6L
    avail_c <- suppressWarnings(parallel::detectCores(logical = FALSE))
    if (is.na(avail_c) || avail_c < 1L) avail_c <- 1L
    cpu_cores <- max(1L, min(max_c, avail_c, repeats))

    raw_reps <- if (cpu_cores > 1L) {
        parallel::mclapply(seq_len(repeats), run_one_repeat, mc.cores = cpu_cores, mc.set.seed = FALSE)
    } else {
        lapply(seq_len(repeats), run_one_repeat)
    }
    valid_mask <- vapply(raw_reps, function(el) is.list(el) && !inherits(el, "try-error"), logical(1))
    if (!any(valid_mask)) stop("All learning-curve subsampling workers failed.")
    ok_reps <- raw_reps[valid_mask]
    truncated_by_budget <- any(vapply(ok_reps, function(el) isTRUE(el$truncated), logical(1)))
    batch_refit_applied <- any(vapply(ok_reps, function(el) isTRUE(el$batch_applied), logical(1)))
    total_timeouts <- sum(vapply(ok_reps, function(el) as.integer(el$timeouts %||% 0L), integer(1)))
    if (truncated_by_budget) {
        warnings_vec <- c(warnings_vec, sprintf("Reached the %ds cooperative runtime budget; curves summarize completed subsample fits.", as.integer(wall_budget_sec)))
    }
    if (total_timeouts > 0L) {
        warnings_vec <- c(warnings_vec, sprintf("%d individual model fit(s) exceeded the %ds timeout and were skipped.", as.integer(total_timeouts), as.integer(fit_timeout_sec)))
    }

    row_dfs <- Filter(function(d) is.data.frame(d) && nrow(d) > 0L, lapply(ok_reps, `[[`, "rows"))
    if (length(row_dfs) == 0L) stop("No valid subsample evaluations completed within the allotted runtime.")
    all_scores_df <- do.call(rbind, row_dfs)
    rownames(all_scores_df) <- NULL

    p_unif <- 1.0 / max(2L, n_classes)
    lo_g <- min(c(grid_n_tot, pilot_units), na.rm = TRUE)
    hi_g <- max(c(grid_n_tot, pilot_units, target_sizes), na.rm = TRUE)
    curve_grid_n <- sort(unique(as.integer(round(exp(seq(log(max(4, lo_g)), log(max(hi_g, lo_g + 4)), length.out = 40L))))))
    if (length(curve_grid_n) > 40L) {
        curve_grid_n <- curve_grid_n[as.integer(round(seq(1, length(curve_grid_n), length.out = 40L)))]
    }
    # Ensure pilot_units lies cleanly inside grid for observed/projected line continuity
    if (!(pilot_units %in% curve_grid_n) && pilot_units >= lo_g && pilot_units <= hi_g) {
        curve_grid_n <- sort(unique(c(curve_grid_n, pilot_units)))
    }

    ch_unif_grid <- lc_round_num(lc_chance_threshold(curve_grid_n, metric_eff, alpha = alpha, p0 = p_unif), 5L)
    ch_nir_grid <- if (metric_eff %in% c("Accuracy", "BalancedAccuracy")) {
        lc_round_num(lc_chance_threshold(curve_grid_n, metric_eff, alpha = alpha, p0 = nir), 5L)
    } else {
        rep(NA_real_, length(curve_grid_n))
    }
    ch_unif_tgt <- lc_round_num(lc_chance_threshold(target_sizes, metric_eff, alpha = alpha, p0 = p_unif), 5L)
    ch_nir_tgt <- if (metric_eff %in% c("Accuracy", "BalancedAccuracy")) {
        lc_round_num(lc_chance_threshold(target_sizes, metric_eff, alpha = alpha, p0 = nir), 5L)
    } else {
        rep(NA_real_, length(target_sizes))
    }

    models_out <- list()
    export_rows <- list()

    for (mi in seq_along(caret_specs)) {
        ms <- caret_specs[[mi]]
        m_lbl <- as.character(ms$label %||% ms$method)
        sub_m <- all_scores_df[all_scores_df$label == m_lbl, , drop = FALSE]

        emp_rows <- list()
        rep_scores_list <- list()
        w_vec <- numeric(0)
        for (gi in seq_along(grid_n_tr)) {
            vals <- sub_m$score[sub_m$nTrain == grid_n_tr[gi]]
            fin <- vals[is.finite(vals)]
            n_ok <- length(fin)
            mn <- if (n_ok >= 1L) mean(fin) else NA_real_
            sd_v <- if (n_ok >= 2L) stats::sd(fin) else NA_real_
            med_v <- if (n_ok >= 1L) stats::median(fin) else NA_real_
            q25_v <- if (n_ok >= 1L) as.numeric(stats::quantile(fin, 0.25, names = FALSE)) else NA_real_
            q75_v <- if (n_ok >= 1L) as.numeric(stats::quantile(fin, 0.75, names = FALSE)) else NA_real_
            emp_rows[[gi]] <- data.frame(
                fraction = round(as.numeric(grid_frac[gi]), 4L),
                nTrain = as.integer(grid_n_tr[gi]),
                nTotal = as.integer(grid_n_tot[gi]),
                nOk = as.integer(n_ok),
                mean = lc_round_num(mn, 5L),
                sd = lc_round_num(sd_v, 5L),
                median = lc_round_num(med_v, 5L),
                q25 = lc_round_num(q25_v, 5L),
                q75 = lc_round_num(q75_v, 5L),
                stringsAsFactors = FALSE
            )
            rep_scores_list[[gi]] <- fin
            var_floor <- if (isTRUE(lower_is_better)) max((0.02 * max(y_sd, 1e-3))^2, 1e-4) else 1e-4
            w_vec[gi] <- if (n_ok >= 1L) n_ok / max(if (is.finite(sd_v)) sd_v^2 else var_floor, var_floor) else 0.0
        }
        emp_df <- do.call(rbind, emp_rows)
        fit_obj <- fit_inverse_power_law(
            n_vals = emp_df$nTotal,
            y_vals = emp_df$mean,
            w_vals = w_vec,
            lower_is_better = lower_is_better,
            metric = metric_eff,
            y_sd = y_sd,
            repeat_scores_by_n = rep_scores_list,
            grid_n = curve_grid_n,
            target_sizes = target_sizes,
            B = 200L,
            seed = seed + mi * 101L
        )

        fin_emp <- emp_df[emp_df$nOk >= 1L & is.finite(emp_df$mean), , drop = FALSE]
        last_pt <- if (nrow(fin_emp) >= 1L) fin_emp[nrow(fin_emp), , drop = FALSE] else data.frame()
        pilot_se_surv <- if (identical(metric_eff, "CIndex") && nrow(last_pt) >= 1L && is.finite(last_pt$sd[1L]) && last_pt$sd[1L] > 1e-4) {
            as.numeric(last_pt$sd[1L])
        } else {
            NA_real_
        }

        pw_targets <- solve_min_sample_size(
            curve_fn = fit_obj$curveFn,
            lo95_fn = fit_obj$lo95Fn,
            metric = metric_eff,
            alpha = alpha,
            power_levels = power_levels,
            n_classes = n_classes,
            nir = nir,
            prevalence = prevalence,
            pilot_n = if (identical(metric_eff, "CIndex") && is.finite(pilot_se_surv)) n_eval_units else pilot_units,
            pilot_se = pilot_se_surv,
            event_rate = event_rate,
            n_min = 10L,
            n_max = 5000L,
            pilot_current_units = pilot_units
        )

        grid_df <- data.frame(
            nTrain = as.integer(round(curve_grid_n * (1.0 - eval_split))),
            nTotal = as.integer(curve_grid_n),
            projected = lc_round_num(fit_obj$gridPred, 5L),
            lower95 = lc_round_num(fit_obj$gridLo95, 5L),
            upper95 = lc_round_num(fit_obj$gridHi95, 5L),
            chanceUniform = ch_unif_grid,
            chanceNir = ch_nir_grid,
            stringsAsFactors = FALSE
        )

        pw_tgt_unif <- lc_power_at_n(
            target_sizes, fit_obj$targetPred, metric_eff,
            alpha = alpha, p0 = p_unif, prevalence = prevalence,
            pilot_n = if (identical(metric_eff, "CIndex") && is.finite(pilot_se_surv)) n_eval_units else pilot_units,
            pilot_se = pilot_se_surv, event_rate = event_rate
        )
        proj_df <- data.frame(
            targetSize = as.integer(target_sizes),
            nTotal = as.integer(target_sizes),
            nTrain = as.integer(round(target_sizes * (1.0 - eval_split))),
            projected = lc_round_num(fit_obj$targetPred, 5L),
            lower95 = lc_round_num(fit_obj$targetLo95, 5L),
            upper95 = lc_round_num(fit_obj$targetHi95, 5L),
            chanceUniform = ch_unif_tgt,
            chanceNir = ch_nir_tgt,
            powerUniform = lc_round_num(pw_tgt_unif, 4L),
            highExtrapolation = as.logical(target_sizes > (3.0 * pilot_units)),
            stringsAsFactors = FALSE
        )

        grant_txt <- lc_build_grant_statement(m_lbl, metric_eff, unit_label, pilot_units, fit_obj, last_pt, pw_targets, alpha, event_rate = event_rate)

        models_out[[mi]] <- list(
            modelID = as.integer(ms$modelID %||% 0L),
            method = as.character(ms$method),
            label = m_lbl,
            empiricalPoints = emp_df,
            fit = list(
                status = fit_obj$fitStatus,
                a = lc_round_scalar(fit_obj$a, 5L),
                b = lc_round_scalar(fit_obj$b, 5L),
                c = lc_round_scalar(fit_obj$c, 5L),
                rSquared = lc_round_scalar(fit_obj$rSquared, 5L),
                rmse = lc_round_scalar(fit_obj$fitRmse, 5L),
                direction = fit_obj$direction,
                nBootOk = fit_obj$nBootOk
            ),
            curveGrid = grid_df,
            projections = proj_df,
            powerTargets = pw_targets,
            grantStatement = grant_txt
        )

        export_rows[[length(export_rows) + 1L]] <- data.frame(
            rowType = "empirical",
            model = m_lbl,
            metric = metric_eff,
            fraction = emp_df$fraction,
            nTrain = emp_df$nTrain,
            nTotal = emp_df$nTotal,
            nOk = emp_df$nOk,
            value = emp_df$mean,
            sd = emp_df$sd,
            lower = emp_df$q25,
            upper = emp_df$q75,
            chanceUniform = lc_round_num(lc_chance_threshold(emp_df$nTotal, metric_eff, alpha = alpha, p0 = p_unif), 5L),
            powerUniform = NA_real_,
            highExtrapolation = FALSE,
            stringsAsFactors = FALSE
        )
        export_rows[[length(export_rows) + 1L]] <- data.frame(
            rowType = "projection",
            model = m_lbl,
            metric = metric_eff,
            fraction = NA_real_,
            nTrain = proj_df$nTrain,
            nTotal = proj_df$nTotal,
            nOk = NA_integer_,
            value = proj_df$projected,
            sd = NA_real_,
            lower = proj_df$lower95,
            upper = proj_df$upper95,
            chanceUniform = proj_df$chanceUniform,
            powerUniform = proj_df$powerUniform,
            highExtrapolation = proj_df$highExtrapolation,
            stringsAsFactors = FALSE
        )
    }

    cj_pilot <- NULL
    cj_curve <- NULL
    if (identical(mode_str, "classification") && exists("compute_cj_thresholds", mode = "function")) {
        top_obs <- tryCatch({
            ep0 <- models_out[[1L]]$empiricalPoints
            vals <- ep0$mean[is.finite(ep0$mean)]
            if (length(vals) > 0L) vals[length(vals)] else NA_real_
        }, error = function(e) NA_real_)
        cj_pilot <- compute_cj_thresholds(pilot_units, n_classes, nir = nir, observed_acc = if (metric_eff %in% c("Accuracy", "BalancedAccuracy")) top_obs else NA_real_)
        if (exists("build_cj_curve", mode = "function")) {
            cj_curve <- build_cj_curve(hi_g, n_classes, nir = nir)
        }
    }

    if (is.null(cache_dir) || !nzchar(cache_dir)) {
        cache_dir <- perm_resolve_cache_dir()
    }
    if (is.null(cache_key) || !nzchar(cache_key)) {
        cache_key <- digest::digest(list(rid = resample_id, mode = mode_str, metric = metric_eff, seed = seed, n = pilot_units), algo = "md5")
    }
    csv_hash <- paste0("lc_forecast_", cache_key)
    csv_path <- file.path(cache_dir, paste0(csv_hash, ".csv"))
    svg_hash <- paste0("lc_curve_", cache_key)
    svg_path <- file.path(cache_dir, paste0(svg_hash, ".svg"))

    plot_svg <- NULL
    plot_png <- NULL
    plot_png_uri <- NULL
    if (isTRUE(write_artifacts)) {
        export_df <- do.call(rbind, export_rows)
        rownames(export_df) <- NULL
        perm_atomic_write_csv(export_df, csv_path)
        pair <- lc_render_plot(models_out, metric_eff, unit_label, pilot_units, alpha, outcome_display, cache_key, cache_dir)
        plot_svg <- pair$svg
        plot_png <- pair$png
        if (!is.null(plot_png) && nzchar(plot_png)) {
            plot_png_uri <- if (startsWith(plot_png, "data:image/")) plot_png else paste0("data:image/png;base64,", plot_png)
        }
    }

    list(
        resampleID = as.integer(resample_id),
        outcomeMode = mode_str,
        outcomeColumn = outcome_col,
        outcomeDisplay = outcome_display,
        timeColumn = if (identical(mode_str, "survival")) time_col else NULL,
        timeDisplay = if (identical(mode_str, "survival")) as.character(time_display %||% time_col)[1L] else NULL,
        outcomeClasses = I(as.character(levels_y)),
        metric = metric_eff,
        direction = if (lower_is_better) "lower_is_better" else "higher_is_better",
        unitLabel = unit_label,
        groupBlocked = isTRUE(use_group),
        batchRefitApplied = isTRUE(batch_refit_applied),
        pilotUnits = as.integer(pilot_units),
        pilotRows = as.integer(pilot_rows),
        avgRowsPerUnit = avg_rows_per_unit,
        poolUnits = as.integer(n_pool_units),
        evalUnits = as.integer(n_eval_units),
        numClasses = if (identical(mode_str, "classification")) as.integer(n_classes) else NULL,
        majorityClassNIR = if (identical(mode_str, "classification")) round(nir, 5L) else NULL,
        prevalence = if (identical(mode_str, "classification")) round(prevalence, 5L) else NULL,
        eventRate = if (identical(mode_str, "survival")) round(event_rate, 5L) else NULL,
        params = list(
            fractions = I(as.numeric(grid_frac)),
            nTrainGrid = I(as.integer(grid_n_tr)),
            nTotalGrid = I(as.integer(grid_n_tot)),
            repeats = as.integer(repeats),
            evalSplit = round(eval_split, 4L),
            alpha = alpha,
            powerLevels = I(as.numeric(power_levels)),
            targetSizes = I(as.integer(target_sizes)),
            scaleMode = scale_mode,
            seed = as.integer(seed),
            coresUsed = as.integer(cpu_cores)
        ),
        truncatedByBudget = isTRUE(truncated_by_budget),
        elapsedSec = round(proc.time()[["elapsed"]] - t_start, 2L),
        chanceThresholds = cj_pilot,
        cjCurve = cj_curve,
        models = models_out,
        plots = list(
            learningCurve = plot_svg,
            learningCurvePng = plot_png,
            learningCurvePngDataUri = plot_png_uri
        ),
        plotSvgHash = if (isTRUE(write_artifacts) && file.exists(svg_path)) svg_hash else NULL,
        plotPngDataUri = plot_png_uri,
        saveCsvHash = if (isTRUE(write_artifacts) && file.exists(csv_path)) csv_hash else NULL,
        warnings = I(unique(as.character(warnings_vec)))
    )
}
