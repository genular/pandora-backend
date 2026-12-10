MSE <-function(vect1, vect2, rows_no){
    result=0
    pred<-0
    obs<-0
    for(i in 1:rows_no){
        result<-result +(vect1[i]-vect2[i])^2
    }
    result<-(result/rows_no)
    return(result)
}

RMSE <- function(vect1, vect2, rows_no){
    result=0
    obs<-0
    pred<-0
    for(i in 1:rows_no){
        result<-result +(vect1[i]-vect2[i])^2
    }
    result<-(result/rows_no)^0.5
    return(result)
}

# The dataset requires defined training and test subsets so let's
# remove some of the variables that don't see to add to the value and
# create these
createDataPartitions <- function(data, outcome = "outcome", split = 0.75, use.validation = FALSE, group_col = NULL, outcome_mode = "classification")
{
    set.seed(1337)
    validation <- NULL

    split <- suppressWarnings(as.numeric(split))
    if (length(split) != 1 || is.na(split) || split <= 0 || split >= 1) {
        split <- 0.75
    }

    mode_chr <- if (!is.null(outcome_mode) && length(outcome_mode) >= 1L && !is.na(outcome_mode[1])) {
        tolower(trimws(as.character(outcome_mode)[1]))
    } else {
        "classification"
    }
    is_reg <- identical(mode_chr, "regression") || (!identical(mode_chr, "survival") && is.numeric(data[[outcome]]))

    has_group <- !is.null(group_col) && is.character(group_col) && length(group_col) == 1L &&
        nzchar(trimws(group_col)) && (group_col %in% names(data))

    if (!has_group) {
        y_raw <- data[[outcome]]
        if (is_reg) {
            y_num <- suppressWarnings(as.numeric(as.character(y_raw)))
            n_uniq <- length(unique(y_num[is.finite(y_num)]))
            inTrain <- caret::createDataPartition(
                y = y_num,
                times = 1,
                p = split,
                list = FALSE,
                groups = min(5L, max(2L, n_uniq))
            )
        } else {
            inTrain <- caret::createDataPartition(
                y = as.character(y_raw),
                times = 1,
                p = split,
                list = FALSE,
                groups = min(5, length(y_raw))
            )
        }
        inTrain <- as.integer(inTrain)
        if (!is_reg && nrow(data) >= 3L) {
            y_str <- as.character(y_raw)
            all_idx <- seq_len(nrow(data))
            test_idx <- setdiff(all_idx, inTrain)
            u_strata <- unique(y_str[!is.na(y_str) & nzchar(y_str)])
            for (st in u_strata) {
                st_idx <- which(y_str == st)
                if (length(st_idx) < 2L) next
                tr_st <- intersect(st_idx, inTrain)
                te_st <- intersect(st_idx, test_idx)
                if (length(te_st) == 0L && length(tr_st) >= 2L) {
                    move_out <- tr_st[length(tr_st)]
                    swap_in <- integer(0)
                    for (ost in setdiff(u_strata, st)) {
                        ost_te <- intersect(which(y_str == ost), test_idx)
                        if (length(ost_te) >= 2L) {
                            swap_in <- ost_te[1L]
                            break
                        }
                    }
                    inTrain <- setdiff(inTrain, move_out)
                    if (length(swap_in) == 1L) {
                        inTrain <- c(inTrain, swap_in)
                    }
                    test_idx <- setdiff(all_idx, inTrain)
                } else if (length(tr_st) == 0L && length(te_st) >= 2L) {
                    move_in <- te_st[1L]
                    swap_out <- integer(0)
                    for (ost in setdiff(u_strata, st)) {
                        ost_tr <- intersect(which(y_str == ost), inTrain)
                        if (length(ost_tr) >= 2L) {
                            swap_out <- ost_tr[length(ost_tr)]
                            break
                        }
                    }
                    inTrain <- c(inTrain, move_in)
                    if (length(swap_out) == 1L) {
                        inTrain <- setdiff(inTrain, swap_out)
                    }
                    test_idx <- setdiff(all_idx, inTrain)
                }
            }
            inTrain <- sort(unique(inTrain))
        }
        # Align with PHP DatasetCalculations::validateSampleSize (round(N * (1 - split)) >= 5):
        # caret::createDataPartition uses per-stratum ceiling(n_c * p), which at small N (e.g. N=20, p=0.75)
        # can allocate 16 train / 4 test instead of 15 train / 5 test. Rebalance 1-2 rows from largest strata.
        expected_test <- round(nrow(data) * (1 - split))
        cur_test_n <- nrow(data) - length(inTrain)
        if (expected_test >= 5L && cur_test_n < 5L && nrow(data) >= 10L) {
            need_n <- 5L - cur_test_n
            if (is_reg) {
                if (length(inTrain) - need_n >= 5L) {
                    drop_idx <- tail(inTrain, need_n)
                    inTrain <- setdiff(inTrain, drop_idx)
                }
            } else {
                y_str <- as.character(y_raw)
                for (step_i in seq_len(need_n)) {
                    tr_counts <- table(y_str[inTrain])
                    elig_classes <- names(tr_counts[tr_counts >= 3L])
                    if (length(elig_classes) == 0L) break
                    best_cls <- elig_classes[which.max(tr_counts[elig_classes])]
                    cand_rows <- intersect(which(y_str == best_cls), inTrain)
                    inTrain <- setdiff(inTrain, cand_rows[length(cand_rows)])
                }
            }
            inTrain <- sort(unique(inTrain))
        }
        training <- data[inTrain, , drop = FALSE]
        testing <- data[-inTrain, , drop = FALSE]

        if (isTRUE(use.validation) && nrow(training) >= 2) {
            y_tr <- if (is_reg) suppressWarnings(as.numeric(as.character(training[[outcome]]))) else as.character(training[[outcome]])
            inValidation <- caret::createDataPartition(y = y_tr, p = 0.4, list = FALSE)
            validation <- training[inValidation, , drop = FALSE]
            training <- training[-inValidation, , drop = FALSE]
        }

        return(list(training = training, testing = testing, validation = validation))
    }

    ## Donor / batch group-disjoint stratified partitioning
    g_chr <- as.character(data[[group_col]])
    na_g <- is.na(g_chr) | !nzchar(trimws(g_chr))
    if (any(na_g)) {
        warning(sum(na_g), " row(s) had missing/empty groupColumn values; assigning unique singleton IDs")
        g_chr[na_g] <- paste0("__ungrouped_", seq_len(sum(na_g)))
    }
    u_groups <- unique(g_chr)
    if (length(u_groups) < 2L) {
        stop("Donor/group-blocked partitioning requires at least 2 unique groups in groupColumn.")
    }

    if (is_reg) {
        y_num <- suppressWarnings(as.numeric(as.character(data[[outcome]])))
        g_label <- vapply(u_groups, function(g) {
            vals <- y_num[g_chr == g]
            vals <- vals[is.finite(vals)]
            if (length(vals) > 0L) stats::median(vals) else 0.0
        }, numeric(1))
    } else if (identical(mode_chr, "survival")) {
        y_num <- suppressWarnings(as.numeric(as.character(data[[outcome]])))
        g_label <- vapply(u_groups, function(g) {
            vals <- y_num[g_chr == g]
            as.character(as.integer(any(vals == 1, na.rm = TRUE)))
        }, character(1))
    } else {
        y_chr <- as.character(data[[outcome]])
        global_freq <- table(y_chr)
        g_label <- vapply(u_groups, function(g) {
            vals <- y_chr[g_chr == g]
            vals <- vals[!is.na(vals) & nzchar(vals)]
            if (length(vals) == 0L) return("")
            tbl <- table(vals)
            mx <- max(tbl)
            tied <- names(tbl)[tbl == mx]
            if (length(tied) == 1L) return(tied)
            gf <- as.numeric(global_freq[tied])
            tied <- tied[order(gf, tied)]
            tied[1L]
        }, character(1))
    }

    if (length(u_groups) == 2L) {
        in_train_g <- 1L
    } else {
        n_grp_strata <- if (is.numeric(g_label)) min(5L, max(2L, length(unique(g_label[is.finite(g_label)])))) else 5L
        in_train_g <- tryCatch(
            as.integer(caret::createDataPartition(
                y = g_label,
                times = 1,
                p = split,
                list = FALSE,
                groups = n_grp_strata
            )),
            error = function(e) integer(0)
        )
        if (length(in_train_g) < 1L || length(in_train_g) >= length(u_groups)) {
            n_tr_g <- max(1L, min(length(u_groups) - 1L, as.integer(round(split * length(u_groups)))))
            in_train_g <- sort(sample.int(length(u_groups), size = n_tr_g))
        }
        if (!is_reg) {
            all_g_idx <- seq_along(u_groups)
            test_g_idx <- setdiff(all_g_idx, in_train_g)
            u_strata <- unique(g_label[nzchar(g_label)])
            for (st in u_strata) {
                st_idx <- which(g_label == st)
                if (length(st_idx) < 2L) next
                tr_st <- intersect(st_idx, in_train_g)
                te_st <- intersect(st_idx, test_g_idx)
                if (length(te_st) == 0L && length(tr_st) >= 2L) {
                    move_out <- tr_st[length(tr_st)]
                    swap_in <- integer(0)
                    for (ost in setdiff(u_strata, st)) {
                        ost_te <- intersect(which(g_label == ost), test_g_idx)
                        if (length(ost_te) >= 2L) {
                            swap_in <- ost_te[1L]
                            break
                        }
                    }
                    in_train_g <- setdiff(in_train_g, move_out)
                    if (length(swap_in) == 1L) {
                        in_train_g <- c(in_train_g, swap_in)
                    }
                    test_g_idx <- setdiff(all_g_idx, in_train_g)
                } else if (length(tr_st) == 0L && length(te_st) >= 2L) {
                    move_in <- te_st[1L]
                    swap_out <- integer(0)
                    for (ost in setdiff(u_strata, st)) {
                        ost_tr <- intersect(which(g_label == ost), in_train_g)
                        if (length(ost_tr) >= 2L) {
                            swap_out <- ost_tr[length(ost_tr)]
                            break
                        }
                    }
                    in_train_g <- c(in_train_g, move_in)
                    if (length(swap_out) == 1L) {
                        in_train_g <- setdiff(in_train_g, swap_out)
                    }
                    test_g_idx <- setdiff(all_g_idx, in_train_g)
                }
            }
            in_train_g <- sort(unique(in_train_g))
        }
    }

    train_groups <- u_groups[in_train_g]
    inTrain <- which(g_chr %in% train_groups)
    training <- data[inTrain, , drop = FALSE]
    testing <- data[-inTrain, , drop = FALSE]

    if (length(intersect(g_chr[inTrain], g_chr[-inTrain])) != 0L) {
        stop("Group leakage detected across train/test partition!")
    }

    if (isTRUE(use.validation) && length(train_groups) >= 2L) {
        val_g_idx <- if (length(train_groups) == 2L) {
            1L
        } else {
            as.integer(caret::createDataPartition(y = g_label[in_train_g], times = 1, p = 0.4, list = FALSE))
        }
        if (length(val_g_idx) >= 1L && length(val_g_idx) < length(train_groups)) {
            val_groups <- train_groups[val_g_idx]
            in_val <- which(g_chr[inTrain] %in% val_groups)
            validation <- training[in_val, , drop = FALSE]
            training <- training[-in_val, , drop = FALSE]
        }
    }

    list(training = training, testing = testing, validation = validation)
}

#' @title Sort and validate caret + PANDORA domain preProcess methods
#' @param methods character vector of preProcess methods
#' @return character vector (possibly length 0)
normalizePreProcessMethods <- function(methods) {
    if (is.null(methods) || is.logical(methods) || length(methods) == 0) {
        return(character(0))
    }
    methods <- unique(trimws(as.character(unlist(methods))))
    methods <- methods[!is.na(methods) & nzchar(methods)]
    allowed_order <- c(
        "asinh5", "asinh150", "log2_lod", "clr",
        "zv", "nzv", "conditionalX",
        "medianImpute", "bagImpute", "knnImpute",
        "expoTrans", "YeoJohnson", "BoxCox",
        "center", "scale", "range", "pareto",
        "pca", "ica", "spatialSign", "corr"
    )
    methods_sorted <- allowed_order[allowed_order %in% methods]

    # Defensive mutual-exclusion enforcement (PHP & UI also enforce these)
    primary_domain <- intersect(c("asinh5", "asinh150", "log2_lod", "clr"), methods_sorted)
    if (length(primary_domain) > 1L) {
        warning("Conflicting assay transforms supplied; keeping only: ", primary_domain[1L])
        methods_sorted <- setdiff(methods_sorted, primary_domain[-1L])
    }
    if ("pareto" %in% methods_sorted && any(c("center", "scale", "range") %in% methods_sorted)) {
        warning("pareto scaling is mutually exclusive with center/scale/range; dropping center/scale/range")
        methods_sorted <- setdiff(methods_sorted, c("center", "scale", "range"))
    }
    if ("range" %in% methods_sorted && any(c("center", "scale", "BoxCox") %in% methods_sorted)) {
        warning("range scaling is mutually exclusive with center/scale/BoxCox; dropping center/scale/BoxCox")
        methods_sorted <- setdiff(methods_sorted, c("center", "scale", "BoxCox"))
    }
    if (all(c("BoxCox", "YeoJohnson") %in% methods_sorted)) {
        warning("BoxCox and YeoJohnson are mutually exclusive; keeping YeoJohnson")
        methods_sorted <- setdiff(methods_sorted, "BoxCox")
    }
    if (any(c("pca", "ica") %in% methods_sorted) && !("zv" %in% methods_sorted)) {
        methods_sorted <- allowed_order[allowed_order %in% c("zv", methods_sorted)]
    }
    methods_sorted
}

#' @title Split normalized preprocessing methods into ordered 4-stage pipeline
#' @keywords internal
splitPreProcessMethods <- function(methods) {
    sorted <- normalizePreProcessMethods(methods)
    assay_stage1_set <- c("asinh5", "asinh150", "log2_lod", "clr")
    caret_stage2_set <- c(
        "zv", "nzv", "conditionalX",
        "medianImpute", "bagImpute", "knnImpute",
        "expoTrans", "YeoJohnson", "BoxCox",
        "center", "scale", "range"
    )
    assay_stage3_set <- c("pareto")
    caret_stage4_set <- c("pca", "ica", "spatialSign", "corr")
    list(
        all = sorted,
        assay_all = intersect(sorted, c(assay_stage1_set, assay_stage3_set)),
        assay_stage1 = intersect(sorted, assay_stage1_set),
        caret_stage2 = intersect(sorted, caret_stage2_set),
        assay_stage3 = intersect(sorted, assay_stage3_set),
        caret_stage4 = intersect(sorted, caret_stage4_set),
        caret_all = intersect(sorted, c(caret_stage2_set, caret_stage4_set))
    )
}

#' @title Fit leak-free immunology assay transforms strictly on training data
#' @param df data.frame or numeric matrix (training rows ONLY)
#' @param methods character vector of domain transform names
#' @param feature_cols optional character vector of predictor columns
#' @return fitted transform parameters object
pandoraAssayTransformFit <- function(df, methods, feature_cols = NULL) {
    if (is.null(df)) return(NULL)
    was_mat <- is.matrix(df)
    cur <- if (was_mat) as.data.frame(df, check.names = FALSE) else as.data.frame(df, stringsAsFactors = FALSE, check.names = FALSE)
    assay_order <- c("asinh5", "asinh150", "log2_lod", "clr", "pareto")
    m_clean <- assay_order[assay_order %in% as.character(unlist(methods))]
    if (length(m_clean) == 0L || ncol(cur) == 0L) {
        return(list(
            methods = character(0), feature_cols = character(0),
            lod = NULL, clr_pseudocount = NULL, pareto_mean = NULL, pareto_scale = NULL,
            version = 1L
        ))
    }
    if (is.null(feature_cols)) {
        feature_cols <- names(cur)[vapply(cur, is.numeric, logical(1))]
    } else {
        feature_cols <- intersect(as.character(feature_cols), names(cur))
    }
    if (length(feature_cols) == 0L) {
        return(list(
            methods = character(0), feature_cols = character(0),
            lod = NULL, clr_pseudocount = NULL, pareto_mean = NULL, pareto_scale = NULL,
            version = 1L
        ))
    }

    for (cn in feature_cols) {
        if (!is.numeric(cur[[cn]])) cur[[cn]] <- suppressWarnings(as.numeric(as.character(cur[[cn]])))
        cur[[cn]] <- as.numeric(cur[[cn]])
    }

    lod_vec <- NULL
    clr_eps <- NULL
    pareto_mean <- NULL
    pareto_scale <- NULL

    for (m in intersect(m_clean, c("asinh5", "asinh150", "log2_lod", "clr"))) {
        if (m == "asinh5") {
            for (cn in feature_cols) {
                v <- cur[[cn]]
                out <- rep(NA_real_, length(v))
                ok <- is.finite(v)
                out[ok] <- asinh(v[ok] / 5)
                cur[[cn]] <- out
            }
        } else if (m == "asinh150") {
            for (cn in feature_cols) {
                v <- cur[[cn]]
                out <- rep(NA_real_, length(v))
                ok <- is.finite(v)
                out[ok] <- asinh(v[ok] / 150)
                cur[[cn]] <- out
            }
        } else if (m == "log2_lod") {
            lod_vec <- stats::setNames(numeric(length(feature_cols)), feature_cols)
            for (cn in feature_cols) {
                v <- cur[[cn]]
                pos <- v[is.finite(v) & v > 0]
                lod_j <- if (length(pos) > 0L) min(pos) else 1.0
                if (!is.finite(lod_j) || lod_j <= 0) lod_j <- 1.0
                lod_vec[[cn]] <- lod_j
                floor_j <- max(lod_j / 2, .Machine$double.xmin)
                out <- rep(NA_real_, length(v))
                ok <- !is.na(v) & !is.nan(v)
                v_ok <- v[ok]
                v_ok[is.infinite(v_ok) & v_ok < 0] <- floor_j
                v_ok[is.infinite(v_ok) & v_ok > 0] <- NA_real_
                fin <- !is.na(v_ok)
                res_ok <- rep(NA_real_, length(v_ok))
                res_ok[fin] <- log2(pmax(v_ok[fin], floor_j))
                out[ok] <- res_ok
                cur[[cn]] <- out
            }
        } else if (m == "clr") {
            nr <- base::nrow(cur)
            nc <- base::length(feature_cols)
            vals <- base::unlist(base::lapply(feature_cols, function(cn) base::as.numeric(cur[[cn]])), use.names = FALSE)
            mat <- base::matrix(vals, nrow = nr, ncol = nc)
            pos_all <- mat[base::is.finite(mat) & mat > 0]
            clr_eps <- if (base::length(pos_all) > 0L) base::max(base::min(pos_all) / 2, 1e-12) else 1e-6
            ok <- base::is.finite(vals)
            vals_clamped <- base::rep(NA_real_, base::length(vals))
            vals_clamped[ok] <- base::pmax(vals[ok], clr_eps)
            L <- base::matrix(base::log(vals_clamped), nrow = nr, ncol = nc)
            rm_vec <- base::rowMeans(L, na.rm = TRUE)
            rm_vec[base::is.nan(rm_vec)] <- NA_real_
            for (j in base::seq_len(nc)) cur[[feature_cols[j]]] <- base::as.numeric(L[, j] - rm_vec)
        }
    }

    if ("pareto" %in% m_clean) {
        pareto_mean <- stats::setNames(numeric(length(feature_cols)), feature_cols)
        pareto_scale <- stats::setNames(rep(1.0, length(feature_cols)), feature_cols)
        for (cn in feature_cols) {
            v <- cur[[cn]]
            fv <- v[is.finite(v)]
            mu_j <- if (length(fv) > 0L) mean(fv) else 0.0
            sd_j <- if (length(fv) >= 2L) stats::sd(fv) else NA_real_
            sc_j <- if (is.finite(sd_j) && sd_j > 0) sqrt(sd_j) else 1.0
            if (!is.finite(sc_j) || sc_j <= 0) sc_j <- 1.0
            pareto_mean[[cn]] <- mu_j
            pareto_scale[[cn]] <- sc_j
        }
    }

    list(
        methods = m_clean,
        feature_cols = feature_cols,
        lod = lod_vec,
        clr_pseudocount = clr_eps,
        pareto_mean = pareto_mean,
        pareto_scale = pareto_scale,
        version = 1L
    )
}

#' @title Apply a training-fitted assay transform object to new data
#' @param df data.frame or matrix
#' @param fit object returned by pandoraAssayTransformFit()
#' @return transformed object preserving matrix vs data.frame class
pandoraAssayTransformApply <- function(df, fit) {
    if (is.null(df) || is.null(fit) || length(fit$methods) == 0L || length(fit$feature_cols) == 0L) {
        return(df)
    }
    was_mat <- is.matrix(df)
    orig_colnames <- colnames(df)
    cur <- if (was_mat) as.data.frame(df, check.names = FALSE) else df
    cols <- intersect(as.character(fit$feature_cols), names(cur))
    if (length(cols) == 0L) return(df)

    for (cn in cols) {
        if (!is.numeric(cur[[cn]])) cur[[cn]] <- suppressWarnings(as.numeric(as.character(cur[[cn]])))
        cur[[cn]] <- as.numeric(cur[[cn]])
    }

    for (m in fit$methods) {
        if (m == "asinh5") {
            for (cn in cols) {
                v <- cur[[cn]]
                out <- rep(NA_real_, length(v))
                ok <- is.finite(v)
                out[ok] <- asinh(v[ok] / 5)
                cur[[cn]] <- out
            }
        } else if (m == "asinh150") {
            for (cn in cols) {
                v <- cur[[cn]]
                out <- rep(NA_real_, length(v))
                ok <- is.finite(v)
                out[ok] <- asinh(v[ok] / 150)
                cur[[cn]] <- out
            }
        } else if (m == "log2_lod") {
            for (cn in cols) {
                lod_j <- if (!is.null(fit$lod) && cn %in% names(fit$lod)) fit$lod[[cn]] else 1.0
                if (!is.finite(lod_j) || lod_j <= 0) lod_j <- 1.0
                floor_j <- max(lod_j / 2, .Machine$double.xmin)
                v <- cur[[cn]]
                out <- rep(NA_real_, length(v))
                ok <- !is.na(v) & !is.nan(v)
                v_ok <- v[ok]
                v_ok[is.infinite(v_ok) & v_ok < 0] <- floor_j
                v_ok[is.infinite(v_ok) & v_ok > 0] <- NA_real_
                fin <- !is.na(v_ok)
                res_ok <- rep(NA_real_, length(v_ok))
                res_ok[fin] <- log2(pmax(v_ok[fin], floor_j))
                out[ok] <- res_ok
                cur[[cn]] <- out
            }
        } else if (m == "clr") {
            eps <- if (!is.null(fit$clr_pseudocount) && base::is.finite(fit$clr_pseudocount) && fit$clr_pseudocount > 0) fit$clr_pseudocount else 1e-6
            nr <- base::nrow(cur)
            nc <- base::length(cols)
            vals <- base::unlist(base::lapply(cols, function(cn) base::as.numeric(cur[[cn]])), use.names = FALSE)
            ok <- base::is.finite(vals)
            vals_clamped <- base::rep(NA_real_, base::length(vals))
            vals_clamped[ok] <- base::pmax(vals[ok], eps)
            L <- base::matrix(base::log(vals_clamped), nrow = nr, ncol = nc)
            rm_vec <- base::rowMeans(L, na.rm = TRUE)
            rm_vec[base::is.nan(rm_vec)] <- NA_real_
            for (j in base::seq_len(nc)) cur[[cols[j]]] <- base::as.numeric(L[, j] - rm_vec)
        } else if (m == "pareto") {
            for (cn in cols) {
                mu_j <- if (!is.null(fit$pareto_mean) && cn %in% names(fit$pareto_mean)) fit$pareto_mean[[cn]] else 0.0
                sc_j <- if (!is.null(fit$pareto_scale) && cn %in% names(fit$pareto_scale) && is.finite(fit$pareto_scale[[cn]]) && fit$pareto_scale[[cn]] > 0) fit$pareto_scale[[cn]] else 1.0
                v <- cur[[cn]]
                out <- rep(NA_real_, length(v))
                ok <- is.finite(v)
                out[ok] <- (v[ok] - mu_j) / sc_j
                cur[[cn]] <- out
            }
        }
    }
    if (was_mat) {
        out_mat <- as.matrix(cur[, orig_colnames, drop = FALSE])
        storage.mode(out_mat) <- "double"
        return(out_mat)
    }
    cur
}

#' @title Restore original row names onto a matrix or data.frame when row count matches
#' @keywords internal
.pandoraRestoreRownames <- function(obj, row_keys) {
    if (is.null(obj) || is.null(row_keys) || length(row_keys) != nrow(obj)) {
        return(obj)
    }
    if (is.matrix(obj)) {
        rownames(obj) <- as.character(row_keys)
    } else if (is.data.frame(obj)) {
        rk <- as.character(row_keys)
        rownames(obj) <- if (anyDuplicated(rk)) make.unique(rk) else rk
    }
    obj
}

#' @title Resolve aligned batch/covariate metadata rows from a rowname-keyed lookup table
#' @keywords internal
.pandoraLookupBatchMeta <- function(row_keys, n_rows, meta_lookup = NULL, allow_tr_strip = TRUE) {
    if (is.null(meta_lookup) || !is.data.frame(meta_lookup) || is.null(row_keys) || length(row_keys) != n_rows) {
        return(NULL)
    }
    lk_rn <- rownames(meta_lookup)
    if (is.null(lk_rn) || length(lk_rn) == 0L) {
        return(NULL)
    }
    rk <- as.character(row_keys)
    if (all(rk %in% lk_rn)) {
        return(meta_lookup[match(rk, lk_rn), , drop = FALSE])
    }
    # Guard caret bootstrap resamples that append deduplicating ".1", ".2", ... suffixes to deterministic "tr_<idx>" keys
    if (isTRUE(allow_tr_strip)) {
        stripped <- sub("\\.[0-9]+$", "", rk)
        if (all(grepl("^tr_[0-9]+$", stripped)) && all(stripped %in% lk_rn)) {
            return(meta_lookup[match(stripped, lk_rn), , drop = FALSE])
        }
    }
    NULL
}

#' @title Fit ordered fold preprocessing pipeline (Stage1 assay -> Stage2 caret -> Stage2.5 batch/covariate -> Stage3 pareto -> Stage4 caret proj)
#' @keywords internal
pandoraFitFoldPP <- function(x, y = NULL, pp_split, corr_cutoff = 0.9, batch_spec = NULL) {
    orig_meta_attr <- attr(x, "pandora_batch_meta")
    row_keys <- rownames(x)
    was_mat <- is.matrix(x)
    cur <- if (was_mat) as.data.frame(x, check.names = FALSE) else as.data.frame(x, stringsAsFactors = FALSE, check.names = FALSE)
    cur <- .pandoraRestoreRownames(cur, row_keys)
    input_cols <- colnames(cur)
    num_cols <- names(cur)[vapply(cur, is.numeric, logical(1))]

    fit1 <- NULL
    if (length(pp_split$assay_stage1) > 0L && length(num_cols) > 0L) {
        fit1 <- pandoraAssayTransformFit(cur, pp_split$assay_stage1, num_cols)
        cur <- pandoraAssayTransformApply(cur, fit1)
        cur <- .pandoraRestoreRownames(cur, row_keys)
    }

    pp2 <- NULL
    m2 <- pp_split$caret_stage2
    if ("conditionalX" %in% m2 && (is.null(y) || length(y) != nrow(cur))) {
        m2 <- setdiff(m2, "conditionalX")
    }
    if (ncol(cur) < 2L) {
        m2 <- setdiff(m2, c("knnImpute", "bagImpute"))
    }
    if (length(m2) > 0L && ncol(cur) >= 1L) {
        args2 <- list(x = cur, method = m2, verbose = FALSE, cutoff = corr_cutoff)
        if ("conditionalX" %in% m2 && !is.null(y)) args2$outcome <- y
        pp2 <- tryCatch(do.call(caret::preProcess, args2), error = function(e) NULL)
        if (!is.null(pp2)) {
            cur <- stats::predict(pp2, newdata = cur)
            cur <- .pandoraRestoreRownames(cur, row_keys)
        }
    }

    # Stage 2.5: Strictly fold-internal batch / nuisance-covariate adjustment (after imputation/filtering, before Pareto/PCA/ICA/corr)
    batch_fit <- NULL
    if (!is.null(batch_spec) && isTRUE(batch_spec$enabled) && exists("pandoraBatchAdjustFit", mode = "function")) {
        meta_fold <- .pandoraLookupBatchMeta(row_keys, nrow(cur), meta_lookup = batch_spec$meta_lookup, allow_tr_strip = TRUE)
        if (is.null(meta_fold) && !is.null(batch_spec$meta_df) && is.data.frame(batch_spec$meta_df) && nrow(batch_spec$meta_df) == nrow(cur)) {
            meta_fold <- batch_spec$meta_df
        }
        if (is.null(meta_fold) && !is.null(orig_meta_attr) && is.data.frame(orig_meta_attr) && nrow(orig_meta_attr) == nrow(cur)) {
            meta_fold <- orig_meta_attr
        }
        if (!is.null(meta_fold)) {
            batch_fit <- pandoraBatchAdjustFit(
                cur,
                meta_fold,
                batch_col = batch_spec$batch_col,
                cov_cols = batch_spec$cov_cols,
                method = batch_spec$method
            )
            if (!is.null(batch_fit) && isTRUE(batch_fit$enabled) && exists("pandoraBatchAdjustApply", mode = "function")) {
                cur <- pandoraBatchAdjustApply(cur, meta_fold, batch_fit)
                cur <- .pandoraRestoreRownames(cur, row_keys)
            }
        }
    }

    fit3 <- NULL
    num_cols3 <- names(cur)[vapply(cur, is.numeric, logical(1))]
    if (length(pp_split$assay_stage3) > 0L && length(num_cols3) > 0L) {
        fit3 <- pandoraAssayTransformFit(cur, pp_split$assay_stage3, num_cols3)
        cur <- pandoraAssayTransformApply(cur, fit3)
        cur <- .pandoraRestoreRownames(cur, row_keys)
    }

    pp4 <- NULL
    m4 <- pp_split$caret_stage4
    if (length(m4) > 0L && ncol(cur) >= 2L) {
        if (any(c("pca", "ica") %in% m4) && !("zv" %in% m4)) {
            m4 <- c("zv", m4)
        }
        args4 <- list(x = cur, method = m4, verbose = FALSE, cutoff = corr_cutoff)
        if ("ica" %in% m4) {
            nc <- sum(vapply(cur, is.numeric, logical(1)))
            args4$n.comp <- max(1L, min(25L, nc))
        }
        pp4 <- tryCatch(do.call(caret::preProcess, args4), error = function(e) NULL)
        if (!is.null(pp4)) {
            cur <- stats::predict(pp4, newdata = cur)
            cur <- .pandoraRestoreRownames(cur, row_keys)
        }
    }

    # Persist strictly parameter-only batch_fit (never meta_lookup or meta_df)
    fold_pp <- list(
        input_cols = input_cols,
        fit1 = fit1,
        pp2 = pp2,
        batch_fit = batch_fit,
        fit3 = fit3,
        pp4 = pp4,
        methods = pp_split$all
    )
    if (was_mat) {
        out_mat <- as.matrix(cur)
        storage.mode(out_mat) <- "double"
        out_mat <- .pandoraRestoreRownames(out_mat, row_keys)
        return(list(x_proc = out_mat, fold_pp = fold_pp))
    }
    cur <- .pandoraRestoreRownames(cur, row_keys)
    list(x_proc = cur, fold_pp = fold_pp)
}

#' @title Apply fitted fold preprocessing pipeline identically to newdata
#' @keywords internal
pandoraApplyFoldPP <- function(newdata, fold_pp, meta_lookup = NULL) {
    if (is.null(newdata) || is.null(fold_pp)) return(newdata)
    meta_new <- attr(newdata, "pandora_batch_meta")
    row_keys <- rownames(newdata)
    was_mat <- is.matrix(newdata)
    raw_df <- if (was_mat) as.data.frame(newdata, check.names = FALSE) else as.data.frame(newdata, stringsAsFactors = FALSE, check.names = FALSE)
    cur <- .pandoraRestoreRownames(raw_df, row_keys)
    if (!is.null(fold_pp$input_cols) && length(fold_pp$input_cols) > 0L) {
        keep <- intersect(fold_pp$input_cols, names(cur))
        if (length(keep) > 0L) {
            cur <- cur[, keep, drop = FALSE]
            cur <- .pandoraRestoreRownames(cur, row_keys)
        }
    }
    if (!is.null(fold_pp$fit1)) {
        cur <- pandoraAssayTransformApply(cur, fold_pp$fit1)
        cur <- .pandoraRestoreRownames(cur, row_keys)
    }
    if (!is.null(fold_pp$pp2)) {
        cur <- stats::predict(fold_pp$pp2, newdata = cur)
        cur <- .pandoraRestoreRownames(cur, row_keys)
    }

    batch_report <- NULL
    if (!is.null(fold_pp$batch_fit) && isTRUE(fold_pp$batch_fit$enabled) && exists("pandoraBatchAdjustApply", mode = "function")) {
        if (is.null(meta_new) && !is.null(meta_lookup) && !is.null(row_keys)) {
            meta_new <- .pandoraLookupBatchMeta(row_keys, nrow(cur), meta_lookup = meta_lookup, allow_tr_strip = TRUE)
        }
        if (is.null(meta_new) && is.data.frame(raw_df)) {
            b_col <- fold_pp$batch_fit$batch_col
            req_cols <- unique(c(b_col, fold_pp$batch_fit$cov_cols))
            req_cols <- req_cols[!is.na(req_cols) & nzchar(req_cols)]
            present_cols <- intersect(req_cols, names(raw_df))
            if ((!is.null(b_col) && b_col %in% names(raw_df)) || (is.null(b_col) && length(present_cols) > 0L)) {
                meta_new <- raw_df[, present_cols, drop = FALSE]
            }
        }
        cur <- pandoraBatchAdjustApply(cur, meta_new, fold_pp$batch_fit)
        batch_report <- attr(cur, "batch_report")
        cur <- .pandoraRestoreRownames(cur, row_keys)
    }

    if (!is.null(fold_pp$fit3)) {
        cur <- pandoraAssayTransformApply(cur, fold_pp$fit3)
        cur <- .pandoraRestoreRownames(cur, row_keys)
    }
    if (!is.null(fold_pp$pp4)) {
        cur <- stats::predict(fold_pp$pp4, newdata = cur)
        cur <- .pandoraRestoreRownames(cur, row_keys)
    }
    if (was_mat) {
        out_mat <- as.matrix(cur)
        storage.mode(out_mat) <- "double"
        out_mat <- .pandoraRestoreRownames(out_mat, row_keys)
        if (!is.null(batch_report)) attr(out_mat, "batch_report") <- batch_report
        return(out_mat)
    }
    cur <- .pandoraRestoreRownames(cur, row_keys)
    if (!is.null(batch_report)) attr(cur, "batch_report") <- batch_report
    cur
}

# List all predict functions
# for(fn in methods("predict")){
# try({
#         f <- eval(substitute(getAnywhere(fn)$objs[[1]], list(fn = fn)))
#         cat(fn, ":\n\t", deparse(args(f)), "\n")
#     }, silent = TRUE)
# }
# https://machinelearningmastery.com/pre-process-your-dataset-in-r/
# http://rismyhammer.com/ml/Pre-Processing.html
preProcessData <- function(data, outcome, excludeClasses, methods = c("center", "scale"), corr_cutoff = 0.9)
{
    set.seed(1337)
    if (is.null(methods) || length(methods) == 0) {
        methods <- c("center", "scale")
    }
    present_exclude <- if (!is.null(excludeClasses)) intersect(as.character(excludeClasses), names(data)) else character(0)
    if (length(present_exclude) > 0) {
        dataset <- data[, !(names(data) %in% present_exclude), drop = FALSE]
    } else {
        dataset <- data
    }

    ### Make sure that ordering is valid and safe!
    pp_split <- splitPreProcessMethods(methods)
    methods_sorted <- pp_split$all
    if (length(methods_sorted) == 0) {
        cat("===> INFO: No valid preprocessing methods provided, returning data unchanged\r\n")
        return(list(processedMat = data, preprocessParams = NULL))
    }

    transformations <- paste(methods_sorted, collapse = ",")
    cat(paste0("===> INFO: Pre-processing transformation sorted (", transformations, ") \r\n"))

    # Resolve actual outcome vector (caret::preProcess expects a numeric/factor vector, NOT a column name string)
    outcome_vec <- NULL
    if (!is.null(outcome)) {
        if (is.character(outcome) && length(outcome) == 1 && outcome %in% names(data)) {
            outcome_vec <- data[[outcome]]
            if (is.character(outcome_vec)) {
                outcome_vec <- as.factor(outcome_vec)
            }
        } else if (length(outcome) == nrow(data)) {
            outcome_vec <- outcome
        }
    }

    if (length(pp_split$assay_all) > 0L) {
        if (ncol(dataset) < 1L) {
            return(NULL)
        }
        fold_res <- pandoraFitFoldPP(dataset, y = outcome_vec, pp_split = pp_split, corr_cutoff = corr_cutoff)
        processedMat <- fold_res$x_proc
        if (length(present_exclude) > 0L) {
            for (ex_col in present_exclude) {
                processedMat[[ex_col]] <- data[[ex_col]]
            }
        }
        cat("===> INFO: Pre-processing (assay-aware) done!\r\n")
        return(list(processedMat = processedMat, preprocessParams = fold_res$fold_pp$pp4 %||% fold_res$fold_pp$pp2, foldPP = fold_res$fold_pp))
    }

    if (ncol(dataset) < 2) {
        # Some methods (pca, ica, corr, knnImpute, bagImpute, spatialSign) need >= 2 columns
        multi_col_only <- c("pca", "ica", "corr", "knnImpute", "bagImpute", "spatialSign")
        methods_sorted <- setdiff(methods_sorted, multi_col_only)
        if (ncol(dataset) < 1 || length(methods_sorted) == 0) {
            cat("===> INFO: Pre-processing less than 2 columns detected, skipping multi-column preprocessing methods\r\n")
            return(NULL)
        }
    }

    # Drop conditionalX if we don't have a valid outcome vector matching nrow(dataset)
    if ("conditionalX" %in% methods_sorted && is.null(outcome_vec)) {
        methods_sorted <- setdiff(methods_sorted, "conditionalX")
        if (length(methods_sorted) == 0) {
            return(list(processedMat = data, preprocessParams = NULL))
        }
    }

    # Calculate the pre-process parameters strictly from the provided dataset
    preproc_args <- list(
        x = dataset,
        method = methods_sorted,
        verbose = TRUE,
        cutoff = corr_cutoff
    )
    if ("ica" %in% methods_sorted) {
        num_cols <- sum(vapply(dataset, is.numeric, logical(1)))
        preproc_args$n.comp <- max(1L, min(25L, num_cols))
    }
    if (!is.null(outcome_vec)) {
        preproc_args$outcome <- outcome_vec
    }

    preprocessParams <- do.call(caret::preProcess, preproc_args)
    # Transform the dataset using the fitted parameters
    processedMat <- stats::predict(preprocessParams, newdata = dataset)

    if (length(present_exclude) > 0) {
        for (ex_col in present_exclude) {
            processedMat[[ex_col]] <- data[[ex_col]]
        }
    }
    cat("===> INFO: Pre-processing done!\r\n")

    return(list(processedMat = processedMat, preprocessParams = preprocessParams))
}

findImportantVariables  <- function(max_auc, min_auc, min_score, max_score, min_rank, max_rank, json_features, processing_id) {

    cat(paste0("===> INFO: Feature pre-processing step is finished, starting post-processing. 
        Using max_auc: ",max_auc," min_auc: ",min_auc," min_score: ",min_score," max_score: ",max_score,"\r\n"))
    
    results <- json_features

    feature_sets <- db.geatAllFeatureSets(processing_id, "initial")

    auc_step <- seq(min_auc,max_auc, by=0.01)
    score_step <- seq(min_score,max_score, by=5)
    rank_step <- seq(min_rank, max_rank, by=3)

    predicted_counter <- 0

    if(!is.null(feature_sets)){
        for(fs_step in 1:nrow(feature_sets)){
            fs_id <- feature_sets[fs_step, ]

            for (i in 1:length(auc_step)) {
                auc <- auc_step[i]

                for (s in 1:length(score_step)) {
                    score <- score_step[s]

                    for (r in 1:length(rank_step)) {
                        rank <- round(rank_step[r])
                        features <- db.getMostImportantFeatures(auc, score, rank, fs_id, processing_id)

                        print(cat(paste0("==> INFO: FS_ID: ",fs_id," AUC: ",auc," SCORE: ",score," RANK: ",rank,"\r\n")))

                        if (features$feature_count > 3 && features$donors_count > 20) {
                            if(features$features_hash %!in% results$features_hash){
                                results <- rbind(results, features)
                                predicted_counter <- predicted_counter + 1
                            }
                        }
                    }
                }
            }                
        }
    }

    ## testing <- results[, c("feature_count","features_hash","donors_count","data_source","sql")]
    ## write.csv(testing, file = "features.csv")
    ## print(results[, c("feature_count","features_hash","donors_count","data_source")])
    ## q()

    return(results)
}

generateRFESizes <- function(data_x){
        max_subset_size <- ncol(data_x)
        if (is.null(max_subset_size) || max_subset_size < 1) {
            return(integer(0))
        }
        if (max_subset_size <= 20) {
            return(seq_len(max_subset_size))
        }

        is_subset_size_odd <- (max_subset_size %% 2) != 0
        seq_size <- 1

        if (max_subset_size >= 1 && max_subset_size <= 10) {
            seq_size <- 2
        } else if (max_subset_size > 10 && max_subset_size <= 100) {
            seq_size <- 5
        } else if (max_subset_size > 100 && max_subset_size <= 1000) {
            seq_size <- 10
        } else if (max_subset_size > 1000 && max_subset_size <= 10000) {
            seq_size <- 14
        } else if (max_subset_size > 10000 && max_subset_size <= 100000) {
            seq_size <- 17
        } else if (max_subset_size > 100000 && max_subset_size <= 10000000) {
            seq_size <- 20
        } else if (max_subset_size > 10000000) {
            seq_size <- 24
        }

        tmp <- unique(as.integer(2^(2:seq_size)))
        tmp <- tmp[tmp < max_subset_size & tmp >= 1]
        if (length(tmp) == 0) {
            return(sort(unique(c(1L, max_subset_size))))
        }
        tmp_min <- min(tmp) - 1L

        if (tmp_min < 10 && tmp_min >= 1) {
            max_subset_size_seq <- c(seq(from = 1L, to = tmp_min, by = 1L), tmp)
        } else if (tmp_min < 100) {
            max_subset_size_seq <- c(seq(from = 1L, to = tmp_min, by = 5L), tmp)
        } else if (tmp_min < 1000) {
            max_subset_size_seq <- c(seq(from = 1L, to = tmp_min, by = 10L), tmp)
        } else if (tmp_min < 10000) {
            max_subset_size_seq <- c(seq(from = 1L, to = tmp_min, by = 100L), tmp)
        } else {
            max_subset_size_seq <- c(seq(from = 1L, to = tmp_min, by = 1000L), tmp)
        }

        extra_upper <- min(max_subset_size, seq_size * 4L)
        if (extra_upper >= 1L) {
            max_subset_size_seq <- c(max_subset_size_seq, sample(seq_len(extra_upper), size = min(extra_upper, seq_size * 4L), replace = TRUE))
        }
        max_subset_size_seq <- sort(unique(as.integer(c(max_subset_size_seq[max_subset_size_seq >= 1 & max_subset_size_seq <= max_subset_size], max_subset_size))))

        cat(paste0("===> RFE: max_subset_size: ", max_subset_size, " odd: ", is_subset_size_odd, "\r\n"))
        cat(paste0("===> RFE: seq_size: ", seq_size, " candidate sizes: ", length(max_subset_size_seq), "\r\n"))

        return(max_subset_size_seq)
}
