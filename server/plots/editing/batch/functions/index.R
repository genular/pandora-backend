# Reusable exploratory batch & metadata variance audit engine (Point 2B):
# PCA, PVCA-lite (Type II SS via car::Anova with aliased sequential fallback),
# marginal PERMANOVA (vegan::adonis2), pairwise confounding matrix, and
# before-vs-after exploratory preview reusing cron/functions/batchAdjust.R.
#
# Never builds formulas from raw user headers: all modeling columns are
# mapped to synthetic safe aliases (.__f1, .__f2, ...) using stats::reformulate().

if (!exists("pandoraBatchAdjustFit", mode = "function")) {
    .bv_backend_env <- trimws(Sys.getenv("APP_DIR_BACKEND", unset = ""))
    .bv_adjust_candidates <- c(
        "cron/functions/batchAdjust.R",
        "../../cron/functions/batchAdjust.R",
        "../../../../cron/functions/batchAdjust.R",
        if (nzchar(.bv_backend_env)) file.path(.bv_backend_env, "cron/functions/batchAdjust.R") else character(0)
    )
    .bv_adjust_path <- .bv_adjust_candidates[file.exists(.bv_adjust_candidates)][1L]
    if (!is.na(.bv_adjust_path) && nzchar(.bv_adjust_path)) {
        source(.bv_adjust_path)
    }
    rm(.bv_backend_env, .bv_adjust_candidates, .bv_adjust_path)
}

.bv_ascii <- function(x) {
    if (is.null(x) || length(x) == 0L) return(character(0))
    s <- as.character(x)
    s[is.na(s)] <- ""
    s <- gsub("[\u2010\u2011\u2012\u2013\u2014\u2212]", "-", s)
    s <- gsub("[\u2192\u2794]", "->", s)
    s <- gsub("[\u2194]", "<->", s)
    s <- gsub("[\r\n\t]+", " ", s)
    out <- suppressWarnings(iconv(s, from = "", to = "ASCII//TRANSLIT", sub = "_"))
    bad <- is.na(out)
    if (any(bad)) out[bad] <- gsub("[^ -~]", "_", s[bad])
    gsub("[^ -~]", "_", out)
}

.bv_validation_error <- function(msg) {
    structure(
        list(message = as.character(msg)[1L], call = NULL),
        class = c("pandora_validation_error", "error", "condition")
    )
}

.bv_safe_num <- function(x, digits = 6L) {
    if (is.null(x) || length(x) == 0L) return(NULL)
    v <- suppressWarnings(as.numeric(x[1L]))
    if (is.na(v) || !is.finite(v)) return(NULL)
    round(v, as.integer(digits))
}

.bv_safe_p <- function(x, sig = 6L) {
    if (is.null(x) || length(x) == 0L) return(NULL)
    v <- suppressWarnings(as.numeric(x[1L]))
    if (is.na(v) || !is.finite(v)) return(NULL)
    signif(max(0.0, min(1.0, v)), as.integer(sig))
}

.bv_json_chr <- function(x) {
    v <- as.character(x)
    if (length(v) == 0L) return(list())
    I(v)
}

.bv_json_chr_nullable <- function(x) {
    if (is.null(x)) return(NULL)
    v <- as.character(x)
    if (length(v) == 0L) return(list())
    v[is.na(v) | !nzchar(v)] <- NA_character_
    I(v)
}

.bv_json_num_vec <- function(x, digits = 5L) {
    v <- suppressWarnings(as.numeric(x))
    if (length(v) == 0L) return(list())
    v[!is.finite(v)] <- NA_real_
    fin <- !is.na(v)
    if (any(fin)) v[fin] <- round(v[fin], as.integer(digits))
    I(v)
}

.bv_with_seed <- function(seed, expr) {
    old_exists <- base::exists(".Random.seed", envir = .GlobalEnv, inherits = FALSE)
    old_seed <- if (old_exists) base::get(".Random.seed", envir = .GlobalEnv, inherits = FALSE) else NULL
    on.exit({
        if (old_exists) {
            base::assign(".Random.seed", old_seed, envir = .GlobalEnv)
        } else if (base::exists(".Random.seed", envir = .GlobalEnv, inherits = FALSE)) {
            base::rm(".Random.seed", envir = .GlobalEnv)
        }
    }, add = TRUE)
    set.seed(as.integer(seed))
    force(expr)
}

.bv_sort_levels <- function(lv) {
    u <- unique(as.character(lv))
    u <- u[!is.na(u) & nzchar(u)]
    if (length(u) <= 1L) return(u)
    if (requireNamespace("stringr", quietly = TRUE)) {
        stringr::str_sort(u, numeric = TRUE)
    } else {
        sort(u)
    }
}

.bv_coerce_numeric <- function(v) {
    if (is.numeric(v)) {
        out <- as.numeric(v)
        out[!is.finite(out)] <- NA_real_
        return(list(ok = any(!is.na(out)), values = out))
    }
    if (is.logical(v) || inherits(v, "Date") || inherits(v, "POSIXt")) {
        return(list(ok = FALSE, values = NULL))
    }
    chr <- trimws(as.character(v))
    miss <- is.na(v) | !nzchar(chr) | tolower(chr) %in% c("na", "n/a", "nan", "null", ".")
    if (all(miss)) return(list(ok = FALSE, values = NULL))
    parsed <- suppressWarnings(as.numeric(chr[!miss]))
    if (any(is.na(parsed) | !is.finite(parsed))) return(list(ok = FALSE, values = NULL))
    out <- rep(NA_real_, length(v))
    out[!miss] <- parsed
    list(ok = TRUE, values = out)
}

.bv_prepare_factor <- function(raw_v, col_name, force_categorical = FALSE, outcome_hint = FALSE, max_levels = 50L) {
    n <- length(raw_v)
    if (n == 0L) {
        return(list(ok = FALSE, reason = "empty column"))
    }
    raw_chr <- if (is.factor(raw_v)) as.character(raw_v) else as.character(raw_v)
    chr <- trimws(raw_chr)
    miss <- is.na(raw_v) | !nzchar(chr) | tolower(chr) %in% c("na", "n/a", "nan", "null")
    n_miss <- as.integer(sum(miss))
    if (all(miss)) {
        return(list(ok = FALSE, reason = "all values are missing"))
    }

    treat_as_num <- FALSE
    num_vals <- NULL
    if (!isTRUE(force_categorical)) {
        if (is.numeric(raw_v)) {
            nv <- as.numeric(raw_v)
            nv[!is.finite(nv)] <- NA_real_
            fin <- nv[!is.na(nv)]
            if (length(fin) == 0L) {
                return(list(ok = FALSE, reason = "all values are missing or non-finite"))
            }
            u_fin <- unique(fin)
            is_small_int <- all(abs(fin - round(fin)) < 1e-9) && length(u_fin) <= if (isTRUE(outcome_hint)) 10L else 6L
            if (!is_small_int) {
                treat_as_num <- TRUE
                num_vals <- nv
            }
        } else {
            num_try <- suppressWarnings(as.numeric(chr[!miss]))
            if (all(is.finite(num_try))) {
                u_fin <- unique(num_try)
                thresh <- if (isTRUE(outcome_hint)) 10L else 6L
                if (length(u_fin) > thresh) {
                    treat_as_num <- TRUE
                    num_vals <- rep(NA_real_, n)
                    num_vals[!miss] <- num_try
                }
            }
        }
    }

    if (treat_as_num) {
        fin <- num_vals[is.finite(num_vals)]
        if (length(unique(fin)) < 2L || !is.finite(stats::sd(fin)) || stats::sd(fin) < 1e-12) {
            return(list(ok = FALSE, reason = "constant column (fewer than 2 distinct values)"))
        }
        return(list(
            ok = TRUE,
            column = col_name,
            type = "numeric",
            values = num_vals,
            levelsCount = as.integer(length(unique(fin))),
            missingCount = as.integer(sum(!is.finite(num_vals)))
        ))
    }

    chr[miss] <- NA_character_
    lvls <- .bv_sort_levels(chr[!miss])
    if (length(lvls) < 2L) {
        return(list(ok = FALSE, reason = "constant column (fewer than 2 distinct levels)"))
    }
    if (length(lvls) > max_levels) {
        return(list(
            ok = FALSE,
            reason = sprintf("categorical cardinality (%d unique levels) exceeds limit of %d", length(lvls), as.integer(max_levels))
        ))
    }
    list(
        ok = TRUE,
        column = col_name,
        type = "categorical",
        values = factor(chr, levels = lvls),
        levels = lvls,
        levelsCount = as.integer(length(lvls)),
        missingCount = n_miss
    )
}

.bv_stratified_indices <- function(n_total, max_n, strata = NULL, seed = 1337L) {
    if (n_total <= max_n) return(seq_len(n_total))
    .bv_with_seed(seed, {
        if (is.null(strata) || length(strata) != n_total) {
            return(sort(sample.int(n_total, size = max_n, replace = FALSE)))
        }
        g <- as.character(strata)
        g[is.na(g) | !nzchar(g)] <- "__NA__"
        splits <- split(seq_len(n_total), g)
        counts <- vapply(splits, length, integer(1))
        alloc <- pmax(1L, as.integer(floor(counts / sum(counts) * max_n)))
        while (sum(alloc) > max_n) {
            big <- which(alloc > 1L)
            if (length(big) == 0L) {
                alloc[which.max(alloc)] <- alloc[which.max(alloc)] - 1L
            } else {
                di <- big[which.max(alloc[big])]
                alloc[di] <- alloc[di] - 1L
            }
        }
        while (sum(alloc) < max_n) {
            room <- which(alloc < counts)
            if (length(room) == 0L) break
            ai <- room[which.max((counts[room] - alloc[room]) / counts[room])]
            alloc[ai] <- alloc[ai] + 1L
        }
        chosen <- integer(0)
        for (i in seq_along(splits)) {
            if (alloc[i] > 0L) {
                idx <- splits[[i]]
                take <- if (length(idx) <= alloc[i]) idx else sample(idx, size = alloc[i], replace = FALSE)
                chosen <- c(chosen, take)
            }
        }
        sort(unique(chosen))
    })
}

.bv_apply_preprocess <- function(X_df, pre_process) {
    warnings_out <- character(0)
    pp <- unique(trimws(as.character(pre_process)))
    pp <- pp[!is.na(pp) & nzchar(pp)]
    if (length(pp) == 0L || ncol(X_df) == 0L) {
        return(list(X = X_df, applied = character(0), warnings = warnings_out))
    }

    applied <- character(0)
    cur <- X_df

    # Handle explicit log transforms first
    if ("log2" %in% tolower(pp)) {
        for (cn in names(cur)) {
            v <- cur[[cn]]
            fin <- v[is.finite(v)]
            if (length(fin) == 0L) next
            if (any(fin < 0)) {
                warnings_out <- c(warnings_out, "Skipped log2 transform on column(s) with negative values.")
            } else if (any(fin == 0)) {
                pos <- fin[fin > 0]
                pc <- if (length(pos) > 0L) 0.5 * min(pos) else 1.0
                cur[[cn]] <- log2(v + pc)
            } else {
                cur[[cn]] <- log2(v)
            }
        }
        applied <- c(applied, "log2")
        pp <- pp[tolower(pp) != "log2"]
    }
    if ("log1p" %in% tolower(pp)) {
        neg_warn <- FALSE
        for (cn in names(cur)) {
            v <- cur[[cn]]
            fin <- v[is.finite(v)]
            if (length(fin) == 0L) next
            if (any(fin <= -1)) {
                neg_warn <- TRUE
            } else {
                cur[[cn]] <- log1p(v)
            }
        }
        if (neg_warn) {
            warnings_out <- c(warnings_out, "Skipped log1p transform on column(s) with values <= -1.")
        }
        applied <- c(applied, "log1p")
        pp <- pp[tolower(pp) != "log1p"]
    }

    allowed_caret <- c("BoxCox", "YeoJohnson", "expoTrans", "center", "scale", "range", "knnImpute", "bagImpute", "medianImpute", "zv", "nzv", "corr")
    pp_caret <- intersect(pp, allowed_caret)
    unknown_pp <- setdiff(pp, allowed_caret)
    if (length(unknown_pp) > 0L) {
        warnings_out <- c(
            warnings_out,
            sprintf("Ignored unsupported preProcess method(s): %s.", paste(.bv_ascii(unknown_pp), collapse = ", "))
        )
    }

    if (length(pp_caret) > 0L) {
        if (exists("preProcessResample", mode = "function")) {
            res_pp <- tryCatch({
                work_df <- cur
                work_df$.__dummy_grp <- "G"
                out <- suppressWarnings(preProcessResample(work_df, pp_caret, ".__dummy_grp", ".__dummy_grp"))
                df_out <- out$datasetData
                df_out$.__dummy_grp <- NULL
                df_out
            }, error = function(e) NULL)
            if (is.data.frame(res_pp) && nrow(res_pp) == nrow(cur) && ncol(res_pp) >= 2L) {
                cur <- res_pp
                applied <- c(applied, pp_caret)
            } else {
                warnings_out <- c(warnings_out, "Requested preProcess step could not be applied via caret; proceeded with exploratory median imputation and z-scaling.")
            }
        } else {
            for (m in pp_caret) {
                if (identical(m, "medianImpute")) {
                    for (cn in names(cur)) {
                        v <- cur[[cn]]
                        bad <- !is.finite(v)
                        if (any(bad) && any(!bad)) cur[[cn]][bad] <- stats::median(v[!bad])
                    }
                    applied <- c(applied, m)
                } else if (identical(m, "center")) {
                    for (cn in names(cur)) {
                        v <- cur[[cn]]
                        if (any(is.finite(v))) cur[[cn]] <- v - mean(v, na.rm = TRUE)
                    }
                    applied <- c(applied, m)
                } else if (identical(m, "scale")) {
                    for (cn in names(cur)) {
                        v <- cur[[cn]]
                        s <- stats::sd(v, na.rm = TRUE)
                        if (is.finite(s) && s > 1e-12) cur[[cn]] <- v / s
                    }
                    applied <- c(applied, m)
                } else if (identical(m, "range")) {
                    for (cn in names(cur)) {
                        v <- cur[[cn]]
                        fin <- v[is.finite(v)]
                        if (length(fin) >= 2L && diff(range(fin)) > 1e-12) {
                            rg <- range(fin)
                            cur[[cn]] <- (v - rg[1L]) / (rg[2L] - rg[1L])
                        }
                    }
                    applied <- c(applied, m)
                } else if (identical(m, "zv")) {
                    keep <- vapply(cur, function(v) {
                        fin <- v[is.finite(v)]
                        length(fin) >= 2L && stats::var(fin) >= 1e-12
                    }, logical(1))
                    if (sum(keep) >= 2L) {
                        cur <- cur[, keep, drop = FALSE]
                        applied <- c(applied, m)
                    }
                }
            }
        }
    }

    list(X = cur, applied = unique(applied), warnings = unique(warnings_out))
}

.bv_extract_aliased_pairs <- function(fit, active_aliases, alias_to_orig) {
    al <- tryCatch(stats::alias(fit)$Complete, error = function(e) NULL)
    if (is.null(al) || !is.matrix(al) || nrow(al) == 0L || ncol(al) == 0L) {
        return(character(0))
    }
    ordered_aliases <- active_aliases[order(nchar(active_aliases), decreasing = TRUE)]
    term_to_alias <- function(term_nm) {
        if (identical(term_nm, "(Intercept)")) return(NA_character_)
        for (a in ordered_aliases) {
            if (startsWith(term_nm, a)) return(a)
        }
        NA_character_
    }
    rn <- rownames(al)
    cn <- colnames(al)
    pairs <- character(0)
    for (i in seq_len(nrow(al))) {
        a1 <- term_to_alias(rn[i])
        if (is.na(a1)) next
        nz <- which(is.finite(al[i, ]) & abs(al[i, ]) > 1e-8)
        for (j in nz) {
            a2 <- term_to_alias(cn[j])
            if (is.na(a2) || identical(a1, a2)) next
            orig_pair <- sort(c(unname(alias_to_orig[[a1]]), unname(alias_to_orig[[a2]])))
            pairs <- c(pairs, paste0(orig_pair[1L], " <-> ", orig_pair[2L]))
        }
    }
    unique(pairs)
}

.bv_run_pca_and_pvca <- function(X_mat, safe_meta_cc, cc_idx, active_aliases, alias_to_orig, factor_meta_map) {
    if (!is.matrix(X_mat)) X_mat <- as.matrix(X_mat)
    if (!is.double(X_mat)) storage.mode(X_mat) <- "double"
    vars <- matrixStats::colVars(X_mat)
    keep_c <- is.finite(vars) & (vars >= 1e-12)
    if (sum(keep_c) < 2L) {
        stop(.bv_validation_error("Fewer than 2 non-constant numeric features remain for PCA."))
    }
    X_use <- X_mat[, keep_c, drop = FALSE]
    max_rank <- min(nrow(X_use), ncol(X_use), 25L)
    pca <- NULL
    total_var <- NA_real_
    if (requireNamespace("irlba", quietly = TRUE) && min(nrow(X_use), ncol(X_use)) >= max(3L * max_rank, 80L)) {
        pca <- tryCatch(local({
            has_seed <- exists(".Random.seed", envir = .GlobalEnv, inherits = FALSE)
            old_seed <- if (has_seed) base::get(".Random.seed", envir = .GlobalEnv, inherits = FALSE) else NULL
            on.exit({
                if (has_seed) assign(".Random.seed", old_seed, envir = .GlobalEnv)
                else if (exists(".Random.seed", envir = .GlobalEnv, inherits = FALSE)) rm(".Random.seed", envir = .GlobalEnv)
            }, add = TRUE)
            set.seed(1337L)
            irlba::prcomp_irlba(X_use, n = max_rank, center = TRUE, scale. = TRUE)
        }), error = function(e) NULL)
        if (!is.null(pca)) {
            total_var <- as.numeric(ncol(X_use))
        }
    }
    if (is.null(pca)) {
        pca <- stats::prcomp(X_use, center = TRUE, scale. = TRUE, rank. = max_rank)
        total_var <- sum((pca$sdev)^2)
    }
    if (!is.finite(total_var) || total_var <= 0) {
        stop(.bv_validation_error("Total numeric feature variance is zero; cannot compute PCA."))
    }
    pve <- (pca$sdev^2) / total_var
    n_avail <- ncol(pca$x)
    cum_pve <- cumsum(pve[seq_len(n_avail)])
    k_hit <- which(cum_pve >= 0.80)
    k_raw <- if (length(k_hit) > 0L) k_hit[1L] else n_avail
    k_pcs <- as.integer(min(n_avail, 10L, max(min(2L, n_avail), k_raw)))

    w <- pve[seq_len(k_pcs)]
    w_norm <- w / sum(w)

    scores_cc <- pca$x[cc_idx, seq_len(k_pcs), drop = FALSE]
    fml <- stats::reformulate(termlabels = active_aliases, response = ".__pc")
    has_car <- requireNamespace("car", quietly = TRUE)

    accum <- stats::setNames(numeric(length(active_aliases) + 1L), c(active_aliases, "Residual"))
    used_seq <- FALSE
    saturated <- FALSE
    aliased_pairs <- character(0)
    pvca_warnings <- character(0)

    for (j in seq_len(k_pcs)) {
        df_lm <- safe_meta_cc
        df_lm$.__pc <- as.numeric(scores_cc[, j])
        if (!is.finite(stats::var(df_lm$.__pc)) || stats::var(df_lm$.__pc) < 1e-24) {
            accum["Residual"] <- accum["Residual"] + w_norm[j]
            next
        }
        fit <- stats::lm(fml, data = df_lm)
        is_alias <- any(is.na(stats::coef(fit)))
        is_sat <- is.null(fit$df.residual) || fit$df.residual <= 0L
        if (is_alias) {
            aliased_pairs <- unique(c(aliased_pairs, .bv_extract_aliased_pairs(fit, active_aliases, alias_to_orig)))
        }
        if (is_sat) saturated <- TRUE

        an_tbl <- NULL
        if (!is_alias && !is_sat && has_car) {
            an_tbl <- tryCatch(
                suppressMessages(suppressWarnings(car::Anova(fit, type = 2))),
                error = function(e) NULL
            )
        }
        if (is.null(an_tbl) || !("Sum Sq" %in% colnames(an_tbl))) {
            used_seq <- TRUE
            an_tbl <- tryCatch(stats::anova(fit), error = function(e) NULL)
        }
        if (is.null(an_tbl) || !("Sum Sq" %in% colnames(an_tbl))) {
            accum["Residual"] <- accum["Residual"] + w_norm[j]
            next
        }

        ss_vec <- stats::setNames(numeric(length(active_aliases)), active_aliases)
        rn <- rownames(an_tbl)
        for (a in active_aliases) {
            if (a %in% rn) {
                val <- suppressWarnings(as.numeric(an_tbl[a, "Sum Sq"]))
                ss_vec[a] <- if (is.finite(val) && val > 0) val else 0.0
            }
        }
        res_ss <- if ("Residuals" %in% rn) {
            val <- suppressWarnings(as.numeric(an_tbl["Residuals", "Sum Sq"]))
            if (is.finite(val) && val > 0) val else 0.0
        } else {
            0.0
        }
        tot_ss <- sum(ss_vec) + res_ss
        if (is.finite(tot_ss) && tot_ss > 0) {
            accum[active_aliases] <- accum[active_aliases] + w_norm[j] * (ss_vec / tot_ss)
            accum["Residual"] <- accum["Residual"] + w_norm[j] * (res_ss / tot_ss)
        } else {
            accum["Residual"] <- accum["Residual"] + w_norm[j]
        }
    }

    sum_acc <- sum(accum)
    if (is.finite(sum_acc) && sum_acc > 0) {
        accum <- accum / sum_acc
    } else {
        accum[] <- 0.0
        accum["Residual"] <- 1.0
    }

    if (used_seq) {
        if (length(aliased_pairs) > 0L) {
            pvca_warnings <- c(
                pvca_warnings,
                sprintf(
                    "Aliased factor combinations detected (%s); PVCA-lite fell back from Type II SS to sequential Type I SS (order-dependent).",
                    paste(.bv_ascii(aliased_pairs), collapse = ", ")
                )
            )
        } else if (saturated) {
            pvca_warnings <- c(
                pvca_warnings,
                "Design matrix has zero residual degrees of freedom; PVCA-lite fell back from Type II SS to sequential Type I SS."
            )
        } else {
            pvca_warnings <- c(
                pvca_warnings,
                "Type II ANOVA was unavailable for at least one PC due to collinearity; PVCA-lite fell back to sequential Type I SS."
            )
        }
    }

    fac_shares <- accum[active_aliases]
    ord_f <- order(fac_shares, decreasing = TRUE)
    factor_entries <- lapply(active_aliases[ord_f], function(a) {
        orig <- unname(alias_to_orig[[a]])
        fm <- factor_meta_map[[orig]]
        sh <- as.numeric(accum[a])
        list(
            factor = orig,
            varianceShare = round(sh, 6L),
            variancePct = round(sh * 100.0, 2L),
            type = if (!is.null(fm)) fm$type else "categorical",
            levelsCount = if (!is.null(fm)) as.integer(fm$levelsCount) else NULL
        )
    })
    res_share <- as.numeric(accum["Residual"])
    factor_entries[[length(factor_entries) + 1L]] <- list(
        factor = "Residual",
        varianceShare = round(res_share, 6L),
        variancePct = round(res_share * 100.0, 2L),
        type = "residual",
        levelsCount = NULL
    )

    scree_k <- min(10L, length(pve))
    list(
        pca = pca,
        pve = pve,
        pvca = list(
            varianceType = if (used_seq) "type1_sequential" else "type2",
            aliased = isTRUE(length(aliased_pairs) > 0L || (used_seq && !saturated)),
            aliasedPairs = .bv_json_chr(aliased_pairs),
            pcsRetained = k_pcs,
            cumulativeVariancePct = round(sum(w) * 100.0, 2L),
            screePct = .bv_json_num_vec(pve[seq_len(scree_k)] * 100.0, 2L),
            nCompleteRows = as.integer(length(cc_idx)),
            residualShare = round(res_share, 6L),
            residualPct = round(res_share * 100.0, 2L),
            factors = factor_entries
        ),
        warnings = pvca_warnings
    )
}

.bv_pack_pca_preview <- function(pca_obj, pve, raw_df, batch_col, outcome_col, sample_labels, idx_keep) {
    scores <- pca_obj$x
    n_tot <- nrow(scores)
    x_vec <- as.numeric(scores[idx_keep, 1L])
    y_vec <- if (ncol(scores) >= 2L) as.numeric(scores[idx_keep, 2L]) else rep(0.0, length(idx_keep))
    pc1_pct <- if (length(pve) >= 1L && is.finite(pve[1L])) round(pve[1L] * 100.0, 2L) else 0.0
    pc2_pct <- if (length(pve) >= 2L && is.finite(pve[2L])) round(pve[2L] * 100.0, 2L) else 0.0

    extract_lbl <- function(col_nm) {
        if (is.null(col_nm) || !(col_nm %in% names(raw_df))) return(NULL)
        v <- trimws(as.character(raw_df[[col_nm]][idx_keep]))
        v[is.na(raw_df[[col_nm]][idx_keep]) | !nzchar(v)] <- NA_character_
        .bv_json_chr_nullable(v)
    }

    list(
        x = .bv_json_num_vec(x_vec, 5L),
        y = .bv_json_num_vec(y_vec, 5L),
        batch = extract_lbl(batch_col),
        outcome = extract_lbl(outcome_col),
        sampleLabels = .bv_json_chr(sample_labels[idx_keep]),
        pc1Pct = pc1_pct,
        pc2Pct = pc2_pct,
        totalPoints = as.integer(n_tot),
        displayedPoints = as.integer(length(idx_keep)),
        subsampled = isTRUE(length(idx_keep) < n_tot)
    )
}

.bv_compute_confounding_pairs <- function(prepared_map, conf_cols, batch_col, outcome_col, seed = 1337L) {
    pairs_out <- list()
    if (length(conf_cols) < 2L) return(pairs_out)
    pi <- 0L
    for (i in seq_len(length(conf_cols) - 1L)) {
        for (j in (i + 1L):length(conf_cols)) {
            c1 <- conf_cols[i]
            c2 <- conf_cols[j]
            f1 <- prepared_map[[c1]]
            f2 <- prepared_map[[c2]]
            if (is.null(f1) || is.null(f2)) next

            keep <- !is.na(f1$values) & !is.na(f2$values)
            if (identical(f1$type, "numeric")) keep <- keep & is.finite(f1$values)
            if (identical(f2$type, "numeric")) keep <- keep & is.finite(f2$values)
            n_pair <- as.integer(sum(keep))
            is_bo <- !is.null(batch_col) && !is.null(outcome_col) && setequal(c(c1, c2), c(batch_col, outcome_col))

            metric <- NA_character_
            test_name <- "degenerate"
            assoc <- NA_real_
            signed_est <- NA_real_
            p_val <- NA_real_
            has_zero <- FALSE
            has_pure <- FALSE
            note <- NULL

            if (n_pair < 3L) {
                note <- "Insufficient paired non-missing observations."
            } else if (identical(f1$type, "categorical") && identical(f2$type, "categorical")) {
                metric <- "cramers_v"
                g1 <- droplevels(f1$values[keep])
                g2 <- droplevels(f2$values[keep])
                tab <- table(g1, g2)
                nr <- nrow(tab)
                nc <- ncol(tab)
                has_zero <- any(tab == 0L)
                if (nr < 2L || nc < 2L) {
                    note <- "Fewer than 2 observed levels in overlapping complete rows."
                } else {
                    if (!is.null(batch_col) && identical(c1, batch_col)) {
                        has_pure <- any(rowSums(tab > 0L) == 1L)
                    } else if (!is.null(batch_col) && identical(c2, batch_col)) {
                        has_pure <- any(colSums(tab > 0L) == 1L)
                    } else {
                        has_pure <- any(rowSums(tab > 0L) == 1L) || any(colSums(tab > 0L) == 1L)
                    }
                    chi <- tryCatch(suppressWarnings(stats::chisq.test(tab, correct = FALSE)), error = function(e) NULL)
                    if (!is.null(chi)) {
                        chi2 <- suppressWarnings(as.numeric(chi$statistic))
                        denom <- as.numeric(n_pair) * (min(nr, nc) - 1.0)
                        if (is.finite(chi2) && denom > 0) {
                            assoc <- max(0.0, min(1.0, sqrt(max(0.0, chi2) / denom)))
                        }
                        if (any(chi$expected < 5.0)) {
                            ft <- tryCatch(
                                .bv_with_seed(seed + i * 31L + j, stats::fisher.test(tab, simulate.p.value = TRUE, B = 1000L)),
                                error = function(e) NULL
                            )
                            if (!is.null(ft)) {
                                p_val <- as.numeric(ft$p.value)
                                test_name <- "fisher_simulated"
                            } else {
                                p_val <- as.numeric(chi$p.value)
                                test_name <- "chisq_low_expected"
                            }
                        } else {
                            p_val <- as.numeric(chi$p.value)
                            test_name <- "chisq"
                        }
                    }
                }
            } else if (identical(f1$type, "numeric") && identical(f2$type, "numeric")) {
                metric <- "spearman_rho"
                y1 <- as.numeric(f1$values[keep])
                y2 <- as.numeric(f2$values[keep])
                if (length(unique(y1)) < 2L || length(unique(y2)) < 2L) {
                    note <- "One or both numeric factors are constant in overlapping rows."
                } else {
                    ct <- tryCatch(
                        suppressWarnings(stats::cor.test(y1, y2, method = "spearman", exact = FALSE)),
                        error = function(e) NULL
                    )
                    if (!is.null(ct)) {
                        rho <- suppressWarnings(as.numeric(ct$estimate))
                        if (is.finite(rho)) {
                            signed_est <- max(-1.0, min(1.0, rho))
                            assoc <- abs(signed_est)
                        }
                        p_val <- suppressWarnings(as.numeric(ct$p.value))
                        test_name <- "spearman"
                    }
                }
            } else {
                # cat-num
                g <- if (identical(f1$type, "categorical")) droplevels(f1$values[keep]) else droplevels(f2$values[keep])
                y <- if (identical(f1$type, "numeric")) as.numeric(f1$values[keep]) else as.numeric(f2$values[keep])
                k <- nlevels(g)
                metric <- "kruskal_epsilon2"
                if (k < 2L || length(unique(y)) < 2L || n_pair <= k) {
                    note <- "Insufficient group diversity in overlapping rows."
                } else {
                    kw <- tryCatch(stats::kruskal.test(y ~ g), error = function(e) NULL)
                    eps2 <- if (!is.null(kw)) {
                        H <- suppressWarnings(as.numeric(kw$statistic))
                        if (is.finite(H)) (H - k + 1.0) / (n_pair - k) else NA_real_
                    } else {
                        NA_real_
                    }
                    if (is.finite(eps2)) {
                        assoc <- max(0.0, min(1.0, eps2))
                        p_val <- suppressWarnings(as.numeric(kw$p.value))
                        test_name <- "kruskal_wallis"
                    } else {
                        fit_1w <- tryCatch(stats::lm(y ~ g), error = function(e) NULL)
                        an_1w <- if (!is.null(fit_1w)) tryCatch(stats::anova(fit_1w), error = function(e) NULL) else NULL
                        if (!is.null(an_1w) && nrow(an_1w) >= 2L && "Sum Sq" %in% colnames(an_1w)) {
                            ss_b <- as.numeric(an_1w[1L, "Sum Sq"])
                            ss_t <- sum(as.numeric(an_1w[, "Sum Sq"]), na.rm = TRUE)
                            if (is.finite(ss_b) && is.finite(ss_t) && ss_t > 0) {
                                metric <- "anova_eta2"
                                test_name <- "oneway_anova"
                                assoc <- max(0.0, min(1.0, ss_b / ss_t))
                                p_val <- suppressWarnings(as.numeric(an_1w[1L, "Pr(>F)"]))
                            }
                        }
                    }
                }
            }

            is_severe <- (is.finite(assoc) && assoc >= 0.70) || isTRUE(has_pure)
            severity <- if (is_severe) {
                "severe"
            } else if (is.finite(assoc) && assoc >= 0.40) {
                "moderate"
            } else if (is.finite(assoc) && assoc >= 0.20) {
                "mild"
            } else {
                "low"
            }

            pi <- pi + 1L
            entry <- list(
                factorA = c1,
                factorB = c2,
                typePair = paste0(f1$type, "-", f2$type),
                n = n_pair,
                metric = if (is.na(metric)) NULL else metric,
                test = test_name,
                association = .bv_safe_num(assoc, 4L),
                signedEstimate = if (is.finite(signed_est)) .bv_safe_num(signed_est, 4L) else NULL,
                pValue = .bv_safe_p(p_val),
                hasZeroCells = isTRUE(has_zero),
                hasPureBatch = isTRUE(has_pure),
                isBatchOutcome = isTRUE(is_bo),
                severe = isTRUE(is_severe),
                severity = severity
            )
            if (!is.null(note)) entry$note <- note
            pairs_out[[pi]] <- entry
        }
    }
    pairs_out
}

#' @title Compute exploratory batch & metadata variance audit
#' @export
pandora_compute_batch_variance <- function(
    raw_df,
    factor_cols,
    batch_col = NULL,
    outcome_col = NULL,
    feature_cols = NULL,
    pre_process = character(0),
    preview_method = "eb_combat",
    permutations = 199L,
    include_preview = TRUE,
    max_preview_pts = 2500L,
    max_permanova_n = 800L,
    seed = 1337L
) {
    if (is.null(raw_df) || !is.data.frame(raw_df) || nrow(raw_df) < 3L) {
        stop(.bv_validation_error("Dataset must contain at least 3 rows for batch variance audit."))
    }

    seed_int <- suppressWarnings(as.integer(seed)[1L])
    if (is.na(seed_int)) seed_int <- 1337L
    perm_n <- suppressWarnings(as.integer(permutations)[1L])
    if (is.na(perm_n)) perm_n <- 199L
    perm_n <- max(0L, min(999L, perm_n))
    max_pts <- max(50L, min(5000L, suppressWarnings(as.integer(max_preview_pts)[1L])))
    if (is.na(max_pts)) max_pts <- 2500L
    max_perm_rows <- max(50L, min(2000L, suppressWarnings(as.integer(max_permanova_n)[1L])))
    if (is.na(max_perm_rows)) max_perm_rows <- 800L

    warnings_vec <- character(0)
    all_cols <- names(raw_df)

    clean_opt_col <- function(x) {
        if (is.null(x) || length(x) == 0L || is.na(x[1L])) return(NULL)
        s <- trimws(as.character(x[1L]))
        if (!nzchar(s)) return(NULL)
        if (x[1L] %in% all_cols) return(as.character(x[1L]))
        if (s %in% all_cols) return(s)
        warnings_vec <<- c(warnings_vec, sprintf("Column '%s' was not found in dataset and was ignored.", .bv_ascii(s)))
        NULL
    }

    batch_clean <- clean_opt_col(batch_col)
    outcome_clean <- clean_opt_col(outcome_col)

    fac_in <- unique(as.character(unlist(factor_cols, use.names = FALSE)))
    fac_in <- fac_in[!is.na(fac_in) & nzchar(trimws(fac_in))]
    fac_present <- character(0)
    for (fc in fac_in) {
        if (fc %in% all_cols) {
            fac_present <- c(fac_present, fc)
        } else if (trimws(fc) %in% all_cols) {
            fac_present <- c(fac_present, trimws(fc))
        } else {
            warnings_vec <- c(warnings_vec, sprintf("Factor '%s' was not found in dataset and was excluded.", .bv_ascii(fc)))
        }
    }
    fac_present <- unique(fac_present)
    if (length(fac_present) > 8L) {
        warnings_vec <- c(warnings_vec, "More than 8 factor columns supplied; retained the first 8.")
        fac_present <- fac_present[seq_len(8L)]
    }

    prepared_map <- list()
    valid_factor_cols <- character(0)
    dropped_factors <- list()

    for (fc in fac_present) {
        prep <- .bv_prepare_factor(
            raw_df[[fc]],
            col_name = fc,
            force_categorical = identical(fc, batch_clean),
            outcome_hint = identical(fc, outcome_clean),
            max_levels = 50L
        )
        if (isTRUE(prep$ok)) {
            prepared_map[[fc]] <- prep
            valid_factor_cols <- c(valid_factor_cols, fc)
        } else {
            dropped_factors[[length(dropped_factors) + 1L]] <- list(column = fc, reason = prep$reason)
            warnings_vec <- c(warnings_vec, sprintf("Factor '%s' excluded: %s.", .bv_ascii(fc), prep$reason))
        }
    }

    if (length(valid_factor_cols) == 0L) {
        stop(.bv_validation_error("No valid factor columns remain after excluding missing, constant, or high-cardinality (> 50 levels) columns."))
    }

    eff_batch_col <- batch_clean
    if (!is.null(batch_clean) && is.null(prepared_map[[batch_clean]])) {
        bp <- .bv_prepare_factor(raw_df[[batch_clean]], col_name = batch_clean, force_categorical = TRUE, max_levels = 50L)
        if (isTRUE(bp$ok)) {
            prepared_map[[batch_clean]] <- bp
        } else {
            eff_batch_col <- NULL
            warnings_vec <- c(warnings_vec, sprintf("Batch column '%s' cannot be used for adjustment preview or confounding: %s.", .bv_ascii(batch_clean), bp$reason))
        }
    }

    eff_outcome_col <- outcome_clean
    if (!is.null(outcome_clean) && is.null(prepared_map[[outcome_clean]])) {
        op <- .bv_prepare_factor(raw_df[[outcome_clean]], col_name = outcome_clean, force_categorical = FALSE, outcome_hint = TRUE, max_levels = 50L)
        if (isTRUE(op$ok)) {
            prepared_map[[outcome_clean]] <- op
        } else {
            eff_outcome_col <- NULL
            warnings_vec <- c(warnings_vec, sprintf("Outcome column '%s' excluded from confounding check: %s.", .bv_ascii(outcome_clean), op$reason))
        }
    }

    # Numeric feature matrix extraction (strictly excluding factor/batch/outcome metadata)
    reserved <- unique(c(fac_present, batch_clean, outcome_clean))
    reserved <- reserved[!is.na(reserved) & nzchar(reserved)]

    auto_feats <- is.null(feature_cols) || length(feature_cols) == 0L
    cand_feats <- if (auto_feats) {
        setdiff(all_cols, reserved)
    } else {
        req_f <- unique(as.character(unlist(feature_cols, use.names = FALSE)))
        req_f <- req_f[!is.na(req_f) & nzchar(trimws(req_f))]
        miss_f <- setdiff(req_f, all_cols)
        if (length(miss_f) > 0L) {
            warnings_vec <- c(warnings_vec, sprintf("Ignored %d requested feature column(s) not found in dataset.", length(miss_f)))
        }
        overlap <- intersect(req_f, reserved)
        if (length(overlap) > 0L) {
            warnings_vec <- c(warnings_vec, sprintf("Excluded factor/batch/outcome column(s) from numeric feature matrix: %s.", paste(.bv_ascii(overlap), collapse = ", ")))
        }
        setdiff(intersect(req_f, all_cols), reserved)
    }

    num_list <- list()
    for (cn in cand_feats) {
        res_n <- .bv_coerce_numeric(raw_df[[cn]])
        if (isTRUE(res_n$ok)) {
            num_list[[cn]] <- res_n$values
        }
    }
    if (length(num_list) < 2L) {
        stop(.bv_validation_error("At least 2 numeric feature columns (excluding factor/batch/outcome columns) are required."))
    }
    X_df <- as.data.frame(num_list, stringsAsFactors = FALSE, check.names = FALSE)

    pp_res <- .bv_apply_preprocess(X_df, pre_process)
    X_df <- pp_res$X
    if (length(pp_res$warnings) > 0L) {
        warnings_vec <- c(warnings_vec, pp_res$warnings)
    }

    # Drop zero-variance / sparse features and median-impute residual NAs inside exploratory copy
    X_mat <- as.matrix(X_df)
    storage.mode(X_mat) <- "double"
    colnames(X_mat) <- names(X_df)

    keep_cols <- logical(ncol(X_mat))
    imputed_cells <- 0L
    dropped_zv <- 0L
    for (j in seq_len(ncol(X_mat))) {
        v <- X_mat[, j]
        fin_mask <- is.finite(v)
        n_fin <- sum(fin_mask)
        if (n_fin < 2L) {
            dropped_zv <- dropped_zv + 1L
            next
        }
        if (n_fin < length(v)) {
            med_v <- stats::median(v[fin_mask])
            v[!fin_mask] <- med_v
            X_mat[, j] <- v
            imputed_cells <- imputed_cells + as.integer(length(v) - n_fin)
        }
        vv <- stats::var(v)
        if (is.finite(vv) && vv >= 1e-12) {
            keep_cols[j] <- TRUE
        } else {
            dropped_zv <- dropped_zv + 1L
        }
    }
    if (dropped_zv > 0L) {
        warnings_vec <- c(warnings_vec, sprintf("Dropped %d constant or zero-variance numeric feature(s) before PCA.", as.integer(dropped_zv)))
    }
    if (imputed_cells > 0L) {
        warnings_vec <- c(warnings_vec, sprintf("Median-imputed %d missing/non-finite numeric cell(s) inside the exploratory audit copy.", as.integer(imputed_cells)))
    }
    X_mat <- X_mat[, keep_cols, drop = FALSE]
    features_total <- as.integer(ncol(X_mat))
    if (features_total < 2L) {
        stop(.bv_validation_error("Fewer than 2 variable numeric features remain after filtering constant columns."))
    }

    features_capped <- FALSE
    if (features_total > 2000L) {
        col_vars <- apply(X_mat, 2L, stats::var)
        top_idx <- order(col_vars, decreasing = TRUE, na.last = TRUE)[seq_len(2000L)]
        top_idx <- sort(top_idx)
        X_mat <- X_mat[, top_idx, drop = FALSE]
        features_capped <- TRUE
        warnings_vec <- c(
            warnings_vec,
            sprintf("Capped numeric features from %d to top 2000 by variance for exploratory batch audit.", features_total)
        )
    }

    # Build synthetic safe alias data.frame (zero raw headers in any formula)
    aliases_all <- paste0(".__f", seq_along(valid_factor_cols))
    alias_to_orig <- stats::setNames(valid_factor_cols, aliases_all)
    safe_meta_list <- lapply(valid_factor_cols, function(fc) prepared_map[[fc]]$values)
    names(safe_meta_list) <- aliases_all
    safe_meta <- as.data.frame(safe_meta_list, stringsAsFactors = FALSE, check.names = FALSE)

    cc_idx <- which(stats::complete.cases(safe_meta))
    n_dropped_cc <- nrow(X_mat) - length(cc_idx)
    if (n_dropped_cc > 0L) {
        warnings_vec <- c(
            warnings_vec,
            sprintf("Excluded %d row(s) with missing factor values when fitting PVCA-lite and PERMANOVA.", as.integer(n_dropped_cc))
        )
    }
    if (length(cc_idx) < 3L) {
        stop(.bv_validation_error("Fewer than 3 complete rows remain across the selected factor columns."))
    }

    safe_meta_cc <- safe_meta[cc_idx, , drop = FALSE]
    active_aliases <- character(0)
    for (a in aliases_all) {
        v <- safe_meta_cc[[a]]
        orig <- unname(alias_to_orig[[a]])
        if (is.factor(v)) {
            v <- droplevels(v)
            if (nlevels(v) < 2L) {
                dropped_factors[[length(dropped_factors) + 1L]] <- list(column = orig, reason = "collapsed to < 2 levels on complete-case rows")
                warnings_vec <- c(warnings_vec, sprintf("Factor '%s' excluded: collapsed to fewer than 2 levels on complete rows.", .bv_ascii(orig)))
                next
            }
            safe_meta_cc[[a]] <- v
            active_aliases <- c(active_aliases, a)
        } else {
            if (length(unique(v)) < 2L || !is.finite(stats::sd(v)) || stats::sd(v) < 1e-12) {
                dropped_factors[[length(dropped_factors) + 1L]] <- list(column = orig, reason = "constant on complete-case rows")
                warnings_vec <- c(warnings_vec, sprintf("Factor '%s' excluded: constant on complete rows.", .bv_ascii(orig)))
                next
            }
            active_aliases <- c(active_aliases, a)
        }
    }
    if (length(active_aliases) == 0L) {
        stop(.bv_validation_error("No valid non-constant factor columns remain on overlapping complete rows."))
    }
    safe_meta_cc <- safe_meta_cc[, active_aliases, drop = FALSE]

    before_res <- .bv_run_pca_and_pvca(X_mat, safe_meta_cc, cc_idx, active_aliases, alias_to_orig, prepared_map)
    if (length(before_res$warnings) > 0L) {
        warnings_vec <- c(warnings_vec, before_res$warnings)
    }

    # Marginal PERMANOVA via vegan::adonis2 (using stats::reformulate on safe aliases)
    permanova_out <- NULL
    permanova_subsampled <- FALSE
    permanova_error <- NULL

    if (perm_n > 0L && nrow(safe_meta_cc) >= 4L && requireNamespace("vegan", quietly = TRUE)) {
        strata_vec <- if (!is.null(eff_batch_col)) {
            raw_df[[eff_batch_col]][cc_idx]
        } else {
            first_cat <- active_aliases[vapply(safe_meta_cc, is.factor, logical(1))][1L]
            if (!is.na(first_cat)) safe_meta_cc[[first_cat]] else NULL
        }
        sub_local <- .bv_stratified_indices(length(cc_idx), max_perm_rows, strata = strata_vec, seed = seed_int)
        permanova_subsampled <- isTRUE(length(sub_local) < length(cc_idx))
        if (permanova_subsampled) {
            warnings_vec <- c(
                warnings_vec,
                sprintf("Subsampled complete rows from %d to %d (stratified) for marginal PERMANOVA.", length(cc_idx), length(sub_local))
            )
        }
        perm_rows <- cc_idx[sub_local]
        perm_meta <- safe_meta_cc[sub_local, , drop = FALSE]
        perm_aliases <- character(0)
        for (a in active_aliases) {
            if (is.factor(perm_meta[[a]])) {
                perm_meta[[a]] <- droplevels(perm_meta[[a]])
                if (nlevels(perm_meta[[a]]) >= 2L) perm_aliases <- c(perm_aliases, a)
            } else if (length(unique(perm_meta[[a]])) >= 2L && stats::sd(perm_meta[[a]]) >= 1e-12) {
                perm_aliases <- c(perm_aliases, a)
            }
        }
        if (length(perm_aliases) >= 1L) {
            X_perm_raw <- X_mat[perm_rows, , drop = FALSE]
            pv_sub <- apply(X_perm_raw, 2L, stats::var)
            X_perm_raw <- X_perm_raw[, is.finite(pv_sub) & pv_sub >= 1e-12, drop = FALSE]
            if (ncol(X_perm_raw) >= 2L) {
                X_perm_scaled <- scale(X_perm_raw, center = TRUE, scale = TRUE)
                dist_mat_perm <- stats::dist(X_perm_scaled, method = "euclidean")
                perm_fml <- stats::reformulate(termlabels = perm_aliases, response = ".__dist")
                perm_df <- perm_meta[, perm_aliases, drop = FALSE]
                ad_res <- tryCatch(
                    local({
                        old_ex <- base::exists(".Random.seed", envir = .GlobalEnv, inherits = FALSE)
                        old_sd <- if (old_ex) base::get(".Random.seed", envir = .GlobalEnv, inherits = FALSE) else NULL
                        on.exit({
                            if (old_ex) {
                                base::assign(".Random.seed", old_sd, envir = .GlobalEnv)
                            } else if (base::exists(".Random.seed", envir = .GlobalEnv, inherits = FALSE)) {
                                base::rm(".Random.seed", envir = .GlobalEnv)
                            }
                        }, add = TRUE)
                        set.seed(seed_int)
                        .__dist <- dist_mat_perm
                        fml_loc <- stats::reformulate(termlabels = perm_aliases, response = ".__dist")
                        environment(fml_loc) <- environment()
                        suppressMessages(suppressWarnings(
                            vegan::adonis2(fml_loc, data = perm_df, by = "margin", permutations = perm_n)
                        ))
                    }),
                    error = function(e) {
                        msg_raw <- .bv_ascii(conditionMessage(e))
                        if (grepl("/|\\\\", msg_raw)) {
                            msg_raw <- "model rank deficiency or collinearity."
                        }
                        permanova_error <<- paste0("Marginal PERMANOVA skipped: ", msg_raw)
                        NULL
                    }
                )
                if (!is.null(ad_res) && is.data.frame(ad_res)) {
                    rn <- rownames(ad_res)
                    terms_list <- lapply(perm_aliases, function(a) {
                        orig <- unname(alias_to_orig[[a]])
                        if (a %in% rn) {
                            list(
                                factor = orig,
                                df = .bv_safe_num(ad_res[a, "Df"], 0L),
                                sumOfSqs = .bv_safe_num(ad_res[a, "SumOfSqs"], 4L),
                                r2 = .bv_safe_num(ad_res[a, "R2"], 6L),
                                fStat = if ("F" %in% colnames(ad_res)) .bv_safe_num(ad_res[a, "F"], 4L) else NULL,
                                pValue = if ("Pr(>F)" %in% colnames(ad_res)) .bv_safe_p(ad_res[a, "Pr(>F)"]) else NULL
                            )
                        } else {
                            list(factor = orig, df = 0, sumOfSqs = 0, r2 = 0, fStat = NULL, pValue = NULL)
                        }
                    })
                    res_row <- intersect(c("Residual", "Residuals"), rn)[1L]
                    tot_row <- intersect(c("Total"), rn)[1L]
                    permanova_out <- list(
                        by = "margin",
                        distance = "euclidean",
                        permutations = as.integer(perm_n),
                        nRows = as.integer(length(perm_rows)),
                        subsampled = permanova_subsampled,
                        terms = terms_list,
                        residualDf = if (!is.na(res_row)) .bv_safe_num(ad_res[res_row, "Df"], 0L) else NULL,
                        residualR2 = if (!is.na(res_row)) .bv_safe_num(ad_res[res_row, "R2"], 6L) else NULL,
                        totalDf = if (!is.na(tot_row)) .bv_safe_num(ad_res[tot_row, "Df"], 0L) else NULL
                    )
                }
            }
        }
    } else if (perm_n > 0L && !requireNamespace("vegan", quietly = TRUE)) {
        permanova_error <- "Marginal PERMANOVA skipped: vegan package is not installed."
    }
    if (!is.null(permanova_error)) {
        warnings_vec <- c(warnings_vec, permanova_error)
    }

    # Pairwise confounding matrix across unique(c(valid_factor_cols, eff_batch_col, eff_outcome_col))
    conf_cols <- unique(c(valid_factor_cols, eff_batch_col, eff_outcome_col))
    conf_cols <- conf_cols[!is.null(conf_cols) & !is.na(conf_cols) & (conf_cols %in% names(prepared_map))]
    conf_pairs <- .bv_compute_confounding_pairs(prepared_map, conf_cols, eff_batch_col, eff_outcome_col, seed = seed_int)
    severe_conf <- any(vapply(conf_pairs, function(x) isTRUE(x$severe), logical(1)))
    bo_conf <- any(vapply(conf_pairs, function(x) isTRUE(x$isBatchOutcome) && isTRUE(x$severe), logical(1)))
    if (bo_conf) {
        warnings_vec <- c(
            warnings_vec,
            sprintf(
                "Severe confounding detected between batch ('%s') and outcome ('%s') (association >= 0.70 or pure single-outcome batch). Batch adjustment may remove true biological signal.",
                .bv_ascii(eff_batch_col),
                .bv_ascii(eff_outcome_col)
            )
        )
    } else if (severe_conf) {
        warnings_vec <- c(
            warnings_vec,
            "Severe pairwise confounding detected among selected metadata factors (association >= 0.70 or pure cells); interpret marginal variance splits carefully."
        )
    }

    rn_raw <- rownames(raw_df)
    default_rn <- as.character(seq_len(nrow(raw_df)))
    sample_labels <- if (!is.null(rn_raw) && length(rn_raw) == nrow(raw_df) && !identical(rn_raw, default_rn)) {
        as.character(rn_raw)
    } else {
        paste0("Row_", seq_len(nrow(raw_df)))
    }
    pca_strata <- if (!is.null(eff_batch_col)) raw_df[[eff_batch_col]] else NULL
    preview_idx <- .bv_stratified_indices(nrow(X_mat), max_pts, strata = pca_strata, seed = seed_int)
    pca_before <- .bv_pack_pca_preview(before_res$pca, before_res$pve, raw_df, eff_batch_col, eff_outcome_col, sample_labels, preview_idx)

    # Exploratory before-vs-after preview reusing strictly train-only batchAdjust.R primitives
    pvca_after <- NULL
    pca_after <- NULL
    batch_report <- NULL
    eff_method <- if (exists("pandoraNormalizeBatchMethod", mode = "function")) {
        pandoraNormalizeBatchMethod(preview_method)
    } else {
        "none"
    }
    cov_cols <- setdiff(valid_factor_cols, c(eff_batch_col, eff_outcome_col))
    disclaimer <- "Exploratory preview fit on the selected discovery table. During SIMON AutoML training, batch parameters are refit strictly inside each training fold with zero holdout leakage."

    if (isTRUE(include_preview) && !is.null(eff_batch_col) && !identical(eff_method, "none")) {
        if (exists("pandoraBatchAdjustFit", mode = "function") && exists("pandoraBatchAdjustApply", mode = "function")) {
            meta_cols_fit <- unique(c(eff_batch_col, cov_cols))
            X_fit_df <- as.data.frame(X_mat, stringsAsFactors = FALSE, check.names = FALSE)
            meta_fit_df <- raw_df[, meta_cols_fit, drop = FALSE]
            adj_attempt <- tryCatch({
                fit <- pandoraBatchAdjustFit(
                    X_fit_df,
                    meta_fit_df,
                    batch_col = eff_batch_col,
                    cov_cols = cov_cols,
                    method = eff_method
                )
                adj_df <- pandoraBatchAdjustApply(X_fit_df, meta_fit_df, fit)
                rep_obj <- attr(adj_df, "batch_report")
                if (is.null(rep_obj)) {
                    rep_obj <- list(
                        applied = isTRUE(fit$enabled),
                        method = fit$effective_method,
                        requestedMethod = fit$method,
                        batchColumn = eff_batch_col,
                        covariateColumns = .bv_json_chr(cov_cols),
                        fallbackReason = fit$fallback_reason,
                        warnings = .bv_json_chr(if (!is.null(fit$warnings)) fit$warnings else character(0))
                    )
                }
                X_adj <- as.matrix(adj_df)
                storage.mode(X_adj) <- "double"
                for (j in seq_len(ncol(X_adj))) {
                    bad <- !is.finite(X_adj[, j])
                    if (any(bad)) {
                        fin <- X_adj[!bad, j]
                        X_adj[bad, j] <- if (length(fin) > 0L) stats::median(fin) else 0.0
                    }
                }
                after_res <- .bv_run_pca_and_pvca(X_adj, safe_meta_cc, cc_idx, active_aliases, alias_to_orig, prepared_map)
                list(ok = TRUE, after_res = after_res, report = rep_obj)
            }, error = function(e) {
                warning(paste0("==> WARNING: Batch variance adjustment preview failed: ", conditionMessage(e)))
                list(ok = FALSE)
            })
            if (isTRUE(adj_attempt$ok)) {
                pvca_after <- adj_attempt$after_res$pvca
                pca_after <- .bv_pack_pca_preview(adj_attempt$after_res$pca, adj_attempt$after_res$pve, raw_df, eff_batch_col, eff_outcome_col, sample_labels, preview_idx)
                batch_report <- adj_attempt$report
            } else {
                warnings_vec <- c(warnings_vec, "Exploratory batch adjustment preview could not be computed for this configuration.")
            }
        } else {
            warnings_vec <- c(warnings_vec, "Batch adjustment module (batchAdjust.R) is unavailable; skipped after-adjustment preview.")
        }
    }

    active_orig <- unname(alias_to_orig[active_aliases])
    valid_factors_meta <- lapply(active_orig, function(fc) {
        fm <- prepared_map[[fc]]
        list(
            column = fc,
            type = fm$type,
            levelsCount = as.integer(fm$levelsCount),
            missingCount = as.integer(fm$missingCount)
        )
    })

    out <- list(
        summary = list(
            totalRows = as.integer(nrow(raw_df)),
            completeRows = as.integer(length(cc_idx)),
            droppedIncompleteRows = as.integer(n_dropped_cc),
            featuresTotal = features_total,
            featuresUsed = as.integer(ncol(X_mat)),
            featuresCapped = isTRUE(features_capped),
            droppedZeroVarianceFeatures = as.integer(dropped_zv),
            imputedCells = as.integer(imputed_cells),
            preProcessApplied = .bv_json_chr(pp_res$applied),
            batchColumn = eff_batch_col,
            outcomeColumn = eff_outcome_col,
            covariatesAdjusted = .bv_json_chr(cov_cols),
            previewMethod = eff_method,
            severeConfounding = isTRUE(severe_conf),
            batchOutcomeConfounded = isTRUE(bo_conf),
            permanovaSubsampled = isTRUE(permanova_subsampled)
        ),
        validFactors = valid_factors_meta,
        droppedFactors = dropped_factors,
        pvcaBefore = before_res$pvca,
        pvcaAfter = pvca_after,
        permanova = permanova_out,
        permanovaSubsampled = isTRUE(permanova_subsampled),
        permanovaError = permanova_error,
        confoundingColumns = .bv_json_chr(conf_cols),
        confoundingPairs = conf_pairs,
        severeConfounding = isTRUE(severe_conf),
        batchOutcomeConfounded = isTRUE(bo_conf),
        pcaBefore = pca_before,
        pcaAfter = pca_after,
        batchReport = batch_report,
        exploratoryDisclaimer = disclaimer,
        warnings = .bv_json_chr(unique(warnings_vec))
    )
    out
}
