MSE <-function(vect1, vect2, rows_no){
    result=0
    pred<-0
    obs<-0
    for(i in 1:rows_no){
        result<-result +(vect1[i]-vect2[i])^2
    }
    result<-(result/rows_no)
    return(result)
}

RMSE <- function(vect1, vect2, rows_no){
    result=0
    obs<-0
    pred<-0
    for(i in 1:rows_no){
        result<-result +(vect1[i]-vect2[i])^2
    }
    result<-(result/rows_no)^0.5
    return(result)
}

# The dataset requires defined training and test subsets so let's
# remove some of the variables that don't see to add to the value and
# create these
createDataPartitions <- function(data, outcome = "outcome", split = 0.75, use.validation = FALSE)
{
    set.seed(1337)
    validation <- NULL

    split <- suppressWarnings(as.numeric(split))
    if (length(split) != 1 || is.na(split) || split <= 0 || split >= 1) {
        split <- 0.75
    }

    # Split data: e.g. 75% training, 25% testing.
    inTrain <- caret::createDataPartition(
        y = as.character(data[[outcome]]),
        times = 1,
        p = split,
        list = FALSE,
        groups = min(5, length(data[[outcome]]))
    )

    training <- data[inTrain, , drop = FALSE]
    testing <- data[-inTrain, , drop = FALSE]

    # If using validation set, split training partition into training & validation.
    if (isTRUE(use.validation) && nrow(training) >= 2) {
        inValidation <- caret::createDataPartition(y = as.character(training[[outcome]]), p = 0.4, list = FALSE)
        validation <- training[inValidation, , drop = FALSE]
        training <- training[-inValidation, , drop = FALSE]
    }

    list(training = training, testing = testing, validation = validation)
}

#' @title Sort and validate caret preProcess methods
#' @param methods character vector of caret::preProcess methods
#' @return character vector (possibly length 0)
normalizePreProcessMethods <- function(methods) {
    if (is.null(methods) || is.logical(methods) || length(methods) == 0) {
        return(character(0))
    }
    methods <- unique(as.character(unlist(methods)))
    allowed_order <- c(
        "zv", "nzv", "conditionalX",
        "medianImpute", "bagImpute", "knnImpute",
        "expoTrans", "YeoJohnson", "BoxCox",
        "center", "scale", "range",
        "pca", "ica", "spatialSign", "corr"
    )
    methods_sorted <- allowed_order[allowed_order %in% methods]
    # Automatically remove zero-variance predictors before PCA/ICA so prcomp/fastICA cannot fail on constant folds
    if (any(c("pca", "ica") %in% methods_sorted) && !("zv" %in% methods_sorted)) {
        methods_sorted <- c("zv", methods_sorted)
    }
    methods_sorted
}

# List all predict functions
# for(fn in methods("predict")){
# try({
#         f <- eval(substitute(getAnywhere(fn)$objs[[1]], list(fn = fn)))
#         cat(fn, ":\n\t", deparse(args(f)), "\n")
#     }, silent = TRUE)
# }
# https://machinelearningmastery.com/pre-process-your-dataset-in-r/
# http://rismyhammer.com/ml/Pre-Processing.html
preProcessData <- function(data, outcome, excludeClasses, methods = c("center", "scale"), corr_cutoff = 0.9)
{
    set.seed(1337)
    if (is.null(methods) || length(methods) == 0) {
        methods <- c("center", "scale")
    }
    present_exclude <- if (!is.null(excludeClasses)) intersect(as.character(excludeClasses), names(data)) else character(0)
    if (length(present_exclude) > 0) {
        dataset <- data[, !(names(data) %in% present_exclude), drop = FALSE]
    } else {
        dataset <- data
    }

    ### Make sure that ordering is valid and safe!
    methods_sorted <- normalizePreProcessMethods(methods)
    if (length(methods_sorted) == 0) {
        cat("===> INFO: No valid preprocessing methods provided, returning data unchanged\r\n")
        return(list(processedMat = data, preprocessParams = NULL))
    }

    transformations <- paste(methods_sorted, collapse = ",")
    cat(paste0("===> INFO: Pre-processing transformation sorted (", transformations, ") \r\n"))

    if (ncol(dataset) < 2) {
        # Some methods (pca, ica, corr, knnImpute, bagImpute, spatialSign) need >= 2 columns
        multi_col_only <- c("pca", "ica", "corr", "knnImpute", "bagImpute", "spatialSign")
        methods_sorted <- setdiff(methods_sorted, multi_col_only)
        if (ncol(dataset) < 1 || length(methods_sorted) == 0) {
            cat("===> INFO: Pre-processing less than 2 columns detected, skipping multi-column preprocessing methods\r\n")
            return(NULL)
        }
    }

    # Resolve actual outcome vector (caret::preProcess expects a numeric/factor vector, NOT a column name string)
    outcome_vec <- NULL
    if (!is.null(outcome)) {
        if (is.character(outcome) && length(outcome) == 1 && outcome %in% names(data)) {
            outcome_vec <- data[[outcome]]
            if (is.character(outcome_vec)) {
                outcome_vec <- as.factor(outcome_vec)
            }
        } else if (length(outcome) == nrow(data)) {
            outcome_vec <- outcome
        }
    }

    # Drop conditionalX if we don't have a valid outcome vector matching nrow(dataset)
    if ("conditionalX" %in% methods_sorted && is.null(outcome_vec)) {
        methods_sorted <- setdiff(methods_sorted, "conditionalX")
        if (length(methods_sorted) == 0) {
            return(list(processedMat = data, preprocessParams = NULL))
        }
    }

    # Calculate the pre-process parameters strictly from the provided dataset
    preproc_args <- list(
        x = dataset,
        method = methods_sorted,
        verbose = TRUE,
        cutoff = corr_cutoff
    )
    if ("ica" %in% methods_sorted) {
        num_cols <- sum(vapply(dataset, is.numeric, logical(1)))
        preproc_args$n.comp <- max(1L, min(25L, num_cols))
    }
    if (!is.null(outcome_vec)) {
        preproc_args$outcome <- outcome_vec
    }

    preprocessParams <- do.call(caret::preProcess, preproc_args)
    # Transform the dataset using the fitted parameters
    processedMat <- stats::predict(preprocessParams, newdata = dataset)

    if (length(present_exclude) > 0) {
        for (ex_col in present_exclude) {
            processedMat[[ex_col]] <- data[[ex_col]]
        }
    }
    cat("===> INFO: Pre-processing done!\r\n")

    return(list(processedMat = processedMat, preprocessParams = preprocessParams))
}

findImportantVariables  <- function(max_auc, min_auc, min_score, max_score, min_rank, max_rank, json_features, processing_id) {

    cat(paste0("===> INFO: Feature pre-processing step is finished, starting post-processing. 
        Using max_auc: ",max_auc," min_auc: ",min_auc," min_score: ",min_score," max_score: ",max_score,"\r\n"))
    
    results <- json_features

    feature_sets <- db.geatAllFeatureSets(processing_id, "initial")

    auc_step <- seq(min_auc,max_auc, by=0.01)
    score_step <- seq(min_score,max_score, by=5)
    rank_step <- seq(min_rank, max_rank, by=3)

    predicted_counter <- 0

    if(!is.null(feature_sets)){
        for(fs_step in 1:nrow(feature_sets)){
            fs_id <- feature_sets[fs_step, ]

            for (i in 1:length(auc_step)) {
                auc <- auc_step[i]

                for (s in 1:length(score_step)) {
                    score <- score_step[s]

                    for (r in 1:length(rank_step)) {
                        rank <- round(rank_step[r])
                        features <- db.getMostImportantFeatures(auc, score, rank, fs_id, processing_id)

                        print(cat(paste0("==> INFO: FS_ID: ",fs_id," AUC: ",auc," SCORE: ",score," RANK: ",rank,"\r\n")))

                        if (features$feature_count > 3 && features$donors_count > 20) {
                            if(features$features_hash %!in% results$features_hash){
                                results <- rbind(results, features)
                                predicted_counter <- predicted_counter + 1
                            }
                        }
                    }
                }
            }                
        }
    }

    ## testing <- results[, c("feature_count","features_hash","donors_count","data_source","sql")]
    ## write.csv(testing, file = "features.csv")
    ## print(results[, c("feature_count","features_hash","donors_count","data_source")])
    ## q()

    return(results)
}

generateRFESizes <- function(data_x){
        max_subset_size <- ncol(data_x)
        if (is.null(max_subset_size) || max_subset_size < 1) {
            return(integer(0))
        }
        if (max_subset_size <= 20) {
            return(seq_len(max_subset_size))
        }

        is_subset_size_odd <- (max_subset_size %% 2) != 0
        seq_size <- 1

        if (max_subset_size >= 1 && max_subset_size <= 10) {
            seq_size <- 2
        } else if (max_subset_size > 10 && max_subset_size <= 100) {
            seq_size <- 5
        } else if (max_subset_size > 100 && max_subset_size <= 1000) {
            seq_size <- 10
        } else if (max_subset_size > 1000 && max_subset_size <= 10000) {
            seq_size <- 14
        } else if (max_subset_size > 10000 && max_subset_size <= 100000) {
            seq_size <- 17
        } else if (max_subset_size > 100000 && max_subset_size <= 10000000) {
            seq_size <- 20
        } else if (max_subset_size > 10000000) {
            seq_size <- 24
        }

        tmp <- unique(as.integer(2^(2:seq_size)))
        tmp <- tmp[tmp < max_subset_size & tmp >= 1]
        if (length(tmp) == 0) {
            return(sort(unique(c(1L, max_subset_size))))
        }
        tmp_min <- min(tmp) - 1L

        if (tmp_min < 10 && tmp_min >= 1) {
            max_subset_size_seq <- c(seq(from = 1L, to = tmp_min, by = 1L), tmp)
        } else if (tmp_min < 100) {
            max_subset_size_seq <- c(seq(from = 1L, to = tmp_min, by = 5L), tmp)
        } else if (tmp_min < 1000) {
            max_subset_size_seq <- c(seq(from = 1L, to = tmp_min, by = 10L), tmp)
        } else if (tmp_min < 10000) {
            max_subset_size_seq <- c(seq(from = 1L, to = tmp_min, by = 100L), tmp)
        } else {
            max_subset_size_seq <- c(seq(from = 1L, to = tmp_min, by = 1000L), tmp)
        }

        extra_upper <- min(max_subset_size, seq_size * 4L)
        if (extra_upper >= 1L) {
            max_subset_size_seq <- c(max_subset_size_seq, sample(seq_len(extra_upper), size = min(extra_upper, seq_size * 4L), replace = TRUE))
        }
        max_subset_size_seq <- sort(unique(as.integer(c(max_subset_size_seq[max_subset_size_seq >= 1 & max_subset_size_seq <= max_subset_size], max_subset_size))))

        cat(paste0("===> RFE: max_subset_size: ", max_subset_size, " odd: ", is_subset_size_odd, "\r\n"))
        cat(paste0("===> RFE: seq_size: ", seq_size, " candidate sizes: ", length(max_subset_size_seq), "\r\n"))

        return(max_subset_size_seq)
}
