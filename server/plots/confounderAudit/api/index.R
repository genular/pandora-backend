# Plumber API handler for POST /plots/exploration/confounder-audit

pandora$handle$plots$exploration$confounderAudit <- expression(
    function(req, res, ...) {
        `%||%` <- function(a, b) if (is.null(a)) b else a
        args <- as.list(match.call())

        if (!pandora_require_auth(req, res)) {
            return(list(success = FALSE, message = "Authentication required."))
        }
        req_uid <- suppressWarnings(as.integer(req$uid)[1L])
        if (is.na(req_uid) || req_uid <= 0L) {
            res$status <- 401L
            return(list(success = FALSE, message = "Authentication required."))
        }

        parse_bool_val <- function(x, default = FALSE) {
            if (is.null(x) || length(x) == 0L) return(default)
            if (is.logical(x)) return(isTRUE(x[1L]))
            s <- tolower(trimws(as.character(x[1L])))
            if (s %in% c("true", "1", "yes", "on")) return(TRUE)
            if (s %in% c("false", "0", "no", "off")) return(FALSE)
            default
        }

        parse_str_vec_val <- function(x) {
            if (is.null(x) || length(x) == 0L) return(character(0))
            if (is.character(x) && length(x) == 1L && grepl("^\\[", trimws(x))) {
                parsed <- tryCatch(jsonlite::fromJSON(x, simplifyVector = TRUE), error = function(e) NULL)
                if (!is.null(parsed)) x <- parsed
            }
            vals <- trimws(as.character(unlist(x, use.names = FALSE)))
            vals[!is.na(vals) & nzchar(vals)]
        }

        raw_body <- if (!is.null(req$postBody) && is.character(req$postBody) && length(req$postBody) >= 1L && nzchar(req$postBody[1L])) {
            req$postBody[1L]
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

        source_mode <- tolower(trimws(as.character(payload$source %||% "holdout")[1L]))
        if (!(source_mode %in% c("holdout", "external"))) {
            res$status <- 400L
            return(list(success = FALSE, message = "source must be either 'holdout' or 'external'."))
        }
        action_mode <- tolower(trimws(as.character(payload$action %||% "covariates")[1L]))
        if (!(action_mode %in% c("covariates", "audit"))) {
            res$status <- 400L
            return(list(success = FALSE, message = "action must be either 'covariates' or 'audit'."))
        }

        model_id <- suppressWarnings(as.integer(unlist(payload$modelID %||% payload$modelsIDs %||% NA_integer_))[1L])
        resample_id <- suppressWarnings(as.integer(unlist(payload$resampleID %||% NA_integer_))[1L])
        pred_hash <- trimws(as.character(payload$predictedObjectHash %||% "")[1L])
        score_col <- payload$scoreColumn
        truth_col <- payload$truthColumn
        time_col <- payload$timeColumn
        event_col <- payload$eventColumn
        outcome_mode_hint <- payload$outcomeMode
        pos_class <- payload$positiveClass

        # Strict fail-closed ownership verification before accessing any dataset or model file
        if (identical(source_mode, "holdout")) {
            if (is.na(model_id) || model_id <= 0L) {
                res$status <- 400L
                return(list(success = FALSE, message = "A valid positive modelID is required when source = 'holdout'."))
            }
            if (!pandora_assert_owns_models(req, res, model_id, allow_admin = FALSE)) {
                return(list(success = FALSE, message = "Forbidden: you do not have access to this model."))
            }
            if (!is.na(resample_id) && resample_id > 0L) {
                if (!pandora_assert_owns_resamples(req, res, resample_id, allow_admin = FALSE)) {
                    return(list(success = FALSE, message = "Forbidden: you do not have access to this resample."))
                }
            }
        } else {
            if (!nzchar(pred_hash)) {
                res$status <- 400L
                return(list(success = FALSE, message = "predictedObjectHash is required when source = 'external'."))
            }
            art_chk <- pandora_resolve_user_artifact(req_uid, pred_hash, preferred_exts = c("csv"))
            if (is.null(art_chk)) {
                res$status <- 404L
                return(list(success = FALSE, message = "Predicted cohort CSV artifact was not found or is not accessible."))
            }
        }

        covariates_req <- parse_str_vec_val(payload$covariates)
        include_predictors <- parse_bool_val(payload$includePredictors, default = FALSE)
        score_scale <- tolower(trimws(as.character(payload$scoreScale %||% "sd")[1L]))
        if (!(score_scale %in% c("sd", "raw"))) score_scale <- "sd"
        robust_se <- parse_bool_val(payload$robustSE, default = TRUE)
        stratify_numeric <- tolower(trimws(as.character(payload$stratifyNumeric %||% "median")[1L]))
        if (!(stratify_numeric %in% c("median", "tertile"))) stratify_numeric <- "median"
        force_refresh <- parse_bool_val(payload$forceRefresh, default = FALSE)

        cache_dir <- get_plots_cache_dir(uid = req_uid)
        cache_key <- pandora_make_scoped_hash(
            list(
                source = source_mode,
                action = action_mode,
                modelID = if (identical(source_mode, "holdout")) model_id else NULL,
                resampleID = if (identical(source_mode, "holdout") && !is.na(resample_id)) resample_id else NULL,
                predictedObjectHash = if (identical(source_mode, "external")) pred_hash else NULL,
                scoreColumn = if (identical(source_mode, "external")) as.character(score_col %||% "")[1L] else NULL,
                truthColumn = if (identical(source_mode, "external")) as.character(truth_col %||% "")[1L] else NULL,
                timeColumn = if (identical(source_mode, "external")) as.character(time_col %||% "")[1L] else NULL,
                eventColumn = if (identical(source_mode, "external")) as.character(event_col %||% "")[1L] else NULL,
                outcomeMode = as.character(outcome_mode_hint %||% "")[1L],
                positiveClass = as.character(pos_class %||% "")[1L],
                covariates = covariates_req,
                includePredictors = include_predictors,
                scoreScale = score_scale,
                robustSE = robust_se,
                stratifyNumeric = stratify_numeric,
                v = 2L
            ),
            uid = req_uid,
            hex_len = 40L
        )
        rds_path <- file.path(cache_dir, paste0("conf_audit_v2_", cache_key, ".rds"))

        try_read_cached <- function() {
            if (!identical(action_mode, "audit") || isTRUE(force_refresh) || !file.exists(rds_path)) {
                return(NULL)
            }
            cached <- tryCatch(readRDS(rds_path), error = function(e) NULL)
            if (!is.list(cached)) {
                return(NULL)
            }
            csv_ok <- TRUE
            csv_p <- ""
            if (is.character(cached$saveCsvHash) && length(cached$saveCsvHash) == 1L && nzchar(cached$saveCsvHash)) {
                csv_p <- file.path(cache_dir, paste0(cached$saveCsvHash, ".csv"))
                csv_ok <- file.exists(csv_p)
            }
            svg_ok <- TRUE
            svg_p <- ""
            if (is.character(cached$plotSvgHash) && length(cached$plotSvgHash) == 1L && nzchar(cached$plotSvgHash)) {
                svg_p <- file.path(cache_dir, paste0(cached$plotSvgHash, ".svg"))
                svg_ok <- file.exists(svg_p)
            }
            assets_ok <- isTRUE(pandora_verify_response_assets(cached, cache_dir = cache_dir))
            if (isTRUE(csv_ok) && isTRUE(svg_ok) && isTRUE(assets_ok)) {
                if (nzchar(csv_p)) {
                    try(pandora_register_temp_artifact(req_uid, csv_p, "text/csv; charset=utf-8", cached$saveCsvHash), silent = TRUE)
                }
                if (nzchar(svg_p)) {
                    try(pandora_register_temp_artifact(req_uid, svg_p, "image/svg+xml", cached$plotSvgHash), silent = TRUE)
                }
                return(list(success = TRUE, message = cached))
            }
            NULL
        }
        cached_resp <- try_read_cached()
        if (!is.null(cached_resp)) {
            return(cached_resp)
        }

        pandora_with_cache_lock(paste0("conf_audit:", rds_path), {
        cached_resp <- try_read_cached()
        if (!is.null(cached_resp)) {
            return(cached_resp)
        }
        if (force_refresh && file.exists(rds_path)) {
            try(unlink(rds_path), silent = TRUE)
        }

        resolved <- tryCatch({
            if (identical(source_mode, "holdout")) {
                conf_resolve_holdout_data(
                    model_id = model_id,
                    resample_id_hint = if (!is.na(resample_id) && resample_id > 0L) resample_id else NULL,
                    positive_class = pos_class,
                    req_uid = req_uid
                )
            } else {
                conf_resolve_external_data(
                    predicted_object_hash = pred_hash,
                    req_uid = req_uid,
                    score_col = score_col,
                    truth_col = truth_col,
                    time_col = time_col,
                    event_col = event_col,
                    outcome_mode_hint = outcome_mode_hint,
                    positive_class = pos_class,
                    require_audit_cols = identical(action_mode, "audit")
                )
            }
        }, error = function(e) e)

        if (inherits(resolved, "error")) {
            res$status <- if (inherits(resolved, "conf_http_error") && !is.null(resolved$http_status)) {
                as.integer(resolved$http_status)
            } else {
                422L
            }
            return(list(success = FALSE, message = conf_strip_paths(conditionMessage(resolved))))
        }

        if (identical(action_mode, "covariates")) {
            profs <- conf_profile_covariates(resolved)
            warn_list <- as.character(resolved$warnings %||% character(0))
            if (!is.null(resolved$alignmentWarning) && nzchar(resolved$alignmentWarning)) {
                warn_list <- c(warn_list, resolved$alignmentWarning)
            }
            if (isTRUE(resolved$isPermutedNull)) {
                warn_list <- c(warn_list, "Notice: this model was trained on a permuted-label null control dataset (data_source = 3).")
            }
            resp <- list(
                source = resolved$source,
                modelID = resolved$modelID,
                modelLabel = resolved$modelLabel,
                resampleID = resolved$resampleID,
                isPermutedNull = isTRUE(resolved$isPermutedNull),
                alignmentMode = resolved$alignmentMode,
                alignmentWarning = resolved$alignmentWarning,
                outcomeMode = resolved$outcomeMode,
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
                availableScoreColumns = I(as.character(resolved$availableScoreColumns)),
                nTotal = as.integer(resolved$nTotal),
                catMaxUnique = conf_cat_cardinality_limit(resolved$nTotal),
                covariates = profs,
                warnings = I(unique(warn_list))
            )
            return(list(success = TRUE, message = resp))
        }

        out <- tryCatch(
            conf_run_audit(
                resolved = resolved,
                covariates_req = covariates_req,
                include_predictors = include_predictors,
                score_scale = score_scale,
                robust_se = robust_se,
                stratify_numeric = stratify_numeric,
                cache_key = cache_key,
                cache_dir = cache_dir
            ),
            error = function(e) e
        )
        if (inherits(out, "error")) {
            res$status <- if (inherits(out, "conf_http_error") && !is.null(out$http_status)) {
                as.integer(out$http_status)
            } else {
                422L
            }
            return(list(success = FALSE, message = conf_strip_paths(conditionMessage(out))))
        }

        if (is.character(out$saveCsvHash) && length(out$saveCsvHash) == 1L && nzchar(out$saveCsvHash)) {
            csv_p <- file.path(cache_dir, paste0(out$saveCsvHash, ".csv"))
            if (file.exists(csv_p)) {
                try(pandora_register_temp_artifact(req_uid, csv_p, "text/csv; charset=utf-8", out$saveCsvHash), silent = TRUE)
            }
        }
        if (is.character(out$plotSvgHash) && length(out$plotSvgHash) == 1L && nzchar(out$plotSvgHash)) {
            svg_p <- file.path(cache_dir, paste0(out$plotSvgHash, ".svg"))
            if (file.exists(svg_p)) {
                try(pandora_register_temp_artifact(req_uid, svg_p, "image/svg+xml", out$plotSvgHash), silent = TRUE)
            }
        }
        try(conf_atomic_save_rds(out, rds_path), silent = TRUE)

        if (exists("pandora_log_user", mode = "function")) {
            try({
                scope_lbl <- if (!is.null(resolved$resampleID) && exists("pandora_resolve_resample_scope", mode = "function")) {
                    pandora_resolve_resample_scope(resolved$resampleID)
                } else {
                    "External cohort confounder audit"
                }
                pandora_log_user(
                    uid = req$uid,
                    channel = "plots",
                    level = "SUCCESS",
                    scope = scope_lbl,
                    event = "plots.confounder_audit.done",
                    message = sprintf(
                        "Completed %s confounder audit (%s) - %d covariate(s), n = %d (%s)",
                        resolved$outcomeMode,
                        resolved$source,
                        length(covariates_req),
                        as.integer(out$nComplete),
                        as.character(out$verdict %||% "ok")
                    ),
                    duration_ms = if (!is.null(req$t0_elapsed)) round((proc.time()[["elapsed"]] - req$t0_elapsed) * 1000) else NULL
                )
                req$.pandora_logged_custom <- TRUE
            }, silent = TRUE)
        }

        list(success = TRUE, message = out)
        })
    }
)
