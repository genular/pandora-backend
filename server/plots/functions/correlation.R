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

    if (n >= 2L) {
        for (i in seq_len(n - 1L)) {
            for (j in seq(i + 1L, n)) {
                try({
                    tmp <- suppressWarnings(stats::cor.test(
                        mat[, i],
                        mat[, j],
                        conf.level = conf.level,
                        method = method
                    ))

                    p.mat[i, j] <- p.mat[j, i] <- as.numeric(tmp$p.value)
                    # Spearman & Kendall cor.test() do not return conf.int (tmp$conf.int is NULL)
                    if (!is.null(tmp$conf.int) && length(tmp$conf.int) >= 2L) {
                        lowCI.mat[i, j] <- lowCI.mat[j, i] <- as.numeric(tmp$conf.int[1])
                        uppCI.mat[i, j] <- uppCI.mat[j, i] <- as.numeric(tmp$conf.int[2])
                    }
                }, silent = TRUE)
            }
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
