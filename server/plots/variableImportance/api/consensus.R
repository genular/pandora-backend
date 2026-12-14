# Plumber API handler for POST /plots/exploration/variable-importance/consensus

pandora$handle$plots$variableImportance$consensus <- expression(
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

        modelsIDs <- unique(parse_int_vec_val(payload$modelsIDs))
        modelsIDs <- modelsIDs[modelsIDs > 0L]
        if (length(modelsIDs) == 0L) {
            res$status <- 400L
            return(list(success = FALSE, message = "At least 1 valid positive model ID is required in modelsIDs."))
        }

        if (!pandora_assert_owns_resamples(req, res, resampleID)) {
            return(list(success = FALSE, message = "Forbidden: you do not have access to this resample."))
        }
        if (!pandora_assert_owns_models(req, res, modelsIDs)) {
            return(list(success = FALSE, message = "Forbidden: one or more selected models do not belong to your account."))
        }

        own_sql <- DBI::sqlInterpolate(
            databasePool,
            "SELECT dq.uid AS uid, dr.data_source AS data_source, dr.dqid AS queueID
             FROM dataset_resamples dr
             INNER JOIN dataset_queue dq ON dq.id = dr.dqid
             WHERE dr.id = ?rid AND dq.uid = ?uid LIMIT 1;",
            rid = resampleID,
            uid = req_uid
        )
        own_df <- tryCatch(DBI::dbGetQuery(databasePool, own_sql), error = function(e) NULL)
        if (is.null(own_df) || !is.data.frame(own_df) || nrow(own_df) == 0L) {
            res$status <- 404L
            return(list(success = FALSE, message = "Resample was not found."))
        }

        eff_resampleID <- resampleID
        if (identical(as.integer(own_df$data_source[1]), 2L)) {
            child_id <- tryCatch(db.apps.getChildForResample(resampleID), error = function(e) NULL)
            if (!is.null(child_id) && !is.na(as.integer(child_id)) && as.integer(child_id) > 0L) {
                eff_resampleID <- as.integer(child_id)
            }
        }

        selectedOutcomeOptionsIDs <- unique(parse_int_vec_val(payload$selectedOutcomeOptionsIDs))
        top_k_max <- suppressWarnings(as.integer(payload$topKMax %||% 25L)[1])
        if (is.na(top_k_max)) top_k_max <- 25L
        top_k_max <- max(5L, min(50L, top_k_max))

        cv_folds <- suppressWarnings(as.integer(payload$cvFolds %||% 5L)[1])
        if (is.na(cv_folds)) cv_folds <- 5L
        cv_folds <- max(3L, min(10L, cv_folds))

        pareto_engine <- tolower(trimws(as.character(payload$paretoEngine %||% "auto")[1]))
        if (!(pareto_engine %in% c("auto", "ranger", "rf", "glmnet"))) pareto_engine <- "auto"

        min_mod_size <- suppressWarnings(as.integer(payload$minModuleSize %||% 3L)[1])
        if (is.na(min_mod_size)) min_mod_size <- 3L
        min_mod_size <- max(2L, min_mod_size)

        force_refresh <- parse_bool_val(payload$forceRefresh, default = FALSE)

        cache_key <- pandora_make_scoped_hash(
            list(
                rid = eff_resampleID,
                mids = sort(modelsIDs),
                selOut = sort(selectedOutcomeOptionsIDs),
                topK = top_k_max,
                cvFolds = cv_folds,
                engine = pareto_engine,
                minMod = min_mod_size,
                v = 3L
            ),
            uid = req_uid,
            hex_len = 40L
        )
        cache_dir <- get_plots_cache_dir(uid = req_uid)
        rds_path <- file.path(cache_dir, paste0("varimp_consensus_v4_", cache_key, ".rds"))

        try_read_cached <- function() {
            if (isTRUE(force_refresh) || !file.exists(rds_path)) {
                return(NULL)
            }
            cached <- tryCatch(readRDS(rds_path), error = function(e) NULL)
            cached_csv <- if (is.list(cached) && is.character(cached$leaderboardCsvHash) && nzchar(cached$leaderboardCsvHash)) {
                file.path(cache_dir, paste0(cached$leaderboardCsvHash, ".csv"))
            } else {
                ""
            }
            if (is.list(cached) && nzchar(cached_csv) && file.exists(cached_csv)) {
                if (exists("pandora_verify_response_assets", mode = "function") &&
                    !isTRUE(pandora_verify_response_assets(cached, cache_dir = cache_dir))) {
                    return(NULL)
                }
                cached$leaderboardCsvPath <- NULL
                try(pandora_register_temp_artifact(req_uid, cached_csv, "text/csv; charset=utf-8", cached$leaderboardCsvHash), silent = TRUE)
                return(list(success = TRUE, message = cached))
            }
            NULL
        }
        cached_resp <- try_read_cached()
        if (!is.null(cached_resp)) {
            return(cached_resp)
        }

        pandora_with_cache_lock(paste0("varimp_consensus:", rds_path), {
        cached_resp <- try_read_cached()
        if (!is.null(cached_resp)) {
            return(cached_resp)
        }
        if (force_refresh && file.exists(rds_path)) {
            try(unlink(rds_path), silent = TRUE)
        }

        resampleDetails <- tryCatch(db.apps.getFeatureSetData(eff_resampleID), error = function(e) NULL)
        if (is.null(resampleDetails) || length(resampleDetails) == 0L) {
            res$status <- 404L
            return(list(success = FALSE, message = "Unable to load resample metadata."))
        }
        rd <- resampleDetails[[1]]

        # Fetch models_variables across selected models (both overall drm_id = 0 and per-class drm_id > 0)
        vi_sql <- paste0(
            "SELECT mv.mid, mv.drm_id, mv.feature_name, mv.score_perc, mv.score_no, mv.rank, mp.internal_id AS modelInternalID ",
            "FROM models_variables mv ",
            "INNER JOIN models m ON m.id = mv.mid ",
            "LEFT JOIN models_packages mp ON mp.id = m.mpid ",
            "WHERE mv.mid IN (", paste(modelsIDs, collapse = ", "), ") ",
            "ORDER BY mv.mid ASC, mv.drm_id ASC, mv.rank ASC;"
        )
        vi_raw <- tryCatch(DBI::dbGetQuery(databasePool, vi_sql), error = function(e) NULL)
        if (is.null(vi_raw) || !is.data.frame(vi_raw) || nrow(vi_raw) == 0L) {
            res$status <- 422L
            return(list(success = FALSE, message = "No variable importance scores found in models_variables for the selected models."))
        }

        # Normalize to 1 row per (mid, feature_name): prefer drm_id == 0 when present; otherwise average per-class scores
        sel_pos_out <- selectedOutcomeOptionsIDs[selectedOutcomeOptionsIDs > 0L]
        norm_vi_parts <- list()
        model_meta_list <- list()
        u_mids <- unique(as.integer(vi_raw$mid))
        method_counts <- table(vapply(u_mids, function(m_i) {
            sub0 <- vi_raw[as.integer(vi_raw$mid) == m_i, , drop = FALSE]
            as.character(sub0$modelInternalID[1L] %||% paste0("model_", m_i))
        }, character(1L)))

        for (m_i in u_mids) {
            sub_m <- vi_raw[as.integer(vi_raw$mid) == m_i, , drop = FALSE]
            m_method <- as.character(sub_m$modelInternalID[1L] %||% paste0("model_", m_i))
            has_overall <- any(as.integer(sub_m$drm_id) == 0L, na.rm = TRUE)
            if (has_overall) {
                sub_use <- sub_m[as.integer(sub_m$drm_id) == 0L, , drop = FALSE]
            } else {
                sub_use <- sub_m
                if (length(sel_pos_out) > 0L && any(as.integer(sub_m$drm_id) %in% sel_pos_out)) {
                    sub_use <- sub_m[as.integer(sub_m$drm_id) %in% sel_pos_out, , drop = FALSE]
                }
            }
            sub_use$score_perc <- suppressWarnings(as.numeric(sub_use$score_perc))
            sub_use$score_no <- suppressWarnings(as.numeric(sub_use$score_no))
            u_fn <- unique(as.character(sub_use$feature_name))
            agg_sp <- vapply(u_fn, function(fn) {
                vals <- sub_use$score_perc[as.character(sub_use$feature_name) == fn]
                vals <- vals[is.finite(vals)]
                if (length(vals) > 0L) mean(vals) else NA_real_
            }, numeric(1L))
            agg_sn <- vapply(u_fn, function(fn) {
                vals <- sub_use$score_no[as.character(sub_use$feature_name) == fn]
                vals <- vals[is.finite(vals)]
                if (length(vals) > 0L) mean(vals) else NA_real_
            }, numeric(1L))
            if (any(!is.finite(agg_sp))) {
                fin_sn <- is.finite(agg_sn)
                if (any(fin_sn)) {
                    rng <- range(agg_sn[fin_sn])
                    rsc <- if (rng[2L] > rng[1L]) 100.0 * (agg_sn[fin_sn] - rng[1L]) / (rng[2L] - rng[1L]) else rep(0.0, sum(fin_sn))
                    agg_sp[fin_sn & !is.finite(agg_sp)] <- rsc[!is.finite(agg_sp[fin_sn])]
                }
                agg_sp[!is.finite(agg_sp)] <- 0.0
            }
            is_flat_mod <- (length(agg_sp) <= 1L && all(agg_sp == 0)) ||
                (length(agg_sp) > 1L && (max(agg_sp, na.rm = TRUE) - min(agg_sp, na.rm = TRUE) < 1e-6) && max(agg_sp, na.rm = TRUE) <= 1e-6)
            agg_rk <- if (is_flat_mod) rep(length(u_fn), length(u_fn)) else as.integer(rank(-agg_sp, ties.method = "min"))
            disp_m <- if (method_counts[[m_method]] > 1L) paste0(m_method, " (#", m_i, ")") else m_method
            norm_df_m <- data.frame(
                mid = rep(as.integer(m_i), length(u_fn)),
                feature_name = u_fn,
                score_perc = as.numeric(agg_sp),
                score_no = as.numeric(agg_sn),
                rank = as.integer(agg_rk),
                modelInternalID = rep(m_method, length(u_fn)),
                isFlat = rep(isTRUE(is_flat_mod), length(u_fn)),
                stringsAsFactors = FALSE
            )
            norm_vi_parts[[length(norm_vi_parts) + 1L]] <- norm_df_m
            model_meta_list[[length(model_meta_list) + 1L]] <- list(
                mid = as.integer(m_i),
                method = m_method,
                label = if (is_flat_mod) paste0(disp_m, " [Flat]") else disp_m,
                isFlat = isTRUE(is_flat_mod)
            )
        }

        vi_all_df <- do.call(rbind, norm_vi_parts)
        has_non_flat <- any(!vi_all_df$isFlat)
        vi_df <- if (has_non_flat) vi_all_df[!vi_all_df$isFlat, , drop = FALSE] else vi_all_df
        excluded_flat_models <- vapply(
            Filter(function(mm) isTRUE(mm$isFlat), model_meta_list),
            function(mm) paste0(mm$method, " (#", mm$mid, ")"),
            character(1L)
        )
        if (!has_non_flat) excluded_flat_models <- character(0)

        # Load strictly TRAINING partition (fallback to main ONLY if train path absent; NEVER touch remotePathTest)
        train_df <- NULL
        if (!is.null(rd$remotePathTrain) && length(rd$remotePathTrain) > 0L && !is.na(rd$remotePathTrain[1]) && nzchar(trimws(as.character(rd$remotePathTrain[1])))) {
            p_tr <- downloadDataset(rd$remotePathTrain)
            if (!isFALSE(p_tr) && file.exists(p_tr)) {
                train_df <- loadDataFromFileSystem(p_tr, retype = TRUE)
            }
        }
        if (is.null(train_df) && !is.null(rd$remotePathMain) && length(rd$remotePathMain) > 0L && !is.na(rd$remotePathMain[1]) && nzchar(trimws(as.character(rd$remotePathMain[1])))) {
            p_main <- downloadDataset(rd$remotePathMain)
            if (!isFALSE(p_main) && file.exists(p_main)) {
                train_df <- loadDataFromFileSystem(p_main, retype = TRUE)
            }
        }

        outcome_col <- as.character(rd$outcome$remapped[1])
        outcome_mode <- tolower(trimws(as.character(rd$outcomeMode %||% "classification")[1]))
        surv_time_col <- rd$survivalTime

        selected_classes <- NULL
        if (identical(outcome_mode, "classification") && is.data.frame(train_df) && (outcome_col %in% names(train_df))) {
            maps <- tryCatch(db.apps.getDatasetResamplesMappings(eff_resampleID), error = function(e) NULL)
            if (is.data.frame(maps) && nrow(maps) > 0L && "class_column" %in% names(maps)) {
                sub_m <- maps[as.character(maps$class_column) == outcome_col, , drop = FALSE]
                if (nrow(sub_m) > 0L) {
                    raw_out <- as.character(train_df[[outcome_col]])
                    idx_m <- match(raw_out, as.character(sub_m$class_remapped))
                    mapped <- as.character(sub_m$class_original[idx_m])
                    has_m <- !is.na(mapped) & nzchar(mapped)
                    raw_out[has_m] <- mapped[has_m]
                    train_df[[outcome_col]] <- raw_out

                    sel_ids <- selectedOutcomeOptionsIDs[selectedOutcomeOptionsIDs > 0L]
                    if (length(sel_ids) >= 2L) {
                        matched_m <- sub_m[suppressWarnings(as.integer(sub_m$id)) %in% sel_ids, , drop = FALSE]
                        if (nrow(matched_m) >= 2L) {
                            selected_classes <- unique(as.character(matched_m$class_original))
                        }
                    }
                }
            }
        }

        feat_df <- rd$features
        feature_orig_map <- if (is.data.frame(feat_df) && all(c("remapped", "original") %in% names(feat_df))) {
            stats::setNames(as.character(feat_df$original), as.character(feat_df$remapped))
        } else {
            NULL
        }

        leaderboard <- tryCatch(
            compute_signed_consensus(
                var_imp_df = vi_df,
                train_df = train_df,
                outcome_col = outcome_col,
                outcome_mode = outcome_mode,
                survival_time_col = surv_time_col,
                feature_orig_map = feature_orig_map,
                selected_classes = selected_classes
            ),
            error = function(e) e
        )
        if (inherits(leaderboard, "error")) {
            res$status <- 422L
            return(list(success = FALSE, message = conditionMessage(leaderboard)))
        }

        csv_hash <- paste0("consensus_biomarkers_", cache_key)
        csv_path <- file.path(cache_dir, paste0(csv_hash, ".csv"))
        cons_atomic_write_csv(leaderboard_to_df(leaderboard), csv_path)
        try(pandora_register_temp_artifact(req_uid, csv_path, "text/csv; charset=utf-8", csv_hash), silent = TRUE)

        group_vec <- if (!is.null(rd$groupColumn) && length(rd$groupColumn) > 0L && !is.na(rd$groupColumn[1]) && nzchar(trimws(as.character(rd$groupColumn[1]))) && is.data.frame(train_df) && (rd$groupColumn %in% names(train_df))) {
            as.character(train_df[[rd$groupColumn]])
        } else {
            NULL
        }

        pareto <- tryCatch(
            build_pareto_panel(
                leaderboard_list = leaderboard,
                train_df = train_df,
                outcome_col = outcome_col,
                outcome_mode = outcome_mode,
                survival_time_col = surv_time_col,
                group_vec = group_vec,
                pre_process = rd$preProcess,
                top_k_max = top_k_max,
                cv_folds = cv_folds,
                pareto_engine = pareto_engine,
                selected_classes = selected_classes,
                cache_key = cache_key,
                cache_dir = cache_dir,
                write_plot = TRUE
            ),
            error = function(e) list(curve = data.frame(), optimalK1SE = NULL, bestK = NULL, panelFeatures = character(0), panelFeaturesByK = list(), plot = NULL, plot_png = NULL, error = conditionMessage(e))
        )

        # Build SIMON one-click handoff payload preserving original Vuex feature objects
        panel_feat_objs <- list()
        if (is.data.frame(feat_df) && "remapped" %in% names(feat_df) && length(pareto$panelFeatures) > 0L) {
            m_idx <- match(as.character(pareto$panelFeatures), as.character(feat_df$remapped))
            m_idx <- m_idx[!is.na(m_idx)]
            if (length(m_idx) > 0L) {
                matched_rows <- feat_df[m_idx, , drop = FALSE]
                panel_feat_objs <- lapply(seq_len(nrow(matched_rows)), function(ri) {
                    as.list(matched_rows[ri, , drop = FALSE])
                })
            }
        }
        simon_handoff <- list(
            optimalK1SE = pareto$optimalK1SE,
            bestK = pareto$bestK,
            panelFeatures = pareto$panelFeatures,
            panelFeaturesByK = pareto$panelFeaturesByK,
            panelFeatureObjects = panel_feat_objs,
            queueID = as.integer(rd$queueID),
            resampleID = as.integer(eff_resampleID),
            outcomeObject = rd$outcome,
            outcomeMode = outcome_mode,
            preProcess = rd$preProcess
        )

        btm <- tryCatch(
            run_btm_enrichment(
                leaderboard_list = leaderboard,
                min_module_size = min_mod_size,
                cache_key = cache_key,
                cache_dir = cache_dir,
                write_plot = TRUE
            ),
            error = function(e) list(status = "error", matchedFeaturesCount = 0L, totalFeatures = length(leaderboard), modules = list(), plot = NULL, plot_png = NULL, statusNote = conditionMessage(e))
        )

        # Build Cross-Model Biomarker x Model Concordance Matrix (top 30 consensus features x all selected models)
        ord_mm <- order(vapply(model_meta_list, function(mm) if (isTRUE(mm$isFlat)) 1L else 0L, integer(1L)))
        ordered_models <- model_meta_list[ord_mm]
        top_lb <- head(leaderboard, min(30L, length(leaderboard)))
        cm_feat_rems <- vapply(top_lb, function(r) as.character(r$feature), character(1L))
        cm_feat_lbls <- vapply(top_lb, function(r) as.character(r$original %||% r$feature), character(1L))
        cm_mod_lbls <- vapply(ordered_models, function(mm) as.character(mm$label), character(1L))
        cm_cells <- list()
        for (mi_idx in seq_along(ordered_models)) {
            m_obj <- ordered_models[[mi_idx]]
            sub_mv <- vi_all_df[as.integer(vi_all_df$mid) == m_obj$mid, , drop = FALSE]
            for (fi_idx in seq_along(cm_feat_rems)) {
                f_rem <- cm_feat_rems[fi_idx]
                hit_idx <- match(f_rem, as.character(sub_mv$feature_name))
                sp_val <- if (!is.na(hit_idx)) round(as.numeric(sub_mv$score_perc[hit_idx]), 1) else 0.0
                rk_val <- if (!is.na(hit_idx)) as.integer(sub_mv$rank[hit_idx]) else length(cm_feat_rems)
                cm_cells[[length(cm_cells) + 1L]] <- list(
                    as.integer(mi_idx - 1L),
                    as.integer(fi_idx - 1L),
                    sp_val,
                    rk_val
                )
            }
        }
        cross_model_matrix <- list(
            models = unname(as.list(cm_mod_lbls)),
            features = unname(as.list(cm_feat_lbls)),
            featureRemapped = unname(as.list(cm_feat_rems)),
            cells = cm_cells
        )

        resp_obj <- list(
            resampleID = as.integer(eff_resampleID),
            queueID = as.integer(rd$queueID),
            outcomeColumn = outcome_col,
            outcomeMode = outcome_mode,
            modelsIDs = I(as.integer(modelsIDs)),
            excludedFlatModels = unname(as.list(excluded_flat_models)),
            totalFeatures = as.integer(length(leaderboard)),
            leaderboard = leaderboard,
            leaderboardCsvHash = csv_hash,
            crossModelMatrix = cross_model_matrix,
            pareto = list(
                curve = pareto$curve,
                optimalK1SE = pareto$optimalK1SE,
                bestK = pareto$bestK,
                panelFeatures = pareto$panelFeatures,
                panelFeaturesByK = pareto$panelFeaturesByK,
                plot = pareto$plot,
                plot_png = pareto$plot_png
            ),
            simonHandoff = simon_handoff,
            btmEnrichment = btm
        )

        try(cons_atomic_save_rds(resp_obj, rds_path), silent = TRUE)
        btm_hits <- if (is.list(btm) && is.list(btm$modules)) length(btm$modules) else 0L
        pareto_txt <- if (!is.null(pareto$optimalK1SE) && is.finite(suppressWarnings(as.numeric(pareto$optimalK1SE)))) {
            sprintf(", 1-SE minimal panel k* = %d", as.integer(pareto$optimalK1SE))
        } else {
            ""
        }
        pandora_log_user(
            uid = req$uid,
            channel = "plots",
            level = "SUCCESS",
            scope = paste0("Queue #", as.integer(rd$queueID), " / Split #", as.integer(eff_resampleID)),
            event = "plots.consensus.done",
            message = sprintf(
                "Computed signed consensus biomarkers across %d model(s) - %d ranked features%s, %d BTM module(s) evaluated",
                length(modelsIDs),
                length(leaderboard),
                pareto_txt,
                btm_hits
            ),
            duration_ms = if (!is.null(req$t0_elapsed)) round((proc.time()[["elapsed"]] - req$t0_elapsed) * 1000) else NULL
        )
        req$.pandora_logged_custom <- TRUE
        list(success = TRUE, message = resp_obj)
        })
    }
)
