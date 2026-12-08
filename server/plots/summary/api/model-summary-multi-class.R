#* Plot out data from the iris dataset
#* @serializer contentType list(type='image/png')
#' @GET /plots/modelsummary/render-plot
pandora$handle$plots$modelsummary$renderPlot$multiClass <- expression(
    function(req, res, ...){
        args <- as.list(match.call())

        res.data <- list(training = list(), testing = list())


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

        if(is_var_empty(settings$selectedOutcomeOptionsIDs) == TRUE){
            settings$selectedOutcomeOptionsIDs <- c(0)
        }

        plot_unique_hash <- list(
            training = list(
                auc_roc = list(),
                auc_roc_multiclass = list(),
                comparison = list()
            ),
            ## ROC for Testing predictions on out leave out data
            testing = list(
                auc_roc = list(),
                auc_roc_multiclass = list(),
                comparison = list()
            ),
            saveObjectHash = digest::digest(paste0(resampleID, "_",args$settings,"_exploration_modelsummary"), algo="md5", serialize=F)
        )

        ## 1st - Get all saved models for selected IDs
        modelsDetails <- db.apps.getModelsDetailsData(modelsIDs)
        if (is.null(modelsDetails) || nrow(modelsDetails) == 0) {
            return(list(success = FALSE, message = "No matching models found for selected IDs."))
        }

        ## Only used for "single" when more than one model is selected
        trainingPredictions <- NULL
        testingPredictions <- NULL
        testingPredictionsHasProb <- FALSE
        testingPredictionsProb <- NULL
        testingPredictionsRaw <- NULL
        outcome_mappings <- NULL
        outcome_mapping_primary <- NULL
        outcome_mapping_secondary <- NULL
        last_modelData <- NULL

        for(i in seq_len(nrow(modelsDetails))) {
            model <- modelsDetails[i,]
            modelPath <- downloadDataset(model$remotePathMain)
            if(isFALSE(modelPath) || is.na(modelPath)){
                return (list(success = FALSE, message = "Remote download error. Cannot locate and load model file."))
            } 
            modelData <- loadRObject(modelPath)
            if (is.null(modelData) || !isTRUE(modelData$training$raw$status)) {
                next
            }
            last_modelData <- modelData

            if (isTRUE(modelData$training$raw$status)) {
                method <- if (!is.null(model$modelInternalID) && nzchar(as.character(model$modelInternalID)[1])) {
                    as.character(model$modelInternalID)[1]
                } else {
                    as.character(modelData$training$raw$data$method)[1]
                }

                all_mappings <- db.apps.getDatasetResamplesMappings(resampleID)
                if (!is.null(modelData$info$outcome) && "class_column" %in% names(all_mappings)) {
                    outcome_mappings <- all_mappings[as.character(all_mappings$class_column) == as.character(modelData$info$outcome), , drop = FALSE]
                } else {
                    outcome_mappings <- all_mappings
                }
                if (nrow(outcome_mappings) == 0 && !is.null(modelData$info$outcome_mapping)) {
                    outcome_mappings <- modelData$info$outcome_mapping
                }

                selected_ids <- settings$selectedOutcomeOptionsIDs
                selected_ids <- selected_ids[selected_ids != 0]
                if (length(selected_ids) > 0) {
                    outcome_mappings_filtered <- outcome_mappings[outcome_mappings$id %in% selected_ids, , drop = FALSE]
                }else{
                    outcome_mappings_filtered <- outcome_mappings
                }
                if (nrow(outcome_mappings_filtered) == 0) {
                    outcome_mappings_filtered <- outcome_mappings
                }
                outcome_mappings_filtered <- outcome_mappings_filtered[order(outcome_mappings_filtered$id, decreasing = TRUE), , drop = FALSE]

                print(paste0("===> INFO: Selected outcomes: ", length(selected_ids), " Selected models: ", nrow(modelsDetails)))
                print(paste0("===> INFO: Calculating single models comparisons"))

                if(is.null(outcome_mapping_primary) && nrow(outcome_mappings_filtered) > 0){
                    outcome_mapping_primary <- head(outcome_mappings_filtered, n=1)
                    outcome_mappings_excluding_primary <- subset(outcome_mappings, as.character(class_remapped) != as.character(outcome_mapping_primary$class_remapped[1]))
                    outcome_mapping_secondary <- head(outcome_mappings_excluding_primary, n=1)
                }

                print(paste0("==> INFO: Outcome Primary class: ", outcome_mapping_primary$class_remapped))
                print(paste0("==> INFO: Outcome Secondary class: ", outcome_mapping_secondary$class_remapped))

                if (!is.null(modelData$training$raw$data$pred) && nrow(modelData$training$raw$data$pred) > 0) {
                    tr_pred_df <- modelData$training$raw$data$pred
                    tr_pred_df$method <- method
                    if (is.null(trainingPredictions)) {
                        trainingPredictions <- tr_pred_df
                    } else {
                        trainingPredictions <- dplyr::bind_rows(trainingPredictions, tr_pred_df)
                    }
                }

                if(!is.null(modelData$predictions$raw$predictions) && !is.null(outcome_mapping_primary) && nrow(outcome_mapping_primary) > 0){
                    raw_preds <- modelData$predictions$raw$predictions
                    ref_chr <- as.character(modelData$info$data$testing[[modelData$info$outcome]])
                    primary_code <- as.character(outcome_mapping_primary$class_remapped[1])
                    secondary_code <- if (!is.null(outcome_mapping_secondary) && nrow(outcome_mapping_secondary) > 0) as.character(outcome_mapping_secondary$class_remapped[1]) else ""

                    ## Probabilities (keep referenceData as character class label, never cbind() factor to integer!)
                    if((is.data.frame(raw_preds) || is.matrix(raw_preds)) && primary_code %in% colnames(raw_preds)){
                        prob_df <- data.frame(
                            referenceData = ref_chr,
                            predictionObject = as.numeric(raw_preds[, primary_code]),
                            method = rep(method, length(ref_chr)),
                            stringsAsFactors = FALSE
                        )
                        testingPredictionsProb <- if (is.null(testingPredictionsProb)) prob_df else dplyr::bind_rows(testingPredictionsProb, prob_df)
                        testingPredictionsHasProb <- TRUE
                    } else {
                        pred_chr <- as.character(raw_preds)
                        raw_df <- data.frame(
                            referenceData = ref_chr,
                            predictionObject = ifelse(pred_chr == primary_code, primary_code, secondary_code),
                            method = rep(method, length(ref_chr)),
                            stringsAsFactors = FALSE
                        )
                        testingPredictionsRaw <- if (is.null(testingPredictionsRaw)) raw_df else dplyr::bind_rows(testingPredictionsRaw, raw_df)
                    }
                }
                
                if (!"auc_roc" %in% names(res.data$training)) {
                    res.data$training$auc_roc <- list()
                    res.data$training$auc_roc_png <- list()
                }

                objExists <- safe_access(modelData, "training")
                if(objExists){
                    ### TRAINING
                    ## (PLOT 1) TRAINING ROC - SINGLE (One-vs-All):
                    print(paste0("===> INFO: Calculating ROC TRAINING (PLOT 1)"))
                    results <- tryCatch(
                        roc_training_single(modelData, settings, resampleID, outcome_mappings_filtered),
                        error = function(e) { cat("===> WARNING: roc_training_single failed:", conditionMessage(e), "\n"); list(roc_data = NULL) }
                    )

                    if (!is.null(results$roc_data) && nrow(results$roc_data) > 0) {
                        plot_unique_hash[["training"]]$auc_roc[[method]] <- digest::digest(paste0(resampleID, "_",args$settings,"_training_auc_roc_", method), algo="md5", serialize=F)
                        tmp_path <- plot_auc_roc_multiclass_training_single(results$roc_data, results$auc_labels, settings, plot_unique_hash[["training"]]$auc_roc[[method]], method)

                        res.data$training$auc_roc[[method]] <- optimizeSVGFile(tmp_path)
                        res.data$training$auc_roc_png[[method]] <- convertSVGtoPNG(tmp_path)
                    }else{
                        res.data$training$auc_roc[[method]] <- FALSE
                        res.data$training$auc_roc_png[[method]] <- FALSE
                    }

                }else{
                    print(paste0("===> INFO: Skipping: roc_training_single"))
                    res.data$training$auc_roc[[method]] <- FALSE
                    res.data$training$auc_roc_png[[method]] <- FALSE
                }


                if (!"auc_roc_multiclass" %in% names(res.data$training)) {
                    res.data$training$auc_roc_multiclass <- list()
                    res.data$training$auc_roc_multiclass_png <- list()
                }

                objExists <- safe_access(modelData, "training") && nrow(outcome_mappings) >= 3
                if(objExists){
                    ## (PLOT 2) TRAINING ROC - MULTI (One-vs-One for >= 3 classes):
                    print(paste0("===> INFO: Calculating ROC TRAINING (PLOT 2)"))
                    results <- tryCatch(
                        roc_training_multi(modelData, settings, resampleID, outcome_mappings, selected_classes = unique(as.character(outcome_mappings_filtered$class_remapped))),
                        error = function(e) { cat("===> WARNING: roc_training_multi failed:", conditionMessage(e), "\n"); list(roc_data = NULL) }
                    )
                    if (!is.null(results$roc_data) && nrow(results$roc_data) > 0) {
                        plot_unique_hash[["training"]]$auc_roc_multiclass[[method]] <- digest::digest(paste0(resampleID, "_",args$settings,"_training_auc_roc_multiclass_", method), algo="md5", serialize=F)
                        tmp_path <- plot_auc_roc_multiclass_training(results$roc_data, settings, plot_unique_hash[["training"]]$auc_roc_multiclass[[method]], method)

                        res.data$training$auc_roc_multiclass[[method]] <- optimizeSVGFile(tmp_path)
                        res.data$training$auc_roc_multiclass_png[[method]] <- convertSVGtoPNG(tmp_path)
                    }else{
                        res.data$training$auc_roc_multiclass[[method]] <- FALSE
                        res.data$training$auc_roc_multiclass_png[[method]] <- FALSE
                    }
                }else{
                    print(paste0("===> INFO: Skipping: roc_training_multi"))
                    res.data$training$auc_roc_multiclass[[method]] <- FALSE
                    res.data$training$auc_roc_multiclass_png[[method]] <- FALSE
                }


                if (!"auc_roc" %in% names(res.data$testing)) {
                    res.data$testing$auc_roc <- list()
                    res.data$testing$auc_roc_png <- list()
                }

                objExists <- safe_access(modelData, "predictions", "AUROC")
                if(objExists){
                    ### TESTING
                    ## (PLOT 1) TESTING ROC - SINGLE (One-vs-All):
                    print(paste0("===> INFO: Calculating ROC TESTING (PLOT 1)"))
                    results <- tryCatch(
                        roc_testing_single(modelData, settings, resampleID, outcome_mappings_filtered),
                        error = function(e) { cat("===> WARNING: roc_testing_single failed:", conditionMessage(e), "\n"); list(roc_data = NULL) }
                    )

                    if (!is.null(results$roc_data) && nrow(results$roc_data) > 0) {
                        plot_unique_hash[["testing"]]$auc_roc[[method]] <- digest::digest(paste0(resampleID, "_",args$settings,"_testing_auc_roc_", method), algo="md5", serialize=F)
                        tmp_path <- plot_auc_roc_multiclass_testing_single(results$roc_data, results$auc_labels, settings, plot_unique_hash[["testing"]]$auc_roc[[method]], method)

                        res.data$testing$auc_roc[[method]] <- optimizeSVGFile(tmp_path)
                        res.data$testing$auc_roc_png[[method]] <- convertSVGtoPNG(tmp_path)
                    }else{
                        res.data$testing$auc_roc[[method]] <- FALSE
                        res.data$testing$auc_roc_png[[method]] <- FALSE
                    }
                }else{
                    print(paste0("===> INFO: Skipping: roc_testing_single"))
                    res.data$testing$auc_roc[[method]] <- FALSE
                    res.data$testing$auc_roc_png[[method]] <- FALSE
                }

                if (!"auc_roc_multiclass" %in% names(res.data$testing)) {
                    res.data$testing$auc_roc_multiclass <- list()
                    res.data$testing$auc_roc_multiclass_png <- list()
                }

                objExists <- safe_access(modelData, "predictions", "AUROC", "Multiclass", "ROC", "rocs") && nrow(outcome_mappings) >= 3
                if(objExists){
                    ## (PLOT 2) TESTING ROC - MULTI (One-vs-One for >= 3 classes):
                    print(paste0("===> INFO: Calculating ROC TESTING (PLOT 2)"))
                    results <- tryCatch(
                        roc_testing_multi(modelData, settings, resampleID, outcome_mappings, selected_classes = unique(as.character(outcome_mappings_filtered$class_remapped))),
                        error = function(e) { cat("===> WARNING: roc_testing_multi failed:", conditionMessage(e), "\n"); list(roc_data = NULL) }
                    )

                    if (!is.null(results$roc_data) && nrow(results$roc_data) > 0) {
                        plot_unique_hash[["testing"]]$auc_roc_multiclass[[method]] <- digest::digest(paste0(resampleID, "_",args$settings,"_testing_auc_roc_multiclass_", method), algo="md5", serialize=F)
                        tmp_path <- plot_auc_roc_multiclass_testing(results$roc_data, settings, plot_unique_hash[["testing"]]$auc_roc_multiclass[[method]], method)

                        res.data$testing$auc_roc_multiclass[[method]] <- optimizeSVGFile(tmp_path)
                        res.data$testing$auc_roc_multiclass_png[[method]] <- convertSVGtoPNG(tmp_path)
                    }else{
                        res.data$testing$auc_roc_multiclass[[method]] <- FALSE
                        res.data$testing$auc_roc_multiclass_png[[method]] <- FALSE
                    }
                }else{
                    print(paste0("===> INFO: Skipping: roc_testing_multi"))
                    res.data$testing$auc_roc_multiclass[[method]] <- FALSE
                    res.data$testing$auc_roc_multiclass_png[[method]] <- FALSE
                }
            }
        }

        print(paste0("===> INFO: Plotting model comparisons"))

        if (!"comparison" %in% names(res.data$training)) {
            res.data$training$comparison <- list()
            res.data$training$comparison_png <- list()
        }

        has_outcome_comparison <- !is.null(outcome_mappings) && nrow(outcome_mappings) >= 2 && !is.null(outcome_mapping_primary)

        if(!is.null(trainingPredictions) && has_outcome_comparison){
            print(paste0("===> INFO: Plotting ROC Training"))
            plot_unique_hash[["training"]]$comparison[["comparison"]] <- digest::digest(paste0(resampleID, "_",args$settings,"_training_comparison_comparison"), algo="md5", serialize=F)
            primary_code <- as.character(outcome_mapping_primary$class_remapped[1])

            tmp_path <- tryCatch({
                if (!is.null(trainingPredictions[[primary_code]]) && any(is.finite(suppressWarnings(as.numeric(trainingPredictions[[primary_code]]))))) {
                    plot_auc_roc_training_probabilities(trainingPredictions, outcome_mapping_primary, outcome_mapping_secondary, settings, plot_unique_hash[["training"]]$comparison[["comparison"]])
                } else {
                    plot_auc_roc_class_labels(trainingPredictions, outcome_mapping_primary, outcome_mapping_secondary, settings, plot_unique_hash[["training"]]$comparison[["comparison"]])
                }
            }, error = function(e) { cat("===> WARNING: training comparison ROC failed:", conditionMessage(e), "\n"); FALSE })

            if (!isFALSE(tmp_path) && !is.null(tmp_path) && file.exists(tmp_path)) {
                res.data$training$comparison[["comparison"]] <- optimizeSVGFile(tmp_path)
                res.data$training$comparison_png[["comparison"]] <- convertSVGtoPNG(tmp_path)
            } else {
                res.data$training$comparison[["comparison"]] <- FALSE
                res.data$training$comparison_png[["comparison"]] <- FALSE
            }
        }else{
            print(paste0("===> INFO: Skipping: plot_auc_roc_training"))
            res.data$training$comparison[["comparison"]] <- FALSE
            res.data$training$comparison_png[["comparison"]] <- FALSE
        }

        if (!"comparison" %in% names(res.data$testing)) {
            res.data$testing$comparison <- list()
            res.data$testing$comparison_png <- list()
        }

        testingPredictions <- if (testingPredictionsHasProb) testingPredictionsProb else testingPredictionsRaw

        if(!is.null(testingPredictions) && has_outcome_comparison){
            print(paste0("===> INFO: Plotting ROC Testing"))
            plot_unique_hash[["testing"]]$comparison[["comparison"]] <- digest::digest(paste0(resampleID, "_",args$settings,"_testing_comparison_comparison"), algo="md5", serialize=F)

            tmp_path <- tryCatch({
                if (testingPredictionsHasProb) {
                    plot_auc_roc_testing_probabilities(testingPredictionsProb, outcome_mapping_primary, outcome_mapping_secondary, settings, plot_unique_hash[["testing"]]$comparison[["comparison"]])
                } else {
                    plot_auc_roc_class_labels(testingPredictionsRaw, outcome_mapping_primary, outcome_mapping_secondary, settings, plot_unique_hash[["testing"]]$comparison[["comparison"]])
                }
            }, error = function(e) { cat("===> WARNING: testing comparison ROC failed:", conditionMessage(e), "\n"); FALSE })

            if (!isFALSE(tmp_path) && !is.null(tmp_path) && file.exists(tmp_path)) {
                res.data$testing$comparison[["comparison"]] <- optimizeSVGFile(tmp_path)
                res.data$testing$comparison_png[["comparison"]] <- convertSVGtoPNG(tmp_path)
            } else {
                res.data$testing$comparison[["comparison"]] <- FALSE
                res.data$testing$comparison_png[["comparison"]] <- FALSE
            }
        }else{
            print(paste0("===> INFO: Skipping: plot_auc_roc_testing"))
            res.data$testing$comparison[["comparison"]] <- FALSE
            res.data$testing$comparison_png[["comparison"]] <- FALSE
        }

        tmp_path <- tempfile(pattern = plot_unique_hash[["saveObjectHash"]], tmpdir = get_plots_cache_dir(), fileext = ".Rdata")
        processingData <- list(
            res.data = res.data, 
            modelData = last_modelData
        )
        saveCachedList(tmp_path, processingData)
        res.data$saveObjectHash = substr(basename(tmp_path), 1, nchar(basename(tmp_path))-6)



        return (list(success = TRUE, message = res.data))
    }
)
