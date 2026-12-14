# ==============================================================================
# Model Interpretation Plumber API Endpoints
#   - GET /plots/model-interpretation/samples
#   - GET /plots/model-interpretation/render-plot
# ==============================================================================

pandora_interp_load_ranked_bundles <- function(resampleID, modelsIDs, settings = list()) {
    modelsDetails <- db.apps.getModelsDetailsData(modelsIDs)
    if (is.null(modelsDetails) || nrow(modelsDetails) == 0L) {
        return(list(ok = FALSE, error = "No matching models found for selected IDs.", bundles = list()))
    }

    bundles <- list()
    seen_methods <- character(0)
    cached_db_maps <- if (is.finite(resampleID) && resampleID > 0 && exists("db.apps.getDatasetResamplesMappings", mode = "function")) {
        tryCatch(db.apps.getDatasetResamplesMappings(resampleID), error = function(e) NULL)
    } else NULL
    outcome_meta_cache <- list()

    for (i in seq_len(nrow(modelsDetails))) {
        model_row <- modelsDetails[i, , drop = FALSE]
        modelPath <- downloadDataset(model_row$remotePathMain)
        if (isFALSE(modelPath) || is.na(modelPath)) {
            next
        }
        loaded_model <- tryCatch(loadRObject(modelPath, TRUE), error = function(e) NULL)
        if (is.null(loaded_model) || !isTRUE(loaded_model$training$raw$status)) {
            next
        }
        m_key <- as.character(model_row$modelInternalID %||% loaded_model$training$raw$data$method %||% paste0("model_", model_row$modelID))[1L]
        if (m_key %in% seen_methods) {
            m_key <- paste0(m_key, "_", model_row$modelID)
        }
        seen_methods <- c(seen_methods, m_key)

        om_mode <- pandora_detect_interp_mode(loaded_model)
        om_col <- as.character(loaded_model$info$outcome %||% "")[1L]
        om_lvls <- paste(as.character(loaded_model$training$raw$data$levels %||% character(0)), collapse = "\x1f")
        om_key <- paste(om_mode, om_col, om_lvls, sep = "||")
        resolved_om <- outcome_meta_cache[[om_key]]
        if (is.null(resolved_om)) {
            resolved_om <- tryCatch(
                pandora_resolve_outcome_meta(
                    loaded_model,
                    resampleID = resampleID,
                    outcome_mode = om_mode,
                    settings = settings,
                    db_maps_override = cached_db_maps,
                    has_db_maps_override = TRUE
                ),
                error = function(e) NULL
            )
            if (!is.null(resolved_om)) {
                outcome_meta_cache[[om_key]] <- resolved_om
            }
        }

        b <- tryCatch(
            pandora_build_model_predictor_bundle(
                m_key,
                model_row,
                loaded_model,
                resampleID = resampleID,
                settings = settings,
                cached_outcome_meta = resolved_om,
                db_maps_override = cached_db_maps,
                has_db_maps_override = TRUE
            ),
            error = function(e) {
                cat("===> WARNING (modelInterpretation): Failed building bundle for ", m_key, ": ", conditionMessage(e), "\n")
                NULL
            }
        )
        if (!is.null(b)) {
            bundles[[length(bundles) + 1L]] <- b
        }
    }

    if (length(bundles) == 0L) {
        return(list(ok = FALSE, error = "No valid trained models could be loaded for interpretation.", bundles = list()))
    }

    ranked <- pandora_rank_model_bundles(bundles)
    list(ok = TRUE, error = NULL, bundles = ranked)
}

pandora_interp_append_plot <- function(res_list, slot_name, method_key, item_key, tmp_path, asset_hash = NULL, cache_dir = NULL) {
    if (is.null(tmp_path) || !file.exists(tmp_path)) {
        return(res_list)
    }
    ref <- pandora_publish_plot_asset(tmp_path, asset_hash = asset_hash, convert_png = TRUE, cache_dir = cache_dir)
    if (isFALSE(ref)) {
        return(res_list)
    }
    png_slot <- paste0(slot_name, "_png")
    if (is.null(res_list[[slot_name]])) res_list[[slot_name]] <- list()
    if (is.null(res_list[[slot_name]][[method_key]])) res_list[[slot_name]][[method_key]] <- list()
    res_list[[slot_name]][[method_key]][[item_key]] <- ref

    if (is.null(res_list[[png_slot]])) res_list[[png_slot]] <- list()
    if (is.null(res_list[[png_slot]][[method_key]])) res_list[[png_slot]][[method_key]] <- list()
    res_list[[png_slot]][[method_key]][[item_key]] <- ref
    res_list
}

#' @GET /plots/model-interpretation/samples
pandora$handle$plots$modelInterpretation$getSamples <- expression(
    function(req = NULL, res = NULL, ...) {
        args <- as.list(match.call())

        resampleID <- if ("resampleID" %in% names(args)) suppressWarnings(as.numeric(args$resampleID)[1L]) else 0
        modelsIDs <- if ("modelsIDs" %in% names(args)) tryCatch(jsonlite::fromJSON(args$modelsIDs), error = function(e) NULL) else NULL
        settings <- if ("settings" %in% names(args)) tryCatch(jsonlite::fromJSON(args$settings), error = function(e) list()) else list()
        if (!is.list(settings)) settings <- list()

        if (!pandora_require_auth(req, res)) {
            return(list(success = FALSE, message = "Authentication required"))
        }
        if (!is.na(resampleID) && resampleID != 0) {
            if (!pandora_assert_owns_resamples(req, res, resampleID)) {
                return(list(success = FALSE, message = "Forbidden"))
            }
        }
        if (!pandora_assert_owns_models(req, res, modelsIDs)) {
            return(list(success = FALSE, message = "Forbidden"))
        }

        force_refresh <- isTRUE(settings$forceRefresh) ||
            identical(tolower(trimws(as.character(args$forceRefresh %||% "")[1L])), "true")

        norm_m <- paste(sort(suppressWarnings(as.integer(unlist(modelsIDs)))), collapse = ",")
        tc_key <- as.character(settings$targetClass %||% paste(unlist(settings$selectedOutcomeOptionsIDs %||% 0), collapse = ","))[1L]
        cache_dir <- if (exists("resolve_plots_cache_dir", mode = "function")) resolve_plots_cache_dir() else tempdir(check = TRUE)
        cache_hash <- pandora_make_scoped_hash(paste0("interp_samples_v4_", resampleID, "_", norm_m, "_", tc_key), uid = req$uid, hex_len = 32L)
        cache_path <- file.path(cache_dir, paste0("model_interp_samples_v4_", cache_hash, ".rds"))

        if (!isTRUE(force_refresh) && file.exists(cache_path)) {
            cached <- tryCatch(readRDS(cache_path), error = function(e) NULL)
            if (is.list(cached) && isTRUE(cached$success)) {
                return(cached)
            }
        }

        loaded <- pandora_interp_load_ranked_bundles(resampleID, modelsIDs, settings = settings)
        if (!isTRUE(loaded$ok)) {
            return(list(success = FALSE, message = loaded$error %||% "Unable to load selected models."))
        }

        overview <- pandora_build_interp_overview(loaded$bundles)
        resp <- list(success = TRUE, message = overview)
        if (exists("atomicSaveRDS", mode = "function")) {
            tryCatch(atomicSaveRDS(resp, cache_path), error = function(e) NULL)
        }
        resp
    }
)

#' @GET /plots/model-interpretation/render-plot
pandora$handle$plots$modelInterpretation$renderPlot <- expression(
    function(req = NULL, res = NULL, ...) {
        args <- as.list(match.call())

        resampleID <- if ("resampleID" %in% names(args)) suppressWarnings(as.numeric(args$resampleID)[1L]) else 0
        modelsIDs <- if ("modelsIDs" %in% names(args)) tryCatch(jsonlite::fromJSON(args$modelsIDs), error = function(e) NULL) else NULL

        if (!pandora_require_auth(req, res)) {
            return(list(success = FALSE, message = "Authentication required"))
        }
        if ("resampleID" %in% names(args) && !is.na(resampleID) && resampleID != 0) {
            if (!pandora_assert_owns_resamples(req, res, resampleID)) {
                return(list(success = FALSE, message = "Forbidden"))
            }
        }
        if (!pandora_assert_owns_models(req, res, modelsIDs)) {
            return(list(success = FALSE, message = "Forbidden"))
        }

        settings <- if ("settings" %in% names(args)) tryCatch(jsonlite::fromJSON(args$settings), error = function(e) list()) else list()
        if (!is.list(settings)) settings <- list()

        if (is_var_empty(settings$theme)) settings$theme <- "theme_bw"
        if (is_var_empty(settings$colorPalette)) settings$colorPalette <- "Set1"
        if (is_var_empty(settings$fontSize)) settings$fontSize <- 13
        if (is_var_empty(settings$pointSize)) settings$pointSize <- 1.2
        if (is_var_empty(settings$labelSize)) settings$labelSize <- 3.6

        dims <- pandora_clamp_plot_dims(settings$plot_size, settings$aspect_ratio, default_size = 10, default_ratio = 1.35)
        settings$plot_size <- dims$plot_size
        settings$aspect_ratio <- dims$aspect_ratio

        if (is_var_empty(settings$displayVariableImportance, "displayVariableImportance")) {
            settings$displayVariableImportance <- NULL
        }
        if (is_var_empty(settings$selectedPlots, "selectedPlots")) {
            settings$selectedPlots <- c("iml_featureeffect_pdp_ice")
        }

        include_pub_svg <- !identical(settings$includePublicationSvg, FALSE)
        analysis_mode <- tolower(trimws(as.character(settings$analysisMode %||% "")[1L]))
        effect_type <- tolower(trimws(as.character(settings$effectType %||% "pdp_ice")[1L]))
        surface_type <- tolower(trimws(as.character(settings$surfaceType %||% "ale_2d")[1L]))
        local_method <- tolower(trimws(as.character(settings$localMethod %||% "both")[1L]))

        force_refresh <- isTRUE(settings$forceRefresh) ||
            isTRUE(args$forceRefresh) ||
            identical(tolower(trimws(as.character(args$forceRefresh %||% "")[1L])), "true")

        settings_for_hash <- settings
        settings_for_hash$forceRefresh <- NULL
        settings_hash_str <- jsonlite::toJSON(settings_for_hash, auto_unbox = TRUE, null = "null")
        norm_model_ids <- paste(sort(suppressWarnings(as.integer(unlist(modelsIDs)))), collapse = ",")

        cache_dir <- if (exists("resolve_plots_cache_dir", mode = "function")) {
            resolve_plots_cache_dir()
        } else if (exists("get_plots_cache_dir", mode = "function")) {
            get_plots_cache_dir()
        } else {
            tempdir(check = TRUE)
        }

        scoped_base_hash <- pandora_make_scoped_hash(
            paste0(resampleID, "_", norm_model_ids, "_", settings_hash_str, "_exploration_interpretation_v6"),
            uid = req$uid,
            hex_len = 32L
        )
        resp_cache_path <- file.path(cache_dir, paste0("model_interp_resp_v6_", scoped_base_hash, ".rds"))

        try_serve_cached_interp <- function() {
            if (!file.exists(resp_cache_path)) {
                return(NULL)
            }
            resp_check <- tryCatch(readRDS(resp_cache_path), error = function(e) NULL)
            if (is.list(resp_check) && isTRUE(as.logical(resp_check$success)[1L])) {
                # Re-register cached download artifacts so TTL stays fresh
                msg_c <- resp_check$message
                if (is.list(msg_c)) {
                    if (exists("pandora_verify_response_assets", mode = "function") &&
                        !isTRUE(pandora_verify_response_assets(msg_c, cache_dir = cache_dir))) {
                        return(NULL)
                    }
                    if (!is.null(msg_c$saveObjectHash) && nzchar(msg_c$saveObjectHash)) {
                        rdata_p <- file.path(cache_dir, paste0(msg_c$saveObjectHash, ".Rdata"))
                        if (file.exists(rdata_p)) {
                            try(pandora_register_temp_artifact(req$uid, rdata_p, "application/octet-stream", msg_c$saveObjectHash), silent = TRUE)
                        }
                    }
                    csv_h <- if (is.list(msg_c$structured)) msg_c$structured$csvArtifactHash else NULL
                    if (!is.null(csv_h) && nzchar(csv_h)) {
                        csv_p <- file.path(cache_dir, paste0(csv_h, ".csv"))
                        if (file.exists(csv_p)) {
                            try(pandora_register_temp_artifact(req$uid, csv_p, "text/csv; charset=utf-8", csv_h), silent = TRUE)
                        }
                    }
                }
                return(resp_check)
            }
            NULL
        }

        if (!isTRUE(force_refresh)) {
            cached_hit <- try_serve_cached_interp()
            if (!is.null(cached_hit)) {
                return(cached_hit)
            }
        }

        interp_lock_key <- paste0("model_interp_resp_v6_", scoped_base_hash)
        run_interp_cold <- function() {
            if (isTRUE(force_refresh)) {
                if (file.exists(resp_cache_path)) invisible(unlink(resp_cache_path))
            } else {
                cached_hit <- try_serve_cached_interp()
                if (!is.null(cached_hit)) {
                    return(cached_hit)
                }
            }

        loaded <- pandora_interp_load_ranked_bundles(resampleID, modelsIDs, settings = settings)
        if (!isTRUE(loaded$ok)) {
            return(list(success = FALSE, message = loaded$error %||% "No matching valid models found."))
        }
        bundles <- loaded$bundles
        primary_b <- bundles[[1L]]
        overview <- pandora_build_interp_overview(bundles)

        # Resolve active feature list (default top 3 consensus features)
        default_top_rems <- head(vapply(overview$featureCatalog, function(fc) as.character(fc$remapped), character(1L)), 3L)
        req_feats_raw <- if (!is.null(settings$displayVariableImportance) && length(settings$displayVariableImportance) > 0L) {
            settings$displayVariableImportance
        } else {
            default_top_rems
        }
        selected_features <- pandora_resolve_requested_features(req_feats_raw, primary_b, default_n = 3L, max_n = 12L)

        # Determine which computation blocks to run (explicit analysisMode OR legacy selectedPlots)
        sel_plots <- as.character(unlist(settings$selectedPlots))
        run_effects <- FALSE
        run_interactions <- FALSE
        run_global <- FALSE
        run_local <- FALSE

        if (analysis_mode %in% c("effects", "interactions", "global", "local")) {
            run_effects <- identical(analysis_mode, "effects")
            run_interactions <- identical(analysis_mode, "interactions")
            run_global <- identical(analysis_mode, "global")
            run_local <- identical(analysis_mode, "local")
        } else {
            analysis_mode <- "legacy"
            run_effects <- any(c("iml_featureeffect_pdp_ice", "scatter", "ice", "iml_ale_1d", "iml_c_ice") %in% sel_plots)
            run_interactions <- any(c("iml_interaction", "iml_featureeffect_ale", "heatmap") %in% sel_plots)
            run_global <- any(c("iml_featureimp", "iml_surrogate") %in% sel_plots)
            run_local <- any(c("lime", "iml_shapley") %in% sel_plots)
            if (!any(c(run_effects, run_interactions, run_global, run_local))) {
                run_effects <- TRUE
            }
        }

        res.data <- list(
            scatter = list(),
            heatmap = list(),
            ice = list(),
            lime = list(),
            iml_featureimp = list(),
            iml_interaction = list(),
            iml_featureeffect_ale = list(),
            iml_featureeffect_pdp_ice = list(),
            iml_surrogate = list(),
            iml_shapley = list(),
            multimodel_effect = list()
        )

        structured_out <- list(
            mode = analysis_mode,
            selectedFeatures = pandora_as_json_array(selected_features),
            effects = NULL,
            interactions = NULL,
            global = NULL,
            local = NULL,
            csvArtifactHash = NULL
        )
        active_csv_df <- data.frame()
        render_tasks <- list()
        queue_render_task <- function(base_hash, slots, render_fn) {
            idx_t <- length(render_tasks) + 1L
            render_tasks[[idx_t]] <<- list(
                idx = idx_t,
                base_hash = base_hash,
                slots = slots,
                render_fn = render_fn
            )
        }

        # ----------------------------------------------------------------------
        # Execute Mode 1: 1D Feature Effects
        # ----------------------------------------------------------------------
        if (run_effects) {
            eff_res <- pandora_compute_1d_effects(bundles, selected_features, settings = settings)
            structured_out$effects <- eff_res$byModel
            if (nrow(eff_res$csvDf) > 0L) active_csv_df <- eff_res$csvDf

            if (include_pub_svg) {
                for (b in bundles) {
                    m_effs <- eff_res$byModel[[b$method]]
                    if (is.null(m_effs)) next
                    for (f_rem in names(m_effs)) {
                        f_obj <- m_effs[[f_rem]]
                        f_key <- f_obj$original %||% f_rem
                        h_1d <- digest::digest(paste0(scoped_base_hash, "_1d_", b$method, "_", f_rem, "_", effect_type), algo = "md5", serialize = FALSE)
                        slots_1d <- list(list(slot = "iml_featureeffect_pdp_ice", method = b$method, key = f_key))
                        # Populate legacy scatter / ice slots if explicitly requested
                        if ("scatter" %in% sel_plots && identical(analysis_mode, "legacy")) {
                            sc_key <- paste0(f_key, "_", b$outcomeMeta$outcomeSanitized)
                            slots_1d[[length(slots_1d) + 1L]] <- list(slot = "scatter", method = b$method, key = sc_key)
                        }
                        if ("ice" %in% sel_plots && identical(analysis_mode, "legacy")) {
                            slots_1d[[length(slots_1d) + 1L]] <- list(slot = "ice", method = b$method, key = f_key)
                        }
                        fn_1d <- local({
                            obj_c <- f_obj
                            meth_c <- b$method
                            ylab_c <- b$outcomeMeta$yAxisLabel
                            et_c <- effect_type
                            st_c <- settings
                            function(uh) plot_pub_effect_1d(obj_c, meth_c, ylab_c, effect_type = et_c, settings = st_c, tmp_hash = uh)
                        })
                        queue_render_task(h_1d, slots_1d, fn_1d)
                    }
                }
                if (length(bundles) >= 2L) {
                    for (f_rem in selected_features) {
                        f_key <- unname(primary_b$frames$renameSanitized[[f_rem]] %||% f_rem)
                        h_mm <- digest::digest(paste0(scoped_base_hash, "_mm1d_", f_rem, "_", effect_type), algo = "md5", serialize = FALSE)
                        fn_mm <- local({
                            bm_c <- eff_res$byModel
                            fr_c <- f_rem
                            ylab_c <- primary_b$outcomeMeta$yAxisLabel
                            et_c <- effect_type
                            ms_c <- overview$modelsSummary
                            st_c <- settings
                            function(uh) plot_pub_multimodel_effect_1d(bm_c, fr_c, ylab_c, effect_type = et_c, models_summary = ms_c, settings = st_c, tmp_hash = uh)
                        })
                        queue_render_task(h_mm, list(list(slot = "multimodel_effect", method = "comparison", key = f_key)), fn_mm)
                    }
                }
            }
        }

        # ----------------------------------------------------------------------
        # Execute Mode 2: 2D Feature Interactions
        # ----------------------------------------------------------------------
        if (run_interactions) {
            ia_res <- pandora_compute_2d_interactions(bundles, selected_features, settings = settings)
            structured_out$interactions <- ia_res$byModel
            if (nrow(ia_res$csvDf) > 0L && nrow(active_csv_df) == 0L) active_csv_df <- ia_res$csvDf

            if (include_pub_svg) {
                for (b in bundles) {
                    ia_obj <- ia_res$byModel[[b$method]]
                    if (is.null(ia_obj)) next
                    pair_key <- paste0(ia_obj$focalFeature$original, "_vs_", ia_obj$partnerFeature$original)
                    h_2d <- digest::digest(paste0(scoped_base_hash, "_2d_", b$method, "_", pair_key, "_", surface_type), algo = "md5", serialize = FALSE)
                    slots_2d <- list(list(slot = "iml_interaction", method = b$method, key = pair_key))
                    if (identical(analysis_mode, "legacy")) {
                        if ("iml_featureeffect_ale" %in% sel_plots) {
                            slots_2d[[length(slots_2d) + 1L]] <- list(slot = "iml_featureeffect_ale", method = b$method, key = pair_key)
                        }
                        if ("heatmap" %in% sel_plots) {
                            slots_2d[[length(slots_2d) + 1L]] <- list(slot = "heatmap", method = b$method, key = pair_key)
                        }
                    }
                    fn_2d <- local({
                        obj_c <- ia_obj
                        meth_c <- b$method
                        ylab_c <- b$outcomeMeta$yAxisLabel
                        sf_c <- surface_type
                        st_c <- settings
                        function(uh) plot_pub_interactions_panel(obj_c, meth_c, ylab_c, surface_type = sf_c, settings = st_c, tmp_hash = uh)
                    })
                    queue_render_task(h_2d, slots_2d, fn_2d)
                }
            }
        }

        # ----------------------------------------------------------------------
        # Execute Mode 3: Global Attribution & Tree Surrogate
        # ----------------------------------------------------------------------
        if (run_global) {
            glob_res <- pandora_compute_global_attribution(bundles, settings = settings)
            structured_out$global <- glob_res$byModel
            if (nrow(glob_res$csvDf) > 0L && nrow(active_csv_df) == 0L) active_csv_df <- glob_res$csvDf

            if (include_pub_svg) {
                for (b in bundles) {
                    g_obj <- glob_res$byModel[[b$method]]
                    if (is.null(g_obj)) next
                    out_key <- b$outcomeMeta$outcomeSanitized %||% "Permutation_Importance"
                    h_gi <- digest::digest(paste0(scoped_base_hash, "_gi_", b$method), algo = "md5", serialize = FALSE)
                    fn_gi <- local({
                        obj_c <- g_obj
                        meth_c <- b$method
                        st_c <- settings
                        function(uh) plot_pub_global_importance(obj_c, meth_c, settings = st_c, tmp_hash = uh)
                    })
                    queue_render_task(h_gi, list(list(slot = "iml_featureimp", method = b$method, key = out_key)), fn_gi)

                    if (!is.null(g_obj$surrogate)) {
                        h_ts <- digest::digest(paste0(scoped_base_hash, "_ts_", b$method), algo = "md5", serialize = FALSE)
                        fn_ts <- local({
                            obj_c <- g_obj$surrogate
                            meth_c <- b$method
                            ylab_c <- b$outcomeMeta$yAxisLabel
                            st_c <- settings
                            function(uh) plot_pub_tree_surrogate(obj_c, meth_c, ylab_c, settings = st_c, tmp_hash = uh)
                        })
                        queue_render_task(h_ts, list(list(slot = "iml_surrogate", method = b$method, key = "Decision_Tree_Surrogate")), fn_ts)
                    }
                }
            }
        }

        # ----------------------------------------------------------------------
        # Execute Mode 4: Local Sample Explanations (Shapley & LIME)
        # ----------------------------------------------------------------------
        if (run_local) {
            loc_res <- pandora_compute_local_explanations(bundles, settings = settings)
            structured_out$local <- loc_res$byModel
            if (nrow(loc_res$csvDf) > 0L && nrow(active_csv_df) == 0L) active_csv_df <- loc_res$csvDf

            if (include_pub_svg) {
                for (b in bundles) {
                    l_mod <- loc_res$byModel[[b$method]]
                    if (is.null(l_mod) || length(l_mod$samples) == 0L) next
                    for (sid in names(l_mod$samples)) {
                        s_exp <- l_mod$samples[[sid]]
                        s_key <- pandora_interp_sanitize_key(sid)
                        if (!is.null(s_exp$shapley)) {
                            h_sh <- digest::digest(paste0(scoped_base_hash, "_shap_", b$method, "_", s_key), algo = "md5", serialize = FALSE)
                            fn_sh <- local({
                                obj_c <- s_exp
                                meth_c <- b$method
                                ylab_c <- b$outcomeMeta$yAxisLabel
                                st_c <- settings
                                function(uh) plot_pub_local_waterfall(obj_c, meth_c, ylab_c, local_type = "shapley", settings = st_c, tmp_hash = uh)
                            })
                            queue_render_task(h_sh, list(list(slot = "iml_shapley", method = b$method, key = s_key)), fn_sh)
                        }
                        if (!is.null(s_exp$lime)) {
                            h_lm <- digest::digest(paste0(scoped_base_hash, "_lime_", b$method, "_", s_key), algo = "md5", serialize = FALSE)
                            fn_lm <- local({
                                obj_c <- s_exp
                                meth_c <- b$method
                                ylab_c <- b$outcomeMeta$yAxisLabel
                                st_c <- settings
                                function(uh) plot_pub_local_waterfall(obj_c, meth_c, ylab_c, local_type = "lime", settings = st_c, tmp_hash = uh)
                            })
                            queue_render_task(h_lm, list(list(slot = "lime", method = b$method, key = s_key)), fn_lm)
                        }
                    }
                    # If 2+ samples were requested for contrast, also render side-by-side contrastive publication figures
                    s_names <- names(l_mod$samples)
                    if (length(s_names) >= 2L) {
                        sa <- l_mod$samples[[s_names[1L]]]
                        sb_exp <- l_mod$samples[[s_names[2L]]]
                        pair_skey <- paste0(pandora_interp_sanitize_key(s_names[1L]), "_vs_", pandora_interp_sanitize_key(s_names[2L]))
                        h_csh <- digest::digest(paste0(scoped_base_hash, "_cshap_", b$method, "_", pair_skey), algo = "md5", serialize = FALSE)
                        fn_csh <- local({
                            sa_c <- sa
                            sb_c <- sb_exp
                            meth_c <- b$method
                            ylab_c <- b$outcomeMeta$yAxisLabel
                            st_c <- settings
                            function(uh) plot_pub_local_contrast(sa_c, sb_c, meth_c, ylab_c, local_type = "shapley", settings = st_c, tmp_hash = uh)
                        })
                        queue_render_task(h_csh, list(list(slot = "iml_shapley_contrast", method = b$method, key = pair_skey)), fn_csh)

                        h_clm <- digest::digest(paste0(scoped_base_hash, "_clime_", b$method, "_", pair_skey), algo = "md5", serialize = FALSE)
                        fn_clm <- local({
                            sa_c <- sa
                            sb_c <- sb_exp
                            meth_c <- b$method
                            ylab_c <- b$outcomeMeta$yAxisLabel
                            st_c <- settings
                            function(uh) plot_pub_local_contrast(sa_c, sb_c, meth_c, ylab_c, local_type = "lime", settings = st_c, tmp_hash = uh)
                        })
                        queue_render_task(h_clm, list(list(slot = "lime_contrast", method = b$method, key = pair_skey)), fn_clm)
                    }
                }
            }
        }

        if (length(render_tasks) > 0L) {
            run_render_task <- function(task) {
                h_val <- task$base_hash
                if (!isTRUE(force_refresh)) {
                    existing_ref <- pandora_existing_plot_asset_ref(h_val, cache_dir = cache_dir, require_png = TRUE)
                    if (!is.null(existing_ref)) {
                        return(list(slots = task$slots, asset_ref = existing_ref))
                    }
                }
                svg_p <- tryCatch(task$render_fn(h_val), error = function(e) NULL)
                if (is.null(svg_p) || !file.exists(svg_p)) {
                    return(NULL)
                }
                ref <- pandora_publish_plot_asset(svg_p, asset_hash = h_val, convert_png = TRUE, cache_dir = cache_dir, force_png = isTRUE(force_refresh))
                if (isFALSE(ref)) {
                    return(NULL)
                }
                list(
                    slots = task$slots,
                    asset_ref = ref
                )
            }
            # Run ggplot2/svglite rendering sequentially inside the Plumber worker (never fork after ggplot2/svglite/databasePool init)
            rendered_list <- lapply(render_tasks, run_render_task)
            for (rr in rendered_list) {
                if (is.null(rr)) next
                for (sl in rr$slots) {
                    png_slot <- paste0(sl$slot, "_png")
                    if (is.null(res.data[[sl$slot]])) res.data[[sl$slot]] <- list()
                    if (is.null(res.data[[sl$slot]][[sl$method]])) res.data[[sl$slot]][[sl$method]] <- list()
                    res.data[[sl$slot]][[sl$method]][[sl$key]] <- rr$asset_ref

                    if (is.null(res.data[[png_slot]])) res.data[[png_slot]] <- list()
                    if (is.null(res.data[[png_slot]][[sl$method]])) res.data[[png_slot]][[sl$method]] <- list()
                    res.data[[png_slot]][[sl$method]][[sl$key]] <- rr$asset_ref
                }
            }
        }

        # Register neutralized CSV summary table artifact
        if (nrow(active_csv_df) > 0L) {
            structured_out$csvArtifactHash <- pandora_write_interp_csv_artifact(
                active_csv_df,
                hash_seed = paste0(scoped_base_hash, "_", analysis_mode),
                uid = req$uid,
                cache_dir = cache_dir
            )
        }

        res.data$overview <- overview
        res.data$structured <- structured_out

        # Save .Rdata bundle for reproducible R export
        rdata_path <- file.path(cache_dir, paste0(scoped_base_hash, ".Rdata"))
        processingData <- list(
            overview = overview,
            structured = structured_out,
            settings = settings,
            resampleID = resampleID,
            modelsIDs = modelsIDs
        )
        tryCatch(saveCachedList(rdata_path, processingData), error = function(e) NULL)
        res.data$saveObjectHash <- scoped_base_hash
        if (file.exists(rdata_path)) {
            try(pandora_register_temp_artifact(req$uid, rdata_path, "application/octet-stream", res.data$saveObjectHash), silent = TRUE)
        }

        final_response <- list(success = TRUE, message = res.data)
        if (exists("atomicSaveRDS", mode = "function")) {
            tryCatch(atomicSaveRDS(final_response, resp_cache_path), error = function(e) NULL)
        }
        final_response
        }

        if (exists("pandora_with_cache_lock", mode = "function")) {
            return(pandora_with_cache_lock(lock_key = interp_lock_key, expr = run_interp_cold(), timeout_ms = 180000L))
        }
        return(run_interp_cold())
    }
)
