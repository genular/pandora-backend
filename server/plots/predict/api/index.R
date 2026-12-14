predict_round_or_null <- function(val, digits = 4L) {
    if (is.null(val) || length(val) == 0L) return(NULL)
    num <- suppressWarnings(as.numeric(val)[1])
    if (is.na(num) || !is.finite(num)) return(NULL)
    round(num, digits)
}

predict_compute_delong_and_chance <- function(truth_mapped, pred_vec, prob_mat, classes) {
    k_cls <- length(classes)
    eval_n <- length(truth_mapped)
    delong_ci <- NULL
    per_cls_delong <- NULL

    if (!is.null(prob_mat) && is.matrix(prob_mat) && nrow(prob_mat) >= eval_n) {
        if (k_cls == 2L && classes[1L] %in% colnames(prob_mat)) {
            pos_cls <- classes[1L]
            resp <- ifelse(truth_mapped == pos_cls, 1L, 0L)
            scores <- suppressWarnings(as.numeric(prob_mat[, pos_cls]))
            ok <- is.finite(scores) & !is.na(resp)
            if (sum(resp[ok] == 1L) >= 1L && sum(resp[ok] == 0L) >= 1L) {
                roc_obj <- tryCatch(
                    pROC::roc(response = resp[ok], predictor = scores[ok], levels = c(0L, 1L), direction = "<", quiet = TRUE),
                    error = function(e) NULL
                )
                if (!is.null(roc_obj)) {
                    ci_v <- tryCatch(suppressWarnings(as.numeric(pROC::ci.auc(roc_obj, method = "delong"))), error = function(e) NULL)
                    auc_v <- suppressWarnings(as.numeric(pROC::auc(roc_obj)))
                    delong_ci <- list(
                        auc = predict_round_or_null(if (!is.null(ci_v) && length(ci_v) >= 3L) ci_v[2L] else auc_v, 4L),
                        lower95 = predict_round_or_null(if (!is.null(ci_v) && length(ci_v) >= 3L) ci_v[1L] else NA_real_, 4L),
                        upper95 = predict_round_or_null(if (!is.null(ci_v) && length(ci_v) >= 3L) ci_v[3L] else NA_real_, 4L)
                    )
                }
            }
        } else if (k_cls > 2L) {
            per_cls <- list()
            for (cls in classes) {
                if (!(cls %in% colnames(prob_mat))) next
                resp <- ifelse(truth_mapped == cls, 1L, 0L)
                scores <- suppressWarnings(as.numeric(prob_mat[, cls]))
                ok <- is.finite(scores) & !is.na(resp)
                if (sum(resp[ok] == 1L) >= 1L && sum(resp[ok] == 0L) >= 1L) {
                    roc_obj <- tryCatch(
                        pROC::roc(response = resp[ok], predictor = scores[ok], levels = c(0L, 1L), direction = "<", quiet = TRUE),
                        error = function(e) NULL
                    )
                    if (!is.null(roc_obj)) {
                        ci_v <- tryCatch(suppressWarnings(as.numeric(pROC::ci.auc(roc_obj, method = "delong"))), error = function(e) NULL)
                        auc_v <- suppressWarnings(as.numeric(pROC::auc(roc_obj)))
                        per_cls[[cls]] <- list(
                            auc = predict_round_or_null(if (!is.null(ci_v) && length(ci_v) >= 3L) ci_v[2L] else auc_v, 4L),
                            lower95 = predict_round_or_null(if (!is.null(ci_v) && length(ci_v) >= 3L) ci_v[1L] else NA_real_, 4L),
                            upper95 = predict_round_or_null(if (!is.null(ci_v) && length(ci_v) >= 3L) ci_v[3L] else NA_real_, 4L)
                        )
                    }
                }
            }
            if (length(per_cls) > 0L) per_cls_delong <- per_cls
        }
    }

    p_theo <- NULL
    p_nir <- NULL
    thr_05 <- NULL
    passes_05 <- NULL
    if (eval_n >= 1L && k_cls >= 2L) {
        k_correct <- as.integer(sum(as.character(truth_mapped) == as.character(pred_vec)))
        acc_val <- k_correct / eval_n
        p_theo <- tryCatch(
            as.numeric(stats::binom.test(k_correct, eval_n, p = 1.0 / k_cls, alternative = "greater")$p.value),
            error = function(e) NA_real_
        )
        tbl <- as.numeric(table(factor(as.character(truth_mapped), levels = classes)))
        nir <- max(tbl) / eval_n
        p_nir <- if (is.finite(nir) && nir > 0 && nir < 1) {
            tryCatch(as.numeric(stats::binom.test(k_correct, eval_n, p = nir, alternative = "greater")$p.value), error = function(e) NA_real_)
        } else if (is.finite(nir) && nir >= 1) {
            1.0
        } else {
            NA_real_
        }
        thr_05 <- as.numeric(stats::qbinom(0.95, size = eval_n, prob = 1.0 / k_cls)) / eval_n
        passes_05 <- is.finite(p_theo) && (p_theo < 0.05) && (acc_val > thr_05)
    }

    list(
        delongCI = delong_ci,
        perClassDelongCI = per_cls_delong,
        chancePValue = predict_round_or_null(p_theo, 6L),
        chancePValueNIR = predict_round_or_null(p_nir, 6L),
        chanceThresholdAlpha05 = predict_round_or_null(thr_05, 4L),
        passesSmallSampleAlpha05 = passes_05
    )
}

predict_map_truth_labels <- function(truth_raw, classes, remap_to_orig = NULL) {
    if (is.null(truth_raw) || length(truth_raw) == 0L || length(classes) == 0L) {
        return(character(0))
    }
    t_trim <- trimws(as.character(truth_raw))
    t_trim[!nzchar(t_trim)] <- NA_character_

    t_mapped <- rep(NA_character_, length(t_trim))
    ex_idx <- match(t_trim, classes)
    t_mapped[!is.na(ex_idx)] <- classes[ex_idx[!is.na(ex_idx)]]

    rem <- is.na(t_mapped) & !is.na(t_trim)
    if (any(rem)) {
        lc_classes <- tolower(trimws(classes))
        ci_idx <- match(tolower(t_trim[rem]), lc_classes)
        ok_ci <- !is.na(ci_idx)
        if (any(ok_ci)) {
            t_mapped[which(rem)[ok_ci]] <- classes[ci_idx[ok_ci]]
        }
    }

    rem2 <- is.na(t_mapped) & !is.na(t_trim)
    if (any(rem2) && length(remap_to_orig) > 0L) {
        mi_r <- match(t_trim[rem2], names(remap_to_orig))
        ok_r <- !is.na(mi_r)
        if (any(ok_r)) {
            mapped_vals <- unname(remap_to_orig[mi_r[ok_r]])
            in_cls <- mapped_vals %in% classes
            if (any(in_cls)) {
                t_mapped[which(rem2)[ok_r][in_cls]] <- mapped_vals[in_cls]
            }
        }
    }
    t_mapped
}

predict_compute_classification_eval <- function(truth_raw, pred_vec, prob_mat, classes, remap_to_orig = NULL) {
    if (is.null(truth_raw) || length(classes) == 0L) {
        return(list(metrics = NULL, confusionMatrix = NULL, evaluatedRows = 0L, unmatchedTruthRows = 0L))
    }
    t_trim <- trimws(as.character(truth_raw))
    t_trim[!nzchar(t_trim)] <- NA_character_
    t_mapped <- predict_map_truth_labels(truth_raw, classes, remap_to_orig = remap_to_orig)

    unmatched_n <- as.integer(sum(!is.na(t_trim) & is.na(t_mapped)))
    valid <- !is.na(t_mapped) & (t_mapped %in% classes) & !is.na(pred_vec) & (pred_vec %in% classes)
    eval_n <- as.integer(sum(valid))
    if (eval_n == 0L) {
        return(list(metrics = NULL, confusionMatrix = NULL, evaluatedRows = 0L, unmatchedTruthRows = unmatched_n))
    }

    tf <- factor(t_mapped[valid], levels = classes)
    pf <- factor(pred_vec[valid], levels = classes)
    cm_tbl <- base::table(Truth = tf, Predicted = pf)
    k_cls <- length(classes)
    total_n <- sum(cm_tbl)

    cm_rows <- lapply(seq_len(k_cls), function(r) I(as.integer(cm_tbl[r, ])))
    cm_out <- list(
        labels = I(as.character(classes)),
        matrix = cm_rows
    )

    acc <- sum(diag(cm_tbl)) / total_n
    row_sums <- rowSums(cm_tbl)
    col_sums <- colSums(cm_tbl)
    pe <- sum(row_sums * col_sums) / (total_n^2)
    kappa_val <- if ((1 - pe) > 0) (acc - pe) / (1 - pe) else NA_real_

    rec_vec <- rep(NA_real_, k_cls)
    spec_vec <- rep(NA_real_, k_cls)
    f1_vec <- rep(NA_real_, k_cls)
    for (k in seq_len(k_cls)) {
        tp <- cm_tbl[k, k]
        fn <- row_sums[k] - tp
        fp <- col_sums[k] - tp
        tn <- total_n - tp - fn - fp
        rec_vec[k] <- if ((tp + fn) > 0) tp / (tp + fn) else NA_real_
        spec_vec[k] <- if ((tn + fp) > 0) tn / (tn + fp) else NA_real_
        prec_k <- if ((tp + fp) > 0) tp / (tp + fp) else NA_real_
        f1_vec[k] <- if (is.finite(prec_k) && is.finite(rec_vec[k]) && (prec_k + rec_vec[k]) > 0) {
            2 * prec_k * rec_vec[k] / (prec_k + rec_vec[k])
        } else {
            NA_real_
        }
    }

    bal_acc <- if (any(is.finite(rec_vec))) mean(rec_vec, na.rm = TRUE) else NA_real_
    if (k_cls == 2L) {
        sens_val <- rec_vec[1]
        spec_val <- spec_vec[1]
        f1_val <- f1_vec[1]
    } else {
        sens_val <- if (any(is.finite(rec_vec))) mean(rec_vec, na.rm = TRUE) else NA_real_
        spec_val <- if (any(is.finite(spec_vec))) mean(spec_vec, na.rm = TRUE) else NA_real_
        f1_val <- if (any(is.finite(f1_vec))) mean(f1_vec, na.rm = TRUE) else NA_real_
    }

    prob_sub <- if (!is.null(prob_mat) && is.matrix(prob_mat) && nrow(prob_mat) == length(truth_raw)) prob_mat[valid, , drop = FALSE] else NULL
    dc <- predict_compute_delong_and_chance(t_mapped[valid], pred_vec[valid], prob_sub, classes)

    auroc_val <- NA_real_
    if (!is.null(dc$delongCI) && !is.null(dc$delongCI$auc)) {
        auroc_val <- dc$delongCI$auc
    } else if (!is.null(dc$perClassDelongCI) && length(dc$perClassDelongCI) > 0L) {
        aucs <- vapply(dc$perClassDelongCI, function(x) if (!is.null(x$auc)) as.numeric(x$auc) else NA_real_, numeric(1))
        if (any(is.finite(aucs))) auroc_val <- mean(aucs, na.rm = TRUE)
    }

    list(
        metrics = list(
            accuracy = predict_round_or_null(acc, 4L),
            balancedAccuracy = predict_round_or_null(bal_acc, 4L),
            kappa = predict_round_or_null(kappa_val, 4L),
            sensitivity = predict_round_or_null(sens_val, 4L),
            specificity = predict_round_or_null(spec_val, 4L),
            f1 = predict_round_or_null(f1_val, 4L),
            auroc = predict_round_or_null(auroc_val, 4L),
            delongCI = dc$delongCI,
            perClassDelongCI = dc$perClassDelongCI,
            chancePValue = dc$chancePValue,
            chancePValueNIR = dc$chancePValueNIR,
            chanceThresholdAlpha05 = dc$chanceThresholdAlpha05,
            passesSmallSampleAlpha05 = dc$passesSmallSampleAlpha05
        ),
        delongCI = dc$delongCI,
        chancePValue = dc$chancePValue,
        confusionMatrix = cm_out,
        evaluatedRows = eval_n,
        unmatchedTruthRows = unmatched_n
    )
}

predict_compute_regression_eval <- function(truth_raw, pred_num) {
    if (is.null(truth_raw)) {
        return(list(metrics = NULL, confusionMatrix = NULL, evaluatedRows = 0L, unmatchedTruthRows = 0L))
    }
    t_trim <- trimws(as.character(truth_raw))
    t_num <- suppressWarnings(as.numeric(t_trim))
    unmatched_n <- as.integer(sum(!is.na(t_trim) & nzchar(t_trim) & !is.finite(t_num)))
    valid <- is.finite(t_num) & is.finite(pred_num)
    eval_n <- as.integer(sum(valid))
    if (eval_n == 0L) {
        return(list(metrics = NULL, confusionMatrix = NULL, evaluatedRows = 0L, unmatchedTruthRows = unmatched_n))
    }
    o <- t_num[valid]
    p <- pred_num[valid]
    err <- p - o
    rmse <- sqrt(mean(err^2))
    mae <- mean(abs(err))
    has_var <- (eval_n >= 2L && stats::sd(o) > 0 && stats::sd(p) > 0)
    rsq <- if (has_var) suppressWarnings(stats::cor(o, p)^2) else NA_real_
    pr <- if (eval_n >= 3L && has_var) suppressWarnings(stats::cor(o, p, method = "pearson")) else NA_real_
    sr <- if (eval_n >= 3L && has_var) suppressWarnings(stats::cor(o, p, method = "spearman")) else NA_real_
    list(
        metrics = list(
            rmse = predict_round_or_null(rmse, 4L),
            rsquared = predict_round_or_null(rsq, 4L),
            mae = predict_round_or_null(mae, 4L),
            pearsonR = predict_round_or_null(pr, 4L),
            spearmanRho = predict_round_or_null(sr, 4L)
        ),
        confusionMatrix = NULL,
        evaluatedRows = eval_n,
        unmatchedTruthRows = unmatched_n
    )
}

predict_compute_survival_eval <- function(event_raw, time_raw, risk_score, risk_median_train) {
    if (is.null(event_raw) || is.null(time_raw) || is.null(risk_score)) {
        return(list(metrics = NULL, riskGroups = NULL, evaluatedRows = 0L, unmatchedTruthRows = 0L))
    }
    ev_num <- suppressWarnings(as.integer(as.numeric(trimws(as.character(event_raw)))))
    tm_num <- suppressWarnings(as.numeric(trimws(as.character(time_raw))))
    lp_num <- suppressWarnings(as.numeric(risk_score))
    valid <- !is.na(ev_num) & (ev_num %in% c(0L, 1L)) & is.finite(tm_num) & tm_num > 0 & is.finite(lp_num)
    unmatched_n <- as.integer(length(lp_num) - sum(valid))
    eval_n <- as.integer(sum(valid))
    if (eval_n < 2L) {
        return(list(metrics = NULL, riskGroups = NULL, evaluatedRows = eval_n, unmatchedTruthRows = unmatched_n))
    }

    ev <- ev_num[valid]
    tm <- tm_num[valid]
    lp <- lp_num[valid]

    med_cut <- suppressWarnings(as.numeric(risk_median_train)[1L])
    if (!is.finite(med_cut)) {
        med_cut <- as.numeric(stats::median(lp, na.rm = TRUE))
    }
    grp <- factor(ifelse(lp >= med_cut, "High", "Low"), levels = c("Low", "High"))
    n_low <- as.integer(sum(grp == "Low", na.rm = TRUE))
    n_high <- as.integer(sum(grp == "High", na.rm = TRUE))

    cidx <- tryCatch(
        as.numeric(survival::concordance(survival::Surv(tm, ev) ~ lp, reverse = TRUE)$concordance),
        error = function(e) NA_real_
    )

    lr_p <- NA_real_
    hr_val <- NA_real_
    hr_lo <- NA_real_
    hr_hi <- NA_real_

    grp_drop <- droplevels(grp[!is.na(grp)])
    if (nlevels(grp_drop) == 2L) {
        lr_p <- tryCatch(
            as.numeric(survival::survdiff(survival::Surv(tm, ev) ~ grp)$pvalue),
            error = function(e) NA_real_
        )
        hr_fit <- tryCatch(
            suppressWarnings(survival::coxph(survival::Surv(tm, ev) ~ grp)),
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

    if (!is.finite(hr_val) && eval_n >= 3L && stats::sd(lp) > 0) {
        sc_lp <- as.numeric(scale(lp))
        hr_cont <- tryCatch(
            suppressWarnings(survival::coxph(survival::Surv(tm, ev) ~ sc_lp)),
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
        metrics = list(
            cIndex = predict_round_or_null(cidx, 4L),
            logRankPValue = predict_round_or_null(lr_p, 6L),
            hazardRatio = predict_round_or_null(hr_val, 4L),
            hrLower95 = predict_round_or_null(hr_lo, 4L),
            hrUpper95 = predict_round_or_null(hr_hi, 4L)
        ),
        riskMedianTrain = predict_round_or_null(med_cut, 5L),
        riskGroups = list(Low = n_low, High = n_high),
        evaluatedRows = eval_n,
        unmatchedTruthRows = unmatched_n
    )
}

#* Multi-model cohort inference and optional ground-truth validation
#' @post /plots/exploration/predict-cohort
pandora$handle$plots$exploration$predictCohort <- expression(
    function(req, res, ...) {
        args <- as.list(match.call())

        cache_dir <- if (exists("resolve_plots_cache_dir", mode = "function")) {
            resolve_plots_cache_dir()
        } else if (exists("get_plots_cache_dir", mode = "function")) {
            get_plots_cache_dir()
        } else if (exists("PLOTS_CACHE_DIR")) {
            PLOTS_CACHE_DIR
        } else {
            tempdir(check = TRUE)
        }
        if (!dir.exists(cache_dir)) {
            dir.create(cache_dir, recursive = TRUE, showWarnings = FALSE, mode = "0770")
        }

        atomic_write_predict_csv <- function(df, path) {
            if (exists("pandora_neutralize_csv_df", mode = "function")) {
                df <- pandora_neutralize_csv_df(df)
            }
            if (exists("atomicWriteCSV", mode = "function")) {
                return(atomicWriteCSV(df, path, row.names = FALSE, na = ""))
            }
            dir.create(dirname(path), recursive = TRUE, showWarnings = FALSE, mode = "0770")
            tmp_f <- paste0(path, ".tmp.", Sys.getpid(), ".", as.integer(stats::runif(1, 1e5, 9e5)))
            on.exit(if (file.exists(tmp_f)) unlink(tmp_f), add = TRUE)
            utils::write.csv(df, file = tmp_f, row.names = FALSE, na = "")
            tryCatch(suppressWarnings(Sys.chmod(tmp_f, mode = "0660", use_umask = FALSE)), error = function(e) NULL)
            if (!file.rename(tmp_f, path)) {
                file.copy(tmp_f, path, overwrite = TRUE)
                unlink(tmp_f)
            }
            tryCatch(suppressWarnings(Sys.chmod(path, mode = "0660", use_umask = FALSE)), error = function(e) NULL)
            invisible(path)
        }

        local_sanitize_name <- function(x) {
            x <- as.character(x)
            if (exists("sanitize_filename", mode = "function")) {
                return(sanitize_filename(x))
            }
            trimmed <- trimws(x)
            s <- gsub("/", "_", trimmed, fixed = TRUE)
            s <- gsub("`", "", s, fixed = TRUE)
            gsub("\\s+", "_", s)
        }

        parse_bool <- function(val, default = FALSE) {
            if (is.null(val) || length(val) == 0L) return(default)
            v <- unlist(val)[1]
            if (is.na(v)) return(default)
            if (is.logical(v)) return(isTRUE(v))
            if (is.numeric(v)) return(v != 0)
            s <- tolower(trimws(as.character(v)))
            if (s %in% c("true", "1", "yes", "t")) return(TRUE)
            if (s %in% c("false", "0", "no", "f", "")) return(FALSE)
            default
        }

        parse_int_vec <- function(val) {
            if (is.null(val) || length(val) == 0L) return(integer(0))
            if (is.character(val) && length(val) == 1L && grepl("^\\s*\\[", val)) {
                val <- tryCatch(jsonlite::fromJSON(val, simplifyVector = TRUE), error = function(e) integer(0))
            }
            out <- suppressWarnings(as.integer(unlist(val)))
            out[!is.na(out)]
        }

        round_or_null <- predict_round_or_null

        as_df_safe <- function(obj) {
            if (is.null(obj)) return(NULL)
            if (is.data.frame(obj)) return(as.data.frame(obj, stringsAsFactors = FALSE))
            if (is.list(obj) && length(obj) > 0L) {
                dt_res <- tryCatch(
                    as.data.frame(data.table::rbindlist(obj, fill = TRUE), stringsAsFactors = FALSE),
                    error = function(e) NULL
                )
                if (is.data.frame(dt_res) && nrow(dt_res) > 0L) return(dt_res)
                rows <- lapply(obj, function(el) {
                    if (is.null(el) || length(el) == 0L) return(NULL)
                    if (is.list(el)) el else as.list(el)
                })
                rows <- Filter(Negate(is.null), rows)
                if (length(rows) > 0L) {
                    return(tryCatch(as.data.frame(data.table::rbindlist(rows, fill = TRUE), stringsAsFactors = FALSE), error = function(e) NULL))
                }
            }
            NULL
        }

        build_sample_labels <- function(raw_df, header_df, row_idx) {
            row_idx <- as.integer(row_idx)
            if (is.null(raw_df) || !is.data.frame(raw_df) || nrow(raw_df) == 0L || length(row_idx) == 0L) {
                return(character(0))
            }
            n_tot <- nrow(raw_df)
            col_names <- names(raw_df)
            orig_names <- col_names
            if (!is.null(header_df) && is.data.frame(header_df) && all(c("remapped", "original") %in% names(header_df))) {
                mi <- match(col_names, as.character(header_df$remapped))
                ok_m <- !is.na(mi) & nzchar(trimws(as.character(header_df$original[mi])))
                orig_names[ok_m] <- as.character(header_df$original[mi[ok_m]])
            }
            id_regex <- "^(id|sample[_ .-]?id|patient[_ .-]?id|subject[_ .-]?id|name|label|barcode|case)"
            regex_hits <- which(grepl(id_regex, trimws(orig_names), ignore.case = TRUE))
            is_char_like <- vapply(raw_df, function(col) !is.numeric(col) && !is.logical(col), logical(1))

            chosen_col <- NULL
            for (ci in regex_hits[is_char_like[regex_hits]]) {
                v <- trimws(as.character(raw_df[[ci]]))
                if (!any(is.na(v) | !nzchar(v)) && length(unique(v)) == n_tot) {
                    chosen_col <- col_names[ci]
                    break
                }
            }
            if (is.null(chosen_col)) {
                for (ci in regex_hits[is_char_like[regex_hits]]) {
                    v <- trimws(as.character(raw_df[[ci]]))
                    v_ok <- v[!is.na(v) & nzchar(v)]
                    if (length(v_ok) > 0L && length(unique(v_ok)) >= max(1L, ceiling(0.5 * n_tot))) {
                        chosen_col <- col_names[ci]
                        break
                    }
                }
            }
            if (is.null(chosen_col)) {
                for (ci in which(is_char_like)) {
                    v <- trimws(as.character(raw_df[[ci]]))
                    if (!any(is.na(v) | !nzchar(v)) && length(unique(v)) == n_tot) {
                        max_nc <- suppressWarnings(max(nchar(v, type = "chars", allowNA = TRUE), na.rm = TRUE))
                        if (is.finite(max_nc) && max_nc <= 64L) {
                            chosen_col <- col_names[ci]
                            break
                        }
                    }
                }
            }
            if (is.null(chosen_col)) {
                for (ci in regex_hits[!is_char_like[regex_hits]]) {
                    col_v <- raw_df[[ci]]
                    if (is.numeric(col_v) && !any(is.na(col_v)) && all(is.finite(col_v) & col_v == floor(col_v)) && length(unique(col_v)) == n_tot) {
                        chosen_col <- col_names[ci]
                        break
                    }
                }
            }

            if (is.null(chosen_col)) {
                return(paste0("Row ", row_idx))
            }
            lbl <- trimws(as.character(raw_df[[chosen_col]][row_idx]))
            missing_lbl <- is.na(lbl) | !nzchar(lbl)
            if (any(missing_lbl)) {
                lbl[missing_lbl] <- paste0("Row ", row_idx[missing_lbl])
            }
            too_long <- nchar(lbl, type = "chars", allowNA = TRUE) > 64L
            too_long[is.na(too_long)] <- FALSE
            if (any(too_long)) {
                lbl[too_long] <- paste0(substr(lbl[too_long], 1L, 61L), "...")
            }
            as.character(lbl)
        }

        match_name_to_target <- function(req_orig, target_orig, target_orig_lc, target_san, target_san_lc) {
            if (is.null(req_orig) || length(req_orig) == 0L || is.na(req_orig) || !nzchar(req_orig)) {
                return(NA_integer_)
            }
            req_str <- as.character(req_orig)[1]
            idx <- match(req_str, target_orig)
            if (!is.na(idx)) return(as.integer(idx))
            idx <- match(tolower(trimws(req_str)), target_orig_lc)
            if (!is.na(idx)) return(as.integer(idx))
            req_san <- local_sanitize_name(req_str)
            idx <- match(req_san, target_san)
            if (!is.na(idx)) return(as.integer(idx))
            idx <- match(tolower(req_san), target_san_lc)
            if (!is.na(idx)) return(as.integer(idx))
            NA_integer_
        }

        map_codes_to_labels <- function(vals, remap_to_orig) {
            chr <- as.character(vals)
            if (length(remap_to_orig) == 0L || length(chr) == 0L) return(chr)
            mi <- match(chr, names(remap_to_orig))
            hit <- !is.na(mi)
            chr[hit] <- unname(remap_to_orig[mi[hit]])
            chr
        }

        build_pred_counts <- function(pred_vec, classes) {
            counts_map <- stats::setNames(list(), character(0))
            for (cls in classes) {
                counts_map[[cls]] <- as.integer(sum(!is.na(pred_vec) & pred_vec == cls))
            }
            extra_cls <- setdiff(unique(pred_vec[!is.na(pred_vec)]), classes)
            for (cls in extra_cls) {
                counts_map[[cls]] <- as.integer(sum(!is.na(pred_vec) & pred_vec == cls))
            }
            counts_map
        }

        compute_classification_eval <- predict_compute_classification_eval
        compute_regression_eval <- predict_compute_regression_eval
        compute_survival_eval <- predict_compute_survival_eval

        # Parse JSON body safely
        raw_body <- if (!is.null(req$postBody) && is.character(req$postBody) && length(req$postBody) >= 1L && nzchar(req$postBody[1])) {
            req$postBody[1]
        } else {
            NULL
        }
        payload <- if (!is.null(raw_body)) {
            tryCatch(jsonlite::fromJSON(raw_body, simplifyVector = TRUE), error = function(e) NULL)
        } else {
            args
        }
        if (is.null(payload) || !is.list(payload)) {
            res$status <- 400L
            return(list(success = FALSE, message = "Invalid JSON request body."))
        }

        # Authentication check (fail closed)
        req_uid <- suppressWarnings(as.integer(if (!is.null(req$uid)) req$uid else NA)[1])
        if (is.na(req_uid) || req_uid <= 0L) {
            res$status <- 401L
            return(list(success = FALSE, message = "Authentication required."))
        }

        warnings_vec <- character(0)

        # Parse parameters
        resampleID <- suppressWarnings(as.integer(unlist(payload$resampleID))[1])
        if (is.na(resampleID) || resampleID <= 0L) resampleID <- NULL

        modelsIDs <- unique(parse_int_vec(payload$modelsIDs))
        modelsIDs <- modelsIDs[modelsIDs > 0L]
        if (length(modelsIDs) == 0L) {
            res$status <- 400L
            return(list(success = FALSE, message = "At least 1 valid positive model ID is required in modelsIDs."))
        }
        if (length(modelsIDs) > 10L) {
            warnings_vec <- c(warnings_vec, paste0("Requested ", length(modelsIDs), " models; capped at the first 10 models per request."))
            modelsIDs <- modelsIDs[seq_len(10L)]
        }

        targetFileID <- suppressWarnings(as.integer(unlist(payload$targetFileID))[1])
        if (is.na(targetFileID) || targetFileID <= 0L) {
            res$status <- 400L
            return(list(success = FALSE, message = "A valid positive targetFileID is required."))
        }

        dryRun <- parse_bool(payload$dryRun, default = FALSE)
        imputeMissingColumns <- parse_bool(payload$imputeMissingColumns, default = FALSE)

        gt_mode <- "auto"
        gt_requested <- NULL
        if (!is.null(payload$groundTruthColumn) && length(payload$groundTruthColumn) >= 1L && !is.na(payload$groundTruthColumn[1])) {
            gt_str <- trimws(as.character(payload$groundTruthColumn[1]))
            if (!nzchar(gt_str) || identical(tolower(gt_str), "__none__")) {
                gt_mode <- "none"
            } else {
                gt_mode <- "explicit"
                gt_requested <- gt_str
            }
        }

        # Ownership verification 1: targetFileID belongs to req$uid (fail closed)
        if (!pandora_assert_owns_files(req, res, targetFileID)) {
            return(list(success = FALSE, message = "Forbidden: you do not have access to the selected target dataset."))
        }
        targetFileDetails <- tryCatch(db.apps.getFileDetails(targetFileID), error = function(e) NULL)
        if (is.null(targetFileDetails) || !is.data.frame(targetFileDetails) || nrow(targetFileDetails) == 0L) {
            res$status <- 404L
            return(list(success = FALSE, message = "Target dataset file was not found."))
        }
        file_uid <- if ("uid" %in% names(targetFileDetails)) suppressWarnings(as.integer(targetFileDetails$uid[1])) else NA_integer_
        if (is.na(file_uid) || file_uid != req_uid) {
            res$status <- 403L
            return(list(success = FALSE, message = "Forbidden: you do not have access to the selected target dataset."))
        }

        # Ownership verification 2: every model in modelsIDs belongs to req$uid (fail closed)
        if (!pandora_assert_owns_models(req, res, modelsIDs)) {
            return(list(success = FALSE, message = "Forbidden: one or more selected models do not belong to your account."))
        }
        models_id_csv <- paste(as.integer(modelsIDs), collapse = ", ")
        own_sql <- DBI::sqlInterpolate(
            databasePool,
            paste0(
                "SELECT m.id AS modelID, m.drid AS drid ",
                "FROM models m ",
                "INNER JOIN dataset_resamples dr ON dr.id = m.drid ",
                "INNER JOIN dataset_queue dq ON dq.id = dr.dqid ",
                "WHERE m.id IN (", models_id_csv, ") AND dq.uid = ?uid;"
            ),
            uid = req_uid
        )
        own_df <- tryCatch(DBI::dbGetQuery(databasePool, own_sql), error = function(e) NULL)
        if (is.null(own_df) || !is.data.frame(own_df) || nrow(own_df) == 0L) {
            res$status <- 403L
            return(list(success = FALSE, message = "Forbidden: one or more selected models do not belong to your account."))
        }

        # Fetch model records & preserve requested order
        modelsDetails <- tryCatch(db.apps.getModelsDetailsData(modelsIDs), error = function(e) NULL)
        if (is.null(modelsDetails) || !is.data.frame(modelsDetails) || nrow(modelsDetails) == 0L) {
            res$status <- 404L
            return(list(success = FALSE, message = "No matching model records found for selected IDs."))
        }
        ord_idx <- match(modelsIDs, suppressWarnings(as.integer(modelsDetails$modelID)))
        ord_idx <- ord_idx[!is.na(ord_idx)]
        modelsDetails <- modelsDetails[ord_idx, , drop = FALSE]

        # Cache resample DB mappings lazily by drid
        db_mappings_cache <- list()
        get_cached_resample_mappings <- function(drid_val) {
            drid_int <- suppressWarnings(as.integer(drid_val)[1])
            if (is.na(drid_int) || drid_int <= 0L) return(NULL)
            k <- as.character(drid_int)
            if (k %in% names(db_mappings_cache)) return(db_mappings_cache[[k]])
            mp <- tryCatch(db.apps.getDatasetResamplesMappings(drid_int), error = function(e) NULL)
            db_mappings_cache[[k]] <<- if (is.data.frame(mp) && nrow(mp) > 0L) mp else NULL
            db_mappings_cache[[k]]
        }

        # Load models from storage
        loaded_entries <- list()
        for (i in seq_len(nrow(modelsDetails))) {
            model_row <- modelsDetails[i, , drop = FALSE]
            mid <- as.integer(model_row$modelID)
            m_internal <- as.character(model_row$modelInternalID)
            if (is.na(m_internal) || !nzchar(m_internal)) m_internal <- paste0("model_", mid)

            m_drid_idx <- match(mid, as.integer(own_df$modelID))
            m_drid <- if (!is.na(m_drid_idx)) suppressWarnings(as.integer(own_df$drid[m_drid_idx])) else NA_integer_

            modelPath <- downloadDataset(model_row$remotePathMain)
            if (isFALSE(modelPath) || is.na(modelPath) || !file.exists(modelPath)) {
                warnings_vec <- c(warnings_vec, paste0("Model ", m_internal, " (ID ", mid, ") file could not be downloaded and was skipped."))
                next
            }

            loaded_model <- loadRObject(modelPath, FALSE)
            if (is.null(loaded_model) || !isTRUE(loaded_model$training$raw$status) || is.null(loaded_model$training$raw$data)) {
                warnings_vec <- c(warnings_vec, paste0("Model ", m_internal, " (ID ", mid, ") does not contain a valid trained fit and was skipped."))
                next
            }

            fit_obj <- loaded_model$training$raw$data
            train_df <- loaded_model$info$data$training
            outcome_col <- if (!is.null(loaded_model$info$outcome) && length(loaded_model$info$outcome) >= 1L) {
                as.character(loaded_model$info$outcome)[1]
            } else {
                ""
            }

            model_input_cols <- if (!is.null(fit_obj$rawInputCols) && length(fit_obj$rawInputCols) > 0L) {
                as.character(fit_obj$rawInputCols)
            } else if (!is.null(fit_obj$trainingData)) {
                setdiff(colnames(fit_obj$trainingData), ".outcome")
            } else if (is.data.frame(train_df)) {
                setdiff(colnames(train_df), outcome_col)
            } else {
                character(0)
            }
            if (length(model_input_cols) == 0L) {
                warnings_vec <- c(warnings_vec, paste0("Model ", m_internal, " (ID ", mid, ") has no identifiable input features and was skipped."))
                next
            }

            # Keep RAW original feature names so exact match works before sanitized fallback
            feature_mapping <- as_df_safe(loaded_model$info$dataset_queue_options$features)
            req_orig_map <- stats::setNames(model_input_cols, model_input_cols)
            if (is.data.frame(feature_mapping) && nrow(feature_mapping) > 0L && all(c("remapped", "original") %in% names(feature_mapping))) {
                fm_remap <- as.character(feature_mapping$remapped)
                fm_orig <- as.character(feature_mapping$original)
                mi <- match(model_input_cols, fm_remap)
                has_m <- !is.na(mi) & !is.na(fm_orig[mi]) & nzchar(trimws(fm_orig[mi]))
                req_orig_map[has_m] <- fm_orig[mi[has_m]]
            }

            # Resolve original outcome header name
            cur_outcome_mapping <- as_df_safe(loaded_model$info$dataset_queue_options$outcome)
            if (is.data.frame(cur_outcome_mapping) && nrow(cur_outcome_mapping) > 0L && "remapped" %in% names(cur_outcome_mapping) && nzchar(outcome_col)) {
                matched_out <- cur_outcome_mapping[as.character(cur_outcome_mapping$remapped) == outcome_col, , drop = FALSE]
                cur_outcome_mapping <- if (nrow(matched_out) > 0L) matched_out[1, , drop = FALSE] else cur_outcome_mapping[1, , drop = FALSE]
            }
            orig_out_val <- if (is.data.frame(cur_outcome_mapping) && "original" %in% names(cur_outcome_mapping) && nrow(cur_outcome_mapping) >= 1L && nzchar(trimws(as.character(cur_outcome_mapping$original[1])))) {
                as.character(cur_outcome_mapping$original[1])
            } else if (is.list(loaded_model$info$dataset_queue_options$outcome) && !is.null(loaded_model$info$dataset_queue_options$outcome$original)) {
                as.character(loaded_model$info$dataset_queue_options$outcome$original)[1]
            } else {
                outcome_col
            }

            # Problem type
            raw_mtype <- if (!is.null(fit_obj$modelType) && length(fit_obj$modelType) >= 1L) {
                tolower(trimws(as.character(fit_obj$modelType)[1]))
            } else if (!is.null(loaded_model$info$problemType) && length(loaded_model$info$problemType) >= 1L) {
                tolower(trimws(as.character(loaded_model$info$problemType)[1]))
            } else {
                "classification"
            }
            is_surv_model <- isTRUE(fit_obj$isSurvival) || identical(raw_mtype, "survival")
            prob_type <- if (is_surv_model) "survival" else if (identical(raw_mtype, "regression")) "regression" else "classification"

            # Hydrate assayTransformFit strictly without altering attr(finalModel, "pandora_fold_pp")
            if (is.null(fit_obj$pandora_assay_fit) && !is.null(loaded_model$info$assayTransformFit)) {
                fit_obj$pandora_assay_fit <- loaded_model$info$assayTransformFit
            }
            fold_pp_attr <- if (!is.null(fit_obj$finalModel)) attr(fit_obj$finalModel, "pandora_fold_pp") else NULL
            batch_fit_obj <- if (!is.null(fold_pp_attr) && is.list(fold_pp_attr$batch_fit) && isTRUE(fold_pp_attr$batch_fit$enabled)) {
                fold_pp_attr$batch_fit
            } else if (!is.null(fit_obj$foldPP) && is.list(fit_obj$foldPP$batch_fit) && isTRUE(fit_obj$foldPP$batch_fit$enabled)) {
                fit_obj$foldPP$batch_fit
            } else {
                NULL
            }
            batch_col_orig_map <- character(0)
            if (!is.null(batch_fit_obj)) {
                dq_opts_b <- loaded_model$info$dataset_queue_options
                extract_opt_pairs <- function(item) {
                    if (is.null(item)) return()
                    if (is.data.frame(item) && all(c("remapped", "original") %in% names(item))) {
                        for (ri in seq_len(nrow(item))) {
                            rk <- trimws(as.character(item$remapped[ri]))
                            ov <- trimws(as.character(item$original[ri]))
                            if (nzchar(rk) && nzchar(ov)) batch_col_orig_map[[rk]] <<- ov
                        }
                    } else if (is.list(item)) {
                        if (!is.null(item$remapped) && !is.null(item$original)) {
                            rk <- trimws(as.character(item$remapped)[1])
                            ov <- trimws(as.character(item$original)[1])
                            if (nzchar(rk) && nzchar(ov)) batch_col_orig_map[[rk]] <<- ov
                        } else {
                            for (el in item) extract_opt_pairs(el)
                        }
                    }
                }
                if (is.list(dq_opts_b)) {
                    extract_opt_pairs(dq_opts_b$batchColumn)
                    extract_opt_pairs(dq_opts_b$residualizeCovariates)
                }
            }
            assay_methods <- if (!is.null(fold_pp_attr) && !is.null(fold_pp_attr$methods)) {
                as.character(fold_pp_attr$methods)
            } else if (!is.null(fit_obj$foldPP) && !is.null(fit_obj$foldPP$methods)) {
                as.character(fit_obj$foldPP$methods)
            } else if (!is.null(fit_obj$pandora_assay_fit) && !is.null(fit_obj$pandora_assay_fit$methods)) {
                as.character(fit_obj$pandora_assay_fit$methods)
            } else {
                character(0)
            }
            assay_methods <- unique(assay_methods[!is.na(assay_methods) & nzchar(assay_methods)])

            surv_time_remapped <- fit_obj$timeCol %||% loaded_model$info$survivalMeta$timeCol %||% loaded_model$info$survivalTime
            surv_time_orig <- surv_time_remapped
            st_opt <- loaded_model$info$dataset_queue_options$survivalTimeColumn
            if (is.list(st_opt) && !is.null(st_opt$original) && nzchar(trimws(as.character(st_opt$original)[1]))) {
                surv_time_orig <- as.character(st_opt$original)[1]
            } else if (is.data.frame(st_opt) && "original" %in% names(st_opt) && nrow(st_opt) >= 1L) {
                surv_time_orig <- as.character(st_opt$original[1])
            }
            risk_median_train <- suppressWarnings(as.numeric(fit_obj$riskMedianTrain %||% loaded_model$info$survivalMeta$riskMedianTrain)[1])

            # Outcome class remapped <-> original mapping
            eff_drid <- if (!is.na(m_drid) && m_drid > 0L) m_drid else suppressWarnings(as.integer(loaded_model$info$resampleID)[1])
            outcome_map_df <- as_df_safe(loaded_model$info$outcome_mapping)
            if ((is.null(outcome_map_df) || nrow(outcome_map_df) == 0L) && identical(prob_type, "classification")) {
                db_mp <- get_cached_resample_mappings(eff_drid)
                if (is.data.frame(db_mp) && nzchar(outcome_col) && "class_column" %in% names(db_mp)) {
                    sub_om <- db_mp[as.character(db_mp$class_column) == outcome_col, , drop = FALSE]
                    if (nrow(sub_om) > 0L) outcome_map_df <- sub_om
                }
            }
            remap_to_orig <- character(0)
            if (is.data.frame(outcome_map_df) && nrow(outcome_map_df) > 0L && all(c("class_remapped", "class_original") %in% names(outcome_map_df))) {
                cr <- as.character(outcome_map_df$class_remapped)
                co <- as.character(outcome_map_df$class_original)
                keep_ok <- !is.na(cr) & nzchar(cr) & !is.na(co)
                cr <- cr[keep_ok]
                co <- co[keep_ok]
                remap_to_orig <- stats::setNames(co, cr)
                # Also map caret make.names()-encoded class levels when different
                cr_mn <- base::make.names(cr)
                extra_mn <- !(cr_mn %in% names(remap_to_orig))
                if (any(extra_mn)) {
                    remap_to_orig <- c(remap_to_orig, stats::setNames(co[extra_mn], cr_mn[extra_mn]))
                }
            }

            model_classes <- character(0)
            if (identical(prob_type, "classification")) {
                raw_lvls <- if (!is.null(fit_obj$levels) && length(fit_obj$levels) > 0L) {
                    as.character(fit_obj$levels)
                } else if (is.data.frame(outcome_map_df) && "class_remapped" %in% names(outcome_map_df)) {
                    unique(as.character(outcome_map_df$class_remapped))
                } else {
                    character(0)
                }
                model_classes <- unique(map_codes_to_labels(raw_lvls, remap_to_orig))
            }

            m_details <- loaded_model$info$model_details
            if (is.null(m_details) || !is.list(m_details) || is.null(m_details$interface) || !nzchar(as.character(m_details$interface)[1])) {
                m_details <- list(interface = if (!is.null(fit_obj$terms)) "formula" else "matrix")
            }

            loaded_entries[[length(loaded_entries) + 1L]] <- list(
                modelID = mid,
                modelInternalID = m_internal,
                drid = eff_drid,
                model = fit_obj,
                model_details = m_details,
                train_df = train_df,
                outcome_col = outcome_col,
                outcome_orig = orig_out_val,
                problemType = prob_type,
                assay_methods = assay_methods,
                survival_time_col = surv_time_orig,
                risk_median_train = risk_median_train,
                model_input_cols = model_input_cols,
                req_orig_map = req_orig_map,
                remap_to_orig = remap_to_orig,
                model_classes = model_classes,
                batch_fit = batch_fit_obj,
                batch_col_orig_map = batch_col_orig_map
            )
        }

        if (length(loaded_entries) == 0L) {
            res$status <- 422L
            return(list(
                success = FALSE,
                message = "None of the selected models could be loaded as valid trained objects.",
                details = list(warnings = I(as.character(warnings_vec)))
            ))
        }

        # Keep problemType consistent across models in one cohort prediction batch
        primary_problem_type <- loaded_entries[[1]]$problemType
        primary_outcome_orig <- loaded_entries[[1]]$outcome_orig
        primary_model_classes <- loaded_entries[[1]]$model_classes

        compatible_entries <- list()
        for (entry in loaded_entries) {
            if (!identical(entry$problemType, primary_problem_type)) {
                warnings_vec <- c(warnings_vec, paste0(
                    "Model ", entry$modelInternalID, " (ID ", entry$modelID, ") has problemType '",
                    entry$problemType, "' which differs from primary '", primary_problem_type, "'; skipped."
                ))
                next
            }
            if (identical(primary_problem_type, "classification") &&
                length(primary_model_classes) > 0L &&
                !setequal(entry$model_classes, primary_model_classes)) {
                warnings_vec <- c(warnings_vec, paste0(
                    "Model ", entry$modelInternalID, " (ID ", entry$modelID, ") has outcome classes [",
                    paste(entry$model_classes, collapse = ", "), "] differing from primary [",
                    paste(primary_model_classes, collapse = ", "), "]; predictions will align to union where possible."
                ))
            }
            compatible_entries[[length(compatible_entries) + 1L]] <- entry
        }
        loaded_entries <- compatible_entries

        # Load target dataset & header metadata
        targetFilePath <- downloadDataset(targetFileDetails[1, ]$file_path)
        if (isFALSE(targetFilePath) || is.na(targetFilePath) || !file.exists(targetFilePath)) {
            res$status <- 404L
            return(list(success = FALSE, message = "Cannot locate target dataset file in storage."))
        }

        target_df <- tryCatch(
            loadDataFromFileSystem(targetFilePath, header = TRUE, sep = ",", stringsAsFactors = FALSE, data.table = FALSE, retype = FALSE),
            error = function(e) NULL
        )
        if (is.null(target_df) || !is.data.frame(target_df)) {
            res$status <- 422L
            return(list(success = FALSE, message = "Failed to parse target dataset CSV."))
        }

        target_filename <- if ("display_filename" %in% names(targetFileDetails) && !is.na(targetFileDetails$display_filename[1]) && nzchar(trimws(as.character(targetFileDetails$display_filename[1])))) {
            as.character(targetFileDetails$display_filename[1])
        } else if ("filename" %in% names(targetFileDetails) && !is.na(targetFileDetails$filename[1]) && nzchar(trimws(as.character(targetFileDetails$filename[1])))) {
            as.character(targetFileDetails$filename[1])
        } else {
            basename(as.character(targetFileDetails$file_path[1]))
        }

        targetHeader <- NULL
        th_df <- tryCatch(pandora_load_file_header(targetFileDetails), error = function(e) NULL)
        if (is.data.frame(th_df) && nrow(th_df) > 0L && all(c("remapped", "original") %in% names(th_df))) {
            targetHeader <- th_df
            targetHeader$remapped <- as.character(targetHeader$remapped)
            targetHeader$original <- as.character(targetHeader$original)
        }

        target_remapped_names <- names(target_df)
        target_orig_names <- target_remapped_names
        if (!is.null(targetHeader)) {
            mi <- match(target_remapped_names, targetHeader$remapped)
            has_m <- !is.na(mi) & !is.na(targetHeader$original[mi]) & nzchar(trimws(targetHeader$original[mi]))
            target_orig_names[has_m] <- targetHeader$original[mi[has_m]]
        }

        target_display_names <- trimws(target_orig_names)
        empty_dn <- is.na(target_display_names) | !nzchar(target_display_names)
        if (any(empty_dn)) target_display_names[empty_dn] <- paste0("column_", which(empty_dn))
        if (anyDuplicated(target_display_names)) {
            target_display_names <- make.unique(target_display_names, sep = "_")
        }

        target_orig_lc <- tolower(trimws(target_orig_names))
        target_san <- local_sanitize_name(target_orig_names)
        target_san_lc <- tolower(target_san)

        # Compute union of required features across requested models (original names)
        all_req_originals <- character(0)
        req_is_numeric <- logical(0)
        for (idx_e in seq_along(loaded_entries)) {
            entry <- loaded_entries[[idx_e]]
            col_match_idx <- stats::setNames(rep(NA_integer_, length(entry$model_input_cols)), entry$model_input_cols)
            for (rc in entry$model_input_cols) {
                orig_nm <- as.character(entry$req_orig_map[[rc]])
                col_match_idx[[rc]] <- match_name_to_target(orig_nm, target_orig_names, target_orig_lc, target_san, target_san_lc)
                if (!(orig_nm %in% all_req_originals)) {
                    ref_col <- if (!is.null(entry$model$trainingData) && rc %in% names(entry$model$trainingData)) {
                        entry$model$trainingData[[rc]]
                    } else if (is.data.frame(entry$train_df) && rc %in% names(entry$train_df)) {
                        entry$train_df[[rc]]
                    } else {
                        NULL
                    }
                    all_req_originals <- c(all_req_originals, orig_nm)
                    req_is_numeric <- c(req_is_numeric, is.numeric(ref_col))
                }
            }
            loaded_entries[[idx_e]]$col_match_idx <- col_match_idx
        }

        union_match_idx <- vapply(
            all_req_originals,
            function(nm) match_name_to_target(nm, target_orig_names, target_orig_lc, target_san, target_san_lc),
            integer(1)
        )
        matched_flag <- !is.na(union_match_idx)
        required_count <- as.integer(length(all_req_originals))
        matched_count <- as.integer(sum(matched_flag))
        missing_features <- as.character(all_req_originals[!matched_flag])
        match_pct <- round(100 * matched_count / max(1L, required_count), 1)
        matched_target_unique <- unique(union_match_idx[matched_flag])
        extra_cols_count <- as.integer(max(0L, ncol(target_df) - length(matched_target_unique)))

        # Check for missing or unparseable numeric cells inside matched target columns
        has_na_in_matched <- FALSE
        missing_tokens <- c("", "na", "nan", "null", "n/a", ".")
        if (nrow(target_df) > 0L && any(matched_flag)) {
            for (fi in which(matched_flag)) {
                col_v <- target_df[[union_match_idx[fi]]]
                if (anyNA(col_v)) {
                    has_na_in_matched <- TRUE
                    break
                }
                if (is.character(col_v) || is.factor(col_v)) {
                    tr <- tolower(trimws(as.character(col_v)))
                    if (any(tr %in% missing_tokens)) {
                        has_na_in_matched <- TRUE
                        break
                    }
                    if (isTRUE(req_is_numeric[fi])) {
                        parsed <- suppressWarnings(as.numeric(tr))
                        if (any(!is.finite(parsed))) {
                            has_na_in_matched <- TRUE
                            break
                        }
                    }
                } else if (is.numeric(col_v) && any(!is.finite(col_v))) {
                    has_na_in_matched <- TRUE
                    break
                }
            }
        }

        # Detect optional ground-truth outcome column in target CSV
        det_gt_idx <- match_name_to_target(primary_outcome_orig, target_orig_names, target_orig_lc, target_san, target_san_lc)
        detected_gt_col <- if (!is.na(det_gt_idx)) as.character(target_display_names[det_gt_idx]) else NULL

        eval_col_idx <- NA_integer_
        eval_col_name <- NULL
        if (identical(gt_mode, "auto")) {
            if (!is.na(det_gt_idx)) {
                eval_col_idx <- det_gt_idx
                eval_col_name <- target_display_names[det_gt_idx]
            }
        } else if (identical(gt_mode, "explicit")) {
            e_idx <- match(gt_requested, target_display_names)
            if (is.na(e_idx)) {
                e_idx <- match_name_to_target(gt_requested, target_orig_names, target_orig_lc, target_san, target_san_lc)
            }
            if (is.na(e_idx)) {
                e_idx <- match(gt_requested, target_remapped_names)
            }
            if (!is.na(e_idx)) {
                eval_col_idx <- as.integer(e_idx)
                eval_col_name <- target_display_names[e_idx]
            } else {
                warnings_vec <- c(warnings_vec, paste0("Specified groundTruthColumn '", gt_requested, "' was not found in target dataset; running blind prediction without evaluation."))
            }
        }

        # Optional survival time column detection & explicit override
        primary_surv_time_orig <- loaded_entries[[1]]$survival_time_col
        det_st_idx <- if (identical(primary_problem_type, "survival") && !is.null(primary_surv_time_orig) && nzchar(primary_surv_time_orig)) {
            match_name_to_target(primary_surv_time_orig, target_orig_names, target_orig_lc, target_san, target_san_lc)
        } else NA_integer_
        detected_st_col <- if (!is.na(det_st_idx)) as.character(target_display_names[det_st_idx]) else NULL

        surv_time_col_idx <- NA_integer_
        surv_time_col_name <- NULL
        if (identical(primary_problem_type, "survival")) {
            st_req <- if (!is.null(payload$survivalTimeColumn) && length(payload$survivalTimeColumn) >= 1L && !is.na(payload$survivalTimeColumn[1])) {
                trimws(as.character(payload$survivalTimeColumn[1]))
            } else ""
            if (nzchar(st_req) && !identical(tolower(st_req), "__none__")) {
                s_idx <- match(st_req, target_display_names)
                if (is.na(s_idx)) s_idx <- match_name_to_target(st_req, target_orig_names, target_orig_lc, target_san, target_san_lc)
                if (is.na(s_idx)) s_idx <- match(st_req, target_remapped_names)
                if (!is.na(s_idx)) {
                    surv_time_col_idx <- as.integer(s_idx)
                    surv_time_col_name <- target_display_names[s_idx]
                } else {
                    warnings_vec <- c(warnings_vec, paste0("Specified survivalTimeColumn '", st_req, "' was not found in target dataset."))
                }
            } else if (!identical(gt_mode, "none") && !is.na(det_st_idx)) {
                surv_time_col_idx <- det_st_idx
                surv_time_col_name <- target_display_names[det_st_idx]
            }
        }

        if (nrow(target_df) == 0L) {
            warnings_vec <- c(warnings_vec, "Target dataset contains 0 rows.")
        }
        if (matched_count == 0L) {
            warnings_vec <- c(warnings_vec, "None of the required model feature names matched the target CSV column headers.")
        } else if (length(missing_features) > 0L) {
            if (isTRUE(imputeMissingColumns)) {
                warnings_vec <- c(warnings_vec, paste0(
                    length(missing_features), " required feature column(s) missing from target CSV; filling with training-set medians."
                ))
            } else {
                warnings_vec <- c(warnings_vec, paste0(
                    length(missing_features), " required feature column(s) missing from target CSV. Enable imputeMissingColumns to impute missing columns from training medians."
                ))
            }
        }
        if (isTRUE(has_na_in_matched)) {
            warnings_vec <- c(warnings_vec, "One or more matched feature columns contain missing or non-numeric values; models without built-in imputation may produce NA predictions for those rows.")
        }

        can_predict <- (nrow(target_df) >= 1L) &&
            (matched_count >= 1L) &&
            (length(missing_features) == 0L || isTRUE(imputeMissingColumns))

        preflight <- list(
            targetFileID = as.integer(targetFileID),
            targetFilename = target_filename,
            targetRowCount = as.integer(nrow(target_df)),
            targetColCount = as.integer(ncol(target_df)),
            outcomeOriginalName = as.character(primary_outcome_orig),
            detectedGroundTruthColumn = detected_gt_col,
            activeGroundTruthColumn = eval_col_name,
            detectedSurvivalTimeColumn = detected_st_col,
            activeSurvivalTimeColumn = surv_time_col_name,
            assayTransformMethods = I(as.character(loaded_entries[[1]]$assay_methods)),
            targetColumns = I(as.character(target_display_names)),
            modelClasses = I(as.character(primary_model_classes)),
            problemType = as.character(primary_problem_type),
            requiredFeaturesCount = required_count,
            matchedFeaturesCount = matched_count,
            matchPct = match_pct,
            missingFeatures = I(as.character(missing_features)),
            extraTargetColsCount = extra_cols_count,
            hasMissingValuesInMatched = isTRUE(has_na_in_matched),
            canPredict = isTRUE(can_predict),
            warnings = I(as.character(warnings_vec))
        )

        # Dry-run preflight returns immediately without calling predict.train
        if (isTRUE(dryRun)) {
            return(list(success = TRUE, message = list(preflight = preflight)))
        }

        # Block inference cleanly when features are missing and imputation is disabled
        if (length(missing_features) > 0L && !isTRUE(imputeMissingColumns)) {
            return(list(
                success = TRUE,
                message = list(
                    preflight = preflight,
                    blockedByMissingFeatures = TRUE
                )
            ))
        }

        if (nrow(target_df) == 0L || matched_count == 0L) {
            res$status <- 422L
            return(list(
                success = FALSE,
                message = "Cannot execute cohort prediction: target dataset has 0 rows or 0 matched features.",
                details = list(preflight = preflight)
            ))
        }

        # Ground truth vector (NULL when blind)
        truth_raw <- if (!is.na(eval_col_idx)) target_df[[eval_col_idx]] else NULL
        time_raw <- if (!is.na(surv_time_col_idx)) target_df[[surv_time_col_idx]] else NULL

        n_rows <- nrow(target_df)
        sample_labels <- build_sample_labels(target_df, targetHeader, seq_len(n_rows))

        annotated_df <- target_df
        names(annotated_df) <- target_display_names
        pred_col_names <- character(0)

        models_summary <- list()
        ok_model_results <- list()
        batch_adjustment_reports <- list()

        for (entry in loaded_entries) {
            mid <- entry$modelID
            m_internal <- entry$modelInternalID
            fit_obj <- entry$model
            train_df <- entry$train_df
            in_cols <- entry$model_input_cols
            col_match_idx <- entry$col_match_idx
            model_missing_origs <- character(0)

            # Optional predictor categorical remappings for this resample
            db_mp <- get_cached_resample_mappings(entry$drid)

            # Build aligned_df with exact colnames == model_input_cols
            aligned_list <- vector("list", length(in_cols))
            names(aligned_list) <- in_cols

            for (rc in in_cols) {
                t_idx <- col_match_idx[[rc]]
                ref_col <- if (!is.null(fit_obj$trainingData) && rc %in% names(fit_obj$trainingData)) {
                    fit_obj$trainingData[[rc]]
                } else if (is.data.frame(train_df) && rc %in% names(train_df)) {
                    train_df[[rc]]
                } else {
                    NULL
                }
                train_raw_col <- if (is.data.frame(train_df) && rc %in% names(train_df)) {
                    train_df[[rc]]
                } else {
                    ref_col
                }

                # Predictor category map (class_original -> class_remapped) if recorded
                pred_cat_map <- NULL
                if (is.data.frame(db_mp) && all(c("class_column", "class_original", "class_remapped") %in% names(db_mp))) {
                    sub_pm <- db_mp[as.character(db_mp$class_column) == rc, , drop = FALSE]
                    if (nrow(sub_pm) > 0L) pred_cat_map <- sub_pm
                }

                remap_cat_values <- function(raw_vals, sub_pm) {
                    if (is.null(sub_pm) || nrow(sub_pm) == 0L) return(as.character(raw_vals))
                    cv <- trimws(as.character(raw_vals))
                    orig_v <- as.character(sub_pm$class_original)
                    remap_v <- as.character(sub_pm$class_remapped)
                    m1 <- match(cv, orig_v)
                    hit1 <- !is.na(m1)
                    if (any(hit1)) cv[hit1] <- remap_v[m1[hit1]]
                    rem <- !hit1 & !is.na(cv) & nzchar(cv)
                    if (any(rem)) {
                        m2 <- match(tolower(cv[rem]), tolower(trimws(orig_v)))
                        hit2 <- !is.na(m2)
                        if (any(hit2)) cv[which(rem)[hit2]] <- remap_v[m2[hit2]]
                    }
                    cv
                }

                if (!is.na(t_idx)) {
                    raw_col <- target_df[[t_idx]]
                    if (is.numeric(ref_col) || is.null(ref_col)) {
                        raw_chr <- trimws(as.character(raw_col))
                        num_v <- suppressWarnings(as.numeric(raw_chr))
                        if (!is.null(pred_cat_map) && any(!is.na(raw_chr) & nzchar(raw_chr)) && all(is.na(num_v))) {
                            num_v <- suppressWarnings(as.numeric(remap_cat_values(raw_chr, pred_cat_map)))
                        }
                        num_v[!is.finite(num_v)] <- NA_real_
                        aligned_list[[rc]] <- num_v
                    } else if (is.factor(ref_col)) {
                        cv <- remap_cat_values(raw_col, pred_cat_map)
                        aligned_list[[rc]] <- factor(cv, levels = levels(ref_col))
                    } else if (is.logical(ref_col)) {
                        aligned_list[[rc]] <- as.logical(raw_col)
                    } else {
                        aligned_list[[rc]] <- remap_cat_values(raw_col, pred_cat_map)
                    }
                } else {
                    # Missing column imputed from training median (or mode for categorical)
                    model_missing_origs <- c(model_missing_origs, as.character(entry$req_orig_map[[rc]]))
                    if (is.numeric(ref_col) || is.null(ref_col)) {
                        med_val <- suppressWarnings(stats::median(as.numeric(train_raw_col), na.rm = TRUE))
                        if (!is.finite(med_val) && !is.null(ref_col)) {
                            med_val <- suppressWarnings(stats::median(as.numeric(ref_col), na.rm = TRUE))
                        }
                        if (length(med_val) != 1L || !is.finite(med_val)) med_val <- 0
                        aligned_list[[rc]] <- rep(as.numeric(med_val), n_rows)
                    } else if (is.factor(ref_col)) {
                        non_na <- as.character(train_raw_col[!is.na(train_raw_col)])
                        mode_lvl <- if (length(non_na) > 0L) names(sort(table(non_na), decreasing = TRUE))[1] else levels(ref_col)[1]
                        aligned_list[[rc]] <- factor(rep(mode_lvl, n_rows), levels = levels(ref_col))
                    } else if (is.logical(ref_col)) {
                        non_na <- train_raw_col[!is.na(train_raw_col)]
                        mode_lg <- if (length(non_na) > 0L) as.logical(names(sort(table(non_na), decreasing = TRUE))[1]) else FALSE
                        aligned_list[[rc]] <- rep(mode_lg, n_rows)
                    } else {
                        non_na <- as.character(train_raw_col[!is.na(train_raw_col)])
                        mode_ch <- if (length(non_na) > 0L) names(sort(table(non_na), decreasing = TRUE))[1] else ""
                        aligned_list[[rc]] <- rep(mode_ch, n_rows)
                    }
                }
            }
            aligned_df <- as.data.frame(aligned_list, stringsAsFactors = FALSE, check.names = FALSE)
            colnames(aligned_df) <- in_cols

            # Ensure required runtime packages declared by caret modelInfo$library or survival backend are attached
            if (!identical(entry$problemType, "survival")) {
                suppressWarnings(suppressPackageStartupMessages(requireNamespace("caret", quietly = TRUE)))
            }
            req_libs <- if (identical(entry$problemType, "survival")) {
                if (identical(fit_obj$backend, "glmnet")) c("glmnet", "survival") else "survival"
            } else {
                unique(as.character(unlist(fit_obj$modelInfo$library)))
            }
            req_libs <- req_libs[!is.na(req_libs) & nzchar(req_libs)]
            missing_pkg <- character(0)
            for (pkg in req_libs) {
                loaded_ok <- tryCatch(
                    suppressWarnings(suppressPackageStartupMessages(require(pkg, character.only = TRUE, quietly = TRUE))),
                    error = function(e) FALSE
                )
                if (!isTRUE(loaded_ok)) {
                    missing_pkg <- c(missing_pkg, pkg)
                }
            }

            # Resolve optional train-only batch / covariate metadata from external cohort without refitting
            ext_batch_meta <- NULL
            entry_batch_report <- NULL
            if (!is.null(entry$batch_fit) && isTRUE(entry$batch_fit$enabled)) {
                bf <- entry$batch_fit
                req_meta_cols <- unique(c(bf$batch_col, bf$cov_cols))
                req_meta_cols <- req_meta_cols[!is.na(req_meta_cols) & nzchar(req_meta_cols)]
                if (length(req_meta_cols) > 0L) {
                    meta_list <- vector("list", length(req_meta_cols))
                    names(meta_list) <- req_meta_cols
                    lc_disp <- tolower(trimws(as.character(target_display_names)))
                    lc_raw <- tolower(trimws(as.character(names(target_df))))
                    for (mc in req_meta_cols) {
                        want_orig <- if (mc %in% names(entry$batch_col_orig_map)) entry$batch_col_orig_map[[mc]] else mc
                        hit <- match(want_orig, target_display_names)
                        if (is.na(hit)) hit <- match(tolower(trimws(want_orig)), lc_disp)
                        if (is.na(hit)) hit <- match(mc, names(target_df))
                        if (is.na(hit)) hit <- match(tolower(trimws(mc)), lc_raw)
                        meta_list[[mc]] <- if (!is.na(hit)) target_df[[hit]] else rep(NA_character_, n_rows)
                    }
                    ext_batch_meta <- as.data.frame(meta_list, stringsAsFactors = FALSE, check.names = FALSE)
                    rownames(ext_batch_meta) <- sprintf("te_%d", seq_len(n_rows))
                    attr(aligned_df, "pandora_batch_meta") <- ext_batch_meta

                    b_col_name <- bf$batch_col
                    b_disp_name <- if (!is.null(b_col_name) && b_col_name %in% names(entry$batch_col_orig_map)) entry$batch_col_orig_map[[b_col_name]] else b_col_name
                    matched_b <- character(0)
                    unseen_b <- character(0)
                    unseen_n <- 0L
                    missing_b_n <- 0L
                    rep_warns <- character(0)
                    if (!is.null(b_col_name) && b_col_name %in% names(ext_batch_meta)) {
                        bv <- trimws(as.character(ext_batch_meta[[b_col_name]]))
                        bv[!nzchar(bv)] <- NA_character_
                        missing_b_n <- as.integer(sum(is.na(bv)))
                        obs_b <- unique(bv[!is.na(bv)])
                        matched_b <- sort(intersect(obs_b, bf$batch_levels))
                        unseen_b <- sort(setdiff(obs_b, bf$batch_levels))
                        unseen_n <- as.integer(sum(!is.na(bv) & (bv %in% unseen_b)))
                        if (length(unseen_b) > 0L) {
                            rep_warns <- c(rep_warns, paste0(
                                unseen_n, " row(s) had unseen batch level(s) (", paste(unseen_b, collapse = ", "),
                                ") and were passed through unshifted using frozen training scale (zero leakage)."
                            ))
                        }
                        if (missing_b_n == n_rows) {
                            rep_warns <- c(rep_warns, paste0(
                                "Batch column '", b_disp_name, "' was not present in the external cohort CSV; batch shift skipped (identity pass-through)."
                            ))
                        } else if (missing_b_n > 0L) {
                            rep_warns <- c(rep_warns, paste0(missing_b_n, " row(s) had missing batch values and were passed through unshifted."))
                        }
                    }
                    entry_batch_report <- list(
                        modelID = mid,
                        modelInternalID = m_internal,
                        applied = TRUE,
                        method = bf$effective_method,
                        requestedMethod = bf$method,
                        batchColumn = b_disp_name,
                        covariateColumns = I(as.character(vapply(bf$cov_cols, function(cc) {
                            if (cc %in% names(entry$batch_col_orig_map)) entry$batch_col_orig_map[[cc]] else cc
                        }, character(1)))),
                        trainingBatches = I(as.character(bf$batch_levels)),
                        matchedBatches = I(as.character(matched_b)),
                        unseenBatches = I(as.character(unseen_b)),
                        unseenRowCount = as.integer(unseen_n),
                        missingBatchRows = as.integer(missing_b_n),
                        policy = "unseen_passthrough",
                        warnings = I(as.character(rep_warns))
                    )
                    batch_adjustment_reports[[length(batch_adjustment_reports) + 1L]] <- entry_batch_report
                }
            }

            pred_start <- Sys.time()
            if ("catboost" %in% missing_pkg) {
                pred_obj <- list(status = FALSE, type = NULL, predictions = NULL, error = "Required package 'catboost' is not installed in this R worker.")
            } else {
                pred_obj <- tryCatch(
                    R.utils::withTimeout(
                        if (!is.null(ext_batch_meta) && "batch_meta" %in% names(formals(caretPredict))) {
                            caretPredict(fit_obj, aligned_df, entry$outcome_col, entry$model_details, batch_meta = ext_batch_meta)
                        } else {
                            caretPredict(fit_obj, aligned_df, entry$outcome_col, entry$model_details)
                        },
                        elapsed = 90,
                        cpu = Inf,
                        onTimeout = "error"
                    ),
                    error = function(e) {
                        list(status = FALSE, type = NULL, predictions = NULL, error = conditionMessage(e))
                    }
                )
            }
            elapsed_ms <- as.integer(round(as.numeric(difftime(Sys.time(), pred_start, units = "secs")) * 1000))

            if (!isTRUE(pred_obj$status) || is.null(pred_obj$predictions)) {
                err_msg <- if (!is.null(pred_obj$error) && nzchar(as.character(pred_obj$error)[1])) {
                    as.character(pred_obj$error)[1]
                } else if (length(missing_pkg) > 0L) {
                    paste0("Missing required model package(s): ", paste(missing_pkg, collapse = ", "))
                } else {
                    "Prediction failed."
                }
                models_summary[[length(models_summary) + 1L]] <- list(
                    modelID = mid,
                    modelInternalID = m_internal,
                    status = "error",
                    error = err_msg,
                    predictionType = NULL,
                    hasProbabilities = FALSE,
                    elapsedMs = elapsed_ms,
                    predictedCounts = stats::setNames(list(), character(0)),
                    meanConfidence = NULL,
                    naCount = as.integer(n_rows),
                    evaluatedRows = 0L,
                    unmatchedTruthRows = 0L,
                    missingFeaturesImputed = I(as.character(model_missing_origs)),
                    assayTransformApplied = I(as.character(entry$assay_methods)),
                    metrics = NULL,
                    confusionMatrix = NULL
                )
                next
            }

            col_prefix <- paste0(gsub("[^A-Za-z0-9_.-]", "_", m_internal), "_", mid)

            if (identical(primary_problem_type, "classification")) {
                cls_order <- if (length(entry$model_classes) > 0L) entry$model_classes else primary_model_classes
                prob_mat <- NULL
                hard_pred <- rep(NA_character_, n_rows)
                conf_vec <- rep(NA_real_, n_rows)

                if (identical(pred_obj$type, "prob")) {
                    raw_prob_df <- as.data.frame(pred_obj$predictions, check.names = FALSE)
                    mapped_cn <- map_codes_to_labels(colnames(raw_prob_df), entry$remap_to_orig)
                    colnames(raw_prob_df) <- mapped_cn
                    if (length(cls_order) == 0L) cls_order <- unique(mapped_cn)
                    all_cls <- unique(c(cls_order, mapped_cn))

                    prob_mat <- matrix(NA_real_, nrow = n_rows, ncol = length(all_cls))
                    colnames(prob_mat) <- all_cls
                    for (cn in all_cls) {
                        if (cn %in% colnames(raw_prob_df)) {
                            pv <- suppressWarnings(as.numeric(raw_prob_df[[cn]]))
                            pv[!is.finite(pv)] <- NA_real_
                            prob_mat[, cn] <- pv
                        }
                    }

                    for (r in seq_len(n_rows)) {
                        rv <- prob_mat[r, ]
                        if (!all(is.na(rv))) {
                            best_j <- which.max(rv)
                            hard_pred[r] <- all_cls[best_j]
                            conf_vec[r] <- rv[best_j]
                        }
                    }
                    cls_order <- all_cls
                } else {
                    hard_pred <- map_codes_to_labels(as.character(pred_obj$predictions), entry$remap_to_orig)
                    hard_pred[is.na(hard_pred) | !nzchar(hard_pred)] <- NA_character_
                    if (length(cls_order) == 0L) cls_order <- sort(unique(hard_pred[!is.na(hard_pred)]))
                }

                # Attach per-model columns to full annotated CSV
                pred_cn <- paste0(col_prefix, "_pred")
                annotated_df[[pred_cn]] <- hard_pred
                pred_col_names <- c(pred_col_names, pred_cn)
                if (!is.null(prob_mat)) {
                    for (cls in colnames(prob_mat)) {
                        cls_safe <- gsub("[^A-Za-z0-9_.-]", "_", cls)
                        pcn <- paste0(col_prefix, "_prob_", cls_safe)
                        annotated_df[[pcn]] <- round(as.numeric(prob_mat[, cls]), 6)
                        pred_col_names <- c(pred_col_names, pcn)
                    }
                }

                eval_res <- compute_classification_eval(truth_raw, hard_pred, prob_mat, cls_order, remap_to_orig = entry$remap_to_orig)
                mean_conf <- if (any(is.finite(conf_vec))) round(mean(conf_vec, na.rm = TRUE), 4) else NULL

                models_summary[[length(models_summary) + 1L]] <- list(
                    modelID = mid,
                    modelInternalID = m_internal,
                    status = "ok",
                    error = NULL,
                    predictionType = as.character(pred_obj$type),
                    hasProbabilities = !is.null(prob_mat),
                    elapsedMs = elapsed_ms,
                    predictedCounts = build_pred_counts(hard_pred, cls_order),
                    meanConfidence = mean_conf,
                    naCount = as.integer(sum(is.na(hard_pred))),
                    evaluatedRows = eval_res$evaluatedRows,
                    unmatchedTruthRows = eval_res$unmatchedTruthRows,
                    missingFeaturesImputed = I(as.character(model_missing_origs)),
                    assayTransformApplied = I(as.character(entry$assay_methods)),
                    delongCI = eval_res$delongCI,
                    chancePValue = eval_res$chancePValue,
                    metrics = eval_res$metrics,
                    confusionMatrix = eval_res$confusionMatrix
                )

                ok_model_results[[length(ok_model_results) + 1L]] <- list(
                    modelID = mid,
                    modelInternalID = m_internal,
                    pred = hard_pred,
                    conf = conf_vec,
                    prob_mat = prob_mat,
                    classes = cls_order,
                    remap_to_orig = entry$remap_to_orig
                )
            } else if (identical(primary_problem_type, "survival")) {
                risk_num <- suppressWarnings(as.numeric(pred_obj$predictions))
                risk_num[!is.finite(risk_num)] <- NA_real_

                med_cut <- entry$risk_median_train
                if (is.null(med_cut) || !is.finite(med_cut)) {
                    med_cut <- suppressWarnings(as.numeric(stats::median(risk_num, na.rm = TRUE))[1])
                }
                risk_grp <- rep(NA_character_, n_rows)
                ok_rk <- is.finite(risk_num) & is.finite(med_cut)
                if (any(ok_rk)) {
                    risk_grp[ok_rk] <- ifelse(risk_num[ok_rk] >= med_cut, "High", "Low")
                }

                score_cn <- paste0(col_prefix, "_risk_score")
                grp_cn <- paste0(col_prefix, "_risk_group")
                annotated_df[[score_cn]] <- round(risk_num, 6)
                annotated_df[[grp_cn]] <- risk_grp
                pred_col_names <- c(pred_col_names, score_cn, grp_cn)

                eval_res <- compute_survival_eval(truth_raw, time_raw, risk_num, med_cut)
                grp_counts <- list(
                    Low = as.integer(sum(!is.na(risk_grp) & risk_grp == "Low")),
                    High = as.integer(sum(!is.na(risk_grp) & risk_grp == "High"))
                )

                models_summary[[length(models_summary) + 1L]] <- list(
                    modelID = mid,
                    modelInternalID = m_internal,
                    status = "ok",
                    error = NULL,
                    predictionType = "risk",
                    hasProbabilities = FALSE,
                    elapsedMs = elapsed_ms,
                    predictedCounts = grp_counts,
                    riskGroups = grp_counts,
                    riskMedianTrain = round_or_null(med_cut, 5L),
                    meanConfidence = NULL,
                    meanPrediction = round_or_null(if (any(is.finite(risk_num))) mean(risk_num, na.rm = TRUE) else NA_real_, 4L),
                    sdPrediction = round_or_null(if (sum(is.finite(risk_num)) >= 2L) stats::sd(risk_num, na.rm = TRUE) else NA_real_, 4L),
                    naCount = as.integer(sum(!is.finite(risk_num))),
                    evaluatedRows = eval_res$evaluatedRows,
                    unmatchedTruthRows = eval_res$unmatchedTruthRows,
                    missingFeaturesImputed = I(as.character(model_missing_origs)),
                    assayTransformApplied = I(as.character(entry$assay_methods)),
                    metrics = eval_res$metrics,
                    confusionMatrix = NULL
                )

                ok_model_results[[length(ok_model_results) + 1L]] <- list(
                    modelID = mid,
                    modelInternalID = m_internal,
                    risk_score = risk_num,
                    risk_group = risk_grp,
                    risk_median_train = med_cut
                )
            } else {
                # Regression
                pred_num <- suppressWarnings(as.numeric(pred_obj$predictions))
                pred_num[!is.finite(pred_num)] <- NA_real_

                pred_cn <- paste0(col_prefix, "_pred")
                annotated_df[[pred_cn]] <- round(pred_num, 6)
                pred_col_names <- c(pred_col_names, pred_cn)

                eval_res <- compute_regression_eval(truth_raw, pred_num)
                models_summary[[length(models_summary) + 1L]] <- list(
                    modelID = mid,
                    modelInternalID = m_internal,
                    status = "ok",
                    error = NULL,
                    predictionType = "raw",
                    hasProbabilities = FALSE,
                    elapsedMs = elapsed_ms,
                    predictedCounts = stats::setNames(list(), character(0)),
                    meanConfidence = NULL,
                    meanPrediction = round_or_null(if (any(is.finite(pred_num))) mean(pred_num, na.rm = TRUE) else NA_real_, 4L),
                    sdPrediction = round_or_null(if (sum(is.finite(pred_num)) >= 2L) stats::sd(pred_num, na.rm = TRUE) else NA_real_, 4L),
                    naCount = as.integer(sum(!is.finite(pred_num))),
                    evaluatedRows = eval_res$evaluatedRows,
                    unmatchedTruthRows = eval_res$unmatchedTruthRows,
                    missingFeaturesImputed = I(as.character(model_missing_origs)),
                    assayTransformApplied = I(as.character(entry$assay_methods)),
                    metrics = eval_res$metrics,
                    confusionMatrix = NULL
                )

                ok_model_results[[length(ok_model_results) + 1L]] <- list(
                    modelID = mid,
                    modelInternalID = m_internal,
                    pred_num = pred_num
                )
            }
        }

        # Multi-Model Ensemble (when >= 2 models succeed)
        ensemble_summary <- NULL
        ens_prob_mat <- NULL
        ens_pred_cls <- NULL
        ens_conf <- NULL
        ens_agree <- NULL
        ens_grp <- NULL
        ens_num <- NULL
        n_ok <- length(ok_model_results)

        if (n_ok >= 2L && identical(primary_problem_type, "classification")) {
            ens_classes <- unique(c(
                primary_model_classes,
                unlist(lapply(ok_model_results, function(mr) mr$classes), use.names = FALSE)
            ))
            prob_models <- Filter(function(mr) !is.null(mr$prob_mat) && is.matrix(mr$prob_mat), ok_model_results)
            ens_pred <- rep(NA_character_, n_rows)
            ens_conf <- rep(NA_real_, n_rows)

            if (length(prob_models) >= 1L && length(ens_classes) >= 1L) {
                ensemble_method <- "soft_voting"
                sum_mat <- matrix(0, nrow = n_rows, ncol = length(ens_classes))
                cnt_mat <- matrix(0L, nrow = n_rows, ncol = length(ens_classes))
                colnames(sum_mat) <- ens_classes
                colnames(cnt_mat) <- ens_classes

                for (pm in prob_models) {
                    aligned_p <- matrix(NA_real_, nrow = n_rows, ncol = length(ens_classes))
                    colnames(aligned_p) <- ens_classes
                    shared_c <- intersect(ens_classes, colnames(pm$prob_mat))
                    if (length(shared_c) > 0L) {
                        aligned_p[, shared_c] <- pm$prob_mat[, shared_c, drop = FALSE]
                    }
                    # Only accumulate rows where this model produced at least one finite probability
                    row_ok <- apply(aligned_p, 1, function(rv) any(is.finite(rv)))
                    if (any(row_ok)) {
                        sub_p <- aligned_p[row_ok, , drop = FALSE]
                        sub_p[!is.finite(sub_p)] <- 0
                        sum_mat[row_ok, ] <- sum_mat[row_ok, , drop = FALSE] + sub_p
                        cnt_mat[row_ok, ] <- cnt_mat[row_ok, , drop = FALSE] + 1L
                    }
                }

                ens_prob_mat <- matrix(NA_real_, nrow = n_rows, ncol = length(ens_classes))
                colnames(ens_prob_mat) <- ens_classes
                has_cnt <- cnt_mat > 0L
                ens_prob_mat[has_cnt] <- sum_mat[has_cnt] / cnt_mat[has_cnt]

                for (r in seq_len(n_rows)) {
                    rv <- ens_prob_mat[r, ]
                    if (!all(is.na(rv))) {
                        best_j <- which.max(rv)
                        ens_pred[r] <- ens_classes[best_j]
                        ens_conf[r] <- rv[best_j]
                    }
                }
            } else {
                ensemble_method <- "majority_voting"
                pred_mat <- do.call(cbind, lapply(ok_model_results, function(mr) mr$pred))
                for (r in seq_len(n_rows)) {
                    votes <- pred_mat[r, ]
                    votes <- votes[!is.na(votes)]
                    if (length(votes) == 0L) next
                    tab <- table(factor(votes, levels = ens_classes))
                    best_j <- which.max(tab)
                    ens_pred[r] <- names(tab)[best_j]
                    ens_conf[r] <- as.numeric(tab[best_j]) / length(votes)
                }
            }

            # Per-sample agreement across all successful models
            pred_mat_all <- do.call(cbind, lapply(ok_model_results, function(mr) mr$pred))
            ens_agree <- rep(NA_real_, n_rows)
            for (r in seq_len(n_rows)) {
                if (is.na(ens_pred[r])) next
                matches_n <- sum(!is.na(pred_mat_all[r, ]) & pred_mat_all[r, ] == ens_pred[r])
                ens_agree[r] <- round(100 * matches_n / n_ok, 1)
            }

            annotated_df[["Ensemble_pred"]] <- ens_pred
            annotated_df[["Ensemble_confidence"]] <- round(ens_conf, 6)
            annotated_df[["Ensemble_agreement_pct"]] <- ens_agree
            pred_col_names <- c(pred_col_names, "Ensemble_pred", "Ensemble_confidence", "Ensemble_agreement_pct")

            ens_eval <- compute_classification_eval(truth_raw, ens_pred, ens_prob_mat, ens_classes)
            ens_pred_cls <- ens_pred

            ensemble_summary <- list(
                method = ensemble_method,
                modelsCount = as.integer(n_ok),
                probModelsCount = as.integer(length(prob_models)),
                predictedCounts = build_pred_counts(ens_pred, ens_classes),
                meanConfidence = round_or_null(if (any(is.finite(ens_conf))) mean(ens_conf, na.rm = TRUE) else NA_real_, 4L),
                meanAgreementPct = round_or_null(if (any(is.finite(ens_agree))) mean(ens_agree, na.rm = TRUE) else NA_real_, 1L),
                naCount = as.integer(sum(is.na(ens_pred))),
                evaluatedRows = ens_eval$evaluatedRows,
                unmatchedTruthRows = ens_eval$unmatchedTruthRows,
                delongCI = ens_eval$delongCI,
                chancePValue = ens_eval$chancePValue,
                metrics = ens_eval$metrics,
                confusionMatrix = ens_eval$confusionMatrix
            )
        } else if (n_ok >= 2L && identical(primary_problem_type, "survival")) {
            rmat <- do.call(cbind, lapply(ok_model_results, function(mr) mr$risk_score))
            ens_risk <- apply(rmat, 1, function(rv) if (all(!is.finite(rv))) NA_real_ else mean(rv[is.finite(rv)]))
            med_vec <- vapply(ok_model_results, function(mr) if (!is.null(mr$risk_median_train) && is.finite(mr$risk_median_train)) as.numeric(mr$risk_median_train) else NA_real_, numeric(1))
            ens_med_cut <- if (any(is.finite(med_vec))) mean(med_vec[is.finite(med_vec)]) else suppressWarnings(as.numeric(stats::median(ens_risk, na.rm = TRUE))[1])
            ens_grp <- rep(NA_character_, n_rows)
            ok_eg <- is.finite(ens_risk) & is.finite(ens_med_cut)
            if (any(ok_eg)) {
                ens_grp[ok_eg] <- ifelse(ens_risk[ok_eg] >= ens_med_cut, "High", "Low")
            }

            annotated_df[["Ensemble_risk_score"]] <- round(ens_risk, 6)
            annotated_df[["Ensemble_risk_group"]] <- ens_grp
            pred_col_names <- c(pred_col_names, "Ensemble_risk_score", "Ensemble_risk_group")

            ens_eval <- compute_survival_eval(truth_raw, time_raw, ens_risk, ens_med_cut)
            ens_grp_counts <- list(
                Low = as.integer(sum(!is.na(ens_grp) & ens_grp == "Low")),
                High = as.integer(sum(!is.na(ens_grp) & ens_grp == "High"))
            )

            ensemble_summary <- list(
                method = "mean_risk",
                modelsCount = as.integer(n_ok),
                probModelsCount = 0L,
                predictedCounts = ens_grp_counts,
                riskGroups = ens_grp_counts,
                riskMedianTrain = round_or_null(ens_med_cut, 5L),
                meanConfidence = NULL,
                meanAgreementPct = NULL,
                meanPrediction = round_or_null(if (any(is.finite(ens_risk))) mean(ens_risk, na.rm = TRUE) else NA_real_, 4L),
                sdPrediction = round_or_null(if (sum(is.finite(ens_risk)) >= 2L) stats::sd(ens_risk, na.rm = TRUE) else NA_real_, 4L),
                naCount = as.integer(sum(!is.finite(ens_risk))),
                evaluatedRows = ens_eval$evaluatedRows,
                unmatchedTruthRows = ens_eval$unmatchedTruthRows,
                metrics = ens_eval$metrics,
                confusionMatrix = NULL
            )
        } else if (n_ok >= 2L && identical(primary_problem_type, "regression")) {
            pmat <- do.call(cbind, lapply(ok_model_results, function(mr) mr$pred_num))
            ens_num <- apply(pmat, 1, function(rv) if (all(!is.finite(rv))) NA_real_ else mean(rv[is.finite(rv)]))
            annotated_df[["Ensemble_pred"]] <- round(ens_num, 6)
            pred_col_names <- c(pred_col_names, "Ensemble_pred")

            ens_eval <- compute_regression_eval(truth_raw, ens_num)
            ensemble_summary <- list(
                method = "mean",
                modelsCount = as.integer(n_ok),
                probModelsCount = 0L,
                predictedCounts = stats::setNames(list(), character(0)),
                meanConfidence = NULL,
                meanAgreementPct = NULL,
                meanPrediction = round_or_null(if (any(is.finite(ens_num))) mean(ens_num, na.rm = TRUE) else NA_real_, 4L),
                sdPrediction = round_or_null(if (sum(is.finite(ens_num)) >= 2L) stats::sd(ens_num, na.rm = TRUE) else NA_real_, 4L),
                naCount = as.integer(sum(!is.finite(ens_num))),
                evaluatedRows = ens_eval$evaluatedRows,
                unmatchedTruthRows = ens_eval$unmatchedTruthRows,
                metrics = ens_eval$metrics,
                confusionMatrix = NULL
            )
        }

        # Probability histogram (10 bins across 0-100%, split by predicted class)
        prob_histogram <- NULL
        if (identical(primary_problem_type, "classification")) {
            hist_prob_mat <- NULL
            hist_pred <- NULL
            hist_source <- NULL
            hist_classes <- primary_model_classes

            if (!is.null(ens_prob_mat) && !is.null(ens_pred_cls)) {
                hist_prob_mat <- ens_prob_mat
                hist_pred <- ens_pred_cls
                hist_source <- "Ensemble"
                hist_classes <- colnames(ens_prob_mat)
            } else {
                for (mr in ok_model_results) {
                    if (!is.null(mr$prob_mat) && is.matrix(mr$prob_mat)) {
                        hist_prob_mat <- mr$prob_mat
                        hist_pred <- mr$pred
                        hist_source <- paste0(mr$modelInternalID, " (#", mr$modelID, ")")
                        hist_classes <- colnames(mr$prob_mat)
                        break
                    }
                }
            }

            if (!is.null(hist_prob_mat) && length(hist_classes) >= 1L) {
                bin_labels <- c(
                    "0\u201310%", "10\u201320%", "20\u201330%", "30\u201340%", "40\u201350%",
                    "50\u201360%", "60\u201370%", "70\u201380%", "80\u201390%", "90\u2013100%"
                )
                is_binary <- length(hist_classes) == 2L
                pos_cls <- if (is_binary) hist_classes[1] else NULL
                score_vec <- if (is_binary) {
                    as.numeric(hist_prob_mat[, pos_cls])
                } else {
                    apply(hist_prob_mat, 1, function(rv) if (all(is.na(rv))) NA_real_ else max(rv, na.rm = TRUE))
                }
                valid_s <- is.finite(score_vec) & !is.na(hist_pred)
                clamped <- pmin(1, pmax(0, score_vec))
                bin_idx <- pmin(10L, pmax(1L, as.integer(floor(clamped * 10)) + 1L))

                series_list <- list()
                for (cls in hist_classes) {
                    cls_bins <- bin_idx[valid_s & hist_pred == cls]
                    counts <- tabulate(cls_bins, nbins = 10L)
                    series_list[[length(series_list) + 1L]] <- list(
                        name = as.character(cls),
                        counts = I(as.integer(counts))
                    )
                }

                prob_histogram <- list(
                    mode = if (is_binary) "binary" else "multiclass",
                    source = hist_source,
                    scoreLabel = if (is_binary) paste0("P(", pos_cls, ")") else "Max Predicted Probability",
                    positiveClass = pos_cls,
                    bins = I(as.character(bin_labels)),
                    series = series_list
                )
            }
        }

        # Enriched additive evaluation & domain-shift payloads (isolated tryCatch guards so inference never fails)
        eval_classes_all <- unique(c(
            primary_model_classes,
            if (!is.null(ens_prob_mat)) colnames(ens_prob_mat) else character(0),
            unlist(lapply(ok_model_results, function(mr) mr$classes), use.names = FALSE)
        ))
        eval_classes_all <- eval_classes_all[!is.na(eval_classes_all) & nzchar(eval_classes_all)]

        combined_remap_to_orig <- character(0)
        for (entry in loaded_entries) {
            rm_map <- entry$remap_to_orig
            if (length(rm_map) > 0L && !is.null(names(rm_map))) {
                new_keys <- setdiff(names(rm_map), names(combined_remap_to_orig))
                if (length(new_keys) > 0L) {
                    combined_remap_to_orig <- c(combined_remap_to_orig, rm_map[new_keys])
                }
            }
        }

        roc_curves <- tryCatch({
            if (!identical(primary_problem_type, "classification") || is.null(truth_raw) || length(eval_classes_all) < 2L) {
                NULL
            } else {
                pos_cls <- eval_classes_all[1L]
                neg_cls <- if (length(eval_classes_all) == 2L) eval_classes_all[2L] else "Rest"
                roc_mode <- if (length(eval_classes_all) == 2L) "binary" else "multiclass_ovr"

                build_roc_curve <- function(cid, clabel, is_ens, mid_val, scores_raw, remap_vec) {
                    t_mapped <- predict_map_truth_labels(truth_raw, eval_classes_all, remap_to_orig = remap_vec)
                    resp <- ifelse(!is.na(t_mapped) & (t_mapped %in% eval_classes_all), ifelse(t_mapped == pos_cls, 1L, 0L), NA_integer_)
                    scores <- suppressWarnings(as.numeric(scores_raw))
                    ok <- is.finite(scores) & !is.na(resp)
                    if (sum(resp[ok] == 1L) < 1L || sum(resp[ok] == 0L) < 1L) return(NULL)

                    roc_obj <- tryCatch(
                        pROC::roc(response = resp[ok], predictor = scores[ok], levels = c(0L, 1L), direction = "<", quiet = TRUE),
                        error = function(e) NULL
                    )
                    if (is.null(roc_obj)) return(NULL)

                    ci_v <- tryCatch(suppressWarnings(as.numeric(pROC::ci.auc(roc_obj, method = "delong"))), error = function(e) NULL)
                    auc_v <- suppressWarnings(as.numeric(pROC::auc(roc_obj)))
                    auc_round <- predict_round_or_null(if (!is.null(ci_v) && length(ci_v) >= 3L) ci_v[2L] else auc_v, 4L)
                    delong_ci <- list(
                        auc = auc_round,
                        lower95 = predict_round_or_null(if (!is.null(ci_v) && length(ci_v) >= 3L) ci_v[1L] else NA_real_, 4L),
                        upper95 = predict_round_or_null(if (!is.null(ci_v) && length(ci_v) >= 3L) ci_v[3L] else NA_real_, 4L)
                    )

                    fpr <- 1 - as.numeric(roc_obj$specificities)
                    tpr <- as.numeric(roc_obj$sensitivities)
                    thr <- as.numeric(roc_obj$thresholds)
                    ord <- order(fpr, tpr)
                    fpr <- fpr[ord]
                    tpr <- tpr[ord]
                    thr <- thr[ord]

                    j_vec <- tpr - fpr
                    fin_thr <- is.finite(thr)
                    max_j_all <- max(j_vec, na.rm = TRUE)
                    if (any(fin_thr)) {
                        max_j_fin <- max(j_vec[fin_thr], na.rm = TRUE)
                        y_idx <- if (is.finite(max_j_fin) && max_j_fin >= (max_j_all - 1e-12)) {
                            which(fin_thr & j_vec >= (max_j_fin - 1e-12))[1L]
                        } else {
                            which.max(j_vec)
                        }
                    } else {
                        y_idx <- which.max(j_vec)
                    }
                    y_thr_raw <- thr[y_idx]
                    y_thr <- if (is.finite(y_thr_raw)) {
                        min(1, max(0, y_thr_raw))
                    } else if (!is.na(y_thr_raw) && y_thr_raw > 0) {
                        1.0
                    } else {
                        0.0
                    }
                    y_sens <- tpr[y_idx]
                    y_spec <- 1 - fpr[y_idx]
                    y_j <- j_vec[y_idx]

                    n_pts <- length(fpr)
                    if (n_pts > 180L) {
                        keep <- unique(sort(c(1L, as.integer(round(seq(1, n_pts, length.out = 178L))), y_idx, n_pts)))
                        keep <- keep[keep >= 1L & keep <= n_pts]
                        if (length(keep) > 180L) {
                            removable <- setdiff(keep, c(1L, y_idx, n_pts))
                            drop_n <- length(keep) - 180L
                            if (length(removable) >= drop_n) {
                                drop_pos <- as.integer(round(seq(1, length(removable), length.out = drop_n)))
                                keep <- setdiff(keep, removable[drop_pos])
                            }
                        }
                        fpr <- fpr[keep]
                        tpr <- tpr[keep]
                        thr <- thr[keep]
                    }

                    thr_clean <- ifelse(
                        is.infinite(thr) & thr > 0, 1.0001,
                        ifelse(
                            is.infinite(thr) & thr < 0, -0.0001,
                            ifelse(is.finite(thr), round(thr, 4L), NA_real_)
                        )
                    )

                    list(
                        id = as.character(cid),
                        label = as.character(clabel),
                        isEnsemble = isTRUE(is_ens),
                        modelID = if (!is.null(mid_val)) as.integer(mid_val) else NULL,
                        evaluatedCount = as.integer(sum(ok)),
                        auc = auc_round,
                        delongCI = delong_ci,
                        youdenThreshold = predict_round_or_null(y_thr, 4L),
                        youdenSens = predict_round_or_null(y_sens, 4L),
                        youdenSpec = predict_round_or_null(y_spec, 4L),
                        youdenFpr = predict_round_or_null(1 - y_spec, 4L),
                        youdenJ = predict_round_or_null(y_j, 4L),
                        fpr = I(round(fpr, 4L)),
                        tpr = I(round(tpr, 4L)),
                        thresholds = I(as.numeric(thr_clean))
                    )
                }

                curves_list <- list()
                if (!is.null(ens_prob_mat) && is.matrix(ens_prob_mat) && (pos_cls %in% colnames(ens_prob_mat))) {
                    ec <- build_roc_curve("ensemble", "Soft-Voting Ensemble", TRUE, NULL, ens_prob_mat[, pos_cls], combined_remap_to_orig)
                    if (!is.null(ec)) curves_list[[length(curves_list) + 1L]] <- ec
                }
                for (mr in ok_model_results) {
                    if (!is.null(mr$prob_mat) && is.matrix(mr$prob_mat) && (pos_cls %in% colnames(mr$prob_mat))) {
                        mc <- build_roc_curve(
                            paste0("m_", mr$modelID),
                            paste0(mr$modelInternalID, " (#", mr$modelID, ")"),
                            FALSE,
                            mr$modelID,
                            mr$prob_mat[, pos_cls],
                            mr$remap_to_orig
                        )
                        if (!is.null(mc)) curves_list[[length(curves_list) + 1L]] <- mc
                    }
                }

                if (length(curves_list) == 0L) {
                    NULL
                } else {
                    list(
                        mode = roc_mode,
                        positiveClass = as.character(pos_cls),
                        negativeClass = as.character(neg_cls),
                        curves = curves_list
                    )
                }
            }
        }, error = function(e) NULL)

        calibration_curve <- tryCatch({
            if (!identical(primary_problem_type, "classification") || is.null(truth_raw) || length(eval_classes_all) < 2L) {
                NULL
            } else {
                pos_cls <- eval_classes_all[1L]
                cal_prob_mat <- NULL
                cal_source <- NULL
                cal_remap <- combined_remap_to_orig
                if (!is.null(ens_prob_mat) && is.matrix(ens_prob_mat) && (pos_cls %in% colnames(ens_prob_mat))) {
                    cal_prob_mat <- ens_prob_mat
                    cal_source <- "Ensemble"
                } else {
                    for (mr in ok_model_results) {
                        if (!is.null(mr$prob_mat) && is.matrix(mr$prob_mat) && (pos_cls %in% colnames(mr$prob_mat))) {
                            cal_prob_mat <- mr$prob_mat
                            cal_source <- paste0(mr$modelInternalID, " (#", mr$modelID, ")")
                            cal_remap <- mr$remap_to_orig
                            break
                        }
                    }
                }
                if (is.null(cal_prob_mat)) {
                    NULL
                } else {
                    t_mapped <- predict_map_truth_labels(truth_raw, eval_classes_all, remap_to_orig = cal_remap)
                    y_all <- ifelse(!is.na(t_mapped) & (t_mapped %in% eval_classes_all), ifelse(t_mapped == pos_cls, 1.0, 0.0), NA_real_)
                    p_all <- suppressWarnings(as.numeric(cal_prob_mat[, pos_cls]))
                    ok_cal <- is.finite(p_all) & !is.na(y_all)
                    n_cal <- as.integer(sum(ok_cal))
                    if (n_cal < 5L) {
                        NULL
                    } else {
                        p_vec <- pmin(1.0, pmax(0.0, p_all[ok_cal]))
                        y_vec <- y_all[ok_cal]
                        brier <- mean((p_vec - y_vec)^2)
                        bin_idx <- pmin(10L, pmax(1L, as.integer(floor(p_vec * 10)) + 1L))
                        ece_val <- 0.0
                        bins_list <- vector("list", 10L)
                        for (b in seq_len(10L)) {
                            b_low <- (b - 1) / 10
                            b_high <- b / 10
                            b_mid <- (b_low + b_high) / 2
                            in_b <- which(bin_idx == b)
                            cnt_b <- length(in_b)
                            if (cnt_b > 0L) {
                                mp <- mean(p_vec[in_b])
                                fp <- mean(y_vec[in_b])
                                ece_val <- ece_val + (cnt_b / n_cal) * abs(fp - mp)
                            } else {
                                mp <- NA_real_
                                fp <- NA_real_
                            }
                            bins_list[[b]] <- list(
                                binIndex = as.integer(b),
                                binLabel = sprintf("%.1f\u2013%.1f", b_low, b_high),
                                binStart = round(b_low, 2L),
                                binEnd = round(b_high, 2L),
                                binMid = round(b_mid, 2L),
                                count = as.integer(cnt_b),
                                meanPredicted = if (cnt_b > 0L) predict_round_or_null(mp, 4L) else NULL,
                                fractionPositive = if (cnt_b > 0L) predict_round_or_null(fp, 4L) else NULL
                            )
                        }
                        list(
                            source = as.character(cal_source),
                            positiveClass = as.character(pos_cls),
                            evaluatedCount = n_cal,
                            brierScore = predict_round_or_null(brier, 4L),
                            ece = predict_round_or_null(ece_val, 4L),
                            bins = bins_list
                        )
                    }
                }
            }
        }, error = function(e) NULL)

        threshold_eval_data <- tryCatch({
            if (!identical(primary_problem_type, "classification") || is.null(truth_raw) || length(eval_classes_all) != 2L) {
                NULL
            } else {
                pos_cls <- eval_classes_all[1L]
                neg_cls <- eval_classes_all[2L]
                t_mapped <- predict_map_truth_labels(truth_raw, eval_classes_all, remap_to_orig = combined_remap_to_orig)
                valid_gt <- !is.na(t_mapped) & (t_mapped %in% eval_classes_all)
                n_gt <- as.integer(sum(valid_gt))
                if (n_gt < 2L || n_gt > 25000L) {
                    NULL
                } else {
                    series_map <- list()
                    if (!is.null(ens_prob_mat) && is.matrix(ens_prob_mat) && (pos_cls %in% colnames(ens_prob_mat))) {
                        sv <- suppressWarnings(as.numeric(ens_prob_mat[valid_gt, pos_cls]))
                        sv[!is.finite(sv)] <- NA_real_
                        series_map[["ensemble"]] <- I(round(sv, 4L))
                    }
                    for (mr in ok_model_results) {
                        if (!is.null(mr$prob_mat) && is.matrix(mr$prob_mat) && (pos_cls %in% colnames(mr$prob_mat))) {
                            sv <- suppressWarnings(as.numeric(mr$prob_mat[valid_gt, pos_cls]))
                            sv[!is.finite(sv)] <- NA_real_
                            series_map[[paste0("m_", mr$modelID)]] <- I(round(sv, 4L))
                        }
                    }
                    if (length(series_map) == 0L) {
                        NULL
                    } else {
                        list(
                            positiveClass = as.character(pos_cls),
                            negativeClass = as.character(neg_cls),
                            evaluatedCount = n_gt,
                            truthBinary = I(as.integer(ifelse(t_mapped[valid_gt] == pos_cls, 1L, 0L))),
                            series = series_map
                        )
                    }
                }
            }
        }, error = function(e) NULL)

        domain_projection <- tryCatch({
            ref_entry <- NULL
            for (entry in loaded_entries) {
                if (is.data.frame(entry$train_df) && nrow(entry$train_df) >= 4L) {
                    ref_entry <- entry
                    break
                }
            }
            if (is.null(ref_entry) || n_rows < 1L) {
                NULL
            } else {
                tr_df <- ref_entry$train_df
                n_tr <- nrow(tr_df)
                cand_rcs <- character(0)
                cand_tidx <- integer(0)
                cand_vars <- numeric(0)
                for (rc in ref_entry$model_input_cols) {
                    if (!(rc %in% names(tr_df))) next
                    t_idx <- if (!is.null(ref_entry$col_match_idx) && (rc %in% names(ref_entry$col_match_idx))) {
                        as.integer(ref_entry$col_match_idx[[rc]])
                    } else {
                        match_name_to_target(as.character(ref_entry$req_orig_map[[rc]]), target_orig_names, target_orig_lc, target_san, target_san_lc)
                    }
                    if (is.na(t_idx) || t_idx < 1L || t_idx > ncol(target_df)) next
                    tv_raw <- tr_df[[rc]]
                    if (!is.numeric(tv_raw)) next
                    tv <- suppressWarnings(as.numeric(tv_raw))
                    fin_tr <- is.finite(tv)
                    if (mean(fin_tr) < 0.5 || sum(fin_tr) < 3L) next
                    tr_sd <- stats::sd(tv[fin_tr])
                    if (!is.finite(tr_sd) || tr_sd <= 1e-10) next
                    k_pos <- length(cand_rcs) + 1L
                    cand_rcs[k_pos] <- rc
                    cand_tidx[k_pos] <- t_idx
                    cand_vars[k_pos] <- tr_sd^2
                }
                if (length(cand_rcs) < 2L) {
                    NULL
                } else {
                    if (length(cand_rcs) > 500L) {
                        top_ord <- order(cand_vars, decreasing = TRUE)[seq_len(500L)]
                        cand_rcs <- cand_rcs[top_ord]
                        cand_tidx <- cand_tidx[top_ord]
                    }
                    p_dim <- length(cand_rcs)
                    train_mat <- matrix(NA_real_, nrow = n_tr, ncol = p_dim)
                    ext_mat <- matrix(NA_real_, nrow = n_rows, ncol = p_dim)
                    # Training-only median imputation (zero leakage from external target cohort)
                    for (j in seq_len(p_dim)) {
                        tv <- suppressWarnings(as.numeric(tr_df[[cand_rcs[j]]]))
                        med_tr <- stats::median(tv[is.finite(tv)])
                        if (length(med_tr) != 1L || !is.finite(med_tr)) med_tr <- 0
                        tv[!is.finite(tv)] <- med_tr
                        train_mat[, j] <- tv

                        ev_raw <- target_df[[cand_tidx[j]]]
                        ev <- if (is.numeric(ev_raw)) suppressWarnings(as.numeric(ev_raw)) else suppressWarnings(as.numeric(trimws(as.character(ev_raw))))
                        ev[!is.finite(ev)] <- med_tr
                        ext_mat[, j] <- ev
                    }
                    colnames(train_mat) <- cand_rcs
                    colnames(ext_mat) <- cand_rcs

                    if (!is.double(train_mat)) storage.mode(train_mat) <- "double"
                    col_sds <- matrixStats::colSds(train_mat)
                    keep_nz <- is.finite(col_sds) & (col_sds > 1e-10)
                    if (sum(keep_nz) < 2L) {
                        NULL
                    } else {
                        train_mat <- train_mat[, keep_nz, drop = FALSE]
                        ext_mat <- ext_mat[, keep_nz, drop = FALSE]
                        pca_fit <- NULL
                        used_irlba <- FALSE
                        if (requireNamespace("irlba", quietly = TRUE) && min(nrow(train_mat), ncol(train_mat)) >= 80L) {
                            pca_fit <- tryCatch(local({
                                has_seed <- exists(".Random.seed", envir = .GlobalEnv, inherits = FALSE)
                                old_seed <- if (has_seed) base::get(".Random.seed", envir = .GlobalEnv, inherits = FALSE) else NULL
                                on.exit({
                                    if (has_seed) assign(".Random.seed", old_seed, envir = .GlobalEnv)
                                    else if (exists(".Random.seed", envir = .GlobalEnv, inherits = FALSE)) rm(".Random.seed", envir = .GlobalEnv)
                                }, add = TRUE)
                                set.seed(1337L)
                                fit_irlba <- irlba::prcomp_irlba(train_mat, n = 2L, center = TRUE, scale. = TRUE)
                                cn_tr <- colnames(train_mat)
                                if (!is.null(cn_tr) && !is.null(fit_irlba$rotation) && length(cn_tr) == nrow(fit_irlba$rotation)) {
                                    rownames(fit_irlba$rotation) <- cn_tr
                                }
                                fit_irlba
                            }), error = function(e) NULL)
                            if (!is.null(pca_fit) && !is.null(pca_fit$x) && ncol(pca_fit$x) >= 2L) {
                                used_irlba <- TRUE
                            } else {
                                pca_fit <- NULL
                            }
                        }
                        if (is.null(pca_fit)) {
                            pca_fit <- tryCatch(
                                stats::prcomp(train_mat, center = TRUE, scale. = TRUE, rank. = 2L),
                                error = function(e) stats::prcomp(train_mat, center = TRUE, scale. = TRUE)
                            )
                        }
                        if (is.null(pca_fit$x) || ncol(pca_fit$x) < 2L) {
                            NULL
                        } else {
                            tr_2d_all <- as.matrix(pca_fit$x[, 1:2, drop = FALSE])
                            ext_scores <- stats::predict(pca_fit, newdata = ext_mat)
                            ext_2d_all <- as.matrix(ext_scores[, 1:2, drop = FALSE])

                            tot_var <- if (used_irlba) as.numeric(ncol(train_mat)) else sum(pca_fit$sdev^2)
                            if (!is.finite(tot_var) || tot_var <= 0) tot_var <- 1
                            var_pct <- (pca_fit$sdev^2 / tot_var) * 100
                            pc1_var <- round(var_pct[1L], 1L)
                            pc2_var <- round(if (length(var_pct) >= 2L) var_pct[2L] else 0, 1L)

                            mu <- colMeans(tr_2d_all)
                            cov2 <- stats::cov(tr_2d_all) + diag(1e-8, 2L)
                            chi2_cut <- stats::qchisq(0.95, df = 2L)
                            eig <- eigen(cov2, symmetric = TRUE)
                            theta <- seq(0, 2 * pi, length.out = 64L)
                            ell_mat <- sweep(
                                sqrt(chi2_cut) * (eig$vectors %*% diag(sqrt(pmax(eig$values, 0)), 2L) %*% rbind(cos(theta), sin(theta))),
                                1L, mu, "+"
                            )
                            ell_x <- as.numeric(ell_mat[1L, ])
                            ell_y <- as.numeric(ell_mat[2L, ])

                            m_ext_all <- suppressWarnings(as.numeric(stats::mahalanobis(ext_2d_all, center = mu, cov = cov2)))
                            m_ext_all[!is.finite(m_ext_all)] <- NA_real_
                            is_ood_all <- !is.na(m_ext_all) & (m_ext_all > chi2_cut)
                            ood_count <- as.integer(sum(is_ood_all))
                            ood_pct <- round(100 * ood_count / max(1L, nrow(ext_2d_all)), 1L)
                            drift_level <- if (ood_pct > 25) "high" else if (ood_pct >= 10) "moderate" else "low"

                            tr_out_all <- if (nzchar(ref_entry$outcome_col) && (ref_entry$outcome_col %in% names(tr_df))) {
                                if (identical(primary_problem_type, "classification")) {
                                    as.character(map_codes_to_labels(as.character(tr_df[[ref_entry$outcome_col]]), ref_entry$remap_to_orig))
                                } else {
                                    ro <- suppressWarnings(as.numeric(tr_df[[ref_entry$outcome_col]]))
                                    ifelse(is.finite(ro), round(ro, 4L), NA_real_)
                                }
                            } else {
                                rep(NA_character_, n_tr)
                            }

                            if (identical(primary_problem_type, "classification")) {
                                ex_preds_all <- if (!is.null(ens_pred_cls)) as.character(ens_pred_cls) else if (n_ok >= 1L) as.character(ok_model_results[[1]]$pred) else rep(NA_character_, n_rows)
                                ex_conf_all <- if (!is.null(ens_conf)) as.numeric(ens_conf) else if (n_ok >= 1L && !is.null(ok_model_results[[1]]$conf)) as.numeric(ok_model_results[[1]]$conf) else rep(NA_real_, n_rows)
                                ex_agree_all <- if (!is.null(ens_agree)) as.numeric(ens_agree) else rep(NA_real_, n_rows)
                            } else if (identical(primary_problem_type, "survival")) {
                                ex_preds_all <- if (!is.null(ens_grp)) as.character(ens_grp) else if (n_ok >= 1L && !is.null(ok_model_results[[1]]$risk_group)) as.character(ok_model_results[[1]]$risk_group) else rep(NA_character_, n_rows)
                                ex_conf_all <- rep(NA_real_, n_rows)
                                ex_agree_all <- rep(NA_real_, n_rows)
                            } else {
                                reg_v <- if (!is.null(ens_num)) as.numeric(ens_num) else if (n_ok >= 1L && !is.null(ok_model_results[[1]]$pred_num)) as.numeric(ok_model_results[[1]]$pred_num) else rep(NA_real_, n_rows)
                                ex_preds_all <- ifelse(is.finite(reg_v), as.character(round(reg_v, 4L)), NA_character_)
                                ex_conf_all <- rep(NA_real_, n_rows)
                                ex_agree_all <- rep(NA_real_, n_rows)
                            }

                            tr_keep <- if (nrow(tr_2d_all) > 1500L) unique(as.integer(round(seq.int(1L, nrow(tr_2d_all), length.out = 1500L)))) else seq_len(nrow(tr_2d_all))
                            ex_keep <- if (nrow(ext_2d_all) > 3000L) unique(as.integer(round(seq.int(1L, nrow(ext_2d_all), length.out = 3000L)))) else seq_len(nrow(ext_2d_all))

                            tr_x <- as.numeric(tr_2d_all[tr_keep, 1L])
                            tr_y <- as.numeric(tr_2d_all[tr_keep, 2L])
                            tr_out_vec <- tr_out_all[tr_keep]

                            ex_x <- as.numeric(ext_2d_all[ex_keep, 1L])
                            ex_y <- as.numeric(ext_2d_all[ex_keep, 2L])
                            ex_labels <- sample_labels[ex_keep]
                            ex_preds <- ex_preds_all[ex_keep]
                            ex_conf <- ex_conf_all[ex_keep]
                            ex_conf[!is.finite(ex_conf)] <- NA_real_
                            ex_agree <- ex_agree_all[ex_keep]
                            ex_agree[!is.finite(ex_agree)] <- NA_real_
                            ex_ood <- is_ood_all[ex_keep]
                            ex_maha <- m_ext_all[ex_keep]
                            ex_maha[!is.finite(ex_maha)] <- NA_real_

                            list(
                                method = "pca",
                                featuresUsed = as.integer(ncol(train_mat)),
                                pc1VarPct = pc1_var,
                                pc2VarPct = pc2_var,
                                trainCount = as.integer(nrow(tr_2d_all)),
                                externalCount = as.integer(nrow(ext_2d_all)),
                                oodCount = ood_count,
                                oodPct = ood_pct,
                                driftLevel = drift_level,
                                chiSqCutoff95 = round(chi2_cut, 4L),
                                ellipse = list(x = I(round(ell_x, 4L)), y = I(round(ell_y, 4L))),
                                trainPoints = list(x = I(round(tr_x, 4L)), y = I(round(tr_y, 4L)), outcome = I(tr_out_vec)),
                                externalPoints = list(
                                    x = I(round(ex_x, 4L)),
                                    y = I(round(ex_y, 4L)),
                                    sampleLabel = I(as.character(ex_labels)),
                                    predClass = I(as.character(ex_preds)),
                                    confidence = I(round(ex_conf, 4L)),
                                    agreementPct = I(round(ex_agree, 1L)),
                                    isOod = I(as.logical(ex_ood)),
                                    mahalanobisSq = I(round(ex_maha, 3L))
                                )
                            )
                        }
                    }
                }
            }
        }, error = function(e) NULL)

        # Save full annotated CSV atomically to caller-scoped plots cache dir and register in temp_artifacts
        saveDatasetHash <- pandora_make_scoped_hash(
            list(targetFileID, modelsIDs, Sys.time(), Sys.getpid(), pandora_random_hex(12L)),
            uid = req_uid,
            prefix = paste0("predict_", targetFileID, "_"),
            hex_len = 40L
        )
        out_path <- file.path(cache_dir, paste0(saveDatasetHash, ".csv"))

        write_ok <- tryCatch({
            atomic_write_predict_csv(annotated_df, out_path)
            file.exists(out_path)
        }, error = function(e) {
            warning(paste0("==> ERROR: Failed to write annotated prediction CSV: ", conditionMessage(e)))
            FALSE
        })
        if (!isTRUE(write_ok)) {
            res$status <- 500L
            return(list(success = FALSE, message = "Failed to save annotated predictions CSV."))
        }
        try(pandora_register_temp_artifact(req_uid, out_path, "text/csv; charset=utf-8", saveDatasetHash), silent = TRUE)

        # Build compact previewRows (first min(n_rows, 250) rows as list of row objects)
        n_preview <- min(n_rows, 250L)
        orig_preview_cols <- if (length(target_display_names) <= 20L) {
            target_display_names
        } else {
            unique(c(target_display_names[seq_len(10L)], if (!is.null(eval_col_name)) eval_col_name else character(0)))
        }
        preview_cols <- unique(c(orig_preview_cols, pred_col_names))

        preview_rows <- vector("list", n_preview)
        for (r in seq_len(n_preview)) {
            row_obj <- list(
                `_rowIndex` = as.integer(r),
                `_sampleLabel` = as.character(sample_labels[r])
            )
            if (!is.null(eval_col_name)) {
                gt_v <- trimws(as.character(truth_raw[r]))
                row_obj[["_groundTruth"]] <- if (is.na(gt_v) || !nzchar(gt_v)) NULL else gt_v
            }
            for (cn in preview_cols) {
                val <- annotated_df[[cn]][r]
                if (is.numeric(val)) {
                    if (is.na(val) || !is.finite(val)) {
                        row_obj[[cn]] <- NULL
                    } else if (grepl("_prob_|^Ensemble_confidence$", cn)) {
                        row_obj[[cn]] <- round(as.numeric(val), 4)
                    } else if (identical(cn, "Ensemble_agreement_pct")) {
                        row_obj[[cn]] <- round(as.numeric(val), 1)
                    } else {
                        row_obj[[cn]] <- round(as.numeric(val), 5)
                    }
                } else if (is.logical(val)) {
                    row_obj[[cn]] <- if (is.na(val)) NULL else isTRUE(val)
                } else {
                    cv <- as.character(val)
                    row_obj[[cn]] <- if (is.na(cv)) NULL else cv
                }
            }
            preview_rows[[r]] <- row_obj
        }

        if (n_ok == 0L) {
            preflight$warnings <- I(as.character(c(as.character(preflight$warnings), "All selected models failed during prediction. Inspect modelsSummary for per-model errors.")))
        }

        pandora_log_user(
            uid = req$uid,
            channel = "plots",
            level = if (n_ok > 0L) "SUCCESS" else "WARN",
            scope = target_filename,
            event = "plots.predict_cohort.done",
            message = sprintf(
                "Scored external validation cohort \"%s\" - %d sample(s), %d/%d matched features (%.1f%%), %d model(s) evaluated",
                target_filename,
                as.integer(n_rows),
                matched_count,
                required_count,
                match_pct,
                as.integer(n_ok)
            ),
            duration_ms = if (!is.null(req$t0_elapsed)) round((proc.time()[["elapsed"]] - req$t0_elapsed) * 1000) else NULL
        )
        req$.pandora_logged_custom <- TRUE

        return(list(
            success = TRUE,
            message = list(
                preflight = preflight,
                blockedByMissingFeatures = FALSE,
                totalPredictedRows = as.integer(n_rows),
                previewRows = preview_rows,
                previewColumns = I(as.character(preview_cols)),
                predictionColumns = I(as.character(pred_col_names)),
                modelsSummary = models_summary,
                ensembleSummary = ensemble_summary,
                probabilityHistogram = prob_histogram,
                rocCurves = roc_curves,
                calibrationCurve = calibration_curve,
                thresholdEvalData = threshold_eval_data,
                domainProjection = domain_projection,
                batchAdjustmentReport = if (length(batch_adjustment_reports) > 0L) batch_adjustment_reports[[1L]] else NULL,
                batchAdjustmentReports = batch_adjustment_reports,
                saveDatasetHash = saveDatasetHash
            )
        ))
    }
)
