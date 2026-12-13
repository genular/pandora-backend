# Plumber API handler for POST /plots/exploration/manuscript-report

pandora$handle$plots$exploration$manuscriptReport <- expression(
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

        queueID <- suppressWarnings(as.integer(unlist(payload$queueID))[1])
        if (is.na(queueID) || queueID <= 0L) {
            res$status <- 400L
            return(list(success = FALSE, message = "A valid positive queueID is required."))
        }

        if (!pandora_assert_owns_queues(req, res, queueID)) {
            return(list(success = FALSE, message = "Forbidden: you do not have access to this queue."))
        }

        q_sql <- DBI::sqlInterpolate(
            databasePool,
            "SELECT id, uid, name, selectedOptions, impute, extraction, backwardSelection, packages, created
             FROM dataset_queue WHERE id = ?qid AND uid = ?uid LIMIT 1;",
            qid = queueID,
            uid = req_uid
        )
        q_df <- tryCatch(DBI::dbGetQuery(databasePool, q_sql), error = function(e) NULL)
        if (is.null(q_df) || !is.data.frame(q_df)) {
            res$status <- 500L
            return(list(success = FALSE, message = "Database error while loading queue metadata."))
        }
        if (nrow(q_df) == 0L) {
            res$status <- 404L
            return(list(success = FALSE, message = "Dataset queue was not found."))
        }

        resampleID <- suppressWarnings(as.integer(unlist(payload$resampleID))[1])
        if (is.na(resampleID) || resampleID <= 0L) {
            resampleID <- NULL
        } else if (!pandora_assert_owns_resamples(req, res, resampleID)) {
            return(list(success = FALSE, message = "Forbidden: you do not have access to this resample."))
        }
        modelsIDs <- unique(parse_int_vec_val(payload$modelsIDs))
        modelsIDs <- modelsIDs[modelsIDs > 0L]
        if (length(modelsIDs) > 0L && !pandora_assert_owns_models(req, res, modelsIDs)) {
            return(list(success = FALSE, message = "Forbidden: one or more selected models do not belong to your account."))
        }
        top_k <- suppressWarnings(as.integer(payload$topKFeatures %||% 15L)[1])
        if (is.na(top_k) || top_k < 1L) top_k <- 15L
        top_k <- min(100L, top_k)
        ext_res <- if (is.list(payload$externalCohortResult)) {
            raw_ext <- payload$externalCohortResult
            ext_n <- suppressWarnings(as.integer(unlist(raw_ext$summary$nSamples %||% raw_ext$nSamples %||% raw_ext$preflight$nSamples %||% NA_integer_)[1L]))
            if (is.na(ext_n) || ext_n < 0L) ext_n <- NA_integer_
            ext_name <- ms_single_line(raw_ext$summary$cohortName %||% raw_ext$cohortName, default = "Independent Cohort", max_chars = 200L)
            list(
                nSamples = ext_n,
                summary = list(nSamples = ext_n, cohortName = ext_name)
            )
        } else {
            NULL
        }
        force_refresh <- parse_bool_val(payload$forceRefresh, default = FALSE)

        cache_key <- pandora_make_scoped_hash(
            list(
                qid = queueID,
                rid = resampleID,
                mids = sort(modelsIDs),
                topK = top_k,
                ext = ext_res,
                v = 2L
            ),
            uid = req_uid,
            hex_len = 40L
        )
        cache_dir <- get_plots_cache_dir(uid = req_uid)
        rds_path <- file.path(cache_dir, paste0("manuscript_report_v2_", cache_key, ".rds"))

        try_serve_cached_manuscript <- function() {
            if (!file.exists(rds_path)) {
                return(NULL)
            }
            cached <- tryCatch(readRDS(rds_path), error = function(e) NULL)
            if (is.list(cached) && !is.null(cached$starMethods) && !is.null(cached$htmlReport)) {
                if (is.list(cached$artifactHashes)) {
                    try(pandora_register_temp_artifact(req_uid, file.path(cache_dir, paste0(cached$artifactHashes$reproducibleR, ".R")), "text/plain; charset=utf-8", cached$artifactHashes$reproducibleR), silent = TRUE)
                    try(pandora_register_temp_artifact(req_uid, file.path(cache_dir, paste0(cached$artifactHashes$markdownReport, ".md")), "text/markdown; charset=utf-8", cached$artifactHashes$markdownReport), silent = TRUE)
                    try(pandora_register_temp_artifact(req_uid, file.path(cache_dir, paste0(cached$artifactHashes$htmlReport, ".html")), "text/html; charset=utf-8", cached$artifactHashes$htmlReport), silent = TRUE)
                    try(pandora_register_temp_artifact(req_uid, file.path(cache_dir, paste0(cached$artifactHashes$bibtex, ".bib")), "application/x-bibtex; charset=utf-8", cached$artifactHashes$bibtex), silent = TRUE)
                }
                return(list(success = TRUE, message = cached))
            }
            NULL
        }

        if (!isTRUE(force_refresh)) {
            cached_hit <- try_serve_cached_manuscript()
            if (!is.null(cached_hit)) {
                return(cached_hit)
            }
        }

        run_manuscript_cold <- function() {
            if (isTRUE(force_refresh)) {
                if (file.exists(rds_path)) invisible(unlink(rds_path))
            } else {
                cached_hit <- try_serve_cached_manuscript()
                if (!is.null(cached_hit)) {
                    return(cached_hit)
                }
            }

        q_opts <- tryCatch(jsonlite::fromJSON(as.character(q_df$selectedOptions[1])), error = function(e) list())
        q_pkgs <- tryCatch(jsonlite::fromJSON(as.character(q_df$packages[1])), error = function(e) list())

        # Fetch all resamples for queueID
        r_sql <- DBI::sqlInterpolate(
            databasePool,
            "SELECT id, data_source, parent_resample_id, problemType, samples_total, samples_training, samples_testing, features_total, selectedOptions
             FROM dataset_resamples WHERE dqid = ?qid ORDER BY id ASC;",
            qid = queueID
        )
        r_df <- tryCatch(DBI::dbGetQuery(databasePool, r_sql), error = function(e) data.frame())

        active_r <- NULL
        if (nrow(r_df) > 0L) {
            if (!is.null(resampleID)) {
                sub_r <- r_df[r_df$id == resampleID, , drop = FALSE]
                if (nrow(sub_r) > 0L) active_r <- sub_r[1L, , drop = FALSE]
            }
            if (is.null(active_r)) {
                ds1 <- r_df[r_df$data_source == 1L, , drop = FALSE]
                active_r <- if (nrow(ds1) > 0L) ds1[1L, , drop = FALSE] else r_df[1L, , drop = FALSE]
            }
            if (identical(as.integer(active_r$data_source[1]), 2L)) {
                cid <- tryCatch(db.apps.getChildForResample(active_r$id[1]), error = function(e) NULL)
                if (!is.null(cid) && any(r_df$id == as.integer(cid))) {
                    active_r <- r_df[r_df$id == as.integer(cid), , drop = FALSE][1L, , drop = FALSE]
                }
            }
        }
        eff_rid <- if (!is.null(active_r)) as.integer(active_r$id[1]) else 0L
        null_twins <- if (nrow(r_df) > 0L && eff_rid > 0L) {
            r_df[r_df$data_source == 3L & !is.na(r_df$parent_resample_id) & r_df$parent_resample_id == eff_rid, , drop = FALSE]
        } else {
            data.frame()
        }

        # Outcome mode & columns
        raw_pt <- if (!is.null(active_r)) suppressWarnings(as.integer(active_r$problemType[1])) else NA_integer_
        outcome_mode <- tolower(trimws(as.character(q_opts$outcomeMode %||% "")[1]))
        if (!(outcome_mode %in% c("classification", "regression", "survival"))) {
            outcome_mode <- if (!is.na(raw_pt) && raw_pt == 2L) "regression" else if (!is.na(raw_pt) && raw_pt == 4L) "survival" else "classification"
        }

        outcome_col <- if (!is.null(q_opts$outcome$remapped)) as.character(q_opts$outcome$remapped[1]) else "Outcome"
        outcome_orig <- if (!is.null(q_opts$outcome$original)) as.character(q_opts$outcome$original[1]) else outcome_col
        surv_col <- if (!is.null(q_opts$survivalTimeColumn$remapped)) as.character(q_opts$survivalTimeColumn$remapped[1]) else if (!is.null(q_opts$survivalTimeColumn) && is.character(q_opts$survivalTimeColumn)) as.character(q_opts$survivalTimeColumn[1]) else ""
        surv_orig <- if (!is.null(q_opts$survivalTimeColumn$original)) as.character(q_opts$survivalTimeColumn$original[1]) else surv_col
        grp_col <- if (!is.null(q_opts$groupColumn$remapped)) as.character(q_opts$groupColumn$remapped[1]) else if (!is.null(q_opts$groupColumn) && is.character(q_opts$groupColumn)) as.character(q_opts$groupColumn[1]) else ""
        grp_orig <- if (!is.null(q_opts$groupColumn$original)) as.character(q_opts$groupColumn$original[1]) else grp_col

        r_opts <- if (!is.null(active_r) && length(active_r$selectedOptions) > 0L && !is.na(active_r$selectedOptions[1]) && nzchar(trimws(as.character(active_r$selectedOptions[1])))) {
            tryCatch(jsonlite::fromJSON(as.character(active_r$selectedOptions[1])), error = function(e) list())
        } else {
            list()
        }
        feat_df <- if (is.data.frame(q_opts$features)) {
            if (!is.null(r_opts$features) && length(r_opts$features) > 0L) {
                q_opts$features[q_opts$features$remapped %in% r_opts$features, , drop = FALSE]
            } else {
                q_opts$features
            }
        } else {
            data.frame()
        }

        # Class mappings & proportions for Combrisson-Jerbi
        outcome_classes <- if (!is.null(q_opts$classes) && is.data.frame(q_opts$classes) && "original" %in% names(q_opts$classes)) {
            as.character(q_opts$classes$original)
        } else {
            character(0)
        }
        chance_stats <- NULL
        n_tot <- if (!is.null(active_r)) as.integer(active_r$samples_total[1] %||% 0L) else 0L
        n_tr <- if (!is.null(active_r)) as.integer(active_r$samples_training[1] %||% 0L) else 0L
        n_te <- if (!is.null(active_r)) as.integer(active_r$samples_testing[1] %||% 0L) else 0L
        n_feat <- if (!is.null(active_r)) as.integer(active_r$features_total[1] %||% nrow(feat_df)) else nrow(feat_df)

        if (identical(outcome_mode, "classification") && eff_rid > 0L && n_te >= 1L) {
            maps <- tryCatch(db.apps.getDatasetResamplesMappings(eff_rid), error = function(e) data.frame())
            if (is.data.frame(maps) && nrow(maps) > 0L && length(outcome_classes) == 0L) {
                outcome_classes <- unique(as.character(maps$class_original))
            }
            n_cls <- max(2L, length(outcome_classes))
            prop_sql <- DBI::sqlInterpolate(
                databasePool,
                "SELECT result FROM dataset_proportions WHERE drid = ?rid AND feature_set_type = 2 AND measurement_type = 2;",
                rid = eff_rid
            )
            prop_df <- tryCatch(DBI::dbGetQuery(databasePool, prop_sql), error = function(e) data.frame())
            nir_val <- if (nrow(prop_df) > 0L && any(is.finite(as.numeric(prop_df$result)))) {
                max(as.numeric(prop_df$result), na.rm = TRUE) / 100.0
            } else {
                1.0 / n_cls
            }
            if (!is.finite(nir_val) || nir_val <= 0 || nir_val > 1) nir_val <- 1.0 / n_cls
            p_theo <- 1.0 / n_cls
            chance_stats <- list(
                nTest = n_te,
                numClasses = n_cls,
                theoreticalChance = p_theo,
                majorityClassNIR = nir_val,
                thresholds = list(
                    theoretical = list(
                        alpha05 = stats::qbinom(0.95, size = n_te, prob = p_theo) / n_te,
                        alpha01 = stats::qbinom(0.99, size = n_te, prob = p_theo) / n_te,
                        alpha001 = stats::qbinom(0.999, size = n_te, prob = p_theo) / n_te
                    ),
                    nir = list(
                        alpha05 = stats::qbinom(0.95, size = n_te, prob = nir_val) / n_te,
                        alpha01 = stats::qbinom(0.99, size = n_te, prob = nir_val) / n_te,
                        alpha001 = stats::qbinom(0.999, size = n_te, prob = nir_val) / n_te
                    )
                )
            )
        }

        # Fetch models + packages + performance
        m_where <- if (length(modelsIDs) > 0L) {
            paste0("m.id IN (", paste(modelsIDs, collapse = ", "), ") AND dr.dqid = ", as.integer(queueID))
        } else if (eff_rid > 0L) {
            paste0("m.drid = ", as.integer(eff_rid), " AND m.status = 1")
        } else {
            paste0("dr.dqid = ", as.integer(queueID), " AND m.status = 1")
        }
        m_sql <- paste0(
            "SELECT m.id AS modelID, m.drid, m.mpid, m.status, mp.internal_id, mp.label, mp.dependencies, mp.citations, uf.file_path AS remotePathMain ",
            "FROM models m ",
            "INNER JOIN dataset_resamples dr ON dr.id = m.drid ",
            "LEFT JOIN models_packages mp ON mp.id = m.mpid ",
            "LEFT JOIN users_files uf ON uf.id = m.ufid ",
            "WHERE ", m_where, " ORDER BY m.id ASC;"
        )
        m_df <- tryCatch(DBI::dbGetQuery(databasePool, m_sql), error = function(e) data.frame())

        packages_list <- list()
        if (nrow(m_df) > 0L) {
            u_pkgs <- m_df[!duplicated(m_df$internal_id), , drop = FALSE]
            for (ri in seq_len(nrow(u_pkgs))) {
                deps <- tryCatch(jsonlite::fromJSON(as.character(u_pkgs$dependencies[ri] %||% "[]")), error = function(e) character(0))
                cits <- tryCatch(jsonlite::fromJSON(as.character(u_pkgs$citations[ri] %||% "{}"), simplifyVector = FALSE), error = function(e) list())
                packages_list[[length(packages_list) + 1L]] <- list(
                    internal_id = as.character(u_pkgs$internal_id[ri]),
                    label = as.character(u_pkgs$label[ri]),
                    dependencies = deps,
                    citations = cits
                )
            }
        } else if (length(q_pkgs) > 0L) {
            # Fallback to queue packages
            pkg_ids_chr <- if (is.data.frame(q_pkgs) && "packageID" %in% names(q_pkgs)) as.character(q_pkgs$packageID) else as.character(unlist(q_pkgs))
            pkg_ids_chr <- pkg_ids_chr[!is.na(pkg_ids_chr) & nzchar(trimws(pkg_ids_chr))]
            if (length(pkg_ids_chr) > 0L) {
                quoted_p <- paste(vapply(pkg_ids_chr, function(z) as.character(DBI::dbQuoteString(databasePool, z)), character(1)), collapse = ", ")
                int_p <- unique(suppressWarnings(as.integer(pkg_ids_chr)))
                int_p <- int_p[!is.na(int_p) & int_p > 0L]
                int_p_sql <- if (length(int_p) > 0L) paste(int_p, collapse = ", ") else "-1"
                p_df <- tryCatch(DBI::dbGetQuery(databasePool, paste0("SELECT internal_id, label, dependencies, citations FROM models_packages WHERE internal_id IN (", quoted_p, ") OR id IN (", int_p_sql, ") ORDER BY id ASC;")), error = function(e) data.frame())
                for (ri in seq_len(nrow(p_df))) {
                    deps <- tryCatch(jsonlite::fromJSON(as.character(p_df$dependencies[ri] %||% "[]")), error = function(e) character(0))
                    cits <- tryCatch(jsonlite::fromJSON(as.character(p_df$citations[ri] %||% "{}"), simplifyVector = FALSE), error = function(e) list())
                    packages_list[[length(packages_list) + 1L]] <- list(internal_id = p_df$internal_id[ri], label = p_df$label[ri], dependencies = deps, citations = cits)
                }
            }
        }

        # Performance metrics per model
        models_tbl <- data.frame()
        best_model <- NULL
        if (nrow(m_df) > 0L) {
            p_sql <- paste0(
                "SELECT mp.mid, mpv.value AS metric, mp.prefValue ",
                "FROM models_performance mp ",
                "INNER JOIN models_performance_variables mpv ON mpv.id = mp.mpvid ",
                "WHERE mp.mid IN (", paste(m_df$modelID, collapse = ", "), ") AND mp.drm_id = 0;"
            )
            p_df <- tryCatch(DBI::dbGetQuery(databasePool, p_sql), error = function(e) data.frame())
            m_rows <- list()
            for (ri in seq_len(nrow(m_df))) {
                mid <- m_df$modelID[ri]
                sub_p <- if (nrow(p_df) > 0L) p_df[p_df$mid == mid, , drop = FALSE] else data.frame()
                get_m <- function(k) {
                    idx <- which(sub_p$metric == k)
                    if (length(idx) >= 1L) suppressWarnings(as.numeric(sub_p$prefValue[idx[1L]])) else NA_real_
                }
                if (identical(outcome_mode, "regression")) {
                    m_rows[[length(m_rows) + 1L]] <- data.frame(
                        Model = as.character(m_df$label[ri] %||% m_df$internal_id[ri]),
                        InternalID = as.character(m_df$internal_id[ri]),
                        RMSE = get_m("RMSE"), Rsquared = get_m("Rsquared"), MAE = get_m("MAE"),
                        PearsonR = get_m("PearsonR"), SpearmanRho = get_m("SpearmanRho"),
                        stringsAsFactors = FALSE
                    )
                } else if (identical(outcome_mode, "survival")) {
                    m_rows[[length(m_rows) + 1L]] <- data.frame(
                        Model = as.character(m_df$label[ri] %||% m_df$internal_id[ri]),
                        InternalID = as.character(m_df$internal_id[ri]),
                        TrainCIndex = get_m("TrainCIndex"), CIndex = get_m("CIndex"),
                        LogRankPValue = get_m("LogRankPValue"), HazardRatio = get_m("HazardRatio"),
                        stringsAsFactors = FALSE
                    )
                } else {
                    acc <- get_m("Accuracy")
                    binom_p <- if (is.finite(acc) && !is.null(chance_stats) && n_te >= 1L) {
                        tryCatch(stats::binom.test(round(acc * n_te), n_te, p = chance_stats$theoreticalChance, alternative = "greater")$p.value, error = function(e) NA_real_)
                    } else NA_real_
                    m_rows[[length(m_rows) + 1L]] <- data.frame(
                        Model = as.character(m_df$label[ri] %||% m_df$internal_id[ri]),
                        InternalID = as.character(m_df$internal_id[ri]),
                        Accuracy = acc, BalancedAccuracy = get_m("BalancedAccuracy"),
                        PredictAUC = get_m("PredictAUC"), TrainAUC = get_m("TrainAUC"),
                        binomPValueTheoretical = binom_p,
                        stringsAsFactors = FALSE
                    )
                }
            }
            if (length(m_rows) > 0L) {
                models_tbl <- do.call(rbind, m_rows)
                ord_b <- if (identical(outcome_mode, "regression")) order(ifelse(is.finite(models_tbl$RMSE), models_tbl$RMSE, Inf)) else if (identical(outcome_mode, "survival")) order(-ifelse(is.finite(models_tbl$CIndex), models_tbl$CIndex, -Inf)) else order(-ifelse(is.finite(models_tbl$Accuracy), models_tbl$Accuracy, -Inf))
                models_tbl <- models_tbl[ord_b, , drop = FALSE]
                rownames(models_tbl) <- NULL
                b <- as.list(models_tbl[1L, , drop = FALSE])
                b$modelName <- b$Model
                best_model <- b
            }
        }

        # Paired permuted-label null delta
        null_comp <- NULL
        if (nrow(null_twins) > 0L && !is.null(best_model) && identical(outcome_mode, "classification")) {
            null_rid <- as.integer(null_twins$id[1L])
            n_sql <- DBI::sqlInterpolate(
                databasePool,
                "SELECT m.id AS modelID, mp.internal_id, mpv.value AS metric, mpf.prefValue
                 FROM models m
                 LEFT JOIN models_packages mp ON mp.id = m.mpid
                 INNER JOIN models_performance mpf ON mpf.mid = m.id AND mpf.drm_id = 0
                 INNER JOIN models_performance_variables mpv ON mpv.id = mpf.mpvid
                 WHERE m.drid = ?nrid AND m.status = 1 ORDER BY m.id ASC;",
                nrid = null_rid
            )
            n_df <- tryCatch(DBI::dbGetQuery(databasePool, n_sql), error = function(e) data.frame())
            if (nrow(n_df) > 0L) {
                sub_n <- n_df[!is.na(n_df$internal_id) & !is.na(best_model$InternalID) & n_df$internal_id == best_model$InternalID, , drop = FALSE]
                if (nrow(sub_n) == 0L) sub_n <- n_df
                get_nm <- function(k) {
                    idx <- which(sub_n$metric == k)
                    if (length(idx) >= 1L) suppressWarnings(as.numeric(sub_n$prefValue[idx[1L]])) else NA_real_
                }
                null_comp <- list(
                    deltaAccuracy = as.numeric(best_model$Accuracy) - get_nm("Accuracy"),
                    deltaBalancedAccuracy = as.numeric(best_model$BalancedAccuracy) - get_nm("BalancedAccuracy"),
                    deltaPredictAUC = as.numeric(best_model$PredictAUC) - get_nm("PredictAUC")
                )
            }
        }

        # Top features from models_variables
        top_feats_df <- data.frame()
        if (nrow(m_df) > 0L) {
            vi_sql <- paste0(
                "SELECT mv.feature_name, AVG(mv.score_perc) AS meanImportance, AVG(mv.rank) AS meanRank, COUNT(DISTINCT mv.mid) AS nModels ",
                "FROM models_variables mv ",
                "WHERE mv.mid IN (", paste(m_df$modelID, collapse = ", "), ") AND mv.drm_id = 0 ",
                "GROUP BY mv.feature_name ORDER BY meanImportance DESC, meanRank ASC LIMIT ", as.integer(top_k), ";"
            )
            top_feats_df <- tryCatch(DBI::dbGetQuery(databasePool, vi_sql), error = function(e) data.frame())
            if (nrow(top_feats_df) > 0L) {
                orig_lbls <- as.character(top_feats_df$feature_name)
                if (is.data.frame(feat_df) && all(c("remapped", "original") %in% names(feat_df))) {
                    mi <- match(orig_lbls, as.character(feat_df$remapped))
                    orig_vals <- as.character(feat_df$original[mi])
                    has_m <- !is.na(mi) & !is.na(orig_vals) & nzchar(trimws(orig_vals))
                    orig_lbls[has_m] <- orig_vals[has_m]
                }
                top_feats_df$original <- orig_lbls
            }
        }

        # Inspect primary model RDS for R version & CV scheme
        r_ver_str <- R.version.string
        cv_method <- "repeatedcv"
        cv_folds <- 10L
        cv_repeats <- 2L
        if (nrow(m_df) > 0L && !is.na(m_df$remotePathMain[1]) && nzchar(trimws(as.character(m_df$remotePathMain[1])))) {
            m_path <- tryCatch(downloadDataset(m_df$remotePathMain[1]), error = function(e) FALSE)
            if (!isFALSE(m_path) && file.exists(m_path)) {
                lm <- tryCatch(loadRObject(m_path, FALSE), error = function(e) NULL)
                fit_obj <- lm$training$raw$data
                if (!is.null(fit_obj$control)) {
                    cv_method <- as.character(fit_obj$control$method %||% cv_method)
                    cv_folds <- as.integer(fit_obj$control$number %||% cv_folds)
                    cv_repeats <- as.integer(fit_obj$control$repeats %||% cv_repeats)
                }
            }
        }

        ctx <- list(
            queueID = queueID,
            queueName = as.character(q_df$name[1]),
            resampleID = eff_rid,
            outcomeMode = outcome_mode,
            outcomeCol = outcome_col,
            outcomeOrig = outcome_orig,
            survivalTimeColumn = surv_col,
            survivalTimeOrig = surv_orig,
            groupColumn = grp_col,
            groupColumnOrig = grp_orig,
            imbalanceSampling = as.character(q_opts$imbalanceSampling %||% "none"),
            permuteLabels = isTRUE(q_opts$permuteLabels),
            hasPermutedTwin = nrow(null_twins) > 0L,
            nullComparison = null_comp,
            backwardSelection = isTRUE(as.integer(q_df$backwardSelection[1]) > 0L),
            impute = as.integer(q_df$impute[1] %||% 0L),
            preProcess = q_opts$preProcess,
            partitionSplit = q_opts$partitionSplit,
            nTotal = n_tot,
            nTrain = n_tr,
            nTest = n_te,
            nFeatures = n_feat,
            features = feat_df,
            outcomeClasses = outcome_classes,
            chanceStats = chance_stats,
            packages = packages_list,
            modelsTable = models_tbl,
            bestModel = best_model,
            topFeatures = top_feats_df,
            externalCohortResult = ext_res,
            rVersion = r_ver_str,
            caretVersion = as.character(utils::packageVersion("caret")),
            glmnetVersion = as.character(utils::packageVersion("glmnet")),
            survivalVersion = as.character(utils::packageVersion("survival")),
            cvMethod = cv_method,
            cvFolds = cv_folds,
            cvRepeats = cv_repeats
        )

        star_methods <- build_star_methods_prose(ctx)
        tripod_res <- build_tripod_ai_checklist(ctx)
        bibtex_str <- build_deduplicated_bibtex(ctx)
        repro_r <- build_reproducible_r_script(ctx)
        reports <- build_markdown_and_html_report(ctx, star_methods, tripod_res, bibtex_str, repro_r)

        # Persist downloadable artifacts in caller-scoped plots cache dir and register in temp_artifacts
        r_hash <- paste0("manuscript_r_", cache_key)
        md_hash <- paste0("manuscript_md_", cache_key)
        html_hash <- paste0("manuscript_html_", cache_key)
        bib_hash <- paste0("manuscript_bib_", cache_key)
        r_file <- file.path(cache_dir, paste0(r_hash, ".R"))
        md_file <- file.path(cache_dir, paste0(md_hash, ".md"))
        html_file <- file.path(cache_dir, paste0(html_hash, ".html"))
        bib_file <- file.path(cache_dir, paste0(bib_hash, ".bib"))
        try(ms_atomic_write_text(repro_r, r_file), silent = TRUE)
        try(ms_atomic_write_text(reports$markdownReport, md_file), silent = TRUE)
        try(ms_atomic_write_text(reports$htmlReport, html_file), silent = TRUE)
        try(ms_atomic_write_text(bibtex_str, bib_file), silent = TRUE)
        try(pandora_register_temp_artifact(req_uid, r_file, "text/plain; charset=utf-8", r_hash), silent = TRUE)
        try(pandora_register_temp_artifact(req_uid, md_file, "text/markdown; charset=utf-8", md_hash), silent = TRUE)
        try(pandora_register_temp_artifact(req_uid, html_file, "text/html; charset=utf-8", html_hash), silent = TRUE)
        try(pandora_register_temp_artifact(req_uid, bib_file, "application/x-bibtex; charset=utf-8", bib_hash), silent = TRUE)

        resp_obj <- list(
            queueID = as.integer(queueID),
            resampleID = as.integer(eff_rid),
            outcomeMode = outcome_mode,
            starMethods = star_methods,
            tripodChecklist = tripod_res$items,
            tripodSummary = tripod_res$summary,
            bibtex = bibtex_str,
            reproducibleR = repro_r,
            markdownReport = reports$markdownReport,
            htmlReport = reports$htmlReport,
            artifactHashes = list(
                reproducibleR = r_hash,
                markdownReport = md_hash,
                htmlReport = html_hash,
                bibtex = bib_hash
            )
        )

        try(ms_atomic_save_rds(resp_obj, rds_path), silent = TRUE)
        pandora_log_user(
            uid = req$uid,
            channel = "plots",
            level = "SUCCESS",
            scope = paste0("Queue #", as.integer(queueID), " / Split #", as.integer(eff_rid)),
            event = "plots.manuscript.done",
            message = sprintf(
                "Generated STAR Methods, TRIPOD+AI checklist (%d items) & reproducible R bundle for Task #%d",
                if (is.list(tripod_res$items)) length(tripod_res$items) else 27L,
                as.integer(queueID)
            ),
            duration_ms = if (!is.null(req$t0_elapsed)) round((proc.time()[["elapsed"]] - req$t0_elapsed) * 1000) else NULL
        )
        req$.pandora_logged_custom <- TRUE
        list(success = TRUE, message = resp_obj)
        }

        return(pandora_with_cache_lock(paste0("manuscript_report:", cache_key), run_manuscript_cold()))
    }
)
