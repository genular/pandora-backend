corTest <- function(mat, conf.level = 0.95, method = "pearson") {
    mat <- as.matrix(mat)
    storage.mode(mat) <- "double"
    n <- ncol(mat)
    p.mat <- lowCI.mat <- uppCI.mat <- matrix(NA_real_, n, n)
    if (!is.null(colnames(mat))) {
        rownames(p.mat) <- colnames(p.mat) <- colnames(mat)
        rownames(lowCI.mat) <- colnames(lowCI.mat) <- colnames(mat)
        rownames(uppCI.mat) <- colnames(uppCI.mat) <- colnames(mat)
    }

    if (n < 1L) {
        return(list(p.mat, lowCI.mat, uppCI.mat))
    }

    diag(p.mat) <- 0
    diag(lowCI.mat) <- diag(uppCI.mat) <- 1

    valid_methods <- c("pearson", "kendall", "spearman")
    if (is.null(method) || length(method) == 0L || !(method %in% valid_methods)) {
        method <- "pearson"
    }
    if (!is.numeric(conf.level) || length(conf.level) != 1L || !is.finite(conf.level) || conf.level <= 0 || conf.level >= 1) {
        conf.level <- 0.95
    }

    if (n < 2L) {
        return(list(p.mat, lowCI.mat, uppCI.mat))
    }

    # Replace non-finite values with NA so pairwise counts and correlations stay consistent
    if (any(!is.finite(mat) & !is.na(mat))) {
        mat[!is.finite(mat)] <- NA_real_
    }

    # Keep exact cor.test() fallback for Kendall only when p <= 80
    if (identical(method, "kendall") && n <= 80L) {
        for (i in seq_len(n - 1L)) {
            for (j in seq(i + 1L, n)) {
                try({
                    tmp <- suppressWarnings(stats::cor.test(
                        mat[, i],
                        mat[, j],
                        conf.level = conf.level,
                        method = "kendall"
                    ))
                    p.mat[i, j] <- p.mat[j, i] <- as.numeric(tmp$p.value)
                }, silent = TRUE)
            }
        }
        return(list(p.mat, lowCI.mat, uppCI.mat))
    }

    # Fast vectorized matrix math (1000x faster than nested O(P^2) cor.test() loop)
    if (anyNA(mat)) {
        valid_ind <- (!is.na(mat)) * 1.0
        n_mat <- crossprod(valid_ind)
    } else {
        n_mat <- matrix(as.double(nrow(mat)), nrow = n, ncol = n)
    }

    cor_mat <- suppressWarnings(stats::cor(mat, use = "pairwise.complete.obs", method = method))

    if (identical(method, "kendall")) {
        # Asymptotic normal approximation for Kendall's tau when p > 80
        valid_mask <- is.finite(cor_mat) & (n_mat >= 3)
        var_tau <- (2 * (2 * n_mat + 5)) / pmax(9 * n_mat * (n_mat - 1), 1)
        z_stat <- cor_mat / sqrt(pmax(var_tau, 1e-15))
        p_calc <- 2 * stats::pnorm(-abs(z_stat))
        p_calc[!valid_mask] <- NA_real_
        diag(p_calc) <- 0
        p.mat[] <- p_calc
    } else {
        # Exact t-test for Pearson and standard asymptotic t-approximation for Spearman
        df <- n_mat - 2
        r_clamped <- pmax(pmin(cor_mat, 1 - 1e-12), -1 + 1e-12)
        t_stat <- r_clamped * sqrt(pmax(df, 1) / pmax(1 - r_clamped^2, 1e-15))
        p_calc <- 2 * stats::pt(-abs(t_stat), df = pmax(df, 1))
        invalid_mask <- !is.finite(cor_mat) | (n_mat < 3)
        if (any(invalid_mask)) {
            p_calc[invalid_mask] <- NA_real_
        }
        diag(p_calc) <- 0
        p.mat[] <- p_calc

        # Vectorized Fisher's z confidence intervals for Pearson (matches stats::cor.test.default)
        if (identical(method, "pearson")) {
            ci_ok <- is.finite(cor_mat) & (n_mat >= 4)
            if (any(ci_ok)) {
                z_crit <- stats::qnorm((1 + conf.level) / 2)
                r_ci <- pmax(pmin(cor_mat, 1 - 1e-15), -1 + 1e-15)
                z_val <- atanh(r_ci)
                se_val <- 1 / sqrt(pmax(n_mat - 3, 1))
                lo_calc <- tanh(z_val - z_crit * se_val)
                hi_calc <- tanh(z_val + z_crit * se_val)
                exact_one <- ci_ok & (abs(cor_mat) >= 1)
                if (any(exact_one)) {
                    lo_calc[exact_one] <- sign(cor_mat[exact_one])
                    hi_calc[exact_one] <- sign(cor_mat[exact_one])
                }
                lowCI.mat[ci_ok] <- lo_calc[ci_ok]
                uppCI.mat[ci_ok] <- hi_calc[ci_ok]
            }
            diag(lowCI.mat) <- 1
            diag(uppCI.mat) <- 1
        }
    }

    return(list(p.mat, lowCI.mat, uppCI.mat))
}

adjustCorPMatrix <- function(p.mat, method = "BH") {
    p.mat <- as.matrix(p.mat)
    n <- nrow(p.mat)
    if (n < 2L || ncol(p.mat) != n) {
        return(p.mat)
    }
    adj.mat <- matrix(NA_real_, nrow = n, ncol = n, dimnames = dimnames(p.mat))
    diag(adj.mat) <- 0
    # Adjust ONLY the unique n*(n-1)/2 upper-triangular pairwise hypotheses (not duplicates or diagonal!)
    upper_idx <- upper.tri(p.mat, diag = FALSE)
    p_upper <- p.mat[upper_idx]
    p_adj <- rep(NA_real_, length(p_upper))
    finite_mask <- is.finite(p_upper)
    if (any(finite_mask)) {
        p_adj[finite_mask] <- stats::p.adjust(p_upper[finite_mask], method = method)
    }
    adj.mat[upper_idx] <- p_adj
    adj.mat[lower.tri(adj.mat, diag = FALSE)] <- t(adj.mat)[lower.tri(adj.mat, diag = FALSE)]
    return(adj.mat)
}
