# Pure reusable helpers for longitudinal paired-delta transforms, hypothesis tests,
# OLS per-donor trajectory slopes, and ASCII-safe ggplot2 spaghetti plots (Point 1B).

long_ascii <- function(x) {
    if (is.null(x) || length(x) == 0L) {
        return(character(0))
    }
    s <- as.character(x)
    s[is.na(s)] <- ""
    s <- gsub("[\u2010\u2011\u2012\u2013\u2014\u2212]", "-", s)
    s <- gsub("[\u2192\u2794]", "->", s)
    s <- gsub("[\u2190]", "<-", s)
    s <- gsub("[\u2194]", "<->", s)
    s <- gsub("\u0394", "Delta", s)
    s <- gsub("\u03b4", "delta", s)
    s <- gsub("\u00b1", "+/-", s)
    s <- gsub("\u00b2", "^2", s)
    s <- gsub("\u00d7", "x", s)
    s <- gsub("[\u2264]", "<=", s)
    s <- gsub("[\u2265]", ">=", s)
    s <- gsub("[\r\n\t]+", " ", s)
    out <- suppressWarnings(iconv(s, from = "", to = "ASCII//TRANSLIT", sub = "_"))
    bad <- is.na(out)
    if (any(bad)) {
        out[bad] <- gsub("[^ -~]", "_", s[bad])
    }
    gsub("[^ -~]", "_", out)
}

long_truncate <- function(x, max_chars = 34L) {
    s <- as.character(x)
    max_c <- max(6L, as.integer(max_chars)[1L])
    too_long <- !is.na(s) & nchar(s, type = "chars") > max_c
    if (any(too_long)) {
        s[too_long] <- paste0(substr(s[too_long], 1L, max_c - 3L), "...")
    }
    s
}

long_clean_token <- function(x, fallback = "lvl", max_chars = 40L) {
    s <- trimws(long_ascii(if (is.null(x) || length(x) == 0L) "" else x[1L]))
    s <- gsub("[^A-Za-z0-9._-]+", "_", s)
    s <- gsub("_+", "_", s)
    s <- gsub("^[_.-]+|[_.-]+$", "", s)
    if (!nzchar(s)) s <- fallback
    if (nchar(s, type = "chars") > max_chars) {
        s <- substr(s, 1L, max_chars)
    }
    s
}

long_validation_error <- function(msg) {
    structure(
        list(message = as.character(msg)[1L], call = NULL),
        class = c("pandora_validation_error", "error", "condition")
    )
}

long_safe_num <- function(x, digits = 6L) {
    if (is.null(x) || length(x) == 0L) return(NULL)
    v <- suppressWarnings(as.numeric(x[1L]))
    if (is.na(v) || !is.finite(v)) return(NULL)
    round(v, as.integer(digits))
}

long_safe_p <- function(x, sig = 6L) {
    if (is.null(x) || length(x) == 0L) return(NULL)
    v <- suppressWarnings(as.numeric(x[1L]))
    if (is.na(v) || !is.finite(v)) return(NULL)
    v <- max(0.0, min(1.0, v))
    signif(v, as.integer(sig))
}

long_json_chr <- function(x) {
    v <- as.character(x)
    if (length(v) == 0L) return(list())
    I(v)
}

long_json_num_vec <- function(x, digits = 6L) {
    v <- suppressWarnings(as.numeric(x))
    if (length(v) == 0L) return(list())
    v[!is.finite(v)] <- NA_real_
    fin <- !is.na(v)
    if (any(fin)) {
        v[fin] <- round(v[fin], as.integer(digits))
    }
    I(v)
}

long_json_map <- function(x) {
    if (is.null(x) || length(x) == 0L) {
        return(stats::setNames(list(), character(0)))
    }
    as.list(x)
}

long_parse_scalar_str <- function(val, default = NULL) {
    if (is.null(val) || length(val) == 0L) return(default)
    v <- unlist(val, use.names = FALSE)
    if (length(v) == 0L || is.na(v[1L])) return(default)
    s <- trimws(as.character(v[1L]))
    if (!nzchar(s)) return(default)
    s
}

long_parse_chr_vec <- function(val) {
    if (is.null(val) || length(val) == 0L) return(character(0))
    if (is.character(val) && length(val) == 1L && grepl("^\\s*\\[", val)) {
        val <- tryCatch(jsonlite::fromJSON(val, simplifyVector = TRUE), error = function(e) character(0))
    }
    v <- trimws(as.character(unlist(val, use.names = FALSE)))
    v <- v[!is.na(v) & nzchar(v)]
    unique(v)
}

long_parse_bool <- function(val, default = FALSE) {
    if (is.null(val) || length(val) == 0L) return(isTRUE(default))
    v <- unlist(val, use.names = FALSE)[1L]
    if (is.na(v)) return(isTRUE(default))
    if (is.logical(v)) return(isTRUE(v))
    if (is.numeric(v)) return(v != 0)
    tolower(trimws(as.character(v))) %in% c("true", "1", "yes", "y", "on")
}

long_parse_int_clamped <- function(val, default, min_v, max_v) {
    if (is.null(val) || length(val) == 0L) return(as.integer(default))
    v <- suppressWarnings(as.integer(unlist(val, use.names = FALSE)[1L]))
    if (is.na(v)) return(as.integer(default))
    as.integer(max(min_v, min(max_v, v)))
}

long_atomic_write_csv <- function(df, path) {
    if (exists("pandora_neutralize_csv_df", mode = "function")) {
        df <- pandora_neutralize_csv_df(df)
    }
    if (exists("atomicWriteCSV", mode = "function")) {
        return(atomicWriteCSV(df, path))
    }
    dir.create(dirname(path), recursive = TRUE, showWarnings = FALSE, mode = "0770")
    tmp_f <- paste0(path, ".tmp.", Sys.getpid(), ".", sample.int(900000L, 1L) + 99999L)
    on.exit(if (file.exists(tmp_f)) unlink(tmp_f), add = TRUE)
    data.table::fwrite(df, file = tmp_f, row.names = FALSE, na = "")
    tryCatch(suppressWarnings(Sys.chmod(tmp_f, mode = "0660", use_umask = FALSE)), error = function(e) NULL)
    if (!isTRUE(file.rename(tmp_f, path))) {
        file.copy(tmp_f, path, overwrite = TRUE)
        unlink(tmp_f)
    }
    tryCatch(suppressWarnings(Sys.chmod(path, mode = "0660", use_umask = FALSE)), error = function(e) NULL)
    invisible(path)
}

long_atomic_save_rds <- function(obj, path) {
    if (exists("atomicSaveRDS", mode = "function")) {
        return(atomicSaveRDS(obj, path))
    }
    dir.create(dirname(path), recursive = TRUE, showWarnings = FALSE, mode = "0770")
    tmp_f <- paste0(path, ".tmp.", Sys.getpid(), ".", sample.int(900000L, 1L) + 99999L)
    on.exit(if (file.exists(tmp_f)) unlink(tmp_f), add = TRUE)
    saveRDS(obj, file = tmp_f, compress = FALSE)
    tryCatch(suppressWarnings(Sys.chmod(tmp_f, mode = "0660", use_umask = FALSE)), error = function(e) NULL)
    if (!isTRUE(file.rename(tmp_f, path))) {
        file.copy(tmp_f, path, overwrite = TRUE)
        unlink(tmp_f)
    }
    tryCatch(suppressWarnings(Sys.chmod(path, mode = "0660", use_umask = FALSE)), error = function(e) NULL)
    invisible(path)
}

#' @title Map dataset headers between remapped and original names
long_apply_header_map <- function(dataset, details_str) {
    cur_names <- names(dataset)
    new_names <- cur_names
    alias_keys <- character(0)
    alias_vals <- character(0)

    remap_vec <- character(0)
    orig_vec <- character(0)

    if (!is.null(details_str) && length(details_str) >= 1L &&
        !is.na(details_str[1L]) && nzchar(as.character(details_str[1L]))) {
        fh_raw <- tryCatch(jsonlite::fromJSON(as.character(details_str[1L])), error = function(e) NULL)
        if (!is.null(fh_raw) && !is.null(fh_raw$header) && !is.null(fh_raw$header$formatted)) {
            fh_df <- tryCatch({
                if (is.data.frame(fh_raw$header$formatted)) {
                    fh_raw$header$formatted
                } else {
                    plyr::ldply(fh_raw$header$formatted, data.frame)
                }
            }, error = function(e) NULL)
            if (is.data.frame(fh_df) && all(c("remapped", "original") %in% names(fh_df))) {
                remap_vec <- as.character(fh_df$remapped)
                orig_vec <- trimws(as.character(fh_df$original))
                mi <- match(cur_names, remap_vec)
                has_m <- !is.na(mi) & !is.na(orig_vec[mi]) & nzchar(orig_vec[mi])
                new_names[has_m] <- orig_vec[mi[has_m]]
            }
        }
    }

    empty_m <- is.na(new_names) | !nzchar(trimws(new_names))
    if (any(empty_m)) {
        new_names[empty_m] <- paste0("column_", which(empty_m))
    }
    if (anyDuplicated(new_names)) {
        new_names <- make.unique(new_names, sep = "_")
    }

    add_alias <- function(k_vec, v_vec) {
        ok <- !is.na(k_vec) & nzchar(k_vec) & !is.na(v_vec) & nzchar(v_vec)
        if (!any(ok)) return(invisible(NULL))
        k_ok <- k_vec[ok]
        v_ok <- v_vec[ok]
        keep <- !(k_ok %in% alias_keys)
        if (any(keep)) {
            alias_keys <<- c(alias_keys, k_ok[keep])
            alias_vals <<- c(alias_vals, v_ok[keep])
        }
    }

    # Priority order: exact final display name -> trimmed final -> original raw csv name -> header formatted remapped/original
    add_alias(new_names, new_names)
    add_alias(trimws(new_names), new_names)
    add_alias(cur_names, new_names)
    add_alias(trimws(cur_names), new_names)
    if (length(remap_vec) > 0L) {
        mi <- match(cur_names, remap_vec)
        has_m <- !is.na(mi)
        if (any(has_m)) {
            add_alias(remap_vec[mi[has_m]], new_names[has_m])
            add_alias(trimws(remap_vec[mi[has_m]]), new_names[has_m])
            add_alias(orig_vec[mi[has_m]], new_names[has_m])
        }
        mi_orig <- match(cur_names, orig_vec)
        has_mo <- !is.na(mi_orig)
        if (any(has_mo)) {
            add_alias(remap_vec[mi_orig[has_mo]], new_names[has_mo])
            add_alias(trimws(remap_vec[mi_orig[has_mo]]), new_names[has_mo])
        }
    }

    names(alias_vals) <- alias_keys
    names(dataset) <- new_names
    list(dataset = dataset, alias_map = alias_vals)
}

long_resolve_col <- function(col_name, alias_map, valid_cols) {
    if (is.null(col_name) || length(col_name) == 0L || is.na(col_name[1L])) return(NULL)
    raw_k <- as.character(col_name[1L])
    if (raw_k %in% valid_cols) return(raw_k)
    if (raw_k %in% names(alias_map)) return(unname(alias_map[[raw_k]]))
    trim_k <- trimws(raw_k)
    if (trim_k %in% valid_cols) return(trim_k)
    if (trim_k %in% names(alias_map)) return(unname(alias_map[[trim_k]]))
    NULL
}

long_resolve_cols <- function(col_vec, alias_map, valid_cols) {
    resolved <- character(0)
    missing <- character(0)
    for (cn in col_vec) {
        r <- long_resolve_col(cn, alias_map, valid_cols)
        if (is.null(r)) {
            missing <- c(missing, cn)
        } else if (!(r %in% resolved)) {
            resolved <- c(resolved, r)
        }
    }
    list(resolved = resolved, missing = missing)
}

long_clean_key_vec <- function(v) {
    if (is.factor(v)) v <- as.character(v)
    s <- trimws(as.character(v))
    s[is.na(v) | !nzchar(s) | tolower(s) %in% c("na", "n/a", "nan", "null")] <- NA_character_
    s
}

long_coerce_numeric <- function(v) {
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
    if (all(miss)) {
        return(list(ok = FALSE, values = NULL))
    }
    parsed <- suppressWarnings(as.numeric(chr[!miss]))
    if (any(is.na(parsed) | !is.finite(parsed))) {
        return(list(ok = FALSE, values = NULL))
    }
    out <- rep(NA_real_, length(v))
    out[!miss] <- parsed
    list(ok = TRUE, values = out)
}

long_sort_time_levels <- function(levels_vec) {
    lv <- unique(as.character(levels_vec))
    lv <- lv[!is.na(lv) & nzchar(lv)]
    if (length(lv) <= 1L) return(lv)
    stringr::str_sort(lv, numeric = TRUE)
}

long_extract_numeric_time <- function(levels_vec, slope_time_map = NULL) {
    lvls <- as.character(levels_vec)
    map_vals <- numeric(0)
    if (!is.null(slope_time_map) && length(slope_time_map) > 0L) {
        if (is.character(slope_time_map) && length(slope_time_map) == 1L && grepl("^\\s*\\{", slope_time_map)) {
            slope_time_map <- tryCatch(jsonlite::fromJSON(slope_time_map, simplifyVector = FALSE), error = function(e) NULL)
        }
        if (is.list(slope_time_map) || is.atomic(slope_time_map)) {
            nm <- names(slope_time_map)
            if (!is.null(nm)) {
                vals <- vapply(nm, function(k) {
                    raw_v <- unlist(slope_time_map[[k]], use.names = FALSE)
                    if (length(raw_v) == 0L) return(NA_real_)
                    suppressWarnings(as.numeric(raw_v[1L]))
                }, numeric(1))
                names(vals) <- trimws(as.character(nm))
                map_vals <- vals[is.finite(vals)]
            }
        }
    }

    times <- rep(NA_real_, length(lvls))
    names(times) <- lvls
    unmapped <- character(0)
    used_map <- FALSE

    for (i in seq_along(lvls)) {
        lv <- lvls[i]
        lv_trim <- trimws(lv)
        if (lv %in% names(map_vals)) {
            times[i] <- unname(map_vals[[lv]])
            used_map <- TRUE
            next
        }
        if (lv_trim %in% names(map_vals)) {
            times[i] <- unname(map_vals[[lv_trim]])
            used_map <- TRUE
            next
        }
        m <- regexpr("[-+]?[0-9]*\\.?[0-9]+", lv_trim, perl = TRUE)
        if (m[1L] > 0L) {
            tok <- substr(lv_trim, m[1L], m[1L] + attr(m, "match.length")[1L] - 1L)
            val <- suppressWarnings(as.numeric(tok))
            if (is.finite(val)) {
                times[i] <- val
                next
            }
        }
        unmapped <- c(unmapped, lv)
    }

    list(times = times, unmapped = unmapped, used_map = used_map)
}

long_inspect_levels <- function(dataset, subject_col, time_col) {
    subj <- long_clean_key_vec(dataset[[subject_col]])
    time <- long_clean_key_vec(dataset[[time_col]])
    valid <- !is.na(subj) & !is.na(time)
    subj_v <- subj[valid]
    time_v <- time[valid]

    ordered_lvls <- long_sort_time_levels(time_v)
    counts_list <- stats::setNames(list(), character(0))
    for (lv in ordered_lvls) {
        counts_list[[lv]] <- as.integer(sum(time_v == lv))
    }

    donors <- long_sort_time_levels(subj_v)
    total_donors <- as.integer(length(donors))
    baseline_def <- if (length(ordered_lvls) >= 1L) ordered_lvls[1L] else NULL
    targets_def <- if (length(ordered_lvls) >= 2L) ordered_lvls[-1L] else character(0)

    paired_est <- 0L
    multi_visit <- 0L
    dup_pairs <- 0L
    if (length(subj_v) > 0L) {
        s_idx <- match(subj_v, donors)
        t_idx <- match(time_v, ordered_lvls)
        pair_key <- paste0(s_idx, ":", t_idx)
        ptab <- table(pair_key)
        dup_pairs <- as.integer(sum(ptab > 1L))
        uniq_mask <- !duplicated(pair_key)
        u_s <- s_idx[uniq_mask]
        u_t <- t_idx[uniq_mask]
        tp_per_donor <- tabulate(u_s, nbins = length(donors))
        multi_visit <- as.integer(sum(tp_per_donor >= 2L))
        if (length(ordered_lvls) >= 2L) {
            has_base <- logical(length(donors))
            has_targ <- logical(length(donors))
            has_base[u_s[u_t == 1L]] <- TRUE
            has_targ[u_s[u_t > 1L]] <- TRUE
            paired_est <- as.integer(sum(has_base & has_targ))
        }
    }

    cand_cols <- setdiff(names(dataset), c(subject_col, time_col))
    num_cols <- character(0)
    for (cn in cand_cols) {
        if (isTRUE(long_coerce_numeric(dataset[[cn]])$ok)) {
            num_cols <- c(num_cols, cn)
        }
    }

    list(
        totalRows = as.integer(nrow(dataset)),
        validKeyRows = as.integer(sum(valid)),
        droppedMissingKeyRows = as.integer(sum(!valid)),
        subjectColumn = subject_col,
        timeColumn = time_col,
        timeLevels = long_json_chr(ordered_lvls),
        timeLevelCounts = counts_list,
        suggestedBaseline = baseline_def,
        suggestedTargetLevels = long_json_chr(targets_def),
        totalDonors = total_donors,
        multiVisitDonors = multi_visit,
        pairedEstimate = paired_est,
        duplicatePairs = dup_pairs,
        suggestedNumericColumns = long_json_chr(num_cols)
    )
}

long_collapse_duplicates <- function(subj_v, time_v, donors, levels_ordered, feat_mat, meta_df, agg_method = "mean") {
    s_idx <- match(subj_v, donors)
    t_idx <- match(time_v, levels_ordered)
    pair_key <- paste0(s_idx, ":", t_idx)
    first_pos <- which(!duplicated(pair_key))
    n_unique <- length(first_pos)

    if (n_unique == length(pair_key)) {
        return(list(
            subj = subj_v,
            time = time_v,
            s_idx = s_idx,
            t_idx = t_idx,
            feat_mat = feat_mat,
            meta_df = meta_df,
            duplicatePairsCollapsed = 0L,
            extraRowsCollapsed = 0L
        ))
    }

    out_mat <- feat_mat[first_pos, , drop = FALSE]
    out_meta <- if (!is.null(meta_df) && ncol(meta_df) > 0L) {
        meta_df[first_pos, , drop = FALSE]
    } else {
        data.frame(row.names = seq_len(n_unique))
    }

    key_to_out <- match(pair_key, pair_key[first_pos])
    grp_counts <- tabulate(key_to_out, nbins = n_unique)
    dup_out_ids <- which(grp_counts > 1L)
    dup_row_mask <- key_to_out %in% dup_out_ids
    dup_splits <- split(which(dup_row_mask), key_to_out[dup_row_mask])
    p <- ncol(feat_mat)
    has_matrix_stats <- identical(agg_method, "median") && requireNamespace("matrixStats", quietly = TRUE)

    for (nm_id in names(dup_splits)) {
        oi <- as.integer(nm_id)
        r_idx <- dup_splits[[nm_id]]
        if (p > 0L) {
            sub_m <- feat_mat[r_idx, , drop = FALSE]
            if (identical(agg_method, "mean")) {
                v <- colMeans(sub_m, na.rm = TRUE)
                v[!is.finite(v)] <- NA_real_
                out_mat[oi, ] <- v
            } else if (identical(agg_method, "median")) {
                if (has_matrix_stats) {
                    v <- matrixStats::colMedians(sub_m, na.rm = TRUE)
                } else {
                    v <- apply(sub_m, 2L, function(z) {
                        zf <- z[is.finite(z)]
                        if (length(zf) > 0L) stats::median(zf) else NA_real_
                    })
                }
                v[!is.finite(v)] <- NA_real_
                out_mat[oi, ] <- v
            } else {
                # "first": first finite observation per feature
                v <- rep(NA_real_, p)
                for (rr in seq_len(nrow(sub_m))) {
                    need <- is.na(v) & is.finite(sub_m[rr, ])
                    if (any(need)) v[need] <- sub_m[rr, need]
                    if (!any(is.na(v))) break
                }
                out_mat[oi, ] <- v
            }
        }
        if (ncol(out_meta) > 0L) {
            for (mc in names(out_meta)) {
                vals <- meta_df[[mc]][r_idx]
                vals_clean <- vals[!is.na(vals) & nzchar(trimws(as.character(vals)))]
                out_meta[[mc]][oi] <- if (length(vals_clean) > 0L) vals_clean[1L] else NA_character_
            }
        }
    }

    list(
        subj = subj_v[first_pos],
        time = time_v[first_pos],
        s_idx = s_idx[first_pos],
        t_idx = t_idx[first_pos],
        feat_mat = out_mat,
        meta_df = out_meta,
        duplicatePairsCollapsed = as.integer(length(dup_out_ids)),
        extraRowsCollapsed = as.integer(length(pair_key) - n_unique)
    )
}

long_paired_test_row <- function(feature, baseline_level, target_level, contrast_label, base_vals, targ_vals, delta_vals, is_slope = FALSE) {
    if (isTRUE(is_slope)) {
        d <- delta_vals[is.finite(delta_vals)]
        b_fin <- base_vals[is.finite(base_vals)]
        t_fin <- targ_vals[is.finite(targ_vals)]
    } else {
        keep <- is.finite(base_vals) & is.finite(targ_vals) & is.finite(delta_vals)
        d <- delta_vals[keep]
        b_fin <- base_vals[keep]
        t_fin <- targ_vals[keep]
    }
    n_p <- length(d)
    if (n_p == 0L) {
        return(list(
            feature = feature,
            baselineLevel = baseline_level,
            targetLevel = target_level,
            contrast = contrast_label,
            nPairs = 0L,
            medianBaseline = if (length(b_fin) > 0L) stats::median(b_fin) else NA_real_,
            medianTarget = if (length(t_fin) > 0L) stats::median(t_fin) else NA_real_,
            medianDelta = NA_real_,
            meanDelta = NA_real_,
            sdDelta = NA_real_,
            iqrDelta = NA_real_,
            cohensDz = NA_real_,
            wilcoxP = NA_real_,
            pairedTP = NA_real_
        ))
    }

    med_d <- stats::median(d)
    mean_d <- mean(d)
    sd_d <- if (n_p >= 2L) stats::sd(d) else NA_real_
    iqr_d <- stats::IQR(d)
    dz <- if (n_p >= 2L && is.finite(sd_d) && sd_d > 0) mean_d / sd_d else NA_real_

    wilcox_p <- NA_real_
    t_p <- NA_real_
    if (n_p >= 2L) {
        if (all(d == 0)) {
            wilcox_p <- 1.0
            t_p <- 1.0
        } else {
            wilcox_p <- tryCatch(
                as.numeric(suppressWarnings(stats::wilcox.test(d, mu = 0, paired = FALSE, exact = FALSE))$p.value),
                error = function(e) NA_real_
            )
            if (is.finite(sd_d) && sd_d > 0) {
                t_p <- tryCatch(
                    as.numeric(stats::t.test(d, mu = 0)$p.value),
                    error = function(e) NA_real_
                )
            }
        }
    }

    list(
        feature = feature,
        baselineLevel = baseline_level,
        targetLevel = target_level,
        contrast = contrast_label,
        nPairs = as.integer(n_p),
        medianBaseline = if (length(b_fin) > 0L) stats::median(b_fin) else NA_real_,
        medianTarget = if (length(t_fin) > 0L) stats::median(t_fin) else NA_real_,
        medianDelta = med_d,
        meanDelta = mean_d,
        sdDelta = sd_d,
        iqrDelta = iqr_d,
        cohensDz = dz,
        wilcoxP = wilcox_p,
        pairedTP = t_p
    )
}

long_fit_donor_slopes <- function(level_mats, time_nums, min_timepoints = 3L) {
    k_len <- length(level_mats)
    n_donors <- nrow(level_mats[[1L]])
    p <- ncol(level_mats[[1L]])

    cnt <- matrix(0.0, nrow = n_donors, ncol = p)
    sum_t <- matrix(0.0, nrow = n_donors, ncol = p)
    sum_tt <- matrix(0.0, nrow = n_donors, ncol = p)
    sum_y <- matrix(0.0, nrow = n_donors, ncol = p)
    sum_ty <- matrix(0.0, nrow = n_donors, ncol = p)

    for (k in seq_len(k_len)) {
        mk <- level_mats[[k]]
        fin <- is.finite(mk)
        tk <- time_nums[k]
        mk_zero <- mk
        mk_zero[!fin] <- 0.0
        fin_num <- fin * 1.0
        cnt <- cnt + fin_num
        sum_t <- sum_t + fin_num * tk
        sum_tt <- sum_tt + fin_num * (tk * tk)
        sum_y <- sum_y + mk_zero
        sum_ty <- sum_ty + mk_zero * tk
    }

    denom <- sum_tt - (sum_t * sum_t) / pmax(cnt, 1.0)
    numer <- sum_ty - (sum_t * sum_y) / pmax(cnt, 1.0)
    valid <- (cnt >= as.numeric(min_timepoints)) & is.finite(denom) & (denom > 1e-12)
    slopes <- matrix(NA_real_, nrow = n_donors, ncol = p)
    slopes[valid] <- numer[valid] / denom[valid]
    colnames(slopes) <- colnames(level_mats[[1L]])
    slopes
}

long_resolve_donor_column <- function(col_by_level, primary_levels, fallback_levels, all_levels) {
    n_d <- nrow(col_by_level)
    out <- rep(NA_character_, n_d)
    varying_count <- 0L
    ord_levels <- unique(c(primary_levels, fallback_levels))

    for (i in seq_len(n_d)) {
        all_v <- col_by_level[i, all_levels, drop = TRUE]
        all_clean <- trimws(as.character(all_v))
        all_clean <- all_clean[!is.na(all_clean) & nzchar(all_clean)]
        if (length(unique(all_clean)) > 1L) {
            varying_count <- varying_count + 1L
        }
        picked <- NA_character_
        for (lv in ord_levels) {
            val <- col_by_level[i, lv]
            if (!is.na(val) && nzchar(trimws(as.character(val)))) {
                picked <- trimws(as.character(val))
                break
            }
        }
        out[i] <- picked
    }
    list(values = out, varyingCount = as.integer(varying_count))
}

long_stratified_indices <- function(n_total, max_n, strata = NULL, seed = 1337L) {
    if (n_total <= max_n) return(seq_len(n_total))
    old_seed_exists <- base::exists(".Random.seed", envir = .GlobalEnv, inherits = FALSE)
    old_seed <- if (old_seed_exists) base::get(".Random.seed", envir = .GlobalEnv, inherits = FALSE) else NULL
    on.exit({
        if (old_seed_exists) {
            base::assign(".Random.seed", old_seed, envir = .GlobalEnv)
        } else if (base::exists(".Random.seed", envir = .GlobalEnv, inherits = FALSE)) {
            base::rm(".Random.seed", envir = .GlobalEnv)
        }
    }, add = TRUE)
    set.seed(as.integer(seed))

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
            drop_i <- big[which.max(alloc[big])]
            alloc[drop_i] <- alloc[drop_i] - 1L
        }
    }
    while (sum(alloc) < max_n) {
        room <- which(alloc < counts)
        if (length(room) == 0L) break
        add_i <- room[which.max((counts[room] - alloc[room]) / counts[room])]
        alloc[add_i] <- alloc[add_i] + 1L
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
}

#' @title Core longitudinal delta transformation, paired statistics & trajectory extraction
long_compute_analysis <- function(
    dataset,
    subject_col,
    time_col,
    baseline_level = NULL,
    target_levels = character(0),
    feature_cols = character(0),
    transform_mode = "diff",
    output_layout = "wide_per_donor",
    aggregate_duplicates = "mean",
    outcome_col = NULL,
    carry_meta_cols = character(0),
    pseudocount_mode = "auto_half_min",
    pseudocount_value = 1.0,
    preview_features = character(0),
    max_preview_donors = 250L,
    min_timepoints = 3L,
    slope_time_map = NULL,
    max_features = 500L,
    compute_preview = TRUE,
    rank_by_variance_when_capped = TRUE,
    missing_requested_features = character(0)
) {
    warnings_vec <- character(0)
    if (length(missing_requested_features) > 0L) {
        shown <- utils::head(missing_requested_features, 8L)
        warnings_vec <- c(
            warnings_vec,
            sprintf(
                "Ignored %d requested feature column(s) not found in dataset: %s%s.",
                length(missing_requested_features),
                paste(shown, collapse = ", "),
                if (length(missing_requested_features) > 8L) ", ..." else ""
            )
        )
    }

    if (identical(subject_col, time_col)) {
        stop(long_validation_error("subjectColumn and timeColumn must be distinct columns."))
    }

    total_rows <- as.integer(nrow(dataset))
    subj_raw <- long_clean_key_vec(dataset[[subject_col]])
    time_raw <- long_clean_key_vec(dataset[[time_col]])
    valid_key <- !is.na(subj_raw) & !is.na(time_raw)
    dropped_missing_keys <- sum(!valid_key)
    if (dropped_missing_keys > 0L) {
        warnings_vec <- c(
            warnings_vec,
            sprintf("Excluded %d row(s) with missing subject or timepoint values.", as.integer(dropped_missing_keys))
        )
    }
    if (!any(valid_key)) {
        stop(long_validation_error("No rows remain after excluding missing subject or timepoint entries."))
    }

    subj_v <- subj_raw[valid_key]
    time_v <- time_raw[valid_key]
    time_levels_ordered <- long_sort_time_levels(time_v)
    if (length(time_levels_ordered) < 2L) {
        stop(long_validation_error("At least 2 distinct timepoint levels are required for longitudinal analysis."))
    }

    time_level_counts <- stats::setNames(list(), character(0))
    for (lv in time_levels_ordered) {
        time_level_counts[[lv]] <- as.integer(sum(time_v == lv))
    }

    if (is.null(baseline_level) || !nzchar(baseline_level)) {
        baseline_level <- time_levels_ordered[1L]
    } else if (!(baseline_level %in% time_levels_ordered)) {
        stop(long_validation_error(sprintf("baselineLevel '%s' was not found in timeColumn '%s'.", long_ascii(baseline_level), long_ascii(time_col))))
    }

    if (length(target_levels) == 0L) {
        target_levels <- setdiff(time_levels_ordered, baseline_level)
    } else {
        unknown_t <- setdiff(target_levels, time_levels_ordered)
        if (length(unknown_t) > 0L) {
            warnings_vec <- c(
                warnings_vec,
                sprintf("Ignored unknown target level(s): %s.", paste(long_ascii(unknown_t), collapse = ", "))
            )
        }
        target_levels <- intersect(time_levels_ordered, target_levels)
        if (!identical(transform_mode, "slope") && baseline_level %in% target_levels) {
            warnings_vec <- c(
                warnings_vec,
                sprintf("Removed baselineLevel '%s' from targetLevels.", long_ascii(baseline_level))
            )
            target_levels <- setdiff(target_levels, baseline_level)
        }
    }

    is_slope <- identical(transform_mode, "slope")
    if (is_slope) {
        selected_levels <- intersect(time_levels_ordered, unique(c(baseline_level, target_levels)))
        target_levels <- setdiff(selected_levels, baseline_level)
        if (length(selected_levels) < min_timepoints) {
            stop(long_validation_error(sprintf(
                "Slope mode requires at least %d selected timepoint level(s); found %d.",
                as.integer(min_timepoints),
                as.integer(length(selected_levels))
            )))
        }
        t_info <- long_extract_numeric_time(selected_levels, slope_time_map = slope_time_map)
        if (length(t_info$unmapped) > 0L) {
            stop(long_validation_error(sprintf(
                "Could not extract numeric time for level(s): %s. Supply slopeTimeMap with numeric values for slope mode.",
                paste(long_ascii(t_info$unmapped), collapse = ", ")
            )))
        }
        slope_times <- t_info$times
        if (length(unique(slope_times)) < 2L) {
            stop(long_validation_error("Slope mode requires at least 2 distinct numeric timepoint values."))
        }
        if (anyDuplicated(slope_times)) {
            warnings_vec <- c(warnings_vec, "Multiple timepoint labels mapped to the same numeric time in slope mode.")
        }
        if (identical(output_layout, "long_delta")) {
            warnings_vec <- c(warnings_vec, "Slope mode summarizes one row per donor; outputting per-donor slope rows.")
        }
    } else {
        if (length(target_levels) < 1L) {
            stop(long_validation_error("Select at least one target timepoint distinct from baselineLevel."))
        }
        selected_levels <- intersect(time_levels_ordered, unique(c(baseline_level, target_levels)))
        slope_times <- NULL
    }

    reserved_cols <- unique(c(subject_col, time_col, outcome_col, carry_meta_cols))
    reserved_cols <- reserved_cols[!is.na(reserved_cols) & nzchar(reserved_cols)]

    auto_picked <- length(feature_cols) == 0L
    cand_features <- if (auto_picked) {
        setdiff(names(dataset), reserved_cols)
    } else {
        overlap <- intersect(feature_cols, reserved_cols)
        if (length(overlap) > 0L) {
            warnings_vec <- c(
                warnings_vec,
                sprintf("Excluded metadata/key column(s) from featureColumns: %s.", paste(long_ascii(overlap), collapse = ", "))
            )
        }
        setdiff(feature_cols, reserved_cols)
    }

    coerced_list <- list()
    non_numeric_skipped <- character(0)
    for (cn in cand_features) {
        res_num <- long_coerce_numeric(dataset[[cn]][valid_key])
        if (isTRUE(res_num$ok)) {
            coerced_list[[cn]] <- res_num$values
        } else if (!auto_picked) {
            non_numeric_skipped <- c(non_numeric_skipped, cn)
        }
    }
    if (length(non_numeric_skipped) > 0L) {
        shown <- utils::head(non_numeric_skipped, 8L)
        warnings_vec <- c(
            warnings_vec,
            sprintf(
                "Skipped %d non-numeric or all-missing feature column(s): %s%s.",
                length(non_numeric_skipped),
                paste(long_ascii(shown), collapse = ", "),
                if (length(non_numeric_skipped) > 8L) ", ..." else ""
            )
        )
    }

    feat_names <- names(coerced_list)
    features_input <- as.integer(length(feat_names))
    if (features_input == 0L) {
        stop(long_validation_error("No valid numeric feature columns available for longitudinal transformation."))
    }

    if (length(feat_names) > max_features) {
        if (isTRUE(rank_by_variance_when_capped)) {
            vars <- vapply(coerced_list, function(v) {
                fin <- v[is.finite(v)]
                if (length(fin) >= 2L) stats::var(fin) else -1.0
            }, numeric(1))
            ord <- order(vars, decreasing = TRUE, na.last = TRUE)
            keep_names <- feat_names[ord[seq_len(max_features)]]
            pin <- intersect(preview_features, feat_names)
            pin_missing <- setdiff(pin, keep_names)
            if (length(pin_missing) > 0L) {
                drop_n <- min(length(pin_missing), length(keep_names))
                keep_names <- unique(c(pin_missing, keep_names[seq_len(max_features - drop_n)]))
            }
            coerced_list <- coerced_list[keep_names]
            feat_names <- keep_names
            warnings_vec <- c(
                warnings_vec,
                sprintf("Capped features from %d to top %d by variance for preview.", features_input, as.integer(max_features))
            )
        } else {
            keep_names <- feat_names[seq_len(max_features)]
            coerced_list <- coerced_list[keep_names]
            feat_names <- keep_names
            warnings_vec <- c(
                warnings_vec,
                sprintf("Capped features from %d to first %d columns.", features_input, as.integer(max_features))
            )
        }
    }

    feat_mat_raw <- do.call(cbind, coerced_list)
    storage.mode(feat_mat_raw) <- "double"
    colnames(feat_mat_raw) <- feat_names

    meta_cols <- unique(c(outcome_col, carry_meta_cols))
    meta_cols <- meta_cols[!is.null(meta_cols) & !is.na(meta_cols) & nzchar(meta_cols)]
    meta_raw <- if (length(meta_cols) > 0L) {
        m_list <- lapply(meta_cols, function(mc) long_clean_key_vec(dataset[[mc]][valid_key]))
        names(m_list) <- meta_cols
        as.data.frame(m_list, stringsAsFactors = FALSE, check.names = FALSE)
    } else {
        data.frame(row.names = seq_len(sum(valid_key)))
    }

    all_donors <- long_sort_time_levels(subj_v)
    total_donors <- as.integer(length(all_donors))

    collapsed <- long_collapse_duplicates(
        subj_v = subj_v,
        time_v = time_v,
        donors = all_donors,
        levels_ordered = time_levels_ordered,
        feat_mat = feat_mat_raw,
        meta_df = meta_raw,
        agg_method = aggregate_duplicates
    )
    if (collapsed$duplicatePairsCollapsed > 0L) {
        warnings_vec <- c(
            warnings_vec,
            sprintf(
                "Collapsed %d duplicate (donor, timepoint) pair(s) (%d extra row(s)) using '%s' aggregation.",
                collapsed$duplicatePairsCollapsed,
                collapsed$extraRowsCollapsed,
                aggregate_duplicates
            )
        )
    }

    # Restrict presence accounting to selected_levels
    in_sel <- collapsed$time %in% selected_levels
    c_s <- collapsed$s_idx[in_sel]
    c_t_chr <- collapsed$time[in_sel]
    c_mat <- collapsed$feat_mat[in_sel, , drop = FALSE]
    c_meta <- collapsed$meta_df[in_sel, , drop = FALSE]

    presence <- matrix(FALSE, nrow = total_donors, ncol = length(selected_levels))
    colnames(presence) <- selected_levels
    row_lookup <- matrix(NA_integer_, nrow = total_donors, ncol = length(selected_levels))
    colnames(row_lookup) <- selected_levels
    sel_t_idx <- match(c_t_chr, selected_levels)
    for (r in seq_along(c_s)) {
        presence[c_s[r], sel_t_idx[r]] <- TRUE
        row_lookup[c_s[r], sel_t_idx[r]] <- r
    }

    if (is_slope) {
        tp_counts <- rowSums(presence)
        keep_donor_idx <- which(tp_counts >= min_timepoints)
        dropped_no_baseline <- 0L
        dropped_no_target <- as.integer(sum(tp_counts < min_timepoints))
        if (dropped_no_target > 0L) {
            warnings_vec <- c(
                warnings_vec,
                sprintf(
                    "Excluded %d donor(s) with fewer than %d distinct timepoint(s) for slope estimation.",
                    dropped_no_target,
                    as.integer(min_timepoints)
                )
            )
        }
    } else {
        has_base <- presence[, baseline_level]
        has_any_targ <- rowSums(presence[, target_levels, drop = FALSE]) >= 1L
        keep_donor_idx <- which(has_base & has_any_targ)
        dropped_no_baseline <- as.integer(sum(!has_base))
        dropped_no_target <- as.integer(sum(has_base & !has_any_targ))
        if (dropped_no_baseline > 0L) {
            warnings_vec <- c(
                warnings_vec,
                sprintf(
                    "Excluded %d donor(s) missing baseline timepoint '%s'.",
                    dropped_no_baseline,
                    long_ascii(baseline_level)
                )
            )
        }
        if (dropped_no_target > 0L) {
            warnings_vec <- c(
                warnings_vec,
                sprintf(
                    "Excluded %d donor(s) with baseline '%s' but missing all selected target timepoint(s).",
                    dropped_no_target,
                    long_ascii(baseline_level)
                )
            )
        }
    }

    paired_donors_n <- as.integer(length(keep_donor_idx))
    if (paired_donors_n == 0L) {
        stop(long_validation_error("No paired donors satisfy the selected baseline/target timepoint requirements."))
    }
    paired_donor_ids <- all_donors[keep_donor_idx]
    p_all <- length(feat_names)

    # Slice per-level aligned matrices (paired_donors_n x p_all)
    level_mats <- list()
    for (lv in selected_levels) {
        rl <- row_lookup[keep_donor_idx, lv]
        m <- matrix(NA_real_, nrow = paired_donors_n, ncol = p_all)
        ok_r <- !is.na(rl)
        if (any(ok_r)) {
            m[ok_r, ] <- c_mat[rl[ok_r], , drop = FALSE]
        }
        colnames(m) <- feat_names
        level_mats[[lv]] <- m
    }

    # Build per-metadata-column (paired_donors_n x selected_levels) lookup matrices
    meta_by_level <- list()
    for (mc in meta_cols) {
        mm <- matrix(NA_character_, nrow = paired_donors_n, ncol = length(selected_levels))
        colnames(mm) <- selected_levels
        for (lv in selected_levels) {
            rl <- row_lookup[keep_donor_idx, lv]
            ok_r <- !is.na(rl)
            if (any(ok_r)) {
                mm[ok_r, lv] <- as.character(c_meta[[mc]][rl[ok_r]])
            }
        }
        meta_by_level[[mc]] <- mm
    }

    # Transform features
    pseudocounts_used <- list()
    features_skipped_negative <- 0L
    keep_feat_mask <- rep(TRUE, p_all)
    pct_eps_vec <- rep(1e-6, p_all)
    pct_clamped_any <- FALSE

    if (identical(transform_mode, "log2_fc")) {
        for (j in seq_len(p_all)) {
            vals_j <- unlist(lapply(level_mats, function(m) m[, j]), use.names = FALSE)
            fin <- vals_j[is.finite(vals_j)]
            if (length(fin) == 0L) {
                keep_feat_mask[j] <- FALSE
                next
            }
            if (any(fin < 0)) {
                keep_feat_mask[j] <- FALSE
                features_skipped_negative <- features_skipped_negative + 1L
                next
            }
            if (any(fin == 0)) {
                if (identical(pseudocount_mode, "fixed")) {
                    pc <- pseudocount_value
                } else {
                    pos <- fin[fin > 0]
                    pc <- if (length(pos) > 0L) 0.5 * min(pos) else pseudocount_value
                }
                pseudocounts_used[[feat_names[j]]] <- signif(as.numeric(pc), 6L)
            }
        }
        if (features_skipped_negative > 0L) {
            warnings_vec <- c(
                warnings_vec,
                sprintf(
                    "Skipped %d feature(s) containing negative values in log2_fc mode; use transformMode 'diff' for signed measurements.",
                    as.integer(features_skipped_negative)
                )
            )
        }
        if (!any(keep_feat_mask)) {
            stop(long_validation_error("All selected features were skipped for log2_fc (negative or all-missing values). Use transformMode 'diff' instead."))
        }
    } else if (identical(transform_mode, "pct_change")) {
        base_m <- level_mats[[baseline_level]]
        for (j in seq_len(p_all)) {
            vals_j <- unlist(lapply(level_mats, function(m) m[, j]), use.names = FALSE)
            fin <- vals_j[is.finite(vals_j)]
            nz_abs <- abs(fin[fin != 0])
            pct_eps_vec[j] <- if (length(nz_abs) > 0L) 0.5 * min(nz_abs) else 1e-6
            b_fin <- base_m[, j]
            b_fin <- b_fin[is.finite(b_fin)]
            if (any(abs(b_fin) < pct_eps_vec[j])) {
                pct_clamped_any <- TRUE
            }
        }
        if (pct_clamped_any) {
            warnings_vec <- c(
                warnings_vec,
                "Some baseline values were zero or near-zero in pct_change mode; denominators were clamped via max(|T0|, 0.5 * min_nonzero)."
            )
        }
    }

    kept_idx <- which(keep_feat_mask)
    kept_feats <- feat_names[kept_idx]
    features_transformed <- as.integer(length(kept_feats))
    level_mats <- lapply(level_mats, function(m) m[, kept_idx, drop = FALSE])
    pct_eps_kept <- pct_eps_vec[kept_idx]

    delta_mats <- list()
    slope_mat <- NULL
    if (is_slope) {
        slope_mat <- long_fit_donor_slopes(level_mats, slope_times[selected_levels], min_timepoints = min_timepoints)
    } else {
        base_m <- level_mats[[baseline_level]]
        for (tg in target_levels) {
            targ_m <- level_mats[[tg]]
            if (identical(transform_mode, "diff") || identical(transform_mode, "both_baseline_and_delta")) {
                dm <- targ_m - base_m
            } else if (identical(transform_mode, "log2_fc")) {
                dm <- matrix(NA_real_, nrow = paired_donors_n, ncol = features_transformed)
                for (j in seq_len(features_transformed)) {
                    fn <- kept_feats[j]
                    pc <- if (!is.null(pseudocounts_used[[fn]])) as.numeric(pseudocounts_used[[fn]]) else 0.0
                    dm[, j] <- log2((targ_m[, j] + pc) / (base_m[, j] + pc))
                }
                colnames(dm) <- kept_feats
            } else {
                # pct_change
                denom_m <- sweep(abs(base_m), 2L, pct_eps_kept, FUN = pmax)
                dm <- 100.0 * (targ_m - base_m) / denom_m
            }
            dm[!is.finite(dm)] <- NA_real_
            colnames(dm) <- kept_feats
            delta_mats[[tg]] <- dm
        }
    }

    # Resolve donor-level outcome and carryMetadataColumns
    donor_outcome <- NULL
    if (!is.null(outcome_col) && outcome_col %in% names(meta_by_level)) {
        prim <- if (length(target_levels) > 0L) target_levels else selected_levels
        fall <- setdiff(selected_levels, prim)
        oc_res <- long_resolve_donor_column(meta_by_level[[outcome_col]], prim, fall, selected_levels)
        donor_outcome <- oc_res$values
        if (oc_res$varyingCount > 0L && (identical(output_layout, "wide_per_donor") || is_slope || isTRUE(compute_preview))) {
            warnings_vec <- c(
                warnings_vec,
                sprintf(
                    "Outcome column '%s' varies over time for %d donor(s); assigned first non-NA target timepoint value (fallback baseline) for per-donor alignment.",
                    long_ascii(outcome_col),
                    oc_res$varyingCount
                )
            )
        }
    }

    carry_resolved <- list()
    carry_only <- setdiff(carry_meta_cols, c(subject_col, time_col, outcome_col))
    for (mc in carry_only) {
        if (mc %in% names(meta_by_level)) {
            mc_res <- long_resolve_donor_column(meta_by_level[[mc]], baseline_level, target_levels, selected_levels)
            carry_resolved[[mc]] <- mc_res$values
            if (mc_res$varyingCount > 0L && (identical(output_layout, "wide_per_donor") || is_slope)) {
                warnings_vec <- c(
                    warnings_vec,
                    sprintf(
                        "Carry metadata column '%s' varies over time for %d donor(s); assigned baseline value (fallback first non-NA target) in wide layout.",
                        long_ascii(mc),
                        mc_res$varyingCount
                    )
                )
            }
        }
    }

    pseudocounts_out <- pseudocounts_used
    if (length(pseudocounts_used) > 50L) {
        pseudocounts_out <- pseudocounts_used[seq_len(50L)]
        warnings_vec <- c(
            warnings_vec,
            sprintf(
                "Pseudocounts were applied to %d non-negative feature(s) containing zeros; showing first 50 in pseudocountsUsed.",
                length(pseudocounts_used)
            )
        )
    }

    summary_obj <- list(
        totalRows = total_rows,
        totalDonors = total_donors,
        pairedDonors = paired_donors_n,
        droppedNoBaseline = dropped_no_baseline,
        droppedNoTarget = dropped_no_target,
        duplicatePairsCollapsed = collapsed$duplicatePairsCollapsed,
        featuresInput = features_input,
        featuresTransformed = features_transformed,
        featuresSkippedNegative = as.integer(features_skipped_negative),
        pseudocountsUsed = long_json_map(pseudocounts_out),
        timeLevelCounts = time_level_counts
    )

    if (!isTRUE(compute_preview)) {
        base_tok <- long_clean_token(baseline_level, "base")
        mode_tag <- switch(
            transform_mode,
            diff = "delta",
            log2_fc = "log2fc",
            pct_change = "pct",
            both_baseline_and_delta = "delta",
            slope = "slope"
        )

        out_cols <- list()
        if (is_slope) {
            out_cols[[subject_col]] <- paired_donor_ids
            out_cols[["n_timepoints"]] <- as.integer(rowSums(presence[keep_donor_idx, , drop = FALSE]))
            if (!is.null(outcome_col) && !is.null(donor_outcome)) {
                out_cols[[outcome_col]] <- donor_outcome
            }
            for (mc in names(carry_resolved)) {
                out_cols[[mc]] <- carry_resolved[[mc]]
            }
            for (j in seq_len(features_transformed)) {
                cn <- paste0(kept_feats[j], "__slope")
                v <- slope_mat[, j]
                v[!is.finite(v)] <- NA_real_
                out_cols[[cn]] <- v
            }
        } else if (identical(output_layout, "wide_per_donor")) {
            out_cols[[subject_col]] <- paired_donor_ids
            if (!is.null(outcome_col) && !is.null(donor_outcome)) {
                out_cols[[outcome_col]] <- donor_outcome
            }
            for (mc in names(carry_resolved)) {
                out_cols[[mc]] <- carry_resolved[[mc]]
            }
            if (identical(transform_mode, "both_baseline_and_delta")) {
                base_m <- level_mats[[baseline_level]]
                for (j in seq_len(features_transformed)) {
                    cn_b <- paste0(kept_feats[j], "__base_", base_tok)
                    vb <- base_m[, j]
                    vb[!is.finite(vb)] <- NA_real_
                    out_cols[[cn_b]] <- vb
                }
            }
            for (tg in target_levels) {
                tg_tok <- long_clean_token(tg, "target")
                dm <- delta_mats[[tg]]
                for (j in seq_len(features_transformed)) {
                    cn_d <- paste0(kept_feats[j], "__", mode_tag, "_", tg_tok, "_vs_", base_tok)
                    vd <- dm[, j]
                    vd[!is.finite(vd)] <- NA_real_
                    out_cols[[cn_d]] <- vd
                }
            }
        } else {
            # long_delta: one row per observed (donor, targetLevel) pair
            d_idx_all <- integer(0)
            tg_vec_all <- character(0)
            for (tg in target_levels) {
                has_tg <- which(presence[keep_donor_idx, tg])
                if (length(has_tg) > 0L) {
                    d_idx_all <- c(d_idx_all, has_tg)
                    tg_vec_all <- c(tg_vec_all, rep(tg, length(has_tg)))
                }
            }
            n_out <- length(d_idx_all)
            out_cols[[subject_col]] <- paired_donor_ids[d_idx_all]
            out_cols[["baseline_timepoint"]] <- rep(baseline_level, n_out)
            out_cols[["target_timepoint"]] <- tg_vec_all
            out_cols[["contrast"]] <- paste0(tg_vec_all, "_vs_", baseline_level)
            pick_long_meta <- function(mc) {
                mm <- meta_by_level[[mc]]
                res_v <- rep(NA_character_, n_out)
                for (r in seq_len(n_out)) {
                    di <- d_idx_all[r]
                    tv <- mm[di, tg_vec_all[r]]
                    res_v[r] <- if (!is.na(tv) && nzchar(tv)) tv else mm[di, baseline_level]
                }
                res_v
            }
            if (!is.null(outcome_col) && outcome_col %in% names(meta_by_level)) {
                out_cols[[outcome_col]] <- pick_long_meta(outcome_col)
            }
            for (mc in carry_only) {
                if (mc %in% names(meta_by_level)) {
                    out_cols[[mc]] <- pick_long_meta(mc)
                }
            }
            if (identical(transform_mode, "both_baseline_and_delta")) {
                base_m <- level_mats[[baseline_level]]
                for (j in seq_len(features_transformed)) {
                    vb <- base_m[d_idx_all, j]
                    vb[!is.finite(vb)] <- NA_real_
                    out_cols[[paste0(kept_feats[j], "__base")]] <- vb
                }
            }
            for (j in seq_len(features_transformed)) {
                vd <- rep(NA_real_, n_out)
                for (tg in target_levels) {
                    pos <- which(tg_vec_all == tg)
                    if (length(pos) > 0L) {
                        vd[pos] <- delta_mats[[tg]][d_idx_all[pos], j]
                    }
                }
                vd[!is.finite(vd)] <- NA_real_
                out_cols[[paste0(kept_feats[j], "__", mode_tag)]] <- vd
            }
        }

        raw_cn <- names(out_cols)
        raw_cn <- gsub("[\r\n\t]+", " ", trimws(raw_cn))
        empty_cn <- is.na(raw_cn) | !nzchar(raw_cn)
        if (any(empty_cn)) raw_cn[empty_cn] <- paste0("column_", which(empty_cn))
        raw_cn <- make.unique(raw_cn, sep = "_")
        out_df <- as.data.frame(out_cols, stringsAsFactors = FALSE, check.names = FALSE)
        names(out_df) <- raw_cn

        return(list(
            out_df = out_df,
            summary = summary_obj,
            baselineLevel = baseline_level,
            targetLevels = target_levels,
            timeLevelsOrdered = time_levels_ordered,
            warnings = warnings_vec
        ))
    }

    # Compute paired statistical tests for preview
    raw_stats <- list()
    stat_i <- 0L
    if (is_slope) {
        first_m <- level_mats[[selected_levels[1L]]]
        last_m <- level_mats[[selected_levels[length(selected_levels)]]]
        for (j in seq_len(features_transformed)) {
            stat_i <- stat_i + 1L
            raw_stats[[stat_i]] <- long_paired_test_row(
                feature = kept_feats[j],
                baseline_level = selected_levels[1L],
                target_level = selected_levels[length(selected_levels)],
                contrast_label = "slope_per_unit_time",
                base_vals = first_m[, j],
                targ_vals = last_m[, j],
                delta_vals = slope_mat[, j],
                is_slope = TRUE
            )
        }
    } else {
        base_m <- level_mats[[baseline_level]]
        for (tg in target_levels) {
            targ_m <- level_mats[[tg]]
            dm <- delta_mats[[tg]]
            c_lbl <- paste0(tg, " vs ", baseline_level)
            for (j in seq_len(features_transformed)) {
                stat_i <- stat_i + 1L
                raw_stats[[stat_i]] <- long_paired_test_row(
                    feature = kept_feats[j],
                    baseline_level = baseline_level,
                    target_level = tg,
                    contrast_label = c_lbl,
                    base_vals = base_m[, j],
                    targ_vals = targ_m[, j],
                    delta_vals = dm[, j],
                    is_slope = FALSE
                )
            }
        }
    }

    wp_vec <- vapply(raw_stats, function(r) r$wilcoxP, numeric(1))
    tp_vec <- vapply(raw_stats, function(r) r$pairedTP, numeric(1))
    md_vec <- vapply(raw_stats, function(r) r$medianDelta, numeric(1))

    wq_vec <- rep(NA_real_, length(wp_vec))
    ok_w <- is.finite(wp_vec)
    if (any(ok_w)) wq_vec[ok_w] <- stats::p.adjust(wp_vec[ok_w], method = "BH")

    tq_vec <- rep(NA_real_, length(tp_vec))
    ok_t <- is.finite(tp_vec)
    if (any(ok_t)) tq_vec[ok_t] <- stats::p.adjust(tp_vec[ok_t], method = "BH")

    ord_stats <- order(
        ifelse(is.finite(wq_vec), wq_vec, 2.0),
        ifelse(is.finite(wp_vec), wp_vec, 2.0),
        -ifelse(is.finite(md_vec), abs(md_vec), -1.0)
    )

    feature_stats <- lapply(ord_stats, function(idx) {
        r <- raw_stats[[idx]]
        dir_lbl <- if (!is.finite(r$medianDelta) || r$medianDelta == 0) {
            "flat"
        } else if (r$medianDelta > 0) {
            "up"
        } else {
            "down"
        }
        list(
            feature = r$feature,
            baselineLevel = r$baselineLevel,
            targetLevel = r$targetLevel,
            contrast = r$contrast,
            nPairs = as.integer(r$nPairs),
            medianBaseline = long_safe_num(r$medianBaseline),
            medianTarget = long_safe_num(r$medianTarget),
            medianDelta = long_safe_num(r$medianDelta),
            meanDelta = long_safe_num(r$meanDelta),
            sdDelta = long_safe_num(r$sdDelta),
            iqrDelta = long_safe_num(r$iqrDelta),
            cohensDz = long_safe_num(r$cohensDz, 4L),
            wilcoxP = long_safe_p(r$wilcoxP),
            wilcoxQ = long_safe_p(wq_vec[idx]),
            pairedTP = long_safe_p(r$pairedTP),
            pairedTQ = long_safe_p(tq_vec[idx]),
            direction = dir_lbl
        )
    })

    # Choose up to 6 preview features
    chosen_plot_feats <- intersect(preview_features, kept_feats)
    if (length(chosen_plot_feats) > 0L) {
        chosen_plot_feats <- utils::head(unique(chosen_plot_feats), 6L)
    } else {
        ranked_feats <- unique(vapply(feature_stats, function(r) r$feature, character(1)))
        chosen_plot_feats <- utils::head(ranked_feats, 6L)
    }

    groups_all <- if (!is.null(donor_outcome)) {
        g <- as.character(donor_outcome)
        g[is.na(g) | !nzchar(g)] <- "Missing"
        g
    } else {
        rep("All", paired_donors_n)
    }
    group_levels <- if (!is.null(donor_outcome)) long_sort_time_levels(groups_all) else "All"

    disp_idx <- long_stratified_indices(paired_donors_n, max_preview_donors, strata = groups_all, seed = 1337L)
    if (length(disp_idx) < paired_donors_n) {
        warnings_vec <- c(
            warnings_vec,
            sprintf(
                "Trajectory spaghetti lines subsampled to %d of %d paired donors (group median/IQR summaries use all %d donors).",
                length(disp_idx),
                paired_donors_n,
                paired_donors_n
            )
        )
    }

    trajectories <- lapply(chosen_plot_feats, function(fn) {
        fj <- match(fn, kept_feats)
        val_mat <- matrix(NA_real_, nrow = paired_donors_n, ncol = length(selected_levels))
        for (li in seq_along(selected_levels)) {
            val_mat[, li] <- level_mats[[selected_levels[li]]][, fj]
        }
        donor_entries <- lapply(disp_idx, function(di) {
            list(
                donorId = paired_donor_ids[di],
                group = groups_all[di],
                values = long_json_num_vec(val_mat[di, ], 6L)
            )
        })
        grp_entries <- list()
        gi <- 0L
        for (gl in group_levels) {
            g_rows <- which(groups_all == gl)
            for (li in seq_along(selected_levels)) {
                vals <- val_mat[g_rows, li]
                fin <- vals[is.finite(vals)]
                if (length(fin) > 0L) {
                    qs <- stats::quantile(fin, probs = c(0.25, 0.50, 0.75), names = FALSE, type = 7)
                    med_v <- qs[2L]
                    q25_v <- qs[1L]
                    q75_v <- qs[3L]
                } else {
                    med_v <- NA_real_
                    q25_v <- NA_real_
                    q75_v <- NA_real_
                }
                gi <- gi + 1L
                grp_entries[[gi]] <- list(
                    group = gl,
                    timeLevel = selected_levels[li],
                    n = as.integer(length(fin)),
                    median = long_safe_num(med_v),
                    q25 = long_safe_num(q25_v),
                    q75 = long_safe_num(q75_v)
                )
            }
        }
        list(
            feature = fn,
            timeLevels = long_json_chr(selected_levels),
            donors = donor_entries,
            groupSummary = grp_entries
        )
    })

    list(
        summary = summary_obj,
        timeLevelsOrdered = long_json_chr(time_levels_ordered),
        baselineLevel = baseline_level,
        targetLevels = long_json_chr(target_levels),
        transformMode = transform_mode,
        featureStats = feature_stats,
        trajectories = trajectories,
        warnings = warnings_vec,
        slopeTimeMapUsed = if (is_slope) long_json_map(as.list(slope_times[selected_levels])) else NULL
    )
}

#' @title Build strictly ASCII ggplot2 spaghetti + median/IQR trajectory facet plot
long_render_trajectory_plot <- function(trajectories, baseline_level, transform_mode, outcome_col = NULL, cache_dir = tempdir(), cache_key = "preview") {
    if (is.null(trajectories) || length(trajectories) == 0L) {
        return(list(svg = NULL, png = NULL))
    }

    line_rows <- list()
    sum_rows <- list()
    feat_labels <- character(0)

    for (tr in trajectories) {
        fl_raw <- long_truncate(long_ascii(tr$feature), 30L)
        fl <- fl_raw
        suf <- 2L
        while (fl %in% feat_labels) {
            fl <- paste0(long_truncate(fl_raw, 26L), "_", suf)
            suf <- suf + 1L
        }
        feat_labels <- c(feat_labels, fl)
        lvls_ascii <- long_truncate(long_ascii(as.character(tr$timeLevels)), 18L)
        lvls_ascii <- make.unique(lvls_ascii, sep = "_")

        d_list <- tr$donors
        if (length(d_list) > 0L) {
            k_len <- length(lvls_ascii)
            n_d <- length(d_list)
            d_ids <- character(n_d * k_len)
            d_grp <- character(n_d * k_len)
            d_tp <- integer(n_d * k_len)
            d_val <- numeric(n_d * k_len)
            pos <- 1L
            for (di in seq_len(n_d)) {
                en <- d_list[[di]]
                rng <- pos:(pos + k_len - 1L)
                d_ids[rng] <- paste0("d_", di)
                d_grp[rng] <- long_truncate(long_ascii(en$group), 22L)
                d_tp[rng] <- seq_len(k_len)
                vals <- suppressWarnings(as.numeric(en$values))
                if (length(vals) == k_len) {
                    d_val[rng] <- vals
                } else {
                    d_val[rng] <- NA_real_
                }
                pos <- pos + k_len
            }
            df_l <- data.frame(
                feature = rep(fl, length(d_ids)),
                donor = d_ids,
                group = d_grp,
                tp_idx = d_tp,
                time_label = factor(lvls_ascii[d_tp], levels = lvls_ascii),
                value = d_val,
                stringsAsFactors = FALSE
            )
            df_l <- df_l[is.finite(df_l$value), , drop = FALSE]
            if (nrow(df_l) > 0L) line_rows[[length(line_rows) + 1L]] <- df_l
        }

        s_list <- tr$groupSummary
        if (length(s_list) > 0L) {
            s_grp <- vapply(s_list, function(e) long_truncate(long_ascii(e$group), 22L), character(1))
            s_tp_raw <- vapply(s_list, function(e) as.character(e$timeLevel), character(1))
            s_tp_i <- match(s_tp_raw, as.character(tr$timeLevels))
            s_med <- vapply(s_list, function(e) if (is.null(e$median)) NA_real_ else as.numeric(e$median), numeric(1))
            s_q25 <- vapply(s_list, function(e) if (is.null(e$q25)) NA_real_ else as.numeric(e$q25), numeric(1))
            s_q75 <- vapply(s_list, function(e) if (is.null(e$q75)) NA_real_ else as.numeric(e$q75), numeric(1))
            df_s <- data.frame(
                feature = rep(fl, length(s_list)),
                group = s_grp,
                time_label = factor(lvls_ascii[s_tp_i], levels = lvls_ascii),
                median = s_med,
                q25 = s_q25,
                q75 = s_q75,
                stringsAsFactors = FALSE
            )
            df_s <- df_s[is.finite(df_s$median) & !is.na(df_s$time_label), , drop = FALSE]
            if (nrow(df_s) > 0L) sum_rows[[length(sum_rows) + 1L]] <- df_s
        }
    }

    if (length(line_rows) == 0L && length(sum_rows) == 0L) {
        return(list(svg = NULL, png = NULL))
    }

    lines_df <- if (length(line_rows) > 0L) do.call(rbind, line_rows) else data.frame(feature = character(0), donor = character(0), group = character(0), time_label = character(0), value = numeric(0), stringsAsFactors = FALSE)
    sum_df <- if (length(sum_rows) > 0L) do.call(rbind, sum_rows) else data.frame(feature = character(0), group = character(0), time_label = character(0), median = numeric(0), q25 = numeric(0), q75 = numeric(0), stringsAsFactors = FALSE)

    lines_df$feature <- factor(lines_df$feature, levels = feat_labels)
    sum_df$feature <- factor(sum_df$feature, levels = feat_labels)

    n_feat <- length(feat_labels)
    n_col <- if (n_feat <= 2L) n_feat else if (n_feat <= 4L) 2L else 3L
    n_row <- as.integer(ceiling(n_feat / n_col))

    uniq_groups <- unique(c(as.character(sum_df$group), as.character(lines_df$group)))
    use_grouping <- !is.null(outcome_col) && length(uniq_groups) >= 2L && length(uniq_groups) <= 8L
    palette_okabe <- c("#0072B2", "#D55E00", "#009E73", "#CC79A7", "#E69F00", "#56B4E9", "#334155", "#7F7F7F")

    sub_txt <- sprintf(
        "Baseline: %s | Mode: %s | Bold: median +/- IQR",
        long_truncate(long_ascii(baseline_level), 22L),
        long_ascii(transform_mode)
    )
    if (!is.null(outcome_col) && length(uniq_groups) > 8L) {
        sub_txt <- paste0(sub_txt, " | >8 groups pooled in plot")
    }

    p <- ggplot2::ggplot()
    if (use_grouping) {
        lines_df$group <- factor(lines_df$group, levels = uniq_groups)
        sum_df$group <- factor(sum_df$group, levels = uniq_groups)
        if (nrow(lines_df) > 0L) {
            p <- p + ggplot2::geom_line(
                data = lines_df,
                mapping = ggplot2::aes(x = .data$time_label, y = .data$value, group = .data$donor, color = .data$group),
                alpha = 0.22,
                linewidth = 0.35,
                na.rm = TRUE
            )
        }
        if (nrow(sum_df) > 0L) {
            pd <- ggplot2::position_dodge(width = 0.18)
            p <- p +
                ggplot2::geom_errorbar(
                    data = sum_df,
                    mapping = ggplot2::aes(x = .data$time_label, ymin = .data$q25, ymax = .data$q75, group = .data$group, color = .data$group),
                    width = 0.14,
                    linewidth = 0.65,
                    position = pd,
                    na.rm = TRUE
                ) +
                ggplot2::geom_line(
                    data = sum_df,
                    mapping = ggplot2::aes(x = .data$time_label, y = .data$median, group = .data$group, color = .data$group),
                    linewidth = 1.05,
                    position = pd,
                    na.rm = TRUE
                ) +
                ggplot2::geom_point(
                    data = sum_df,
                    mapping = ggplot2::aes(x = .data$time_label, y = .data$median, group = .data$group, color = .data$group),
                    size = 2.1,
                    position = pd,
                    na.rm = TRUE
                )
        }
        p <- p + ggplot2::scale_color_manual(
            values = stats::setNames(palette_okabe[seq_along(uniq_groups)], uniq_groups),
            name = long_truncate(long_ascii(outcome_col), 24L)
        )
    } else {
        if (nrow(lines_df) > 0L) {
            p <- p + ggplot2::geom_line(
                data = lines_df,
                mapping = ggplot2::aes(x = .data$time_label, y = .data$value, group = .data$donor),
                color = "#94A3B8",
                alpha = 0.32,
                linewidth = 0.35,
                na.rm = TRUE
            )
        }
        # If >8 groups, pool across all donors per facet/timepoint cleanly
        pooled_df <- if (length(uniq_groups) > 1L && nrow(lines_df) > 0L) {
            sp <- split(lines_df, list(lines_df$feature, lines_df$time_label), drop = TRUE)
            do.call(rbind, lapply(sp, function(chunk) {
                qs <- stats::quantile(chunk$value, probs = c(0.25, 0.50, 0.75), names = FALSE, na.rm = TRUE)
                data.frame(
                    feature = chunk$feature[1L],
                    time_label = chunk$time_label[1L],
                    median = qs[2L],
                    q25 = qs[1L],
                    q75 = qs[3L],
                    stringsAsFactors = FALSE
                )
            }))
        } else {
            sum_df
        }
        if (!is.null(pooled_df) && nrow(pooled_df) > 0L) {
            p <- p +
                ggplot2::geom_errorbar(
                    data = pooled_df,
                    mapping = ggplot2::aes(x = .data$time_label, ymin = .data$q25, ymax = .data$q75),
                    color = "#0F4C81",
                    width = 0.14,
                    linewidth = 0.7,
                    na.rm = TRUE
                ) +
                ggplot2::geom_line(
                    data = pooled_df,
                    mapping = ggplot2::aes(x = .data$time_label, y = .data$median, group = 1),
                    color = "#0F4C81",
                    linewidth = 1.1,
                    na.rm = TRUE
                ) +
                ggplot2::geom_point(
                    data = pooled_df,
                    mapping = ggplot2::aes(x = .data$time_label, y = .data$median),
                    color = "#0F4C81",
                    size = 2.2,
                    na.rm = TRUE
                )
        }
    }

    n_lvls_max <- max(vapply(trajectories, function(tr) length(tr$timeLevels), integer(1)))
    x_angle <- if (n_lvls_max >= 5L) 32 else 0
    x_hjust <- if (n_lvls_max >= 5L) 1 else 0.5

    p <- p +
        ggplot2::facet_wrap(~ feature, scales = "free_y", ncol = n_col) +
        ggplot2::labs(
            title = "Paired Longitudinal Trajectories",
            subtitle = sub_txt,
            x = "Timepoint",
            y = "Feature value"
        ) +
        ggplot2::theme_bw(base_size = 10.5) +
        ggplot2::theme(
            plot.background = ggplot2::element_rect(fill = "white", color = NA),
            panel.background = ggplot2::element_rect(fill = "#FAFBFC", color = NA),
            panel.grid.minor = ggplot2::element_blank(),
            panel.grid.major.x = ggplot2::element_blank(),
            strip.background = ggplot2::element_rect(fill = "#EEF2F6", color = "#CBD5E1"),
            strip.text = ggplot2::element_text(face = "bold", size = 9.5, color = "#0F172A"),
            plot.title = ggplot2::element_text(face = "bold", size = 12, color = "#0F172A"),
            plot.subtitle = ggplot2::element_text(size = 9, color = "#475569"),
            axis.text.x = ggplot2::element_text(angle = x_angle, hjust = x_hjust, size = 8.5, color = "#1E293B"),
            axis.text.y = ggplot2::element_text(size = 8.5, color = "#1E293B"),
            legend.position = if (use_grouping) "bottom" else "none",
            legend.title = ggplot2::element_text(face = "bold", size = 9),
            legend.text = ggplot2::element_text(size = 8.5),
            plot.margin = ggplot2::margin(10, 12, 10, 10)
        )

    w <- max(5.2, min(11.5, n_col * 3.6 + 0.6))
    h <- max(3.6, min(8.2, n_row * 3.0 + if (use_grouping) 1.3 else 0.9))

    dir.create(cache_dir, recursive = TRUE, showWarnings = FALSE, mode = "0770")
    safe_key <- long_clean_token(cache_key, "preview", 64L)
    svg_path <- file.path(cache_dir, paste0("long_traj_", safe_key, "_", Sys.getpid(), ".svg"))
    tmp_svg <- paste0(svg_path, ".tmp.", sample.int(900000L, 1L) + 99999L)
    png_path <- sub("\\.svg$", ".png", svg_path)
    dev_open <- FALSE

    on.exit({
        if (dev_open && grDevices::dev.cur() > 1L) try(grDevices::dev.off(), silent = TRUE)
        for (fp in c(tmp_svg, svg_path, png_path)) {
            if (file.exists(fp)) try(unlink(fp), silent = TRUE)
        }
    }, add = TRUE)

    tryCatch({
        pandora_open_svg(tmp_svg, width = w, height = h, pointsize = 11, family = "sans", bg = "white")
        dev_open <- TRUE
        suppressWarnings(print(p))
        grDevices::dev.off()
        dev_open <- FALSE
        if (!isTRUE(file.rename(tmp_svg, svg_path))) {
            file.copy(tmp_svg, svg_path, overwrite = TRUE)
            unlink(tmp_svg)
        }
        svg_b64 <- if (exists("optimizeSVGFile", mode = "function")) {
            val <- optimizeSVGFile(svg_path)
            if (isFALSE(val)) NULL else as.character(val)
        } else {
            raw_svg <- readBin(svg_path, "raw", n = file.info(svg_path)$size)
            enc <- as.character(RCurl::base64Encode(raw_svg, "txt"))
            attributes(enc) <- NULL
            enc
        }
        png_b64 <- if (exists("convertSVGtoPNG", mode = "function")) {
            convertSVGtoPNG(svg_path, dpi = 150)
        } else {
            rsvg_bin <- Sys.which("rsvg-convert")
            if (nzchar(rsvg_bin)) {
                status <- suppressWarnings(system2(rsvg_bin, c("-d", "150", "-p", "150", "-f", "png", "-o", png_path, svg_path), stdout = FALSE, stderr = FALSE))
                if (identical(as.integer(status), 0L) && file.exists(png_path) && file.info(png_path)$size > 0) {
                    raw_png <- readBin(png_path, "raw", n = file.info(png_path)$size)
                    enc_p <- as.character(RCurl::base64Encode(raw_png, "txt"))
                    attributes(enc_p) <- NULL
                    enc_p
                } else {
                    NULL
                }
            } else {
                NULL
            }
        }
        list(
            svg = if (!is.null(svg_b64) && nzchar(svg_b64)) svg_b64 else NULL,
            png = if (!is.null(png_b64) && nzchar(png_b64)) as.character(png_b64) else NULL
        )
    }, error = function(e) {
        warning(paste0("==> WARNING: Failed to render longitudinal trajectory plot: ", conditionMessage(e)))
        list(svg = NULL, png = NULL)
    })
}
