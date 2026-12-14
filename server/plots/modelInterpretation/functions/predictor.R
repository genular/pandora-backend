# ==============================================================================
# Unified Model Interpretation Predictor & Evaluation Context Engine
# Supports:
#   - Classification (Binary & Multi-Class probabilities + hard-label fallback)
#   - Continuous Regression
#   - Time-to-Event Survival (Cox / Penalized Cox / RSF via predictSurvivalModel)
#   - Assay Stage 1-4 Preprocessing Transforms (pandora_assay_fit: clr, log1p, etc.)
#   - Universal LIME S3 Adapter (pandora_interp_wrapped)
# ==============================================================================

`%||%` <- function(a, b) {
    if (!is.null(a) && length(a) > 0L && !all(is.na(a))) a else b
}

pandora_interp_sanitize_key <- function(name) {
    if (is.null(name) || length(name) == 0L) {
        return("")
    }
    trimmed <- trimws(as.character(name)[1L])
    s <- gsub("/", "_", trimmed)
    s <- gsub("`", "", s)
    s <- gsub("\\s+", "_", s)
    s
}

# Universal S3 methods for lime::lime() / lime::explain() on wrapped Pandora models
model_type.pandora_interp_wrapped <- function(x, ...) {
    as.character(x$lime_type %||% "regression")[1L]
}

predict_model.pandora_interp_wrapped <- function(x, newdata, type, ...) {
    df_new <- as.data.frame(newdata, stringsAsFactors = FALSE)
    if (identical(x$lime_type, "classification")) {
        probs <- x$predict_probs_fn(df_new)
        return(as.data.frame(probs, check.names = FALSE, stringsAsFactors = FALSE))
    }
    vals <- as.numeric(x$predict_scalar_fn(df_new))
    data.frame(Response = vals, stringsAsFactors = FALSE)
}

pandora_interp_ensure_lime_s3 <- function() {
    tryCatch({
        if (requireNamespace("lime", quietly = TRUE)) {
            base::registerS3method("model_type", "pandora_interp_wrapped", model_type.pandora_interp_wrapped, envir = asNamespace("lime"))
            base::registerS3method("predict_model", "pandora_interp_wrapped", predict_model.pandora_interp_wrapped, envir = asNamespace("lime"))
            return(TRUE)
        }
        FALSE
    }, error = function(e) FALSE)
}

pandora_detect_interp_mode <- function(modelData) {
    raw_mode <- tolower(trimws(as.character(
        if (!is.null(modelData$info$outcomeMode)) modelData$info$outcomeMode
        else if (!is.null(modelData$info$problemType)) modelData$info$problemType
        else ""
    )[1L]))
    if (raw_mode %in% c("classification", "regression", "survival")) {
        return(raw_mode)
    }
    if (raw_mode %in% c("4")) {
        return("survival")
    }
    if (raw_mode %in% c("2")) {
        return("regression")
    }
    raw_fit <- modelData$training$raw$data
    if (isTRUE(raw_fit$isSurvival) || !is.null(modelData$info$survivalMeta)) {
        return("survival")
    }
    mtype <- tolower(trimws(as.character(raw_fit$modelType %||% "")[1L]))
    if (identical(mtype, "regression")) {
        return("regression")
    }
    "classification"
}

pandora_extract_feature_mapping <- function(modelData, resampleID = 0) {
    fm <- modelData[["info"]][["dataset_queue_options"]][["features"]]
    if (is.list(fm) && !is.data.frame(fm) && length(fm) > 0L) {
        fm <- tryCatch(dplyr::bind_rows(fm), error = function(e) NULL)
    }
    if ((!is.data.frame(fm) || nrow(fm) == 0L) && is.finite(resampleID) && resampleID > 0) {
        fs_fb <- tryCatch(db.apps.getFeatureSetData(resampleID), error = function(e) NULL)
        if (is.list(fs_fb) && length(fs_fb) > 0L && is.data.frame(fs_fb[[1L]]$features)) {
            fm <- fs_fb[[1L]]$features
        }
    }
    if (is.data.frame(fm) && nrow(fm) > 0L && all(c("remapped", "original") %in% names(fm))) {
        fm$remapped <- as.character(fm$remapped)
        fm$display <- trimws(as.character(fm$original))
        fm$original <- vapply(fm$display, pandora_interp_sanitize_key, character(1L))
        return(fm[, c("remapped", "original", "display"), drop = FALSE])
    }
    data.frame(remapped = character(0), original = character(0), display = character(0), stringsAsFactors = FALSE)
}

pandora_is_fork_safe_model <- function(fit_obj, method_id = "") {
    mid <- tolower(trimws(as.character(method_id %||% "")[1L]))
    unsafe_pat <- "xgb|lightgbm|lgb|catboost|ranger|rborist|randomforestsrc|rfsrc|bartmachine|j48|jrip|lmt|^m5|oner|part|rweka|extratrees|rflda|keras|tensorflow|torch|mxnet|h2o"
    if (nzchar(mid) && grepl(unsafe_pat, mid, perl = TRUE)) {
        return(FALSE)
    }
    if (!is.null(fit_obj) && is.list(fit_obj)) {
        fit_method <- tolower(trimws(as.character(fit_obj$method %||% "")[1L]))
        if (nzchar(fit_method) && grepl(unsafe_pat, fit_method, perl = TRUE)) {
            return(FALSE)
        }
        libs <- tryCatch(as.character(fit_obj$modelInfo$library), error = function(e) character(0))
        unsafe_libs <- c(
            "xgboost", "lightgbm", "catboost", "ranger", "Rborist", "randomForestSRC",
            "rJava", "RWeka", "bartMachine", "extraTrees", "keras", "tensorflow",
            "torch", "mxnet", "h2o", "reticulate"
        )
        if (length(libs) > 0L && any(tolower(libs) %in% tolower(unsafe_libs))) {
            return(FALSE)
        }
        fm <- fit_obj$finalModel
        if (!is.null(fm) && inherits(fm, c(
            "xgb.Booster", "lgb.Booster", "catboost.Model", "ranger", "Rborist",
            "rfsrc", "bartMachine", "jobjRef", "keras.engine.training.Model",
            "nn_module", "H2OModel"
        ))) {
            return(FALSE)
        }
    }
    TRUE
}

pandora_resolve_outcome_meta <- function(modelData, resampleID = 0, outcome_mode = "classification", settings = list(), db_maps_override = NULL, has_db_maps_override = FALSE) {
    outcome_col <- as.character(modelData$info$outcome %||% "")[1L]
    cur_out_map <- modelData[["info"]][["dataset_queue_options"]][["outcome"]]
    if (is.data.frame(cur_out_map) && nrow(cur_out_map) > 0L && "remapped" %in% names(cur_out_map)) {
        m_out <- cur_out_map[as.character(cur_out_map$remapped) == outcome_col, , drop = FALSE]
        cur_out_map <- if (nrow(m_out) > 0L) m_out[1L, , drop = FALSE] else cur_out_map[1L, , drop = FALSE]
    }
    outcome_display <- if (is.list(cur_out_map) && !is.null(cur_out_map$original) && length(cur_out_map$original) >= 1L) {
        trimws(as.character(cur_out_map$original)[1L])
    } else {
        outcome_col
    }
    if (is.na(outcome_display) || !nzchar(outcome_display)) {
        outcome_display <- if (nzchar(outcome_col)) outcome_col else "Outcome"
    }
    outcome_sanitized <- pandora_interp_sanitize_key(outcome_display)

    time_col <- NULL
    time_display <- NULL
    if (identical(outcome_mode, "survival") && !is.null(modelData$info$survivalMeta)) {
        time_col <- as.character(modelData$info$survivalMeta$timeCol %||% "")[1L]
        time_display <- as.character(modelData$info$survivalMeta$timeOriginal %||% time_col)[1L]
    }

    # Build class table for classification
    classes_df <- data.frame(
        id = integer(0),
        class_remapped = character(0),
        class_original = character(0),
        stringsAsFactors = FALSE
    )
    if (identical(outcome_mode, "classification")) {
        db_maps <- if (isTRUE(has_db_maps_override)) {
            db_maps_override
        } else if (is.finite(resampleID) && resampleID > 0 && exists("db.apps.getDatasetResamplesMappings", mode = "function")) {
            tryCatch(db.apps.getDatasetResamplesMappings(resampleID), error = function(e) NULL)
        } else NULL
        info_maps <- modelData[["info"]][["outcome_mapping"]]
        raw_fit <- modelData$training$raw$data
        lvls <- as.character(raw_fit$levels %||% character(0))

        if (is.data.frame(db_maps) && nrow(db_maps) > 0L && all(c("class_remapped", "class_original") %in% names(db_maps))) {
            classes_df <- data.frame(
                id = suppressWarnings(as.integer(db_maps$id %||% seq_len(nrow(db_maps)))),
                class_remapped = as.character(db_maps$class_remapped),
                class_original = as.character(db_maps$class_original),
                stringsAsFactors = FALSE
            )
        } else if (is.data.frame(info_maps) && nrow(info_maps) > 0L && all(c("class_remapped", "class_original") %in% names(info_maps))) {
            classes_df <- data.frame(
                id = seq_len(nrow(info_maps)),
                class_remapped = as.character(info_maps$class_remapped),
                class_original = as.character(info_maps$class_original),
                stringsAsFactors = FALSE
            )
        } else if (length(lvls) > 0L) {
            classes_df <- data.frame(
                id = seq_along(lvls),
                class_remapped = lvls,
                class_original = lvls,
                stringsAsFactors = FALSE
            )
        }
        classes_df <- classes_df[!duplicated(classes_df$class_remapped), , drop = FALSE]
        if (length(lvls) > 0L && nrow(classes_df) > 0L) {
            in_lvls <- classes_df[classes_df$class_remapped %in% lvls, , drop = FALSE]
            if (nrow(in_lvls) > 0L) {
                ord <- match(lvls, in_lvls$class_remapped)
                ord <- ord[!is.na(ord)]
                classes_df <- in_lvls[ord, , drop = FALSE]
            }
        }
    }

    # Resolve target class (honors settings$targetClass or settings$selectedOutcomeOptionsIDs,
    # otherwise defaults smartly to positive/event class in binary classification)
    target_remapped <- NULL
    target_original <- NULL
    if (identical(outcome_mode, "classification") && nrow(classes_df) > 0L) {
        req_tc <- trimws(as.character(settings$targetClass %||% "")[1L])
        if (nzchar(req_tc)) {
            idx_tc <- which(classes_df$class_remapped == req_tc | classes_df$class_original == req_tc)
            if (length(idx_tc) > 0L) {
                target_remapped <- classes_df$class_remapped[idx_tc[1L]]
                target_original <- classes_df$class_original[idx_tc[1L]]
            }
        }
        if (is.null(target_remapped)) {
            req_ids <- suppressWarnings(as.integer(unlist(settings$selectedOutcomeOptionsIDs)))
            req_ids <- req_ids[!is.na(req_ids) & req_ids > 0L]
            if (length(req_ids) > 0L) {
                idx_id <- which(classes_df$id %in% req_ids)
                if (length(idx_id) > 0L) {
                    target_remapped <- classes_df$class_remapped[idx_id[1L]]
                    target_original <- classes_df$class_original[idx_id[1L]]
                }
            }
        }
        if (is.null(target_remapped)) {
            if (nrow(classes_df) == 2L) {
                pos_pat <- "^(yes|true|1|pos|positive|high|responder|case|event|disease|active|alive|dead)$"
                neg_pat <- "^(no|false|0|neg|negative|low|non[-_ ]?responder|control|none|healthy|inactive)$"
                c1_lo <- tolower(trimws(classes_df$class_original[1L]))
                c2_lo <- tolower(trimws(classes_df$class_original[2L]))
                pick_idx <- if (grepl(pos_pat, c2_lo) || grepl(neg_pat, c1_lo)) 2L else 1L
                target_remapped <- classes_df$class_remapped[pick_idx]
                target_original <- classes_df$class_original[pick_idx]
            } else {
                target_remapped <- classes_df$class_remapped[1L]
                target_original <- classes_df$class_original[1L]
            }
        }
    }

    y_axis_label <- if (identical(outcome_mode, "classification")) {
        if (!is.null(target_original) && nzchar(target_original)) {
            paste0("Predicted Probability (", target_original, ")")
        } else {
            paste0("Predicted Probability (", outcome_display, ")")
        }
    } else if (identical(outcome_mode, "survival")) {
        paste0("Predicted Log-Hazard Risk (", outcome_display, ")")
    } else {
        paste0("Predicted ", outcome_display)
    }

    list(
        outcomeMode = outcome_mode,
        outcomeCol = outcome_col,
        outcomeDisplay = outcome_display,
        outcomeSanitized = outcome_sanitized,
        timeCol = time_col,
        timeDisplay = time_display,
        classes = classes_df,
        targetClassRemapped = target_remapped,
        targetClassOriginal = target_original,
        yAxisLabel = y_axis_label
    )
}

pandora_prepare_interp_frames <- function(modelData, outcome_meta, feature_mapping) {
    raw_fit <- modelData$training$raw$data
    train_df <- modelData$info$data$training
    test_df <- modelData$info$data$testing
    outcome_col <- outcome_meta$outcomeCol
    time_col <- outcome_meta$timeCol

    exclude_cols <- unique(c(".outcome", outcome_col, time_col))
    exclude_cols <- exclude_cols[!is.null(exclude_cols) & nzchar(exclude_cols)]

    model_input_cols <- if (!is.null(raw_fit$featureCols) && length(raw_fit$featureCols) > 0L) {
        setdiff(as.character(raw_fit$featureCols), exclude_cols)
    } else if (!is.null(raw_fit$trainingData)) {
        setdiff(colnames(raw_fit$trainingData), exclude_cols)
    } else if (is.data.frame(train_df)) {
        setdiff(colnames(train_df), exclude_cols)
    } else {
        character(0)
    }

    if (is.data.frame(train_df)) {
        model_input_cols <- intersect(model_input_cols, colnames(train_df))
    }

    use_test <- is.data.frame(test_df) && nrow(test_df) >= 3L && all(model_input_cols %in% colnames(test_df))
    eval_source <- if (use_test) "testing" else "training"
    eval_raw_df <- if (use_test) test_df else train_df

    train_x <- as.data.frame(train_df[, model_input_cols, drop = FALSE])
    eval_x <- as.data.frame(eval_raw_df[, model_input_cols, drop = FALSE])

    # Preserve meaningful sample IDs
    raw_rnames <- rownames(eval_raw_df)
    has_named_rows <- !is.null(raw_rnames) && length(raw_rnames) == nrow(eval_raw_df) &&
        !identical(raw_rnames, as.character(seq_len(nrow(eval_raw_df))))
    sample_ids <- if (has_named_rows) {
        as.character(raw_rnames)
    } else {
        sprintf("Sample_%03d", seq_len(nrow(eval_raw_df)))
    }

    # Strict train-only median / factor-level alignment (zero test-to-train data leakage)
    train_stats <- list()
    for (cn in model_input_cols) {
        tr_col <- train_x[[cn]]
        ev_col <- eval_x[[cn]]
        if (is.factor(tr_col) || is.character(tr_col)) {
            lvls <- if (is.factor(tr_col)) levels(tr_col) else unique(as.character(tr_col[!is.na(tr_col)]))
            if (length(lvls) == 0L) lvls <- c("Missing")
            mode_val <- names(sort(table(tr_col), decreasing = TRUE))[1L] %||% lvls[1L]
            tr_chr <- as.character(tr_col)
            tr_chr[is.na(tr_chr) | !(tr_chr %in% lvls)] <- mode_val
            ev_chr <- as.character(ev_col)
            ev_chr[is.na(ev_chr) | !(ev_chr %in% lvls)] <- mode_val
            train_x[[cn]] <- factor(tr_chr, levels = lvls)
            eval_x[[cn]] <- factor(ev_chr, levels = lvls)
            train_stats[[cn]] <- list(isNumeric = FALSE, levels = lvls, mode = mode_val)
        } else {
            tr_num <- suppressWarnings(as.numeric(tr_col))
            ev_num <- suppressWarnings(as.numeric(ev_col))
            med_val <- stats::median(tr_num, na.rm = TRUE)
            if (!is.finite(med_val)) med_val <- 0
            if (anyNA(tr_num)) tr_num[is.na(tr_num)] <- med_val
            if (anyNA(ev_num)) ev_num[is.na(ev_num)] <- med_val
            train_x[[cn]] <- tr_num
            eval_x[[cn]] <- ev_num
            qs <- as.numeric(stats::quantile(tr_num, probs = c(0, 0.1, 0.25, 0.5, 0.75, 0.9, 1), na.rm = TRUE, names = FALSE))
            train_stats[[cn]] <- list(
                isNumeric = TRUE,
                median = med_val,
                min = qs[1L],
                p10 = qs[2L],
                p25 = qs[3L],
                p50 = qs[4L],
                p75 = qs[5L],
                p90 = qs[6L],
                max = qs[7L],
                sortedValues = sort(tr_num)
            )
        }
    }

    # Build display/rename lookups
    rename_display <- setNames(model_input_cols, model_input_cols)
    rename_sanitized <- setNames(model_input_cols, model_input_cols)
    if (is.data.frame(feature_mapping) && nrow(feature_mapping) > 0L) {
        idx_m <- match(model_input_cols, feature_mapping$remapped)
        ok_m <- !is.na(idx_m)
        rename_display[ok_m] <- feature_mapping$display[idx_m[ok_m]]
        rename_sanitized[ok_m] <- feature_mapping$original[idx_m[ok_m]]
    }

    # Observed outcomes on eval set
    obs_raw <- if (nzchar(outcome_col) && outcome_col %in% colnames(eval_raw_df)) eval_raw_df[[outcome_col]] else NULL
    obs_display <- NULL
    y_numeric <- rep(0, nrow(eval_x))
    eval_time <- NULL
    eval_event <- NULL

    if (identical(outcome_meta$outcomeMode, "classification")) {
        cls_map <- setNames(outcome_meta$classes$class_original, outcome_meta$classes$class_remapped)
        obs_chr <- as.character(obs_raw %||% rep(NA_character_, nrow(eval_x)))
        mapped_obs <- unname(cls_map[obs_chr])
        obs_display <- ifelse(is.na(mapped_obs) | !nzchar(mapped_obs), obs_chr, mapped_obs)
        if (!is.null(outcome_meta$targetClassRemapped)) {
            y_numeric <- as.numeric(obs_chr == outcome_meta$targetClassRemapped)
        }
    } else if (identical(outcome_meta$outcomeMode, "survival")) {
        eval_event <- suppressWarnings(as.integer(as.numeric(as.character(obs_raw %||% rep(0L, nrow(eval_x))))))
        eval_event[is.na(eval_event)] <- 0L
        if (!is.null(time_col) && nzchar(time_col) && time_col %in% colnames(eval_raw_df)) {
            eval_time <- suppressWarnings(as.numeric(as.character(eval_raw_df[[time_col]])))
        } else {
            eval_time <- rep(1, nrow(eval_x))
        }
        obs_display <- sprintf("%s (t=%s)", ifelse(eval_event == 1L, "Event", "Censored"), signif(eval_time, 4))
        y_numeric <- as.numeric(eval_event)
    } else {
        y_numeric <- suppressWarnings(as.numeric(as.character(obs_raw %||% rep(NA_real_, nrow(eval_x)))))
        obs_display <- as.character(signif(y_numeric, 5))
    }

    list(
        evalSource = eval_source,
        modelInputCols = model_input_cols,
        trainX = train_x,
        evalX = eval_x,
        evalRawDf = eval_raw_df,
        sampleIds = sample_ids,
        obsRaw = obs_raw,
        obsDisplay = obs_display,
        yNumeric = y_numeric,
        evalTime = eval_time,
        evalEvent = eval_event,
        trainStats = train_stats,
        renameDisplay = rename_display,
        renameSanitized = rename_sanitized
    )
}

pandora_build_model_predictor_bundle <- function(method_key, model_row, modelData, resampleID = 0, settings = list(), cached_outcome_meta = NULL, db_maps_override = NULL, has_db_maps_override = FALSE) {
    outcome_mode <- pandora_detect_interp_mode(modelData)
    feature_mapping <- pandora_extract_feature_mapping(modelData, resampleID = resampleID)
    outcome_meta <- if (!is.null(cached_outcome_meta)) {
        cached_outcome_meta
    } else {
        pandora_resolve_outcome_meta(
            modelData,
            resampleID = resampleID,
            outcome_mode = outcome_mode,
            settings = settings,
            db_maps_override = db_maps_override,
            has_db_maps_override = has_db_maps_override
        )
    }
    frames <- pandora_prepare_interp_frames(modelData, outcome_meta, feature_mapping)
    raw_fit <- modelData$training$raw$data
    is_ranger_fit <- inherits(raw_fit, "ranger") || (!is.null(raw_fit$finalModel) && inherits(raw_fit$finalModel, "ranger"))
    is_direct_ranger <- inherits(raw_fit, "ranger")
    is_direct_xgb <- inherits(raw_fit, "xgb.Booster")

    # Lazily load model S3 dispatch namespaces at request time (never eagerly at worker boot)
    if (inherits(raw_fit, "train")) {
        suppressWarnings(suppressPackageStartupMessages(requireNamespace("caret", quietly = TRUE)))
    }
    if (identical(outcome_mode, "survival") || isTRUE(raw_fit$isSurvival)) {
        suppressWarnings(suppressPackageStartupMessages(requireNamespace("survival", quietly = TRUE)))
        if (identical(raw_fit$backend, "glmnet")) {
            suppressWarnings(suppressPackageStartupMessages(requireNamespace("glmnet", quietly = TRUE)))
        }
    }
    if (is_direct_ranger) {
        suppressWarnings(suppressPackageStartupMessages(requireNamespace("ranger", quietly = TRUE)))
    }
    if (is_direct_xgb) {
        suppressWarnings(suppressPackageStartupMessages(requireNamespace("xgboost", quietly = TRUE)))
    }

    call_raw_predict <- function(nd, type = NULL) {
        if (is_ranger_fit) {
            old_rt <- options(ranger.num.threads = 1L)
            on.exit(options(old_rt), add = TRUE)
        }
        if (is_direct_ranger) {
            if (is.null(type)) {
                return(stats::predict(raw_fit, data = nd, num.threads = 1L))
            }
            return(stats::predict(raw_fit, data = nd, type = type, num.threads = 1L))
        }
        if (is_direct_xgb) {
            return(stats::predict(raw_fit, newdata = nd, nthread = 1L))
        }
        if (is.null(type)) {
            return(stats::predict(raw_fit, newdata = nd))
        }
        stats::predict(raw_fit, newdata = nd, type = type)
    }

    # Anti-double-transform assay preprocessing guard (matches caretPredict.R)
    has_wrapped_fold_pp <- !is.null(raw_fit$finalModel) && !is.null(attr(raw_fit$finalModel, "pandora_fold_pp"))
    assay_fit <- raw_fit$pandora_assay_fit
    needs_assay_apply <- !isTRUE(raw_fit$isSurvival) && !has_wrapped_fold_pp &&
        !is.null(assay_fit) && length(assay_fit$methods) > 0L &&
        exists("pandoraAssayTransformApply", mode = "function")

    prepare_newdata <- function(newdata) {
        nd <- if (is.data.frame(newdata)) newdata else as.data.frame(newdata, stringsAsFactors = FALSE)
        cols <- frames$modelInputCols
        nd_names <- names(nd)
        for (cn in cols) {
            st <- frames$trainStats[[cn]]
            if (!(cn %in% nd_names)) {
                nd[[cn]] <- if (isTRUE(st$isNumeric)) st$median else factor(st$mode, levels = st$levels)
            } else if (isTRUE(st$isNumeric)) {
                col_v <- nd[[cn]]
                if (is.double(col_v)) {
                    if (!all(is.finite(col_v))) {
                        col_v[!is.finite(col_v)] <- st$median
                        nd[[cn]] <- col_v
                    }
                } else if (is.integer(col_v)) {
                    if (anyNA(col_v)) {
                        v <- as.numeric(col_v)
                        v[is.na(v)] <- st$median
                        nd[[cn]] <- v
                    }
                } else {
                    v <- suppressWarnings(as.numeric(col_v))
                    if (!all(is.finite(v))) v[!is.finite(v)] <- st$median
                    nd[[cn]] <- v
                }
            } else {
                col_v <- nd[[cn]]
                if (is.factor(col_v) && identical(levels(col_v), st$levels) && !anyNA(col_v)) {
                    next
                }
                vc <- as.character(col_v)
                vc[is.na(vc) | !(vc %in% st$levels)] <- st$mode
                nd[[cn]] <- factor(vc, levels = st$levels)
            }
        }
        if (!identical(names(nd), cols)) {
            nd <- nd[, cols, drop = FALSE]
        }
        if (needs_assay_apply) {
            nd <- tryCatch(pandoraAssayTransformApply(nd, assay_fit), error = function(e) nd)
        }
        nd
    }

    is_hard_class_fallback <- FALSE
    use_class_probs <- identical(outcome_mode, "classification") && isTRUE(raw_fit$control$classProbs)

    predict_probs_fn <- function(newdata) {
        nd <- prepare_newdata(newdata)
        n_rows <- nrow(nd)
        cls_df <- outcome_meta$classes
        probs_raw <- NULL
        if (use_class_probs) {
            probs_raw <- tryCatch(call_raw_predict(nd, type = "prob"), error = function(e) NULL)
        }
        if (!is.null(probs_raw) && (is.data.frame(probs_raw) || is.matrix(probs_raw))) {
            probs_df <- as.data.frame(probs_raw, check.names = FALSE, stringsAsFactors = FALSE)
            out_df <- data.frame(row.names = seq_len(n_rows))
            for (k in seq_len(nrow(cls_df))) {
                rem_k <- cls_df$class_remapped[k]
                orig_k <- cls_df$class_original[k]
                if (rem_k %in% colnames(probs_df)) {
                    out_df[[orig_k]] <- suppressWarnings(as.numeric(probs_df[[rem_k]]))
                } else if (orig_k %in% colnames(probs_df)) {
                    out_df[[orig_k]] <- suppressWarnings(as.numeric(probs_df[[orig_k]]))
                } else {
                    out_df[[orig_k]] <- rep(0, n_rows)
                }
            }
            return(out_df)
        }
        # Fallback to raw class labels converted to 0/1 indicator columns
        is_hard_class_fallback <<- TRUE
        raw_cls <- tryCatch(as.character(call_raw_predict(nd, type = "raw")), error = function(e) rep(NA_character_, n_rows))
        out_df <- data.frame(row.names = seq_len(n_rows))
        for (k in seq_len(nrow(cls_df))) {
            rem_k <- cls_df$class_remapped[k]
            orig_k <- cls_df$class_original[k]
            out_df[[orig_k]] <- as.numeric(raw_cls == rem_k | raw_cls == orig_k)
        }
        out_df
    }

    predict_scalar_fn <- function(newdata) {
        if (identical(outcome_mode, "classification")) {
            p_df <- predict_probs_fn(newdata)
            tgt_lbl <- outcome_meta$targetClassOriginal
            if (!is.null(tgt_lbl) && tgt_lbl %in% colnames(p_df)) {
                return(as.numeric(p_df[[tgt_lbl]]))
            }
            return(as.numeric(p_df[[1L]]))
        }
        if (identical(outcome_mode, "survival")) {
            nd <- if (is.data.frame(newdata)) newdata else as.data.frame(newdata, stringsAsFactors = FALSE)
            nd_names <- names(nd)
            for (cn in frames$modelInputCols) {
                st <- frames$trainStats[[cn]]
                if (!(cn %in% nd_names)) {
                    nd[[cn]] <- if (isTRUE(st$isNumeric)) st$median else factor(st$mode, levels = st$levels)
                } else if (isTRUE(st$isNumeric)) {
                    col_v <- nd[[cn]]
                    if (is.double(col_v)) {
                        if (!all(is.finite(col_v))) {
                            col_v[!is.finite(col_v)] <- st$median
                            nd[[cn]] <- col_v
                        }
                    } else if (is.integer(col_v)) {
                        if (anyNA(col_v)) {
                            v <- as.numeric(col_v)
                            v[is.na(v)] <- st$median
                            nd[[cn]] <- v
                        }
                    } else {
                        v <- suppressWarnings(as.numeric(col_v))
                        if (!all(is.finite(v))) v[!is.finite(v)] <- st$median
                        nd[[cn]] <- v
                    }
                }
            }
            if (exists("predictSurvivalModel", mode = "function")) {
                sp <- tryCatch(predictSurvivalModel(raw_fit, nd), error = function(e) NULL)
                if (is.list(sp) && isTRUE(sp$status) && length(sp$predictions) == nrow(nd)) {
                    return(as.numeric(sp$predictions))
                }
            }
            return(rep(0, nrow(nd)))
        }
        # Continuous Regression
        nd <- prepare_newdata(newdata)
        vals <- tryCatch(call_raw_predict(nd), error = function(e) rep(NA_real_, nrow(nd)))
        as.numeric(vals)
    }

    # Evaluate holdout predictions once for health check, baseline E[f(X)], sample directory & metric ranking
    if (identical(outcome_mode, "classification")) {
        eval_probs_df <- tryCatch(predict_probs_fn(frames$evalX), error = function(e) NULL)
        eval_preds <- if (!is.null(eval_probs_df) && ncol(eval_probs_df) > 0L) {
            tgt_lbl <- outcome_meta$targetClassOriginal
            if (!is.null(tgt_lbl) && tgt_lbl %in% colnames(eval_probs_df)) {
                as.numeric(eval_probs_df[[tgt_lbl]])
            } else {
                as.numeric(eval_probs_df[[1L]])
            }
        } else {
            rep(NA_real_, nrow(frames$evalX))
        }
    } else {
        eval_probs_df <- NULL
        eval_preds <- tryCatch(predict_scalar_fn(frames$evalX), error = function(e) rep(NA_real_, nrow(frames$evalX)))
    }

    pred_mean <- mean(eval_preds, na.rm = TRUE)
    pred_sd <- if (sum(is.finite(eval_preds)) >= 2L) stats::sd(eval_preds, na.rm = TRUE) else 0
    if (!is.finite(pred_sd)) pred_sd <- 0
    pred_qs <- if (any(is.finite(eval_preds))) {
        as.numeric(stats::quantile(eval_preds, probs = c(0, 0.25, 0.5, 0.75, 1), na.rm = TRUE, names = FALSE))
    } else rep(0, 5L)
    is_degenerate_flat <- pred_sd < 1e-6

    # Compute primary holdout metric + secondary tie-breaker (Accuracy / -Brier) for reliable best-first ranking
    primary_metric_name <- "Score"
    primary_metric_value <- NA_real_
    secondary_tie_score <- 0
    lower_is_better <- FALSE

    if (identical(outcome_mode, "classification")) {
        primary_metric_name <- "AUROC"
        y_bin <- frames$yNumeric
        if (any(is.finite(y_bin)) && any(is.finite(eval_preds))) {
            acc_v <- base::mean((eval_preds >= 0.5) == (y_bin >= 0.5), na.rm = TRUE)
            brier_v <- base::mean((y_bin - eval_preds)^2, na.rm = TRUE)
            secondary_tie_score <- (if (is.finite(acc_v)) acc_v else 0) - 0.1 * (if (is.finite(brier_v)) brier_v else 0)
        }
        if (length(unique(y_bin[is.finite(y_bin)])) == 2L && any(is.finite(eval_preds))) {
            primary_metric_value <- tryCatch({
                if (requireNamespace("pROC", quietly = TRUE)) {
                    as.numeric(suppressMessages(pROC::auc(y_bin, eval_preds, direction = "<")))
                } else {
                    r_pos <- mean(rank(eval_preds)[y_bin == 1])
                    n1 <- sum(y_bin == 1)
                    n0 <- sum(y_bin == 0)
                    (r_pos - (n1 + 1) / 2) / n0
                }
            }, error = function(e) NA_real_)
        }
        if (!is.finite(primary_metric_value) && !is.null(modelData$predictions$AUROC$Testing$avg)) {
            primary_metric_value <- suppressWarnings(as.numeric(modelData$predictions$AUROC$Testing$avg)[1L])
        }
    } else if (identical(outcome_mode, "survival")) {
        primary_metric_name <- "C-Index"
        if (!is.null(frames$evalTime) && !is.null(frames$evalEvent) && requireNamespace("survival", quietly = TRUE)) {
            primary_metric_value <- tryCatch(
                as.numeric(survival::concordance(survival::Surv(frames$evalTime, frames$evalEvent) ~ eval_preds, reverse = TRUE)$concordance),
                error = function(e) NA_real_
            )
        }
        if (!is.finite(primary_metric_value) && !is.null(modelData$predictions$survival$testCIndex)) {
            primary_metric_value <- suppressWarnings(as.numeric(modelData$predictions$survival$testCIndex)[1L])
        }
    } else {
        primary_metric_name <- "RMSE"
        lower_is_better <- TRUE
        ok_r <- is.finite(frames$yNumeric) & is.finite(eval_preds)
        if (any(ok_r)) {
            primary_metric_value <- sqrt(mean((frames$yNumeric[ok_r] - eval_preds[ok_r])^2))
        }
    }

    # Build iml::Predictor object with clean 1-column numeric score output
    iml_pred <- tryCatch({
        iml::Predictor$new(
            model = raw_fit,
            data = frames$evalX,
            y = frames$yNumeric,
            predict.function = function(m, newdata) {
                data.frame(score = as.numeric(predict_scalar_fn(newdata)))
            }
        )
    }, error = function(e) {
        cat("===> WARNING (modelInterpretation): Failed to build iml::Predictor for ", method_key, ": ", conditionMessage(e), "\n")
        NULL
    })

    # Built-in strictly proper scoring losses for iml::FeatureImp (avoids closure serialization issues under foreach/arm):
    # - Classification (0/1 vs predicted probability): "mse" = exact Brier Score
    # - Regression / Survival fallback: "rmse"
    loss_fn <- if (identical(outcome_mode, "classification")) "mse" else "rmse"

    # Ranked features for this model (from saved varImportance or variance fallback)
    variable_imp <- modelData[["training"]][["varImportance"]]
    ranked_features <- character(0)
    feat_scores <- setNames(rep(NA_real_, length(frames$modelInputCols)), frames$modelInputCols)
    if (is.data.frame(variable_imp) && nrow(variable_imp) > 0L && "feature_name" %in% names(variable_imp)) {
        vi_df <- variable_imp
        if ("drm_id" %in% names(vi_df) && any(vi_df$drm_id == 0, na.rm = TRUE)) {
            vi_df <- vi_df[vi_df$drm_id == 0, , drop = FALSE]
        }
        if ("rank" %in% names(vi_df)) {
            vi_df <- vi_df[order(suppressWarnings(as.numeric(vi_df$rank)), na.last = TRUE), , drop = FALSE]
        }
        vi_df <- vi_df[!duplicated(vi_df$feature_name), , drop = FALSE]
        ranked_features <- intersect(as.character(vi_df$feature_name), frames$modelInputCols)
        if ("score_perc" %in% names(vi_df)) {
            sc_map <- setNames(suppressWarnings(as.numeric(vi_df$score_perc)), as.character(vi_df$feature_name))
            common_sc <- intersect(names(sc_map), names(feat_scores))
            feat_scores[common_sc] <- sc_map[common_sc]
        }
    }
    if (length(ranked_features) < length(frames$modelInputCols)) {
        ranked_features <- unique(c(ranked_features, frames$modelInputCols))
    }

    # Build LIME S3 wrapper object
    lime_wrapped <- structure(
        list(
            method = method_key,
            lime_type = if (identical(outcome_mode, "classification")) "classification" else "regression",
            predict_probs_fn = predict_probs_fn,
            predict_scalar_fn = predict_scalar_fn
        ),
        class = "pandora_interp_wrapped"
    )

    risk_median_train <- if (identical(outcome_mode, "survival")) {
        rm_tr <- suppressWarnings(as.numeric(raw_fit$riskMedianTrain)[1L])
        if (!is.finite(rm_tr)) {
            tr_p <- tryCatch(predict_scalar_fn(frames$trainX), error = function(e) eval_preds)
            rm_tr <- stats::median(tr_p, na.rm = TRUE)
        }
        rm_tr
    } else NA_real_

    list(
        method = method_key,
        modelID = suppressWarnings(as.integer(model_row$modelID)[1L]),
        modelData = modelData,
        rawFit = raw_fit,
        outcomeMeta = outcome_meta,
        featureMapping = feature_mapping,
        frames = frames,
        predictScalarFn = predict_scalar_fn,
        predictProbsFn = predict_probs_fn,
        imlPredictor = iml_pred,
        lossFn = loss_fn,
        limeWrapped = lime_wrapped,
        rankedFeatures = ranked_features,
        featureScores = feat_scores,
        evalPreds = eval_preds,
        evalProbsDf = eval_probs_df,
        predMean = if (is.finite(pred_mean)) pred_mean else 0,
        predSD = pred_sd,
        predMin = pred_qs[1L],
        predQ25 = pred_qs[2L],
        predMedian = pred_qs[3L],
        predQ75 = pred_qs[4L],
        predMax = pred_qs[5L],
        isDegenerateFlat = is_degenerate_flat,
        isHardClassFallback = is_hard_class_fallback,
        useClassProbs = use_class_probs,
        riskMedianTrain = risk_median_train,
        primaryMetricName = primary_metric_name,
        primaryMetricValue = if (is.finite(primary_metric_value)) primary_metric_value else NULL,
        secondaryTieScore = secondary_tie_score,
        lowerIsBetter = lower_is_better
    )
}

pandora_rank_model_bundles <- function(bundles) {
    if (length(bundles) <= 1L) {
        return(bundles)
    }
    lower_better <- isTRUE(bundles[[1L]]$lowerIsBetter)
    scores <- vapply(bundles, function(b) {
        v <- b$primaryMetricValue
        if (is.null(v) || !is.finite(v)) {
            return(if (lower_better) Inf else -Inf)
        }
        round(as.numeric(v), 6L)
    }, numeric(1L))
    tie_scores <- vapply(bundles, function(b) as.numeric(b$secondaryTieScore %||% 0), numeric(1L))
    non_flat <- vapply(bundles, function(b) !isTRUE(b$isDegenerateFlat), logical(1L))
    ord <- if (lower_better) {
        order(!non_flat, scores, -tie_scores, seq_along(bundles))
    } else {
        order(!non_flat, -scores, -tie_scores, seq_along(bundles))
    }
    bundles[ord]
}

pandora_resolve_requested_features <- function(requested_vec, bundle, default_n = 3L, max_n = 12L) {
    cols <- bundle$frames$modelInputCols
    if (length(cols) == 0L) {
        return(character(0))
    }
    disp_map <- bundle$frames$renameDisplay
    san_map <- bundle$frames$renameSanitized

    if (is.null(requested_vec) || length(requested_vec) == 0L) {
        return(head(bundle$rankedFeatures, min(default_n, length(bundle$rankedFeatures))))
    }
    req_chr <- unique(trimws(as.character(unlist(requested_vec))))
    req_chr <- req_chr[!is.na(req_chr) & nzchar(req_chr)]

    matched <- character(0)
    for (tok in req_chr) {
        if (tok %in% cols) {
            matched <- c(matched, tok)
            next
        }
        tok_san <- pandora_interp_sanitize_key(tok)
        idx <- which(disp_map == tok | san_map == tok | san_map == tok_san)
        if (length(idx) > 0L) {
            matched <- c(matched, names(disp_map)[idx[1L]])
        }
    }
    matched <- unique(matched[matched %in% cols])
    if (length(matched) == 0L) {
        return(head(bundle$rankedFeatures, min(default_n, length(bundle$rankedFeatures))))
    }
    head(matched, max_n)
}
