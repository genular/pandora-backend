# Exploratory batch & metadata variance audit HTTP endpoint (Point 2B)

.bv_parse_scalar_str <- function(val, default = NULL) {
    if (is.null(val) || length(val) == 0L) return(default)
    v <- unlist(val, use.names = FALSE)
    if (length(v) == 0L || is.na(v[1L])) return(default)
    s <- trimws(as.character(v[1L]))
    if (!nzchar(s)) return(default)
    s
}

.bv_parse_chr_vec <- function(val) {
    if (is.null(val) || length(val) == 0L) return(character(0))
    if (is.character(val) && length(val) == 1L && grepl("^\\s*\\[", val)) {
        val <- tryCatch(jsonlite::fromJSON(val, simplifyVector = TRUE), error = function(e) character(0))
    }
    v <- trimws(as.character(unlist(val, use.names = FALSE)))
    v <- v[!is.na(v) & nzchar(v)]
    unique(v)
}

.bv_parse_bool <- function(val, default = FALSE) {
    if (is.null(val) || length(val) == 0L) return(isTRUE(default))
    v <- unlist(val, use.names = FALSE)[1L]
    if (is.na(v)) return(isTRUE(default))
    if (is.logical(v)) return(isTRUE(v))
    if (is.numeric(v)) return(v != 0)
    tolower(trimws(as.character(v))) %in% c("true", "1", "yes", "y", "on")
}

.bv_parse_int_clamped <- function(val, default, min_v, max_v) {
    if (is.null(val) || length(val) == 0L) return(as.integer(default))
    v <- suppressWarnings(as.integer(unlist(val, use.names = FALSE)[1L]))
    if (is.na(v)) return(as.integer(default))
    as.integer(max(min_v, min(max_v, v)))
}

.bv_atomic_save_rds <- function(obj, path) {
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

.bv_apply_header_map <- function(dataset, details_str) {
    cur_names <- names(dataset)
    new_names <- cur_names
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

    alias_keys <- character(0)
    alias_vals <- character(0)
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
        mi_o <- match(cur_names, orig_vec)
        has_mo <- !is.na(mi_o)
        if (any(has_mo)) {
            add_alias(remap_vec[mi_o[has_mo]], new_names[has_mo])
            add_alias(trimws(remap_vec[mi_o[has_mo]]), new_names[has_mo])
        }
    }

    names(alias_vals) <- alias_keys
    names(dataset) <- new_names
    list(dataset = dataset, alias_map = alias_vals)
}

.bv_resolve_col <- function(col_name, alias_map, valid_cols) {
    if (is.null(col_name) || length(col_name) == 0L || is.na(col_name[1L])) return(NULL)
    rk <- as.character(col_name[1L])
    if (rk %in% valid_cols) return(rk)
    if (rk %in% names(alias_map)) return(unname(alias_map[[rk]]))
    tk <- trimws(rk)
    if (tk %in% valid_cols) return(tk)
    if (tk %in% names(alias_map)) return(unname(alias_map[[tk]]))
    NULL
}

.bv_resolve_vec <- function(vec, alias_map, valid_cols) {
    out <- character(0)
    missing <- character(0)
    for (item in vec) {
        r <- .bv_resolve_col(item, alias_map, valid_cols)
        if (is.null(r)) {
            missing <- c(missing, item)
        } else if (!(r %in% out)) {
            out <- c(out, r)
        }
    }
    list(resolved = out, missing = missing)
}

#* Exploratory batch & metadata variance audit (PVCA-lite, marginal PERMANOVA, confounding & ComBat preview)
#' @post /plots/editing/batch/variance-audit
pandora$handle$plots$editing$batch$varianceAudit <- function(req, res, ...) {
    raw_body <- if (!is.null(req$postBody) && is.character(req$postBody) && length(req$postBody) >= 1L && nzchar(req$postBody[1L])) {
        req$postBody[1L]
    } else {
        NULL
    }
    payload <- if (!is.null(raw_body)) {
        tryCatch(jsonlite::fromJSON(raw_body, simplifyVector = FALSE), error = function(e) NULL)
    } else {
        list(...)
    }
    if (is.null(payload) || !is.list(payload)) {
        res$status <- 400L
        return(list(success = FALSE, message = "Invalid JSON request body."))
    }

    # Fail-closed authentication check
    req_uid <- suppressWarnings(as.integer(if (!is.null(req$uid)) req$uid else NA_integer_)[1L])
    if (is.na(req_uid) || req_uid <= 0L) {
        res$status <- 401L
        return(list(success = FALSE, message = "Authentication required."))
    }

    selectedFileID <- suppressWarnings(as.integer(unlist(payload$selectedFileID, use.names = FALSE))[1L])
    if (is.na(selectedFileID) || selectedFileID <= 0L) {
        res$status <- 400L
        return(list(success = FALSE, message = "A valid positive selectedFileID is required."))
    }

    factor_raw <- .bv_parse_chr_vec(payload$factorColumns)
    if (length(factor_raw) < 1L || length(factor_raw) > 8L) {
        res$status <- 400L
        return(list(success = FALSE, message = "factorColumns must contain between 1 and 8 column names."))
    }

    preview_method <- tolower(.bv_parse_scalar_str(payload$previewMethod, "eb_combat"))
    allowed_methods <- c("none", "eb_combat", "location_only", "ols_residualize", "combat_plus_ols")
    if (!(preview_method %in% allowed_methods)) {
        res$status <- 400L
        return(list(success = FALSE, message = "previewMethod must be one of: none, eb_combat, location_only, ols_residualize, combat_plus_ols."))
    }

    permutations <- .bv_parse_int_clamped(payload$permutations, 199L, 0L, 999L)
    include_preview <- .bv_parse_bool(payload$includePreview, TRUE)
    max_preview_pts <- .bv_parse_int_clamped(payload$maxPreviewPoints, 2500L, 50L, 5000L)
    max_permanova_n <- .bv_parse_int_clamped(payload$maxPermanovaN, 800L, 50L, 2000L)
    seed_val <- .bv_parse_int_clamped(payload$seed, 1337L, 1L, 2147483646L)
    force_refresh <- .bv_parse_bool(payload$forceRefresh, FALSE)
    pre_process <- .bv_parse_chr_vec(if (!is.null(payload$preProcess)) payload$preProcess else payload$preProcessDataset)

    # Fail-closed dataset ownership check
    if (!exists("pandora_assert_owns_files", mode = "function") ||
        !isTRUE(pandora_assert_owns_files(req, res, selectedFileID, allow_admin = FALSE))) {
        if (is.null(res$status) || res$status < 400L) res$status <- 403L
        return(list(success = FALSE, message = "Forbidden: you do not have access to the selected dataset."))
    }
    selectedFileDetails <- tryCatch(db.apps.getFileDetails(selectedFileID), error = function(e) NULL)
    if (is.null(selectedFileDetails) || !is.data.frame(selectedFileDetails) || nrow(selectedFileDetails) == 0L) {
        res$status <- 404L
        return(list(success = FALSE, message = "Selected dataset file was not found."))
    }
    file_uid <- if ("uid" %in% names(selectedFileDetails)) {
        suppressWarnings(as.integer(selectedFileDetails$uid[1L]))
    } else {
        NA_integer_
    }
    if (is.na(file_uid) || file_uid != req_uid) {
        res$status <- 403L
        return(list(success = FALSE, message = "Forbidden: you do not have access to the selected dataset."))
    }

    selectedFilePath <- tryCatch(downloadDataset(selectedFileDetails[1L, ]$file_path), error = function(e) FALSE)
    if (isFALSE(selectedFilePath) || is.null(selectedFilePath) || is.na(selectedFilePath) || !file.exists(selectedFilePath)) {
        res$status <- 404L
        return(list(success = FALSE, message = "Cannot locate dataset file in storage."))
    }

    finfo <- tryCatch(file.info(selectedFilePath), error = function(e) NULL)
    file_sig <- list(
        id = selectedFileID,
        size = if (!is.null(finfo) && is.finite(finfo$size[1L])) as.numeric(finfo$size[1L]) else NA_real_,
        mtime = if (!is.null(finfo) && !is.na(finfo$mtime[1L])) as.numeric(finfo$mtime[1L]) else NA_real_
    )

    dataset <- tryCatch(
        loadDataFromFileSystem(selectedFilePath, header = TRUE, sep = ",", stringsAsFactors = FALSE, data.table = FALSE, retype = FALSE),
        error = function(e) NULL
    )
    if (is.null(dataset) || !is.data.frame(dataset) || nrow(dataset) == 0L) {
        res$status <- 422L
        return(list(success = FALSE, message = "Failed to load non-empty dataset CSV."))
    }

    details_str <- if ("details" %in% names(selectedFileDetails)) selectedFileDetails[1L, ]$details else NULL
    mapped <- .bv_apply_header_map(dataset, details_str)
    df_mapped <- mapped$dataset
    alias_map <- mapped$alias_map
    valid_cols <- names(df_mapped)

    fac_res <- .bv_resolve_vec(factor_raw, alias_map, valid_cols)
    batch_raw <- .bv_parse_scalar_str(payload$batchColumn)
    batch_col <- if (!is.null(batch_raw)) .bv_resolve_col(batch_raw, alias_map, valid_cols) else NULL
    outcome_raw <- .bv_parse_scalar_str(payload$outcomeColumn)
    outcome_col <- if (!is.null(outcome_raw)) .bv_resolve_col(outcome_raw, alias_map, valid_cols) else NULL

    feat_raw <- .bv_parse_chr_vec(payload$featureColumns)
    feat_res <- if (length(feat_raw) > 0L) .bv_resolve_vec(feat_raw, alias_map, valid_cols) else list(resolved = NULL, missing = character(0))

    pre_warnings <- character(0)
    if (length(fac_res$missing) > 0L) {
        pre_warnings <- c(pre_warnings, sprintf("Factor column(s) not found in dataset and excluded: %s.", paste(.bv_ascii(fac_res$missing), collapse = ", ")))
    }
    if (!is.null(batch_raw) && is.null(batch_col)) {
        pre_warnings <- c(pre_warnings, sprintf("batchColumn '%s' was not found in dataset and was ignored.", .bv_ascii(batch_raw)))
    }
    if (!is.null(outcome_raw) && is.null(outcome_col)) {
        pre_warnings <- c(pre_warnings, sprintf("outcomeColumn '%s' was not found in dataset and was ignored.", .bv_ascii(outcome_raw)))
    }
    if (length(feat_res$missing) > 0L) {
        pre_warnings <- c(pre_warnings, sprintf("Ignored %d requested feature column(s) not found in dataset.", length(feat_res$missing)))
    }

    if (length(fac_res$resolved) == 0L) {
        res$status <- 422L
        return(list(success = FALSE, message = "None of the specified factorColumns were found in the dataset."))
    }

    cache_dir <- if (exists("get_plots_cache_dir", mode = "function")) {
        get_plots_cache_dir(req_uid)
    } else if (exists("resolve_plots_cache_dir", mode = "function")) {
        resolve_plots_cache_dir(req_uid)
    } else {
        tempdir(check = TRUE)
    }
    if (!dir.exists(cache_dir)) {
        dir.create(cache_dir, recursive = TRUE, showWarnings = FALSE, mode = "0770")
    }

    cache_seed <- list(
        v = 1L,
        fileSig = file_sig,
        factorColumns = fac_res$resolved,
        missingFactors = fac_res$missing,
        batchColumn = batch_col,
        batchRaw = batch_raw,
        outcomeColumn = outcome_col,
        outcomeRaw = outcome_raw,
        featureColumns = feat_res$resolved,
        missingFeatures = feat_res$missing,
        preProcess = pre_process,
        previewMethod = preview_method,
        permutations = permutations,
        includePreview = include_preview,
        maxPreviewPoints = max_preview_pts,
        maxPermanovaN = max_permanova_n,
        seed = seed_val
    )
    cache_hash <- pandora_make_scoped_hash(
        cache_seed,
        uid = req_uid,
        prefix = "batch_var_v1_",
        hex_len = 40L
    )
    cache_rds <- file.path(cache_dir, paste0(cache_hash, ".rds"))

    try_read_cached <- function() {
        if (isTRUE(force_refresh) || !file.exists(cache_rds)) {
            return(NULL)
        }
        cached <- tryCatch(readRDS(cache_rds), error = function(e) NULL)
        if (is.list(cached) && is.list(cached$pvcaBefore)) {
            return(list(success = TRUE, message = cached))
        }
        NULL
    }
    cached_resp <- try_read_cached()
    if (!is.null(cached_resp)) {
        return(cached_resp)
    }

    pandora_with_cache_lock(paste0("batch_var:", cache_rds), {
    cached_resp <- try_read_cached()
    if (!is.null(cached_resp)) {
        return(cached_resp)
    }

    audit_res <- tryCatch(
        pandora_compute_batch_variance(
            raw_df = df_mapped,
            factor_cols = fac_res$resolved,
            batch_col = batch_col,
            outcome_col = outcome_col,
            feature_cols = feat_res$resolved,
            pre_process = pre_process,
            preview_method = preview_method,
            permutations = permutations,
            include_preview = include_preview,
            max_preview_pts = max_preview_pts,
            max_permanova_n = max_permanova_n,
            seed = seed_val
        ),
        pandora_validation_error = function(e) {
            list(.error = TRUE, status = 422L, message = conditionMessage(e))
        },
        error = function(e) {
            warning(paste0("==> ERROR: batch variance audit failed: ", conditionMessage(e)))
            list(.error = TRUE, status = 500L, message = "Failed to compute batch variance audit.")
        }
    )

    if (isTRUE(audit_res$.error)) {
        res$status <- audit_res$status
        return(list(success = FALSE, message = audit_res$message))
    }

    if (length(pre_warnings) > 0L) {
        existing_w <- as.character(unlist(audit_res$warnings, use.names = FALSE))
        audit_res$warnings <- .bv_json_chr(unique(c(pre_warnings, existing_w)))
    }

    tryCatch(.bv_atomic_save_rds(audit_res, cache_rds), error = function(e) {
        warning(paste0("==> WARNING: Failed to write batch variance cache: ", conditionMessage(e)))
    })

    if (exists("pandora_log_user", mode = "function")) {
        scope_lbl <- if (exists("pandora_resolve_file_label", mode = "function")) {
            pandora_resolve_file_label(selectedFileID)
        } else {
            paste0("file_", selectedFileID)
        }
        try(pandora_log_user(
            uid = req_uid,
            channel = "plots",
            level = "SUCCESS",
            scope = scope_lbl,
            event = "plots.batch.variance_audit",
            message = sprintf(
                "Computed batch variance audit (%d factor(s), %d features, method=%s, perm=%d)",
                as.integer(length(audit_res$validFactors)),
                as.integer(audit_res$summary$featuresUsed),
                preview_method,
                as.integer(permutations)
            ),
            duration_ms = if (!is.null(req$t0_elapsed)) round((proc.time()[["elapsed"]] - req$t0_elapsed) * 1000) else NULL
        ), silent = TRUE)
        req$.pandora_logged_custom <- TRUE
    }

    list(success = TRUE, message = audit_res)
    })
}
