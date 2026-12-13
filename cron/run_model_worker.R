#!/usr/bin/Rscript --vanilla
# Disposable, DB-free isolated worker for training, evaluating, and archiving a single
# SIMON / caret / survival model inside its own OS process group.
# Invoked exclusively by cron/main.R via cron/functions/supervisor.R.
# Args: <in_rds> <out_rds> <stage_file>

for (.thr_var in c("OPENBLAS_NUM_THREADS", "OMP_NUM_THREADS", "MKL_NUM_THREADS", "BLIS_NUM_THREADS", "VECLIB_MAXIMUM_THREADS", "R_DATATABLE_NUM_THREADS")) {
    .thr_val <- list("1")
    names(.thr_val) <- .thr_var
    do.call(Sys.setenv, .thr_val)
    rm(.thr_val)
}
rm(.thr_var)

cli_args <- commandArgs(trailingOnly = TRUE)
if (length(cli_args) < 3L) {
    stop("Usage: run_model_worker.R <in_rds> <out_rds> <stage_file>")
}
in_rds <- cli_args[1L]
out_rds <- cli_args[2L]
stage_file <- cli_args[3L]

write_stage <- function(stage_name) {
    tmp <- paste0(stage_file, ".tmp.", Sys.getpid())
    tryCatch({
        writeLines(as.character(stage_name)[1L], con = tmp)
        file.rename(tmp, stage_file)
    }, error = function(e) {
        if (file.exists(tmp)) try(unlink(tmp), silent = TRUE)
    })
}

write_result_atomic <- function(obj) {
    tmp <- paste0(out_rds, ".tmp.", Sys.getpid())
    saveRDS(obj, file = tmp, compress = FALSE)
    file.rename(tmp, out_rds)
}

worker_compress_path <- function(filepath_local) {
    filename <- digest::digest(basename(filepath_local), algo = "md5", serialize = FALSE)
    renamed_path <- file.path(dirname(filepath_local), filename)
    gzipped_path <- paste0(renamed_path, ".tar.gz")
    if (!isTRUE(file.rename(filepath_local, renamed_path))) {
        return(list(gzipped_path = FALSE, renamed_path = renamed_path))
    }
    tar_bin <- unname(Sys.which("tar"))
    if (!nzchar(tar_bin)) tar_bin <- "/bin/tar"
    try(suppressWarnings(system2(
        tar_bin,
        c("-zcf", shQuote(gzipped_path), "-C", shQuote(dirname(renamed_path)), shQuote(basename(renamed_path))),
        wait = TRUE
    )), silent = TRUE)
    if (!file.exists(gzipped_path)) {
        gzipped_path <- FALSE
    }
    list(gzipped_path = gzipped_path, renamed_path = renamed_path)
}

input <- readRDS(in_rds)

# Align Java heap cap BEFORE loading pacman/rJava or any learner library
java_mem_mb <- suppressWarnings(as.integer(if (is.null(input$java_mem_mb)) 2048L else input$java_mem_mb)[1L])
if (is.na(java_mem_mb) || java_mem_mb < 256L) java_mem_mb <- 2048L
options(
    max.print = 1000000,
    stringsAsFactors = FALSE,
    warn = 1,
    warning.length = 8170,
    scipen = 999,
    java.parameters = paste0("-Xmx", java_mem_mb, "M"),
    device = function(...) {
        dots <- list(...)
        dots$file <- NULL
        do.call(grDevices::pdf, c(list(file = NULL), dots))
    }
)
Sys.setlocale("LC_ALL", "C")
RNGkind("Mersenne-Twister")
set.seed(1337L)

if (requireNamespace("data.table", quietly = TRUE)) {
    try(data.table::setDTthreads(1L), silent = TRUE)
}

write_stage("loading")

suppressPackageStartupMessages({
    require(pacman, quietly = TRUE)
    library(caret)
    library(ggplot2)
    library(dplyr)
})

source("server/includes/functions/helpers.R")
source("cron/functions/helpers.R")
source("cron/functions/batchAdjust.R")
source("cron/functions/resampleHelpers.R")
source("cron/functions/caretPredict.R")
source("cron/functions/postProcessModel.R")
source("cron/functions/survivalModels.R")

model_details <- input$model_details
model <- as.character(model_details$internal_id[1L])
is_survival <- isTRUE(input$is_survival)
is_regression <- isTRUE(input$is_regression)
modelData <- input$modelData
dataset <- input$dataset
pred_cols <- input$pred_cols
train_groups <- input$train_groups
train_levels <- input$train_levels
outcome_mapping <- input$outcome_mapping
batch_spec <- input$batch_spec
batch_meta_train <- input$batch_meta_train
batch_meta_test <- input$batch_meta_test
batch_method_eff <- input$batch_method_eff
batch_col_eff <- input$batch_col_eff
batch_cov_cols <- input$batch_cov_cols
train_orig_idx <- input$train_orig_idx
test_orig_idx <- input$test_orig_idx
server_selected_options <- input$server_selected_options
job_dir <- input$job_dir
reserved_model_id <- suppressWarnings(as.integer(input$reserved_model_id)[1L])
cores <- suppressWarnings(as.integer(input$cores)[1L])
if (is.na(cores) || cores < 1L) cores <- 1L

problemType <- "classification"
model_info <- NULL
required_libs <- character(0)

if (is_survival) {
    if (!isSurvivalEngine(model) || !isTRUE(suppressWarnings(as.integer(model_details$survival)) == 1L)) {
        write_result_atomic(list(
            skipped = TRUE,
            error_code = "UNSUPPORTED",
            skip_message = paste0("Model '", model, "' does not support survival analysis mode.")
        ))
        quit(save = "no", status = 0L)
    }
    problemType <- "survival"
    model_details$prob <- FALSE
    model_details$interface <- "survival"
} else {
    model_info_list <- caret::getModelInfo(model = model, regex = FALSE)
    if (is.null(model_info_list) || length(model_info_list) == 0L || is.null(model_info_list[[1L]])) {
        write_result_atomic(list(
            skipped = TRUE,
            error_code = "UNSUPPORTED",
            skip_message = paste0("Unknown caret model: ", model)
        ))
        quit(save = "no", status = 0L)
    }
    model_info <- model_info_list[[1L]]
    if (is_regression) {
        if (("Regression" %!in% model_info$type) || !isTRUE(suppressWarnings(as.integer(model_details$regression)) == 1L)) {
            write_result_atomic(list(
                skipped = TRUE,
                error_code = "UNSUPPORTED",
                skip_message = paste0("Model '", model, "' does not support regression analysis mode.")
            ))
            quit(save = "no", status = 0L)
        }
        problemType <- "regression"
        model_details$prob <- FALSE
        formula_reg_models <- c("lm", "lmStepAIC", "glm", "glmStepAIC", "rlm", "gam", "gamLoess", "gamSpline", "earth", "mars", "brnn")
        model_details$interface <- if (model %in% formula_reg_models) "formula" else "matrix"
    } else {
        problemType <- "classification"
        if ("Classification" %!in% model_info$type) {
            problemType <- "regression"
            model_details$prob <- FALSE
            model_details$interface <- "formula"
        }
    }
    if (!is.null(model_info$library)) {
        required_libs <- unique(as.character(model_info$library))
    }
}

# Attach model-specific packages inside this isolated process (runtime installation stays disabled)
for (pkg in required_libs) {
    if (pkg %!in% (.packages())) {
        if (!is.character(pkg) || length(pkg) != 1L || is.na(pkg) || !grepl("^[A-Za-z0-9._-]+$", pkg)) {
            write_result_atomic(list(
                skipped = TRUE,
                error_code = "PKG_MISSING",
                failed_package = as.character(pkg)[1L],
                skip_message = sprintf("Skipped %s - invalid R dependency identifier", model)
            ))
            quit(save = "no", status = 0L)
        }
        if (!suppressPackageStartupMessages(require(pkg, character.only = TRUE, quietly = TRUE, warn.conflicts = FALSE))) {
            write_result_atomic(list(
                skipped = TRUE,
                error_code = "PKG_MISSING",
                failed_package = pkg,
                skip_message = sprintf("Skipped %s - R dependency '%s' is unavailable on this worker", model, pkg)
            ))
            quit(save = "no", status = 0L)
        }
    }
}

# Select parallel backend safely (avoid post-fork deadlocks for JVM / native threaded runtimes)
fork_unsafe_pkgs <- c("rJava", "RWeka", "bartMachine", "extraTrees", "keras", "tensorflow", "torch", "h2o", "mxnet", "xgboost", "lightgbm", "catboost")
loaded_ns <- loadedNamespaces()
is_fork_unsafe <- any(required_libs %in% fork_unsafe_pkgs) || any(fork_unsafe_pkgs %in% loaded_ns)
backend_pref <- tolower(trimws(Sys.getenv("PANDORA_CRON_PARALLEL_BACKEND", unset = "auto")))
if (!(backend_pref %in% c("auto", "domc", "psock", "seq"))) {
    backend_pref <- "auto"
}
chosen_backend <- if (cores <= 1L) {
    "seq"
} else if (identical(backend_pref, "seq")) {
    "seq"
} else if (identical(backend_pref, "psock")) {
    "psock"
} else if (identical(backend_pref, "domc")) {
    if (requireNamespace("doMC", quietly = TRUE)) "domc" else "psock"
} else if (is_fork_unsafe) {
    "seq"
} else if (requireNamespace("doMC", quietly = TRUE)) {
    "domc"
} else if (requireNamespace("doParallel", quietly = TRUE)) {
    "psock"
} else {
    "seq"
}

psock_cl <- NULL
if (identical(chosen_backend, "domc")) {
    doMC::registerDoMC(cores)
} else if (identical(chosen_backend, "psock") && requireNamespace("doParallel", quietly = TRUE)) {
    psock_cl <- parallel::makePSOCKcluster(min(cores, 4L))
    on.exit(try(parallel::stopCluster(psock_cl), silent = TRUE), add = TRUE)
    parallel::clusterEvalQ(psock_cl, {
        Sys.setenv(
            OMP_NUM_THREADS = "1",
            OPENBLAS_NUM_THREADS = "1",
            MKL_NUM_THREADS = "1",
            BLIS_NUM_THREADS = "1",
            VECLIB_MAXIMUM_THREADS = "1",
            R_DATATABLE_NUM_THREADS = "1"
        )
        if (requireNamespace("data.table", quietly = TRUE)) {
            try(data.table::setDTthreads(1L), silent = TRUE)
        }
        options(device = function(...) {
            dots <- list(...)
            dots$file <- NULL
            do.call(grDevices::pdf, c(list(file = NULL), dots))
        })
        invisible(TRUE)
    })
    doParallel::registerDoParallel(psock_cl)
} else {
    if (requireNamespace("foreach", quietly = TRUE)) {
        foreach::registerDoSEQ()
    }
    if (is.list(model_details$trControl) && length(model_details$trControl) >= 1L && is.list(model_details$trControl[[1L]])) {
        model_details$trControl[[1L]]$allowParallel <- FALSE
    }
}
cat(sprintf("===> [worker pid=%d] model=%s problemType=%s interface=%s backend=%s cores=%d\n",
    as.integer(Sys.getpid()), model, problemType, as.character(model_details$interface), chosen_backend, as.integer(cores)))

write_stage("training")

error_models <- character(0)
trainModel <- list(status = FALSE, data = NULL)
trainingVariableImportance <- NULL
predictionObject <- NULL
predictionProcessed <- NULL
AUROC <- NULL
prAUC <- NULL
predictionPostResample <- NULL
predictionConfusionMatrix <- NULL
survEval <- NULL

if (identical(problemType, "survival")) {
    trainModel <- trainSurvivalModel(
        modelData$training,
        model_name = model_details$internal_id,
        outcome_col = dataset$outcome,
        time_col = dataset$survivalTime,
        features = pred_cols,
        preProcess = dataset$preProcess,
        groupVec = train_groups,
        timeout_sec = model_details$process_timeout,
        batch_spec = batch_spec
    )
    if (isTRUE(trainModel$status)) {
        write_stage("evaluating")
        trainingVariableImportance <- extractSurvivalVarImportance(trainModel$data)
        predictionObject <- predictSurvivalModel(trainModel$data, modelData$testing, batch_meta = batch_meta_test)
        if (isTRUE(predictionObject$status)) {
            survEval <- computeSurvivalMetrics(
                trainModel$data,
                modelData$training,
                modelData$testing,
                dataset$outcome,
                dataset$survivalTime,
                train_batch_meta = batch_meta_train,
                test_batch_meta = batch_meta_test
            )
            predictionProcessed <- survEval$testRiskGroup
            predictionPostResample <- survEval$metrics
        } else {
            error_models <- c(error_models, predictionObject$error %||% "Survival prediction failed")
        }
    } else {
        error_models <- c(error_models, as.character(trainModel$data))
    }
} else {
    trainModel <- caretTrainModel(
        modelData$training,
        model_details,
        problemType,
        dataset$outcome,
        dataset$preProcess,
        dataset$resampleID,
        job_dir,
        groupVec = train_groups,
        imbalanceSampling = dataset$imbalanceSampling %||% "none",
        batch_spec = batch_spec
    )
    if (isTRUE(trainModel$status)) {
        write_stage("evaluating")
        trainingVariableImportance <- prepareVariableImportance(trainModel$data, outcome_mapping)
        predictionObject <- caretPredict(trainModel$data, modelData$testing, dataset$outcome, model_details, batch_meta = batch_meta_test)
        if (isTRUE(predictionObject$status)) {
            valuesProcessedCheck <- TRUE
            if (identical(predictionObject$type, "prob")) {
                outcomes <- colnames(predictionObject$predictions)
                if (!all(outcome_mapping$class_remapped %in% outcomes)) {
                    error_models <- c(error_models, paste0("===> ERROR: Not all outcomes found in predictions: ", paste(outcomes, collapse = ",")))
                    valuesProcessedCheck <- FALSE
                }
                if (valuesProcessedCheck) {
                    prob_mat <- predictionObject$predictions[, as.character(outcome_mapping$class_remapped), drop = FALSE]
                    predictionsTmpCutOff <- apply(prob_mat, 1, function(x) {
                        if (all(is.na(x))) NA_character_ else names(x)[which.max(x)]
                    })
                    predictionProcessed <- factor(predictionsTmpCutOff, levels = train_levels)
                }
            } else if (identical(predictionObject$type, "raw")) {
                if (identical(problemType, "classification")) {
                    predictionProcessed <- factor(as.character(predictionObject$predictions), levels = train_levels)
                } else {
                    predictionProcessed <- suppressWarnings(as.numeric(predictionObject$predictions))
                }
            }

            if (!is.null(predictionProcessed)) {
                if (identical(problemType, "classification")) {
                    predConfusionMatrix <- getConfusionMatrix(predictionProcessed, modelData$testing[[dataset$outcome]], model_details)
                    if (isTRUE(predConfusionMatrix$status)) {
                        predictionConfusionMatrix <- predConfusionMatrix$data
                    } else {
                        error_models <- c(error_models, paste0("===> ERROR: Cannot calculate confusion matrix: ", predConfusionMatrix$data))
                    }
                }
                if (identical(predictionObject$type, "prob") && !is.null(predictionObject$predictions)) {
                    AUROC <- list()
                    num_classes <- nlevels(modelData$testing[[dataset$outcome]])
                    for (cls in levels(modelData$testing[[dataset$outcome]])) {
                        if (cls %in% colnames(predictionObject$predictions)) {
                            res_auc <- compute_auc_for_class(cls, predictionObject$predictions, modelData$testing[[dataset$outcome]])
                            if (isTRUE(res_auc$status)) {
                                AUROC[[cls]] <- res_auc$data
                            } else {
                                error_models <- c(error_models, paste0("===> ERROR computing AUC for class ", cls, ": ", res_auc$message))
                            }
                        }
                    }
                    if (num_classes > 2L) {
                        mc_res <- compute_multiclass_auc(modelData$testing[[dataset$outcome]], predictionObject$predictions)
                        if (isTRUE(mc_res$status)) {
                            AUROC$Multiclass <- mc_res$data
                        } else {
                            error_models <- c(error_models, paste0("===> ERROR computing multi-class AUC: ", mc_res$message))
                        }
                    }
                    predPrAUC <- getPrAUC(predictionObject$predictions, modelData$testing[[dataset$outcome]], dataset, outcome_mapping, model_details)
                    if (isTRUE(predPrAUC$status)) {
                        prAUC <- predPrAUC$data
                    } else {
                        error_models <- c(error_models, "Cannot calculate PrAUC")
                    }
                } else if (identical(predictionObject$type, "raw") && !is.null(predictionObject$predictions)) {
                    predPostResample <- getPostResample(predictionProcessed, modelData$testing[[dataset$outcome]], model_details)
                    if (isTRUE(predPostResample$status)) {
                        predictionPostResample <- predPostResample$data
                        if (identical(problemType, "regression")) {
                            reg_corrs <- getRegressionCorrelations(predictionProcessed, modelData$testing[[dataset$outcome]])
                            predictionPostResample <- c(predictionPostResample, reg_corrs)
                        }
                    } else {
                        error_models <- c(error_models, "Cannot calculate getPostResample")
                    }
                } else {
                    error_models <- c(error_models, paste0("Skipping AUC and postResample calculations. Type: ", predictionObject$type))
                }
            } else {
                error_models <- c(error_models, "Cannot calculate prediction probabilities")
            }
        } else {
            error_models <- c(error_models, "Cannot make predictions on the trained model")
        }
    } else {
        error_models <- c(error_models, as.character(trainModel$data))
    }
}

train_perf <- NULL
training_time_ms <- 0
path_details <- NULL
metric_bits <- character(0)

if (isTRUE(trainModel$status)) {
    training_time_ms <- tryCatch({
        tv <- ceiling(as.numeric(trainModel$data$times$everything[3]) * 1000)
        if (length(tv) == 1L && is.finite(tv) && tv >= 0) tv else 0
    }, error = function(e) 0)

    train_perf <- tryCatch({
        if (isTRUE(trainModel$data$isSurvival)) {
            if (!is.null(trainModel$data$trainPerf) && is.data.frame(trainModel$data$trainPerf)) {
                trainModel$data$trainPerf
            } else {
                data.frame(TrainCIndex = NA_real_, stringsAsFactors = FALSE)
            }
        } else {
            caret::getTrainPerf(trainModel$data)
        }
    }, error = function(e) NULL)

    write_stage("saving")

    # Strip transient training covariate metadata from wrapper closures and fold objects
    if (!is.null(trainModel$data$modelInfo)) {
        me_save <- attr(trainModel$data$modelInfo, "pandora_meta_env")
        if (is.environment(me_save)) me_save$batch_spec <- NULL
        if (is.function(trainModel$data$modelInfo$predict)) {
            pe_save <- environment(trainModel$data$modelInfo$predict)
            if (!is.null(pe_save) && exists("meta_env", envir = pe_save, inherits = FALSE)) {
                me_inner <- base::get("meta_env", envir = pe_save, inherits = FALSE)
                if (is.environment(me_inner)) me_inner$batch_spec <- NULL
            }
        }
    }
    if ("batch_spec" %in% names(model_details)) {
        model_details[["batch_spec"]] <- NULL
    }
    extracted_batch_fit <- if (identical(problemType, "survival")) {
        if (!is.null(trainModel$data$foldPP)) {
            trainModel$data$foldPP$meta_lookup <- NULL
            trainModel$data$foldPP$batch_fit
        } else {
            NULL
        }
    } else {
        fpp_save <- if (!is.null(trainModel$data$finalModel)) attr(trainModel$data$finalModel, "pandora_fold_pp") else NULL
        if (!is.null(fpp_save)) {
            fpp_save$meta_lookup <- NULL
            attr(trainModel$data$finalModel, "pandora_fold_pp") <- fpp_save
            fpp_save$batch_fit
        } else {
            NULL
        }
    }
    batch_adjust_summary <- if (exists("pandoraBatchAdjustSummary", mode = "function")) {
        pandoraBatchAdjustSummary(extracted_batch_fit)
    } else {
        NULL
    }
    if (!is.null(trainModel$data$finalModel) && inherits(trainModel$data$finalModel, "jobjRef") && requireNamespace("rJava", quietly = TRUE)) {
        try(rJava::.jcache(trainModel$data$finalModel), silent = TRUE)
    }

    survival_meta_info <- NULL
    survival_pred_info <- NULL
    if (identical(problemType, "survival")) {
        survival_meta_info <- list(
            timeCol = dataset$survivalTime,
            eventCol = dataset$outcome,
            riskMedianTrain = trainModel$data$riskMedianTrain,
            engine = model_details$internal_id,
            selectedLambda = trainModel$data$selectedLambda,
            activeFeatures = trainModel$data$activeFeatures,
            screenedFeatures = trainModel$data$screenedFeatures,
            coefTable = trainModel$data$coefTable
        )
        if (!is.null(survEval)) {
            survival_pred_info <- list(
                trainCIndex = unname(survEval$metrics["TrainCIndex"]),
                testCIndex = unname(survEval$metrics["CIndex"]),
                logRankPValue = unname(survEval$metrics["LogRankPValue"]),
                hazardRatio = unname(survEval$metrics["HazardRatio"]),
                hrCI = survEval$hrCI,
                riskMedianTrain = survEval$riskMedianTrain,
                train = survEval$trainData,
                test = survEval$testData,
                coefTable = trainModel$data$coefTable
            )
        }
    }

    pandoraData <- list(
        info = list(
            resampleID = dataset$resampleID,
            problemType = problemType,
            outcomeMode = dataset$outcomeMode %||% problemType,
            survivalTime = dataset$survivalTime,
            groupColumn = dataset$groupColumn,
            timeColumn = dataset$timeColumn,
            batchAdjustConfig = list(
                method = batch_method_eff,
                batchColumn = batch_col_eff,
                residualizeCovariates = I(as.character(batch_cov_cols))
            ),
            batchAdjustSummary = batch_adjust_summary,
            trainOrigRowIndices = train_orig_idx,
            testOrigRowIndices = test_orig_idx,
            imbalanceSampling = dataset$imbalanceSampling %||% "none",
            assayTransformFit = trainModel$data$pandora_assay_fit,
            survivalMeta = survival_meta_info,
            data = modelData,
            outcome = dataset$outcome,
            outcome_mapping = outcome_mapping,
            model_details = model_details,
            db_method_details = list(modelID = reserved_model_id),
            dataset_queue_options = server_selected_options
        ),
        training = list(
            raw = trainModel,
            varImportance = trainingVariableImportance
        ),
        predictions = list(
            raw = predictionObject,
            processed = predictionProcessed,
            prAUC = prAUC,
            AUROC = AUROC,
            postResample = predictionPostResample,
            confusionMatrix = predictionConfusionMatrix,
            survival = survival_pred_info
        )
    )

    models_dir <- file.path(job_dir, "models")
    if (!dir.exists(models_dir)) {
        dir.create(models_dir, recursive = TRUE, showWarnings = FALSE)
    }
    id_suffix <- if (!is.na(reserved_model_id) && reserved_model_id > 0L) reserved_model_id else as.integer(Sys.getpid())
    path_initial <- file.path(models_dir, paste0("modelID_", model, "_", id_suffix, ".RData"))
    save(pandoraData, file = path_initial, compress = FALSE)
    path_details <- worker_compress_path(path_initial)

    if (identical(problemType, "classification")) {
        if (!is.null(predictionConfusionMatrix) && !is.null(predictionConfusionMatrix$overall["Accuracy"])) {
            acc_val <- suppressWarnings(as.numeric(predictionConfusionMatrix$overall["Accuracy"]))
            if (is.finite(acc_val)) metric_bits <- c(metric_bits, sprintf("Holdout Accuracy: %.1f%%", acc_val * 100))
        }
        if (!is.null(AUROC) && length(AUROC) > 0L) {
            auc_num <- NA_real_
            if (!is.null(AUROC$Multiclass) && is.finite(suppressWarnings(as.numeric(AUROC$Multiclass$roc_val)))) {
                auc_num <- as.numeric(AUROC$Multiclass$roc_val)
            } else if (!is.null(AUROC[[1L]]$roc_val) && is.finite(suppressWarnings(as.numeric(AUROC[[1L]]$roc_val)))) {
                auc_num <- as.numeric(AUROC[[1L]]$roc_val)
            }
            if (is.finite(auc_num)) metric_bits <- c(metric_bits, sprintf("Holdout AUC: %.3f", auc_num))
        }
    } else if (identical(problemType, "regression") && !is.null(predictionPostResample)) {
        rmse_val <- suppressWarnings(as.numeric(predictionPostResample["RMSE"]))
        r2_val <- suppressWarnings(as.numeric(predictionPostResample["Rsquared"]))
        if (is.finite(rmse_val)) metric_bits <- c(metric_bits, sprintf("Holdout RMSE: %.4g", rmse_val))
        if (is.finite(r2_val)) metric_bits <- c(metric_bits, sprintf("R2: %.3f", r2_val))
    } else if (identical(problemType, "survival") && !is.null(survEval)) {
        ci_val <- suppressWarnings(as.numeric(survEval$metrics["CIndex"]))
        lr_p <- suppressWarnings(as.numeric(survEval$metrics["LogRankPValue"]))
        if (is.finite(ci_val)) metric_bits <- c(metric_bits, sprintf("Holdout C-Index: %.3f", ci_val))
        if (is.finite(lr_p)) metric_bits <- c(metric_bits, sprintf("Log-rank p: %.3g", lr_p))
    }
}

# Strip curve point payloads from AUROC/prAUC before IPC transfer only where unused by DB persistence;
# saveMethodAnalysisData reads AUROC[[cls]]$AUC and prAUC[[cls]]$auc.integral / auc.davis.goadrich.
compact_auroc <- if (is.list(AUROC) && length(AUROC) > 0L) {
    lapply(AUROC, function(el) if (is.list(el)) list(AUC = el$AUC, roc_val = el$roc_val) else el)
} else {
    NULL
}
compact_prauc <- if (is.list(prAUC) && length(prAUC) > 0L) {
    lapply(prAUC, function(el) if (is.list(el)) list(auc.integral = el$auc.integral, auc.davis.goadrich = el$auc.davis.goadrich) else el)
} else {
    NULL
}

write_result_atomic(list(
    skipped = FALSE,
    problem_type = problemType,
    model_interface = as.character(model_details$interface),
    parallel_backend = chosen_backend,
    train_status = isTRUE(trainModel$status),
    training_time_ms = as.numeric(training_time_ms),
    train_perf = train_perf,
    var_importance = trainingVariableImportance,
    confusion_matrix = predictionConfusionMatrix,
    auroc = compact_auroc,
    pr_auc = compact_prauc,
    post_resample = predictionPostResample,
    error_models = as.character(error_models),
    path_details = path_details,
    metric_bits = as.character(metric_bits)
))
