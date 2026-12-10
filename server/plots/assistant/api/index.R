# Compact read-only on-demand dataset analytics endpoint for the AI Assistant
#' @post /plots/assistant/analyze
pandora$handle$plots$assistant$analyze <- function(req, res) {
    # 1. Fail-closed per-request authentication
    req_uid <- if (!is.null(req) && !is.null(req$uid) && length(req$uid) >= 1L) {
        suppressWarnings(as.integer(req$uid[1L]))
    } else {
        NA_integer_
    }
    if (is.na(req_uid) || req_uid <= 0L) {
        res$status <- 401L
        return(list(success = FALSE, message = "Authentication required."))
    }

    # 2. Parse request body robustly
    raw_body <- if (!is.null(req$postBody) && is.character(req$postBody) && length(req$postBody) >= 1L && nzchar(trimws(req$postBody[1L]))) {
        req$postBody[1L]
    } else {
        NULL
    }
    payload <- if (!is.null(raw_body)) {
        tryCatch(jsonlite::fromJSON(raw_body, simplifyVector = TRUE), error = function(e) NULL)
    } else if (!is.null(req$body) && is.list(req$body) && length(req$body) > 0L) {
        req$body
    } else if (!is.null(req$argsBody) && is.list(req$argsBody) && length(req$argsBody) > 0L) {
        req$argsBody
    } else if (!is.null(req$args) && is.list(req$args) && length(req$args) > 0L) {
        req$args
    } else {
        NULL
    }
    if (is.null(payload) || !is.list(payload)) {
        res$status <- 400L
        return(list(success = FALSE, message = "Invalid JSON request body."))
    }

    # Internal parsing & formatting helpers
    parse_scalar_str <- function(val) {
        if (is.null(val) || length(val) == 0L || is.list(val)) return(NULL)
        v <- as.character(val[1L])
        if (is.na(v)) return(NULL)
        v <- trimws(v)
        if (!nzchar(v)) return(NULL)
        v
    }

    parse_bool <- function(val, default = TRUE) {
        if (is.null(val) || length(val) == 0L) return(isTRUE(default))
        v <- unlist(val, use.names = FALSE)[1L]
        if (is.na(v)) return(isTRUE(default))
        if (is.logical(v)) return(isTRUE(v))
        if (is.numeric(v)) return(isTRUE(v != 0))
        s <- tolower(trimws(as.character(v)))
        if (s %in% c("true", "1", "yes", "on")) return(TRUE)
        if (s %in% c("false", "0", "no", "off")) return(FALSE)
        isTRUE(default)
    }

    parse_int_clamped <- function(val, default, min_v, max_v) {
        if (is.null(val) || length(val) == 0L) return(as.integer(default))
        raw_v <- unlist(val, use.names = FALSE)[1L]
        num_v <- suppressWarnings(as.numeric(raw_v))
        if (is.na(num_v) || !is.finite(num_v)) return(as.integer(default))
        as.integer(max(min_v, min(max_v, round(num_v))))
    }

    parse_char_vec <- function(val) {
        if (is.null(val) || length(val) == 0L) return(character(0))
        if (is.character(val) && length(val) == 1L && grepl("^\\s*\\[", val)) {
            parsed <- tryCatch(jsonlite::fromJSON(val, simplifyVector = TRUE), error = function(e) NULL)
            if (!is.null(parsed)) val <- parsed
        }
        flat <- suppressWarnings(as.character(unlist(val, use.names = FALSE)))
        flat <- trimws(flat)
        unique(flat[!is.na(flat) & nzchar(flat)])
    }

    parse_positive_int_strict <- function(val) {
        if (is.null(val) || length(val) != 1L || is.list(val) || is.logical(val)) return(NA_integer_)
        if (is.character(val)) {
            s <- trimws(val)
            if (!grepl("^[0-9]+$", s)) return(NA_integer_)
            num_v <- suppressWarnings(as.numeric(s))
        } else if (is.numeric(val)) {
            num_v <- as.numeric(val)
        } else {
            return(NA_integer_)
        }
        if (is.na(num_v) || !is.finite(num_v) || num_v <= 0 || num_v != floor(num_v) || num_v > .Machine$integer.max) {
            return(NA_integer_)
        }
        as.integer(num_v)
    }

    num_safe <- function(x, digits = 5L) {
        if (is.null(x) || length(x) == 0L) return(NULL)
        if (length(x) == 1L) {
            v <- suppressWarnings(as.numeric(x))
            if (is.na(v) || !is.finite(v)) return(NULL)
            out <- round(v, as.integer(digits))
            if (out == 0) out <- 0
            return(out)
        }
        v <- suppressWarnings(as.numeric(x))
        bad <- is.na(v) | !is.finite(v)
        v[!bad] <- round(v[!bad], as.integer(digits))
        v[!bad & v == 0] <- 0
        v[bad] <- NA_real_
        v
    }

    pval_safe <- function(x) {
        if (is.null(x) || length(x) == 0L) return(NULL)
        v <- suppressWarnings(as.numeric(x[1L]))
        if (is.na(v) || !is.finite(v)) return(NULL)
        v <- min(1, max(0, v))
        signif(v, 6L)
    }

    truncate_str <- function(x, max_chars = 60L) {
        s <- as.character(x[1L])
        if (is.na(s)) return("")
        if (nchar(s, type = "chars", allowNA = TRUE) > max_chars) {
            paste0(substr(s, 1L, max_chars - 3L), "...")
        } else {
            s
        }
    }

    is_numeric_col <- function(col) {
        (is.numeric(col) || inherits(col, "integer64")) && !inherits(col, c("Date", "POSIXt", "difftime"))
    }

    sanitize_err_msg <- function(msg) {
        s <- if (is.null(msg) || length(msg) == 0L || is.na(msg[1L])) "" else as.character(msg[1L])
        if (grepl("time limit", s, ignore.case = TRUE)) {
            return("Analysis timed out after 12 seconds. Try selecting fewer columns.")
        }
        s <- gsub("(/[A-Za-z0-9_.+-]+){2,}", "[path]", s, perl = TRUE)
        s <- gsub("[A-Za-z]:\\\\[^\\s]+", "[path]", s, perl = TRUE)
        s <- trimws(gsub("[[:cntrl:]]+", " ", s, perl = TRUE))
        if (!nzchar(s)) {
            return("Analysis failed while processing the requested dataset.")
        }
        truncate_str(s, 200L)
    }

    safe_atomic_save_rds <- function(obj, path) {
        if (exists("atomicSaveRDS", mode = "function")) {
            return(atomicSaveRDS(obj, path))
        }
        dir.create(dirname(path), recursive = TRUE, showWarnings = FALSE, mode = "0770")
        tmp_f <- paste0(path, ".tmp.", Sys.getpid(), ".", as.integer(stats::runif(1L, 1e5, 9e5)))
        on.exit(if (file.exists(tmp_f)) invisible(unlink(tmp_f)), add = TRUE)
        saveRDS(obj, tmp_f, compress = FALSE)
        tryCatch(suppressWarnings(Sys.chmod(tmp_f, mode = "0660", use_umask = FALSE)), error = function(e) NULL)
        if (!isTRUE(file.rename(tmp_f, path))) {
            file.copy(tmp_f, path, overwrite = TRUE)
            invisible(unlink(tmp_f))
        }
        tryCatch(suppressWarnings(Sys.chmod(path, mode = "0660", use_umask = FALSE)), error = function(e) NULL)
        invisible(path)
    }

    detect_delimiter <- function(file_path, details_obj = NULL, remote_name = "") {
        allowed_seps <- c(",", "\t", ";", "|")
        if (is.list(details_obj)) {
            for (k in c("separator", "delimiter", "sep")) {
                cand <- details_obj[[k]]
                if (is.character(cand) && length(cand) == 1L && !is.na(cand)) {
                    if (identical(tolower(cand), "tab") || identical(cand, "\\t")) return("\t")
                    if (cand %in% allowed_seps) return(cand)
                }
            }
        }
        lines <- tryCatch(readLines(file_path, n = 5L, warn = FALSE, encoding = "UTF-8"), error = function(e) character(0))
        lines <- lines[!is.na(lines) & nzchar(trimws(lines))]
        if (length(lines) == 0L) {
            return(if (grepl("\\.tsv(\\.tar\\.gz)?$", remote_name, ignore.case = TRUE)) "\t" else ",")
        }
        hdr <- gsub('"[^"]*"', "", lines[1L], perl = TRUE)
        counts <- c(
            "," = lengths(regmatches(hdr, gregexpr(",", hdr, fixed = TRUE)))[1L],
            "\t" = lengths(regmatches(hdr, gregexpr("\t", hdr, fixed = TRUE)))[1L],
            ";" = lengths(regmatches(hdr, gregexpr(";", hdr, fixed = TRUE)))[1L]
        )
        if (max(counts) <= 0L) {
            return(if (grepl("\\.tsv(\\.tar\\.gz)?$", remote_name, ignore.case = TRUE)) "\t" else ",")
        }
        if (counts[["\t"]] > counts[[","]] && counts[["\t"]] >= counts[[";"]]) return("\t")
        if (counts[[";"]] > counts[[","]] && counts[[";"]] > counts[["\t"]]) return(";")
        ","
    }

    apply_header_mapping <- function(df, details_obj) {
        cur_names <- names(df)
        new_names <- cur_names
        remap_lookup <- stats::setNames(character(0), character(0))

        if (is.list(details_obj) && is.list(details_obj$header) && !is.null(details_obj$header$formatted)) {
            fmt_hdr <- details_obj$header$formatted
            fh_df <- tryCatch({
                if (is.data.frame(fmt_hdr)) {
                    as.data.frame(fmt_hdr, stringsAsFactors = FALSE)
                } else if (is.list(fmt_hdr)) {
                    as.data.frame(data.table::rbindlist(fmt_hdr, fill = TRUE), stringsAsFactors = FALSE)
                } else {
                    NULL
                }
            }, error = function(e) NULL)

            if (is.data.frame(fh_df) && all(c("remapped", "original") %in% names(fh_df))) {
                remap_vec <- as.character(fh_df$remapped)
                orig_vec <- trimws(as.character(fh_df$original))
                mi <- match(cur_names, remap_vec)
                has_m <- !is.na(mi) & !is.na(orig_vec[mi]) & nzchar(orig_vec[mi])
                new_names[has_m] <- orig_vec[mi[has_m]]
                empty_m <- is.na(new_names) | !nzchar(trimws(new_names))
                if (any(empty_m)) {
                    new_names[empty_m] <- paste0("column_", which(empty_m))
                }
                if (anyDuplicated(new_names)) {
                    new_names <- make.unique(new_names, sep = "_")
                }
                if (any(has_m)) {
                    remap_lookup <- stats::setNames(new_names[has_m], cur_names[has_m])
                }
            }
        }

        empty_m <- is.na(new_names) | !nzchar(trimws(new_names))
        if (any(empty_m)) {
            new_names[empty_m] <- paste0("column_", which(empty_m))
        }
        if (anyDuplicated(new_names)) {
            new_names <- make.unique(new_names, sep = "_")
        }
        names(df) <- new_names
        list(df = df, remap_lookup = remap_lookup)
    }

    resolve_col_names <- function(requested, available_names, remap_lookup) {
        if (length(requested) == 0L) return(character(0))
        out <- character(0)
        for (tok in requested) {
            if (tok %in% available_names) {
                out <- c(out, tok)
            } else if (tok %in% names(remap_lookup)) {
                mapped <- unname(remap_lookup[[tok]])
                if (mapped %in% available_names) {
                    out <- c(out, mapped)
                }
            }
        }
        unique(out)
    }

    # 3. Validate action & file_id strictly
    allowed_actions <- c("pca", "summary", "correlations", "group_diff", "batch_variance")
    action_raw <- parse_scalar_str(payload$action)
    action <- if (!is.null(action_raw)) tolower(action_raw) else ""
    if (!(action %in% allowed_actions)) {
        res$status <- 400L
        return(list(success = FALSE, message = "Invalid action. Allowed values: pca, summary, correlations, group_diff, batch_variance."))
    }

    file_id <- parse_positive_int_strict(payload$file_id)
    if (is.na(file_id) || file_id <= 0L) {
        res$status <- 400L
        return(list(success = FALSE, message = "A valid positive integer file_id is required."))
    }

    get_bv_param <- function(k) {
        if (!is.null(payload[[k]])) {
            payload[[k]]
        } else if (is.list(payload$params) && !is.null(payload$params[[k]])) {
            payload$params[[k]]
        } else {
            NULL
        }
    }

    # Normalize action-specific parameters for validation and canonical cache key
    req_params <- switch(
        action,
        pca = list(
            center = parse_bool(payload$center, TRUE),
            exclude_columns = sort(parse_char_vec(payload$exclude_columns)),
            group_column = parse_scalar_str(payload$group_column),
            max_components = parse_int_clamped(payload$max_components, 10L, 2L, 15L),
            scale = parse_bool(payload$scale, TRUE),
            top_loadings = parse_int_clamped(payload$top_loadings, 8L, 3L, 20L)
        ),
        summary = list(
            columns = sort(parse_char_vec(payload$columns)),
            max_columns = parse_int_clamped(payload$max_columns, 80L, 1L, 80L)
        ),
        correlations = {
            method_raw <- parse_scalar_str(payload$method)
            method_val <- if (!is.null(method_raw)) tolower(method_raw) else "pearson"
            if (!(method_val %in% c("pearson", "spearman"))) {
                res$status <- 400L
                return(list(success = FALSE, message = "Invalid correlation method. Allowed values: pearson, spearman."))
            }
            list(
                columns = sort(parse_char_vec(payload$columns)),
                method = method_val,
                top_n = parse_int_clamped(payload$top_n, 20L, 5L, 40L)
            )
        },
        group_diff = {
            grp_col <- parse_scalar_str(payload$group_column)
            if (is.null(grp_col)) {
                res$status <- 400L
                return(list(success = FALSE, message = "group_column is required for action 'group_diff'."))
            }
            list(
                columns = sort(parse_char_vec(payload$columns)),
                group_column = grp_col,
                top_n = parse_int_clamped(payload$top_n, 20L, 5L, 40L)
            )
        },
        batch_variance = {
            factor_cols_raw <- parse_char_vec(get_bv_param("factor_columns"))
            if (length(factor_cols_raw) < 1L || length(factor_cols_raw) > 8L) {
                res$status <- 400L
                return(list(success = FALSE, message = "factor_columns must contain 1 to 8 unique column names for action 'batch_variance'."))
            }
            feat_cols_raw <- parse_char_vec(get_bv_param("feature_columns"))
            list(
                batch_column = parse_scalar_str(get_bv_param("batch_column")),
                factor_columns = sort(factor_cols_raw),
                feature_columns = sort(feat_cols_raw),
                outcome_column = parse_scalar_str(get_bv_param("outcome_column")),
                permutations = parse_int_clamped(get_bv_param("permutations"), 99L, 0L, 199L)
            )
        }
    )

    # 4. Enforce strict caller uid dataset ownership before retrieving from storage
    owns_file <- tryCatch(
        isTRUE(pandora_assert_owns_files(req, res, file_id, allow_admin = FALSE)),
        error = function(e) FALSE
    )
    if (!owns_file) {
        res$status <- 404L
        return(list(success = FALSE, message = "Dataset not found or access denied."))
    }

    file_details <- tryCatch(db.apps.getFileDetails(file_id), error = function(e) NULL)
    if (is.null(file_details) || !is.data.frame(file_details) || nrow(file_details) < 1L) {
        res$status <- 404L
        return(list(success = FALSE, message = "Dataset not found or access denied."))
    }
    file_uid <- if ("uid" %in% names(file_details)) suppressWarnings(as.integer(file_details$uid[1L])) else NA_integer_
    if (is.na(file_uid) || file_uid != req_uid) {
        res$status <- 404L
        return(list(success = FALSE, message = "Dataset not found or access denied."))
    }

    remote_path <- if ("file_path" %in% names(file_details)) as.character(file_details$file_path[1L]) else ""
    if (is.na(remote_path) || !nzchar(trimws(remote_path))) {
        res$status <- 404L
        return(list(success = FALSE, message = "Dataset not found or access denied."))
    }

    # Reset status to 200 in case ownership helper touched it
    res$status <- 200L

    details_obj <- NULL
    if ("details" %in% names(file_details) && !is.na(file_details$details[1L]) && nzchar(as.character(file_details$details[1L]))) {
        details_obj <- tryCatch(jsonlite::fromJSON(as.character(file_details$details[1L]), simplifyVector = TRUE), error = function(e) NULL)
    }

    # 5. Guard heavy I/O and computation with a transient 12-second elapsed time limit
    base::setTimeLimit(elapsed = 12, transient = TRUE)
    on.exit(base::setTimeLimit(elapsed = Inf, transient = TRUE), add = TRUE)

    exec_outcome <- tryCatch((function() {
        local_path <- downloadDataset(remote_path, useCache = TRUE, uid = req_uid)
        if (!is.character(local_path) || length(local_path) != 1L || is.na(local_path) ||
            !nzchar(local_path) || !file.exists(local_path) || dir.exists(local_path)) {
            return(list(status = 404L, body = list(success = FALSE, message = "Dataset file is unavailable in storage.")))
        }

        finfo <- file.info(local_path)
        local_size <- if (is.finite(finfo$size[1L])) sprintf("%.0f", as.numeric(finfo$size[1L])) else ""
        local_mtime <- if (!is.na(finfo$mtime[1L])) sprintf("%.3f", as.numeric(finfo$mtime[1L])) else ""
        db_hash <- ""
        for (hk in c("file_hash", "hash", "sha256", "md5")) {
            if (hk %in% names(file_details) && !is.na(file_details[[hk]][1L]) && nzchar(as.character(file_details[[hk]][1L]))) {
                db_hash <- as.character(file_details[[hk]][1L])
                break
            }
        }
        db_updated <- if ("updated" %in% names(file_details) && !is.na(file_details$updated[1L])) as.character(file_details$updated[1L]) else ""

        # 6. Short-lived uid-scoped atomic RDS cache (TTL = 600s)
        cache_dir <- if (exists("resolve_plots_cache_dir", mode = "function")) {
            resolve_plots_cache_dir(uid = req_uid)
        } else if (exists("get_plots_cache_dir", mode = "function")) {
            get_plots_cache_dir(uid = req_uid)
        } else if (exists("TEMP_DIR", inherits = TRUE)) {
            file.path(base::get("TEMP_DIR", inherits = TRUE), "plots_cache")
        } else {
            tempdir(check = TRUE)
        }
        if (!dir.exists(cache_dir)) {
            dir.create(cache_dir, recursive = TRUE, showWarnings = FALSE, mode = "0770")
        }

        cache_seed <- list(
            v = 1L,
            uid = req_uid,
            file_id = file_id,
            remote_md5 = digest::digest(remote_path, algo = "md5", serialize = FALSE),
            size = local_size,
            mtime = local_mtime,
            db_updated = db_updated,
            file_hash = db_hash,
            action = action,
            params_json = as.character(jsonlite::toJSON(req_params, auto_unbox = TRUE, null = "null"))
        )
        scoped_seed <- if (exists("pandora_make_scoped_hash", mode = "function")) {
            pandora_make_scoped_hash(cache_seed, uid = req_uid, hex_len = 40L)
        } else {
            cache_seed
        }
        cache_md5 <- tolower(digest::digest(scoped_seed, algo = "md5", serialize = !is.character(scoped_seed)))
        cache_path <- file.path(cache_dir, paste0("pandora_assistant_analyze_v1_", cache_md5, ".rds"))
        cache_ttl_sec <- 600

        if (file.exists(cache_path)) {
            cached_entry <- tryCatch(readRDS(cache_path), error = function(e) NULL)
            now_ts <- as.numeric(Sys.time())
            if (is.list(cached_entry) &&
                is.numeric(cached_entry$cached_at) && length(cached_entry$cached_at) == 1L &&
                is.finite(cached_entry$cached_at) && (now_ts - cached_entry$cached_at) <= cache_ttl_sec &&
                identical(cached_entry$uid, req_uid) &&
                identical(cached_entry$file_id, file_id) &&
                identical(cached_entry$action, action) &&
                !is.null(cached_entry$data)) {
                return(list(
                    status = 200L,
                    body = list(
                        success = TRUE,
                        action = action,
                        file_id = file_id,
                        cached = TRUE,
                        data = cached_entry$data
                    )
                ))
            }
        }

        # 7. Load dataset via PANDORA's loadDataFromFileSystem() (applies PANDORA_NA_STRINGS)
        sep_char <- detect_delimiter(local_path, details_obj = details_obj, remote_name = remote_path)
        dataset <- suppressWarnings(
            loadDataFromFileSystem(
                local_path,
                header = TRUE,
                sep = sep_char,
                stringsAsFactors = FALSE,
                data.table = FALSE,
                retype = FALSE
            )
        )
        if (is.null(dataset) || !is.data.frame(dataset) || nrow(dataset) < 1L || ncol(dataset) < 1L) {
            return(list(status = 400L, body = list(success = FALSE, message = "Dataset is empty (must contain at least 1 row and 1 column).")))
        }
        dataset <- as.data.frame(dataset, stringsAsFactors = FALSE, check.names = FALSE)
        if (exists("convert_to_numeric", mode = "function")) {
            converted_df <- NULL
            invisible(utils::capture.output(converted_df <- suppressMessages(convert_to_numeric(dataset))))
            if (is.data.frame(converted_df)) {
                dataset <- as.data.frame(converted_df, stringsAsFactors = FALSE, check.names = FALSE)
            }
        }

        mapped <- apply_header_mapping(dataset, details_obj)
        dataset <- mapped$df
        remap_lookup <- mapped$remap_lookup
        all_cols <- names(dataset)

        # Preserve caller-supplied column order while resolving original or remapped names
        raw_req_cols <- parse_char_vec(payload$columns)
        resolved_req_cols <- resolve_col_names(raw_req_cols, all_cols, remap_lookup)

        # 8. Execute requested read-only analysis action
        result <- NULL

        if (identical(action, "pca")) {
            raw_excl <- parse_char_vec(payload$exclude_columns)
            excl_resolved <- resolve_col_names(raw_excl, all_cols, remap_lookup)
            grp_col_raw <- req_params$group_column
            grp_col_resolved <- if (!is.null(grp_col_raw)) {
                m_grp <- resolve_col_names(grp_col_raw, all_cols, remap_lookup)
                if (length(m_grp) >= 1L) m_grp[1L] else NULL
            } else {
                NULL
            }

            excluded_all <- unique(c(excl_resolved, if (!is.null(grp_col_resolved)) grp_col_resolved else character(0)))
            candidate_cols <- setdiff(all_cols, excluded_all)
            if (length(candidate_cols) == 0L) {
                return(list(status = 400L, body = list(success = FALSE, message = "No candidate columns remain after exclusions.")))
            }

            num_mask <- vapply(candidate_cols, function(cn) is_numeric_col(dataset[[cn]]), logical(1))
            excluded_non_numeric_count <- as.integer(sum(!num_mask))
            num_cols <- candidate_cols[num_mask]
            if (nrow(dataset) < 3L || length(num_cols) < 2L) {
                return(list(
                    status = 400L,
                    body = list(
                        success = FALSE,
                        message = sprintf("PCA requires at least 3 rows and 2 numeric columns (found %d rows and %d numeric columns).", nrow(dataset), length(num_cols))
                    )
                ))
            }

            num_list <- lapply(num_cols, function(cn) {
                v <- suppressWarnings(as.numeric(dataset[[cn]]))
                v[!is.finite(v)] <- NA_real_
                v
            })
            keep_mask <- vapply(num_list, function(v) {
                fv <- v[!is.na(v)]
                if (length(fv) < 2L) return(FALSE)
                s <- stats::sd(fv)
                is.finite(s) && s > 0
            }, logical(1))

            dropped_const <- num_cols[!keep_mask]
            kept_cols <- num_cols[keep_mask]
            if (length(kept_cols) < 2L) {
                return(list(
                    status = 400L,
                    body = list(
                        success = FALSE,
                        message = sprintf("PCA requires at least 2 non-constant numeric columns (found %d after dropping %d constant or all-NA columns).", length(kept_cols), length(dropped_const))
                    )
                ))
            }

            kept_list <- num_list[keep_mask]
            imputed_na_cells <- 0
            for (j in seq_along(kept_list)) {
                col_v <- kept_list[[j]]
                na_idx <- which(is.na(col_v))
                if (length(na_idx) > 0L) {
                    imputed_na_cells <- imputed_na_cells + length(na_idx)
                    col_v[na_idx] <- stats::median(col_v[-na_idx])
                    kept_list[[j]] <- col_v
                }
            }

            mat <- do.call(cbind, kept_list)
            colnames(mat) <- kept_cols
            n_obs <- nrow(mat)
            p_vars <- ncol(mat)
            total_cells <- as.numeric(n_obs) * as.numeric(p_vars)
            imputed_na_pct <- if (total_cells > 0) 100 * imputed_na_cells / total_cells else 0

            do_center <- isTRUE(req_params$center)
            do_scale <- isTRUE(req_params$scale)
            k_rank <- as.integer(min(req_params$max_components, n_obs - 1L, p_vars))

            pr <- stats::prcomp(mat, center = do_center, scale. = do_scale, rank. = k_rank)
            eig_vals <- as.numeric(pr$sdev)^2
            total_var <- sum(eig_vals)
            if (!is.finite(total_var) || total_var <= 0) {
                return(list(status = 400L, body = list(success = FALSE, message = "Total variance is zero; cannot compute PCA.")))
            }
            var_pct <- 100 * eig_vals / total_var
            cum_pct <- cumsum(var_pct)
            total_components <- as.integer(length(eig_vals))

            eigenvalues_list <- vector("list", k_rank)
            for (i in seq_len(k_rank)) {
                eigenvalues_list[[i]] <- list(
                    component = paste0("PC", i),
                    eigenvalue = num_safe(eig_vals[i], 5L),
                    variance_pct = num_safe(var_pct[i], 4L),
                    cumulative_pct = num_safe(cum_pct[i], 4L)
                )
            }

            kaiser_count <- if (do_scale) as.integer(sum(eig_vals > 1)) else NULL
            kaiser_note <- if (do_scale) NULL else "Kaiser criterion (eigenvalue > 1) applies only when scale = TRUE."
            idx_80 <- which(cum_pct >= 80)
            idx_90 <- which(cum_pct >= 90)
            pcs_for_80pct <- if (length(idx_80) > 0L) as.integer(idx_80[1L]) else total_components
            pcs_for_90pct <- if (length(idx_90) > 0L) as.integer(idx_90[1L]) else total_components

            bartlett_res <- NULL
            kmo_overall <- NULL
            adequacy_note <- NULL
            if (!do_scale) {
                adequacy_note <- "Skipped because scale = FALSE."
            } else if (p_vars > 150L) {
                adequacy_note <- "Skipped because p > 150."
            } else if (n_obs <= (p_vars + 2L)) {
                adequacy_note <- "Skipped because n <= p + 2."
            } else {
                cor_mat <- suppressWarnings(stats::cor(mat))
                if (is.matrix(cor_mat) && all(is.finite(cor_mat))) {
                    notes <- character(0)
                    bartlett_res <- tryCatch({
                        if (requireNamespace("psych", quietly = TRUE)) {
                            bt <- suppressWarnings(psych::cortest.bartlett(cor_mat, n = n_obs))
                            if (is.list(bt) && is.finite(as.numeric(bt$chisq)[1L])) {
                                list(
                                    chisq = num_safe(bt$chisq, 4L),
                                    df = as.integer(round(as.numeric(bt$df)[1L])),
                                    p_value = pval_safe(bt$p.value)
                                )
                            } else {
                                NULL
                            }
                        } else {
                            det_info <- base::determinant(cor_mat, logarithm = TRUE)
                            mod_val <- as.numeric(det_info$modulus)[1L]
                            if (identical(as.integer(det_info$sign), 1L) && is.finite(mod_val)) {
                                df_b <- p_vars * (p_vars - 1) / 2
                                chisq_b <- -(n_obs - 1 - (2 * p_vars + 5) / 6) * mod_val
                                list(
                                    chisq = num_safe(chisq_b, 4L),
                                    df = as.integer(round(df_b)),
                                    p_value = pval_safe(stats::pchisq(chisq_b, df = df_b, lower.tail = FALSE))
                                )
                            } else {
                                NULL
                            }
                        }
                    }, error = function(e) NULL)
                    if (is.null(bartlett_res)) {
                        notes <- c(notes, "Bartlett test unavailable (singular or ill-conditioned correlation matrix).")
                    }

                    kmo_raw <- tryCatch({
                        if (exists("kmo_test", mode = "function")) {
                            as.numeric(kmo_test(cor_mat)$overall)[1L]
                        } else if (requireNamespace("psych", quietly = TRUE)) {
                            as.numeric(suppressWarnings(psych::KMO(cor_mat))$MSA)[1L]
                        } else {
                            NA_real_
                        }
                    }, error = function(e) NA_real_)
                    kmo_overall <- num_safe(kmo_raw, 5L)
                    if (is.null(kmo_overall)) {
                        notes <- c(notes, "KMO unavailable (singular or ill-conditioned correlation matrix).")
                    }
                    if (length(notes) > 0L) {
                        adequacy_note <- paste(notes, collapse = " ")
                    }
                } else {
                    adequacy_note <- "Skipped because correlation matrix contained non-finite values."
                }
            }

            # Exact total feature variance under chosen center/scale (unbiased even with rank. truncation)
            col_total_var <- if (do_scale) {
                rep(1, p_vars)
            } else if (do_center) {
                apply(mat, 2L, stats::var)
            } else {
                colSums(mat^2) / (n_obs - 1)
            }

            n_load_pcs <- min(5L, k_rank)
            top_loadings_list <- stats::setNames(vector("list", n_load_pcs), paste0("PC", seq_len(n_load_pcs)))
            n_top_l <- min(req_params$top_loadings, p_vars)
            for (j in seq_len(n_load_pcs)) {
                rot <- as.numeric(pr$rotation[, j])
                rot_sq_sum <- sum(rot^2)
                contrib_pct <- if (is.finite(rot_sq_sum) && rot_sq_sum > 0) 100 * (rot^2) / rot_sq_sum else rep(NA_real_, p_vars)
                coord <- rot * as.numeric(pr$sdev[j])
                cos2 <- ifelse(
                    is.finite(col_total_var) & col_total_var > 0,
                    pmin(1, pmax(0, (coord^2) / col_total_var)),
                    NA_real_
                )
                ord <- order(abs(rot), decreasing = TRUE, na.last = TRUE)
                pc_items <- vector("list", n_top_l)
                for (ii in seq_len(n_top_l)) {
                    idx <- ord[ii]
                    pc_items[[ii]] <- list(
                        feature = as.character(kept_cols[idx]),
                        loading = num_safe(rot[idx], 5L),
                        contrib_pct = num_safe(contrib_pct[idx], 4L),
                        cos2 = num_safe(cos2[idx], 5L)
                    )
                }
                top_loadings_list[[j]] <- pc_items
            }

            group_sep_list <- NULL
            group_sep_note <- NULL
            if (!is.null(grp_col_raw)) {
                if (is.null(grp_col_resolved)) {
                    group_sep_note <- "Requested group_column was not found in the dataset."
                } else {
                    grp_raw_vec <- trimws(as.character(dataset[[grp_col_resolved]]))
                    valid_idx <- which(!is.na(grp_raw_vec) & nzchar(grp_raw_vec))
                    grp_vals <- grp_raw_vec[valid_idx]
                    grp_tab <- table(grp_vals)
                    n_grps <- length(grp_tab)
                    if (n_grps >= 2L && n_grps <= 12L && sum(grp_tab >= 2L) >= 2L) {
                        n_sep_pcs <- min(3L, k_rank)
                        grp_levels <- names(grp_tab)
                        grp_factor <- factor(grp_vals, levels = grp_levels)
                        group_sep_list <- vector("list", n_sep_pcs)
                        for (j in seq_len(n_sep_pcs)) {
                            scores <- as.numeric(pr$x[valid_idx, j])
                            kt <- suppressWarnings(tryCatch(stats::kruskal.test(scores ~ grp_factor), error = function(e) NULL))
                            h_stat <- if (!is.null(kt)) as.numeric(kt$statistic)[1L] else NA_real_
                            p_val <- if (!is.null(kt)) as.numeric(kt$p.value)[1L] else NA_real_
                            eps_sq <- if (is.finite(h_stat) && length(scores) > n_grps) {
                                max(0, (h_stat - n_grps + 1) / (length(scores) - n_grps))
                            } else {
                                NA_real_
                            }
                            medians_list <- vector("list", n_grps)
                            for (gi in seq_len(n_grps)) {
                                lv <- grp_levels[gi]
                                sc_g <- scores[grp_vals == lv]
                                medians_list[[gi]] <- list(
                                    group = truncate_str(lv, 60L),
                                    n = as.integer(length(sc_g)),
                                    median = num_safe(stats::median(sc_g, na.rm = TRUE), 5L)
                                )
                            }
                            group_sep_list[[j]] <- list(
                                component = paste0("PC", j),
                                groups_tested = as.integer(n_grps),
                                kruskal_stat = num_safe(h_stat, 4L),
                                p_value = pval_safe(p_val),
                                epsilon_squared = num_safe(eps_sq, 5L),
                                group_medians = medians_list
                            )
                        }
                    } else {
                        group_sep_note <- sprintf("Skipped group separation: expected 2..12 non-empty groups with >= 2 samples in at least 2 groups (found %d).", n_grps)
                    }
                }
            }

            result <- list(
                rows = as.integer(n_obs),
                cols_total = as.integer(ncol(dataset)),
                features_used = as.integer(p_vars),
                center = do_center,
                scale = do_scale,
                excluded_requested_count = as.integer(length(intersect(excluded_all, all_cols))),
                excluded_non_numeric_count = excluded_non_numeric_count,
                dropped_constant_count = as.integer(length(dropped_const)),
                dropped_constant_columns = I(as.character(utils::head(dropped_const, 20L))),
                imputed_na_cells = as.integer(imputed_na_cells),
                imputed_na_pct = num_safe(imputed_na_pct, 4L),
                total_components = total_components,
                components_returned = k_rank,
                eigenvalues = eigenvalues_list,
                kaiser_count = kaiser_count,
                kaiser_note = kaiser_note,
                pcs_for_80pct = pcs_for_80pct,
                pcs_for_90pct = pcs_for_90pct,
                kmo_overall = kmo_overall,
                bartlett = bartlett_res,
                adequacy_note = adequacy_note,
                top_loadings = top_loadings_list,
                group_column = grp_col_resolved,
                group_separation = group_sep_list,
                group_separation_note = group_sep_note
            )

        } else if (identical(action, "summary")) {
            n_rows <- as.integer(nrow(dataset))
            n_cols <- as.integer(ncol(dataset))
            is_num_all <- vapply(all_cols, function(cn) is_numeric_col(dataset[[cn]]), logical(1))
            numeric_cols_total <- as.integer(sum(is_num_all))
            categorical_cols_total <- as.integer(n_cols - numeric_cols_total)

            total_missing_cells <- sum(vapply(seq_len(n_cols), function(ci) {
                col_v <- dataset[[ci]]
                if (is_num_all[ci]) {
                    sum(!is.finite(suppressWarnings(as.numeric(col_v))))
                } else {
                    vc <- trimws(as.character(col_v))
                    sum(is.na(vc) | !nzchar(vc))
                }
            }, numeric(1)))
            total_cells <- as.numeric(n_rows) * as.numeric(n_cols)
            total_missing_pct <- if (total_cells > 0) 100 * total_missing_cells / total_cells else 0

            duplicate_rows <- tryCatch({
                dt_tmp <- data.table::as.data.table(dataset)
                as.integer(sum(base::duplicated(dt_tmp)))
            }, error = function(e) NULL)

            if (length(raw_req_cols) > 0L) {
                if (length(resolved_req_cols) == 0L) {
                    return(list(status = 400L, body = list(success = FALSE, message = "None of the requested columns were found in the dataset.")))
                }
                target_cols <- resolved_req_cols
            } else {
                target_cols <- all_cols
            }

            columns_truncated <- length(target_cols) > req_params$max_columns
            ret_cols <- utils::head(target_cols, req_params$max_columns)
            col_items <- vector("list", length(ret_cols))

            for (i in seq_along(ret_cols)) {
                cn <- ret_cols[i]
                col_v <- dataset[[cn]]
                if (is_numeric_col(col_v)) {
                    x <- suppressWarnings(as.numeric(col_v))
                    xf <- x[is.finite(x)]
                    n_valid <- as.integer(length(xf))
                    miss_cnt <- as.integer(n_rows - n_valid)
                    miss_pct <- num_safe(100 * miss_cnt / n_rows, 4L)
                    n_unique <- as.integer(length(unique(xf)))
                    if (n_valid > 0L) {
                        mu <- mean(xf)
                        s <- if (n_valid >= 2L) stats::sd(xf) else NA_real_
                        qs <- unname(stats::quantile(xf, probs = c(0, 0.25, 0.5, 0.75, 1), names = FALSE, type = 7))
                        skew_val <- if (n_valid >= 3L && is.finite(s) && s > 0) {
                            dx <- xf - mu
                            m2 <- mean(dx^2)
                            m3 <- mean(dx^3)
                            if (is.finite(m2) && m2 > 0) {
                                (sqrt(n_valid * (n_valid - 1)) / (n_valid - 2)) * (m3 / (m2^1.5))
                            } else {
                                NA_real_
                            }
                        } else {
                            NA_real_
                        }
                        col_items[[i]] <- list(
                            name = cn,
                            type = "numeric",
                            n_valid = n_valid,
                            missing_count = miss_cnt,
                            missing_pct = miss_pct,
                            n_unique = n_unique,
                            mean = num_safe(mu, 5L),
                            sd = num_safe(s, 5L),
                            median = num_safe(qs[3L], 5L),
                            iqr = num_safe(qs[4L] - qs[2L], 5L),
                            min = num_safe(qs[1L], 5L),
                            max = num_safe(qs[5L], 5L),
                            skewness = num_safe(skew_val, 5L),
                            zero_variance = isTRUE(n_valid < 2L || !is.finite(s) || s == 0)
                        )
                    } else {
                        col_items[[i]] <- list(
                            name = cn,
                            type = "numeric",
                            n_valid = 0L,
                            missing_count = miss_cnt,
                            missing_pct = miss_pct,
                            n_unique = 0L,
                            mean = NULL,
                            sd = NULL,
                            median = NULL,
                            iqr = NULL,
                            min = NULL,
                            max = NULL,
                            skewness = NULL,
                            zero_variance = TRUE
                        )
                    }
                } else {
                    vc <- trimws(as.character(col_v))
                    vv <- vc[!is.na(vc) & nzchar(vc)]
                    n_valid <- as.integer(length(vv))
                    miss_cnt <- as.integer(n_rows - n_valid)
                    miss_pct <- num_safe(100 * miss_cnt / n_rows, 4L)
                    if (n_valid > 0L) {
                        tab <- sort(table(vv), decreasing = TRUE)
                        n_unique <- as.integer(length(tab))
                        k_top <- min(10L, n_unique)
                        lvl_names <- names(tab)
                        top_lvls <- vector("list", k_top)
                        for (li in seq_len(k_top)) {
                            cnt_l <- as.integer(tab[[li]])
                            top_lvls[[li]] <- list(
                                value = truncate_str(lvl_names[li], 60L),
                                count = cnt_l,
                                pct = num_safe(100 * cnt_l / n_valid, 4L)
                            )
                        }
                    } else {
                        n_unique <- 0L
                        top_lvls <- list()
                    }
                    col_items[[i]] <- list(
                        name = cn,
                        type = "categorical",
                        n_valid = n_valid,
                        missing_count = miss_cnt,
                        missing_pct = miss_pct,
                        n_unique = n_unique,
                        top_levels = top_lvls
                    )
                }
            }

            result <- list(
                rows = n_rows,
                cols = n_cols,
                numeric_cols_total = numeric_cols_total,
                categorical_cols_total = categorical_cols_total,
                total_missing_cells = if (total_missing_cells <= .Machine$integer.max) as.integer(total_missing_cells) else total_missing_cells,
                total_missing_pct = num_safe(total_missing_pct, 4L),
                duplicate_rows = duplicate_rows,
                columns_returned = as.integer(length(col_items)),
                columns_truncated = isTRUE(columns_truncated),
                columns = col_items
            )

        } else if (identical(action, "correlations")) {
            if (length(raw_req_cols) > 0L) {
                if (length(resolved_req_cols) == 0L) {
                    return(list(status = 400L, body = list(success = FALSE, message = "None of the requested columns were found in the dataset.")))
                }
                cand_cols <- resolved_req_cols
            } else {
                cand_cols <- all_cols
            }
            num_cols <- cand_cols[vapply(cand_cols, function(cn) is_numeric_col(dataset[[cn]]), logical(1))]
            if (nrow(dataset) < 3L || length(num_cols) < 2L) {
                return(list(status = 400L, body = list(success = FALSE, message = "Correlations require at least 3 rows and 2 numeric columns.")))
            }

            num_list <- lapply(num_cols, function(cn) {
                v <- suppressWarnings(as.numeric(dataset[[cn]]))
                v[!is.finite(v)] <- NA_real_
                v
            })
            vars_vec <- vapply(num_list, function(v) {
                fv <- v[!is.na(v)]
                if (length(fv) < 3L) return(NA_real_)
                stats::var(fv)
            }, numeric(1))
            keep_idx <- which(is.finite(vars_vec) & vars_vec > 0)
            if (length(keep_idx) < 2L) {
                return(list(status = 400L, body = list(success = FALSE, message = "Fewer than 2 non-constant numeric columns with at least 3 observations are available.")))
            }

            variance_filtered_from <- NULL
            variance_filter_note <- NULL
            if (length(keep_idx) > 150L) {
                variance_filtered_from <- as.integer(length(keep_idx))
                top_var_ord <- order(vars_vec[keep_idx], decreasing = TRUE)[seq_len(150L)]
                keep_idx <- keep_idx[top_var_ord]
                variance_filter_note <- sprintf("Filtered from %d non-constant numeric columns to the top 150 by variance.", variance_filtered_from)
            }

            kept_cols <- num_cols[keep_idx]
            mat <- do.call(cbind, num_list[keep_idx])
            colnames(mat) <- kept_cols

            r_mat <- suppressWarnings(stats::cor(mat, use = "pairwise.complete.obs", method = req_params$method))
            ok_mat <- matrix(as.double(!is.na(mat)), nrow = nrow(mat), ncol = ncol(mat))
            n_mat <- crossprod(ok_mat)

            ut <- which(upper.tri(r_mat), arr.ind = TRUE)
            r_vals <- as.numeric(r_mat[ut])
            n_vals <- as.integer(round(n_mat[ut]))
            valid_pairs <- which(is.finite(r_vals) & n_vals >= 3L)

            if (length(valid_pairs) == 0L) {
                pairs_list <- list()
                total_pairs_tested <- 0L
                hc_085 <- 0L
                hc_070 <- 0L
            } else {
                ut <- ut[valid_pairs, , drop = FALSE]
                r_vals <- pmin(1, pmax(-1, r_vals[valid_pairs]))
                n_vals <- n_vals[valid_pairs]
                total_pairs_tested <- as.integer(length(r_vals))
                abs_r <- abs(r_vals)
                hc_085 <- as.integer(sum(abs_r >= 0.85))
                hc_070 <- as.integer(sum(abs_r >= 0.70))

                # Two-sided analytic t-statistic p-values across all tested pairs for accurate BH-FDR
                p_vals <- numeric(total_pairs_tested)
                interior <- abs_r < 1
                if (any(interior)) {
                    df_v <- n_vals[interior] - 2
                    t_v <- abs_r[interior] * sqrt(df_v / pmax(.Machine$double.eps, 1 - r_vals[interior]^2))
                    p_vals[interior] <- 2 * stats::pt(t_v, df = df_v, lower.tail = FALSE)
                }
                q_vals <- stats::p.adjust(p_vals, method = "BH")

                ord <- order(-abs_r, p_vals)
                k_top <- min(req_params$top_n, total_pairs_tested)
                pairs_list <- vector("list", k_top)
                for (i in seq_len(k_top)) {
                    idx <- ord[i]
                    pairs_list[[i]] <- list(
                        feature_a = as.character(kept_cols[ut[idx, 1L]]),
                        feature_b = as.character(kept_cols[ut[idx, 2L]]),
                        r = num_safe(r_vals[idx], 5L),
                        n_complete = as.integer(n_vals[idx]),
                        p_value = pval_safe(p_vals[idx]),
                        fdr_q = pval_safe(q_vals[idx])
                    )
                }
            }

            result <- list(
                method = req_params$method,
                rows = as.integer(nrow(mat)),
                features_tested = as.integer(ncol(mat)),
                variance_filtered_from = variance_filtered_from,
                variance_filter_note = variance_filter_note,
                total_pairs_tested = total_pairs_tested,
                high_collinearity_085 = hc_085,
                high_collinearity_070 = hc_070,
                pairs_returned = as.integer(length(pairs_list)),
                pairs = pairs_list
            )

        } else if (identical(action, "group_diff")) {
            m_grp <- resolve_col_names(req_params$group_column, all_cols, remap_lookup)
            if (length(m_grp) == 0L) {
                return(list(status = 400L, body = list(success = FALSE, message = "Specified group_column was not found in the dataset.")))
            }
            grp_col <- m_grp[1L]

            grp_raw_vec <- trimws(as.character(dataset[[grp_col]]))
            valid_rows <- which(!is.na(grp_raw_vec) & nzchar(grp_raw_vec))
            grp_vals <- grp_raw_vec[valid_rows]
            grp_tab <- table(grp_vals)
            n_grps <- length(grp_tab)
            if (n_grps < 2L || n_grps > 12L || sum(grp_tab >= 2L) < 2L) {
                return(list(
                    status = 400L,
                    body = list(
                        success = FALSE,
                        message = sprintf("group_column '%s' must have 2 to 12 non-empty distinct groups with at least 2 samples in at least 2 groups (found %d).", truncate_str(grp_col, 60L), n_grps)
                    )
                ))
            }

            grp_levels <- names(grp_tab)
            groups_summary <- vector("list", n_grps)
            for (gi in seq_len(n_grps)) {
                lv <- grp_levels[gi]
                groups_summary[[gi]] <- list(
                    group = truncate_str(lv, 60L),
                    n = as.integer(grp_tab[[gi]])
                )
            }

            if (length(raw_req_cols) > 0L) {
                cand_cols <- setdiff(resolved_req_cols, grp_col)
                if (length(cand_cols) == 0L) {
                    return(list(status = 400L, body = list(success = FALSE, message = "None of the requested feature columns were found in the dataset.")))
                }
            } else {
                cand_cols <- setdiff(all_cols, grp_col)
            }

            num_cols <- cand_cols[vapply(cand_cols, function(cn) is_numeric_col(dataset[[cn]]), logical(1))]
            if (length(num_cols) == 0L) {
                return(list(status = 400L, body = list(success = FALSE, message = "No numeric feature columns are available for group differential testing.")))
            }

            num_list <- lapply(num_cols, function(cn) {
                v <- suppressWarnings(as.numeric(dataset[[cn]][valid_rows]))
                v[!is.finite(v)] <- NA_real_
                v
            })
            vars_vec <- vapply(num_list, function(v) {
                fv <- v[!is.na(v)]
                if (length(fv) < 4L) return(NA_real_)
                stats::var(fv)
            }, numeric(1))
            keep_idx <- which(is.finite(vars_vec) & vars_vec > 0)
            if (length(keep_idx) == 0L) {
                return(list(status = 400L, body = list(success = FALSE, message = "No non-constant numeric feature columns with sufficient observations are available.")))
            }

            variance_filtered_from <- NULL
            variance_filter_note <- NULL
            if (length(keep_idx) > 500L) {
                variance_filtered_from <- as.integer(length(keep_idx))
                top_var_ord <- order(vars_vec[keep_idx], decreasing = TRUE)[seq_len(500L)]
                keep_idx <- keep_idx[top_var_ord]
                variance_filter_note <- sprintf("Filtered from %d non-constant numeric features to the top 500 by variance.", variance_filtered_from)
            }

            is_two_group <- (n_grps == 2L)
            test_used <- if (is_two_group) "wilcoxon_rank_sum" else "kruskal_wallis"
            effect_metric <- if (is_two_group) "rank_biserial_r" else "epsilon_squared"
            lfc_direction <- if (is_two_group) {
                paste0(truncate_str(grp_levels[1L], 60L), " / ", truncate_str(grp_levels[2L], 60L))
            } else {
                NULL
            }

            n_cand <- length(keep_idx)
            tested_orig_pos <- integer(n_cand)
            stat_vals <- numeric(n_cand)
            p_vals <- numeric(n_cand)
            eff_vals <- numeric(n_cand)
            lfc_vals <- rep(NA_real_, n_cand)
            n_tested <- 0L

            g1_mask <- if (is_two_group) (grp_vals == grp_levels[1L]) else NULL
            g2_mask <- if (is_two_group) (grp_vals == grp_levels[2L]) else NULL

            for (ci in seq_len(n_cand)) {
                ki <- keep_idx[ci]
                v <- num_list[[ki]]
                if (is_two_group) {
                    x1 <- v[g1_mask & !is.na(v)]
                    x2 <- v[g2_mask & !is.na(v)]
                    if (length(x1) < 2L || length(x2) < 2L) next
                    wt <- suppressWarnings(tryCatch(stats::wilcox.test(x1, x2, exact = FALSE), error = function(e) NULL))
                    if (is.null(wt)) next
                    pv <- as.numeric(wt$p.value)[1L]
                    sv <- as.numeric(wt$statistic)[1L]
                    if (!is.finite(pv) || !is.finite(sv)) next
                    n_tested <- n_tested + 1L
                    tested_orig_pos[n_tested] <- ki
                    stat_vals[n_tested] <- sv
                    p_vals[n_tested] <- pv
                    eff_vals[n_tested] <- 1 - (2 * sv) / (as.numeric(length(x1)) * as.numeric(length(x2)))
                    med1 <- stats::median(x1)
                    med2 <- stats::median(x2)
                    if (is.finite(med1) && is.finite(med2) && med1 > 0 && med2 > 0) {
                        lfc_vals[n_tested] <- log2(med1 / med2)
                    }
                } else {
                    ok_m <- !is.na(v)
                    v_ok <- v[ok_m]
                    g_ok <- grp_vals[ok_m]
                    ptab <- table(g_ok)
                    if (length(ptab) < 2L || sum(ptab >= 2L) < 2L) next
                    gf <- factor(g_ok)
                    kt <- suppressWarnings(tryCatch(stats::kruskal.test(v_ok ~ gf), error = function(e) NULL))
                    if (is.null(kt)) next
                    pv <- as.numeric(kt$p.value)[1L]
                    sv <- as.numeric(kt$statistic)[1L]
                    if (!is.finite(pv) || !is.finite(sv)) next
                    n_ok <- length(v_ok)
                    k_ok <- nlevels(gf)
                    n_tested <- n_tested + 1L
                    tested_orig_pos[n_tested] <- ki
                    stat_vals[n_tested] <- sv
                    p_vals[n_tested] <- pv
                    eff_vals[n_tested] <- if (n_ok > k_ok) max(0, (sv - k_ok + 1) / (n_ok - k_ok)) else NA_real_
                }
            }

            if (n_tested == 0L) {
                return(list(status = 400L, body = list(success = FALSE, message = "No numeric features had sufficient non-missing observations across groups to test.")))
            }

            tested_orig_pos <- tested_orig_pos[seq_len(n_tested)]
            stat_vals <- stat_vals[seq_len(n_tested)]
            p_vals <- p_vals[seq_len(n_tested)]
            eff_vals <- eff_vals[seq_len(n_tested)]
            lfc_vals <- lfc_vals[seq_len(n_tested)]
            q_vals <- stats::p.adjust(p_vals, method = "BH")

            ord <- order(p_vals, -ifelse(is.finite(eff_vals), abs(eff_vals), -Inf))
            k_top <- min(req_params$top_n, n_tested)
            feat_items <- vector("list", k_top)

            for (i in seq_len(k_top)) {
                idx <- ord[i]
                ki <- tested_orig_pos[idx]
                v <- num_list[[ki]]
                g_stats <- vector("list", n_grps)
                for (gi in seq_len(n_grps)) {
                    lv <- grp_levels[gi]
                    xg <- v[grp_vals == lv & !is.na(v)]
                    g_stats[[gi]] <- list(
                        group = truncate_str(lv, 60L),
                        n = as.integer(length(xg)),
                        median = if (length(xg) > 0L) num_safe(stats::median(xg), 5L) else NULL,
                        iqr = if (length(xg) > 0L) num_safe(stats::IQR(xg), 5L) else NULL
                    )
                }
                entry <- list(
                    feature = as.character(num_cols[ki]),
                    statistic = num_safe(stat_vals[idx], 4L),
                    p_value = pval_safe(p_vals[idx]),
                    fdr_q = pval_safe(q_vals[idx]),
                    effect_size = num_safe(eff_vals[idx], 5L),
                    effect_metric = effect_metric
                )
                if (is_two_group) {
                    entry$log2_fold_change <- num_safe(lfc_vals[idx], 5L)
                }
                entry$group_stats <- g_stats
                feat_items[[i]] <- entry
            }

            result <- list(
                group_column = grp_col,
                rows_used = as.integer(length(valid_rows)),
                rows_dropped_missing_group = as.integer(nrow(dataset) - length(valid_rows)),
                test_used = test_used,
                effect_metric = effect_metric,
                log2_fold_change_direction = lfc_direction,
                groups = groups_summary,
                variance_filtered_from = variance_filtered_from,
                variance_filter_note = variance_filter_note,
                features_tested = as.integer(n_tested),
                significant_fdr_005 = as.integer(sum(is.finite(q_vals) & q_vals < 0.05)),
                features_returned = as.integer(length(feat_items)),
                features = feat_items
            )

        } else if (identical(action, "batch_variance")) {
            raw_factor_cols <- parse_char_vec(get_bv_param("factor_columns"))
            resolved_factors <- utils::head(resolve_col_names(raw_factor_cols, all_cols, remap_lookup), 8L)
            if (length(resolved_factors) == 0L) {
                return(list(status = 400L, body = list(success = FALSE, message = "None of the requested factor_columns were found in the dataset.")))
            }
            missing_factors <- raw_factor_cols[!(raw_factor_cols %in% all_cols) & !(raw_factor_cols %in% names(remap_lookup))]

            batch_col_resolved <- NULL
            if (!is.null(req_params$batch_column)) {
                m_batch <- resolve_col_names(req_params$batch_column, all_cols, remap_lookup)
                if (length(m_batch) == 0L) {
                    return(list(status = 400L, body = list(success = FALSE, message = "Specified batch_column was not found in the dataset.")))
                }
                batch_col_resolved <- m_batch[1L]
            }

            outcome_col_resolved <- NULL
            if (!is.null(req_params$outcome_column)) {
                m_outcome <- resolve_col_names(req_params$outcome_column, all_cols, remap_lookup)
                if (length(m_outcome) == 0L) {
                    return(list(status = 400L, body = list(success = FALSE, message = "Specified outcome_column was not found in the dataset.")))
                }
                outcome_col_resolved <- m_outcome[1L]
            }

            raw_feat_cols <- parse_char_vec(get_bv_param("feature_columns"))
            feat_cols_resolved <- NULL
            if (length(raw_feat_cols) > 0L) {
                resolved_feats <- setdiff(
                    resolve_col_names(raw_feat_cols, all_cols, remap_lookup),
                    unique(c(resolved_factors, batch_col_resolved, outcome_col_resolved))
                )
                if (length(resolved_feats) == 0L) {
                    return(list(status = 400L, body = list(success = FALSE, message = "None of the requested feature_columns were found in the dataset.")))
                }
                feat_cols_resolved <- resolved_feats
            }

            if (!exists("pandora_compute_batch_variance", mode = "function")) {
                plots_srv <- if (exists("SERVER_NAME", inherits = TRUE)) {
                    srv_val <- parse_scalar_str(base::get("SERVER_NAME", inherits = TRUE))
                    if (!is.null(srv_val) && dir.exists(file.path("server", srv_val, "editing", "batch"))) srv_val else "plots"
                } else {
                    "plots"
                }
                batch_fn_path <- file.path("server", plots_srv, "editing", "batch", "functions", "index.R")
                if (!file.exists(batch_fn_path)) {
                    batch_fn_path <- "server/plots/editing/batch/functions/index.R"
                }
                if (!file.exists(batch_fn_path)) {
                    return(list(status = 500L, body = list(success = FALSE, message = "Batch variance module is not available on the analytics server.")))
                }
                source(batch_fn_path, local = FALSE)
            }
            if (!exists("pandora_compute_batch_variance", mode = "function")) {
                return(list(status = 500L, body = list(success = FALSE, message = "Batch variance helper pandora_compute_batch_variance is unavailable.")))
            }

            bv_call_args <- list(
                raw_df = dataset,
                factor_cols = resolved_factors,
                batch_col = batch_col_resolved,
                outcome_col = outcome_col_resolved,
                feature_cols = feat_cols_resolved,
                pre_process = character(0),
                preview_method = "eb_combat",
                permutations = as.integer(req_params$permutations),
                include_preview = FALSE,
                max_preview_pts = 0L,
                max_permanova_n = 500L,
                seed = 1337L
            )
            bv_formals <- tryCatch(names(formals(pandora_compute_batch_variance)), error = function(e) NULL)
            if (!is.null(bv_formals) && !("..." %in% bv_formals)) {
                bv_call_args <- bv_call_args[intersect(names(bv_call_args), bv_formals)]
            }
            bv_raw <- do.call(pandora_compute_batch_variance, bv_call_args)
            if (!is.list(bv_raw)) {
                return(list(status = 422L, body = list(success = FALSE, message = "Batch variance analysis returned an invalid payload.")))
            }
            if (isFALSE(bv_raw$success) && !is.null(bv_raw$message)) {
                return(list(status = 422L, body = list(success = FALSE, message = sanitize_err_msg(bv_raw$message))))
            }

            drop_heavy_re <- "^(dist|dist_?matrix|distance_?matrix|perm_?stats|f_?perms|permutations_?matrix|preview|pca_?scores|scores|rotation|loadings|adjusted_?matrix|raw_?matrix|matrix|contingency|table_?matrix|svg|png|plot|plots)$"
            pval_key_re <- "(^|_)(p|pval|p_val|p_value|pvalue|fdr|q|qval|q_value|padj|p_adj)$|^pr\\(>f\\)$"

            format_bv_scalar <- function(val, key_name = "") {
                if (is.null(val) || length(val) == 0L) return(NULL)
                v <- val[[1L]]
                if (is.logical(v)) return(if (is.na(v)) NULL else isTRUE(v))
                if (is.numeric(v) || inherits(v, "integer64")) {
                    if (nzchar(key_name) && grepl(pval_key_re, tolower(key_name), perl = TRUE)) {
                        return(pval_safe(v))
                    }
                    return(num_safe(v, 5L))
                }
                s <- as.character(v)
                if (is.na(s)) return(NULL)
                truncate_str(s, 140L)
            }

            compact_bv_obj <- function(obj, max_rows = 24L, depth = 0L, key_name = "") {
                if (is.null(obj) || depth > 4L) return(NULL)
                if (inherits(obj, c("dist", "matrix", "array", "function", "environment", "formula", "lm", "prcomp"))) {
                    return(NULL)
                }
                if (is.data.frame(obj)) {
                    nr <- min(nrow(obj), as.integer(max_rows))
                    if (nr <= 0L) return(list())
                    cnames <- names(obj)
                    rnames <- rownames(obj)
                    add_term <- !is.null(rnames) &&
                        length(rnames) >= nr &&
                        !any(tolower(cnames) %in% c("term", "factor", "source", "effect", "name")) &&
                        !identical(rnames[seq_len(nr)], as.character(seq_len(nr)))
                    rows_out <- vector("list", nr)
                    for (ri in seq_len(nr)) {
                        row_item <- list()
                        if (add_term) {
                            row_item$term <- truncate_str(rnames[ri], 80L)
                        }
                        for (cn in cnames) {
                            if (grepl(drop_heavy_re, cn, ignore.case = TRUE, perl = TRUE)) next
                            col_v <- obj[[cn]]
                            if (is.matrix(col_v) || is.list(col_v)) next
                            row_item[[cn]] <- format_bv_scalar(col_v[ri], cn)
                        }
                        rows_out[[ri]] <- row_item
                    }
                    return(rows_out)
                }
                if (is.atomic(obj)) {
                    nms <- names(obj)
                    if (!is.null(nms) && length(nms) == length(obj)) {
                        k_take <- min(length(obj), as.integer(max_rows))
                        out_map <- list()
                        for (ii in seq_len(k_take)) {
                            kn <- as.character(nms[ii])
                            if (!nzchar(kn) || grepl(drop_heavy_re, kn, ignore.case = TRUE, perl = TRUE)) next
                            out_map[[kn]] <- format_bv_scalar(obj[ii], kn)
                        }
                        return(out_map)
                    }
                    if (length(obj) == 0L) return(list())
                    if (length(obj) == 1L) return(format_bv_scalar(obj, key_name))
                    k_take <- min(length(obj), as.integer(max_rows))
                    vals <- obj[seq_len(k_take)]
                    if (is.numeric(vals)) {
                        return(I(num_safe(vals, 5L)))
                    }
                    if (is.logical(vals)) {
                        return(I(as.logical(vals)))
                    }
                    return(I(vapply(vals, function(x) truncate_str(x, 120L), character(1))))
                }
                if (is.list(obj)) {
                    nms <- names(obj)
                    if (is.null(nms)) {
                        k_take <- min(length(obj), as.integer(max_rows))
                        if (k_take <= 0L) return(list())
                        out_seq <- vector("list", k_take)
                        for (ii in seq_len(k_take)) {
                            out_seq[[ii]] <- compact_bv_obj(obj[[ii]], max_rows = max_rows, depth = depth + 1L)
                        }
                        return(out_seq)
                    }
                    out_named <- list()
                    for (kn in nms) {
                        if (!nzchar(kn) || grepl(drop_heavy_re, kn, ignore.case = TRUE, perl = TRUE)) next
                        val_c <- compact_bv_obj(obj[[kn]], max_rows = max_rows, depth = depth + 1L, key_name = kn)
                        if (!is.null(val_c)) {
                            out_named[[kn]] <- val_c
                        }
                    }
                    return(out_named)
                }
                NULL
            }

            compact_confounding_pairs <- function(pairs_obj, max_rows = 20L) {
                if (is.null(pairs_obj)) return(list())
                stat_keys <- c("cramersV", "cramers_v", "cramerV", "v", "etaSquared", "eta_squared", "r2", "association", "effectSize")
                if (is.data.frame(pairs_obj) && nrow(pairs_obj) > max_rows) {
                    hit <- intersect(stat_keys, names(pairs_obj))
                    if (length(hit) >= 1L) {
                        sc <- suppressWarnings(abs(as.numeric(pairs_obj[[hit[1L]]])))
                        pairs_obj <- pairs_obj[order(ifelse(is.finite(sc), sc, -Inf), decreasing = TRUE), , drop = FALSE]
                    }
                } else if (is.list(pairs_obj) && is.null(names(pairs_obj)) && length(pairs_obj) > max_rows) {
                    sc <- vapply(pairs_obj, function(item) {
                        if (!is.list(item)) return(-Inf)
                        for (sk in stat_keys) {
                            if (!is.null(item[[sk]])) {
                                nv <- suppressWarnings(abs(as.numeric(item[[sk]])[1L]))
                                if (is.finite(nv)) return(nv)
                            }
                        }
                        -Inf
                    }, numeric(1))
                    pairs_obj <- pairs_obj[order(sc, decreasing = TRUE)]
                }
                compact_bv_obj(pairs_obj, max_rows = max_rows, depth = 0L)
            }

            bv_int_field <- function(src, keys, extra_parents = character(0)) {
                containers <- list(src)
                if (is.list(src$summary)) containers[[length(containers) + 1L]] <- src$summary
                if (is.list(src$meta)) containers[[length(containers) + 1L]] <- src$meta
                for (ep in extra_parents) {
                    if (is.list(src[[ep]])) {
                        containers[[length(containers) + 1L]] <- src[[ep]]
                    }
                }
                for (box in containers) {
                    for (key in keys) {
                        cand <- box[[key]]
                        if (!is.null(cand) && length(cand) >= 1L && is.numeric(cand[1L]) && is.finite(cand[1L])) {
                            return(as.integer(round(as.numeric(cand[1L]))))
                        }
                    }
                }
                NULL
            }

            bv_warnings <- character(0)
            if (!is.null(bv_raw$warnings) && length(bv_raw$warnings) > 0L) {
                raw_w <- suppressWarnings(as.character(unlist(bv_raw$warnings, use.names = FALSE)))
                raw_w <- trimws(raw_w[!is.na(raw_w) & nzchar(trimws(raw_w))])
                bv_warnings <- c(bv_warnings, vapply(raw_w, function(w) truncate_str(sanitize_err_msg(w), 180L), character(1)))
            }
            if (!is.null(bv_raw$permanovaError) && length(bv_raw$permanovaError) >= 1L && !is.na(bv_raw$permanovaError[1L]) && nzchar(trimws(as.character(bv_raw$permanovaError[1L])))) {
                bv_warnings <- c(bv_warnings, paste0("PERMANOVA: ", truncate_str(sanitize_err_msg(bv_raw$permanovaError[1L]), 160L)))
            }
            if (length(missing_factors) > 0L) {
                bv_warnings <- c(bv_warnings, sprintf(
                    "Ignored unrecognized factor_columns: %s.",
                    paste(vapply(utils::head(missing_factors, 8L), function(x) truncate_str(x, 40L), character(1)), collapse = ", ")
                ))
            }

            pvca_src <- if (!is.null(bv_raw$pvcaBefore)) bv_raw$pvcaBefore else bv_raw$pvca
            severe_raw <- bv_raw$severeConfounding
            severe_out <- if (is.logical(severe_raw) && length(severe_raw) == 1L && !is.na(severe_raw)) {
                isTRUE(severe_raw)
            } else {
                compact_confounding_pairs(severe_raw, max_rows = 20L)
            }

            result <- list(
                factor_columns = I(as.character(resolved_factors)),
                batch_column = batch_col_resolved,
                outcome_column = outcome_col_resolved,
                permutations = as.integer(req_params$permutations),
                pvca = compact_bv_obj(pvca_src, max_rows = 24L),
                permanova = compact_bv_obj(bv_raw$permanova, max_rows = 24L),
                confoundingPairs = compact_confounding_pairs(bv_raw$confoundingPairs, max_rows = 20L),
                severeConfounding = severe_out,
                batchOutcomeConfounded = isTRUE(bv_raw$batchOutcomeConfounded),
                nSamples = bv_int_field(bv_raw, c("nSamples", "completeRows", "nCompleteRows", "totalRows"), extra_parents = c("pvcaBefore", "pvca")),
                nFeatures = bv_int_field(bv_raw, c("nFeatures", "featuresUsed", "featuresTotal")),
                nPcsRetained = bv_int_field(bv_raw, c("nPcsRetained", "pcsRetained"), extra_parents = c("pvcaBefore", "pvca")),
                warnings = I(as.character(utils::head(unique(bv_warnings), 15L)))
            )
        }

        tryCatch(
            safe_atomic_save_rds(
                list(
                    cached_at = as.numeric(Sys.time()),
                    uid = req_uid,
                    file_id = file_id,
                    action = action,
                    data = result
                ),
                cache_path
            ),
            error = function(e) NULL
        )

        list(
            status = 200L,
            body = list(
                success = TRUE,
                action = action,
                file_id = file_id,
                cached = FALSE,
                data = result
            )
        )
    })(), error = function(e) {
        base::setTimeLimit(elapsed = Inf, transient = TRUE)
        raw_msg <- conditionMessage(e)
        is_timeout <- grepl("time limit", raw_msg, ignore.case = TRUE)
        list(
            status = if (is_timeout) 504L else 422L,
            body = list(success = FALSE, message = sanitize_err_msg(raw_msg))
        )
    })

    res$status <- as.integer(exec_outcome$status)
    return(exec_outcome$body)
}
