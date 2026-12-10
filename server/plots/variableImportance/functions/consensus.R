# Signed Consensus Biomarker Leaderboard, Pareto Minimal k-Marker Panel & BTM Enrichment

`%||%` <- function(a, b) if (is.null(a)) b else a

if (!exists("pandoraGroupFolds", mode = "function")) {
    if (file.exists("cron/functions/caretPredict.R")) {
        source("cron/functions/caretPredict.R")
    }
}
if (!exists("pandoraAssayTransformFit", mode = "function")) {
    if (file.exists("cron/functions/helpers.R")) {
        source("cron/functions/helpers.R")
    }
}

cons_resolve_cache_dir <- function() {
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

cons_atomic_write_csv <- function(df, path) {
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

cons_atomic_save_rds <- function(obj, path) {
    if (exists("atomicSaveRDS", mode = "function")) {
        return(atomicSaveRDS(obj, path))
    }
    dir.create(dirname(path), recursive = TRUE, showWarnings = FALSE)
    tmp <- paste0(path, ".tmp.", Sys.getpid(), ".", sample.int(1e6, 1L))
    on.exit(if (file.exists(tmp)) unlink(tmp), add = TRUE)
    saveRDS(obj, file = tmp, compress = FALSE)
    file.rename(tmp, path)
}

cons_save_ggplot_pair <- function(p, prefix, cache_key, cache_dir, w = 9.5, h = 5.8) {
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
    svg_b64 <- if (exists("optimizeSVGFile", mode = "function")) optimizeSVGFile(svg_path) else RCurl::base64Encode(readBin(svg_path, "raw", n = file.info(svg_path)$size), "txt")
    png_b64 <- if (exists("convertSVGtoPNG", mode = "function")) convertSVGtoPNG(svg_path, dpi = 150) else NULL
    list(svg = as.character(svg_b64), png = if (!is.null(png_b64)) as.character(png_b64) else NULL)
}

#' @title Exact Hedges' g between two numeric vectors
compute_hedges_g <- function(x_high, x_low) {
    x1 <- x_high[is.finite(x_high)]
    x2 <- x_low[is.finite(x_low)]
    n1 <- length(x1)
    n2 <- length(x2)
    if (n1 < 2L || n2 < 2L) return(0.0)
    s1 <- stats::sd(x1)
    s2 <- stats::sd(x2)
    sp <- sqrt(((n1 - 1L) * s1^2 + (n2 - 1L) * s2^2) / (n1 + n2 - 2L))
    if (!is.finite(sp) || sp <= 0) return(0.0)
    d <- (mean(x1) - mean(x2)) / sp
    j_corr <- 1.0 - (3.0 / max(1.0, 4.0 * (n1 + n2) - 9.0))
    round(d * j_corr, 6)
}

#' @title Exact O(n log n) Cliff's delta between x_high and x_low
compute_cliffs_delta <- function(x_high, x_low) {
    x1 <- x_high[is.finite(x_high)]
    x2 <- x_low[is.finite(x_low)]
    n1 <- length(x1)
    n2 <- length(x2)
    if (n1 < 1L || n2 < 1L) return(0.0)
    r <- rank(c(x1, x2), ties.method = "average")
    u1 <- sum(r[seq_len(n1)]) - (n1 * (n1 + 1.0)) / 2.0
    delta <- (2.0 * u1) / (n1 * n2) - 1.0
    round(max(-1.0, min(1.0, delta)), 6)
}

#' @title Signed Consensus Biomarker Leaderboard (Mode-Aware, Training-Partition Only)
compute_signed_consensus <- function(
    var_imp_df,
    train_df,
    outcome_col,
    outcome_mode = "classification",
    survival_time_col = NULL,
    feature_orig_map = NULL,
    selected_classes = NULL
) {
    if (is.null(var_imp_df) || !is.data.frame(var_imp_df) || nrow(var_imp_df) == 0L) {
        stop("No variable importance records found for selected models.")
    }

    vi <- var_imp_df
    if (!("mid" %in% names(vi)) || !("feature_name" %in% names(vi))) {
        stop("Variable importance data must include 'mid' and 'feature_name' columns.")
    }
    if (!("score_perc" %in% names(vi))) vi$score_perc <- rep(NA_real_, nrow(vi))
    if (!("score_no" %in% names(vi))) vi$score_no <- rep(NA_real_, nrow(vi))
    if (!("rank" %in% names(vi))) vi$rank <- rep(NA_integer_, nrow(vi))

    vi$mid <- suppressWarnings(as.integer(vi$mid))
    vi$feature_name <- as.character(vi$feature_name)
    vi$score_perc <- suppressWarnings(as.numeric(vi$score_perc))
    vi$score_no <- suppressWarnings(as.numeric(vi$score_no))
    vi$rank <- suppressWarnings(as.integer(vi$rank))

    valid_vi <- !is.na(vi$mid) & !is.na(vi$feature_name) & nzchar(trimws(vi$feature_name))
    vi <- vi[valid_vi, , drop = FALSE]
    if (nrow(vi) == 0L) stop("No valid model IDs found in variable importance data.")

    mids <- unique(vi$mid)
    total_models <- length(mids)

    # Normalize missing score_perc from score_no within each model
    vi$in_top20 <- rep(FALSE, nrow(vi))
    for (m_id in mids) {
        idx <- which(vi$mid == m_id)
        sp <- vi$score_perc[idx]
        if (any(!is.finite(sp))) {
            sn <- vi$score_no[idx]
            fin <- is.finite(sn)
            if (any(fin)) {
                rng <- range(sn[fin])
                rescaled <- if (rng[2] > rng[1]) 100.0 * (sn[fin] - rng[1]) / (rng[2] - rng[1]) else rep(100.0, sum(fin))
                rescaled_full <- rep(NA_real_, length(sp))
                rescaled_full[fin] <- rescaled
                need <- fin & !is.finite(sp)
                sp[need] <- rescaled_full[need]
            }
            sp[!is.finite(sp)] <- 0.0
            vi$score_perc[idx] <- sp
        }
        rk <- vi$rank[idx]
        if (any(is.na(rk) | rk <= 0L)) {
            vi$rank[idx] <- as.integer(rank(-vi$score_perc[idx], ties.method = "min"))
        }
        p_mod <- length(idx)
        top_cut <- max(1L, as.integer(ceiling(0.20 * p_mod)))
        vi$in_top20[idx] <- vi$rank[idx] <= top_cut
    }

    u_feats <- unique(vi$feature_name)
    mode_chr <- tolower(trimws(as.character(outcome_mode %||% "classification")[1]))
    if (!(mode_chr %in% c("classification", "regression", "survival"))) mode_chr <- "classification"

    # Prepare training outcome vector
    has_train <- is.data.frame(train_df) && nrow(train_df) >= 3L && (outcome_col %in% names(train_df))
    y_cls <- NULL
    y_num <- NULL
    tm_num <- NULL
    cls_levels <- character(0)

    if (has_train) {
        if (identical(mode_chr, "classification")) {
            y_raw <- as.character(train_df[[outcome_col]])
            ok_y <- !is.na(y_raw) & nzchar(trimws(y_raw))
            if (!is.null(selected_classes) && length(selected_classes) >= 2L) {
                ok_y <- ok_y & (y_raw %in% selected_classes)
            }
            if (sum(ok_y) >= 3L && length(unique(y_raw[ok_y])) >= 2L) {
                train_df <- train_df[ok_y, , drop = FALSE]
                y_cls <- as.character(train_df[[outcome_col]])
                cls_levels <- unique(y_cls)
            } else {
                has_train <- FALSE
            }
        } else if (identical(mode_chr, "regression")) {
            y_raw <- suppressWarnings(as.numeric(as.character(train_df[[outcome_col]])))
            ok_y <- is.finite(y_raw)
            if (sum(ok_y) >= 4L && stats::sd(y_raw[ok_y]) > 0) {
                train_df <- train_df[ok_y, , drop = FALSE]
                y_num <- y_raw[ok_y]
            } else {
                has_train <- FALSE
            }
        } else if (identical(mode_chr, "survival")) {
            ev_raw <- suppressWarnings(as.integer(as.numeric(as.character(train_df[[outcome_col]]))))
            tm_raw <- if (!is.null(survival_time_col) && (survival_time_col %in% names(train_df))) {
                suppressWarnings(as.numeric(as.character(train_df[[survival_time_col]])))
            } else {
                rep(NA_real_, nrow(train_df))
            }
            ok_y <- !is.na(ev_raw) & (ev_raw %in% c(0L, 1L)) & is.finite(tm_raw) & (tm_raw > 0)
            if (sum(ok_y) >= 4L && sum(ev_raw[ok_y] == 1L) >= 2L) {
                train_df <- train_df[ok_y, , drop = FALSE]
                y_num <- ev_raw[ok_y]
                tm_num <- tm_raw[ok_y]
            } else {
                has_train <- FALSE
            }
        }
    }

    rows_list <- vector("list", length(u_feats))
    for (i in seq_along(u_feats)) {
        fn <- u_feats[i]
        sub_f <- vi[vi$feature_name == fn, , drop = FALSE]
        imps <- sub_f$score_perc[is.finite(sub_f$score_perc)]
        rks <- sub_f$rank[is.finite(sub_f$rank)]
        n_pres <- length(unique(sub_f$mid))
        mean_imp <- if (length(imps) > 0L) mean(imps) else 0.0
        med_imp <- if (length(imps) > 0L) stats::median(imps) else 0.0
        sd_imp <- if (length(imps) >= 2L) stats::sd(imps) else 0.0
        med_rk <- if (length(rks) > 0L) stats::median(rks) else NA_real_
        mean_rk <- if (length(rks) > 0L) mean(rks) else NA_real_
        top20_pct <- 100.0 * sum(sub_f$in_top20) / total_models
        cons_score <- mean_imp * (n_pres / total_models) * (0.5 + 0.5 * (top20_pct / 100.0))

        orig_name <- if (!is.null(feature_orig_map) && (fn %in% names(feature_orig_map)) && !is.na(feature_orig_map[[fn]]) && nzchar(trimws(as.character(feature_orig_map[[fn]])))) {
            as.character(feature_orig_map[[fn]])
        } else {
            fn
        }

        elevated_cls <- NA_character_
        direction <- NA_character_
        log2fc <- NA_real_
        mean_diff <- NA_real_
        hedges_g <- NA_real_
        cliffs_delta <- NA_real_
        uni_auroc <- NA_real_
        uni_p <- NA_real_
        spearman_rho <- NA_real_
        pearson_r <- NA_real_
        hazard_ratio <- NA_real_
        uni_cindex <- NA_real_
        effect_note <- ""
        grp_means <- list()
        grp_medians <- list()

        if (has_train && (fn %in% names(train_df))) {
            xv <- suppressWarnings(as.numeric(as.character(train_df[[fn]])))
            fin <- is.finite(xv)

            if (identical(mode_chr, "classification") && sum(fin) >= 3L && length(unique(y_cls[fin])) >= 2L) {
                x_ok <- xv[fin]
                y_ok <- y_cls[fin]
                lvls_ok <- cls_levels[cls_levels %in% unique(y_ok)]
                for (cl in lvls_ok) {
                    xc <- x_ok[y_ok == cl]
                    grp_means[[cl]] <- round(mean(xc), 6)
                    grp_medians[[cl]] <- round(stats::median(xc), 6)
                }
                m_vec <- unlist(grp_means)
                med_vec <- unlist(grp_medians)
                if (length(unique(m_vec)) == 1L && length(unique(med_vec)) == 1L) {
                    elevated_cls <- lvls_ok[1L]
                    direction <- "\u2194 Tied"
                } else {
                    max_m <- max(m_vec)
                    tied_m <- names(m_vec)[m_vec == max_m]
                    elevated_cls <- if (length(tied_m) == 1L) tied_m else tied_m[which.max(med_vec[tied_m])]
                    direction <- paste0("\u2191 ", elevated_cls)
                }

                if (length(lvls_ok) == 2L) {
                    other_cls <- setdiff(lvls_ok, elevated_cls)[1L]
                    x_hi <- x_ok[y_ok == elevated_cls]
                    x_lo <- x_ok[y_ok == other_cls]
                    mean_diff <- round(mean(x_hi) - mean(x_lo), 6)
                    if (min(x_ok) >= 0) {
                        log2fc <- round(log2((mean(x_hi) + 1e-6) / (mean(x_lo) + 1e-6)), 6)
                    } else {
                        log2fc <- NA_real_
                        effect_note <- "mean_diff_negative_scale"
                    }
                    hedges_g <- compute_hedges_g(x_hi, x_lo)
                    cliffs_delta <- compute_cliffs_delta(x_hi, x_lo)
                    uni_auroc <- tryCatch(
                        round(as.numeric(pROC::auc(pROC::roc(ifelse(y_ok == elevated_cls, 1L, 0L), x_ok, direction = "auto", quiet = TRUE))), 6),
                        error = function(e) NA_real_
                    )
                    uni_p <- tryCatch(
                        as.numeric(stats::wilcox.test(x_hi, x_lo, exact = FALSE)$p.value),
                        error = function(e) NA_real_
                    )
                } else {
                    low_cls <- names(m_vec)[which.min(m_vec)]
                    x_hi <- x_ok[y_ok == elevated_cls]
                    x_rest <- x_ok[y_ok != elevated_cls]
                    x_lo <- x_ok[y_ok == low_cls]
                    mean_diff <- round(mean(x_hi) - mean(x_lo), 6)
                    if (min(x_ok) >= 0) {
                        log2fc <- round(log2((mean(x_hi) + 1e-6) / (mean(x_lo) + 1e-6)), 6)
                    } else {
                        log2fc <- NA_real_
                        effect_note <- "mean_diff_negative_scale"
                    }
                    hedges_g <- compute_hedges_g(x_hi, x_rest)
                    cliffs_delta <- compute_cliffs_delta(x_hi, x_rest)
                    uni_auroc <- tryCatch(
                        round(as.numeric(pROC::auc(pROC::roc(ifelse(y_ok == elevated_cls, 1L, 0L), x_ok, direction = "auto", quiet = TRUE))), 6),
                        error = function(e) NA_real_
                    )
                    uni_p <- tryCatch(
                        as.numeric(stats::kruskal.test(x_ok ~ factor(y_ok))$p.value),
                        error = function(e) NA_real_
                    )
                }
            } else if (identical(mode_chr, "regression") && sum(fin) >= 4L && stats::sd(xv[fin]) > 0) {
                x_ok <- xv[fin]
                y_ok <- y_num[fin]
                spearman_rho <- round(as.numeric(stats::cor(x_ok, y_ok, method = "spearman")), 6)
                pearson_r <- round(as.numeric(stats::cor(x_ok, y_ok, method = "pearson")), 6)
                elevated_cls <- if (spearman_rho >= 0) "High outcome" else "Low outcome"
                direction <- if (spearman_rho >= 0) "\u2191 Positive (rho >= 0)" else "\u2193 Negative (rho < 0)"
                uni_p <- tryCatch(
                    as.numeric(stats::cor.test(x_ok, y_ok, method = "spearman", exact = FALSE)$p.value),
                    error = function(e) NA_real_
                )
            } else if (identical(mode_chr, "survival") && sum(fin) >= 4L && stats::sd(xv[fin]) > 0 && sum(y_num[fin] == 1L) >= 2L) {
                x_ok <- xv[fin]
                ev_ok <- y_num[fin]
                tm_ok <- tm_num[fin]
                x_sc <- as.numeric(scale(x_ok))
                cox_fit <- tryCatch(
                    suppressWarnings(survival::coxph(survival::Surv(tm_ok, ev_ok) ~ x_sc)),
                    error = function(e) NULL
                )
                if (!is.null(cox_fit)) {
                    coef_tbl <- summary(cox_fit)$coefficients
                    beta <- suppressWarnings(as.numeric(coef_tbl[1L, "coef"]))
                    if (is.finite(beta)) {
                        hazard_ratio <- round(exp(max(min(beta, 20), -20)), 6)
                        elevated_cls <- if (beta >= 0) "High risk" else "Protective"
                        direction <- if (beta >= 0) "\u2191 Risk (HR > 1)" else "\u2193 Protective (HR < 1)"
                    }
                    pval <- suppressWarnings(as.numeric(coef_tbl[1L, "Pr(>|z|)"]))
                    if (is.finite(pval)) uni_p <- pval
                }
                uni_cindex <- tryCatch(
                    round(as.numeric(survival::concordance(survival::Surv(tm_ok, ev_ok) ~ x_ok, reverse = TRUE)$concordance), 6),
                    error = function(e) NA_real_
                )
            }
        }

        rows_list[[i]] <- list(
            feature = fn,
            original = orig_name,
            consensusScore = round(cons_score, 4),
            meanImportance = round(mean_imp, 4),
            medianImportance = round(med_imp, 4),
            sdImportance = round(sd_imp, 4),
            medianRank = round(med_rk, 2),
            meanRank = round(mean_rk, 2),
            nModelsPresent = as.integer(n_pres),
            totalModels = as.integer(total_models),
            top20AgreementPct = round(top20_pct, 2),
            elevatedClass = elevated_cls,
            direction = direction,
            log2FC = log2fc,
            meanDiff = mean_diff,
            hedgesG = hedges_g,
            cliffsDelta = cliffs_delta,
            univariateAUROC = uni_auroc,
            spearmanRho = spearman_rho,
            pearsonR = pearson_r,
            hazardRatio = hazard_ratio,
            univariateCIndex = uni_cindex,
            univariatePValue = uni_p,
            fdrQValue = NA_real_,
            effectNote = effect_note,
            groupMeans = grp_means,
            groupMedians = grp_medians
        )
    }

    p_raw <- vapply(rows_list, function(r) if (is.null(r$univariatePValue) || !is.finite(r$univariatePValue)) NA_real_ else as.numeric(r$univariatePValue), numeric(1))
    fdr_vec <- rep(NA_real_, length(p_raw))
    ok_p <- is.finite(p_raw)
    if (any(ok_p)) {
        fdr_vec[ok_p] <- stats::p.adjust(p_raw[ok_p], method = "BH")
    }
    for (i in seq_along(rows_list)) {
        rows_list[[i]]$fdrQValue <- if (is.finite(fdr_vec[i])) fdr_vec[i] else NA_real_
    }

    ord <- order(
        -vapply(rows_list, `[[`, numeric(1), "consensusScore"),
        vapply(rows_list, function(r) ifelse(is.finite(r$medianRank), r$medianRank, Inf), numeric(1)),
        -vapply(rows_list, `[[`, numeric(1), "meanImportance")
    )
    rows_list <- rows_list[ord]
    for (i in seq_along(rows_list)) {
        rows_list[[i]]$consensusRank <- as.integer(i)
    }
    rows_list
}

leaderboard_to_df <- function(leaderboard_list) {
    if (length(leaderboard_list) == 0L) return(data.frame())
    data.frame(
        consensusRank = vapply(leaderboard_list, function(r) as.integer(r$consensusRank), integer(1)),
        feature = vapply(leaderboard_list, function(r) as.character(r$feature), character(1)),
        original = vapply(leaderboard_list, function(r) as.character(r$original), character(1)),
        consensusScore = vapply(leaderboard_list, function(r) as.numeric(r$consensusScore), numeric(1)),
        meanImportance = vapply(leaderboard_list, function(r) as.numeric(r$meanImportance), numeric(1)),
        medianImportance = vapply(leaderboard_list, function(r) as.numeric(r$medianImportance), numeric(1)),
        sdImportance = vapply(leaderboard_list, function(r) as.numeric(r$sdImportance), numeric(1)),
        medianRank = vapply(leaderboard_list, function(r) as.numeric(r$medianRank), numeric(1)),
        nModelsPresent = vapply(leaderboard_list, function(r) as.integer(r$nModelsPresent), integer(1)),
        totalModels = vapply(leaderboard_list, function(r) as.integer(r$totalModels), integer(1)),
        top20AgreementPct = vapply(leaderboard_list, function(r) as.numeric(r$top20AgreementPct), numeric(1)),
        elevatedClass = vapply(leaderboard_list, function(r) as.character(r$elevatedClass %||% NA_character_), character(1)),
        direction = vapply(leaderboard_list, function(r) as.character(r$direction %||% NA_character_), character(1)),
        log2FC = vapply(leaderboard_list, function(r) as.numeric(r$log2FC %||% NA_real_), numeric(1)),
        meanDiff = vapply(leaderboard_list, function(r) as.numeric(r$meanDiff %||% NA_real_), numeric(1)),
        hedgesG = vapply(leaderboard_list, function(r) as.numeric(r$hedgesG %||% NA_real_), numeric(1)),
        cliffsDelta = vapply(leaderboard_list, function(r) as.numeric(r$cliffsDelta %||% NA_real_), numeric(1)),
        univariateAUROC = vapply(leaderboard_list, function(r) as.numeric(r$univariateAUROC %||% NA_real_), numeric(1)),
        spearmanRho = vapply(leaderboard_list, function(r) as.numeric(r$spearmanRho %||% NA_real_), numeric(1)),
        pearsonR = vapply(leaderboard_list, function(r) as.numeric(r$pearsonR %||% NA_real_), numeric(1)),
        hazardRatio = vapply(leaderboard_list, function(r) as.numeric(r$hazardRatio %||% NA_real_), numeric(1)),
        univariateCIndex = vapply(leaderboard_list, function(r) as.numeric(r$univariateCIndex %||% NA_real_), numeric(1)),
        univariatePValue = vapply(leaderboard_list, function(r) as.numeric(r$univariatePValue %||% NA_real_), numeric(1)),
        fdrQValue = vapply(leaderboard_list, function(r) as.numeric(r$fdrQValue %||% NA_real_), numeric(1)),
        stringsAsFactors = FALSE
    )
}

#' @title Pareto Minimal k-Marker Panel Builder (Training-Partition Only, 1-SE Rule)
build_pareto_panel <- function(
    leaderboard_list,
    train_df,
    outcome_col,
    outcome_mode = "classification",
    survival_time_col = NULL,
    group_vec = NULL,
    pre_process = NULL,
    top_k_max = 25L,
    cv_folds = 5L,
    pareto_engine = "auto",
    selected_classes = NULL,
    cache_key = "pareto",
    cache_dir = cons_resolve_cache_dir(),
    write_plot = TRUE
) {
    mode_chr <- tolower(trimws(as.character(outcome_mode %||% "classification")[1]))
    if (!(mode_chr %in% c("classification", "regression", "survival"))) mode_chr <- "classification"

    ranked_feats <- vapply(leaderboard_list, `[[`, character(1), "feature")
    valid_feats <- intersect(ranked_feats, names(train_df))
    if (length(valid_feats) == 0L || !is.data.frame(train_df) || nrow(train_df) < 6L || !(outcome_col %in% names(train_df))) {
        return(list(curve = data.frame(), optimalK1SE = NULL, bestK = NULL, panelFeatures = character(0), panelFeaturesByK = list(), plot = NULL, plot_png = NULL))
    }

    # Filter rows cleanly for mode
    if (identical(mode_chr, "classification")) {
        y_raw <- as.character(train_df[[outcome_col]])
        ok_y <- !is.na(y_raw) & nzchar(trimws(y_raw))
        if (!is.null(selected_classes) && length(selected_classes) >= 2L) ok_y <- ok_y & (y_raw %in% selected_classes)
        train_df <- train_df[ok_y, , drop = FALSE]
        if (!is.null(group_vec)) group_vec <- group_vec[ok_y]
        y_vec <- as.character(train_df[[outcome_col]])
        cls_lvls <- unique(y_vec)
        if (length(cls_lvls) < 2L || min(table(y_vec)) < 2L) {
            return(list(curve = data.frame(), optimalK1SE = NULL, bestK = NULL, panelFeatures = character(0), panelFeaturesByK = list(), plot = NULL, plot_png = NULL))
        }
    } else if (identical(mode_chr, "regression")) {
        y_num <- suppressWarnings(as.numeric(as.character(train_df[[outcome_col]])))
        ok_y <- is.finite(y_num)
        train_df <- train_df[ok_y, , drop = FALSE]
        if (!is.null(group_vec)) group_vec <- group_vec[ok_y]
        y_vec <- suppressWarnings(as.numeric(as.character(train_df[[outcome_col]])))
    } else {
        ev_raw <- suppressWarnings(as.integer(as.numeric(as.character(train_df[[outcome_col]]))))
        tm_raw <- if (!is.null(survival_time_col) && (survival_time_col %in% names(train_df))) suppressWarnings(as.numeric(as.character(train_df[[survival_time_col]]))) else rep(NA_real_, nrow(train_df))
        ok_y <- !is.na(ev_raw) & (ev_raw %in% c(0L, 1L)) & is.finite(tm_raw) & (tm_raw > 0)
        train_df <- train_df[ok_y, , drop = FALSE]
        if (!is.null(group_vec)) group_vec <- group_vec[ok_y]
        y_vec <- as.integer(suppressWarnings(as.numeric(as.character(train_df[[outcome_col]]))))
        tm_vec <- suppressWarnings(as.numeric(as.character(train_df[[survival_time_col]])))
    }

    M <- min(max(1L, as.integer(top_k_max)), length(valid_feats))
    top_feats <- valid_feats[seq_len(M)]
    k_grid <- if (M <= 15L) {
        seq_len(M)
    } else {
        sort(unique(c(seq_len(min(10L, M)), as.integer(round(seq(11L, M, length.out = 10L))))))
    }

    # Build deterministic CV folds
    n_obs <- nrow(train_df)
    k_folds <- max(2L, min(as.integer(cv_folds), n_obs))
    if (identical(mode_chr, "classification")) {
        k_folds <- max(2L, min(k_folds, min(as.integer(table(y_vec)))))
    } else if (identical(mode_chr, "survival")) {
        k_folds <- max(2L, min(k_folds, sum(y_vec == 1L)))
    }

    set.seed(1337L)
    val_folds <- NULL
    if (!is.null(group_vec) && length(group_vec) == n_obs && length(unique(group_vec)) >= 3L && exists("pandoraGroupFolds", mode = "function")) {
        k_grp <- max(2L, min(k_folds, length(unique(group_vec))))
        gkf <- tryCatch(pandoraGroupFolds(group = group_vec, y = y_vec, k = k_grp, repeats = 1L), error = function(e) NULL)
        if (!is.null(gkf) && length(gkf) >= 2L) {
            val_folds <- lapply(gkf, function(tr_i) setdiff(seq_len(n_obs), tr_i))
        }
    }
    if (is.null(val_folds)) {
        f_target <- if (identical(mode_chr, "regression")) y_vec else factor(y_vec)
        val_folds <- caret::createFolds(f_target, k = k_folds, list = TRUE, returnTrain = FALSE)
    }

    # Identify assay preprocessing methods if configured
    assay_methods <- character(0)
    if (!is.null(pre_process) && exists("splitPreProcessMethods", mode = "function")) {
        assay_methods <- splitPreProcessMethods(pre_process)$assay_all
    }

    primary_metric_name <- if (identical(mode_chr, "classification")) "AUROC" else if (identical(mode_chr, "regression")) "Rsquared" else "CIndex"
    secondary_metric_name <- if (identical(mode_chr, "classification")) "Accuracy" else if (identical(mode_chr, "regression")) "RMSE" else "LogRankNegLog10P"

    use_ranger <- identical(pareto_engine, "auto") || identical(pareto_engine, "ranger")
    if (use_ranger && !requireNamespace("ranger", quietly = TRUE)) use_ranger <- FALSE

    curve_rows <- vector("list", length(k_grid))
    panel_by_k <- list()

    for (ki in seq_along(k_grid)) {
        k_val <- k_grid[ki]
        k_feats <- top_feats[seq_len(k_val)]
        panel_by_k[[as.character(k_val)]] <- I(as.character(k_feats))

        prim_scores <- rep(NA_real_, length(val_folds))
        sec_scores <- rep(NA_real_, length(val_folds))

        for (fi in seq_along(val_folds)) {
            te_idx <- val_folds[[fi]]
            tr_idx <- setdiff(seq_len(n_obs), te_idx)
            if (length(tr_idx) < 3L || length(te_idx) < 1L) next

            X_tr <- train_df[tr_idx, k_feats, drop = FALSE]
            X_te <- train_df[te_idx, k_feats, drop = FALSE]
            for (cn in k_feats) {
                X_tr[[cn]] <- suppressWarnings(as.numeric(as.character(X_tr[[cn]])))
                X_te[[cn]] <- suppressWarnings(as.numeric(as.character(X_te[[cn]])))
            }

            if (length(assay_methods) > 0L && exists("pandoraAssayTransformFit", mode = "function")) {
                afit <- tryCatch(pandoraAssayTransformFit(X_tr, assay_methods, k_feats), error = function(e) NULL)
                if (!is.null(afit)) {
                    X_tr <- pandoraAssayTransformApply(X_tr, afit)
                    X_te <- pandoraAssayTransformApply(X_te, afit)
                }
            }

            # Fold median imputation strictly from X_tr
            for (cn in k_feats) {
                v_tr <- X_tr[[cn]]
                fin_tr <- is.finite(v_tr)
                med <- if (any(fin_tr)) stats::median(v_tr[fin_tr]) else 0.0
                if (!is.finite(med)) med <- 0.0
                if (!all(fin_tr)) X_tr[[cn]][!fin_tr] <- med
                v_te <- X_te[[cn]]
                fin_te <- is.finite(v_te)
                if (!all(fin_te)) X_te[[cn]][!fin_te] <- med
            }

            safe_names <- make.names(k_feats, unique = TRUE)
            colnames(X_tr) <- safe_names
            colnames(X_te) <- safe_names

            if (identical(mode_chr, "classification")) {
                y_tr <- y_vec[tr_idx]
                y_te <- y_vec[te_idx]
                lvls <- cls_lvls[cls_lvls %in% unique(y_tr)]
                if (length(lvls) < 2L) next
                y_tr_fac <- factor(y_tr, levels = lvls)

                prob_mat <- NULL
                pred_cls <- NULL
                if (use_ranger && !identical(pareto_engine, "glmnet")) {
                    rf_mod <- tryCatch(
                        ranger::ranger(x = X_tr, y = y_tr_fac, probability = TRUE, num.trees = 200L, num.threads = 1L, seed = 1337L + fi),
                        error = function(e) NULL
                    )
                    if (!is.null(rf_mod)) {
                        pr <- stats::predict(rf_mod, data = X_te)$predictions
                        if (is.matrix(pr)) {
                            prob_mat <- pr
                            pred_cls <- colnames(pr)[max.col(pr, ties.method = "first")]
                        }
                    }
                } else if (identical(pareto_engine, "rf") && requireNamespace("randomForest", quietly = TRUE)) {
                    rf_mod <- tryCatch(randomForest::randomForest(x = X_tr, y = y_tr_fac, ntree = 200L), error = function(e) NULL)
                    if (!is.null(rf_mod)) {
                        prob_mat <- stats::predict(rf_mod, newdata = X_te, type = "prob")
                        pred_cls <- as.character(stats::predict(rf_mod, newdata = X_te, type = "response"))
                    }
                } else if (k_val >= 2L && requireNamespace("glmnet", quietly = TRUE)) {
                    fam <- if (length(lvls) == 2L) "binomial" else "multinomial"
                    g_mod <- tryCatch(glmnet::cv.glmnet(as.matrix(X_tr), y_tr_fac, family = fam, nfolds = min(5L, nrow(X_tr))), error = function(e) NULL)
                    if (!is.null(g_mod)) {
                        pr_arr <- stats::predict(g_mod, newx = as.matrix(X_te), s = "lambda.min", type = "response")
                        if (length(lvls) == 2L) {
                            p2 <- as.numeric(pr_arr)
                            prob_mat <- cbind(1.0 - p2, p2)
                            colnames(prob_mat) <- lvls
                        } else {
                            prob_mat <- matrix(pr_arr[, , 1L, drop = FALSE], nrow = nrow(X_te), ncol = dim(pr_arr)[2L], dimnames = list(NULL, dimnames(pr_arr)[[2L]]))
                        }
                        pred_cls <- colnames(prob_mat)[max.col(prob_mat, ties.method = "first")]
                    }
                }
                if (is.null(prob_mat) && requireNamespace("ranger", quietly = TRUE)) {
                    rf_mod <- tryCatch(ranger::ranger(x = X_tr, y = y_tr_fac, probability = TRUE, num.trees = 200L, num.threads = 1L, seed = 1337L + fi), error = function(e) NULL)
                    if (!is.null(rf_mod)) {
                        prob_mat <- stats::predict(rf_mod, data = X_te)$predictions
                        pred_cls <- colnames(prob_mat)[max.col(prob_mat, ties.method = "first")]
                    }
                }

                if (!is.null(pred_cls) && !is.null(prob_mat)) {
                    sec_scores[fi] <- mean(pred_cls == y_te)
                    if (length(lvls) == 2L && length(unique(y_te)) == 2L) {
                        pos <- lvls[2L]
                        prim_scores[fi] <- tryCatch(
                            as.numeric(pROC::auc(pROC::roc(ifelse(y_te == pos, 1L, 0L), as.numeric(prob_mat[, pos]), levels = c(0L, 1L), direction = "<", quiet = TRUE))),
                            error = function(e) NA_real_
                        )
                    } else if (length(unique(y_te)) >= 2L) {
                        pres_l <- intersect(lvls, unique(y_te))
                        prim_scores[fi] <- tryCatch(
                            as.numeric(pROC::multiclass.roc(factor(y_te, levels = pres_l), as.data.frame(prob_mat[, pres_l, drop = FALSE]), quiet = TRUE)$auc),
                            error = function(e) NA_real_
                        )
                    }
                }
            } else if (identical(mode_chr, "regression")) {
                y_tr <- y_vec[tr_idx]
                y_te <- y_vec[te_idx]
                pred_num <- NULL
                if (requireNamespace("ranger", quietly = TRUE)) {
                    rf_mod <- tryCatch(ranger::ranger(x = X_tr, y = y_tr, num.trees = 200L, num.threads = 1L, seed = 1337L + fi), error = function(e) NULL)
                    if (!is.null(rf_mod)) pred_num <- as.numeric(stats::predict(rf_mod, data = X_te)$predictions)
                }
                if (!is.null(pred_num) && length(pred_num) == length(y_te)) {
                    rmse_f <- sqrt(mean((y_te - pred_num)^2))
                    sec_scores[fi] <- rmse_f
                    tss_f <- sum((y_te - mean(y_te))^2)
                    prim_scores[fi] <- if (tss_f > 0 && stats::sd(pred_num) > 0) stats::cor(y_te, pred_num)^2 else NA_real_
                }
            } else if (identical(mode_chr, "survival")) {
                ev_tr <- y_vec[tr_idx]
                tm_tr <- tm_vec[tr_idx]
                ev_te <- y_vec[te_idx]
                tm_te <- tm_vec[te_idx]
                if (sum(ev_tr == 1L) < 2L || sum(ev_te == 1L) < 1L) next
                lp <- NULL
                if (k_val >= 2L && requireNamespace("glmnet", quietly = TRUE)) {
                    g_cox <- tryCatch(
                        glmnet::cv.glmnet(as.matrix(X_tr), survival::Surv(tm_tr, ev_tr), family = "cox", nfolds = min(5L, sum(ev_tr == 1L))),
                        error = function(e) NULL
                    )
                    if (!is.null(g_cox)) {
                        lp <- as.numeric(stats::predict(g_cox, newx = as.matrix(X_te), s = "lambda.min", type = "link"))
                    }
                }
                if (is.null(lp)) {
                    df_tr_s <- cbind(data.frame(time = tm_tr, event = ev_tr), X_tr)
                    c_fit <- tryCatch(suppressWarnings(survival::coxph(survival::Surv(time, event) ~ ., data = df_tr_s)), error = function(e) NULL)
                    if (!is.null(c_fit)) {
                        lp <- tryCatch(as.numeric(stats::predict(c_fit, newdata = X_te, type = "lp")), error = function(e) NULL)
                    }
                }
                if (!is.null(lp) && all(is.finite(lp))) {
                    prim_scores[fi] <- tryCatch(
                        as.numeric(survival::concordance(survival::Surv(tm_te, ev_te) ~ lp, reverse = TRUE)$concordance),
                        error = function(e) NA_real_
                    )
                    sec_scores[fi] <- prim_scores[fi]
                }
            }
        }

        fin_p <- prim_scores[is.finite(prim_scores)]
        fin_s <- sec_scores[is.finite(sec_scores)]
        m_p <- if (length(fin_p) > 0L) mean(fin_p) else NA_real_
        sd_p <- if (length(fin_p) >= 2L) stats::sd(fin_p) else 0.0
        se_p <- if (length(fin_p) >= 1L) sd_p / sqrt(length(fin_p)) else 0.0
        ci_lo <- if (is.finite(m_p)) max(0.0, m_p - 1.96 * se_p) else NA_real_
        ci_hi <- if (is.finite(m_p)) min(1.0, m_p + 1.96 * se_p) else NA_real_

        curve_rows[[ki]] <- data.frame(
            k = as.integer(k_val),
            meanScore = round(m_p, 6),
            sdScore = round(sd_p, 6),
            seScore = round(se_p, 6),
            ci95Low = round(ci_lo, 6),
            ci95High = round(ci_hi, 6),
            secondaryMean = if (length(fin_s) > 0L) round(mean(fin_s), 6) else NA_real_,
            secondarySD = if (length(fin_s) >= 2L) round(stats::sd(fin_s), 6) else 0.0,
            metricName = primary_metric_name,
            secondaryMetricName = secondary_metric_name,
            stringsAsFactors = FALSE
        )
    }

    curve_df <- do.call(rbind, curve_rows)
    valid_c <- curve_df[is.finite(curve_df$meanScore), , drop = FALSE]
    if (nrow(valid_c) == 0L) {
        return(list(curve = curve_df, optimalK1SE = NULL, bestK = NULL, panelFeatures = character(0), panelFeaturesByK = panel_by_k, plot = NULL, plot_png = NULL))
    }

    best_idx <- which.max(valid_c$meanScore)
    best_k <- valid_c$k[best_idx]
    thr_1se <- valid_c$meanScore[best_idx] - valid_c$seScore[best_idx]
    opt_idx <- which(valid_c$meanScore >= thr_1se)[1L]
    opt_k_1se <- valid_c$k[opt_idx]
    panel_feats <- top_feats[seq_len(opt_k_1se)]

    plot_svg <- NULL
    plot_png <- NULL
    if (isTRUE(write_plot)) {
        p_pareto <- ggplot2::ggplot(valid_c, ggplot2::aes(x = k, y = meanScore)) +
            ggplot2::geom_ribbon(ggplot2::aes(ymin = ci95Low, ymax = ci95High), fill = "#3b82f6", alpha = 0.18) +
            ggplot2::geom_line(color = "#1d4ed8", linewidth = 1.1) +
            ggplot2::geom_point(color = "#1e3a8a", size = 2.6) +
            ggplot2::geom_hline(yintercept = thr_1se, linetype = "dotted", color = "#64748b") +
            ggplot2::geom_vline(xintercept = opt_k_1se, linetype = "dashed", color = "#dc2626", linewidth = 0.9) +
            ggplot2::annotate(
                "label",
                x = opt_k_1se,
                y = min(valid_c$ci95Low, na.rm = TRUE),
                label = sprintf("1-SE Optimal k* = %d\n(%s = %.3f)", opt_k_1se, primary_metric_name, valid_c$meanScore[opt_idx]),
                hjust = if (opt_k_1se > 0.65 * max(valid_c$k)) 1.05 else -0.05,
                vjust = 0.0,
                size = 3.3,
                fill = "#fef2f2",
                color = "#991b1b"
            ) +
            ggplot2::scale_x_continuous(breaks = valid_c$k) +
            ggplot2::labs(
                title = "Pareto Minimal k-Marker Panel Selection Curve (Training-Partition CV)",
                subtitle = sprintf("1-SE parsimony rule across top consensus markers (%s ± 95%% CI)", primary_metric_name),
                x = "Number of Top Consensus Features (k)",
                y = paste0("Cross-Validated ", primary_metric_name)
            ) +
            ggplot2::theme_bw(base_size = 11)
        p_res <- cons_save_ggplot_pair(p_pareto, "pareto_panel", cache_key, cache_dir, w = 9.5, h = 5.4)
        plot_svg <- p_res$svg
        plot_png <- p_res$png
    }

    list(
        curve = curve_df,
        optimalK1SE = as.integer(opt_k_1se),
        bestK = as.integer(best_k),
        panelFeatures = I(as.character(panel_feats)),
        panelFeaturesByK = panel_by_k,
        plot = plot_svg,
        plot_png = plot_png
    )
}

#' @title Normalize gene symbol for BTM/immune module lookup
normalize_gene_symbol <- function(x) {
    s <- toupper(trimws(as.character(x)))
    s <- sub("\\.[0-9]+$", "", s)
    s <- sub("_AT$", "", s)
    s
}

resolve_immune_modules_json_path <- function() {
    candidates <- c(
        "server/plots/variableImportance/data/immune_modules.json",
        if (exists("SERVER_NAME", inherits = TRUE)) paste0("server/", SERVER_NAME, "/variableImportance/data/immune_modules.json") else NULL,
        "data/immune_modules.json"
    )
    for (p in candidates) {
        if (!is.null(p) && file.exists(p)) return(p)
    }
    candidates[1L]
}

#' @title Curated Immune Module / BTM Enrichment (Fisher Exact ORA + Rank Wilcoxon + BH-FDR)
run_btm_enrichment <- function(
    leaderboard_list,
    min_module_size = 3L,
    cache_key = "btm",
    cache_dir = cons_resolve_cache_dir(),
    write_plot = TRUE
) {
    json_path <- resolve_immune_modules_json_path()
    if (!file.exists(json_path)) {
        stop("Curated immune_modules.json knowledgebase not found at ", json_path)
    }
    kb <- jsonlite::fromJSON(json_path, simplifyVector = FALSE)

    # Map consensus features to normalized HGNC symbol (keep highest consensusScore & lowest FDR)
    feat_raw <- vapply(leaderboard_list, `[[`, character(1), "feature")
    orig_raw <- vapply(leaderboard_list, `[[`, character(1), "original")
    c_scores <- vapply(leaderboard_list, `[[`, numeric(1), "consensusScore")
    fdr_vals <- vapply(leaderboard_list, function(r) as.numeric(r$fdrQValue %||% NA_real_), numeric(1))

    # Prefer original header symbol when remapped name was sanitized
    norm_orig <- normalize_gene_symbol(orig_raw)
    norm_feat <- normalize_gene_symbol(feat_raw)
    all_kb_genes <- unique(unlist(lapply(kb, function(m) normalize_gene_symbol(unlist(m$genes))), use.names = FALSE))

    use_sym <- ifelse(norm_orig %in% all_kb_genes, norm_orig, norm_feat)
    sym_df <- data.frame(
        symbol = use_sym,
        score = c_scores,
        fdr = fdr_vals,
        stringsAsFactors = FALSE
    )
    sym_df <- sym_df[!is.na(sym_df$symbol) & nzchar(sym_df$symbol), , drop = FALSE]
    sym_df <- sym_df[order(-sym_df$score, ifelse(is.finite(sym_df$fdr), sym_df$fdr, 1.0)), , drop = FALSE]
    sym_df <- sym_df[!duplicated(sym_df$symbol), , drop = FALSE]

    unique_u <- sym_df$symbol
    u_scores <- stats::setNames(sym_df$score, sym_df$symbol)
    matched_count <- sum(unique_u %in% all_kb_genes)

    if (matched_count < 2L) {
        return(list(
            status = "no_gene_matches",
            matchedFeaturesCount = as.integer(matched_count),
            totalFeatures = as.integer(length(unique_u)),
            targetSetSize = 0L,
            modules = list(),
            plot = NULL,
            plot_png = NULL,
            statusNote = "Feature identifiers did not match >= 2 canonical human immune gene symbols (e.g., clinical/cytokine/metabolite labels); curated BTM/immune gene-set enrichment was skipped."
        ))
    }

    n_sig <- sum(is.finite(sym_df$fdr) & sym_df$fdr < 0.05)
    if (n_sig >= 5L && n_sig <= 0.5 * nrow(sym_df)) {
        target_set <- sym_df$symbol[is.finite(sym_df$fdr) & sym_df$fdr < 0.05]
    } else {
        n_top <- max(5L, min(50L, as.integer(ceiling(0.20 * nrow(sym_df))), nrow(sym_df)))
        target_set <- sym_df$symbol[seq_len(n_top)]
    }

    min_mod <- max(2L, as.integer(min_module_size))
    mod_rows <- list()
    for (m in kb) {
        mod_genes <- unique(normalize_gene_symbol(unlist(m$genes)))
        overlap_u <- intersect(mod_genes, unique_u)
        if (length(overlap_u) < min_mod) next

        hits <- intersect(overlap_u, target_set)
        a <- length(hits)
        b <- length(target_set) - a
        c_cnt <- length(overlap_u) - a
        d <- length(unique_u) - a - b - c_cnt

        ora_p <- if (a == 0L || b < 0L || c_cnt < 0L || d < 0L) {
            1.0
        } else {
            tryCatch(
                as.numeric(stats::fisher.test(matrix(c(a, c_cnt, b, d), nrow = 2L), alternative = "greater")$p.value),
                error = function(e) 1.0
            )
        }
        fold_enr <- (a / max(1L, length(target_set))) / (length(overlap_u) / max(1L, length(unique_u)))

        in_mod <- unique_u %in% overlap_u
        wilcox_p <- if (sum(in_mod) >= 1L && sum(!in_mod) >= 1L) {
            tryCatch(
                as.numeric(stats::wilcox.test(u_scores[in_mod], u_scores[!in_mod], alternative = "greater", exact = FALSE)$p.value),
                error = function(e) 1.0
            )
        } else {
            1.0
        }

        mod_rows[[length(mod_rows) + 1L]] <- list(
            moduleId = as.character(m$id),
            moduleName = as.character(m$name),
            category = as.character(m$category %||% "Immunology"),
            source = as.character(m$source %||% "Curated BTM/Hallmark"),
            moduleSize = length(mod_genes),
            universeOverlap = length(overlap_u),
            overlapCount = as.integer(a),
            overlapGenes = I(as.character(hits)),
            foldEnrichment = round(fold_enr, 4),
            oraPValue = ora_p,
            oraFDR = NA_real_,
            wilcoxPValue = wilcox_p,
            wilcoxFDR = NA_real_
        )
    }

    if (length(mod_rows) == 0L) {
        return(list(
            status = "no_eligible_modules",
            matchedFeaturesCount = as.integer(matched_count),
            totalFeatures = as.integer(length(unique_u)),
            targetSetSize = as.integer(length(target_set)),
            modules = list(),
            plot = NULL,
            plot_png = NULL,
            statusNote = sprintf("Matched %d gene symbol(s), but no immune module met minModuleSize = %d overlap.", matched_count, min_mod)
        ))
    }

    ora_ps <- vapply(mod_rows, `[[`, numeric(1), "oraPValue")
    wil_ps <- vapply(mod_rows, `[[`, numeric(1), "wilcoxPValue")
    ora_fdrs <- stats::p.adjust(ora_ps, method = "BH")
    wil_fdrs <- stats::p.adjust(wil_ps, method = "BH")
    for (i in seq_along(mod_rows)) {
        mod_rows[[i]]$oraFDR <- ora_fdrs[i]
        mod_rows[[i]]$wilcoxFDR <- wil_fdrs[i]
    }

    ord <- order(pmin(ora_fdrs, wil_fdrs), ora_ps, -vapply(mod_rows, `[[`, numeric(1), "foldEnrichment"))
    mod_rows <- mod_rows[ord]

    plot_svg <- NULL
    plot_png <- NULL
    if (isTRUE(write_plot)) {
        top_n <- min(15L, length(mod_rows))
        top_m <- mod_rows[seq_len(top_n)]
        df_plot <- data.frame(
            moduleName = vapply(top_m, function(x) paste0(x$moduleName, " (", x$overlapCount, "/", x$universeOverlap, ")"), character(1)),
            foldEnrichment = vapply(top_m, `[[`, numeric(1), "foldEnrichment"),
            overlapCount = vapply(top_m, `[[`, integer(1), "overlapCount"),
            oraFDR = vapply(top_m, `[[`, numeric(1), "oraFDR"),
            wilcoxFDR = vapply(top_m, `[[`, numeric(1), "wilcoxFDR"),
            stringsAsFactors = FALSE
        )
        df_plot$negLog10FDR <- -log10(pmax(pmin(df_plot$oraFDR, df_plot$wilcoxFDR), 1e-12))
        df_plot$xVal <- ifelse(df_plot$foldEnrichment > 0, df_plot$foldEnrichment, df_plot$negLog10FDR)
        df_plot$moduleName <- factor(df_plot$moduleName, levels = rev(unique(df_plot$moduleName)))

        p_btm <- ggplot2::ggplot(df_plot, ggplot2::aes(x = negLog10FDR, y = moduleName, size = pmax(1L, overlapCount), color = foldEnrichment)) +
            ggplot2::geom_point(alpha = 0.88) +
            ggplot2::geom_vline(xintercept = -log10(0.05), linetype = "dashed", color = "#dc2626", linewidth = 0.7) +
            ggplot2::scale_color_gradient(low = "#3b82f6", high = "#b91c1c") +
            ggplot2::scale_size_continuous(range = c(2.5, 7.5)) +
            ggplot2::labs(
                title = "Curated Immune Module & BTM Enrichment",
                subtitle = sprintf("Matched %d/%d features | Top %d modules (red dashed line: BH-FDR = 0.05)", matched_count, length(unique_u), top_n),
                x = expression(-log[10]("min(ORA FDR, Rank Wilcoxon FDR)")),
                y = NULL,
                size = "Target Hits",
                color = "Fold Enrich."
            ) +
            ggplot2::theme_bw(base_size = 11) +
            ggplot2::theme(axis.text.y = ggplot2::element_text(size = 9.5))

        p_res <- cons_save_ggplot_pair(p_btm, "btm_enrichment", cache_key, cache_dir, w = 10.0, h = max(4.8, 0.36 * top_n + 2.0))
        plot_svg <- p_res$svg
        plot_png <- p_res$png
    }

    list(
        status = "ok",
        matchedFeaturesCount = as.integer(matched_count),
        totalFeatures = as.integer(length(unique_u)),
        targetSetSize = as.integer(length(target_set)),
        modules = mod_rows,
        plot = plot_svg,
        plot_png = plot_png,
        statusNote = sprintf("Evaluated %d immune modules against %d matched HGNC symbols.", length(mod_rows), matched_count)
    )
}
