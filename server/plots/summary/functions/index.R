compute_roc_delong_ci <- function(roc_obj) {
    if (is.null(roc_obj) || !inherits(roc_obj, "roc")) {
        return(NULL)
    }
    auc_val <- suppressWarnings(as.numeric(tryCatch(pROC::auc(roc_obj), error = function(e) NA_real_)))
    ci_vec <- tryCatch(
        suppressWarnings(as.numeric(pROC::ci.auc(roc_obj, method = "delong"))),
        error = function(e) NULL
    )
    lo <- if (!is.null(ci_vec) && length(ci_vec) >= 3L && is.finite(ci_vec[1L])) ci_vec[1L] else NA_real_
    mid <- if (!is.null(ci_vec) && length(ci_vec) >= 3L && is.finite(ci_vec[2L])) ci_vec[2L] else auc_val
    hi <- if (!is.null(ci_vec) && length(ci_vec) >= 3L && is.finite(ci_vec[3L])) ci_vec[3L] else NA_real_
    n_pos <- if (!is.null(roc_obj$cases)) as.integer(length(roc_obj$cases)) else NA_integer_
    n_neg <- if (!is.null(roc_obj$controls)) as.integer(length(roc_obj$controls)) else NA_integer_
    list(
        auc = mid,
        lower95 = lo,
        upper95 = hi,
        nPos = n_pos,
        nNeg = n_neg
    )
}

format_auc_ci_label <- function(lbl, auc_val, ci_entry = NULL) {
    auc_num <- suppressWarnings(as.numeric(auc_val))
    lo <- if (is.list(ci_entry) && !is.null(ci_entry$lower95)) suppressWarnings(as.numeric(ci_entry$lower95)) else NA_real_
    hi <- if (is.list(ci_entry) && !is.null(ci_entry$upper95)) suppressWarnings(as.numeric(ci_entry$upper95)) else NA_real_
    if (is.finite(auc_num) && is.finite(lo) && is.finite(hi)) {
        return(sprintf("%s \u2014 AUC %.3f (95%% CI %.3f\u2013%.3f)", lbl, auc_num, lo, hi))
    }
    if (is.finite(auc_num)) {
        return(sprintf("%s \u2014 AUC %.3f", lbl, auc_num))
    }
    as.character(lbl)
}

compute_roc_ci_ribbon <- function(roc_obj, settings = NULL, spec_grid = seq(0, 1, by = 0.02)) {
    if (is.null(roc_obj) || !inherits(roc_obj, "roc")) {
        return(NULL)
    }
    want_ribbon <- is.list(settings) && (isTRUE(settings$showCiRibbon) || isTRUE(settings$ciRibbon))
    if (!want_ribbon) {
        return(NULL)
    }
    boot_n <- suppressWarnings(as.integer(if (!is.null(settings$ciBootN)) settings$ciBootN else 200L))
    if (is.na(boot_n) || boot_n < 50L) boot_n <- 200L
    if (boot_n > 500L) boot_n <- 500L

    ci_mat <- tryCatch({
        set.seed(1337)
        R.utils::withTimeout(
            suppressWarnings(pROC::ci.se(roc_obj, specificities = spec_grid, boot.n = boot_n)),
            elapsed = 15,
            cpu = Inf,
            onTimeout = "error"
        )
    }, error = function(e) NULL)

    if (is.null(ci_mat)) {
        return(NULL)
    }
    mat <- as.matrix(ci_mat)
    if (nrow(mat) != length(spec_grid) || ncol(mat) < 3L) {
        return(NULL)
    }
    df <- data.frame(
        FPR = 1 - as.numeric(spec_grid),
        TPR_low = pmax(0, pmin(1, as.numeric(mat[, 1L]))),
        TPR_mid = pmax(0, pmin(1, as.numeric(mat[, 2L]))),
        TPR_high = pmax(0, pmin(1, as.numeric(mat[, 3L]))),
        stringsAsFactors = FALSE
    )
    df <- df[is.finite(df$FPR) & is.finite(df$TPR_low) & is.finite(df$TPR_high), , drop = FALSE]
    df[order(df$FPR), , drop = FALSE]
}

update_class_labels_with_auc <- function(combined_label, mapping, auc_values, ci_values = NULL) {
    if (!is.character(combined_label)) {
        if (is.null(combined_label)) {
            combined_label <- ""
        } else {
            combined_label <- as.character(combined_label)
        }
    }

    class_parts <- strsplit(combined_label, "/")[[1]]
    original_classes <- sapply(class_parts, function(part) {
        if (part %in% names(mapping)) {
            return(mapping[part])
        } else {
            return(part)
        }
    })
    label_with_auc <- paste(original_classes, collapse = " vs ")
    ci_entry <- if (!is.null(ci_values) && combined_label %in% names(ci_values)) ci_values[[combined_label]] else NULL
    format_auc_ci_label(label_with_auc, auc_values[[combined_label]], ci_entry)
}
