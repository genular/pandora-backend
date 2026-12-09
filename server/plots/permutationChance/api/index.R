# Plumber API handler for POST /plots/exploration/permutation-chance

pandora$handle$plots$exploration$permutationChance <- expression(
    function(req, res, ...) {
        args <- as.list(match.call())

        parse_bool_val <- function(x, default = FALSE) {
            if (is.null(x) || length(x) == 0L) return(default)
            if (is.logical(x)) return(isTRUE(x[1]))
            s <- tolower(trimws(as.character(x[1])))
            if (s %in% c("true", "1", "yes", "on")) return(TRUE)
            if (s %in% c("false", "0", "no", "off")) return(FALSE)
            default
        }

        parse_int_vec_val <- function(x) {
            if (is.null(x) || length(x) == 0L) return(integer(0))
            if (is.character(x) && length(x) == 1L && grepl("^\\[", trimws(x))) {
                parsed <- tryCatch(jsonlite::fromJSON(x), error = function(e) NULL)
                if (!is.null(parsed)) x <- parsed
            }
            vals <- suppressWarnings(as.integer(unlist(x)))
            vals[!is.na(vals)]
        }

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

        req_uid <- suppressWarnings(as.integer(if (!is.null(req$uid)) req$uid else NA)[1])
        if (is.na(req_uid) || req_uid <= 0L) {
            res$status <- 401L
            return(list(success = FALSE, message = "Authentication required."))
        }

        resampleID <- suppressWarnings(as.integer(unlist(payload$resampleID))[1])
        if (is.na(resampleID) || resampleID <= 0L) {
            res$status <- 400L
            return(list(success = FALSE, message = "A valid positive resampleID is required."))
        }

        # Ownership & problem-type check BEFORE RFE child resolution
        own_sql <- DBI::sqlInterpolate(
            databasePool,
            "SELECT dq.uid AS uid, dr.data_source AS data_source, dr.problemType AS problemType, dr.samples_testing AS samples_testing
             FROM dataset_resamples dr
             INNER JOIN dataset_queue dq ON dq.id = dr.dqid
             WHERE dr.id = ?rid LIMIT 1;",
            rid = resampleID
        )
        own_df <- tryCatch(DBI::dbGetQuery(databasePool, own_sql), error = function(e) NULL)
        if (is.null(own_df) || !is.data.frame(own_df)) {
            res$status <- 500L
            return(list(success = FALSE, message = "Database error while checking resample ownership."))
        }
        if (nrow(own_df) == 0L) {
            res$status <- 404L
            return(list(success = FALSE, message = "Resample was not found."))
        }
        owner_uid <- suppressWarnings(as.integer(own_df$uid[1]))
        if (is.na(owner_uid) || owner_uid != req_uid) {
            res$status <- 403L
            return(list(success = FALSE, message = "Forbidden: you do not have access to this resample."))
        }

        eff_resampleID <- resampleID
        if (identical(as.integer(own_df$data_source[1]), 2L)) {
            child_id <- tryCatch(db.apps.getChildForResample(resampleID), error = function(e) NULL)
            if (!is.null(child_id) && !is.na(as.integer(child_id)) && as.integer(child_id) > 0L) {
                eff_resampleID <- as.integer(child_id)
            }
        }

        resampleDetails <- tryCatch(db.apps.getFeatureSetData(eff_resampleID), error = function(e) NULL)
        if (is.null(resampleDetails) || length(resampleDetails) == 0L) {
            res$status <- 404L
            return(list(success = FALSE, message = "Unable to load resample metadata."))
        }
        rd <- resampleDetails[[1]]
        pt_int <- suppressWarnings(as.integer(rd$problemType %||% own_df$problemType[1])[1])
        mode_str <- tolower(trimws(as.character(rd$outcomeMode %||% "classification")[1]))
        if (mode_str %in% c("regression", "survival") || (!is.na(pt_int) && pt_int %in% c(2L, 4L))) {
            res$status <- 422L
            return(list(success = FALSE, message = "Permutation & Chance Validation requires a classification resample."))
        }

        modelsIDs <- unique(parse_int_vec_val(payload$modelsIDs %||% payload$selectedModels))
        modelsIDs <- modelsIDs[modelsIDs > 0L]
        extra_warnings <- character(0)
        if (length(modelsIDs) > 3L) {
            extra_warnings <- c(extra_warnings, sprintf("Capped selectedModels/modelsIDs from %d to 3 models per request.", length(modelsIDs)))
            modelsIDs <- modelsIDs[seq_len(3L)]
        }

        if (length(modelsIDs) > 0L) {
            m_sql <- paste0(
                "SELECT m.id AS modelID, dq.uid AS queue_uid, uf.uid AS file_uid ",
                "FROM models m ",
                "LEFT JOIN dataset_resamples dr ON dr.id = m.drid ",
                "LEFT JOIN dataset_queue dq ON dq.id = dr.dqid ",
                "LEFT JOIN users_files uf ON uf.id = m.ufid ",
                "WHERE m.id IN (", paste(modelsIDs, collapse = ", "), ");"
            )
            m_own <- tryCatch(DBI::dbGetQuery(databasePool, m_sql), error = function(e) NULL)
            if (is.null(m_own) || !is.data.frame(m_own)) {
                res$status <- 500L
                return(list(success = FALSE, message = "Database error while verifying model ownership."))
            }
            if (nrow(m_own) == 0L) {
                res$status <- 404L
                return(list(success = FALSE, message = "No matching models found for selected IDs."))
            }
            q_u <- suppressWarnings(as.integer(m_own$queue_uid))
            f_u <- suppressWarnings(as.integer(m_own$file_uid))
            eff_u <- ifelse(!is.na(q_u), q_u, f_u)
            if (any(is.na(eff_u) | eff_u != req_uid)) {
                res$status <- 403L
                return(list(success = FALSE, message = "Forbidden: one or more selected models do not belong to your account."))
            }
        }

        outcome_col <- if (!is.null(payload$outcomeColumn) && length(payload$outcomeColumn) > 0L && !is.na(payload$outcomeColumn[1]) && nzchar(trimws(as.character(payload$outcomeColumn[1])))) {
            trimws(as.character(payload$outcomeColumn[1]))
        } else {
            as.character(rd$outcome$remapped[1])
        }
        iter <- suppressWarnings(as.integer(payload$iter %||% 10L)[1])
        iter <- if (!is.na(iter) && iter == 5L) 5L else 10L
        iter2 <- suppressWarnings(as.integer(payload$iter2 %||% 100L)[1])
        if (is.na(iter2)) iter2 <- 100L
        iter2 <- max(20L, min(200L, iter2))
        perm_mode <- tolower(trimws(as.character(payload$permMode %||% "permute")[1]))
        if (!(perm_mode %in% c("permute", "uniform_rand"))) perm_mode <- "permute"
        scale_mode <- tolower(trimws(as.character(payload$scaleMode %||% "standard")[1]))
        if (!(scale_mode %in% c("standard", "pareto"))) scale_mode <- "standard"
        include_plsda <- parse_bool_val(payload$includePlsda, default = TRUE)
        ncomp <- suppressWarnings(as.integer(payload$ncomp %||% 3L)[1])
        if (is.na(ncomp)) ncomp <- 3L
        ncomp <- max(1L, min(5L, ncomp))
        seed <- suppressWarnings(as.integer(payload$seed %||% 34L)[1])
        if (is.na(seed)) seed <- 34L
        force_refresh <- parse_bool_val(payload$forceRefresh, default = FALSE)

        cache_key <- digest::digest(
            list(
                rid = eff_resampleID,
                mids = sort(modelsIDs),
                outcome = outcome_col,
                iter = iter,
                iter2 = iter2,
                permMode = perm_mode,
                scaleMode = scale_mode,
                includePlsda = include_plsda,
                ncomp = ncomp,
                seed = seed,
                v = 1L
            ),
            algo = "md5"
        )
        cache_dir <- perm_resolve_cache_dir()
        rds_path <- file.path(cache_dir, paste0("perm_chance_resp_v1_", cache_key, ".rds"))

        if (!force_refresh && file.exists(rds_path)) {
            cached <- tryCatch(readRDS(rds_path), error = function(e) NULL)
            if (is.list(cached) &&
                !is.null(cached$rawFoldsCsvPath) && file.exists(cached$rawFoldsCsvPath) &&
                !is.null(cached$vipCumCsvPath) && file.exists(cached$vipCumCsvPath) &&
                !is.null(cached$plots$distributions) && nzchar(cached$plots$distributions)) {
                return(list(success = TRUE, message = cached))
            }
        }
        if (force_refresh && file.exists(rds_path)) {
            try(unlink(rds_path), silent = TRUE)
        }

        # Load dataset strictly BEFORE mclapply
        main_df <- NULL
        if (!is.null(rd$remotePathMain) && length(rd$remotePathMain) > 0L && !is.na(rd$remotePathMain[1]) && nzchar(trimws(as.character(rd$remotePathMain[1])))) {
            p_main <- downloadDataset(rd$remotePathMain)
            if (!isFALSE(p_main) && file.exists(p_main)) {
                main_df <- loadDataFromFileSystem(p_main, retype = TRUE)
            }
        }
        if (is.null(main_df) || !is.data.frame(main_df) || nrow(main_df) == 0L) {
            parts <- list()
            if (!is.null(rd$remotePathTrain) && length(rd$remotePathTrain) > 0L && !is.na(rd$remotePathTrain[1]) && nzchar(trimws(as.character(rd$remotePathTrain[1])))) {
                p_tr <- downloadDataset(rd$remotePathTrain)
                if (!isFALSE(p_tr) && file.exists(p_tr)) parts[[length(parts) + 1L]] <- loadDataFromFileSystem(p_tr, retype = TRUE)
            }
            if (!is.null(rd$remotePathTest) && length(rd$remotePathTest) > 0L && !is.na(rd$remotePathTest[1]) && nzchar(trimws(as.character(rd$remotePathTest[1])))) {
                p_te <- downloadDataset(rd$remotePathTest)
                if (!isFALSE(p_te) && file.exists(p_te)) parts[[length(parts) + 1L]] <- loadDataFromFileSystem(p_te, retype = TRUE)
            }
            if (length(parts) > 0L) main_df <- do.call(rbind, parts)
        }
        if (is.null(main_df) || !is.data.frame(main_df) || nrow(main_df) < 4L || !(outcome_col %in% names(main_df))) {
            res$status <- 422L
            return(list(success = FALSE, message = "Unable to load valid resample dataset for permutation validation."))
        }

        # Map outcome labels via dataset_resamples_mappings
        raw_out <- as.character(main_df[[outcome_col]])
        maps <- tryCatch(db.apps.getDatasetResamplesMappings(eff_resampleID), error = function(e) NULL)
        levels_y <- unique(raw_out[!is.na(raw_out) & nzchar(trimws(raw_out))])
        if (is.data.frame(maps) && nrow(maps) > 0L && "class_column" %in% names(maps)) {
            sub_m <- maps[as.character(maps$class_column) == outcome_col, , drop = FALSE]
            if (nrow(sub_m) > 0L) {
                if ("class_possition" %in% names(sub_m)) {
                    sub_m <- sub_m[order(suppressWarnings(as.integer(sub_m$class_possition))), , drop = FALSE]
                }
                idx_m <- match(raw_out, as.character(sub_m$class_remapped))
                mapped <- as.character(sub_m$class_original[idx_m])
                has_m <- !is.na(mapped) & nzchar(mapped)
                raw_out[has_m] <- mapped[has_m]
                main_df[[outcome_col]] <- raw_out
                levels_y <- unique(c(intersect(as.character(sub_m$class_original), raw_out), unique(raw_out[!is.na(raw_out) & nzchar(trimws(raw_out))])))
            }
        }

        feat_df <- rd$features
        feature_cols <- if (is.data.frame(feat_df) && "remapped" %in% names(feat_df)) {
            as.character(feat_df$remapped)
        } else {
            setdiff(names(main_df), c(outcome_col, rd$survivalTime, rd$groupColumn))
        }
        feature_cols <- setdiff(intersect(feature_cols, names(main_df)), c(outcome_col, rd$survivalTime, rd$groupColumn))
        feature_orig_map <- if (is.data.frame(feat_df) && all(c("remapped", "original") %in% names(feat_df))) {
            stats::setNames(as.character(feat_df$original), as.character(feat_df$remapped))
        } else {
            NULL
        }

        group_vec <- if (!is.null(rd$groupColumn) && length(rd$groupColumn) > 0L && !is.na(rd$groupColumn[1]) && nzchar(trimws(as.character(rd$groupColumn[1]))) && (rd$groupColumn %in% names(main_df))) {
            as.character(main_df[[rd$groupColumn]])
        } else {
            NULL
        }

        n_test_val <- suppressWarnings(as.integer(own_df$samples_testing[1]))
        if (is.na(n_test_val) || n_test_val <= 0L) {
            if (!is.null(rd$remotePathTest) && length(rd$remotePathTest) > 0L && !is.na(rd$remotePathTest[1]) && nzchar(trimws(as.character(rd$remotePathTest[1])))) {
                p_te <- downloadDataset(rd$remotePathTest)
                if (!isFALSE(p_te) && file.exists(p_te)) {
                    n_test_val <- nrow(loadDataFromFileSystem(p_te, retype = FALSE))
                }
            }
        }

        # Load selected caret models metadata BEFORE mclapply
        caret_specs <- list()
        if (length(modelsIDs) > 0L) {
            m_details_df <- tryCatch(db.apps.getModelsDetailsData(modelsIDs), error = function(e) NULL)
            if (is.data.frame(m_details_df) && nrow(m_details_df) > 0L) {
                for (r_i in seq_len(nrow(m_details_df))) {
                    m_id <- as.integer(m_details_df$modelID[r_i])
                    m_method <- as.character(m_details_df$modelInternalID[r_i])
                    m_remote <- m_details_df$remotePathMain[r_i]
                    if (is.null(m_remote) || length(m_remote) == 0L || is.na(m_remote) || !nzchar(trimws(as.character(m_remote)))) {
                        extra_warnings <- c(extra_warnings, sprintf("Model %s (ID %d) file path missing and skipped.", m_method, m_id))
                        next
                    }
                    m_path <- downloadDataset(m_remote)
                    if (isFALSE(m_path) || !file.exists(m_path)) {
                        extra_warnings <- c(extra_warnings, sprintf("Model %s (ID %d) file missing and skipped.", m_method, m_id))
                        next
                    }
                    loaded_m <- loadRObject(m_path, FALSE)
                    fit_obj <- loaded_m$training$raw$data
                    if (is.null(fit_obj) || isTRUE(fit_obj$isSurvival) || identical(tolower(as.character(fit_obj$modelType %||% "")), "regression")) {
                        extra_warnings <- c(extra_warnings, sprintf("Model ID %d is not a classification caret model and was skipped.", m_id))
                        next
                    }
                    mi <- tryCatch(caret::getModelInfo(m_method, regex = FALSE)[[1]], error = function(e) NULL)
                    libs <- if (!is.null(mi$library)) as.character(mi$library) else if (!is.null(fit_obj$modelInfo$library)) as.character(fit_obj$modelInfo$library) else character(0)
                    has_prob <- isTRUE(fit_obj$control$classProbs) || (!is.null(mi) && is.function(mi$prob))
                    m_lbl <- paste0(m_method, " (#", m_id, ")")
                    caret_specs[[length(caret_specs) + 1L]] <- list(
                        modelID = m_id,
                        method = m_method,
                        label = m_lbl,
                        bestTune = fit_obj$bestTune,
                        hasProb = has_prob,
                        library = libs
                    )
                }
            }
        }

        out <- tryCatch(
            run_permutation_chance_engine(
                data_df = main_df,
                outcome_col = outcome_col,
                levels_y = levels_y,
                feature_cols = feature_cols,
                feature_orig_map = feature_orig_map,
                group_vec = group_vec,
                n_test = n_test_val,
                caret_specs = caret_specs,
                iter = iter,
                iter2 = iter2,
                perm_mode = perm_mode,
                scale_mode = scale_mode,
                include_plsda = include_plsda,
                ncomp = ncomp,
                seed = seed,
                resample_id = eff_resampleID,
                cache_key = cache_key,
                write_artifacts = TRUE
            ),
            error = function(e) e
        )
        if (inherits(out, "error")) {
            res$status <- 422L
            return(list(success = FALSE, message = conditionMessage(out)))
        }
        if (length(extra_warnings) > 0L) {
            out$warnings <- I(unique(c(as.character(out$warnings), extra_warnings)))
        }
        try(perm_atomic_save_rds(out, rds_path), silent = TRUE)
        p_perm_txt <- tryCatch({
            if (is.list(out$models) && length(out$models) > 0L && !is.null(out$models[[1]]$pValuePermutation)) {
                sprintf(" (top model p_perm = %.4g)", as.numeric(out$models[[1]]$pValuePermutation))
            } else {
                ""
            }
        }, error = function(e) "")
        pandora_log_user(
            uid = req$uid,
            channel = "plots",
            level = "SUCCESS",
            scope = pandora_resolve_resample_scope(eff_resampleID),
            event = "plots.permutation.done",
            message = sprintf(
                "Completed permutation & small-sample chance validation - %d repeat(s) x %d-fold CV across %d model(s)%s",
                as.integer(iter2),
                as.integer(iter),
                length(caret_specs) + (if (isTRUE(include_plsda)) 1L else 0L),
                p_perm_txt
            ),
            duration_ms = if (!is.null(req$t0_elapsed)) round((proc.time()[["elapsed"]] - req$t0_elapsed) * 1000) else NULL
        )
        req$.pandora_logged_custom <- TRUE
        list(success = TRUE, message = out)
    }
)
