#* Export lasso/interactive cohort selection as subset or annotated CSV
#' @post /plots/editing/cohort/export-csv
pandora$handle$plots$editing$cohort$exportCsv <- expression(
    function(req, res, ...) {
        args <- as.list(match.call())

        cache_dir <- if (exists("get_plots_cache_dir", mode = "function")) {
            get_plots_cache_dir()
        } else if (exists("PLOTS_CACHE_DIR")) {
            PLOTS_CACHE_DIR
        } else {
            tempdir(check = TRUE)
        }
        if (!dir.exists(cache_dir)) {
            dir.create(cache_dir, recursive = TRUE, showWarnings = FALSE, mode = "0777")
        }

        atomic_write_cohort_csv <- function(df, path) {
            dir.create(dirname(path), recursive = TRUE, showWarnings = FALSE, mode = "0777")
            tmp_f <- paste0(path, ".tmp.", Sys.getpid(), ".", as.integer(stats::runif(1, 1e5, 9e5)))
            on.exit(if (file.exists(tmp_f)) unlink(tmp_f), add = TRUE)
            utils::write.csv(df, file = tmp_f, row.names = FALSE, na = "")
            tryCatch(Sys.chmod(tmp_f, mode = "0666", use_umask = FALSE), error = function(e) NULL)
            if (!file.rename(tmp_f, path)) {
                file.copy(tmp_f, path, overwrite = TRUE)
                unlink(tmp_f)
            }
            tryCatch(Sys.chmod(path, mode = "0666", use_umask = FALSE), error = function(e) NULL)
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
        if (!(exportMode %in% c("subset", "annotated"))) {
            res$status <- 400L
            return(list(success = FALSE, message = "exportMode must be 'subset' or 'annotated'."))
        }

        # Parse and validate rowIndices
        raw_row_indices <- unique(parse_int_vec(payload$rowIndices))
        if (length(raw_row_indices) == 0L) {
            res$status <- 400L
            return(list(success = FALSE, message = "rowIndices must contain at least 1 positive 1-based row index."))
        }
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

        if (identical(exportMode, "annotated") && identical(selected_label, other_label)) {
            res$status <- 400L
            return(list(success = FALSE, message = "selectedLabel and otherLabel must be distinct for annotated export."))
        }

        # Fetch file record & enforce ownership check against req$uid
        selectedFileDetails <- tryCatch(db.apps.getFileDetails(selectedFileID), error = function(e) NULL)
        if (is.null(selectedFileDetails) || !is.data.frame(selectedFileDetails) || nrow(selectedFileDetails) == 0L) {
            res$status <- 404L
            return(list(success = FALSE, message = "Selected dataset file was not found."))
        }
        if ("uid" %in% names(selectedFileDetails)) {
            file_uid <- suppressWarnings(as.integer(selectedFileDetails$uid[1]))
            if (is.na(file_uid) || file_uid != req_uid) {
                res$status <- 403L
                return(list(success = FALSE, message = "Forbidden: you do not have access to the selected dataset."))
            }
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

        objectHash <- paste0(
            "cohort_",
            selectedFileID,
            "_",
            digest::digest(list(selectedFileID, row_indices, exportMode, final_ann_col, Sys.time(), Sys.getpid(), stats::runif(1)), algo = "md5")
        )
        out_path <- file.path(cache_dir, paste0(objectHash, ".csv"))

        write_ok <- tryCatch({
            atomic_write_cohort_csv(export_df, out_path)
            file.exists(out_path)
        }, error = function(e) {
            warning(paste0("==> ERROR: Failed to write cohort export CSV: ", conditionMessage(e)))
            FALSE
        })
        if (!isTRUE(write_ok)) {
            res$status <- 500L
            return(list(success = FALSE, message = "Failed to save exported cohort CSV."))
        }

        return(list(
            success = TRUE,
            message = list(
                objectHash = objectHash,
                filePath = out_path,
                rowCount = as.integer(nrow(export_df)),
                selectedCount = as.integer(length(row_indices)),
                colCount = as.integer(ncol(export_df)),
                exportMode = exportMode,
                annotationColumn = final_ann_col,
                warnings = I(as.character(warnings_vec))
            )
        ))
    }
)
