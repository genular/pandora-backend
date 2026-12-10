#* Export lasso/interactive cohort selection as subset or annotated CSV
#' @post /plots/editing/cohort/export-csv
pandora$handle$plots$editing$cohort$exportCsv <- expression(
    function(req, res, ...) {
        args <- as.list(match.call())

        cache_dir <- if (exists("resolve_plots_cache_dir", mode = "function")) {
            resolve_plots_cache_dir()
        } else if (exists("get_plots_cache_dir", mode = "function")) {
            get_plots_cache_dir()
        } else {
            tempdir(check = TRUE)
        }
        if (!dir.exists(cache_dir)) {
            dir.create(cache_dir, recursive = TRUE, showWarnings = FALSE, mode = "0770")
        }

        atomic_write_cohort_csv <- function(df, path) {
            if (exists("pandora_neutralize_csv_df", mode = "function")) {
                df <- pandora_neutralize_csv_df(df)
            }
            if (exists("atomicWriteCSV", mode = "function")) {
                return(atomicWriteCSV(df, path))
            }
            dir.create(dirname(path), recursive = TRUE, showWarnings = FALSE, mode = "0770")
            tmp_f <- paste0(path, ".tmp.", Sys.getpid(), ".", as.integer(stats::runif(1, 1e5, 9e5)))
            on.exit(if (file.exists(tmp_f)) unlink(tmp_f), add = TRUE)
            utils::write.csv(df, file = tmp_f, row.names = FALSE, na = "")
            tryCatch(suppressWarnings(Sys.chmod(tmp_f, mode = "0660", use_umask = FALSE)), error = function(e) NULL)
            if (!file.rename(tmp_f, path)) {
                file.copy(tmp_f, path, overwrite = TRUE)
                unlink(tmp_f)
            }
            tryCatch(suppressWarnings(Sys.chmod(path, mode = "0660", use_umask = FALSE)), error = function(e) NULL)
            invisible(path)
        }

        parse_int_vec <- function(val) {
            if (is.null(val) || length(val) == 0L) return(integer(0))
            if (is.character(val) && length(val) == 1L && grepl("^\\s*\\[", val)) {
                val <- tryCatch(jsonlite::fromJSON(val, simplifyVector = TRUE), error = function(e) integer(0))
            }
            out <- suppressWarnings(as.integer(unlist(val)))
            out[!is.na(out)]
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

        # Verify caller authentication context (fail closed)
        req_uid <- suppressWarnings(as.integer(if (!is.null(req$uid)) req$uid else NA)[1])
        if (is.na(req_uid) || req_uid <= 0L) {
            res$status <- 401L
            return(list(success = FALSE, message = "Authentication required."))
        }

        # Validate selectedFileID
        selectedFileID <- suppressWarnings(as.integer(unlist(payload$selectedFileID))[1])
        if (is.na(selectedFileID) || selectedFileID <= 0L) {
            res$status <- 400L
            return(list(success = FALSE, message = "A valid positive selectedFileID is required."))
        }

        # Validate exportMode
        exportMode <- if (!is.null(payload$exportMode) && length(payload$exportMode) >= 1L && !is.na(payload$exportMode[1]) && nzchar(trimws(as.character(payload$exportMode[1])))) {
            tolower(trimws(as.character(payload$exportMode[1])))
        } else {
            "subset"
        }
        if (!(exportMode %in% c("subset", "annotated", "dual"))) {
            res$status <- 400L
            return(list(success = FALSE, message = "exportMode must be 'subset', 'annotated', or 'dual'."))
        }

        # Parse and validate rowIndices
        raw_row_indices <- unique(parse_int_vec(payload$rowIndices))
        if (length(raw_row_indices) == 0L) {
            res$status <- 400L
            return(list(success = FALSE, message = "rowIndices must contain at least 1 positive 1-based row index."))
        }
        raw_secondary_indices <- unique(parse_int_vec(payload$secondaryRowIndices))
        raw_all_indices <- unique(parse_int_vec(payload$allRowIndices))

        # Sanitize annotationColumn and class labels
        ann_col <- if (!is.null(payload$annotationColumn) && length(payload$annotationColumn) >= 1L && !is.na(payload$annotationColumn[1])) {
            trimws(as.character(payload$annotationColumn[1]))
        } else {
            "lasso_cohort"
        }
        ann_col <- gsub("[^A-Za-z0-9_.-]", "_", ann_col)
        ann_col <- gsub("^_+|_+$", "", ann_col)
        if (!nzchar(ann_col)) ann_col <- "lasso_cohort"
        if (nchar(ann_col, type = "chars") > 64L) ann_col <- substr(ann_col, 1L, 64L)

        selected_label <- if (!is.null(payload$selectedLabel) && length(payload$selectedLabel) >= 1L && !is.na(payload$selectedLabel[1]) && nzchar(trimws(as.character(payload$selectedLabel[1])))) {
            trimws(as.character(payload$selectedLabel[1]))
        } else {
            "Selected"
        }
        other_label <- if (!is.null(payload$otherLabel) && length(payload$otherLabel) >= 1L && !is.na(payload$otherLabel[1]) && nzchar(trimws(as.character(payload$otherLabel[1])))) {
            trimws(as.character(payload$otherLabel[1]))
        } else {
            "Other"
        }
        if (nchar(selected_label, type = "chars") > 64L) selected_label <- substr(selected_label, 1L, 64L)
        if (nchar(other_label, type = "chars") > 64L) other_label <- substr(other_label, 1L, 64L)

        if (exportMode %in% c("annotated", "dual") && identical(selected_label, other_label)) {
            res$status <- 400L
            return(list(success = FALSE, message = "selectedLabel and otherLabel must be distinct for annotated or dual export."))
        }

        # Enforce fail-closed ownership check against req$uid
        if (!pandora_assert_owns_files(req, res, selectedFileID)) {
            return(list(success = FALSE, message = "Forbidden: you do not have access to the selected dataset."))
        }
        selectedFileDetails <- tryCatch(db.apps.getFileDetails(selectedFileID), error = function(e) NULL)
        if (is.null(selectedFileDetails) || !is.data.frame(selectedFileDetails) || nrow(selectedFileDetails) == 0L) {
            res$status <- 404L
            return(list(success = FALSE, message = "Selected dataset file was not found."))
        }
        file_uid <- if ("uid" %in% names(selectedFileDetails)) suppressWarnings(as.integer(selectedFileDetails$uid[1])) else NA_integer_
        if (is.na(file_uid) || file_uid != req_uid) {
            res$status <- 403L
            return(list(success = FALSE, message = "Forbidden: you do not have access to the selected dataset."))
        }

        selectedFilePath <- downloadDataset(selectedFileDetails[1, ]$file_path)
        if (isFALSE(selectedFilePath) || is.na(selectedFilePath) || !file.exists(selectedFilePath)) {
            res$status <- 404L
            return(list(success = FALSE, message = "Cannot locate dataset file in storage."))
        }

        dataset <- tryCatch(
            loadDataFromFileSystem(selectedFilePath, header = TRUE, sep = ",", stringsAsFactors = FALSE, data.table = FALSE, retype = FALSE),
            error = function(e) NULL
        )
        if (is.null(dataset) || !is.data.frame(dataset) || nrow(dataset) == 0L) {
            res$status <- 422L
            return(list(success = FALSE, message = "Failed to load non-empty dataset CSV."))
        }

        # Map column names from fileHeader$remapped -> fileHeader$original (preserving unique non-empty names)
        if ("details" %in% names(selectedFileDetails) &&
            !is.na(selectedFileDetails[1, ]$details) &&
            nzchar(as.character(selectedFileDetails[1, ]$details))) {
            fh_raw <- tryCatch(jsonlite::fromJSON(as.character(selectedFileDetails[1, ]$details)), error = function(e) NULL)
            if (!is.null(fh_raw) && !is.null(fh_raw$header) && !is.null(fh_raw$header$formatted)) {
                fh_df <- tryCatch({
                    if (is.data.frame(fh_raw$header$formatted)) {
                        fh_raw$header$formatted
                    } else {
                        plyr::ldply(fh_raw$header$formatted, data.frame)
                    }
                }, error = function(e) NULL)
                if (is.data.frame(fh_df) && all(c("remapped", "original") %in% names(fh_df))) {
                    remap_vec <- as.character(fh_df$remapped)
                    orig_vec <- trimws(as.character(fh_df$original))
                    cur_names <- names(dataset)
                    new_names <- cur_names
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
                    names(dataset) <- new_names
                }
            }
        }

        n_total <- nrow(dataset)
        row_indices <- unique(raw_row_indices[raw_row_indices >= 1L & raw_row_indices <= n_total])
        sec_indices <- integer(0)
        secondary_count <- 0L
        warnings_vec <- character(0)

        if (identical(exportMode, "subset")) {
            if (length(row_indices) < 1L) {
                res$status <- 400L
                return(list(success = FALSE, message = paste0("No valid row indices within dataset range [1, ", n_total, "].")))
            }
            if (length(row_indices) < 2L) {
                warnings_vec <- c(warnings_vec, "Only 1 row was selected; downstream ML analyses generally require at least 2 rows.")
            }
            export_df <- dataset[row_indices, , drop = FALSE]
            final_ann_col <- NULL
        } else if (identical(exportMode, "dual")) {
            # Dual mode: label Cohort A (rowIndices) vs Cohort B (secondaryRowIndices) and subset strictly to their union
            sec_indices <- unique(raw_secondary_indices[raw_secondary_indices >= 1L & raw_secondary_indices <= n_total])
            if (length(raw_all_indices) > 0L) {
                base_rows <- unique(raw_all_indices[raw_all_indices >= 1L & raw_all_indices <= n_total])
                if (length(base_rows) == 0L) {
                    res$status <- 400L
                    return(list(success = FALSE, message = paste0("No valid allRowIndices within dataset range [1, ", n_total, "].")))
                }
                row_indices <- intersect(row_indices, base_rows)
                sec_indices <- intersect(sec_indices, base_rows)
            }

            overlap_n <- as.integer(sum(sec_indices %in% row_indices))
            if (overlap_n > 0L) {
                sec_indices <- setdiff(sec_indices, row_indices)
                warnings_vec <- c(warnings_vec, paste0(
                    overlap_n, " overlapping row(s) in both cohorts were assigned to '",
                    selected_label, "' and removed from '", other_label, "'."
                ))
            }

            if (length(row_indices) < 1L) {
                res$status <- 400L
                return(list(success = FALSE, message = "At least 1 valid Cohort A row index (rowIndices) is required for dual export."))
            }
            if (length(sec_indices) < 1L) {
                res$status <- 400L
                return(list(success = FALSE, message = "At least 1 valid non-overlapping Cohort B row index (secondaryRowIndices) is required for dual export."))
            }

            # Avoid colliding with existing column names by appending _1 (incrementing if needed)
            base_ann <- ann_col
            suffix_i <- 1L
            while (ann_col %in% names(dataset)) {
                ann_col <- paste0(base_ann, "_", suffix_i)
                suffix_i <- suffix_i + 1L
            }
            if (!identical(ann_col, base_ann)) {
                warnings_vec <- c(warnings_vec, paste0("Column '", base_ann, "' already exists; annotation column renamed to '", ann_col, "'."))
            }

            combined_rows <- c(row_indices, sec_indices)
            export_df <- dataset[combined_rows, , drop = FALSE]
            export_df[[ann_col]] <- c(
                rep(selected_label, length(row_indices)),
                rep(other_label, length(sec_indices))
            )
            final_ann_col <- ann_col
            secondary_count <- as.integer(length(sec_indices))
        } else {
            # Annotated mode: label selected rows vs unselected rows across base_rows
            if (length(raw_all_indices) > 0L) {
                base_rows <- unique(raw_all_indices[raw_all_indices >= 1L & raw_all_indices <= n_total])
                if (length(base_rows) == 0L) {
                    res$status <- 400L
                    return(list(success = FALSE, message = paste0("No valid allRowIndices within dataset range [1, ", n_total, "].")))
                }
                row_indices <- intersect(row_indices, base_rows)
            } else {
                base_rows <- seq_len(n_total)
            }

            if (length(row_indices) < 1L) {
                res$status <- 400L
                return(list(success = FALSE, message = "At least 1 valid selected row index is required for annotated export."))
            }
            if (length(row_indices) >= length(base_rows)) {
                res$status <- 400L
                return(list(success = FALSE, message = "All rows are selected. Annotated cohort export requires at least 1 unselected row so downstream ML has 2 classes."))
            }

            # Avoid colliding with existing column names by appending _1 (incrementing if needed)
            base_ann <- ann_col
            suffix_i <- 1L
            while (ann_col %in% names(dataset)) {
                ann_col <- paste0(base_ann, "_", suffix_i)
                suffix_i <- suffix_i + 1L
            }
            if (!identical(ann_col, base_ann)) {
                warnings_vec <- c(warnings_vec, paste0("Column '", base_ann, "' already exists; annotation column renamed to '", ann_col, "'."))
            }

            export_df <- dataset[base_rows, , drop = FALSE]
            export_df[[ann_col]] <- ifelse(base_rows %in% row_indices, selected_label, other_label)
            final_ann_col <- ann_col
        }

        if (ncol(export_df) < 3L) {
            warnings_vec <- c(warnings_vec, "Exported CSV has fewer than 3 columns; Pandora ML workflows typically expect at least 3 columns.")
        }

        objectHash <- pandora_make_scoped_hash(
            list(selectedFileID, row_indices, sec_indices, exportMode, final_ann_col, Sys.time(), Sys.getpid(), pandora_random_hex(12L)),
            uid = req_uid,
            prefix = paste0("cohort_", selectedFileID, "_"),
            hex_len = 40L
        )
        out_path <- file.path(cache_dir, paste0(objectHash, ".csv"))

        write_ok <- tryCatch({
            atomic_write_cohort_csv(pandora_neutralize_csv_df(export_df), out_path)
            file.exists(out_path)
        }, error = function(e) {
            warning(paste0("==> ERROR: Failed to write cohort export CSV: ", conditionMessage(e)))
            FALSE
        })
        if (!isTRUE(write_ok)) {
            res$status <- 500L
            return(list(success = FALSE, message = "Failed to save exported cohort CSV."))
        }
        try(pandora_register_temp_artifact(req_uid, out_path, "text/csv; charset=utf-8", objectHash), silent = TRUE)

        pandora_log_user(
            uid = req_uid,
            channel = "plots",
            level = "SUCCESS",
            scope = pandora_resolve_file_label(selectedFileID),
            event = "plots.cohort.exported",
            message = sprintf(
                "Exported interactive lasso cohort (%s mode) - %d selected of %d rows x %d columns",
                exportMode,
                as.integer(length(row_indices)),
                as.integer(nrow(export_df)),
                as.integer(ncol(export_df))
            ),
            duration_ms = if (!is.null(req$t0_elapsed)) round((proc.time()[["elapsed"]] - req$t0_elapsed) * 1000) else NULL
        )
        req$.pandora_logged_custom <- TRUE

        return(list(
            success = TRUE,
            message = list(
                objectHash = objectHash,
                rowCount = as.integer(nrow(export_df)),
                selectedCount = as.integer(length(row_indices)),
                secondaryCount = secondary_count,
                colCount = as.integer(ncol(export_df)),
                exportMode = exportMode,
                annotationColumn = final_ann_col,
                warnings = I(as.character(warnings_vec))
            )
        ))
    }
)

#* Inspect lasso/interactive cohort selection for biomarker shifts, metadata purity & target-leakage candidates
#' @post /plots/editing/cohort/inspect
pandora$handle$plots$editing$cohort$inspect <- expression(
    function(req, res, ...) {
        args <- as.list(match.call())

        # Verify caller authentication context (fail closed)
        req_uid <- suppressWarnings(as.integer(if (!is.null(req$uid)) req$uid else NA)[1])
        if (is.na(req_uid) || req_uid <= 0L) {
            res$status <- 401L
            return(list(success = FALSE, message = "Authentication required."))
        }

        parse_int_vec <- function(val) {
            if (is.null(val) || length(val) == 0L) return(integer(0))
            if (is.character(val) && length(val) == 1L && grepl("^\\s*\\[", val)) {
                val <- tryCatch(jsonlite::fromJSON(val, simplifyVector = TRUE), error = function(e) integer(0))
            }
            out <- suppressWarnings(as.integer(unlist(val)))
            out[!is.na(out)]
        }

        round_fin <- function(val, digits = 4L) {
            if (length(val) == 0L || is.na(val) || !is.finite(val)) return(NULL)
            round(as.numeric(val), digits)
        }

        signif_fin <- function(val, digits = 4L) {
            if (length(val) == 0L || is.na(val) || !is.finite(val)) return(NULL)
            signif(as.numeric(val), digits)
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

        selectedFileID <- suppressWarnings(as.integer(unlist(payload$selectedFileID))[1])
        if (is.na(selectedFileID) || selectedFileID <= 0L) {
            res$status <- 400L
            return(list(success = FALSE, message = "A valid positive selectedFileID is required."))
        }

        raw_row_indices <- unique(parse_int_vec(payload$rowIndices))
        if (length(raw_row_indices) == 0L) {
            res$status <- 400L
            return(list(success = FALSE, message = "rowIndices must contain at least 1 positive 1-based row index."))
        }
        raw_secondary_indices <- unique(parse_int_vec(payload$secondaryRowIndices))
        raw_all_indices <- unique(parse_int_vec(payload$allRowIndices))

        max_features <- suppressWarnings(as.integer(unlist(payload$maxFeatures))[1])
        if (is.na(max_features)) max_features <- 12L
        max_features <- max(1L, min(50L, max_features))

        # Enforce fail-closed ownership check against req$uid
        if (!pandora_assert_owns_files(req, res, selectedFileID)) {
            return(list(success = FALSE, message = "Forbidden: you do not have access to the selected dataset."))
        }
        selectedFileDetails <- tryCatch(db.apps.getFileDetails(selectedFileID), error = function(e) NULL)
        if (is.null(selectedFileDetails) || !is.data.frame(selectedFileDetails) || nrow(selectedFileDetails) == 0L) {
            res$status <- 404L
            return(list(success = FALSE, message = "Selected dataset file was not found."))
        }
        file_uid <- if ("uid" %in% names(selectedFileDetails)) suppressWarnings(as.integer(selectedFileDetails$uid[1])) else NA_integer_
        if (is.na(file_uid) || file_uid != req_uid) {
            res$status <- 403L
            return(list(success = FALSE, message = "Forbidden: you do not have access to the selected dataset."))
        }

        selectedFilePath <- downloadDataset(selectedFileDetails[1, ]$file_path)
        if (isFALSE(selectedFilePath) || is.na(selectedFilePath) || !file.exists(selectedFilePath)) {
            res$status <- 404L
            return(list(success = FALSE, message = "Cannot locate dataset file in storage."))
        }

        dataset <- tryCatch(
            loadDataFromFileSystem(selectedFilePath, header = TRUE, sep = ",", stringsAsFactors = FALSE, data.table = FALSE, retype = FALSE),
            error = function(e) NULL
        )
        if (is.null(dataset) || !is.data.frame(dataset) || nrow(dataset) == 0L) {
            res$status <- 422L
            return(list(success = FALSE, message = "Failed to load non-empty dataset CSV."))
        }

        # Preserve both remapped and original header labels alongside column position
        n_cols <- ncol(dataset)
        col_remapped <- as.character(names(dataset))
        col_original <- trimws(col_remapped)
        col_position <- seq_len(n_cols)

        if ("details" %in% names(selectedFileDetails) &&
            !is.na(selectedFileDetails[1, ]$details) &&
            nzchar(as.character(selectedFileDetails[1, ]$details))) {
            fh_raw <- tryCatch(jsonlite::fromJSON(as.character(selectedFileDetails[1, ]$details)), error = function(e) NULL)
            if (!is.null(fh_raw) && !is.null(fh_raw$header) && !is.null(fh_raw$header$formatted)) {
                fh_df <- tryCatch({
                    if (is.data.frame(fh_raw$header$formatted)) {
                        fh_raw$header$formatted
                    } else {
                        plyr::ldply(fh_raw$header$formatted, data.frame)
                    }
                }, error = function(e) NULL)
                if (is.data.frame(fh_df) && all(c("remapped", "original") %in% names(fh_df))) {
                    remap_vec <- as.character(fh_df$remapped)
                    orig_vec <- trimws(as.character(fh_df$original))
                    pos_vec <- if ("position" %in% names(fh_df)) suppressWarnings(as.integer(as.numeric(fh_df$position))) else rep(NA_integer_, nrow(fh_df))
                    mi <- match(col_remapped, remap_vec)
                    if (all(is.na(mi))) {
                        mi_orig <- match(col_original, orig_vec)
                        has_o <- !is.na(mi_orig)
                        if (any(has_o)) {
                            valid_r <- has_o & !is.na(remap_vec[mi_orig]) & nzchar(trimws(remap_vec[mi_orig]))
                            col_remapped[valid_r] <- remap_vec[mi_orig[valid_r]]
                            valid_p <- has_o & !is.na(pos_vec[mi_orig])
                            col_position[valid_p] <- pos_vec[mi_orig[valid_p]]
                        }
                    } else {
                        has_m <- !is.na(mi) & !is.na(orig_vec[mi]) & nzchar(orig_vec[mi])
                        col_original[has_m] <- orig_vec[mi[has_m]]
                        valid_p <- !is.na(mi) & !is.na(pos_vec[mi])
                        col_position[valid_p] <- pos_vec[mi[valid_p]]
                    }
                }
            }
        }
        empty_orig <- is.na(col_original) | !nzchar(col_original)
        if (any(empty_orig)) {
            col_original[empty_orig] <- paste0("column_", which(empty_orig))
        }

        n_total <- nrow(dataset)
        if (length(raw_all_indices) > 0L) {
            base_rows <- unique(raw_all_indices[raw_all_indices >= 1L & raw_all_indices <= n_total])
            if (length(base_rows) == 0L) {
                res$status <- 400L
                return(list(success = FALSE, message = paste0("No valid allRowIndices within dataset range [1, ", n_total, "].")))
            }
            idx_a <- intersect(unique(raw_row_indices[raw_row_indices >= 1L & raw_row_indices <= n_total]), base_rows)
            sec_valid <- intersect(unique(raw_secondary_indices[raw_secondary_indices >= 1L & raw_secondary_indices <= n_total]), base_rows)
        } else {
            base_rows <- seq_len(n_total)
            idx_a <- unique(raw_row_indices[raw_row_indices >= 1L & raw_row_indices <= n_total])
            sec_valid <- unique(raw_secondary_indices[raw_secondary_indices >= 1L & raw_secondary_indices <= n_total])
        }

        sec_valid <- setdiff(sec_valid, idx_a)
        if (length(sec_valid) >= 1L) {
            mode <- "dual"
            idx_b <- sec_valid
            excluded_n <- as.integer(max(0L, length(base_rows) - length(idx_a) - length(idx_b)))
        } else {
            mode <- "vs_rest"
            idx_b <- setdiff(base_rows, idx_a)
            excluded_n <- 0L
        }

        if (length(idx_a) < 1L) {
            res$status <- 400L
            return(list(success = FALSE, message = "At least 1 valid Cohort A row index is required for inspection."))
        }

        is_underpowered <- (length(idx_a) < 3L || length(idx_b) < 3L)

        # 1. Top numeric biomarker shifts (capped to top 1,500 numeric columns by variance)
        n_tested <- 0L
        top_shifts_list <- list()
        volcano_points_list <- list()
        if (!is_underpowered) {
            missing_tokens <- c("na", "nan", "null", "n/a", ".")
            ab_rows <- c(idx_a, idx_b)
            is_num_flags <- vapply(dataset, is.numeric, logical(1L))
            is_chr_flags <- vapply(dataset, is.character, logical(1L))
            num_positions <- which(is_num_flags)
            chr_positions <- which(is_chr_flags)
            cand_idx <- integer(length(num_positions) + length(chr_positions))
            cand_cols <- vector("list", length(cand_idx))
            n_raw <- 0L

            for (j in num_positions) {
                n_raw <- n_raw + 1L
                cand_idx[n_raw] <- j
                col_v <- dataset[[j]]
                cand_cols[[n_raw]] <- if (is.double(col_v)) col_v else as.numeric(col_v)
            }
            for (j in chr_positions) {
                tr <- trimws(dataset[[j]])
                non_empty <- tr[!is.na(tr) & nzchar(tr)]
                if (length(non_empty) >= 4L && any(tolower(non_empty) %in% missing_tokens)) {
                    non_miss <- non_empty[!(tolower(non_empty) %in% missing_tokens)]
                    if (length(non_miss) >= 4L && !any(grepl("^0[0-9]+$", non_miss))) {
                        parsed <- suppressWarnings(as.numeric(non_miss))
                        if (all(is.finite(parsed))) {
                            full_p <- suppressWarnings(as.numeric(tr))
                            full_p[!is.finite(full_p)] <- NA_real_
                            n_raw <- n_raw + 1L
                            cand_idx[n_raw] <- j
                            cand_cols[[n_raw]] <- full_p
                        }
                    }
                }
            }

            num_col_idx <- integer(0)
            mat_cand <- NULL
            if (n_raw > 0L) {
                cand_idx <- cand_idx[seq_len(n_raw)]
                cand_cols <- cand_cols[seq_len(n_raw)]
                if (n_raw > length(num_positions)) {
                    ord_j <- order(cand_idx)
                    cand_idx <- cand_idx[ord_j]
                    cand_cols <- cand_cols[ord_j]
                }
                mat_all <- do.call(cbind, cand_cols)
                if (!is.matrix(mat_all)) mat_all <- matrix(mat_all, ncol = n_raw)
                if (!is.double(mat_all)) storage.mode(mat_all) <- "double"
                mat_all[!is.finite(mat_all)] <- NA_real_

                mat_ab_pre <- mat_all[ab_rows, , drop = FALSE]
                n_ab_fin <- matrixStats::colSums2(!is.na(mat_ab_pre))
                rng_ab <- suppressWarnings(matrixStats::colRanges(mat_ab_pre, na.rm = TRUE))
                ok_ab <- (n_ab_fin >= 4L) & is.finite(rng_ab[, 1L]) & is.finite(rng_ab[, 2L]) & (rng_ab[, 1L] != rng_ab[, 2L])
                if (any(ok_ab)) {
                    keep_ab <- which(ok_ab)
                    mat_base <- mat_all[base_rows, keep_ab, drop = FALSE]
                    n_base_fin <- matrixStats::colSums2(!is.na(mat_base))
                    ov_var <- matrixStats::colVars(mat_base, na.rm = TRUE)
                    need_ab_var <- which(n_base_fin < 2L)
                    if (length(need_ab_var) > 0L) {
                        ov_var[need_ab_var] <- matrixStats::colVars(mat_ab_pre, cols = keep_ab[need_ab_var], na.rm = TRUE)
                    }
                    ok_var <- which(is.finite(ov_var) & (ov_var > 0))
                    if (length(ok_var) > 0L) {
                        sel_cols <- keep_ab[ok_var]
                        ov_var <- ov_var[ok_var]
                        if (length(sel_cols) > 1500L) {
                            top_var_ord <- order(ov_var, decreasing = TRUE)[seq_len(1500L)]
                            sel_cols <- sel_cols[top_var_ord]
                        }
                        num_col_idx <- cand_idx[sel_cols]
                        mat_cand <- mat_all[, sel_cols, drop = FALSE]
                    }
                }
            }

            res_col <- integer(0)
            res_d <- numeric(0)
            res_ma <- numeric(0)
            res_mb <- numeric(0)
            res_mean_diff <- numeric(0)
            res_log2fc <- numeric(0)
            res_meda <- numeric(0)
            res_medb <- numeric(0)
            res_meddiff <- numeric(0)
            res_p <- numeric(0)
            res_t_stat <- numeric(0)
            res_t_p <- numeric(0)
            res_na <- integer(0)
            res_nb <- integer(0)

            if (length(num_col_idx) > 0L && !is.null(mat_cand)) {
                M_a <- mat_cand[idx_a, , drop = FALSE]
                M_b <- mat_cand[idx_b, , drop = FALSE]
                na_v <- matrixStats::colSums2(!is.na(M_a))
                nb_v <- matrixStats::colSums2(!is.na(M_b))
                M_ab <- rbind(M_a, M_b)
                rng_2 <- suppressWarnings(matrixStats::colRanges(M_ab, na.rm = TRUE))
                keep_t <- which((na_v >= 2L) & (nb_v >= 2L) & is.finite(rng_2[, 1L]) & is.finite(rng_2[, 2L]) & (rng_2[, 1L] != rng_2[, 2L]))
                n_tested <- length(keep_t)
                if (n_tested > 0L) {
                    M_a <- M_a[, keep_t, drop = FALSE]
                    M_b <- M_b[, keep_t, drop = FALSE]
                    M_ab <- M_ab[, keep_t, drop = FALSE]
                    na_d <- as.numeric(na_v[keep_t])
                    nb_d <- as.numeric(nb_v[keep_t])

                    ma <- matrixStats::colMeans2(M_a, na.rm = TRUE)
                    mb <- matrixStats::colMeans2(M_b, na.rm = TRUE)
                    mean_diff <- ma - mb
                    log2_fc <- ifelse(is.finite(ma) & is.finite(mb) & (ma > 0) & (mb > 0), log2(ma / mb), NA_real_)
                    meda <- matrixStats::colMedians(M_a, na.rm = TRUE)
                    medb <- matrixStats::colMedians(M_b, na.rm = TRUE)
                    var_a <- matrixStats::colVars(M_a, na.rm = TRUE)
                    var_b <- matrixStats::colVars(M_b, na.rm = TRUE)
                    pooled_sd <- sqrt(((na_d - 1) * var_a + (nb_d - 1) * var_b) / (na_d + nb_d - 2))
                    cd <- ifelse(is.finite(pooled_sd) & (pooled_sd > 1e-12), mean_diff / pooled_sd, 0)

                    # Exact vectorized Wilcoxon rank-sum (tie- and 0.5 continuity-corrected)
                    R_mat <- matrixStats::colRanks(M_ab, ties.method = "average", na.last = "keep", preserveShape = TRUE)
                    N_d <- na_d + nb_d
                    W_stat <- matrixStats::colSums2(R_mat[seq_len(nrow(M_a)), , drop = FALSE], na.rm = TRUE) - na_d * (na_d + 1) / 2
                    z_raw <- W_stat - na_d * nb_d / 2
                    var_w <- matrixStats::colVars(R_mat, na.rm = TRUE) * na_d * nb_d / N_d
                    res_p <- rep(NA_real_, n_tested)
                    ok_w <- is.finite(var_w) & (var_w >= 1e-9)
                    if (any(ok_w)) {
                        zr <- z_raw[ok_w]
                        corr <- sign(zr) * 0.5
                        z_val <- (zr - corr) / sqrt(var_w[ok_w])
                        res_p[ok_w] <- ifelse(zr == 0, 1.0, pmin(1.0, 2 * stats::pnorm(-abs(z_val))))
                    }
                    deg_w <- which(is.finite(var_w) & (var_w > 0) & (var_w < 1e-9))
                    for (di in deg_w) {
                        va_c <- M_a[!is.na(M_a[, di]), di]
                        vb_c <- M_b[!is.na(M_b[, di]), di]
                        pv_d <- tryCatch(
                            suppressWarnings(as.numeric(stats::wilcox.test(va_c, vb_c, exact = FALSE)$p.value)[1L]),
                            error = function(e) NA_real_
                        )
                        res_p[di] <- if (length(pv_d) == 1L && is.finite(pv_d)) pv_d else NA_real_
                    }

                    # Exact vectorized Welch two-sample t-test (matching stats::t.test guards)
                    se_a <- var_a / na_d
                    se_b <- var_b / nb_d
                    se2 <- se_a + se_b
                    se_w <- sqrt(se2)
                    const_t <- !is.finite(se2) | (se2 <= 0) | (se_w < 10 * .Machine$double.eps * pmax(abs(ma), abs(mb)))
                    denom_df <- (se_a^2) / (na_d - 1) + (se_b^2) / (nb_d - 1)
                    df_w <- ifelse(const_t | !is.finite(denom_df) | (denom_df <= 0), NA_real_, (se2^2) / denom_df)
                    t_raw <- ifelse(const_t, 0, mean_diff / se_w)
                    tp_raw <- ifelse(const_t, 1, 2 * stats::pt(-abs(t_raw), df = df_w))
                    bad_t <- !is.finite(t_raw) | !is.finite(tp_raw)

                    res_col <- num_col_idx[keep_t]
                    res_d <- cd
                    res_ma <- ma
                    res_mb <- mb
                    res_mean_diff <- mean_diff
                    res_log2fc <- log2_fc
                    res_meda <- meda
                    res_medb <- medb
                    res_meddiff <- meda - medb
                    res_t_stat <- ifelse(bad_t, 0, t_raw)
                    res_t_p <- ifelse(bad_t, 1, tp_raw)
                    res_na <- as.integer(na_d)
                    res_nb <- as.integer(nb_d)
                }
            }

            if (n_tested > 0L) {
                keep_rng <- seq_len(n_tested)
                res_col <- res_col[keep_rng]
                res_d <- res_d[keep_rng]
                res_ma <- res_ma[keep_rng]
                res_mb <- res_mb[keep_rng]
                res_mean_diff <- res_mean_diff[keep_rng]
                res_log2fc <- res_log2fc[keep_rng]
                res_meda <- res_meda[keep_rng]
                res_medb <- res_medb[keep_rng]
                res_meddiff <- res_meddiff[keep_rng]
                res_p <- res_p[keep_rng]
                res_t_stat <- res_t_stat[keep_rng]
                res_t_p <- res_t_p[keep_rng]
                res_na <- res_na[keep_rng]
                res_nb <- res_nb[keep_rng]
                res_fdr <- stats::p.adjust(res_p, method = "BH")
                res_t_q <- stats::p.adjust(res_t_p, method = "BH")

                ord <- order(ifelse(is.finite(res_fdr), res_fdr, Inf), -abs(res_d))
                take_n <- min(max_features, n_tested)
                top_shifts_list <- vector("list", take_n)
                for (i in seq_len(take_n)) {
                    oi <- ord[i]
                    cj <- res_col[oi]
                    dir_lbl <- if (res_d[oi] > 0 || (res_d[oi] == 0 && res_meddiff[oi] >= 0)) "up" else "down"
                    q_sig <- signif_fin(res_fdr[oi], 4L)
                    top_shifts_list[[i]] <- list(
                        original = col_original[cj],
                        remapped = col_remapped[cj],
                        cohensD = round_fin(res_d[oi], 4L),
                        meanA = round_fin(res_ma[oi], 4L),
                        meanB = round_fin(res_mb[oi], 4L),
                        meanDiff = round_fin(res_mean_diff[oi], 4L),
                        log2FoldChange = round_fin(res_log2fc[oi], 4L),
                        medianA = round_fin(res_meda[oi], 4L),
                        medianB = round_fin(res_medb[oi], 4L),
                        medianDiff = round_fin(res_meddiff[oi], 4L),
                        pValue = signif_fin(res_p[oi], 4L),
                        fdr = q_sig,
                        qValue = q_sig,
                        tStat = round_fin(res_t_stat[oi], 4L),
                        tPValue = signif_fin(res_t_p[oi], 4L),
                        tQValue = signif_fin(res_t_q[oi], 4L),
                        direction = dir_lbl,
                        nA = res_na[oi],
                        nB = res_nb[oi]
                    )
                }

                volc_n <- min(300L, n_tested)
                volcano_points_list <- vector("list", volc_n)
                for (i in seq_len(volc_n)) {
                    oi <- ord[i]
                    cj <- res_col[oi]
                    qv <- res_fdr[oi]
                    tqv <- res_t_q[oi]
                    volcano_points_list[[i]] <- list(
                        original = col_original[cj],
                        effect = round_fin(res_d[oi], 4L),
                        meanDiff = round_fin(res_mean_diff[oi], 4L),
                        qValue = signif_fin(qv, 4L),
                        negLog10Q = if (is.finite(qv)) round(-log10(max(qv, 1e-300)), 3L) else NULL,
                        tQValue = signif_fin(tqv, 4L),
                        negLog10TQ = if (is.finite(tqv)) round(-log10(max(tqv, 1e-300)), 3L) else NULL
                    )
                }
            }
        }

        # 2. Categorical purity breakdown (up to 12 low-cardinality columns with 2..12 distinct values across base_rows)
        cat_items <- list()
        cat_purities <- numeric(0)
        cat_pvals <- numeric(0)
        for (j in seq_len(n_cols)) {
            col_v <- dataset[[j]]
            is_num <- is.numeric(col_v)
            if (is_num) {
                v_base <- col_v[base_rows]
                v_fin <- v_base[is.finite(v_base)]
                if (length(v_fin) < 2L) next
                if (!is.integer(col_v) && any(v_fin != floor(v_fin))) next
                u_vals <- unique(v_fin)
                if (length(u_vals) < 2L || length(u_vals) > 12L) next
                clean_chr <- ifelse(is.finite(col_v), as.character(as.integer(round(col_v))), NA_character_)
            } else {
                clean_chr <- trimws(as.character(col_v))
                clean_chr[!nzchar(clean_chr)] <- NA_character_
                v_base <- clean_chr[base_rows]
                u_vals <- unique(v_base[!is.na(v_base)])
                if (length(u_vals) < 2L || length(u_vals) > 12L) next
            }

            lvls <- sort(unique(as.character(u_vals)))
            va_c <- clean_chr[idx_a]
            va_c <- va_c[!is.na(va_c)]
            vb_c <- clean_chr[idx_b]
            vb_c <- vb_c[!is.na(vb_c)]
            na_c <- length(va_c)
            nb_c <- length(vb_c)

            cnt_a <- as.integer(tabulate(match(va_c, lvls), nbins = length(lvls)))
            cnt_b <- as.integer(tabulate(match(vb_c, lvls), nbins = length(lvls)))
            lvl_ord <- order(-cnt_a, -cnt_b, lvls)
            lvls <- lvls[lvl_ord]
            cnt_a <- cnt_a[lvl_ord]
            cnt_b <- cnt_b[lvl_ord]

            purity_a <- if (na_c > 0L) round(max(cnt_a) / na_c, 4L) else 0
            dom_a <- if (na_c > 0L) lvls[1L] else NULL

            levels_list <- lapply(seq_along(lvls), function(li) {
                list(
                    level = lvls[li],
                    countA = cnt_a[li],
                    pctA = if (na_c > 0L) round(100 * cnt_a[li] / na_c, 1L) else 0,
                    countB = cnt_b[li],
                    pctB = if (nb_c > 0L) round(100 * cnt_b[li] / nb_c, 1L) else 0
                )
            })

            test_used <- NULL
            cat_pv <- NA_real_
            cramers_v <- NA_real_
            if (!is_underpowered) {
                tbl <- cbind(cnt_a, cnt_b)
                tbl <- tbl[rowSums(tbl) > 0L, , drop = FALSE]
                if (nrow(tbl) >= 2L && ncol(tbl) == 2L && sum(tbl[, 1L]) > 0L && sum(tbl[, 2L]) > 0L) {
                    chi_res <- tryCatch(
                        suppressWarnings(stats::chisq.test(tbl, correct = FALSE)),
                        error = function(e) NULL
                    )
                    if (!is.null(chi_res)) {
                        n_obs <- sum(tbl)
                        chi2_stat <- as.numeric(chi_res$statistic)[1L]
                        denom_df <- max(1, min(nrow(tbl), ncol(tbl)) - 1)
                        if (is.finite(chi2_stat) && n_obs > 0) {
                            cramers_v <- sqrt(max(0, chi2_stat) / (n_obs * denom_df))
                        }
                        exp_mat <- chi_res$expected
                        if (any(!is.finite(exp_mat) | exp_mat < 5)) {
                            test_used <- "fisher"
                            ft_res <- tryCatch(
                                suppressWarnings(
                                    if (nrow(tbl) == 2L && ncol(tbl) == 2L && n_obs <= 200) {
                                        stats::fisher.test(tbl)
                                    } else {
                                        stats::fisher.test(tbl, simulate.p.value = TRUE, B = 2000L)
                                    }
                                ),
                                error = function(e) NULL
                            )
                            if (!is.null(ft_res) && length(ft_res$p.value) == 1L && is.finite(ft_res$p.value)) {
                                cat_pv <- as.numeric(ft_res$p.value)[1L]
                            }
                        } else {
                            test_used <- "chisq"
                            if (length(chi_res$p.value) == 1L && is.finite(chi_res$p.value)) {
                                cat_pv <- as.numeric(chi_res$p.value)[1L]
                            }
                        }
                    }
                }
            }

            idx_cat <- length(cat_items) + 1L
            cat_purities[idx_cat] <- purity_a
            cat_pvals[idx_cat] <- cat_pv
            cat_items[[idx_cat]] <- list(
                column = col_original[j],
                remapped = col_remapped[j],
                purityA = purity_a,
                dominantA = dom_a,
                testUsed = test_used,
                pValue = signif_fin(cat_pv, 4L),
                qValue = NULL,
                cramersV = round_fin(cramers_v, 4L),
                levels = levels_list
            )
        }
        if (!is_underpowered && length(cat_items) > 0L && any(is.finite(cat_pvals))) {
            cat_qvals <- stats::p.adjust(cat_pvals, method = "BH")
            for (ci in seq_along(cat_items)) {
                cat_items[[ci]]$qValue <- signif_fin(cat_qvals[ci], 4L)
            }
        }
        cat_breakdown_list <- if (length(cat_items) > 0L) {
            cat_ord <- order(cat_purities, decreasing = TRUE)
            cat_items[cat_ord[seq_len(min(12L, length(cat_ord)))]]
        } else {
            list()
        }

        # 3. Target-leakage candidates for Express AutoML Leakage Shield
        id_regex <- "^(id|sample[_ .-]?id|patient[_ .-]?id|subject[_ .-]?id|barcode|case|record[_ .-]?id|name|label)$"
        meta_regex <- "^(outcome|response|diagnosis|vaccine|status|class|target|label|group|cohort|lasso_cohort|cluster|treatment|arm|batch|split)$"
        high_card_cut <- max(3L, as.integer(floor(0.95 * n_total)))
        seen_remapped <- character(0)
        leakage_list <- list()

        for (j in seq_len(n_cols)) {
            rm_key <- col_remapped[j]
            if (rm_key %in% seen_remapped) next
            col_v <- dataset[[j]]
            is_num <- is.numeric(col_v)
            is_lgl <- is.logical(col_v)
            if (is_num) {
                u_cnt <- as.integer(length(unique(col_v[is.finite(col_v)])))
            } else {
                cv <- trimws(as.character(col_v))
                cv <- cv[!is.na(cv) & nzchar(cv)]
                u_cnt <- as.integer(length(unique(cv)))
            }

            orig_nm <- col_original[j]
            id_hit <- grepl(id_regex, orig_nm, ignore.case = TRUE)
            meta_hit <- grepl(meta_regex, orig_nm, ignore.case = TRUE)

            reason <- NULL
            if (u_cnt <= 1L) {
                reason <- "constant"
            } else if ((id_hit && !(identical(tolower(orig_nm), "label") && u_cnt <= 12L)) || (!is_num && !is_lgl && u_cnt >= high_card_cut)) {
                reason <- "id_like"
            } else if ((!is_num && u_cnt >= 2L && u_cnt <= 12L) || (meta_hit && u_cnt <= 20L)) {
                reason <- "categorical_metadata"
            }

            if (!is.null(reason)) {
                seen_remapped <- c(seen_remapped, rm_key)
                leakage_list[[length(leakage_list) + 1L]] <- list(
                    original = orig_nm,
                    remapped = rm_key,
                    position = as.integer(col_position[j]),
                    uniqueCount = u_cnt,
                    reason = reason
                )
            }
        }

        resp_msg <- list(
            mode = mode,
            underpowered = is_underpowered,
            counts = list(
                cohortA = as.integer(length(idx_a)),
                cohortB = as.integer(length(idx_b)),
                excluded = as.integer(max(0L, excluded_n)),
                total = as.integer(length(base_rows))
            ),
            topNumericShifts = top_shifts_list,
            volcanoPoints = volcano_points_list,
            categoricalBreakdown = cat_breakdown_list,
            leakageCandidates = leakage_list,
            numericFeaturesTested = as.integer(n_tested)
        )
        if (is_underpowered) {
            resp_msg$underpoweredMessage <- "Select at least 3 samples in each group (3 to N-3 for vs. Rest) to run differential enrichment tests."
        }

        return(list(
            success = TRUE,
            message = resp_msg
        ))
    }
)
