# Longitudinal paired-delta preview & CSV generation endpoints (Point 1B)

.long_load_authorized_request <- function(req, res, dots_args = list()) {
    raw_body <- if (!is.null(req$postBody) && is.character(req$postBody) && length(req$postBody) >= 1L && nzchar(req$postBody[1L])) {
        req$postBody[1L]
    } else {
        NULL
    }
    payload <- if (!is.null(raw_body)) {
        tryCatch(jsonlite::fromJSON(raw_body, simplifyVector = FALSE), error = function(e) NULL)
    } else {
        dots_args
    }
    if (is.null(payload) || !is.list(payload)) {
        res$status <- 400L
        return(list(ok = FALSE, response = list(success = FALSE, message = "Invalid JSON request body.")))
    }

    req_uid <- suppressWarnings(as.integer(if (!is.null(req$uid)) req$uid else NA_integer_)[1L])
    if (is.na(req_uid) || req_uid <= 0L) {
        res$status <- 401L
        return(list(ok = FALSE, response = list(success = FALSE, message = "Authentication required.")))
    }

    selectedFileID <- suppressWarnings(as.integer(unlist(payload$selectedFileID, use.names = FALSE))[1L])
    if (is.na(selectedFileID) || selectedFileID <= 0L) {
        res$status <- 400L
        return(list(ok = FALSE, response = list(success = FALSE, message = "A valid positive selectedFileID is required.")))
    }

    if (!exists("pandora_assert_owns_files", mode = "function") ||
        !isTRUE(pandora_assert_owns_files(req, res, selectedFileID, allow_admin = FALSE))) {
        if (is.null(res$status) || res$status < 400L) res$status <- 403L
        return(list(ok = FALSE, response = list(success = FALSE, message = "Forbidden: you do not have access to the selected dataset.")))
    }

    selectedFileDetails <- tryCatch(db.apps.getFileDetails(selectedFileID), error = function(e) NULL)
    if (is.null(selectedFileDetails) || !is.data.frame(selectedFileDetails) || nrow(selectedFileDetails) == 0L) {
        res$status <- 404L
        return(list(ok = FALSE, response = list(success = FALSE, message = "Selected dataset file was not found.")))
    }

    file_uid <- if ("uid" %in% names(selectedFileDetails)) {
        suppressWarnings(as.integer(selectedFileDetails$uid[1L]))
    } else {
        NA_integer_
    }
    if (is.na(file_uid) || file_uid != req_uid) {
        res$status <- 403L
        return(list(ok = FALSE, response = list(success = FALSE, message = "Forbidden: you do not have access to the selected dataset.")))
    }

    selectedFilePath <- tryCatch(downloadDataset(selectedFileDetails[1L, ]$file_path), error = function(e) FALSE)
    if (isFALSE(selectedFilePath) || is.null(selectedFilePath) || is.na(selectedFilePath) || !file.exists(selectedFilePath)) {
        res$status <- 404L
        return(list(ok = FALSE, response = list(success = FALSE, message = "Cannot locate dataset file in storage.")))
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
        return(list(ok = FALSE, response = list(success = FALSE, message = "Failed to load non-empty dataset CSV.")))
    }

    mapped <- long_apply_header_map(dataset, selectedFileDetails)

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

    list(
        ok = TRUE,
        req_uid = req_uid,
        selectedFileID = selectedFileID,
        fileDetails = selectedFileDetails,
        fileSig = file_sig,
        payload = payload,
        dataset = mapped$dataset,
        aliasMap = mapped$alias_map,
        cacheDir = cache_dir
    )
}

.long_parse_params <- function(payload, alias_map, valid_cols) {
    subj_raw <- long_parse_scalar_str(payload$subjectColumn)
    time_raw <- long_parse_scalar_str(payload$timeColumn)
    if (is.null(subj_raw) || is.null(time_raw)) {
        return(list(ok = FALSE, status = 400L, message = "Both subjectColumn and timeColumn are required."))
    }
    subject_col <- long_resolve_col(subj_raw, alias_map, valid_cols)
    if (is.null(subject_col)) {
        return(list(ok = FALSE, status = 400L, message = sprintf("subjectColumn '%s' was not found in dataset.", long_ascii(subj_raw))))
    }
    time_col <- long_resolve_col(time_raw, alias_map, valid_cols)
    if (is.null(time_col)) {
        return(list(ok = FALSE, status = 400L, message = sprintf("timeColumn '%s' was not found in dataset.", long_ascii(time_raw))))
    }

    transform_mode <- tolower(long_parse_scalar_str(payload$transformMode, "diff"))
    if (!(transform_mode %in% c("diff", "log2_fc", "pct_change", "both_baseline_and_delta", "slope"))) {
        return(list(ok = FALSE, status = 400L, message = "transformMode must be one of: diff, log2_fc, pct_change, both_baseline_and_delta, slope."))
    }

    output_layout <- tolower(long_parse_scalar_str(payload$outputLayout, "wide_per_donor"))
    if (!(output_layout %in% c("wide_per_donor", "long_delta"))) {
        return(list(ok = FALSE, status = 400L, message = "outputLayout must be 'wide_per_donor' or 'long_delta'."))
    }

    agg_dup <- tolower(long_parse_scalar_str(payload$aggregateDuplicates, "mean"))
    if (!(agg_dup %in% c("mean", "median", "first"))) {
        return(list(ok = FALSE, status = 400L, message = "aggregateDuplicates must be 'mean', 'median', or 'first'."))
    }

    pc_mode <- tolower(long_parse_scalar_str(payload$pseudocountMode, "auto_half_min"))
    if (!(pc_mode %in% c("auto_half_min", "fixed"))) {
        return(list(ok = FALSE, status = 400L, message = "pseudocountMode must be 'auto_half_min' or 'fixed'."))
    }

    pc_val <- 1.0
    if (!is.null(payload$pseudocountValue) && length(payload$pseudocountValue) > 0L) {
        pv <- suppressWarnings(as.numeric(unlist(payload$pseudocountValue, use.names = FALSE)[1L]))
        if (is.na(pv) || !is.finite(pv) || pv <= 0) {
            return(list(ok = FALSE, status = 400L, message = "pseudocountValue must be a positive finite number."))
        }
        pc_val <- pv
    }

    outcome_raw <- long_parse_scalar_str(payload$outcomeColumn)
    outcome_col <- NULL
    if (!is.null(outcome_raw)) {
        outcome_col <- long_resolve_col(outcome_raw, alias_map, valid_cols)
        if (is.null(outcome_col)) {
            return(list(ok = FALSE, status = 400L, message = sprintf("outcomeColumn '%s' was not found in dataset.", long_ascii(outcome_raw))))
        }
    }

    carry_raw <- long_parse_chr_vec(payload$carryMetadataColumns)
    carry_res <- long_resolve_cols(carry_raw, alias_map, valid_cols)
    if (length(carry_res$missing) > 0L) {
        return(list(ok = FALSE, status = 400L, message = sprintf("carryMetadataColumns not found: %s.", paste(long_ascii(utils::head(carry_res$missing, 6L)), collapse = ", "))))
    }

    feat_raw <- long_parse_chr_vec(payload$featureColumns)
    feat_res <- long_resolve_cols(feat_raw, alias_map, valid_cols)

    prev_raw <- long_parse_chr_vec(payload$previewFeatures)
    prev_res <- long_resolve_cols(prev_raw, alias_map, valid_cols)

    list(
        ok = TRUE,
        subjectColumn = subject_col,
        timeColumn = time_col,
        baselineLevel = long_parse_scalar_str(payload$baselineLevel),
        targetLevels = long_parse_chr_vec(payload$targetLevels),
        featureColumns = feat_res$resolved,
        missingFeatures = feat_res$missing,
        transformMode = transform_mode,
        outputLayout = output_layout,
        aggregateDuplicates = agg_dup,
        outcomeColumn = outcome_col,
        carryMetadataColumns = carry_res$resolved,
        pseudocountMode = pc_mode,
        pseudocountValue = pc_val,
        previewFeatures = utils::head(prev_res$resolved, 6L),
        maxPreviewDonors = long_parse_int_clamped(payload$maxPreviewDonors, 250L, 10L, 500L),
        minTimepoints = long_parse_int_clamped(payload$minTimepoints, 3L, 2L, 10L),
        slopeTimeMap = payload$slopeTimeMap,
        forceRefresh = long_parse_bool(payload$forceRefresh, FALSE)
    )
}

#* Preview longitudinal paired-delta summary, hypothesis tests, trajectories & plot
#' @post /plots/editing/longitudinal/preview
pandora$handle$plots$editing$longitudinal$preview <- function(req, res, ...) {
    ctx <- .long_load_authorized_request(req, res, dots_args = list(...))
    if (!isTRUE(ctx$ok)) {
        return(ctx$response)
    }

    payload <- ctx$payload
    dataset <- ctx$dataset
    valid_cols <- names(dataset)
    action <- tolower(long_parse_scalar_str(payload$action, "preview"))

    if (action %in% c("levels", "inspect_levels")) {
        subj_raw <- long_parse_scalar_str(payload$subjectColumn)
        time_raw <- long_parse_scalar_str(payload$timeColumn)
        if (is.null(subj_raw) || is.null(time_raw)) {
            res$status <- 400L
            return(list(success = FALSE, message = "Both subjectColumn and timeColumn are required to inspect timepoint levels."))
        }
        subject_col <- long_resolve_col(subj_raw, ctx$aliasMap, valid_cols)
        time_col <- long_resolve_col(time_raw, ctx$aliasMap, valid_cols)
        if (is.null(subject_col) || is.null(time_col)) {
            res$status <- 400L
            return(list(success = FALSE, message = "Specified subjectColumn or timeColumn was not found in dataset."))
        }
        if (identical(subject_col, time_col)) {
            res$status <- 400L
            return(list(success = FALSE, message = "subjectColumn and timeColumn must be distinct columns."))
        }
        info <- tryCatch(
            long_inspect_levels(dataset, subject_col, time_col),
            error = function(e) {
                warning(paste0("==> ERROR: longitudinal inspect_levels failed: ", conditionMessage(e)))
                NULL
            }
        )
        if (is.null(info)) {
            res$status <- 500L
            return(list(success = FALSE, message = "Failed to inspect longitudinal timepoint levels."))
        }
        return(list(success = TRUE, message = info))
    }

    params <- .long_parse_params(payload, ctx$aliasMap, valid_cols)
    if (!isTRUE(params$ok)) {
        res$status <- params$status
        return(list(success = FALSE, message = params$message))
    }

    cache_seed <- list(
        v = 2L,
        fileSig = ctx$fileSig,
        subjectColumn = params$subjectColumn,
        timeColumn = params$timeColumn,
        baselineLevel = params$baselineLevel,
        targetLevels = params$targetLevels,
        featureColumns = params$featureColumns,
        missingFeatures = params$missingFeatures,
        transformMode = params$transformMode,
        aggregateDuplicates = params$aggregateDuplicates,
        outcomeColumn = params$outcomeColumn,
        pseudocountMode = params$pseudocountMode,
        pseudocountValue = params$pseudocountValue,
        previewFeatures = params$previewFeatures,
        maxPreviewDonors = params$maxPreviewDonors,
        minTimepoints = params$minTimepoints,
        slopeTimeMap = params$slopeTimeMap
    )
    cache_hash <- pandora_make_scoped_hash(
        cache_seed,
        uid = ctx$req_uid,
        prefix = "long_prev_v2_",
        hex_len = 40L
    )
    cache_rds <- file.path(ctx$cacheDir, paste0(cache_hash, ".rds"))

    if (!isTRUE(params$forceRefresh) && file.exists(cache_rds)) {
        cached <- tryCatch(readRDS(cache_rds), error = function(e) NULL)
        if (is.list(cached) && is.list(cached$summary) &&
            isTRUE(pandora_verify_response_assets(cached, cache_dir = ctx$cacheDir))) {
            return(list(success = TRUE, message = cached))
        }
    }

    result <- tryCatch(
        long_compute_analysis(
            dataset = dataset,
            subject_col = params$subjectColumn,
            time_col = params$timeColumn,
            baseline_level = params$baselineLevel,
            target_levels = params$targetLevels,
            feature_cols = params$featureColumns,
            transform_mode = params$transformMode,
            output_layout = params$outputLayout,
            aggregate_duplicates = params$aggregateDuplicates,
            outcome_col = params$outcomeColumn,
            carry_meta_cols = params$carryMetadataColumns,
            pseudocount_mode = params$pseudocountMode,
            pseudocount_value = params$pseudocountValue,
            preview_features = params$previewFeatures,
            max_preview_donors = params$maxPreviewDonors,
            min_timepoints = params$minTimepoints,
            slope_time_map = params$slopeTimeMap,
            max_features = 500L,
            compute_preview = TRUE,
            rank_by_variance_when_capped = TRUE,
            missing_requested_features = params$missingFeatures
        ),
        pandora_validation_error = function(e) {
            list(.error = TRUE, status = 422L, message = conditionMessage(e))
        },
        error = function(e) {
            warning(paste0("==> ERROR: longitudinal preview failed: ", conditionMessage(e)))
            list(.error = TRUE, status = 500L, message = "Failed to compute longitudinal paired-delta preview.")
        }
    )

    if (isTRUE(result$.error)) {
        res$status <- result$status
        return(list(success = FALSE, message = result$message))
    }

    rendered <- long_render_trajectory_plot(
        trajectories = result$trajectories,
        baseline_level = result$baselineLevel,
        transform_mode = result$transformMode,
        outcome_col = params$outcomeColumn,
        cache_dir = ctx$cacheDir,
        cache_key = cache_hash
    )

    msg_out <- list(
        summary = result$summary,
        timeLevelsOrdered = result$timeLevelsOrdered,
        baselineLevel = result$baselineLevel,
        targetLevels = result$targetLevels,
        transformMode = result$transformMode,
        featureStats = result$featureStats,
        trajectories = result$trajectories,
        plotSvg = rendered$svg,
        plotPng = rendered$png,
        plotAsset = rendered$asset,
        warnings = long_json_chr(result$warnings)
    )
    if (!is.null(result$slopeTimeMapUsed)) {
        msg_out$slopeTimeMapUsed <- result$slopeTimeMapUsed
    }

    tryCatch(long_atomic_save_rds(msg_out, cache_rds), error = function(e) {
        warning(paste0("==> WARNING: Failed to write longitudinal preview cache: ", conditionMessage(e)))
    })

    if (exists("pandora_log_user", mode = "function")) {
        scope_lbl <- if (exists("pandora_resolve_file_label", mode = "function")) {
            pandora_resolve_file_label(ctx$selectedFileID)
        } else {
            paste0("file_", ctx$selectedFileID)
        }
        try(pandora_log_user(
            uid = ctx$req_uid,
            channel = "plots",
            level = "SUCCESS",
            scope = scope_lbl,
            event = "plots.longitudinal.preview",
            message = sprintf(
                "Computed longitudinal %s preview (%d paired donors, %d transformed features)",
                params$transformMode,
                as.integer(result$summary$pairedDonors),
                as.integer(result$summary$featuresTransformed)
            ),
            duration_ms = if (!is.null(req$t0_elapsed)) round((proc.time()[["elapsed"]] - req$t0_elapsed) * 1000) else NULL
        ), silent = TRUE)
        req$.pandora_logged_custom <- TRUE
    }

    list(success = TRUE, message = msg_out)
}

#* Generate transformed longitudinal paired-delta CSV stored as a scoped temp artifact
#' @post /plots/editing/longitudinal/generate-csv
pandora$handle$plots$editing$longitudinal$generateCsv <- function(req, res, ...) {
    ctx <- .long_load_authorized_request(req, res, dots_args = list(...))
    if (!isTRUE(ctx$ok)) {
        return(ctx$response)
    }

    params <- .long_parse_params(ctx$payload, ctx$aliasMap, names(ctx$dataset))
    if (!isTRUE(params$ok)) {
        res$status <- params$status
        return(list(success = FALSE, message = params$message))
    }

    result <- tryCatch(
        long_compute_analysis(
            dataset = ctx$dataset,
            subject_col = params$subjectColumn,
            time_col = params$timeColumn,
            baseline_level = params$baselineLevel,
            target_levels = params$targetLevels,
            feature_cols = params$featureColumns,
            transform_mode = params$transformMode,
            output_layout = params$outputLayout,
            aggregate_duplicates = params$aggregateDuplicates,
            outcome_col = params$outcomeColumn,
            carry_meta_cols = params$carryMetadataColumns,
            pseudocount_mode = params$pseudocountMode,
            pseudocount_value = params$pseudocountValue,
            preview_features = character(0),
            max_preview_donors = params$maxPreviewDonors,
            min_timepoints = params$minTimepoints,
            slope_time_map = params$slopeTimeMap,
            max_features = 5000L,
            compute_preview = FALSE,
            rank_by_variance_when_capped = FALSE,
            missing_requested_features = params$missingFeatures
        ),
        pandora_validation_error = function(e) {
            list(.error = TRUE, status = 422L, message = conditionMessage(e))
        },
        error = function(e) {
            warning(paste0("==> ERROR: longitudinal generate-csv failed: ", conditionMessage(e)))
            list(.error = TRUE, status = 500L, message = "Failed to generate longitudinal delta CSV.")
        }
    )

    if (isTRUE(result$.error)) {
        res$status <- result$status
        return(list(success = FALSE, message = result$message))
    }

    out_df <- result$out_df
    if (is.null(out_df) || !is.data.frame(out_df) || ncol(out_df) < 3L) {
        res$status <- 422L
        return(list(
            success = FALSE,
            message = "Select at least 2 features (or keep outcome/metadata) so output CSV has at least 3 columns."
        ))
    }
    if (nrow(out_df) < 2L) {
        res$status <- 422L
        return(list(
            success = FALSE,
            message = "Transformed output CSV has fewer than 2 rows; adjust baseline/target timepoints or minimum timepoints."
        ))
    }

    rand_hex <- if (exists("pandora_random_hex", mode = "function")) {
        pandora_random_hex(12L)
    } else {
        paste(sprintf("%02x", sample.int(256L, 12L, replace = TRUE) - 1L), collapse = "")
    }
    objectHash <- pandora_make_scoped_hash(
        list(
            ctx$selectedFileID,
            ctx$fileSig,
            params$subjectColumn,
            params$timeColumn,
            result$baselineLevel,
            result$targetLevels,
            params$transformMode,
            params$outputLayout,
            params$aggregateDuplicates,
            nrow(out_df),
            ncol(out_df),
            Sys.time(),
            Sys.getpid(),
            rand_hex
        ),
        uid = ctx$req_uid,
        prefix = paste0("delta_", ctx$selectedFileID, "_"),
        hex_len = 40L
    )
    out_path <- file.path(ctx$cacheDir, paste0(objectHash, ".csv"))

    write_ok <- tryCatch({
        long_atomic_write_csv(out_df, out_path)
        ok_exists <- file.exists(out_path)
        if (ok_exists && exists("pandora_is_path_under_dir", mode = "function")) {
            pandora_is_path_under_dir(out_path, ctx$cacheDir)
        } else {
            ok_exists
        }
    }, error = function(e) {
        warning(paste0("==> ERROR: Failed to save longitudinal delta CSV: ", conditionMessage(e)))
        FALSE
    })

    if (!isTRUE(write_ok)) {
        res$status <- 500L
        return(list(success = FALSE, message = "Failed to save generated longitudinal CSV."))
    }

    try(pandora_register_temp_artifact(ctx$req_uid, out_path, "text/csv", objectHash, ttl_sec = 7200), silent = TRUE)

    raw_base <- paste0("dataset_", ctx$selectedFileID)
    fd <- ctx$fileDetails[1L, , drop = FALSE]
    for (cand_field in c("display_name", "original_name", "file_name", "name")) {
        if (cand_field %in% names(fd) && !is.na(fd[[cand_field]]) && nzchar(trimws(as.character(fd[[cand_field]])))) {
            raw_base <- basename(trimws(as.character(fd[[cand_field]])))
            break
        }
    }
    stem <- sub("\\.[^.]+$", "", raw_base)
    stem_clean <- long_clean_token(stem, paste0("dataset_", ctx$selectedFileID), 64L)
    eff_layout <- if (identical(params$transformMode, "slope")) "wide_per_donor" else params$outputLayout
    suggested_file <- paste0(stem_clean, "_longitudinal_", params$transformMode, "_", eff_layout, ".csv")

    suggested_outcome <- if (!is.null(params$outcomeColumn) && params$outcomeColumn %in% names(out_df)) {
        params$outcomeColumn
    } else {
        NULL
    }
    suggested_group <- if (params$subjectColumn %in% names(out_df)) {
        params$subjectColumn
    } else {
        NULL
    }

    if (exists("pandora_log_user", mode = "function")) {
        scope_lbl <- if (exists("pandora_resolve_file_label", mode = "function")) {
            pandora_resolve_file_label(ctx$selectedFileID)
        } else {
            paste0("file_", ctx$selectedFileID)
        }
        try(pandora_log_user(
            uid = ctx$req_uid,
            channel = "plots",
            level = "SUCCESS",
            scope = scope_lbl,
            event = "plots.longitudinal.generated",
            message = sprintf(
                "Generated longitudinal %s CSV (%s layout) - %d rows x %d columns",
                params$transformMode,
                eff_layout,
                as.integer(nrow(out_df)),
                as.integer(ncol(out_df))
            ),
            duration_ms = if (!is.null(req$t0_elapsed)) round((proc.time()[["elapsed"]] - req$t0_elapsed) * 1000) else NULL
        ), silent = TRUE)
        req$.pandora_logged_custom <- TRUE
    }

    list(
        success = TRUE,
        message = list(
            objectHash = objectHash,
            rowCount = as.integer(nrow(out_df)),
            colCount = as.integer(ncol(out_df)),
            outputLayout = eff_layout,
            suggestedFileName = suggested_file,
            suggestedOutcomeColumn = suggested_outcome,
            suggestedGroupColumn = suggested_group,
            warnings = long_json_chr(result$warnings)
        )
    )
}
