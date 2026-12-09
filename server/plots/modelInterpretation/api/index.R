#' @GET /plots/modelsummary/render-plot
pandora$handle$plots$modelInterpretation$renderPlot <- expression(
    function(req, res, ...){
        args <- as.list(match.call())

        res.data <- list(            
            scatter =  list(),
            heatmap =  list(),
            ice =  list(),
            lime =  list(),
            iml_featureimp =  list(),
            iml_interaction =  list(),
            iml_featureeffect_ale =  list(),
            iml_featureeffect_pdp_ice =  list()
        )

        resolve_feature_label <- function(feat, feature_mapping) {
            if (is.null(feature_mapping) || nrow(feature_mapping) == 0L) {
                return(as.character(feat))
            }
            idx <- match(as.character(feat), as.character(feature_mapping$remapped))
            if (!is.na(idx)) {
                return(as.character(feature_mapping$original[idx]))
            }
            return(as.character(feat))
        }

        append_plot_result <- function(res_list, slot_name, method_key, item_key, tmp_path) {
            png_slot <- paste0(slot_name, "_png")
            if (is.null(res_list[[slot_name]])) {
                res_list[[slot_name]] <- list()
            }
            if (is.null(res_list[[slot_name]][[method_key]])) {
                res_list[[slot_name]][[method_key]] <- list()
            }
            res_list[[slot_name]][[method_key]][[item_key]] <- optimizeSVGFile(tmp_path)

            if (is.null(res_list[[png_slot]])) {
                res_list[[png_slot]] <- list()
            }
            if (is.null(res_list[[png_slot]][[method_key]])) {
                res_list[[png_slot]][[method_key]] <- list()
            }
            res_list[[png_slot]][[method_key]][[item_key]] <- convertSVGtoPNG(tmp_path)
            return(res_list)
        }

        resampleID <- 0
        if("resampleID" %in% names(args)){
            resampleID <- as.numeric(args$resampleID)
        }
        modelsIDs <- NULL
        if("modelsIDs" %in% names(args)){
            modelsIDs <- jsonlite::fromJSON(args$modelsIDs)
        }

        settings <- NULL
        if("settings" %in% names(args)){
            settings <- jsonlite::fromJSON(args$settings)
        }
        
        if(is_var_empty(settings$theme) == TRUE){
            settings$theme <- "theme_gray"
        }

        if(is_var_empty(settings$colorPalette) == TRUE){
            settings$colorPalette <- "Set1"
        }
        
        if(is_var_empty(settings$fontSize) == TRUE){
            settings$fontSize <- 12
        }

        if(is_var_empty(settings$pointSize) == TRUE){
            settings$pointSize <- 0.5
        }

        if(is_var_empty(settings$labelSize) == TRUE){
            settings$labelSize <- 3.88
        }

        if(is_var_empty(settings$aspect_ratio) == TRUE){
            settings$aspect_ratio <- 1
        }

        if(is_var_empty(settings$plot_size) == TRUE){
            settings$plot_size <- 12
        }
        if(is_var_empty(settings$displayVariableImportance, "displayVariableImportance") == TRUE){
            settings$displayVariableImportance <- NULL
        }

        if(is_var_empty(settings$selectedPlots, "selectedPlots") == TRUE){
            settings$selectedPlots <- c("iml_featureimp")
        }

        print(paste0("===> INFO: Processing plots: ", paste(settings$selectedPlots, collapse = ", ")))


        force_refresh <- isTRUE(if (is.list(settings)) settings$forceRefresh else FALSE) ||
            isTRUE(if ("forceRefresh" %in% names(args)) args$forceRefresh else FALSE) ||
            identical(tolower(trimws(as.character(if ("forceRefresh" %in% names(args)) args$forceRefresh else "")[1])), "true")
        settings_for_hash <- settings
        if (is.list(settings_for_hash)) {
            settings_for_hash$forceRefresh <- NULL
        }
        settings_hash_str <- jsonlite::toJSON(settings_for_hash, auto_unbox = TRUE, null = "null")
        norm_model_ids <- paste(sort(suppressWarnings(as.integer(unlist(modelsIDs)))), collapse = ",")

        plot_unique_hash <- list(
            scatter =  list(),
            heatmap =  list(),
            ice =  list(),
            lime =  list(),
            iml_featureimp =  list(),
            iml_interaction =  list(),
            iml_featureeffect_ale =  list(),
            iml_featureeffect_pdp_ice =  list(),

            saveObjectHash = digest::digest(paste0(resampleID, "_", norm_model_ids, "_", settings_hash_str, "_exploration_interpretation"), algo="md5", serialize=F)
        )

        cache_dir <- if (exists("resolve_plots_cache_dir", mode = "function")) {
            resolve_plots_cache_dir()
        } else if (exists("get_plots_cache_dir", mode = "function")) {
            get_plots_cache_dir()
        } else {
            tempdir(check = TRUE)
        }
        resp_cache_path <- file.path(cache_dir, paste0("model_interp_resp_v1_", plot_unique_hash[["saveObjectHash"]], ".rds"))
        if (isTRUE(force_refresh)) {
            if (file.exists(resp_cache_path)) invisible(unlink(resp_cache_path))
        } else if (file.exists(resp_cache_path)) {
            resp_check <- tryCatch(readRDS(resp_cache_path), error = function(e) NULL)
            if (is.list(resp_check) && isTRUE(as.logical(resp_check$success)[1])) {
                print("==> Serving model interpretation response from cache")
                return(resp_check)
            }
        }

        ## 1st - Get all saved models for selected IDs
        modelsDetails <- db.apps.getModelsDetailsData(modelsIDs)
        if (is.null(modelsDetails) || nrow(modelsDetails) == 0L) {
            return(list(success = jsonlite::unbox(FALSE), message = jsonlite::unbox("No matching models found for selected IDs.")))
        }
        modelsResampleData <- list()

        print(paste0("===> INFO: Found ", nrow(modelsDetails), " models"))

        for(i in seq_len(nrow(modelsDetails))) {
            model_row <- modelsDetails[i, , drop = FALSE]
            modelPath <- downloadDataset(model_row$remotePathMain)
            if(isFALSE(modelPath) || is.na(modelPath)){
                return (list(success = jsonlite::unbox(FALSE), message = jsonlite::unbox("Remote Error. Cannot locate and load file")))
            }

            print(paste0("===> INFO: Loading model ", model_row$modelInternalID))

            loaded_model <- loadRObject(modelPath, TRUE)

            if (!is.null(loaded_model) && isTRUE(loaded_model$training$raw$status)) {
                modelsResampleData[[as.character(model_row$modelInternalID)]] <- loaded_model
            }
        }

        print(paste0("===> INFO: Found ", length(modelsResampleData), " valid models"))

        outcome_mapping <- NULL
        outcome_mapping_original <- NULL
        last_modelData <- NULL
        last_mod <- NULL

        for (method in names(modelsResampleData)) {
            
            modelData <- modelsResampleData[[method]]
            last_modelData <- modelData

            variableImp <- modelData[["training"]][["varImportance"]]
            model <- modelData$training$raw$data

            feature_mapping <- modelData[["info"]][["dataset_queue_options"]][["features"]]
            if (!is.null(feature_mapping) && nrow(feature_mapping) > 0L) {
                feature_mapping$original <- sanitize_filename(feature_mapping$original)
            }

            outcome_col <- as.character(modelData$info$outcome)[1]
            cur_outcome_mapping <- modelData[["info"]][["dataset_queue_options"]][["outcome"]]
            if (is.data.frame(cur_outcome_mapping) && nrow(cur_outcome_mapping) > 0L && "remapped" %in% names(cur_outcome_mapping)) {
                matched_out <- cur_outcome_mapping[as.character(cur_outcome_mapping$remapped) == outcome_col, , drop = FALSE]
                cur_outcome_mapping <- if (nrow(matched_out) > 0L) matched_out[1, , drop = FALSE] else cur_outcome_mapping[1, , drop = FALSE]
            }
            orig_out_val <- if (!is.null(cur_outcome_mapping$original) && length(cur_outcome_mapping$original) >= 1L) {
                as.character(cur_outcome_mapping$original)[1]
            } else {
                outcome_col
            }
            if (is.na(orig_out_val) || !nzchar(orig_out_val)) {
                warning(paste0("===> ERROR Model ", method, " does not have a valid outcome_mapping$original"))
                next
            }
            outcome_mapping <- cur_outcome_mapping
            outcome_mapping_original <- orig_out_val
            print(paste0("===> INFO: Outcome mapping: ", outcome_mapping_original))

            train_df <- modelData$info$data$training
            test_df <- modelData$info$data$testing

            model_input_cols <- if (!is.null(model$trainingData)) {
                setdiff(colnames(model$trainingData), ".outcome")
            } else {
                setdiff(colnames(train_df), outcome_col)
            }

            rename_vector_features <- if (!is.null(feature_mapping) && nrow(feature_mapping) > 0L) {
                setNames(as.character(feature_mapping$original), as.character(feature_mapping$remapped))
            } else {
                setNames(model_input_cols, model_input_cols)
            }
            # Preserve any unmapped columns (e.g. PC1, ICA1) under their own name
            missing_map_cols <- setdiff(model_input_cols, names(rename_vector_features))
            if (length(missing_map_cols) > 0L) {
                rename_vector_features <- c(rename_vector_features, setNames(missing_map_cols, missing_map_cols))
            }

            outcome_map_df <- modelData[["info"]][["outcome_mapping"]]
            rename_vector_outcome <- if (!is.null(outcome_map_df) && nrow(outcome_map_df) > 0L) {
                setNames(as.character(outcome_map_df[["class_original"]]),
                         as.character(outcome_map_df[["class_remapped"]]))
            } else {
                character(0)
            }

            # Safely determine selected features: prefer overall rows (drm_id == 0), sort by rank asc, deduplicate
            ranked_features <- character(0)
            if (is.data.frame(variableImp) && nrow(variableImp) > 0L && "feature_name" %in% names(variableImp)) {
                vi_df <- variableImp
                if ("drm_id" %in% names(vi_df) && any(vi_df$drm_id == 0, na.rm = TRUE)) {
                    vi_df <- vi_df[vi_df$drm_id == 0, , drop = FALSE]
                }
                if ("rank" %in% names(vi_df)) {
                    vi_df <- vi_df[order(suppressWarnings(as.numeric(vi_df$rank)), na.last = TRUE), , drop = FALSE]
                }
                ranked_features <- unique(as.character(vi_df$feature_name[!is.na(vi_df$feature_name)]))
            }
            if (length(ranked_features) == 0L) {
                ranked_features <- model_input_cols
            }

            if (is.null(settings$displayVariableImportance)) {
                print("===> INFO: No variable importance selected, using top 2")
                # Prefer features that actually exist in model input columns
                in_model <- ranked_features[ranked_features %in% model_input_cols]
                pool_feats <- if (length(in_model) > 0L) in_model else ranked_features
                selected_features <- head(pool_feats, 2L)
            } else {
                print("===> INFO: Using selected variable importance")
                req_feats <- unique(as.character(settings$displayVariableImportance))
                selected_features <- unique(ranked_features[ranked_features %in% req_feats])
                if (length(selected_features) == 0L) {
                    selected_features <- unique(req_feats[req_feats %in% model_input_cols])
                }
            }
            selected_features <- unique(selected_features[!is.na(selected_features) & nzchar(selected_features)])

            use_class_probs <- isTRUE(model$control$classProbs) && !identical(model$modelType, "Regression")

            # Resolve target outcome class index (which.class) and human-readable label for probabilistic PDP/ICE/Heatmap
            target_which_class <- 1L
            target_class_label <- NULL
            if (use_class_probs && !is.null(model$levels) && length(model$levels) >= 1L) {
                req_out_ids <- suppressWarnings(as.integer(unlist(settings$selectedOutcomeOptionsIDs)))
                req_out_ids <- req_out_ids[!is.na(req_out_ids) & req_out_ids > 0L]
                resolved_code <- NULL
                if (length(req_out_ids) > 0L) {
                    db_maps <- tryCatch(db.apps.getDatasetResamplesMappings(resampleID), error = function(e) NULL)
                    if (is.data.frame(db_maps) && nrow(db_maps) > 0L && "id" %in% names(db_maps)) {
                        sub_map <- db_maps[db_maps$id %in% req_out_ids, , drop = FALSE]
                        if (nrow(sub_map) > 0L) {
                            resolved_code <- as.character(sub_map$class_remapped[1])
                            target_class_label <- as.character(sub_map$class_original[1])
                        }
                    }
                }
                if (is.null(resolved_code) || !(resolved_code %in% model$levels)) {
                    resolved_code <- as.character(model$levels[1])
                }
                target_which_class <- match(resolved_code, as.character(model$levels))
                if (is.na(target_which_class) || target_which_class < 1L) {
                    target_which_class <- 1L
                }
                if (is.null(target_class_label) || !nzchar(target_class_label)) {
                    target_class_label <- if (resolved_code %in% names(rename_vector_outcome)) {
                        unname(rename_vector_outcome[[resolved_code]])
                    } else {
                        resolved_code
                    }
                }
            }

            if("scatter" %in% settings$selectedPlots){
                for (predictVar in selected_features) {
                    if (!(predictVar %in% model_input_cols)) {
                        print(paste0("===> WARNING (scatter): Feature not in model inputs, skipping: ", predictVar))
                        next
                    }
                    original_feature_name <- resolve_feature_label(predictVar, feature_mapping)
                    
                    print(paste0("===> INFO (scatter): Processing feature: ", predictVar, " (", original_feature_name, ")"))
                    
                    # Generate PDP data (return probabilities for probabilistic classification models)
                    pdp_data <- tryCatch({
                        if (use_class_probs) {
                            pdp::partial(model, pred.var = predictVar, prob = TRUE, which.class = target_which_class)
                        } else {
                            pdp::partial(model, pred.var = predictVar, prob = FALSE)
                        }
                    }, error = function(e) {
                        cat("===> WARNING (scatter): pdp::partial failed:", conditionMessage(e), "\n")
                        NULL
                    })

                    if (is.null(pdp_data) || nrow(pdp_data) == 0L) {
                        print("===> WARNING: Partial dependence data could not be generated.")
                        next
                    }
                    
                    names(pdp_data)[names(pdp_data) == predictVar] <- original_feature_name
                    item_key <- paste0(original_feature_name, "_", outcome_mapping_original)
                    item_hash <- digest::digest(paste0(resampleID, "_", args$settings, "_scatter_", original_feature_name, "_", method, "_", target_which_class), algo="md5", serialize=F)
                    plot_unique_hash[["scatter"]][[paste0(method, "_", item_key)]] <- item_hash
                    
                    print("===> INFO (scatter): Plotting")
                    tmp_path <- tryCatch(
                        plot_interpretation_scatter(pdp_data, original_feature_name, outcome_mapping_original, settings, item_hash, is_prob = use_class_probs, target_class_label = target_class_label),
                        error = function(e) { cat("===> WARNING (scatter): plot failed:", conditionMessage(e), "\n"); NULL }
                    )

                    if (!is.null(tmp_path) && file.exists(tmp_path)) {
                        res.data <- append_plot_result(res.data, "scatter", method, item_key, tmp_path)
                    }
                }
            } ## PLOT 1 - scatter
            
            if("heatmap" %in% settings$selectedPlots){
                valid_hm_features <- selected_features[selected_features %in% model_input_cols]
                if (length(valid_hm_features) >= 2L) {
                    for (i in seq_len(length(valid_hm_features) - 1L)) {
                        for (j in seq(i + 1L, length(valid_hm_features))) {
                            feature1 <- valid_hm_features[i]
                            feature2 <- valid_hm_features[j]
                            
                            if (feature1 == feature2) {
                                next
                            }

                            original_name1 <- resolve_feature_label(feature1, feature_mapping)
                            original_name2 <- resolve_feature_label(feature2, feature_mapping)

                            print(paste0("===> INFO (heatmap): Processing features: ", feature1, " (", original_name1, ") and ", feature2, " (", original_name2, ")"))

                            # Compute Partial Dependence Data for both variables
                            pd_interaction <- tryCatch({
                                if (use_class_probs) {
                                    pdp::partial(model, pred.var = c(feature1, feature2), chull = TRUE, grid.resolution = 10, prob = TRUE, which.class = target_which_class)
                                } else {
                                    pdp::partial(model, pred.var = c(feature1, feature2), chull = TRUE, grid.resolution = 10, prob = FALSE)
                                }
                            }, error = function(e) {
                                cat("===> WARNING (heatmap): pdp::partial failed:", conditionMessage(e), "\n")
                                NULL
                            })

                            if (is.null(pd_interaction) || nrow(pd_interaction) == 0L) {
                                print("===> WARNING: Partial dependence data could not be generated.")
                                next
                            }

                            names(pd_interaction)[names(pd_interaction) == feature1] <- original_name1
                            names(pd_interaction)[names(pd_interaction) == feature2] <- original_name2
                            
                            item_key <- paste0(original_name1, "_vs_", original_name2)
                            item_hash <- digest::digest(paste0(resampleID, "_", args$settings, "_heatmap_", original_name1, "_", original_name2, "_", method, "_", target_which_class), algo="md5", serialize=F)
                            plot_unique_hash[["heatmap"]][[paste0(method, "_", item_key)]] <- item_hash
                            
                            print("===> INFO (heatmap): Plotting")
                            tmp_path <- tryCatch(
                                plot_interpretation_heatmap(pd_interaction, original_name1, original_name2, settings, item_hash, is_prob = use_class_probs, target_class_label = target_class_label),
                                error = function(e) { cat("===> WARNING (heatmap): plot failed:", conditionMessage(e), "\n"); NULL }
                            )

                            if (!is.null(tmp_path) && file.exists(tmp_path)) {
                                res.data <- append_plot_result(res.data, "heatmap", method, item_key, tmp_path)
                            }
                        }
                    }
                }
            }
            
            
            if("ice" %in% settings$selectedPlots){
                for (predictVar in selected_features) {
                    if (!(predictVar %in% model_input_cols)) {
                        print(paste0("===> WARNING (ice): Feature not in model inputs, skipping: ", predictVar))
                        next
                    }
                    original_feature_name <- resolve_feature_label(predictVar, feature_mapping)

                    print(paste0("===> INFO (ice): Processing feature: ", predictVar, " (", original_feature_name, ")"))

                    # Compute ICE plot data
                    ice_data <- tryCatch({
                        if (use_class_probs) {
                            pdp::partial(model, pred.var = predictVar, ice = TRUE, grid.resolution = 50, prob = TRUE, which.class = target_which_class)
                        } else {
                            pdp::partial(model, pred.var = predictVar, ice = TRUE, grid.resolution = 50, prob = FALSE)
                        }
                    }, error = function(e) {
                        cat("===> WARNING (ice): pdp::partial failed:", conditionMessage(e), "\n")
                        NULL
                    })

                    if (is.null(ice_data) || nrow(ice_data) == 0L) {
                        print("===> WARNING: Partial dependence data could not be generated.")
                        next
                    }
                    
                    names(ice_data)[names(ice_data) == predictVar] <- original_feature_name
                    
                    item_hash <- digest::digest(paste0(resampleID, "_", args$settings, "_ice_", original_feature_name, "_", method, "_", target_which_class), algo="md5", serialize=F)
                    plot_unique_hash[["ice"]][[paste0(method, "_", original_feature_name)]] <- item_hash
                    print("===> INFO (ice): Plotting")
                    tmp_path <- tryCatch(
                        plot_interpretation_ice(ice_data, original_feature_name, settings, item_hash, is_prob = use_class_probs, target_class_label = target_class_label),
                        error = function(e) { cat("===> WARNING (ice): plot failed:", conditionMessage(e), "\n"); NULL }
                    )

                    if (!is.null(tmp_path) && file.exists(tmp_path)) {
                        res.data <- append_plot_result(res.data, "ice", method, original_feature_name, tmp_path)
                    }
                }
            }
            
            
            if("lime" %in% settings$selectedPlots){
                pred_cols <- intersect(model_input_cols, colnames(train_df))
                lime_train_x <- train_df[, pred_cols, drop = FALSE]
                has_test <- !is.null(test_df) && nrow(test_df) > 0L && all(pred_cols %in% colnames(test_df))
                lime_explain_src <- if (has_test) test_df else train_df
                lime_explain_x <- lime_explain_src[, pred_cols, drop = FALSE]

                # Under leak-free Option B raw split CSVs, lime::lime() rejects NAs.
                # Impute ONLY missing cells using train-only medians so non-missing values
                # stay in original units (preventing double center/scale inside predict(model, ...)).
                if (anyNA(lime_train_x) || anyNA(lime_explain_x)) {
                    for (cn in pred_cols) {
                        if (is.numeric(lime_train_x[[cn]])) {
                            med_val <- stats::median(lime_train_x[[cn]], na.rm = TRUE)
                            if (!is.finite(med_val)) med_val <- 0
                            na_tr <- is.na(lime_train_x[[cn]])
                            if (any(na_tr)) lime_train_x[[cn]][na_tr] <- med_val
                            na_te <- is.na(lime_explain_x[[cn]])
                            if (any(na_te)) lime_explain_x[[cn]][na_te] <- med_val
                        }
                    }
                }

                # Sample up to 5 stratified rows from testing (or training fallback) instead of sorted head 1:5
                n_explain <- min(5L, nrow(lime_explain_x))
                explain_idx <- seq_len(n_explain)
                if (n_explain > 0L && nrow(lime_explain_x) > n_explain) {
                    y_src <- if (outcome_col %in% names(lime_explain_src)) as.character(lime_explain_src[[outcome_col]]) else NULL
                    if (!is.null(y_src) && length(unique(y_src[!is.na(y_src)])) >= 2L && !identical(model$modelType, "Regression")) {
                        cls_list <- split(seq_len(nrow(lime_explain_x)), y_src)
                        picked <- integer(0)
                        round_i <- 1L
                        while (length(picked) < n_explain) {
                            added <- FALSE
                            for (grp in cls_list) {
                                if (round_i <= length(grp) && length(picked) < n_explain) {
                                    picked <- c(picked, grp[round_i])
                                    added <- TRUE
                                }
                            }
                            if (!added) break
                            round_i <- round_i + 1L
                        }
                        explain_idx <- picked
                    } else {
                        explain_idx <- unique(round(seq(1, nrow(lime_explain_x), length.out = n_explain)))
                    }
                }

                explainer <- tryCatch({
                    lime::lime(lime_train_x, model, bin_continuous = FALSE)
                }, error = function(e) {
                    cat("===> WARNING (lime): lime::lime failed:", conditionMessage(e), "\n")
                    NULL
                })

                if (!is.null(explainer) && length(explain_idx) > 0L) {
                    n_lime_features <- min(3L, ncol(lime_train_x))
                    explanation <- tryCatch({
                        if (identical(model$modelType, "Regression")) {
                            lime::explain(lime_explain_x[explain_idx, , drop = FALSE], explainer, n_features = n_lime_features)
                        } else {
                            lime::explain(lime_explain_x[explain_idx, , drop = FALSE], explainer, n_labels = 1, n_features = n_lime_features)
                        }
                    }, error = function(e) {
                        cat("===> WARNING (lime): lime::explain failed:", conditionMessage(e), "\n")
                        NULL
                    })
     
                    if (!is.null(explanation) && nrow(explanation) > 0L) {
                        # Map remapped names to original names while keeping fallback for unmapped names
                        orig_feats <- vapply(as.character(explanation$feature), resolve_feature_label, character(1), feature_mapping = feature_mapping)
                        raw_feats <- as.character(explanation$feature)
                        explanation$feature <- orig_feats
                        explanation$feature_desc <- vapply(seq_len(nrow(explanation)), function(r) {
                            desc <- as.character(explanation$feature_desc[r])
                            rf <- raw_feats[r]
                            of <- orig_feats[r]
                            if (!is.na(desc) && nzchar(desc) && !identical(rf, of)) {
                                sub(paste0("^", gsub("([][{}()+*^$|\\\\?.])", "\\\\\\1", rf)), of, desc)
                            } else if (!is.na(of)) {
                                of
                            } else {
                                desc
                            }
                        }, character(1))
                        if ("label" %in% names(explanation) && length(rename_vector_outcome) > 0L) {
                            mapped_lbl <- unname(rename_vector_outcome[as.character(explanation$label)])
                            explanation$label <- ifelse(is.na(mapped_lbl), as.character(explanation$label), mapped_lbl)
                        }
                        
                        # Group explanation rows by case so each plot shows all top n_features bars for that instance
                        case_ids <- unique(explanation$case)
                        for (cid in case_ids) {
                            case_exp <- explanation[explanation$case == cid, , drop = FALSE]
                            features_in_title <- paste0("case_", cid, "_", paste(unique(case_exp$feature), collapse = "_"))

                            item_hash <- digest::digest(paste0(resampleID, "_", args$settings, "_lime_", features_in_title, "_", method), algo="md5", serialize=F)
                            plot_unique_hash[["lime"]][[paste0(method, "_", features_in_title)]] <- item_hash
                            
                            print(paste0("===> INFO (lime): Plotting: ", features_in_title))
                            
                            tmp_path <- tryCatch(
                                plot_interpretation_lime(case_exp, cid, settings, item_hash),
                                error = function(e) { cat("===> WARNING (lime): plot failed:", conditionMessage(e), "\n"); NULL }
                            )

                            if (!is.null(tmp_path) && file.exists(tmp_path)) {
                                res.data <- append_plot_result(res.data, "lime", method, features_in_title, tmp_path)
                            }
                        }
                    }
                }
            }

            ## IML plots (never leak global options(warn = 2) across Plumber requests!)
            ## Impute ONLY missing predictor cells in test_df using train-only medians so iml::FeatureEffect
            ## (ALE/PDP+ICE) and ggplot2 4.0 rug/jitter layers do not fail on NAs under raw Option B splits.
            iml_type <- if (use_class_probs) "prob" else "raw"
            iml_loss <- if (identical(model$modelType, "Regression")) "rmse" else "ce"
            iml_test_df <- test_df
            iml_pred_cols <- intersect(model_input_cols, colnames(iml_test_df))
            if (anyNA(iml_test_df[, iml_pred_cols, drop = FALSE])) {
                for (cn in iml_pred_cols) {
                    if (is.numeric(iml_test_df[[cn]]) && cn %in% colnames(train_df)) {
                        med_val <- stats::median(train_df[[cn]], na.rm = TRUE)
                        if (!is.finite(med_val)) med_val <- 0
                        na_idx <- is.na(iml_test_df[[cn]])
                        if (any(na_idx)) iml_test_df[[cn]][na_idx] <- med_val
                    }
                }
            }

            mod <- tryCatch({
                iml::Predictor$new(model, data = iml_test_df, y = outcome_col, type = iml_type)
            }, error = function(e) {
                cat("===> WARNING: Failed to create IML Predictor object: ", conditionMessage(e), "\n")
                NULL
            })

            if (!is.null(mod)) {
                last_mod <- mod

                if("iml_featureimp" %in% settings$selectedPlots){
                    print(paste0("===> INFO (iml_featureimp): Plotting for: ", outcome_mapping_original))
                    item_hash <- digest::digest(paste0(resampleID, "_", args$settings, "_iml_featureimp_", outcome_mapping_original, "_", method), algo="md5", serialize=F)
                    plot_unique_hash[["iml_featureimp"]][[paste0(method, "_", outcome_mapping_original)]] <- item_hash
                    
                    tmp_path <- tryCatch(
                        plot_interpretation_iml_featureimp(mod, rename_vector_features, settings, item_hash, loss = iml_loss),
                        error = function(e) { cat("===> WARNING (iml_featureimp): ", conditionMessage(e), "\n"); NULL }
                    )

                    if(!is.null(tmp_path) && file.exists(tmp_path)){
                        res.data <- append_plot_result(res.data, "iml_featureimp", method, outcome_mapping_original, tmp_path)
                    }
                }
                
                if("iml_interaction" %in% settings$selectedPlots){
                    print("===> INFO (iml_interaction): Plotting")
                    item_hash <- digest::digest(paste0(resampleID, "_", args$settings, "_iml_interaction_", outcome_mapping_original, "_", method), algo="md5", serialize=F)
                    plot_unique_hash[["iml_interaction"]][[paste0(method, "_", outcome_mapping_original)]] <- item_hash

                    tmp_path <- tryCatch(
                        plot_interpretation_iml_interaction(mod, rename_vector_features, rename_vector_outcome, settings, item_hash),
                        error = function(e) { cat("===> WARNING (iml_interaction): ", conditionMessage(e), "\n"); NULL }
                    )

                    if(!is.null(tmp_path) && file.exists(tmp_path)){
                        res.data <- append_plot_result(res.data, "iml_interaction", method, outcome_mapping_original, tmp_path)
                    }
                }

                if("iml_featureeffect_ale" %in% settings$selectedPlots){
                    print("===> INFO (iml_featureeffect_ale): Plotting")
                    valid_ale_features <- selected_features[selected_features %in% model_input_cols]
                    if (length(valid_ale_features) >= 2L) {
                        for (i in seq_len(length(valid_ale_features) - 1L)) {
                            for (j in seq(i + 1L, length(valid_ale_features))) {
                                feature1 <- valid_ale_features[i]
                                feature2 <- valid_ale_features[j]

                                if (feature1 == feature2) {
                                    next
                                }

                                original_name1 <- resolve_feature_label(feature1, feature_mapping)
                                original_name2 <- resolve_feature_label(feature2, feature_mapping)

                                print(paste0("===> INFO (iml_featureeffect_ale): Processing features: ", feature1, " (", original_name1, ") and ", feature2, " (", original_name2, ")"))
                                
                                item_key <- paste0(original_name1, "_vs_", original_name2)
                                item_hash <- digest::digest(paste0(resampleID, "_", args$settings, "_iml_featureeffect_ale_", item_key, "_", outcome_mapping_original, "_", method), algo="md5", serialize=F)
                                plot_unique_hash[["iml_featureeffect_ale"]][[paste0(method, "_", item_key)]] <- item_hash

                                tmp_path <- tryCatch(
                                    plot_interpretation_iml_featureeffect_ale(mod, c(feature1, feature2), rename_vector_features, rename_vector_outcome, settings, item_hash),
                                    error = function(e) { cat("===> WARNING (iml_featureeffect_ale): ", conditionMessage(e), "\n"); NULL }
                                )
                                
                                if(!is.null(tmp_path) && file.exists(tmp_path)){
                                    res.data <- append_plot_result(res.data, "iml_featureeffect_ale", method, item_key, tmp_path)
                                }
                            }
                        }
                    }
                }

                if("iml_featureeffect_pdp_ice" %in% settings$selectedPlots){
                    print("===> INFO (iml_featureeffect_pdp_ice): Plotting")
                    for (predictVar in selected_features) {
                        if (!(predictVar %in% model_input_cols)) {
                            print(paste0("===> WARNING (iml_featureeffect_pdp_ice): Feature not in model inputs, skipping: ", predictVar))
                            next
                        }
                        original_name <- resolve_feature_label(predictVar, feature_mapping)
                        process_feature <- data.frame(remapped = predictVar, original = original_name, stringsAsFactors = FALSE)

                        print(paste0("===> INFO (iml_featureeffect_pdp_ice): Processing feature: ", predictVar, " (", original_name, ")"))
                        item_hash <- digest::digest(paste0(resampleID, "_", args$settings, "_iml_featureeffect_pdp_ice_", original_name, "_", method), algo="md5", serialize=F)
                        plot_unique_hash[["iml_featureeffect_pdp_ice"]][[paste0(method, "_", original_name)]] <- item_hash
                        
                        tmp_path <- tryCatch(
                            plot_interpretation_iml_featureeffect_pdp_ice(mod, process_feature, rename_vector_outcome, settings, item_hash),
                            error = function(e) { cat("===> WARNING (iml_featureeffect_pdp_ice): ", conditionMessage(e), "\n"); NULL }
                        )
                        
                        if(!is.null(tmp_path) && file.exists(tmp_path)){
                            res.data <- append_plot_result(res.data, "iml_featureeffect_pdp_ice", method, original_name, tmp_path)
                        }
                    }
                }

                print(paste0("===> INFO: Done processing IML for: ", method))
            }
        }

        print("===> INFO: Done processing all methods")

        tmp_path <- tempfile(pattern = plot_unique_hash[["saveObjectHash"]], tmpdir = cache_dir, fileext = ".Rdata")

        res.data <- unbox_nested_scalars(res.data)

        processingData <- list(
            res.data = res.data,
            modelData = last_modelData
        )
        if (!is.null(modelsResampleData)) {
            processingData$modelsResampleData <- modelsResampleData
        }
        if (!is.null(last_mod)) {
            processingData$mod <- last_mod
        }

        saveCachedList(tmp_path, processingData)
        res.data$saveObjectHash <- substr(basename(tmp_path), 1, nchar(basename(tmp_path)) - 6)

        final_response <- list(success = jsonlite::unbox(TRUE), message = res.data)
        if (exists("atomicSaveRDS", mode = "function")) {
            tryCatch(atomicSaveRDS(final_response, resp_cache_path), error = function(e) NULL)
        }
        return(final_response)
    }
)
