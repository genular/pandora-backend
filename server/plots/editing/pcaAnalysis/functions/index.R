plot_pca_grouped <- function(pcs_df, pca_output, settings, groupingVariable) {
    var_expl_x <- round(100 * pca_output$sdev[as.numeric(gsub("[^0-9]", "", settings$pcaComponentsDisplayX))]^2/sum(pca_output$sdev^2), 1)
    var_expl_y <- round(100 * pca_output$sdev[as.numeric(gsub("[^0-9]", "", settings$pcaComponentsDisplayY))]^2/sum(pca_output$sdev^2), 1)

    pcs_df$fill_ <- as.character(pcs_df[, groupingVariable, drop = TRUE])

    theme_set(safe_ggplot_theme(settings$theme))

    plot <- ggplot(pcs_df, aes(
                x = .data[[settings$pcaComponentsDisplayX]],
                y = .data[[settings$pcaComponentsDisplayY]],
                fill = fill_,
                colour = fill_
            )) +
            stat_ellipse(geom = "polygon", alpha = 0.1) +
            geom_point()

    if(isTRUE(settings$displayLoadings)){
        # Extract loadings of the variables
        PCAloadings <- data.frame(Variables = rownames(pca_output$rotation), pca_output$rotation)
        PCAloadings$xend <- PCAloadings[[settings$pcaComponentsDisplayX]] * 50
        PCAloadings$yend <- PCAloadings[[settings$pcaComponentsDisplayY]] * 50
        plot <- plot +
            geom_segment(data = PCAloadings, aes(x = 0, y = 0, xend = xend, yend = yend, fill = NULL), colour = "grey30", linewidth = 0.40, arrow = arrow(length = unit(1/2, "picas"))) +
            annotate("text", x = PCAloadings$xend, y = PCAloadings$yend, label = PCAloadings$Variables)
    }

    plot <- plot +
        scale_colour_discrete(guide = "none") +
        guides(fill = guide_legend(title = "groups")) +
        scale_color_brewer(palette = settings$colorPalette) + 
        theme(text = element_text(size = settings$fontSize), axis.title.x = element_blank(), axis.text.x = element_blank(), axis.ticks.x = element_blank(), legend.position = "top") +
        coord_equal() +
        xlab(paste0(settings$pcaComponentsDisplayX, " (", var_expl_x, "% explained variance)")) +
        ylab(paste0(settings$pcaComponentsDisplayY, " (", var_expl_y, "% explained variance)"))

    return(plot)
}


plot_pca <- function(pcs_df, pca_output, settings) {
    var_expl_x <- round(100 * pca_output$sdev[as.numeric(gsub("[^0-9]", "", settings$pcaComponentsDisplayX))]^2/sum(pca_output$sdev^2), 1)
    var_expl_y <- round(100 * pca_output$sdev[as.numeric(gsub("[^0-9]", "", settings$pcaComponentsDisplayY))]^2/sum(pca_output$sdev^2), 1)

    theme_set(safe_ggplot_theme(settings$theme))

    # plot without grouping variable
    plot <- ggplot(pcs_df, aes(
                x = .data[[settings$pcaComponentsDisplayX]],
                y = .data[[settings$pcaComponentsDisplayY]]
            )) +
            geom_point() + 
            scale_fill_brewer(palette = settings$colorPalette) +
            theme(text = element_text(size = settings$fontSize), axis.title.x = element_blank(), axis.text.x = element_blank(), axis.ticks.x = element_blank()) +
            coord_equal() +
            xlab(paste0(settings$pcaComponentsDisplayX, " (", var_expl_x, "% explained variance)")) +
            ylab(paste0(settings$pcaComponentsDisplayY, " (", var_expl_y, "% explained variance)")) 
    
    return(plot)
}

plot_scree <- function(pca_output, settings) {
    eig <- (pca_output$sdev)^2
    variance <- eig * 100 / sum(eig)
    cumvar <- paste(round(cumsum(variance), 0), "")
    eig_df <- data.frame(eig = eig,
                         PCs = colnames(pca_output$x),
                         cumvar = cumvar)

    theme_set(safe_ggplot_theme(settings$theme))

    plot <- ggplot(eig_df, aes(reorder(PCs, -eig), eig)) +
        geom_bar(stat = "identity") +
        geom_text(label = cumvar, vjust = -0.4) +
        scale_fill_brewer(palette = settings$colorPalette) +
        theme(text = element_text(size = settings$fontSize), axis.title.x = element_blank(), axis.text.x = element_blank(), axis.ticks.x = element_blank()) +
        xlab("PC") +
        ylab("Variances") +
        ylim(0, max(eig_df$eig) * 1.1)

    return(plot)
}


# http://www.opensubscriber.com/message/r-help@stat.math.ethz.ch/7315408.html
# KMO Kaiser-Meyer-Olkin Measure of Sampling Adequacy 
kmo_test <- function(data_correlation) {
    X <- as.matrix(data_correlation)
    if (!is.matrix(X) || nrow(X) < 2L || ncol(X) < 2L || any(!is.finite(X))) {
        return(list(
            overall = NA_real_,
            report = "KMO test could not be computed (correlation matrix contains non-finite values or fewer than 2 variables).",
            individual = NULL,
            AIS = NULL,
            AIR = NULL
        ))
    }

    iX <- MASS::ginv(X)
    diag_iX <- diag(iX)
    if (any(!is.finite(diag_iX)) || any(abs(diag_iX) < .Machine$double.eps)) {
        return(list(
            overall = NA_real_,
            report = "KMO test could not be computed (singular or ill-conditioned correlation matrix).",
            individual = NULL,
            AIS = NULL,
            AIR = NULL
        ))
    }
    S2 <- diag(1 / diag_iX, nrow = nrow(X))

    AIS <- S2 %*% iX %*% S2                      # anti-image covariance matrix
    IS <- X + AIS - 2 * S2                       # image covariance matrix
    diag_AIS <- diag(AIS)
    if (any(!is.finite(diag_AIS)) || any(diag_AIS <= 0)) {
        return(list(
            overall = NA_real_,
            report = "KMO test could not be computed (non-positive anti-image covariance diagonal).",
            individual = NULL,
            AIS = AIS,
            AIR = NULL
        ))
    }
    Dai <- diag(sqrt(diag_AIS), nrow = nrow(X))
    inv_Dai <- MASS::ginv(Dai)
    AIR <- inv_Dai %*% AIS %*% inv_Dai           # anti-image correlation matrix

    a <- apply((AIR - diag(diag(AIR), nrow = nrow(AIR)))^2, 2, sum)
    AA <- sum(a)
    b <- apply((X - diag(nrow(X)))^2, 2, sum)
    BB <- sum(b)
    denom_indiv <- b + a
    MSA <- ifelse(denom_indiv > 0, b / denom_indiv, NA_real_)  # indiv. measures of sampling adequacy
    
    AIR <- AIR - diag(nrow(AIR)) + diag(ifelse(is.finite(MSA), MSA, 0), nrow = nrow(AIR))
    
    kmo <- if ((AA + BB) > 0) BB / (AA + BB) else NA_real_     # overall KMO statistic
    
    # Reporting the conclusion
    if (!is.finite(kmo)) {
        test <- "The KMO test yielded an undefined statistic (matrix may be singular or uncorrelated)."
    } else if (kmo >= 0.00 && kmo < 0.50) {
        test <- "The KMO test yields a degree of common variance unacceptable for FA."
    } else if (kmo >= 0.50 && kmo < 0.60) {
        test <- "The KMO test yields a degree of common variance miserable."
    } else if (kmo >= 0.60 && kmo < 0.70) {
        test <- "The KMO test yields a degree of common variance mediocre."
    } else if (kmo >= 0.70 && kmo < 0.80) {
        test <- "The KMO test yields a degree of common variance middling."
    } else if (kmo >= 0.80 && kmo < 0.90) {
        test <- "The KMO test yields a degree of common variance meritorious."
    } else {
        test <- "The KMO test yields a degree of common variance marvelous."
    }
    
    ans <- list(
        overall = kmo,
        report = test,
        individual = MSA,
        AIS = AIS,
        AIR = AIR
    )
    return(ans)
}
