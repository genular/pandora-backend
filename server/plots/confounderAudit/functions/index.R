# Point 2C: Confounder & Clinical Covariate Independence Auditor - Core Helpers & Engine

`%||%` <- function(a, b) if (is.null(a)) b else a

conf_stop_http <- function(status, message) {
    cond <- structure(
        list(message = as.character(message)[1L], call = NULL, http_status = as.integer(status)[1L]),
        class = c("conf_http_error", "error", "condition")
    )
    stop(cond)
}

conf_strip_paths <- function(msg) {
    txt <- as.character(msg %||% "Unexpected error.")[1L]
    if (is.na(txt) || !nzchar(txt)) return("Unexpected error.")
    txt <- gsub("[A-Za-z]:\\\\[^\\s'\"()]+", "[redacted-path]", txt, perl = TRUE)
    txt <- gsub("(?<=^|[\\s'\"(=:,])/(?:[A-Za-z0-9_.+-]+/)+[A-Za-z0-9_.+-]*", "[redacted-path]", txt, perl = TRUE)
    trimws(txt)
}

conf_round_scalar <- function(x, digits = 6L) {
    v <- suppressWarnings(as.numeric(x)[1L])
    if (length(v) == 0L || is.na(v) || !is.finite(v)) return(NULL)
    round(v, as.integer(digits))
}

conf_round_num <- function(x, digits = 6L) {
    v <- suppressWarnings(as.numeric(x))
    v[!is.finite(v)] <- NA_real_
    round(v, as.integer(digits))
}

conf_fmt_p <- function(p) {
    v <- suppressWarnings(as.numeric(p)[1L])
    if (length(v) == 0L || is.na(v) || !is.finite(v)) return("NA")
    if (v < 0.0001) return("<0.0001")
    sprintf("%.4f", v)
}

conf_atomic_write_csv <- function(df, path) {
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

conf_atomic_save_rds <- function(obj, path) {
    if (exists("atomicSaveRDS", mode = "function")) {
        return(atomicSaveRDS(obj, path))
    }
    dir.create(dirname(path), recursive = TRUE, showWarnings = FALSE, mode = "0770")
    tmp <- paste0(path, ".tmp.", Sys.getpid(), ".", sample.int(1e6, 1L))
    on.exit(if (file.exists(tmp)) unlink(tmp), add = TRUE)
    saveRDS(obj, file = tmp, compress = FALSE)
    file.rename(tmp, path)
}

conf_save_ggplot_pair <- function(p, prefix, cache_key, cache_dir, w = 9.5, h = 5.6) {
    pair <- if (exists("perm_save_ggplot_pair", mode = "function")) {
        perm_save_ggplot_pair(p, prefix = prefix, cache_key = cache_key, cache_dir = cache_dir, w = w, h = h)
    } else {
        p_svg <- pandora_alloc_atomic_svg(cache_dir, cache_key, prefix = paste0(prefix, "_"))
        pandora_open_svg(p_svg$tmp_svg, width = w, height = h, pointsize = 11, family = "Arial", bg = "white")
        dev_open <- TRUE
        on.exit({
            if (dev_open && grDevices::dev.cur() > 1L) try(grDevices::dev.off(), silent = TRUE)
            if (file.exists(p_svg$tmp_svg)) unlink(p_svg$tmp_svg)
            if (file.exists(p_svg$tmp_png)) unlink(p_svg$tmp_png)
        }, add = TRUE)
        suppressWarnings(print(p))
        grDevices::dev.off()
        dev_open <- FALSE
        comm <- pandora_commit_atomic_svg(p_svg, convert_png = TRUE, return_b64 = FALSE)
        ref <- if (is.list(comm$asset_ref)) comm$asset_ref else NULL
        list(
            svg = ref,
            png = ref,
            asset = ref,
            svgHash = if (is.list(ref)) ref$svgHash else NULL,
            pngHash = if (is.list(ref)) ref$pngHash else NULL,
            svgPath = comm$final_svg
        )
    }
    ref <- if (is.list(pair$asset)) pair$asset else if (is.list(pair$svg)) pair$svg else if (is.list(pair$png)) pair$png else NULL
    svg_hash <- if (is.list(ref) && is.character(ref$svgHash) && nzchar(ref$svgHash)) {
        ref$svgHash
    } else if (!is.null(pair$svgHash) && is.character(pair$svgHash) && nzchar(pair$svgHash)) {
        pair$svgHash
    } else {
        NULL
    }
    png_hash <- if (is.list(ref) && is.character(ref$pngHash) && nzchar(ref$pngHash)) {
        ref$pngHash
    } else if (!is.null(pair$pngHash) && is.character(pair$pngHash) && nzchar(pair$pngHash)) {
        pair$pngHash
    } else {
        NULL
    }
    svg_path <- if (!is.null(pair$svgPath) && is.character(pair$svgPath) && nzchar(pair$svgPath) && file.exists(pair$svgPath)) {
        pair$svgPath
    } else if (!is.null(svg_hash)) {
        cand <- file.path(cache_dir, paste0(svg_hash, ".svg"))
        if (file.exists(cand)) cand else NULL
    } else {
        NULL
    }
    list(
        svgHash = svg_hash,
        pngHash = png_hash,
        svgPath = svg_path,
        asset = ref,
        svg = ref,
        png = ref,
        pngDataUri = NULL
    )
}

conf_read_csv_safe <- function(path) {
    if (is.null(path) || isFALSE(path) || is.na(path) || !nzchar(as.character(path)[1L]) || !file.exists(path)) {
        return(NULL)
    }
    df <- tryCatch({
        if (exists("loadDataFromFileSystem", mode = "function")) {
            loadDataFromFileSystem(path, retype = FALSE)
        } else {
            data.table::fread(path, data.table = FALSE, check.names = FALSE, colClasses = "character")
        }
    }, error = function(e) {
        tryCatch(
            data.table::fread(path, data.table = FALSE, check.names = FALSE),
            error = function(e2) NULL
        )
    })
    if (is.null(df) || !is.data.frame(df)) return(NULL)
    as.data.frame(df, stringsAsFactors = FALSE, check.names = FALSE)
}

conf_clean_chr_vec <- function(x) {
    v <- trimws(as.character(x))
    v[is.na(x) | !nzchar(v) | v %in% c("NA", "NaN", "nan", "null", "NULL", "None", "N/A", "n/a", ".")] <- NA_character_
    v
}

conf_as_df_header <- function(fmt_hdr) {
    if (is.null(fmt_hdr)) return(NULL)
    if (is.data.frame(fmt_hdr)) return(as.data.frame(fmt_hdr, stringsAsFactors = FALSE))
    if (is.list(fmt_hdr) && length(fmt_hdr) > 0L) {
        dt_res <- tryCatch(
            as.data.frame(data.table::rbindlist(fmt_hdr, fill = TRUE), stringsAsFactors = FALSE),
            error = function(e) NULL
        )
        if (is.data.frame(dt_res) && nrow(dt_res) > 0L && all(c("remapped", "original") %in% names(dt_res))) {
            return(dt_res)
        }
        rows <- lapply(fmt_hdr, function(el) {
            if (!is.list(el)) return(NULL)
            rem <- as.character(el$remapped %||% "")[1L]
            ori <- as.character(el$original %||% rem)[1L]
            if (!nzchar(rem)) return(NULL)
            list(remapped = rem, original = ori)
        })
        rows <- Filter(Negate(is.null), rows)
        if (length(rows) > 0L) {
            return(as.data.frame(data.table::rbindlist(rows, fill = TRUE), stringsAsFactors = FALSE))
        }
    }
    NULL
}

conf_decode_header_map <- function(details_raw, file_path = NULL) {
    empty_map <- character(0)
    hdr_df <- if (exists("pandora_load_file_header", mode = "function")) {
        tryCatch(pandora_load_file_header(details_raw, file_path = file_path), error = function(e) NULL)
    } else {
        if (is.null(details_raw) || length(details_raw) == 0L || is.na(details_raw[1L])) return(empty_map)
        parsed <- if (is.character(details_raw)) {
            if (!nzchar(trimws(details_raw[1L]))) return(empty_map)
            tryCatch(jsonlite::fromJSON(details_raw[1L], simplifyVector = TRUE), error = function(e) NULL)
        } else if (is.list(details_raw)) {
            details_raw
        } else {
            NULL
        }
        if (!is.list(parsed) || !is.list(parsed$header) || is.null(parsed$header$formatted)) return(empty_map)
        conf_as_df_header(parsed$header$formatted)
    }
    if (is.null(hdr_df) || !is.data.frame(hdr_df) || !all(c("remapped", "original") %in% names(hdr_df)) || nrow(hdr_df) == 0L) return(empty_map)
    rem <- trimws(as.character(hdr_df$remapped))
    ori <- trimws(as.character(hdr_df$original))
    keep <- !is.na(rem) & nzchar(rem)
    rem <- rem[keep]
    ori <- ori[keep]
    ori[is.na(ori) | !nzchar(ori)] <- rem[is.na(ori) | !nzchar(ori)]
    dedup <- !duplicated(rem)
    stats::setNames(ori[dedup], rem[dedup])
}

conf_expand_subjects <- function(subjects_raw, orig_df) {
    n_orig <- nrow(orig_df)
    if (n_orig < 1L) return(NULL)
    if (is.null(subjects_raw) || length(subjects_raw) == 0L) {
        return(seq_len(n_orig))
    }
    flat <- unlist(subjects_raw, use.names = FALSE)
    if (length(flat) == 0L) return(seq_len(n_orig))
    if (is.numeric(flat) || is.integer(flat)) {
        idx <- suppressWarnings(as.integer(flat))
        if (any(is.na(idx)) || any(idx < 1L | idx > n_orig)) return(NULL)
        return(idx)
    }
    toks <- trimws(as.character(flat))
    toks <- toks[!is.na(toks) & nzchar(toks)]
    if (length(toks) == 0L) return(seq_len(n_orig))
    if (length(toks) == 1L && grepl("[,;\\s]", toks[1L])) {
        toks <- unlist(strsplit(toks[1L], "[,;\\s]+"), use.names = FALSE)
        toks <- toks[nzchar(toks)]
    }
    out_idx <- integer(0)
    all_parsed <- TRUE
    for (tk in toks) {
        if (grepl("^[0-9]+\\s*[-:]\\s*[0-9]+$", tk)) {
            parts <- suppressWarnings(as.integer(trimws(unlist(strsplit(tk, "[-:]"), use.names = FALSE))))
            if (length(parts) == 2L && all(!is.na(parts)) && parts[1L] >= 1L && parts[2L] >= 1L &&
                parts[1L] <= n_orig && parts[2L] <= n_orig && abs(parts[2L] - parts[1L]) <= n_orig) {
                out_idx <- c(out_idx, seq.int(parts[1L], parts[2L]))
            } else {
                all_parsed <- FALSE
                break
            }
        } else if (grepl("^[0-9]+$", tk)) {
            val <- suppressWarnings(as.integer(tk))
            if (!is.na(val) && val >= 1L && val <= n_orig) {
                out_idx <- c(out_idx, val)
            } else {
                all_parsed <- FALSE
                break
            }
        } else {
            all_parsed <- FALSE
            break
        }
    }
    if (isTRUE(all_parsed) && length(out_idx) > 0L) {
        return(out_idx)
    }
    rn <- rownames(orig_df)
    if (!is.null(rn) && all(toks %in% rn)) {
        return(match(toks, rn))
    }
    NULL
}

conf_verify_replay <- function(te_rep, test_df, outcome_col, predictor_cols, outcome_mode, tol = 1e-5) {
    if (is.null(te_rep) || is.null(test_df) || !is.data.frame(te_rep) || !is.data.frame(test_df)) return(FALSE)
    if (nrow(te_rep) != nrow(test_df) || nrow(test_df) < 1L) return(FALSE)
    if (!(outcome_col %in% names(te_rep)) || !(outcome_col %in% names(test_df))) return(FALSE)

    # Strict outcome verification
    if (outcome_mode %in% c("regression", "survival")) {
        o1 <- suppressWarnings(as.numeric(as.character(te_rep[[outcome_col]])))
        o2 <- suppressWarnings(as.numeric(as.character(test_df[[outcome_col]])))
        if (!identical(is.na(o1), is.na(o2))) return(FALSE)
        ok_o <- !is.na(o1)
        if (any(ok_o) && any(!is.finite(o1[ok_o]) | !is.finite(o2[ok_o]) | abs(o1[ok_o] - o2[ok_o]) > tol)) {
            return(FALSE)
        }
    } else {
        o1 <- as.character(te_rep[[outcome_col]])
        o2 <- as.character(test_df[[outcome_col]])
        if (!identical(is.na(o1), is.na(o2))) return(FALSE)
        ok_o <- !is.na(o1)
        if (any(ok_o) && !identical(o1[ok_o], o2[ok_o])) return(FALSE)
    }

    # Strict row-by-row numeric equality on all shared numeric predictors
    shared_p <- intersect(as.character(predictor_cols), intersect(names(te_rep), names(test_df)))
    checked <- 0L
    for (col in shared_p) {
        ref_raw <- test_df[[col]]
        rep_raw <- te_rep[[col]]
        ref_num <- if (is.numeric(ref_raw)) as.numeric(ref_raw) else suppressWarnings(as.numeric(as.character(ref_raw)))
        if (!is.numeric(ref_raw)) {
            ref_chr <- conf_clean_chr_vec(ref_raw)
            if (sum(!is.na(ref_chr)) == 0L) next
            if (sum(is.finite(ref_num)) < sum(!is.na(ref_chr))) next
        }
        rep_num <- if (is.numeric(rep_raw)) as.numeric(rep_raw) else suppressWarnings(as.numeric(as.character(rep_raw)))
        if (!identical(is.na(rep_num), is.na(ref_num))) return(FALSE)
        ok_v <- !is.na(ref_num)
        if (any(ok_v)) {
            if (any(!is.finite(rep_num[ok_v]) | !is.finite(ref_num[ok_v]) | abs(rep_num[ok_v] - ref_num[ok_v]) > tol)) {
                return(FALSE)
            }
        }
        checked <- checked + 1L
    }
    checked >= 1L
}

conf_normalize_binary_event <- function(x) {
    s_raw <- suppressWarnings(as.numeric(as.character(x)))
    s_fin <- s_raw[is.finite(s_raw)]
    if (length(s_fin) > 0L && all(s_fin %in% c(1, 2)) && !any(s_fin == 0)) {
        out <- as.integer(s_raw - 1L)
    } else if (length(s_fin) > 0L && all(s_fin %in% c(0, 1))) {
        out <- as.integer(s_raw)
    } else {
        out <- rep(NA_integer_, length(x))
        xc <- tolower(conf_clean_chr_vec(x))
        out[xc %in% c("1", "true", "yes", "event", "dead", "deceased", "positive")] <- 1L
        out[xc %in% c("0", "false", "no", "censored", "alive", "negative")] <- 0L
        num_pos <- is.na(out) & is.finite(s_raw)
        out[num_pos] <- as.integer(ifelse(s_raw[num_pos] > 0, 1L, 0L))
    }
    out[!(out %in% c(0L, 1L))] <- NA_integer_
    out
}

conf_build_col_meta <- function(col_keys, label_map) {
    raw_labels <- vapply(col_keys, function(k) {
        if (!is.null(label_map) && k %in% names(label_map)) {
            val <- trimws(as.character(label_map[[k]])[1L])
            if (!is.na(val) && nzchar(val)) return(val)
        }
        as.character(k)
    }, character(1))
    uniq_labels <- make.unique(raw_labels, sep = "_")
    data.frame(key = as.character(col_keys), label = as.character(uniq_labels), stringsAsFactors = FALSE)
}

conf_resolve_holdout_data <- function(model_id, resample_id_hint = NULL, positive_class = NULL, req_uid) {
    model_id <- suppressWarnings(as.integer(model_id)[1L])
    if (is.na(model_id) || model_id <= 0L) {
        conf_stop_http(400L, "A valid positive modelID is required for holdout audit.")
    }

    m_details <- tryCatch(db.apps.getModelsDetailsData(model_id), error = function(e) NULL)
    if (is.null(m_details) || !is.data.frame(m_details) || nrow(m_details) == 0L) {
        conf_stop_http(404L, "Selected model was not found.")
    }

    meta_sql <- DBI::sqlInterpolate(
        databasePool,
        "SELECT m.id AS modelID, m.drid AS drid, dq.id AS dqid, dq.ufid AS queue_ufid,
                dr.data_source AS data_source, dr.parent_resample_id AS parent_resample_id,
                dr.problemType AS problemType, dr.selectedOptions AS resampleOptions,
                dq.selectedOptions AS queueOptions,
                uf_orig.file_path AS origFilePath, uf_orig.details AS origFileDetails
         FROM models m
         INNER JOIN dataset_resamples dr ON dr.id = m.drid
         INNER JOIN dataset_queue dq ON dq.id = dr.dqid
         LEFT JOIN users_files uf_orig ON uf_orig.id = dq.ufid AND uf_orig.uid = dq.uid
         WHERE m.id = ?mid AND dq.uid = ?uid
         LIMIT 1;",
        mid = model_id,
        uid = as.integer(req_uid)
    )
    meta_df <- tryCatch(DBI::dbGetQuery(databasePool, meta_sql), error = function(e) NULL)
    if (is.null(meta_df) || !is.data.frame(meta_df) || nrow(meta_df) == 0L) {
        conf_stop_http(404L, "Model metadata was not found for your account.")
    }

    eff_resample_id <- suppressWarnings(as.integer(meta_df$drid[1L]))
    if (!is.null(resample_id_hint) && !is.na(resample_id_hint) && as.integer(resample_id_hint) > 0L) {
        hint_id <- as.integer(resample_id_hint)
        if (hint_id != eff_resample_id) {
            child_chk <- tryCatch(suppressWarnings(as.integer(db.apps.getChildForResample(hint_id))), error = function(e) NA_integer_)
            if (is.na(child_chk) || child_chk != eff_resample_id) {
                conf_stop_http(400L, "The specified modelID does not belong to the specified resampleID.")
            }
        }
    }

    model_remote <- m_details$remotePathMain[1L]
    model_path <- downloadDataset(model_remote)
    if (isFALSE(model_path) || is.na(model_path) || !file.exists(model_path)) {
        conf_stop_http(404L, "Unable to locate trained model artifact.")
    }
    pandoraData <- loadRObject(model_path, FALSE)
    if (is.null(pandoraData) || !is.list(pandoraData) || is.null(pandoraData$info$data$testing)) {
        conf_stop_http(422L, "Trained model object is missing holdout testing data.")
    }

    fs_list <- tryCatch(db.apps.getFeatureSetData(eff_resample_id), error = function(e) NULL)
    rd <- if (is.list(fs_list) && length(fs_list) >= 1L) fs_list[[1L]] else list()

    data_source <- suppressWarnings(as.integer(meta_df$data_source[1L] %||% rd$dataSource %||% 1L)[1L])
    is_permuted_null <- identical(data_source, 3L)
    model_internal <- as.character(m_details$modelInternalID[1L] %||% pandoraData$training$raw$data$method %||% paste0("Model_", model_id))[1L]

    pt_int <- suppressWarnings(as.integer(rd$problemType %||% meta_df$problemType[1L])[1L])
    mode_str <- tolower(trimws(as.character(
        pandoraData$info$outcomeMode %||% rd$outcomeMode %||% ""
    )[1L]))
    if (!(mode_str %in% c("classification", "regression", "survival"))) {
        if (isTRUE(pandoraData$training$raw$data$isSurvival) || !is.null(pandoraData$predictions$survival) || (!is.na(pt_int) && pt_int == 4L)) {
            mode_str <- "survival"
        } else if (identical(tolower(as.character(pandoraData$training$raw$data$modelType %||% "")), "regression") || (!is.na(pt_int) && pt_int == 2L)) {
            mode_str <- "regression"
        } else {
            mode_str <- "classification"
        }
    }

    test_df <- as.data.frame(pandoraData$info$data$testing, stringsAsFactors = FALSE, check.names = FALSE)
    n_test <- nrow(test_df)
    if (n_test < 2L) {
        conf_stop_http(422L, "Holdout test partition has fewer than 2 rows.")
    }

    outcome_col <- as.character(pandoraData$info$outcome %||% rd$outcome$remapped[1L] %||% "")[1L]
    if (!nzchar(outcome_col) || !(outcome_col %in% names(test_df))) {
        conf_stop_http(422L, "Outcome column could not be located in the holdout test partition.")
    }

    time_col <- as.character(
        pandoraData$info$survivalMeta$timeCol %||% rd$survivalTime %||% rd$survivalTimeColumn %||% ""
    )[1L]
    group_col <- as.character(rd$groupColumn %||% pandoraData$info$groupColumn %||% "")[1L]

    q_opts <- tryCatch(jsonlite::fromJSON(as.character(meta_df$queueOptions[1L]), simplifyVector = TRUE), error = function(e) list())
    r_opts <- tryCatch(jsonlite::fromJSON(as.character(meta_df$resampleOptions[1L]), simplifyVector = TRUE), error = function(e) list())
    batch_col <- ""
    if (is.list(q_opts$batchColumn) && !is.null(q_opts$batchColumn$remapped)) {
        batch_col <- as.character(q_opts$batchColumn$remapped)[1L]
    } else if (is.character(q_opts$batchColumn) && length(q_opts$batchColumn) >= 1L) {
        batch_col <- as.character(q_opts$batchColumn)[1L]
    }

    # Build remapped -> original label map
    orig_fp <- if ("origFilePath" %in% names(meta_df) && !is.na(meta_df$origFilePath[1L])) as.character(meta_df$origFilePath[1L]) else NULL
    orig_hdr_map <- conf_decode_header_map(meta_df$origFileDetails[1L], file_path = orig_fp)
    label_map <- orig_hdr_map
    add_df_map <- function(df_m) {
        if (is.data.frame(df_m) && all(c("remapped", "original") %in% names(df_m))) {
            for (ri in seq_len(nrow(df_m))) {
                rk <- trimws(as.character(df_m$remapped[ri]))
                ov <- trimws(as.character(df_m$original[ri]))
                if (!is.na(rk) && nzchar(rk) && !is.na(ov) && nzchar(ov)) {
                    label_map[[rk]] <<- ov
                }
            }
        }
    }
    add_df_map(rd$features)
    add_df_map(rd$classes)
    add_df_map(rd$outcome)
    if (nzchar(time_col) && !is.null(pandoraData$info$survivalMeta$timeOriginal)) {
        to <- trimws(as.character(pandoraData$info$survivalMeta$timeOriginal)[1L])
        if (nzchar(to)) label_map[[time_col]] <- to
    }

    outcome_display <- if (outcome_col %in% names(label_map)) label_map[[outcome_col]] else outcome_col
    time_display <- if (nzchar(time_col) && time_col %in% names(label_map)) label_map[[time_col]] else time_col

    # Identify predictor columns
    aux_cols <- unique(c(outcome_col, time_col, group_col, batch_col))
    aux_cols <- aux_cols[nzchar(aux_cols)]
    predictor_keys <- if (is.data.frame(rd$features) && "remapped" %in% names(rd$features)) {
        as.character(rd$features$remapped)
    } else if (!is.null(pandoraData$training$raw$data$coefnames)) {
        intersect(as.character(pandoraData$training$raw$data$coefnames), names(test_df))
    } else {
        setdiff(names(test_df), aux_cols)
    }
    predictor_keys <- unique(setdiff(predictor_keys, aux_cols))
    if (!is.null(pandoraData$info$data$training) && is.data.frame(pandoraData$info$data$training)) {
        tr_preds <- setdiff(names(pandoraData$info$data$training), aux_cols)
        if (length(predictor_keys) == 0L) predictor_keys <- tr_preds
    }

    # Load remotePathTest CSV (row-aligned with pandoraData$info$data$testing)
    part_test_df <- NULL
    if (!is.null(rd$remotePathTest) && length(rd$remotePathTest) >= 1L && !is.na(rd$remotePathTest[1L]) && nzchar(trimws(as.character(rd$remotePathTest[1L])))) {
        p_te <- downloadDataset(rd$remotePathTest[1L])
        tmp_te <- conf_read_csv_safe(p_te)
        if (!is.null(tmp_te) && nrow(tmp_te) == n_test) {
            names(tmp_te) <- make.unique(names(tmp_te), sep = "_")
            part_test_df <- tmp_te
        }
    }

    # Load original uploaded CSV from dataset_queue.ufid
    orig_df <- NULL
    orig_fp_remote <- meta_df$origFilePath[1L]
    if (!is.null(orig_fp_remote) && !is.na(orig_fp_remote) && nzchar(trimws(as.character(orig_fp_remote)))) {
        p_orig <- downloadDataset(orig_fp_remote)
        tmp_orig <- conf_read_csv_safe(p_orig)
        if (!is.null(tmp_orig) && nrow(tmp_orig) >= n_test) {
            # If CSV header uses original names instead of remapped keys, align names to remapped keys
            if (!(outcome_col %in% names(tmp_orig)) && length(orig_hdr_map) > 0L) {
                inv_idx <- match(names(tmp_orig), unname(orig_hdr_map))
                if (sum(!is.na(inv_idx)) > 0L && (outcome_col %in% names(orig_hdr_map)[inv_idx[!is.na(inv_idx)]])) {
                    rn_new <- names(tmp_orig)
                    rn_new[!is.na(inv_idx)] <- names(orig_hdr_map)[inv_idx[!is.na(inv_idx)]]
                    names(tmp_orig) <- make.unique(rn_new, sep = "_")
                } else {
                    names(tmp_orig) <- make.unique(names(tmp_orig), sep = "_")
                }
            } else {
                names(tmp_orig) <- make.unique(names(tmp_orig), sep = "_")
            }
            orig_df <- tmp_orig
        }
    }

    # Row alignment strategy
    alignment_mode <- "partition_auxiliary_only"
    alignment_warning <- NULL
    aligned_df <- NULL

    idx_exact <- pandoraData$info$testOrigRowIndices
    if (!is.null(orig_df) && !is.null(idx_exact)) {
        idx_int <- suppressWarnings(as.integer(unlist(idx_exact, use.names = FALSE)))
        if (length(idx_int) == n_test && !any(is.na(idx_int)) && all(idx_int >= 1L & idx_int <= nrow(orig_df))) {
            aligned_df <- orig_df[idx_int, , drop = FALSE]
            rownames(aligned_df) <- NULL
            alignment_mode <- "exact_row_index"
        }
    }

    if (is.null(aligned_df) && !is.null(orig_df) && (outcome_col %in% names(orig_df))) {
        if (!exists("createDataPartitions", mode = "function") && file.exists("cron/functions/helpers.R")) {
            try(source("cron/functions/helpers.R"), silent = TRUE)
        }
        if (exists("createDataPartitions", mode = "function")) {
            subj_raw <- r_opts$subjects
            parent_rid <- suppressWarnings(as.integer(meta_df$parent_resample_id[1L] %||% rd$parentResampleID %||% NA_integer_)[1L])
            if ((is.null(subj_raw) || length(subj_raw) == 0L) && !is.na(parent_rid) && parent_rid > 0L) {
                p_sql <- DBI::sqlInterpolate(
                    databasePool,
                    "SELECT selectedOptions FROM dataset_resamples WHERE id = ?prid AND dqid = ?dqid LIMIT 1;",
                    prid = parent_rid,
                    dqid = as.integer(meta_df$dqid[1L])
                )
                p_row <- tryCatch(DBI::dbGetQuery(databasePool, p_sql), error = function(e) NULL)
                if (is.data.frame(p_row) && nrow(p_row) == 1L && !is.na(p_row$selectedOptions[1L])) {
                    p_opts <- tryCatch(jsonlite::fromJSON(as.character(p_row$selectedOptions[1L]), simplifyVector = TRUE), error = function(e) list())
                    subj_raw <- p_opts$subjects
                }
            }
            subj_idx <- conf_expand_subjects(subj_raw, orig_df)
            if (!is.null(subj_idx) && length(subj_idx) >= n_test) {
                replay_df <- orig_df[subj_idx, , drop = FALSE]
                replay_df$.__pandora_orig_idx <- subj_idx
                if (identical(mode_str, "classification")) {
                    ov <- as.character(replay_df[[outcome_col]])
                    ou <- unique(ov[!is.na(ov)])
                    if (length(ou) > 1L) ou <- stringr::str_sort(ou, numeric = TRUE)
                    codes <- c(LETTERS, as.vector(sapply(LETTERS, function(x) paste0(x, LETTERS))))
                    if (length(ou) > 0L && length(ou) <= length(codes)) {
                        mi <- match(ov, ou)
                        ok_m <- !is.na(mi)
                        ov[ok_m] <- codes[mi[ok_m]]
                        replay_df[[outcome_col]] <- ov
                    }
                } else if (identical(mode_str, "regression")) {
                    replay_df[[outcome_col]] <- suppressWarnings(as.numeric(as.character(replay_df[[outcome_col]])))
                } else if (identical(mode_str, "survival")) {
                    replay_df[[outcome_col]] <- as.integer(suppressWarnings(as.numeric(as.character(replay_df[[outcome_col]]))))
                }

                split_prop <- suppressWarnings(as.numeric(rd$partitionSplit)[1L])
                if (is.na(split_prop) || split_prop <= 0 || split_prop >= 1) {
                    raw_sp <- suppressWarnings(as.numeric(q_opts$partitionSplit)[1L])
                    split_prop <- if (!is.na(raw_sp) && raw_sp > 1 && raw_sp < 100) raw_sp / 100 else if (!is.na(raw_sp) && raw_sp > 0 && raw_sp < 1) raw_sp else 0.75
                }
                replay_grp <- if (nzchar(group_col) && group_col %in% names(replay_df)) group_col else NULL
                parts <- tryCatch({
                    set.seed(1337)
                    createDataPartitions(
                        replay_df,
                        outcome = outcome_col,
                        split = split_prop,
                        group_col = replay_grp,
                        outcome_mode = mode_str
                    )
                }, error = function(e) NULL)
                if (is.list(parts) && is.data.frame(parts$testing) && nrow(parts$testing) == n_test) {
                    te_rep <- as.data.frame(parts$testing, stringsAsFactors = FALSE, check.names = FALSE)
                    ord_te <- if (mode_str %in% c("regression", "survival")) {
                        order(te_rep[[outcome_col]])
                    } else {
                        order(as.character(te_rep[[outcome_col]]))
                    }
                    te_rep <- te_rep[ord_te, , drop = FALSE]
                    if (isTRUE(conf_verify_replay(te_rep, test_df, outcome_col, predictor_keys, mode_str, tol = 1e-5))) {
                        matched_orig_idx <- as.integer(te_rep$.__pandora_orig_idx)
                        aligned_df <- orig_df[matched_orig_idx, , drop = FALSE]
                        rownames(aligned_df) <- NULL
                        alignment_mode <- "verified_split_replay"
                    }
                }
            }
        }
    }

    if (is.null(aligned_df)) {
        aligned_df <- if (!is.null(part_test_df)) part_test_df else test_df
        rownames(aligned_df) <- NULL
        alignment_mode <- "partition_auxiliary_only"
        alignment_warning <- paste0(
            "Exact row alignment with the original uploaded CSV could not be verified; ",
            "showing only columns bundled in the holdout test partition file. ",
            "Re-run the training queue or audit an External Cohort prediction CSV to unlock unselected clinical columns."
        )
    } else if (!is.null(part_test_df)) {
        extra_aux <- setdiff(names(part_test_df), names(aligned_df))
        for (ec in extra_aux) {
            aligned_df[[ec]] <- part_test_df[[ec]]
        }
    }

    # Build display metadata and map class remapping codes back to readable labels where present
    res_maps <- tryCatch(db.apps.getDatasetResamplesMappings(eff_resample_id), error = function(e) NULL)
    if (is.data.frame(res_maps) && nrow(res_maps) > 0L && "class_column" %in% names(res_maps)) {
        for (cc in unique(as.character(res_maps$class_column))) {
            if (identical(cc, outcome_col)) next
            if (!(cc %in% names(aligned_df))) next
            if (!identical(alignment_mode, "partition_auxiliary_only")) next
            sub_m <- res_maps[as.character(res_maps$class_column) == cc, , drop = FALSE]
            if (nrow(sub_m) > 0L) {
                raw_v <- as.character(aligned_df[[cc]])
                mi <- match(raw_v, as.character(sub_m$class_remapped))
                hm <- !is.na(mi) & !is.na(sub_m$class_original[mi]) & nzchar(as.character(sub_m$class_original[mi]))
                raw_v[hm] <- as.character(sub_m$class_original[mi[hm]])
                aligned_df[[cc]] <- raw_v
            }
        }
    }

    # Extract model score, truth, time, classes, and positiveClass
    warnings_vec <- character(0)
    classes <- character(0)
    pos_class <- NULL
    ref_class <- NULL
    truth_multiclass <- NULL
    time_vec <- NULL
    score_type <- "prediction"
    score_label <- paste0(model_internal, " score")

    if (identical(mode_str, "classification")) {
        ref_code <- as.character(test_df[[outcome_col]])
        code_to_orig <- character(0)
        orig_order <- character(0)
        if (is.data.frame(res_maps) && nrow(res_maps) > 0L && "class_column" %in% names(res_maps)) {
            sub_o <- res_maps[as.character(res_maps$class_column) == outcome_col, , drop = FALSE]
            if (nrow(sub_o) > 0L) {
                if ("class_possition" %in% names(sub_o)) {
                    sub_o <- sub_o[order(suppressWarnings(as.integer(sub_o$class_possition))), , drop = FALSE]
                }
                code_to_orig <- stats::setNames(as.character(sub_o$class_original), as.character(sub_o$class_remapped))
                orig_order <- unique(as.character(sub_o$class_original))
            }
        }
        truth_lbl <- ref_code
        if (length(code_to_orig) > 0L) {
            mi <- match(ref_code, names(code_to_orig))
            hm <- !is.na(mi) & !is.na(unname(code_to_orig[mi])) & nzchar(unname(code_to_orig[mi]))
            truth_lbl[hm] <- unname(code_to_orig[mi[hm]])
        }
        present_lbls <- unique(truth_lbl[!is.na(truth_lbl) & nzchar(trimws(truth_lbl))])
        classes <- unique(c(intersect(orig_order, present_lbls), sort(present_lbls)))
        if (length(classes) < 2L) {
            conf_stop_http(422L, "Holdout test partition must contain at least 2 outcome classes.")
        }

        req_pos <- if (!is.null(positive_class) && length(positive_class) >= 1L && !is.na(positive_class[1L])) {
            trimws(as.character(positive_class[1L]))
        } else {
            ""
        }
        if (nzchar(req_pos)) {
            if (req_pos %in% classes) {
                pos_class <- req_pos
            } else if (req_pos %in% names(code_to_orig) && code_to_orig[[req_pos]] %in% classes) {
                pos_class <- code_to_orig[[req_pos]]
            } else {
                conf_stop_http(422L, sprintf("Requested positiveClass '%s' was not found in holdout outcome classes.", req_pos))
            }
        } else {
            pos_class <- classes[length(classes)]
        }
        ref_class <- if (length(classes) == 2L) setdiff(classes, pos_class)[1L] else paste0("Non-", pos_class)

        pos_code <- if (length(code_to_orig) > 0L && pos_class %in% unname(code_to_orig)) {
            names(code_to_orig)[match(pos_class, unname(code_to_orig))]
        } else {
            pos_class
        }

        raw_preds <- pandoraData$predictions$raw$predictions
        model_score <- NULL
        if ((is.data.frame(raw_preds) || is.matrix(raw_preds)) && nrow(raw_preds) == n_test) {
            cns <- colnames(raw_preds)
            hit <- if (pos_code %in% cns) pos_code else if (pos_class %in% cns) pos_class else if (make.names(pos_code) %in% cns) make.names(pos_code) else if (make.names(pos_class) %in% cns) make.names(pos_class) else NA_character_
            if (!is.na(hit)) {
                model_score <- suppressWarnings(as.numeric(raw_preds[, hit]))
                score_type <- "probability"
                score_label <- sprintf("Predicted P(%s)", pos_class)
            }
        }
        if (is.null(model_score)) {
            hard_src <- if (!is.null(pandoraData$predictions$processed) && length(pandoraData$predictions$processed) == n_test) {
                pandoraData$predictions$processed
            } else if (!is.data.frame(raw_preds) && !is.matrix(raw_preds) && length(raw_preds) == n_test) {
                raw_preds
            } else {
                NULL
            }
            if (is.null(hard_src)) {
                conf_stop_http(422L, "Unable to extract row-aligned holdout predictions from the trained model.")
            }
            hard_chr <- as.character(hard_src)
            model_score <- ifelse(is.na(hard_chr), NA_real_, ifelse(hard_chr == pos_code | hard_chr == pos_class, 1.0, 0.0))
            score_type <- "predicted_class_binary"
            score_label <- sprintf("Predicted class (%s = 1)", pos_class)
            warnings_vec <- c(warnings_vec, "Class probabilities were unavailable for this model; using binary predicted class (0/1) as the model score.")
        }
        truth_vec <- ifelse(is.na(truth_lbl), NA_integer_, ifelse(truth_lbl == pos_class, 1L, 0L))
        truth_multiclass <- factor(truth_lbl, levels = classes)
    } else if (identical(mode_str, "regression")) {
        truth_vec <- suppressWarnings(as.numeric(as.character(test_df[[outcome_col]])))
        raw_p <- if (!is.null(pandoraData$predictions$processed)) pandoraData$predictions$processed else pandoraData$predictions$raw$predictions
        model_score <- suppressWarnings(as.numeric(raw_p))
        if (length(model_score) != n_test) {
            conf_stop_http(422L, "Holdout regression predictions do not match the test partition row count.")
        }
        score_type <- "prediction"
        score_label <- sprintf("Predicted %s", outcome_display)
    } else {
        surv_pred <- pandoraData$predictions$survival
        s_test <- if (is.list(surv_pred) && is.data.frame(surv_pred$test) && nrow(surv_pred$test) == n_test) surv_pred$test else NULL
        raw_p <- if (!is.null(s_test) && "riskScore" %in% names(s_test)) {
            s_test$riskScore
        } else if (!is.null(pandoraData$predictions$processed) && length(pandoraData$predictions$processed) == n_test) {
            pandoraData$predictions$processed
        } else {
            pandoraData$predictions$raw$predictions
        }
        model_score <- suppressWarnings(as.numeric(raw_p))
        if (length(model_score) != n_test) {
            conf_stop_http(422L, "Holdout survival risk scores do not match the test partition row count.")
        }
        time_vec <- if (!is.null(s_test) && "time" %in% names(s_test)) {
            suppressWarnings(as.numeric(s_test$time))
        } else if (nzchar(time_col) && time_col %in% names(test_df)) {
            suppressWarnings(as.numeric(as.character(test_df[[time_col]])))
        } else {
            conf_stop_http(422L, "Survival follow-up time column could not be extracted from the holdout test partition.")
        }
        truth_vec <- if (!is.null(s_test) && "event" %in% names(s_test)) {
            conf_normalize_binary_event(s_test$event)
        } else {
            conf_normalize_binary_event(test_df[[outcome_col]])
        }
        score_type <- "risk_score"
        score_label <- "Survival risk score (linear predictor)"
    }

    col_meta <- conf_build_col_meta(names(aligned_df), label_map)
    exclude_outcome <- unique(c(outcome_col, time_col))
    exclude_outcome <- exclude_outcome[nzchar(exclude_outcome)]

    list(
        source = "holdout",
        modelID = model_id,
        modelLabel = sprintf("%s (#%d)", model_internal, model_id),
        modelInternalID = model_internal,
        resampleID = eff_resample_id,
        dataSource = data_source,
        isPermutedNull = is_permuted_null,
        alignmentMode = alignment_mode,
        alignmentWarning = alignment_warning,
        outcomeMode = mode_str,
        outcomeColumn = outcome_col,
        outcomeDisplay = outcome_display,
        timeColumn = if (nzchar(time_col)) time_col else NULL,
        timeDisplay = if (nzchar(time_display)) time_display else NULL,
        groupColumn = if (nzchar(group_col)) group_col else NULL,
        classes = classes,
        positiveClass = pos_class,
        referenceClass = ref_class,
        scoreColumn = NULL,
        scoreType = score_type,
        scoreLabel = score_label,
        availableScoreColumns = character(0),
        covDf = aligned_df,
        colMeta = col_meta,
        predictorKeys = predictor_keys,
        excludeOutcomeKeys = exclude_outcome,
        predOutputKeys = character(0),
        score = model_score,
        truth = truth_vec,
        truthMulticlass = truth_multiclass,
        time = time_vec,
        nTotal = n_test,
        warnings = warnings_vec
    )
}

conf_detect_pred_columns <- function(col_names) {
    pat <- paste0(
        "(_prob_.+$|_pred$|_risk_score$|_risk_group$|",
        "^Ensemble_pred$|^Ensemble_confidence$|^Ensemble_agreement_pct$|",
        "^Ensemble_risk_score$|^Ensemble_risk_group$|",
        "^Predicted_Prob_|^Pred_|^Risk_Score|^Ensemble_)"
    )
    col_names[grepl(pat, col_names)]
}

conf_is_col_mostly_numeric <- function(x) {
    xc <- conf_clean_chr_vec(x)
    nn <- sum(!is.na(xc))
    if (nn == 0L) return(FALSE)
    xn <- suppressWarnings(as.numeric(xc))
    (sum(is.finite(xn)) / nn) >= 0.90
}

conf_resolve_external_data <- function(predicted_object_hash, req_uid, score_col = NULL, truth_col = NULL,
                                       time_col = NULL, event_col = NULL, outcome_mode_hint = NULL,
                                       positive_class = NULL, require_audit_cols = FALSE) {
    h_str <- trimws(as.character(predicted_object_hash %||% "")[1L])
    if (!nzchar(h_str)) {
        conf_stop_http(400L, "predictedObjectHash is required for external cohort confounder audit.")
    }
    art <- pandora_resolve_user_artifact(req_uid, h_str, preferred_exts = c("csv"))
    if (is.null(art) || is.null(art$path) || !file.exists(art$path)) {
        conf_stop_http(404L, "Predicted cohort CSV artifact was not found or is not accessible.")
    }
    if (!identical(tolower(as.character(art$ext %||% "")), "csv")) {
        conf_stop_http(400L, "External cohort artifact must be a CSV file.")
    }
    df <- conf_read_csv_safe(art$path)
    if (is.null(df) || nrow(df) < 2L || ncol(df) < 2L) {
        conf_stop_http(422L, "External cohort CSV is empty or has fewer than 2 rows/columns.")
    }
    names(df) <- make.unique(trimws(names(df)), sep = "_")
    cns <- names(df)
    n_total <- nrow(df)

    pred_cols <- conf_detect_pred_columns(cns)
    numeric_pred_cols <- pred_cols[vapply(pred_cols, function(cn) conf_is_col_mostly_numeric(df[[cn]]), logical(1))]
    other_numeric_cols <- setdiff(cns[vapply(cns, function(cn) conf_is_col_mostly_numeric(df[[cn]]), logical(1))], numeric_pred_cols)
    avail_score_cols <- c(numeric_pred_cols, other_numeric_cols)

    pick_col <- function(req_val) {
        s <- trimws(as.character(req_val %||% "")[1L])
        if (nzchar(s) && s %in% cns) s else ""
    }
    s_col <- pick_col(score_col)
    if (!nzchar(s_col) && nzchar(trimws(as.character(score_col %||% "")[1L]))) {
        conf_stop_http(422L, sprintf("Requested scoreColumn '%s' was not found in the external CSV.", trimws(as.character(score_col)[1L])))
    }
    if (!nzchar(s_col)) {
        priority_pats <- c("_prob_.+$", "^Predicted_Prob_", "^Ensemble_risk_score$", "_risk_score$", "^Risk_Score", "^Ensemble_pred$", "_pred$", "^Pred_", "^Ensemble_confidence$", "^Ensemble_")
        for (pp in priority_pats) {
            hits <- numeric_pred_cols[grepl(pp, numeric_pred_cols)]
            if (length(hits) >= 1L) {
                s_col <- hits[1L]
                break
            }
        }
        if (!nzchar(s_col) && length(pred_cols) >= 1L) s_col <- pred_cols[1L]
    }

    tm_col <- pick_col(time_col)
    ev_col <- pick_col(event_col)
    tr_col <- pick_col(truth_col)
    if (nzchar(ev_col) && !nzchar(tr_col)) tr_col <- ev_col

    mode_hint <- tolower(trimws(as.character(outcome_mode_hint %||% "")[1L]))
    mode_str <- if (mode_hint %in% c("classification", "regression", "survival")) {
        mode_hint
    } else if (nzchar(tm_col) || grepl("risk_score|^Risk_Score", s_col, ignore.case = TRUE)) {
        "survival"
    } else if (nzchar(tr_col)) {
        tr_clean <- conf_clean_chr_vec(df[[tr_col]])
        if (conf_is_col_mostly_numeric(tr_clean) && length(unique(tr_clean[!is.na(tr_clean)])) > 10L &&
            !grepl("_prob_|^Predicted_Prob_", s_col, ignore.case = TRUE)) {
            "regression"
        } else {
            "classification"
        }
    } else {
        "classification"
    }

    if (isTRUE(require_audit_cols)) {
        if (!nzchar(s_col)) conf_stop_http(422L, "Could not auto-detect a prediction score column; please provide scoreColumn.")
        if (identical(mode_str, "survival")) {
            if (!nzchar(tm_col)) conf_stop_http(422L, "Survival audit on an external cohort requires timeColumn.")
            if (!nzchar(tr_col)) conf_stop_http(422L, "Survival audit on an external cohort requires eventColumn (or truthColumn).")
        } else {
            if (!nzchar(tr_col)) conf_stop_http(422L, "External cohort audit requires truthColumn.")
        }
    }

    warnings_vec <- character(0)
    model_score <- if (nzchar(s_col)) suppressWarnings(as.numeric(conf_clean_chr_vec(df[[s_col]]))) else rep(NA_real_, n_total)
    truth_vec <- rep(NA_real_, n_total)
    truth_multiclass <- NULL
    time_vec <- NULL
    classes <- character(0)
    pos_class <- NULL
    ref_class <- NULL
    score_type <- if (identical(mode_str, "survival")) "risk_score" else if (identical(mode_str, "regression")) "prediction" else "probability"

    if (nzchar(tr_col)) {
        if (identical(mode_str, "classification")) {
            tl <- conf_clean_chr_vec(df[[tr_col]])
            classes <- sort(unique(tl[!is.na(tl)]))
            if (isTRUE(require_audit_cols) && length(classes) < 2L) {
                conf_stop_http(422L, "Selected truthColumn must contain at least 2 distinct outcome classes.")
            }
            if (length(classes) >= 2L) {
                req_pos <- trimws(as.character(positive_class %||% "")[1L])
                if (nzchar(req_pos)) {
                    if (!(req_pos %in% classes)) {
                        conf_stop_http(422L, sprintf("Requested positiveClass '%s' was not found in truthColumn.", req_pos))
                    }
                    pos_class <- req_pos
                } else {
                    # Infer positive class suffix from *_prob_<class> if matched
                    inferred <- ""
                    if (grepl("_prob_", s_col, fixed = TRUE)) {
                        sfx <- sub("^.*_prob_", "", s_col)
                        match_c <- classes[classes == sfx | gsub("[^A-Za-z0-9_.-]", "_", classes) == sfx]
                        if (length(match_c) >= 1L) inferred <- match_c[1L]
                    } else if (grepl("^Predicted_Prob_", s_col)) {
                        sfx <- sub("^Predicted_Prob_", "", s_col)
                        match_c <- classes[classes == sfx | gsub("[^A-Za-z0-9_.-]", "_", classes) == sfx]
                        if (length(match_c) >= 1L) inferred <- match_c[1L]
                    }
                    pos_class <- if (nzchar(inferred)) inferred else classes[length(classes)]
                }
                ref_class <- if (length(classes) == 2L) setdiff(classes, pos_class)[1L] else paste0("Non-", pos_class)
                truth_vec <- ifelse(is.na(tl), NA_integer_, ifelse(tl == pos_class, 1L, 0L))
                truth_multiclass <- factor(tl, levels = classes)
                # If caller selected a categorical *_pred column, convert to 0/1 indicator for positiveClass
                if (nzchar(s_col) && !conf_is_col_mostly_numeric(df[[s_col]])) {
                    sc_chr <- conf_clean_chr_vec(df[[s_col]])
                    model_score <- ifelse(is.na(sc_chr), NA_real_, ifelse(sc_chr == pos_class, 1.0, 0.0))
                    score_type <- "predicted_class_binary"
                    warnings_vec <- c(warnings_vec, sprintf("Score column '%s' is categorical; encoded as 1 when equal to '%s', else 0.", s_col, pos_class))
                }
            }
        } else if (identical(mode_str, "regression")) {
            truth_vec <- suppressWarnings(as.numeric(conf_clean_chr_vec(df[[tr_col]])))
        } else {
            truth_vec <- conf_normalize_binary_event(df[[tr_col]])
            if (nzchar(tm_col)) {
                time_vec <- suppressWarnings(as.numeric(conf_clean_chr_vec(df[[tm_col]])))
            }
        }
    }

    col_meta <- data.frame(key = cns, label = cns, stringsAsFactors = FALSE)
    exclude_outcome <- unique(c(tr_col, ev_col, tm_col))
    exclude_outcome <- exclude_outcome[nzchar(exclude_outcome)]

    list(
        source = "external",
        predictedObjectHash = h_str,
        modelID = NULL,
        modelLabel = if (nzchar(s_col)) paste0("External: ", s_col) else "External Cohort",
        modelInternalID = NULL,
        resampleID = NULL,
        dataSource = 1L,
        isPermutedNull = FALSE,
        alignmentMode = "external_cohort",
        alignmentWarning = NULL,
        outcomeMode = mode_str,
        outcomeColumn = if (nzchar(tr_col)) tr_col else NULL,
        outcomeDisplay = if (nzchar(tr_col)) tr_col else NULL,
        timeColumn = if (nzchar(tm_col)) tm_col else NULL,
        timeDisplay = if (nzchar(tm_col)) tm_col else NULL,
        groupColumn = NULL,
        classes = classes,
        positiveClass = pos_class,
        referenceClass = ref_class,
        scoreColumn = if (nzchar(s_col)) s_col else NULL,
        scoreType = score_type,
        scoreLabel = if (nzchar(s_col)) s_col else "Model score",
        availableScoreColumns = avail_score_cols,
        covDf = df,
        colMeta = col_meta,
        predictorKeys = character(0),
        excludeOutcomeKeys = exclude_outcome,
        predOutputKeys = unique_or_empty(c(pred_cols, s_col)),
        score = model_score,
        truth = truth_vec,
        truthMulticlass = truth_multiclass,
        time = time_vec,
        nTotal = n_total,
        warnings = warnings_vec
    )
}

unique_or_empty <- function(x) {
    x <- as.character(x)
    x <- x[!is.na(x) & nzchar(x)]
    unique(x)
}

conf_cat_cardinality_limit <- function(n_total) {
    as.integer(min(20L, max(3L, floor(0.5 * as.numeric(n_total)))))
}

conf_infer_col_type <- function(raw_vec) {
    if (is.logical(raw_vec)) return("categorical")
    cleaned <- conf_clean_chr_vec(raw_vec)
    nn <- cleaned[!is.na(cleaned)]
    if (length(nn) == 0L) return("categorical")
    if (is.numeric(raw_vec) || is.integer(raw_vec)) {
        u_num <- unique(as.numeric(raw_vec[is.finite(raw_vec)]))
        return(if (length(u_num) <= 2L) "categorical" else "numeric")
    }
    parsed <- suppressWarnings(as.numeric(nn))
    if (mean(is.finite(parsed)) >= 0.90) {
        u_num <- unique(parsed[is.finite(parsed)])
        return(if (length(u_num) <= 2L) "categorical" else "numeric")
    }
    "categorical"
}

conf_profile_covariates <- function(resolved) {
    df <- resolved$covDf
    col_meta <- resolved$colMeta
    n_total <- nrow(df)
    cat_limit <- conf_cat_cardinality_limit(n_total)
    excl_out <- resolved$excludeOutcomeKeys %||% character(0)
    pred_keys <- resolved$predictorKeys %||% character(0)
    pred_out <- resolved$predOutputKeys %||% character(0)

    items <- lapply(seq_len(nrow(col_meta)), function(i) {
        ck <- col_meta$key[i]
        cl <- col_meta$label[i]
        raw_v <- df[[ck]]
        cleaned <- conf_clean_chr_vec(raw_v)
        na_cnt <- as.integer(sum(is.na(cleaned)))
        na_pct <- round(100.0 * na_cnt / max(1L, n_total), 2)
        non_na <- cleaned[!is.na(cleaned)]
        dtype <- conf_infer_col_type(raw_v)
        uniq_cnt <- if (identical(dtype, "numeric")) {
            pn <- suppressWarnings(as.numeric(non_na))
            as.integer(length(unique(pn[is.finite(pn)])))
        } else {
            as.integer(length(unique(non_na)))
        }
        is_pred <- isTRUE(ck %in% pred_keys)
        status <- "recommended"
        excl_reason <- NULL
        if (ck %in% excl_out) {
            status <- "excluded"
            excl_reason <- "outcome_or_time"
        } else if (ck %in% pred_out) {
            status <- "excluded"
            excl_reason <- "prediction_col"
        } else if (na_cnt >= n_total) {
            status <- "excluded"
            excl_reason <- "all_na"
        } else if (uniq_cnt < 2L) {
            status <- "excluded"
            excl_reason <- "constant"
        } else if (identical(dtype, "categorical") && uniq_cnt > cat_limit) {
            status <- "excluded"
            excl_reason <- "high_cardinality_id"
        } else if (is_pred) {
            status <- "predictor_overlap"
            excl_reason <- NULL
        }
        samp <- utils::head(unique(non_na), 5L)
        samp <- ifelse(nchar(samp) > 40L, paste0(substr(samp, 1L, 37L), "..."), samp)
        list(
            key = ck,
            label = cl,
            dataType = dtype,
            uniqueCount = uniq_cnt,
            naCount = na_cnt,
            naPct = na_pct,
            isPredictor = is_pred,
            status = status,
            excludeReason = excl_reason,
            sampleValues = I(as.character(samp))
        )
    })

    # Order: recommended first, then predictor_overlap, then excluded
    rank_map <- c(recommended = 1L, predictor_overlap = 2L, excluded = 3L)
    ord <- order(unname(rank_map[vapply(items, `[[`, character(1), "status")]), seq_along(items))
    items[ord]
}

conf_pretty_term <- function(raw_term, cov_info_list, score_unit) {
    if (identical(raw_term, ".__score")) {
        return(list(
            term = sprintf("Model Score (%s)", score_unit),
            covariate = "Model Score",
            covariateKey = ".__score",
            referenceLevel = NULL,
            isModelScore = TRUE
        ))
    }
    # Sort longest synthetic token first so .__cov10 does not match .__cov1
    syms <- names(cov_info_list)
    syms <- syms[order(-nchar(syms))]
    for (sy in syms) {
        if (identical(raw_term, sy)) {
            info <- cov_info_list[[sy]]
            return(list(
                term = info$label,
                covariate = info$label,
                covariateKey = info$key,
                referenceLevel = NULL,
                isModelScore = FALSE
            ))
        }
        if (startsWith(raw_term, sy)) {
            lvl <- substr(raw_term, nchar(sy) + 1L, nchar(raw_term))
            info <- cov_info_list[[sy]]
            return(list(
                term = sprintf("%s: %s vs %s", info$label, lvl, info$refLevel %||% "ref"),
                covariate = info$label,
                covariateKey = info$key,
                referenceLevel = info$refLevel,
                isModelScore = FALSE
            ))
        }
    }
    list(
        term = raw_term,
        covariate = raw_term,
        covariateKey = raw_term,
        referenceLevel = NULL,
        isModelScore = FALSE
    )
}

conf_fit_binomial <- function(rhs_syms, mdf) {
    fml <- stats::reformulate(rhs_syms, response = ".__y")
    fit <- suppressWarnings(tryCatch(
        stats::glm(fml, data = mdf, family = stats::binomial(), control = stats::glm.control(maxit = 50L)),
        error = function(e) NULL
    ))
    needs_fallback <- is.null(fit) || !isTRUE(fit$converged)
    if (!needs_fallback) {
        sm <- suppressWarnings(tryCatch(summary(fit)$coefficients, error = function(e) NULL))
        if (is.null(sm) || !is.matrix(sm)) {
            needs_fallback <- TRUE
        } else {
            keep_r <- rownames(sm) != "(Intercept)"
            if (any(keep_r)) {
                cf_v <- sm[keep_r, 1L]
                se_v <- sm[keep_r, 2L]
                if (any(!is.finite(cf_v)) || any(abs(cf_v) > 15) || any(!is.finite(se_v)) || any(se_v > 50)) {
                    needs_fallback <- TRUE
                }
            }
        }
    }
    estimator <- "glm_binomial"
    fit_ml <- fit
    if (isTRUE(needs_fallback)) {
        bfit <- suppressWarnings(tryCatch(
            arm::bayesglm(fml, data = mdf, family = stats::binomial(), maxit = 100L),
            error = function(e) NULL
        ))
        if (!is.null(bfit)) {
            fit <- bfit
            estimator <- "bayesglm_separation_fallback"
        } else if (is.null(fit)) {
            conf_stop_http(422L, "Logistic regression failed to converge for the selected covariates.")
        }
    }
    list(fit = fit, fit_ml = fit_ml, estimator = estimator, used_fallback = identical(estimator, "bayesglm_separation_fallback"))
}

conf_tidy_glm <- function(fit_wrap, cov_info_list, score_unit) {
    fit <- fit_wrap$fit
    sm <- suppressWarnings(tryCatch(summary(fit)$coefficients, error = function(e) NULL))
    cf_all <- stats::coef(fit)
    nms <- setdiff(names(cf_all), "(Intercept)")
    rows <- lapply(nms, function(nm) {
        meta <- conf_pretty_term(nm, cov_info_list, score_unit)
        is_al <- is.na(cf_all[[nm]]) || is.null(sm) || !(nm %in% rownames(sm))
        beta <- if (!is_al) as.numeric(sm[nm, 1L]) else NA_real_
        se <- if (!is_al) as.numeric(sm[nm, 2L]) else NA_real_
        pv <- if (!is_al && ncol(sm) >= 4L) as.numeric(sm[nm, 4L]) else NA_real_
        ok <- is.finite(beta) && is.finite(se) && se >= 0
        est <- if (ok) exp(min(50, max(-50, beta))) else NA_real_
        lo <- if (ok) exp(min(50, max(-50, beta - 1.959964 * se))) else NA_real_
        hi <- if (ok) exp(min(50, max(-50, beta + 1.959964 * se))) else NA_real_
        data.frame(
            term = meta$term,
            covariate = meta$covariate,
            covariateKey = meta$covariateKey,
            isModelScore = meta$isModelScore,
            effectMeasure = "OR",
            estimate = conf_round_num(est, 5L),
            logEstimate = conf_round_num(beta, 5L),
            se = conf_round_num(se, 5L),
            lower95 = conf_round_num(lo, 5L),
            upper95 = conf_round_num(hi, 5L),
            pValue = if (is.finite(pv)) pv else NA_real_,
            qValue = NA_real_,
            estimator = fit_wrap$estimator,
            aliased = is_al,
            stringsAsFactors = FALSE
        )
    })
    if (length(rows) == 0L) return(data.frame())
    do.call(rbind, rows)
}

conf_tidy_lm <- function(fit, cov_info_list, score_unit, robust_se = TRUE) {
    est_name <- "ols"
    sm <- suppressWarnings(tryCatch(summary(fit)$coefficients, error = function(e) NULL))
    if (isTRUE(robust_se)) {
        vc <- suppressWarnings(tryCatch(sandwich::vcovHC(fit, type = "HC3"), error = function(e) NULL))
        if (!is.null(vc) && is.matrix(vc) && all(is.finite(diag(vc))) && all(diag(vc) > 0)) {
            ct <- suppressWarnings(tryCatch(lmtest::coeftest(fit, vcov. = vc), error = function(e) NULL))
            if (!is.null(ct)) {
                sm <- unclass(ct)
                est_name <- "ols_hc3"
            }
        }
    }
    df_res <- stats::df.residual(fit)
    crit <- if (is.finite(df_res) && df_res > 0) stats::qt(0.975, df = df_res) else 1.959964
    cf_all <- stats::coef(fit)
    nms <- setdiff(names(cf_all), "(Intercept)")
    rows <- lapply(nms, function(nm) {
        meta <- conf_pretty_term(nm, cov_info_list, score_unit)
        is_al <- is.na(cf_all[[nm]]) || is.null(sm) || !(nm %in% rownames(sm))
        beta <- if (!is_al) as.numeric(sm[nm, 1L]) else NA_real_
        se <- if (!is_al) as.numeric(sm[nm, 2L]) else NA_real_
        pv <- if (!is_al && ncol(sm) >= 4L) as.numeric(sm[nm, 4L]) else NA_real_
        ok <- is.finite(beta) && is.finite(se) && se >= 0
        data.frame(
            term = meta$term,
            covariate = meta$covariate,
            covariateKey = meta$covariateKey,
            isModelScore = meta$isModelScore,
            effectMeasure = "beta",
            estimate = conf_round_num(beta, 5L),
            logEstimate = conf_round_num(beta, 5L),
            se = conf_round_num(se, 5L),
            lower95 = conf_round_num(if (ok) beta - crit * se else NA_real_, 5L),
            upper95 = conf_round_num(if (ok) beta + crit * se else NA_real_, 5L),
            pValue = if (is.finite(pv)) pv else NA_real_,
            qValue = NA_real_,
            estimator = est_name,
            aliased = is_al,
            stringsAsFactors = FALSE
        )
    })
    if (length(rows) == 0L) return(data.frame())
    do.call(rbind, rows)
}

conf_tidy_cox <- function(fit, cov_info_list, score_unit) {
    sm <- suppressWarnings(tryCatch(summary(fit)$coefficients, error = function(e) NULL))
    cf_all <- stats::coef(fit)
    nms <- names(cf_all)
    rows <- lapply(nms, function(nm) {
        meta <- conf_pretty_term(nm, cov_info_list, score_unit)
        is_al <- is.na(cf_all[[nm]]) || is.null(sm) || !(nm %in% rownames(sm))
        beta <- if (!is_al) as.numeric(sm[nm, "coef"]) else NA_real_
        se <- if (!is_al) as.numeric(sm[nm, "se(coef)"]) else NA_real_
        pv <- if (!is_al) as.numeric(sm[nm, "Pr(>|z|)"]) else NA_real_
        ok <- is.finite(beta) && is.finite(se) && se >= 0
        est <- if (ok) exp(min(50, max(-50, beta))) else NA_real_
        lo <- if (ok) exp(min(50, max(-50, beta - 1.959964 * se))) else NA_real_
        hi <- if (ok) exp(min(50, max(-50, beta + 1.959964 * se))) else NA_real_
        data.frame(
            term = meta$term,
            covariate = meta$covariate,
            covariateKey = meta$covariateKey,
            isModelScore = meta$isModelScore,
            effectMeasure = "HR",
            estimate = conf_round_num(est, 5L),
            logEstimate = conf_round_num(beta, 5L),
            se = conf_round_num(se, 5L),
            lower95 = conf_round_num(lo, 5L),
            upper95 = conf_round_num(hi, 5L),
            pValue = if (is.finite(pv)) pv else NA_real_,
            qValue = NA_real_,
            estimator = "coxph_efron",
            aliased = is_al,
            stringsAsFactors = FALSE
        )
    })
    if (length(rows) == 0L) return(data.frame())
    do.call(rbind, rows)
}

conf_apply_bh <- function(df) {
    if (!is.data.frame(df) || nrow(df) == 0L || !("pValue" %in% names(df))) return(df)
    p_v <- suppressWarnings(as.numeric(df$pValue))
    q_v <- rep(NA_real_, length(p_v))
    ok <- is.finite(p_v)
    if (any(ok)) {
        q_v[ok] <- stats::p.adjust(p_v[ok], method = "BH")
    }
    df$qValue <- q_v
    df
}

conf_compute_roc_ci <- function(y_bin, pred_v) {
    ok <- is.finite(y_bin) & is.finite(pred_v)
    yb <- as.integer(y_bin[ok])
    pv <- as.numeric(pred_v[ok])
    if (length(yb) < 2L || sum(yb == 1L) < 1L || sum(yb == 0L) < 1L) {
        return(list(roc = NULL, value = NULL, lower95 = NULL, upper95 = NULL))
    }
    if (stats::sd(pv) < 1e-12) {
        return(list(roc = NULL, value = 0.5, lower95 = 0.5, upper95 = 0.5))
    }
    r_obj <- suppressMessages(tryCatch(
        pROC::roc(response = yb, predictor = pv, levels = c(0L, 1L), direction = "<", quiet = TRUE),
        error = function(e) NULL
    ))
    if (is.null(r_obj)) {
        return(list(roc = NULL, value = NULL, lower95 = NULL, upper95 = NULL))
    }
    auc_v <- suppressWarnings(as.numeric(pROC::auc(r_obj))[1L])
    ci_v <- suppressWarnings(suppressMessages(tryCatch(as.numeric(pROC::ci.auc(r_obj, method = "delong")), error = function(e) c(NA_real_, auc_v, NA_real_))))
    list(
        roc = r_obj,
        value = conf_round_scalar(auc_v, 5L),
        lower95 = conf_round_scalar(ci_v[1L], 5L),
        upper95 = conf_round_scalar(ci_v[3L], 5L)
    )
}

conf_compute_cindex_ci <- function(t_v, e_v, risk_v) {
    ok <- is.finite(t_v) & t_v > 0 & is.finite(e_v) & is.finite(risk_v)
    tt <- as.numeric(t_v[ok])
    ee <- as.integer(e_v[ok])
    rr <- as.numeric(risk_v[ok])
    if (length(tt) < 3L || sum(ee == 1L) < 1L) {
        return(list(value = NULL, lower95 = NULL, upper95 = NULL))
    }
    if (stats::sd(rr) < 1e-12) {
        return(list(value = 0.5, lower95 = 0.5, upper95 = 0.5))
    }
    cc <- tryCatch(survival::concordance(survival::Surv(tt, ee) ~ I(-rr)), error = function(e) NULL)
    if (is.null(cc) || !is.finite(cc$concordance)) {
        return(list(value = NULL, lower95 = NULL, upper95 = NULL))
    }
    cv <- as.numeric(cc$concordance)[1L]
    se <- if (is.finite(cc$var) && cc$var >= 0) sqrt(as.numeric(cc$var)[1L]) else NA_real_
    lo <- if (is.finite(se)) max(0.0, cv - 1.959964 * se) else NA_real_
    hi <- if (is.finite(se)) min(1.0, cv + 1.959964 * se) else NA_real_
    list(value = conf_round_scalar(cv, 5L), lower95 = conf_round_scalar(lo, 5L), upper95 = conf_round_scalar(hi, 5L))
}

conf_compute_collinearity <- function(fit_full, cov_info_list, score_unit) {
    if (!requireNamespace("car", quietly = TRUE)) return(data.frame())
    vf <- suppressWarnings(suppressMessages(tryCatch(car::vif(fit_full), error = function(e) NULL)))
    if (is.null(vf)) return(data.frame())
    rows <- list()
    if (is.matrix(vf)) {
        rns <- rownames(vf)
        for (rn in rns) {
            meta <- conf_pretty_term(rn, cov_info_list, score_unit)
            gv <- suppressWarnings(as.numeric(vf[rn, 1L]))
            df_v <- if (ncol(vf) >= 2L) suppressWarnings(as.integer(round(vf[rn, 2L]))) else 1L
            ga <- if (ncol(vf) >= 3L) suppressWarnings(as.numeric(vf[rn, 3L])) else if (is.finite(gv) && df_v >= 1L) gv^(1.0 / (2.0 * df_v)) else NA_real_
            st <- if (!is.finite(ga)) "unknown" else if (ga > 10) "severe" else if (ga > 5) "moderate" else "ok"
            rows[[length(rows) + 1L]] <- data.frame(
                covariate = meta$covariate,
                covariateKey = meta$covariateKey,
                isModelScore = meta$isModelScore,
                gvif = conf_round_num(gv, 4L),
                df = df_v,
                gvifAdj = conf_round_num(ga, 4L),
                status = st,
                stringsAsFactors = FALSE
            )
        }
    } else if (is.numeric(vf) && !is.null(names(vf))) {
        for (rn in names(vf)) {
            meta <- conf_pretty_term(rn, cov_info_list, score_unit)
            vv <- suppressWarnings(as.numeric(vf[[rn]]))
            st <- if (!is.finite(vv)) "unknown" else if (vv > 10) "severe" else if (vv > 5) "moderate" else "ok"
            rows[[length(rows) + 1L]] <- data.frame(
                covariate = meta$covariate,
                covariateKey = meta$covariateKey,
                isModelScore = meta$isModelScore,
                gvif = conf_round_num(vv, 4L),
                df = 1L,
                gvifAdj = conf_round_num(vv, 4L),
                status = st,
                stringsAsFactors = FALSE
            )
        }
    }
    if (length(rows) == 0L) return(data.frame())
    do.call(rbind, rows)
}

conf_compute_proxy_checks <- function(mdf, cov_syms, cov_info_list) {
    score_v <- mdf$.__score
    rows <- lapply(cov_syms, function(sy) {
        info <- cov_info_list[[sy]]
        x <- mdf[[sy]]
        n_obs <- length(score_v)
        if (identical(info$dataType, "numeric")) {
            ct <- suppressWarnings(tryCatch(
                stats::cor.test(score_v, as.numeric(x), method = "spearman", exact = FALSE),
                error = function(e) NULL
            ))
            rho <- if (!is.null(ct)) suppressWarnings(as.numeric(ct$estimate)[1L]) else NA_real_
            pv <- if (!is.null(ct)) suppressWarnings(as.numeric(ct$p.value)[1L]) else NA_real_
            data.frame(
                covariate = info$label,
                covariateKey = info$key,
                dataType = "numeric",
                test = "spearman",
                metricName = "rho",
                strength = conf_round_num(rho, 4L),
                rankBiserial = NA_real_,
                n = as.integer(n_obs),
                pValue = if (is.finite(pv)) pv else NA_real_,
                qValue = NA_real_,
                proxyFlag = FALSE,
                stringsAsFactors = FALSE
            )
        } else {
            xf <- droplevels(as.factor(x))
            k <- nlevels(xf)
            kw_df <- data.frame(.__score = score_v, .__cov = xf)
            kt <- suppressWarnings(tryCatch(
                stats::kruskal.test(stats::reformulate(".__cov", response = ".__score"), data = kw_df),
                error = function(e) NULL
            ))
            h_stat <- if (!is.null(kt)) suppressWarnings(as.numeric(kt$statistic)[1L]) else NA_real_
            pv <- if (!is.null(kt)) suppressWarnings(as.numeric(kt$p.value)[1L]) else NA_real_
            eps2 <- if (is.finite(h_stat) && n_obs > k && k >= 2L) {
                max(0.0, min(1.0, (h_stat - k + 1.0) / (n_obs - k)))
            } else {
                NA_real_
            }
            rrb <- NA_real_
            if (k == 2L) {
                rk <- rank(score_v)
                lv <- levels(xf)
                m1 <- mean(rk[xf == lv[1L]])
                m2 <- mean(rk[xf == lv[2L]])
                rrb <- max(-1.0, min(1.0, 2.0 * (m2 - m1) / n_obs))
            }
            data.frame(
                covariate = info$label,
                covariateKey = info$key,
                dataType = "categorical",
                test = "kruskal_wallis",
                metricName = "epsilon2",
                strength = conf_round_num(eps2, 4L),
                rankBiserial = conf_round_num(rrb, 4L),
                n = as.integer(n_obs),
                pValue = if (is.finite(pv)) pv else NA_real_,
                qValue = NA_real_,
                proxyFlag = FALSE,
                stringsAsFactors = FALSE
            )
        }
    })
    if (length(rows) == 0L) return(data.frame())
    out <- conf_apply_bh(do.call(rbind, rows))
    out$proxyFlag <- (is.finite(out$strength) & abs(out$strength) >= 0.5) | (is.finite(out$qValue) & out$qValue < 0.05)
    out
}

conf_stratify_numeric_vec <- function(x, mode = "median") {
    x_num <- as.numeric(x)
    fmt <- function(v) formatC(v, digits = 3, format = "g")
    if (identical(mode, "tertile")) {
        qs <- suppressWarnings(as.numeric(stats::quantile(x_num, probs = c(0, 1 / 3, 2 / 3, 1), na.rm = TRUE, names = FALSE)))
        if (length(unique(qs)) == 4L) {
            lbls <- c(
                sprintf("Low (T1: %s to %s)", fmt(qs[1L]), fmt(qs[2L])),
                sprintf("Mid (T2: %s to %s)", fmt(qs[2L]), fmt(qs[3L])),
                sprintf("High (T3: %s to %s)", fmt(qs[3L]), fmt(qs[4L]))
            )
            return(cut(x_num, breaks = qs, include.lowest = TRUE, labels = lbls))
        }
    }
    med <- stats::median(x_num, na.rm = TRUE)
    lbl_lo <- sprintf("Low (<= %s)", fmt(med))
    lbl_hi <- sprintf("High (> %s)", fmt(med))
    grp <- ifelse(x_num <= med, lbl_lo, lbl_hi)
    if (length(unique(grp)) < 2L) {
        lbl_lt <- sprintf("Low (< %s)", fmt(med))
        lbl_ge <- sprintf("High (>= %s)", fmt(med))
        grp <- ifelse(x_num < med, lbl_lt, lbl_ge)
        return(factor(grp, levels = unique(c(lbl_lt, lbl_ge)[c(lbl_lt, lbl_ge) %in% grp])))
    }
    factor(grp, levels = c(lbl_lo, lbl_hi))
}

conf_compute_subgroups <- function(raw_score, y_vec, time_vec, mdf, cov_syms, cov_info_list, outcome_mode, stratify_numeric = "median") {
    rows <- list()
    for (sy in cov_syms) {
        info <- cov_info_list[[sy]]
        strata_fac <- if (identical(info$dataType, "numeric")) {
            conf_stratify_numeric_vec(mdf[[sy]], mode = stratify_numeric)
        } else {
            droplevels(as.factor(mdf[[sy]]))
        }
        for (lv in levels(strata_fac)) {
            idx <- which(strata_fac == lv)
            n_s <- length(idx)
            if (n_s == 0L) next
            sc_s <- raw_score[idx]
            mean_pred <- conf_round_num(mean(sc_s, na.rm = TRUE), 5L)

            if (identical(outcome_mode, "classification")) {
                ys <- as.integer(y_vec[idx])
                n_pos <- as.integer(sum(ys == 1L))
                n_neg <- as.integer(sum(ys == 0L))
                obs_rate <- conf_round_num(mean(ys), 5L)
                is_prob <- all(sc_s >= -1e-6 & sc_s <= 1.0 + 1e-6)
                sec_name <- if (is_prob) "Brier" else "Accuracy"
                sec_val <- if (is_prob) mean((sc_s - ys)^2) else mean(ifelse(sc_s >= 0.5, 1L, 0L) == ys)
                rc <- conf_compute_roc_ci(ys, sc_s)
                st <- if (n_s < 8L || n_pos < 2L || n_neg < 2L) "underpowered" else "ok"
                rows[[length(rows) + 1L]] <- data.frame(
                    covariate = info$label,
                    covariateKey = info$key,
                    stratum = as.character(lv),
                    n = as.integer(n_s),
                    nEvents = n_pos,
                    primaryMetricName = "AUROC",
                    primaryMetric = if (!is.null(rc$value)) rc$value else NA_real_,
                    lower95 = if (!is.null(rc$lower95)) rc$lower95 else NA_real_,
                    upper95 = if (!is.null(rc$upper95)) rc$upper95 else NA_real_,
                    secondaryMetricName = sec_name,
                    secondaryMetric = conf_round_num(sec_val, 5L),
                    meanPredicted = mean_pred,
                    observedRate = obs_rate,
                    status = st,
                    stringsAsFactors = FALSE
                )
            } else if (identical(outcome_mode, "regression")) {
                ys <- as.numeric(y_vec[idx])
                obs_mean <- conf_round_num(mean(ys), 5L)
                rmse_s <- sqrt(mean((ys - sc_s)^2))
                r2_s <- NA_real_
                lo_s <- NA_real_
                hi_s <- NA_real_
                if (n_s >= 3L && stats::sd(ys) > 1e-10 && stats::sd(sc_s) > 1e-10) {
                    r_v <- suppressWarnings(stats::cor(ys, sc_s))
                    if (is.finite(r_v)) {
                        r2_s <- r_v^2
                        if (n_s >= 5L && abs(r_v) < 0.9999) {
                            zr <- atanh(r_v)
                            se_z <- 1.0 / sqrt(n_s - 3.0)
                            r_lo <- tanh(zr - 1.959964 * se_z)
                            r_hi <- tanh(zr + 1.959964 * se_z)
                            lo_s <- if (r_lo * r_hi <= 0) 0.0 else min(r_lo^2, r_hi^2)
                            hi_s <- max(r_lo^2, r_hi^2)
                        }
                    }
                }
                st <- if (n_s < 8L || stats::sd(ys) < 1e-10) "underpowered" else "ok"
                rows[[length(rows) + 1L]] <- data.frame(
                    covariate = info$label,
                    covariateKey = info$key,
                    stratum = as.character(lv),
                    n = as.integer(n_s),
                    nEvents = NA_integer_,
                    primaryMetricName = "R^2",
                    primaryMetric = conf_round_num(r2_s, 5L),
                    lower95 = conf_round_num(lo_s, 5L),
                    upper95 = conf_round_num(hi_s, 5L),
                    secondaryMetricName = "RMSE",
                    secondaryMetric = conf_round_num(rmse_s, 5L),
                    meanPredicted = mean_pred,
                    observedRate = obs_mean,
                    status = st,
                    stringsAsFactors = FALSE
                )
            } else {
                ts <- as.numeric(time_vec[idx])
                es <- as.integer(y_vec[idx])
                n_ev <- as.integer(sum(es == 1L))
                ev_rate <- conf_round_num(mean(es), 5L)
                ci_c <- conf_compute_cindex_ci(ts, es, sc_s)
                st <- if (n_s < 8L || n_ev < 2L || n_ev >= n_s) "underpowered" else "ok"
                rows[[length(rows) + 1L]] <- data.frame(
                    covariate = info$label,
                    covariateKey = info$key,
                    stratum = as.character(lv),
                    n = as.integer(n_s),
                    nEvents = n_ev,
                    primaryMetricName = "C-Index",
                    primaryMetric = if (!is.null(ci_c$value)) ci_c$value else NA_real_,
                    lower95 = if (!is.null(ci_c$lower95)) ci_c$lower95 else NA_real_,
                    upper95 = if (!is.null(ci_c$upper95)) ci_c$upper95 else NA_real_,
                    secondaryMetricName = "Event Rate",
                    secondaryMetric = ev_rate,
                    meanPredicted = mean_pred,
                    observedRate = ev_rate,
                    status = st,
                    stringsAsFactors = FALSE
                )
            }
        }
    }
    if (length(rows) == 0L) return(data.frame())
    do.call(rbind, rows)
}

conf_render_forest_plot <- function(unadj_df, adj_df, outcome_mode, subtitle_txt, model_label, cache_key, cache_dir) {
    is_ratio <- outcome_mode %in% c("classification", "survival")
    eff_label <- if (identical(outcome_mode, "classification")) {
        "Odds Ratio (95% CI, log scale)"
    } else if (identical(outcome_mode, "survival")) {
        "Hazard Ratio (95% CI, log scale)"
    } else {
        "Regression beta (95% CI)"
    }

    prep_side <- function(df, grp_lbl) {
        if (!is.data.frame(df) || nrow(df) == 0L) return(NULL)
        data.frame(
            term = as.character(df$term),
            isModelScore = as.logical(df$isModelScore),
            estimate = suppressWarnings(as.numeric(df$estimate)),
            lower95 = suppressWarnings(as.numeric(df$lower95)),
            upper95 = suppressWarnings(as.numeric(df$upper95)),
            pValue = suppressWarnings(as.numeric(df$pValue)),
            model = grp_lbl,
            stringsAsFactors = FALSE
        )
    }
    pdf <- do.call(rbind, Filter(Negate(is.null), list(prep_side(unadj_df, "Unadjusted"), prep_side(adj_df, "Adjusted"))))
    if (is.null(pdf) || nrow(pdf) == 0L) {
        p_empty <- ggplot2::ggplot() +
            ggplot2::annotate("text", x = 0.5, y = 0.5, label = "No estimable regression terms available.", size = 4.2, color = "#475569") +
            ggplot2::theme_void()
        return(conf_save_ggplot_pair(p_empty, "conf_forest", cache_key, cache_dir, w = 9.0, h = 4.0))
    }
    pdf <- pdf[is.finite(pdf$estimate), , drop = FALSE]
    if (is_ratio) {
        pdf <- pdf[pdf$estimate > 0, , drop = FALSE]
    }
    if (nrow(pdf) == 0L) {
        p_empty <- ggplot2::ggplot() +
            ggplot2::annotate("text", x = 0.5, y = 0.5, label = "All estimated coefficients were non-finite.", size = 4.2, color = "#475569") +
            ggplot2::theme_void()
        return(conf_save_ggplot_pair(p_empty, "conf_forest", cache_key, cache_dir, w = 9.0, h = 4.0))
    }

    term_order <- unique(c(
        pdf$term[pdf$isModelScore],
        pdf$term[!pdf$isModelScore]
    ))
    pdf$term_fac <- factor(pdf$term, levels = rev(term_order))
    pdf$model <- factor(pdf$model, levels = c("Unadjusted", "Adjusted"))

    clipped <- FALSE
    pdf$est_p <- pdf$estimate
    pdf$lo_p <- ifelse(is.finite(pdf$lower95), pdf$lower95, pdf$estimate)
    pdf$hi_p <- ifelse(is.finite(pdf$upper95), pdf$upper95, pdf$estimate)
    if (is_ratio) {
        lo_cap <- 0.02
        hi_cap <- 50.0
        if (any(pdf$est_p < lo_cap | pdf$est_p > hi_cap | pdf$lo_p < lo_cap | pdf$hi_p > hi_cap, na.rm = TRUE)) {
            clipped <- TRUE
        }
        pdf$est_p <- pmin(hi_cap, pmax(lo_cap, pdf$est_p))
        pdf$lo_p <- pmin(hi_cap, pmax(lo_cap, pdf$lo_p))
        pdf$hi_p <- pmin(hi_cap, pmax(lo_cap, pdf$hi_p))
    }

    ref_x <- if (is_ratio) 1.0 else 0.0
    cap_txt <- if (clipped) {
        "Points show effect estimates with 95% CI. Ratio axis clipped to [0.02, 50] for readability; inspect table/CSV for exact bounds."
    } else {
        "Points show effect estimates with 95% CI. Adjusted model includes model score jointly with all selected covariates."
    }

    n_terms <- length(term_order)
    plot_h <- max(4.2, min(11.0, 2.1 + 0.56 * n_terms))
    dodge <- ggplot2::position_dodge(width = 0.54)

    p <- ggplot2::ggplot(pdf, ggplot2::aes(x = est_p, y = term_fac, color = model, shape = model)) +
        ggplot2::geom_vline(xintercept = ref_x, linetype = "dashed", color = "#94A3B8", linewidth = 0.6) +
        ggplot2::geom_errorbar(ggplot2::aes(xmin = lo_p, xmax = hi_p), orientation = "y", position = dodge, width = 0.22, linewidth = 0.72) +
        ggplot2::geom_point(position = dodge, size = 2.8) +
        ggplot2::scale_color_manual(values = c("Unadjusted" = "#64748B", "Adjusted" = "#0F766E"), name = "Specification") +
        ggplot2::scale_shape_manual(values = c("Unadjusted" = 16, "Adjusted" = 15), name = "Specification") +
        ggplot2::labs(
            title = paste0("Confounder Independence Forest Plot - ", model_label),
            subtitle = subtitle_txt,
            x = eff_label,
            y = NULL,
            caption = cap_txt
        ) +
        ggplot2::theme_minimal(base_size = 11) +
        ggplot2::theme(
            plot.title = ggplot2::element_text(face = "bold", size = 12.5, color = "#0F172A"),
            plot.subtitle = ggplot2::element_text(size = 9.6, color = "#475569", margin = ggplot2::margin(b = 8)),
            plot.caption = ggplot2::element_text(size = 8.2, color = "#64748B", hjust = 0),
            axis.text.y = ggplot2::element_text(size = 9.6, color = "#1E293B"),
            panel.grid.minor = ggplot2::element_blank(),
            panel.grid.major.y = ggplot2::element_line(color = "#F1F5F9"),
            legend.position = "top",
            legend.justification = "left",
            plot.margin = ggplot2::margin(12, 16, 10, 12)
        )

    if (is_ratio) {
        p <- p + ggplot2::scale_x_log10()
    }

    conf_save_ggplot_pair(p, "conf_forest", cache_key, cache_dir, w = 9.6, h = plot_h)
}

conf_build_export_df <- function(unadj_df, adj_df, proxy_df, sub_df) {
    out_rows <- list()
    if (is.data.frame(unadj_df) && nrow(unadj_df) > 0L) {
        u <- unadj_df
        u$section <- "unadjusted_term"
        u$stratum <- NA_character_
        u$n <- NA_integer_
        u$nEvents <- NA_integer_
        u$metricName <- u$effectMeasure
        out_rows[[length(out_rows) + 1L]] <- u[, c("section", "covariate", "term", "stratum", "n", "nEvents", "metricName", "estimate", "lower95", "upper95", "pValue", "qValue", "estimator")]
    }
    if (is.data.frame(adj_df) && nrow(adj_df) > 0L) {
        a <- adj_df
        a$section <- "adjusted_term"
        a$stratum <- NA_character_
        a$n <- NA_integer_
        a$nEvents <- NA_integer_
        a$metricName <- a$effectMeasure
        out_rows[[length(out_rows) + 1L]] <- a[, c("section", "covariate", "term", "stratum", "n", "nEvents", "metricName", "estimate", "lower95", "upper95", "pValue", "qValue", "estimator")]
    }
    if (is.data.frame(proxy_df) && nrow(proxy_df) > 0L) {
        out_rows[[length(out_rows) + 1L]] <- data.frame(
            section = "proxy_check",
            covariate = proxy_df$covariate,
            term = paste0("Score vs ", proxy_df$covariate),
            stratum = NA_character_,
            n = proxy_df$n,
            nEvents = NA_integer_,
            metricName = proxy_df$metricName,
            estimate = proxy_df$strength,
            lower95 = NA_real_,
            upper95 = NA_real_,
            pValue = proxy_df$pValue,
            qValue = proxy_df$qValue,
            estimator = proxy_df$test,
            stringsAsFactors = FALSE
        )
    }
    if (is.data.frame(sub_df) && nrow(sub_df) > 0L) {
        out_rows[[length(out_rows) + 1L]] <- data.frame(
            section = "subgroup",
            covariate = sub_df$covariate,
            term = paste0(sub_df$covariate, " [", sub_df$stratum, "]"),
            stratum = sub_df$stratum,
            n = sub_df$n,
            nEvents = sub_df$nEvents,
            metricName = sub_df$primaryMetricName,
            estimate = sub_df$primaryMetric,
            lower95 = sub_df$lower95,
            upper95 = sub_df$upper95,
            pValue = NA_real_,
            qValue = NA_real_,
            estimator = sub_df$status,
            stringsAsFactors = FALSE
        )
    }
    if (length(out_rows) == 0L) {
        return(data.frame(section = character(0), covariate = character(0), term = character(0), stringsAsFactors = FALSE))
    }
    res_df <- do.call(rbind, out_rows)
    rownames(res_df) <- NULL
    res_df
}

conf_run_audit <- function(resolved, covariates_req, include_predictors = FALSE, score_scale = "sd",
                           robust_se = TRUE, stratify_numeric = "median", cache_key, cache_dir) {
    warnings_vec <- as.character(resolved$warnings %||% character(0))
    if (!is.null(resolved$alignmentWarning) && nzchar(resolved$alignmentWarning)) {
        warnings_vec <- c(warnings_vec, resolved$alignmentWarning)
    }
    if (isTRUE(resolved$isPermutedNull)) {
        warnings_vec <- c(warnings_vec, "Notice: this model was trained on a permuted-label null control dataset (data_source = 3). Regression associations reflect null baseline behavior only.")
    }

    cov_req_chr <- unique_or_empty(unlist(covariates_req, use.names = FALSE))
    if (length(cov_req_chr) < 1L || length(cov_req_chr) > 8L) {
        conf_stop_http(422L, "Select between 1 and 8 covariates for the multivariable confounder audit.")
    }

    profiles <- conf_profile_covariates(resolved)
    prof_by_key <- stats::setNames(profiles, vapply(profiles, `[[`, character(1), "key"))
    prof_by_lbl <- stats::setNames(profiles, vapply(profiles, `[[`, character(1), "label"))

    sel_keys <- character(0)
    has_pred_overlap <- FALSE
    for (tok in cov_req_chr) {
        pr <- if (tok %in% names(prof_by_key)) prof_by_key[[tok]] else if (tok %in% names(prof_by_lbl)) prof_by_lbl[[tok]] else NULL
        if (is.null(pr)) {
            conf_stop_http(422L, sprintf("Covariate '%s' is not available in the aligned dataset.", tok))
        }
        if (identical(pr$status, "excluded")) {
            conf_stop_http(422L, sprintf("Covariate '%s' cannot be modeled (reason: %s).", pr$label, pr$excludeReason %||% "excluded"))
        }
        if (isTRUE(pr$isPredictor)) {
            if (!isTRUE(include_predictors)) {
                conf_stop_http(422L, sprintf("Covariate '%s' is already a predictor inside the trained model. Set includePredictors = true to adjust for it explicitly.", pr$label))
            }
            has_pred_overlap <- TRUE
        }
        sel_keys <- unique(c(sel_keys, pr$key))
    }
    if (has_pred_overlap) {
        warnings_vec <- c(warnings_vec, "One or more selected covariates were used as input predictors during model training; adjusted coefficients may show attenuation from over-adjustment or collinearity.")
    }

    n_total <- resolved$nTotal
    cat_limit <- conf_cat_cardinality_limit(n_total)
    mode_str <- resolved$outcomeMode
    score_all <- suppressWarnings(as.numeric(resolved$score))
    truth_all <- resolved$truth
    time_all <- resolved$time

    # Guard flat score across all valid outcome/score rows
    base_ok <- is.finite(score_all) & is.finite(truth_all)
    if (identical(mode_str, "survival")) {
        base_ok <- base_ok & is.finite(time_all) & time_all > 0
    }
    s_fin <- score_all[base_ok]
    if (length(s_fin) < 2L || length(unique(s_fin)) < 2L || stats::sd(s_fin) < 1e-10) {
        flat_msg <- "Model score is constant (zero variance) across evaluated samples; multivariable independence regression cannot be estimated."
        warnings_vec <- unique(c(warnings_vec, flat_msg))
        return(list(
            source = resolved$source,
            modelID = resolved$modelID,
            modelLabel = resolved$modelLabel,
            resampleID = resolved$resampleID,
            isPermutedNull = isTRUE(resolved$isPermutedNull),
            alignmentMode = resolved$alignmentMode,
            alignmentWarning = resolved$alignmentWarning,
            outcomeMode = mode_str,
            outcomeColumn = resolved$outcomeColumn,
            outcomeDisplay = resolved$outcomeDisplay,
            timeColumn = resolved$timeColumn,
            timeDisplay = resolved$timeDisplay,
            classes = I(as.character(resolved$classes)),
            positiveClass = resolved$positiveClass,
            referenceClass = resolved$referenceClass,
            scoreColumn = resolved$scoreColumn,
            scoreType = resolved$scoreType,
            scoreLabel = resolved$scoreLabel,
            scoreScale = score_scale,
            scoreUnit = NULL,
            isFlatScore = TRUE,
            warning = flat_msg,
            nTotal = as.integer(n_total),
            nComplete = as.integer(sum(base_ok)),
            nDroppedMissing = as.integer(n_total - sum(base_ok)),
            nEvents = if (mode_str %in% c("classification", "survival")) as.integer(sum(truth_all[base_ok] == 1L)) else NULL,
            epv = NULL,
            estimator = NULL,
            verdict = "flat_score",
            headline = flat_msg,
            aliasedTerms = I(character(0)),
            missingnessByCovariate = data.frame(),
            unadjustedTerms = data.frame(),
            adjustedTerms = data.frame(),
            scoreSummary = NULL,
            nestedModels = NULL,
            collinearity = data.frame(),
            proxyChecks = data.frame(),
            subgroups = data.frame(),
            plotSvgHash = NULL,
            plotSvg = NULL,
            plotPng = NULL,
            plotAsset = NULL,
            plotPngDataUri = NULL,
            saveCsvHash = NULL,
            warnings = I(as.character(warnings_vec))
        ))
    }

    # Parse covariates & compute per-covariate missingness
    parsed_covs <- list()
    miss_rows <- list()
    complete_mask <- base_ok
    for (ck in sel_keys) {
        pr <- prof_by_key[[ck]]
        raw_v <- resolved$covDf[[ck]]
        cleaned <- conf_clean_chr_vec(raw_v)
        if (identical(pr$dataType, "numeric")) {
            vec <- suppressWarnings(as.numeric(cleaned))
            vec[!is.finite(vec)] <- NA_real_
            na_m <- is.na(vec)
        } else {
            vec <- cleaned
            na_m <- is.na(vec)
            u_cat <- unique(vec[!na_m])
            if (length(u_cat) > cat_limit) {
                conf_stop_http(422L, sprintf("Categorical covariate '%s' exceeds maximum allowed cardinality (%d > %d).", pr$label, length(u_cat), cat_limit))
            }
        }
        parsed_covs[[ck]] <- list(key = ck, label = pr$label, dataType = pr$dataType, isPredictor = pr$isPredictor, vec = vec)
        miss_rows[[length(miss_rows) + 1L]] <- data.frame(
            key = ck,
            label = pr$label,
            naCount = as.integer(sum(na_m)),
            naPct = round(100.0 * sum(na_m) / max(1L, n_total), 2),
            stringsAsFactors = FALSE
        )
        complete_mask <- complete_mask & !na_m
    }
    miss_df <- do.call(rbind, miss_rows)
    n_complete <- as.integer(sum(complete_mask))
    n_dropped <- as.integer(n_total - n_complete)
    if (n_dropped > 0L) {
        warnings_vec <- c(warnings_vec, sprintf("Dropped %d of %d rows due to missing score, outcome, or covariate values (complete-case n = %d).", n_dropped, n_total, n_complete))
    }
    if (n_complete < 6L) {
        conf_stop_http(422L, sprintf("Too few complete cases (%d) remaining after listwise removal of missing values (minimum 6 required).", n_complete))
    }

    raw_score_cc <- score_all[complete_mask]
    s_sd <- stats::sd(raw_score_cc)
    if (!is.finite(s_sd) || s_sd < 1e-10 || length(unique(raw_score_cc)) < 2L) {
        flat_msg <- "Model score is constant (zero variance) across the complete-case subset; adjust selected covariates or reduce missingness."
        warnings_vec <- unique(c(warnings_vec, flat_msg))
        return(list(
            source = resolved$source,
            modelID = resolved$modelID,
            modelLabel = resolved$modelLabel,
            resampleID = resolved$resampleID,
            isPermutedNull = isTRUE(resolved$isPermutedNull),
            alignmentMode = resolved$alignmentMode,
            alignmentWarning = resolved$alignmentWarning,
            outcomeMode = mode_str,
            outcomeColumn = resolved$outcomeColumn,
            outcomeDisplay = resolved$outcomeDisplay,
            isFlatScore = TRUE,
            warning = flat_msg,
            nTotal = as.integer(n_total),
            nComplete = n_complete,
            nDroppedMissing = n_dropped,
            missingnessByCovariate = miss_df,
            unadjustedTerms = data.frame(),
            adjustedTerms = data.frame(),
            collinearity = data.frame(),
            proxyChecks = data.frame(),
            subgroups = data.frame(),
            plotSvgHash = NULL,
            plotSvg = NULL,
            plotPng = NULL,
            plotAsset = NULL,
            plotPngDataUri = NULL,
            saveCsvHash = NULL,
            warnings = I(as.character(warnings_vec))
        ))
    }

    score_scaled <- if (identical(score_scale, "sd")) {
        (raw_score_cc - mean(raw_score_cc)) / s_sd
    } else {
        raw_score_cc
    }
    score_unit <- if (identical(score_scale, "sd")) sprintf("per 1 SD = %.4g", s_sd) else "per 1 raw unit"

    y_cc <- truth_all[complete_mask]
    t_cc <- if (!is.null(time_all)) pmax(as.numeric(time_all[complete_mask]), 1e-5) else NULL
    n_events <- NULL
    if (identical(mode_str, "classification")) {
        y_cc <- as.integer(y_cc)
        n_pos <- as.integer(sum(y_cc == 1L))
        n_neg <- as.integer(sum(y_cc == 0L))
        n_events <- n_pos
        if (n_pos < 2L || n_neg < 2L) {
            conf_stop_http(422L, sprintf("At least 2 observations per binary outcome group are required among complete cases (found %d positive, %d reference).", n_pos, n_neg))
        }
    } else if (identical(mode_str, "survival")) {
        y_cc <- as.integer(y_cc)
        n_events <- as.integer(sum(y_cc == 1L))
        if (n_events < 2L) {
            conf_stop_http(422L, sprintf("At least 2 observed survival events are required among complete cases (found %d).", n_events))
        }
    } else {
        y_cc <- as.numeric(y_cc)
        if (!is.finite(stats::sd(y_cc)) || stats::sd(y_cc) < 1e-10) {
            conf_stop_http(422L, "Continuous outcome has zero variance across complete cases.")
        }
    }

    # Build sanitized local modeling frame with synthetic column symbols (.__score, .__y, .__cov1, ...)
    mdf <- data.frame(.__score = as.numeric(score_scaled), stringsAsFactors = FALSE)
    if (identical(mode_str, "survival")) {
        mdf$.__time <- t_cc
        mdf$.__event <- y_cc
    } else {
        mdf$.__y <- y_cc
    }

    cov_syms <- character(0)
    cov_info_list <- list()
    p_df <- 1L
    c_idx <- 0L
    for (ck in sel_keys) {
        pc <- parsed_covs[[ck]]
        v_sub <- pc$vec[complete_mask]
        if (identical(pc$dataType, "numeric")) {
            if (length(unique(v_sub)) < 2L || !is.finite(stats::sd(v_sub)) || stats::sd(v_sub) < 1e-12) {
                warnings_vec <- c(warnings_vec, sprintf("Covariate '%s' became constant after complete-case filtering and was omitted.", pc$label))
                next
            }
            c_idx <- c_idx + 1L
            sym <- paste0(".__cov", c_idx)
            mdf[[sym]] <- as.numeric(v_sub)
            cov_syms <- c(cov_syms, sym)
            cov_info_list[[sym]] <- list(key = ck, label = pc$label, dataType = "numeric", refLevel = NULL)
            p_df <- p_df + 1L
        } else {
            tbl <- sort(table(v_sub), decreasing = TRUE)
            if (length(tbl) < 2L) {
                warnings_vec <- c(warnings_vec, sprintf("Covariate '%s' collapsed to a single category after complete-case filtering and was omitted.", pc$label))
                next
            }
            lvls <- names(tbl)
            c_idx <- c_idx + 1L
            sym <- paste0(".__cov", c_idx)
            mdf[[sym]] <- factor(v_sub, levels = lvls)
            cov_syms <- c(cov_syms, sym)
            cov_info_list[[sym]] <- list(key = ck, label = pc$label, dataType = "categorical", refLevel = lvls[1L])
            p_df <- p_df + (length(lvls) - 1L)
        }
    }
    if (length(cov_syms) == 0L) {
        conf_stop_http(422L, "None of the selected covariates retained at least 2 unique values after complete-case filtering.")
    }

    eff_n_for_epv <- if (identical(mode_str, "classification")) {
        min(sum(y_cc == 1L), sum(y_cc == 0L))
    } else if (identical(mode_str, "survival")) {
        sum(y_cc == 1L)
    } else {
        n_complete
    }
    epv_val <- as.numeric(eff_n_for_epv) / max(1.0, as.numeric(p_df))
    if (n_complete < 15L) {
        warnings_vec <- c(warnings_vec, sprintf("Small complete-case sample size (n = %d < 15); multivariable confidence intervals and p-values should be interpreted cautiously.", n_complete))
    }
    if (epv_val < 5.0) {
        warnings_vec <- c(warnings_vec, sprintf("Low events-per-parameter ratio (EPV = %.2f < 5; %d events / %d df); consider selecting fewer covariates.", epv_val, as.integer(eff_n_for_epv), as.integer(p_df)))
    }

    # Safe collinearity alias detection prior to primary modeling
    aliased_terms <- character(0)
    tmp_al <- mdf[, c(".__score", cov_syms), drop = FALSE]
    tmp_al$.__tmp_y <- seq_len(nrow(tmp_al))
    al_obj <- suppressWarnings(tryCatch(
        stats::alias(stats::lm(stats::reformulate(c(".__score", cov_syms), response = ".__tmp_y"), data = tmp_al)),
        error = function(e) NULL
    ))
    if (!is.null(al_obj) && is.matrix(al_obj$Complete) && nrow(al_obj$Complete) > 0L) {
        aliased_terms <- vapply(rownames(al_obj$Complete), function(rn) conf_pretty_term(rn, cov_info_list, score_unit)$term, character(1))
        warnings_vec <- c(warnings_vec, sprintf("Detected linearly dependent (aliased) term(s): %s.", paste(aliased_terms, collapse = ", ")))
    }

    rhs_full <- c(".__score", cov_syms)
    rhs_cov <- cov_syms
    unadj_list <- list()
    adj_df <- data.frame()
    estimator_main <- NULL
    nested_models <- list()
    primary_inc_p <- NA_real_
    subtitle_txt <- ""

    if (identical(mode_str, "classification")) {
        f_score <- conf_fit_binomial(".__score", mdf)
        unadj_list[[1L]] <- conf_tidy_glm(f_score, cov_info_list, score_unit)
        for (sy in cov_syms) {
            fk <- conf_fit_binomial(sy, mdf)
            unadj_list[[length(unadj_list) + 1L]] <- conf_tidy_glm(fk, cov_info_list, score_unit)
        }
        f_cov <- conf_fit_binomial(rhs_cov, mdf)
        f_full <- conf_fit_binomial(rhs_full, mdf)
        fit_full_obj <- f_full$fit
        estimator_main <- f_full$estimator
        adj_df <- conf_tidy_glm(f_full, cov_info_list, score_unit)
        if (isTRUE(f_full$used_fallback)) {
            warnings_vec <- c(warnings_vec, "Quasi-complete or complete separation detected in standard logistic regression; automatically refit using weakly informative Bayesian logistic regression (arm::bayesglm).")
        }

        lr_p <- tryCatch({
            if (!isTRUE(f_full$used_fallback) && !isTRUE(f_cov$used_fallback)) {
                an <- suppressWarnings(stats::anova(f_cov$fit, f_full$fit, test = "Chisq"))
                as.numeric(an[2L, "Pr(>Chi)"])
            } else if (!is.null(f_cov$fit_ml) && !is.null(f_full$fit_ml) &&
                       is.finite(stats::deviance(f_cov$fit_ml)) && is.finite(stats::deviance(f_full$fit_ml))) {
                df_d <- max(1L, as.integer(round(stats::df.residual(f_cov$fit_ml) - stats::df.residual(f_full$fit_ml))))
                stats::pchisq(max(0.0, stats::deviance(f_cov$fit_ml) - stats::deviance(f_full$fit_ml)), df = df_d, lower.tail = FALSE)
            } else {
                df_d <- max(1L, as.integer(round(stats::df.residual(f_cov$fit) - stats::df.residual(f_full$fit))))
                stats::pchisq(max(0.0, stats::deviance(f_cov$fit) - stats::deviance(f_full$fit)), df = df_d, lower.tail = FALSE)
            }
        }, error = function(e) NA_real_)

        p_sc <- suppressWarnings(as.numeric(stats::predict(f_score$fit, type = "response")))
        p_cv <- suppressWarnings(as.numeric(stats::predict(f_cov$fit, type = "response")))
        p_fl <- suppressWarnings(as.numeric(stats::predict(f_full$fit, type = "response")))
        rc_sc <- conf_compute_roc_ci(y_cc, p_sc)
        rc_cv <- conf_compute_roc_ci(y_cc, p_cv)
        rc_fl <- conf_compute_roc_ci(y_cc, p_fl)
        delta_auc <- if (!is.null(rc_fl$value) && !is.null(rc_cv$value)) conf_round_scalar(rc_fl$value - rc_cv$value, 5L) else NULL
        delta_p <- if (!is.null(rc_cv$roc) && !is.null(rc_fl$roc)) {
            suppressMessages(tryCatch(
                as.numeric(pROC::roc.test(rc_cv$roc, rc_fl$roc, method = "delong", paired = TRUE, quiet = TRUE)$p.value),
                error = function(e) NA_real_
            ))
        } else {
            NA_real_
        }

        multinom_lr_p <- NULL
        if (length(resolved$classes) > 2L && !is.null(resolved$truthMulticlass)) {
            mdf_mn <- mdf[, rhs_full, drop = FALSE]
            mdf_mn$.__ymn <- droplevels(resolved$truthMulticlass[complete_mask])
            if (nlevels(mdf_mn$.__ymn) > 2L) {
                multinom_lr_p <- tryCatch({
                    mc_fit <- NULL
                    mf_fit <- NULL
                    utils::capture.output({
                        mc_fit <- suppressWarnings(nnet::multinom(stats::reformulate(rhs_cov, response = ".__ymn"), data = mdf_mn, trace = FALSE))
                        mf_fit <- suppressWarnings(nnet::multinom(stats::reformulate(rhs_full, response = ".__ymn"), data = mdf_mn, trace = FALSE))
                    })
                    df_m <- max(1.0, as.numeric(mf_fit$edf - mc_fit$edf))
                    conf_round_scalar(stats::pchisq(max(0.0, mc_fit$deviance - mf_fit$deviance), df = df_m, lower.tail = FALSE), 8L)
                }, error = function(e) NULL)
            }
        }

        nested_models <- list(
            metricName = "AUROC",
            scoreOnly = list(value = rc_sc$value, lower95 = rc_sc$lower95, upper95 = rc_sc$upper95),
            covariatesOnly = list(value = rc_cv$value, lower95 = rc_cv$lower95, upper95 = rc_cv$upper95),
            combined = list(value = rc_fl$value, lower95 = rc_fl$lower95, upper95 = rc_fl$upper95),
            deltaMetric = delta_auc,
            deltaPValue = if (is.finite(delta_p)) delta_p else NULL,
            lrPValue = if (is.finite(lr_p)) lr_p else NULL,
            multinomialLrPValue = multinom_lr_p,
            note = "Likelihood-ratio test (lrPValue) is the primary test of incremental nested value; paired DeLong AUC deltaPValue is reported as a companion metric."
        )
        primary_inc_p <- if (is.finite(lr_p)) lr_p else delta_p
        subtitle_txt <- sprintf(
            "n = %d (%d events) | Outcome: %s vs %s | Delta AUROC = %s | LRT p = %s",
            n_complete, n_events, resolved$positiveClass, resolved$referenceClass,
            if (!is.null(delta_auc)) sprintf("%+.3f", delta_auc) else "NA",
            conf_fmt_p(lr_p)
        )
    } else if (identical(mode_str, "regression")) {
        f_score <- stats::lm(stats::reformulate(".__score", response = ".__y"), data = mdf)
        unadj_list[[1L]] <- conf_tidy_lm(f_score, cov_info_list, score_unit, robust_se = robust_se)
        for (sy in cov_syms) {
            fk <- stats::lm(stats::reformulate(sy, response = ".__y"), data = mdf)
            unadj_list[[length(unadj_list) + 1L]] <- conf_tidy_lm(fk, cov_info_list, score_unit, robust_se = robust_se)
        }
        f_cov <- stats::lm(stats::reformulate(rhs_cov, response = ".__y"), data = mdf)
        fit_full_obj <- stats::lm(stats::reformulate(rhs_full, response = ".__y"), data = mdf)
        adj_df <- conf_tidy_lm(fit_full_obj, cov_info_list, score_unit, robust_se = robust_se)
        estimator_main <- if (nrow(adj_df) > 0L) as.character(adj_df$estimator[1L]) else "ols"

        sm_sc <- summary(f_score)
        sm_cv <- summary(f_cov)
        sm_fl <- summary(fit_full_obj)
        rss_cv <- sum(stats::residuals(f_cov)^2)
        rss_fl <- sum(stats::residuals(fit_full_obj)^2)
        partial_r2 <- if (is.finite(rss_cv) && rss_cv > 0) max(0.0, min(1.0, (rss_cv - rss_fl) / rss_cv)) else NA_real_
        delta_r2 <- as.numeric(sm_fl$adj.r.squared) - as.numeric(sm_cv$adj.r.squared)
        an_f <- suppressWarnings(tryCatch(stats::anova(f_cov, fit_full_obj), error = function(e) NULL))
        delta_p <- if (!is.null(an_f) && nrow(an_f) >= 2L && "Pr(>F)" %in% names(an_f)) suppressWarnings(as.numeric(an_f[2L, "Pr(>F)"])) else NA_real_

        nested_models <- list(
            metricName = "Adjusted R^2",
            scoreOnly = list(value = conf_round_scalar(sm_sc$adj.r.squared, 5L), rawR2 = conf_round_scalar(sm_sc$r.squared, 5L), lower95 = NULL, upper95 = NULL),
            covariatesOnly = list(value = conf_round_scalar(sm_cv$adj.r.squared, 5L), rawR2 = conf_round_scalar(sm_cv$r.squared, 5L), lower95 = NULL, upper95 = NULL),
            combined = list(value = conf_round_scalar(sm_fl$adj.r.squared, 5L), rawR2 = conf_round_scalar(sm_fl$r.squared, 5L), lower95 = NULL, upper95 = NULL),
            partialR2 = conf_round_scalar(partial_r2, 5L),
            deltaMetric = conf_round_scalar(delta_r2, 5L),
            deltaPValue = if (is.finite(delta_p)) delta_p else NULL,
            lrPValue = NULL
        )
        primary_inc_p <- delta_p
        subtitle_txt <- sprintf(
            "n = %d | Outcome: %s | Delta Adj R^2 = %s | Partial R^2 = %s | F-test p = %s",
            n_complete, resolved$outcomeDisplay %||% "outcome",
            if (is.finite(delta_r2)) sprintf("%+.3f", delta_r2) else "NA",
            if (is.finite(partial_r2)) sprintf("%.3f", partial_r2) else "NA",
            conf_fmt_p(delta_p)
        )
    } else {
        surv_resp <- quote(survival::Surv(.__time, .__event))
        fit_cox_safe <- function(rhs) {
            cf <- suppressWarnings(tryCatch(
                survival::coxph(stats::reformulate(rhs, response = surv_resp), data = mdf, ties = "efron"),
                error = function(e) NULL
            ))
            if (is.null(cf)) conf_stop_http(422L, "Cox proportional-hazards model failed to converge for the selected covariates.")
            cf
        }
        f_score <- fit_cox_safe(".__score")
        unadj_list[[1L]] <- conf_tidy_cox(f_score, cov_info_list, score_unit)
        for (sy in cov_syms) {
            fk <- fit_cox_safe(sy)
            unadj_list[[length(unadj_list) + 1L]] <- conf_tidy_cox(fk, cov_info_list, score_unit)
        }
        f_cov <- fit_cox_safe(rhs_cov)
        fit_full_obj <- fit_cox_safe(rhs_full)
        adj_df <- conf_tidy_cox(fit_full_obj, cov_info_list, score_unit)
        estimator_main <- "coxph_efron"

        ll_cv <- suppressWarnings(as.numeric(f_cov$loglik[2L]))
        ll_fl <- suppressWarnings(as.numeric(fit_full_obj$loglik[2L]))
        df_c <- max(1L, as.integer(sum(!is.na(stats::coef(fit_full_obj))) - sum(!is.na(stats::coef(f_cov)))))
        lr_p <- if (is.finite(ll_cv) && is.finite(ll_fl)) stats::pchisq(max(0.0, 2.0 * (ll_fl - ll_cv)), df = df_c, lower.tail = FALSE) else NA_real_

        lp_sc <- suppressWarnings(as.numeric(stats::predict(f_score, type = "lp")))
        lp_cv <- suppressWarnings(as.numeric(stats::predict(f_cov, type = "lp")))
        lp_fl <- suppressWarnings(as.numeric(stats::predict(fit_full_obj, type = "lp")))
        c_sc <- conf_compute_cindex_ci(t_cc, y_cc, lp_sc)
        c_cv <- conf_compute_cindex_ci(t_cc, y_cc, lp_cv)
        c_fl <- conf_compute_cindex_ci(t_cc, y_cc, lp_fl)
        delta_c <- if (!is.null(c_fl$value) && !is.null(c_cv$value)) conf_round_scalar(c_fl$value - c_cv$value, 5L) else NULL

        ph_p <- suppressWarnings(tryCatch({
            zp <- survival::cox.zph(fit_full_obj)
            as.numeric(zp$table["GLOBAL", "p"])
        }, error = function(e) NA_real_))
        if (is.finite(ph_p) && ph_p < 0.05) {
            warnings_vec <- c(warnings_vec, sprintf("Proportional-hazards global Schoenfeld test was significant (p = %s); hazard ratios reflect average effects over follow-up.", conf_fmt_p(ph_p)))
        }

        nested_models <- list(
            metricName = "CIndex",
            scoreOnly = c_sc,
            covariatesOnly = c_cv,
            combined = c_fl,
            deltaMetric = delta_c,
            deltaPValue = if (is.finite(lr_p)) lr_p else NULL,
            lrPValue = if (is.finite(lr_p)) lr_p else NULL,
            phGlobalPValue = if (is.finite(ph_p)) ph_p else NULL
        )
        primary_inc_p <- lr_p
        subtitle_txt <- sprintf(
            "n = %d (%d events) | Delta C-Index = %s | LRT p = %s | PH global p = %s",
            n_complete, n_events,
            if (!is.null(delta_c)) sprintf("%+.3f", delta_c) else "NA",
            conf_fmt_p(lr_p),
            conf_fmt_p(ph_p)
        )
    }

    unadj_df <- conf_apply_bh(do.call(rbind, Filter(function(d) is.data.frame(d) && nrow(d) > 0L, unadj_list)))
    adj_df <- conf_apply_bh(adj_df)
    rownames(unadj_df) <- NULL
    rownames(adj_df) <- NULL

    collin_df <- conf_compute_collinearity(fit_full_obj, cov_info_list, score_unit)
    proxy_df <- conf_compute_proxy_checks(mdf, cov_syms, cov_info_list)
    sub_df <- conf_compute_subgroups(raw_score_cc, y_cc, t_cc, mdf, cov_syms, cov_info_list, mode_str, stratify_numeric = stratify_numeric)

    u_sc_row <- if (nrow(unadj_df) > 0L && any(unadj_df$isModelScore)) as.list(unadj_df[which(unadj_df$isModelScore)[1L], , drop = FALSE]) else NULL
    a_sc_row <- if (nrow(adj_df) > 0L && any(adj_df$isModelScore)) as.list(adj_df[which(adj_df$isModelScore)[1L], , drop = FALSE]) else NULL
    atten_pct <- NULL
    if (!is.null(u_sc_row) && !is.null(a_sc_row) && is.finite(u_sc_row$logEstimate) && is.finite(a_sc_row$logEstimate) && abs(u_sc_row$logEstimate) > 1e-8) {
        atten_pct <- conf_round_scalar(100.0 * (u_sc_row$logEstimate - a_sc_row$logEstimate) / u_sc_row$logEstimate, 2L)
    }
    u_p <- if (!is.null(u_sc_row)) suppressWarnings(as.numeric(u_sc_row$pValue)[1L]) else NA_real_
    a_p <- if (!is.null(a_sc_row)) suppressWarnings(as.numeric(a_sc_row$pValue)[1L]) else NA_real_
    verdict <- if (is.finite(a_p) && a_p < 0.05 && is.finite(primary_inc_p) && primary_inc_p < 0.05) {
        "independent"
    } else if (is.finite(a_p) && a_p < 0.05) {
        "marginal"
    } else if (is.finite(u_p) && u_p < 0.05) {
        "attenuated"
    } else {
        "not_significant"
    }
    eff_sym <- if (identical(mode_str, "classification")) "OR" else if (identical(mode_str, "survival")) "HR" else "beta"
    headline <- switch(
        verdict,
        independent = sprintf("Model score remains independently associated after adjustment (%s = %.3f, p = %s; incremental p = %s).", eff_sym, a_sc_row$estimate, conf_fmt_p(a_p), conf_fmt_p(primary_inc_p)),
        marginal = sprintf("Adjusted model score reaches p = %s (%s = %.3f), while nested incremental test p = %s.", conf_fmt_p(a_p), eff_sym, a_sc_row$estimate, conf_fmt_p(primary_inc_p)),
        attenuated = sprintf("Unadjusted signal (p = %s) is attenuated after covariate adjustment (%s = %.3f, p = %s).", conf_fmt_p(u_p), eff_sym, a_sc_row$estimate, conf_fmt_p(a_p)),
        sprintf("Model score is not significantly associated in adjusted analysis (p = %s).", conf_fmt_p(a_p))
    )

    plot_res <- conf_render_forest_plot(unadj_df, adj_df, mode_str, subtitle_txt, resolved$modelLabel, cache_key, cache_dir)
    csv_hash <- paste0("conf_audit_", cache_key)
    csv_path <- file.path(cache_dir, paste0(csv_hash, ".csv"))
    export_df <- conf_build_export_df(unadj_df, adj_df, proxy_df, sub_df)
    conf_atomic_write_csv(export_df, csv_path)

    list(
        source = resolved$source,
        modelID = resolved$modelID,
        modelLabel = resolved$modelLabel,
        resampleID = resolved$resampleID,
        isPermutedNull = isTRUE(resolved$isPermutedNull),
        alignmentMode = resolved$alignmentMode,
        alignmentWarning = resolved$alignmentWarning,
        outcomeMode = mode_str,
        outcomeColumn = resolved$outcomeColumn,
        outcomeDisplay = resolved$outcomeDisplay,
        timeColumn = resolved$timeColumn,
        timeDisplay = resolved$timeDisplay,
        classes = I(as.character(resolved$classes)),
        positiveClass = resolved$positiveClass,
        referenceClass = resolved$referenceClass,
        scoreColumn = resolved$scoreColumn,
        scoreType = resolved$scoreType,
        scoreLabel = resolved$scoreLabel,
        scoreScale = score_scale,
        scoreUnit = score_unit,
        robustSE = isTRUE(robust_se && identical(mode_str, "regression")),
        stratifyNumeric = stratify_numeric,
        selectedCovariates = I(as.character(sel_keys)),
        isFlatScore = FALSE,
        warning = NULL,
        nTotal = as.integer(n_total),
        nComplete = n_complete,
        nDroppedMissing = n_dropped,
        nEvents = n_events,
        epv = conf_round_scalar(epv_val, 3L),
        estimator = estimator_main,
        verdict = verdict,
        headline = headline,
        aliasedTerms = I(as.character(aliased_terms)),
        missingnessByCovariate = miss_df,
        unadjustedTerms = unadj_df,
        adjustedTerms = adj_df,
        scoreSummary = list(
            unadjusted = u_sc_row,
            adjusted = a_sc_row,
            attenuationPct = atten_pct
        ),
        nestedModels = nested_models,
        collinearity = collin_df,
        proxyChecks = proxy_df,
        subgroups = sub_df,
        plotSvgHash = plot_res$svgHash,
        plotSvg = plot_res$svg,
        plotPng = plot_res$png,
        plotAsset = plot_res$asset,
        plotPngDataUri = NULL,
        saveCsvHash = if (file.exists(csv_path)) csv_hash else NULL,
        warnings = I(unique(as.character(warnings_vec)))
    )
}
