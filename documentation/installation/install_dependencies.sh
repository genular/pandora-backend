#!/usr/bin/env bash
#
# PANDORA dependencies installation script
#
clear

title="Welcome to PANDORA installation"

## Basic requirements by module
deps_missing=n

declare -A DEPS
DEPS[pandora_api]="php composer git"
DEPS[pandora_cron]="node yarn java git flock gfortran openssl"
DEPS[pandora_plots]="node yarn nginx git"
DEPS[pandora_analysis]="node yarn nginx git"
DEPS[pandora_database]="mysql"
DEPS[pandora_frontend]="node yarn nginx git"

declare -A MODS
MODS[pandora_api]=y
MODS[pandora_cron]=y
MODS[pandora_plots]=y
MODS[pandora_analysis]=y
MODS[pandora_database]=y
MODS[pandora_frontend]=y

## Defaults
declare -A B_CONF
B_CONF[salt]=$(openssl rand -hex 16)
B_CONF[secret]=$(openssl rand -hex 32)
B_CONF[app_key]=$(openssl rand -hex 32)

B_CONF[details_title]="PANDORA"
B_CONF[details_email]="atomic.research.lab@gmail.com"

B_CONF[data_path]="/mnt/data"
B_CONF[runtime_path]="${PANDORA_RUNTIME_PATH:-/mnt/runtime}"

B_CONF[database_host]="localhost"
B_CONF[database_port]=3306
B_CONF[database_user]="genular"
if [ -n "${MYSQL_APP_PASSWORD:-}" ]; then
    B_CONF[database_password]="${MYSQL_APP_PASSWORD}"
elif [ -r /root/.my-app.cnf ]; then
    B_CONF[database_password]=$(sed -n 's/^password=//p' /root/.my-app.cnf | head -n 1)
else
    B_CONF[database_password]="genular"
fi
B_CONF[database_dbname]="genular"

B_CONF[analysis_url]="http://localhost:3012"
B_CONF[plots_url]="http://localhost:3013"
B_CONF[backend_url]="http://localhost:3011"
B_CONF[frontend_url]="http://localhost:3010"

yellow=$(tput setaf 3)
green=$(tput setaf 2)
clear=$(tput sgr0)
red=$(tput setaf 1)
COLUMNS=$(tput cols)

GIT_FRONTEND="https://github.com/genular/pandora.git"
GIT_BACKEND="https://github.com/genular/pandora-backend.git"

## Defaults
GIT_FRONTEND_LOCAL="/var/www/genular/pandora"
GIT_BACKEND_LOCAL="/var/www/genular/pandora-backend"

GITHUB_PAT_TOKEN="$1"
if [ -z "$GITHUB_PAT_TOKEN" ]; then
    GITHUB_PAT_TOKEN=n
fi

node_version=$(node --version)

echo "${green}"
printf "%*s\n" $(((${#title}+$COLUMNS)/2)) "$title"
echo "This script will try to guide you via installation of pandora and all its dependencies."
echo "Please make sure that all dependencies are successfully installed."
echo "==> Nodejs Version: ${node_version}"
echo "${clear}"
echo ""

# -----------------------------------------------------------------------------
# Check OS Type, currently only Linux is supported
# -----------------------------------------------------------------------------
if [[ "$OSTYPE" != "linux-gnu" ]]; then
    echo "${red}[$OSTYPE] not supported. Only linux-gnu is supported by this installation helper.${clear}"
    exit 1
fi

# -----------------------------------------------------------------------------
# => Check what modules we want to have on this machine
# -----------------------------------------------------------------------------
for MODULE in "${!MODS[@]}"; do 
    echo "${yellow}Do you want to host ${MODULE} on this machine? (y/n) Enter y${clear}"
    read -e MODS["$MODULE"]

    if [ "${MODS[$MODULE]}" != y ] || [ "${MODS[$MODULE]}" != n ] ; then
        MODS["$MODULE"]=y
    fi
done

# -----------------------------------------------------------------------------
# => Check main dependencies
# -----------------------------------------------------------------------------
echo "${green}"
echo "Checking dependencies:"
for DEP in "${!DEPS[@]}"; do
    if [ "${MODS[$DEP]}" == y ] ; then

        for DEP_MOD in ${DEPS[$DEP]}; do
            if ! type "$DEP_MOD" > /dev/null; then
              echo "${red}[$DEP] not found: $DEP_MOD${clear}"
              deps_missing=y
            else
                echo "${green}[$DEP] found: $DEP_MOD${clear}"
            fi
        done
    fi
done

echo "${red}Updating APT${clear}";
sudo apt-get update
lsb_release -a

## Check specific dependencies
if [ "${MODS[pandora_cron]}" == y ] ; then
    check_blas=$(ldconfig -p | grep openblas)
    if [ -z "$check_blas" ] ; then
        install_dep=n
        echo "${red}OpenBLAS is probably missing. OpenBLAS, ATLAS or MKL package or needed. Should we try to install OpenBLAS now? (y/n) Enter y${clear}";
        read -e install_dep
        if [ "${install_dep}" == "" ] ; then
            install_dep=y
        fi
        if [ "$install_dep" == y ] ; then
            sudo apt-get install libopenblas-dev
        else
            echo "${red}Please install this dependency manually${clear}";
            exit 1
        fi
    fi

    check_opencv=$(ldconfig -p | grep opencv)
    if [ -z "$check_opencv" ] ; then
        install_dep=n
        echo "${red}OpenCV is probably missing. Should we try to install it now? (y/n) Enter y${clear}";
        read -e install_dep
        if [ "${install_dep}" == "" ] ; then
            install_dep=y
        fi
        if [ "$install_dep" == y ] ; then
            sudo apt-get install libopencv-dev
        else
            echo "${red}Please install this dependency manually${clear}";
            exit 1
        fi
    fi

    check_libssl=$(ldconfig -p | grep libssl)
    if [ -z "$check_libssl" ] ; then
        install_dep=n
        echo "${red}libssl is probably missing. Should we try to install it now? (y/n) Enter y${clear}";
        read -e install_dep
        if [ "${install_dep}" == "" ] ; then
            install_dep=y
        fi
        if [ "$install_dep" == y ] ; then
            sudo apt-get install libssl-dev
        else
            echo "${red}Please install this dependency manually${clear}";
            exit 1
        fi
    fi

    sudo apt-get install libssh2-1-dev
    ## check_libssh=$(ldconfig -p | grep libssh)
    ## if [ -z "$check_libssh" ] ; then
    ##     install_dep=n
    ##     echo "${red}libssh is probably missing. Should we try to install it now? (y/n) Enter y${clear}";
    ##     read -e install_dep
    ##     if [ "${install_dep}" == "" ] ; then
    ##         install_dep=y
    ##     fi
    ##     if [ "$install_dep" == y ] ; then
    ##         sudo apt-get install libssh2-1-dev
    ##     else
    ##         echo "${red}Please install this dependency manually${clear}";
    ##         exit 1
    ##     fi
    ## fi

    ## check_libmariadbclient=$(ldconfig -p | grep libmariadbclient)
    ## if [ -z "$check_libmariadbclient" ] ; then
    ##     install_dep=n
    ##     echo "${red}libmariadbclient-dev is probably missing. Should we try to install it now? (y/n) Enter y${clear}";
    ##     read -e install_dep
    ##     if [ "${install_dep}" == "" ] ; then
    ##         install_dep=y
    ##     fi
    ##     if [ "$install_dep" == y ] ; then
    ##         apt-get install libmariadb-dev-compat
    ##         apt-get install libmariadb-dev
    ##     else
    ##         echo "${red}Please install this dependency manually${clear}";
    ##         exit 1
    ##     fi
    ## fi

    check_libxml2=$(ldconfig -p | grep libxml2)
    if [ -z "$check_libxml2" ] ; then
        install_dep=n
        echo "${red}libxml2 is probably missing. Should we try to install it now? (y/n) Enter y${clear}";
        read -e install_dep
        if [ "${install_dep}" == "" ] ; then
            install_dep=y
        fi
        if [ "$install_dep" == y ] ; then
            sudo apt-get install libxml2-dev
        else
            echo "${red}Please install this dependency manually${clear}";
            exit 1
        fi
    fi

    ## Install salmon
    ## cd /tmp
    ## wget https://github.com/COMBINE-lab/salmon/releases/download/v1.9.0/salmon-1.9.0_linux_x86_64.tar.gz
    ## sudo tar xvzf salmon-1.9.0_linux_x86_64.tar.gz -C /usr/src
    ## sudo mv /usr/src/salmon-1.9.0_linux_x86_64 /usr/src/salmon
    ## sudo ln -s /usr/src/salmon/bin/salmon /usr/bin/salmon

    ## cd /usr/src/salmon

    ## sudo mkdir -p /usr/src/salmon/index/human
    ## ## sudo mkdir -p /usr/src/salmon/index/mouse
    ## sudo chmod -R 777 /usr/src/salmon/index

    ## sudo mkdir -p /usr/src/salmon/index_processed/human
    ## ## sudo mkdir -p /usr/src/salmon/index_processed/mouse
    ## sudo chmod 777 -R /usr/src/salmon/index_processed

    ## cd /usr/src/salmon/index/human
    ## wget ftp://ftp.ensembl.org/pub/current_fasta/homo_sapiens/cdna/Homo_sapiens.GRCh38.cdna.all.fa.gz
    ## wget ftp://ftp.ensembl.org/pub/current_fasta/homo_sapiens/ncrna/Homo_sapiens.GRCh38.ncrna.fa.gz
    ## cat Homo_sapiens.GRCh38.cdna.all.fa.gz Homo_sapiens.GRCh38.ncrna.fa.gz > Homo_sapiens.GRCh38.rna.fa.gz
    ## rm Homo_sapiens.GRCh38.ncrna.fa.gz
    ## rm Homo_sapiens.GRCh38.cdna.all.fa.gz


    ## ## cd /usr/src/salmon/index/mouse
    ## ## wget https://ftp.ensembl.org/pub/current_fasta/mus_musculus/cdna/Mus_musculus.GRCm39.cdna.all.fa.gz

    ## salmon index --threads 64 --transcripts /usr/src/salmon/index/human/Homo_sapiens.GRCh38.cdna.all.fa.gz --index /usr/src/salmon/index_processed/human
    ## ## salmon index --threads 64 --transcripts /usr/src/salmon/index/mouse/Mus_musculus.GRCm39.cdna.all.fa.gz --index /usr/src/salmon/index_processed/mouse

    ## sudo rm -Rf /usr/src/salmon/index/human
    ## ## sudo rm -Rf /usr/src/salmon/index/mouse
    
fi

if [ "${MODS[pandora_cron]}" == y ] || [ "${MODS[pandora_plots]}" == y ] || [ "${MODS[pandora_analysis]}" == y ] ; then
    ## System libraries for svglite, systemfonts, ragg, curl, and SVG rasterization
    sudo apt-get install libfontconfig1-dev libfreetype-dev libfribidi-dev libharfbuzz-dev libcairo2-dev libcurl4-openssl-dev librsvg2-bin
fi

echo "${clear}"

if [ "$deps_missing" == y ] ; then
    echo "Please install missing dependencies first, and re-run this script. Exiting..";
    exit 1
fi

# -----------------------------------------------------------------------------
# => Install R by version and its dependencies from source
# -----------------------------------------------------------------------------
if [ "${MODS[pandora_cron]}" == y ] || [ "${MODS[pandora_plots]}" == y ] || [ "${MODS[pandora_analysis]}" == y ] ; then

    r_installed=y
    install_r=n

    if ! type "R" > /dev/null; then
      r_installed=n
    fi

    if [ "${r_installed}" == n ] ; then
        echo "${yellow}Do you want to install R or its dependencies? (y/n) Enter y${clear}"
        read -e install_r
        if [ "${install_r}" == "" ] ; then
            install_r=y
        fi
    else
        echo "${yellow}R installation found on system. Do you want to install another R version? (y/n) Enter n${clear}"
        read -e install_r
        if [ "${install_r}" == "" ] ; then
            install_r=n
        fi
    fi

    echo ""

    if [ "$install_r" == y ] ; then

        # echo "${yellow}Enabling Source code repositories in /etc/apt/sources.list${clear}"
        # sudo sed -Ei 's/^# deb-src /deb-src /' /etc/apt/sources.list

        sudo apt-get update

        echo "${yellow}Should we build essential package dependencies? (y/n) Enter y${clear}"
        read -e build_deps
        if [ "${build_deps}" == "" ] ; then
            build_deps=y
        fi
        if [ "$build_deps" == y ] ; then
            ## Get some libraries and other utilities
            sudo apt-get install build-essential
            ## (configure: error: missing required header GL/gl.h) in some R cron libs
            sudo apt-get install libglu1-mesa-dev freeglut3-dev mesa-common-dev
        fi

        echo "${yellow}Should we try to build R specific dependencies? (y/n) Enter y${clear}"
        read -e build_deps
        if [ "${build_deps}" == "" ] ; then
            build_deps=y
        fi
        if [ "$build_deps" == y ] ; then
            ## Build R dependencies
            sudo apt-get build-dep r-base
        fi


        # accept the name of our website
        echo "${yellow}R Version (eg. 4.4.1) Enter 4.4.1${clear}"
        read -e R_VERSION

        if [ "${R_VERSION}" == "" ] ; then
            R_VERSION="4.4.1"
        fi

        echo ""

        if [ "$R_VERSION" != n ] ; then
            
            R_URL="https://cloud.r-project.org/src/base/R-4/R-${R_VERSION}.tar.gz"

            if curl --head --fail --silent "$R_URL" >/dev/null; then
                echo "R Download file found on: $R_URL"
            else
                R_URL="https://cloud.r-project.org/src/base/R-4/R-4.4.1.tar.gz"
                echo "R Download file not found, fallback to default 4.4.1: $R_URL"
            fi

            # Create temporary directory
            mkdir -p "$HOME/R_tmp"
            cd "$HOME/R_tmp" || exit 1

            wget $R_URL
            tar xvzf R-${R_VERSION}.tar.gz
            rm R-${R_VERSION}.tar.gz

            # Configure and make
            cd R-${R_VERSION} || exit 1
            ./configure --prefix=/usr/local/R/${R_VERSION} --enable-R-shlib --with-blas --with-lapack
            make -j"$(nproc)"
            sudo make install

            # Cleanup
            cd ../.. || exit 1
            rm -rf "$HOME/R_tmp"

            # Create symbolic links to the installed version
            sudo ln -s /usr/local/R/${R_VERSION}/bin/R /usr/bin/R-${R_VERSION}
            sudo ln -s /usr/local/R/${R_VERSION}/bin/Rscript /usr/bin/Rscript-${R_VERSION}

            # Adjust permissions
            sudo chmod o+w /usr/local/R/${R_VERSION}/lib64/R/library && sudo chmod o+w /usr/local/R/${R_VERSION}/lib64/R/doc -R
            sudo chmod o+w /usr/local/R/${R_VERSION}/lib/R/library && sudo chmod o+w /usr/local/R/${R_VERSION}/lib/R/doc -R

            # Set as default system version
            install_r_default=y
            echo "${yellow}Do you want set this R version as default system one? (y/n) Enter y${clear}"
            read -e install_r_default

            if [ "${install_r_default}" == "" ] ; then
                install_r_default=y
            fi

            echo ""
            if [ "$install_r_default" == y ] ; then
                sudo ln -s /usr/bin/R-${R_VERSION} /usr/bin/R
                sudo ln -s /usr/bin/Rscript-${R_VERSION} /usr/bin/Rscript
            fi

            ## Configure R with system java
            ## Should we also set java home?: 
            ## https://gist.githubusercontent.com/djangofan/5526565/raw/b6425dba457bdbad63604b571efe85b1b3716dd4/java-setup.sh
            echo "${yellow}Configuring JAVA to work with R${clear}"
            sudo R CMD javareconf

            echo "${green}"
            echo "================================================================="
            echo ""
            echo "R Installation is complete"
            echo ""
            echo "Version: $R_VERSION"
            echo "Prefix: /usr/local/R/$R_VERSION"
            echo ""
            echo "Please make sure that environmental variables: JAVA_HOME & LD_LIBRARY_PATH are set properly."
            echo "================================================================="
            echo "${clear}"
        fi
    fi

    # -----------------------------------------------------------------------------
    # => Install global node packages
    # -----------------------------------------------------------------------------
    echo "${yellow}Do you want to install global pm2 process manager and svgo package? (y/n) Enter y${clear}"
    read -e install_node_deps
    if [ "${install_node_deps}" == "" ] ; then
        install_node_deps=y
    fi
    echo ""

    if [ "$install_node_deps" == y ] ; then
        yarn global add pm2@latest
        echo "${yellow}pm2 installation is complete.${clear}"

        yarn global add svgo
        echo "${yellow}svgo installation is complete.${clear}"
    fi


    # -----------------------------------------------------------------------------
    # => Install R packages
    # -----------------------------------------------------------------------------
    echo "${yellow}Do you want to install main PANDORA dependencies? (y/n) Enter y${clear}"
    read -e install_rdep
    if [ "${install_rdep}" == "" ] ; then
        install_rdep=y
    fi
    echo ""

    if [ "${GITHUB_PAT_TOKEN}" != "n" ]; then
        
        export GITHUB_PAT=$GITHUB_PAT_TOKEN
        export R_HOME=$(sudo R RHOME)

        # Append GITHUB_PAT to the system-wide Renviron file for environment variable
        echo "GITHUB_PAT=$GITHUB_PAT" | sudo tee -a "$R_HOME/etc/Renviron" >/dev/null

        # Append GITHUB_PAT to the local user-specific Renviron file
        echo "GITHUB_PAT=$GITHUB_PAT" | sudo tee -a "/home/genular/.Renviron" >/dev/null

        # Add CRAN mirror to the system-wide Rprofile.site for R configuration
        echo 'local({r <- getOption("repos"); r["CRAN"] <- "https://cloud.r-project.org"; options(repos = r)})' | sudo tee -a "$R_HOME/etc/Rprofile.site" >/dev/null

        # Leave TZ unset in Renviron so R follows the host OS timezone (/etc/localtime) automatically

        # Confirm addition
        echo -e "\e[32m==========> GitHub PAT token and CRAN mirror set in R environment \e[0m"
    fi

    if [ "$install_rdep" == y ] ; then
        echo "${green}}==========> Installing shared dependencies${clear}"

        R_HOME_DIR="$(sudo R RHOME)"
        if [ -n "$R_HOME_DIR" ] && [ -d "$R_HOME_DIR/etc" ] && ! grep -q 'PANDORA_NCPUS_DEFAULT' "$R_HOME_DIR/etc/Rprofile.site" 2>/dev/null; then
            echo 'options(Ncpus = max(1L, parallel::detectCores() - 1L)) # PANDORA_NCPUS_DEFAULT' | sudo tee -a "$R_HOME_DIR/etc/Rprofile.site" >/dev/null
        fi

        if [ "${R_VERSION}" == "4.4.1" ] ; then
            sudo Rscript -e "options(Ncpus = max(1L, parallel::detectCores() - 1L)); install.packages('stringi', configure.args='--disable-pkg-config', repos='https://cloud.r-project.org')"
        fi

        sudo Rscript -e "install.packages('remotes', repos = 'https://cloud.r-project.org/')"

        sudo Rscript -e "remotes::install_github('r-lib/usethis')"
        sudo Rscript -e "remotes::install_github('r-lib/devtools')"

        if [ "${GITHUB_PAT_TOKEN}" != "n" ] ; then
            sudo Rscript -e "usethis::use_git_config(user.name = 'LogIN-', user.email = 'atomic.research.lab@gmail.com')"

            echo -e "machine github.com\nlogin $GITHUB_PAT_TOKEN\npassword x-oauth-basic" | sudo tee "/home/genular/.netrc" >/dev/null
            sudo chmod 600 "/home/genular/.netrc"  # Ensure file is only accessible by the user
            sudo chown genular:genular "/home/genular/.netrc"  # Change ownership to genular user
        fi

        if [ "${R_VERSION}" == "3.6.3" ] ; then
            ## New foreign package is only available for R > 4
            sudo Rscript -e "remotes::install_github('hojsgaard/pbkrtest@48c9a6f76037abbe8bdba1cebab4d85d601103d9')"
            sudo Rscript -e "remotes::install_github('cran/foreign@726985b019b3d18b353f387c1211e5b147e97f71')"
            sudo Rscript -e "devtools::install_github('harrelfe/Hmisc')"
            sudo Rscript -e "devtools::install_github('astamm/nloptr@d3a894019d16738915fe561b56388533cb48f03a')"
            sudo Rscript -e "devtools::install_github('cran/car')"
            sudo Rscript -e "devtools::install_github('husson/FactoMineR@3190c5d0ccb54b220e4e7b0b93713662c3bf55e0')"

            sudo Rscript -e "devtools::install_github('cran/rstatix')"
            sudo Rscript -e "devtools::install_github('kassambara/ggpubr@2ad5180bc85e39091cd72659df730df011c7e62e')"
        else
            sudo Rscript -e "remotes::install_github('cran/foreign')"
            sudo Rscript -e "devtools::install_github('harrelfe/Hmisc')"
            sudo Rscript -e "devtools::install_github('astamm/nloptr')"
            sudo Rscript -e "devtools::install_github('husson/FactoMineR')"  
        fi
        ## Markdown package
        sudo Rscript -e "install.packages('markdown', repos='https://cloud.r-project.org')"

        ## server/backend/public/assets/datasets/Rdatasets.R
        sudo Rscript -e "devtools::install_github('trinker/pacman')"

        ## This package is not yet on CRAN. To install the latest development version you can install from the cloudyr drat repository:
        sudo Rscript -e "install.packages('aws.s3', repos = c('cloudyr' = 'http://cloudyr.github.io/drat'))"
        sudo Rscript -e "install.packages(c('BiocManager', 'plumber', 'config', 'DBI', 'pool', 'urltools', 'RMySQL', 'RMariaDB', 'PKI', 'data.table', 'RCurl', 'mime', 'reshape2', 'plyr', 'hablar'), repos='https://cloud.r-project.org')"
        sudo Rscript -e "options(Ncpus = max(1L, parallel::detectCores() - 1L)); pkgs <- c('svglite', 'systemfonts', 'ragg', 'vegan', 'filelock', 'irlba', 'RSpectra', 'matrixStats', 'processx'); missing <- pkgs[!vapply(pkgs, requireNamespace, logical(1), quietly = TRUE)]; if (length(missing) > 0L) install.packages(missing, repos = 'https://cloud.r-project.org')"
        

        ## Check some shared deps
        if [ "${MODS[pandora_plots]}" == y ] || [ "${MODS[pandora_cron]}" == y ] ; then
            sudo Rscript -e "install.packages(c('R.utils'), repos='https://cloud.r-project.org')"
            sudo Rscript -e "install.packages(c('tidyverse'), repos = 'https://cloud.r-project.org/')"
        fi

        if [ "${MODS[pandora_analysis]}" == y ] ; then
            echo "${green}==========> Installing ANALYSIS server dependencies${clear}"
            sudo Rscript -e "BiocManager::install('impute', update = FALSE, ask = FALSE)"
            sudo Rscript -e "install.packages(c('samr'), repos='https://cloud.r-project.org')"
            # sudo Rscript -e "devtools::install_github('catboost/catboost', subdir = 'catboost/R-package', args=c('--no-multiarch', '--no-test-load'))"
            sudo Rscript -e "devtools::install_url('https://github.com/catboost/catboost/releases/download/v0.22/catboost-R-Linux-0.22.tgz', INSTALL_opts = c('--no-multiarch', '--no-test-load'))"

        fi

        if [ "${MODS[pandora_plots]}" == y ] ; then
            echo "${green}==========> Installing PLOTS server dependencies${clear}"
            ## We need caret package to calculate resamples and display some of the plots in plots API
            sudo Rscript -e "install.packages('caret', dependencies=TRUE, repos='https://cloud.r-project.org')"
            
            ## Make sure we have Pandoc, prettydoc and seriation for vignettes
            sudo Rscript -e "install.packages('prettydoc', repos='https://cloud.r-project.org')"
            sudo Rscript -e "install.packages('seriation', repos='https://cloud.r-project.org')"
            
            sudo Rscript -e "devtools::install_github('raivokolde/pheatmap')"
            sudo Rscript -e "install.packages(c('ggplot2', 'lattice', 'RColorBrewer', 'dbscan'), repos='https://cloud.r-project.org')"
            
            if [ "${R_VERSION}" == "3.6.3" ] ; then
                ## New XML package is only available for R > 4
                sudo Rscript -e "remotes::install_github('cran/XML@7ab4aa451639a5b2fc73eb370b6d339d4f4c4979')"
            else
                sudo Rscript -e "remotes::install_github('cran/XML')"
            fi

            sudo Rscript -e "install.packages('gridSVG', repos='http://R-Forge.R-project.org')"
            sudo Rscript -e "devtools::install_github('sachsmc/plotROC')"
            
            ## lares package not used?
            sudo Rscript -e "devtools::install_github('laresbernardo/lares')"

            sudo Rscript -e "devtools::install_github('rapporter/pander')"  
            sudo Rscript -e "devtools::install_github('dcomtois/summarytools')"

            sudo Rscript -e "install.packages(c('psych'), repos = 'https://cloud.r-project.org/')"

            if [ "${R_VERSION}" == "3.6.3" ] ; then
                ## New XML package is only available for R > 4
                sudo Rscript -e "remotes::install_github('cran/FNN@341686cc1bfcff529c6192b4145b6e6fcbf98f70')"
            else
                sudo Rscript -e "install.packages(c('FNN'), repos = 'https://cloud.r-project.org/')"
            fi

            if [ "${R_VERSION}" == "3.6.3" ] ; then
                ## New XML package is only available for R > 4
                sudo Rscript -e "remotes::install_github('jlmelville/uwot@172a55ac7ae3e4ab01cc3d2fc8c52e87dc5d07dd')"
            else
                sudo Rscript -e "devtools::install_github('jlmelville/uwot', dependencies = TRUE)"
            fi

            ## UMAP
            sudo Rscript -e "install.packages(c('RcppAnnoy', 'RcppHNSW', 'rnndescent', 'Polychrome'))"

            sudo Rscript -e "devtools::install_github('kassambara/factoextra')"

            sudo Rscript -e "install.packages(c('mclust', 'fpc', 'Rtsne', 'igraph', 'summarytools'), repos = 'https://cloud.r-project.org/')" 
            
            ## Install ffbase tabplot dep
            sudo Rscript -e "devtools::install_github('edwindj/ffbase', subdir='pkg')"
            sudo Rscript -e "devtools::install_github('mtennekes/tabplot')"

            sudo Rscript -e "devtools::install_github('ggobi/ggally')"
            sudo Rscript -e "install.packages(c('iml', 'pdp', 'lime', 'import', 'yaImpute', 'partykit', 'viridis', 'viridisLite', 'ggrepel', 'patchwork'), repos = 'https://cloud.r-project.org/')"
        fi

        if [ "${MODS[pandora_cron]}" == y ] ; then
            echo "${green}==========> Installing CRON server dependencies${clear}"
            ## Shared cron deps
            sudo Rscript -e "install.packages(c('doMC'), repos='https://cloud.r-project.org')"
            ## For R version 3.5.1
            if [ "${R_VERSION}" == "3.5.1" ] ; then
                sudo Rscript -e "install.packages('https://cran.r-project.org/src/contrib/Archive/caTools/caTools_1.17.1.4.tar.gz', repos=NULL, type='source')"
            else
                sudo Rscript -e "devtools::install_github('spluque/caTools')"
            fi
            ## Try to compile this caret dependencies from github directly
            sudo Rscript -e "devtools::install_github('cran/gplots')"
            sudo Rscript -e "devtools::install_github('cran/ROCR')"
            sudo Rscript -e "devtools::install_github('yanyachen/MLmetrics')"



            sudo Rscript -e "devtools::install_github('dashaub/supervisedPRIM')"
            
            ## bartMachine dependencies
            if [ "${R_VERSION}" == "3.6.3" ] ; then
                ## randomForest is available only for R > 4
                sudo Rscript -e "remotes::install_github('cran/randomForest@bd3509cdc08aa7cd23495f836bbccbc5e4c4ea1b')"
            else
                sudo Rscript -e "remotes::install_github('cran/randomForest')"
            fi
            sudo Rscript -e "install.packages(c('car', 'missForest'), repos='https://cloud.r-project.org')"
            

            ## Install plsRglm from github
            sudo Rscript -e "devtools::install_github('fbertran/plsRglm')"

            ## Maybe we already installed "caret" in step before (plots)
            ## "caret" dependencies
            if [ "${R_VERSION}" == "3.6.3" ] ; then
                ## fastICA is available only for R > 4
                sudo Rscript -e "remotes::install_github('cran/fastICA@85a936d75b17334bf073d27fe3614c83e9cbe875')"
            else
                sudo Rscript -e "remotes::install_github('cran/fastICA')"
            fi
            sudo Rscript -e "install.packages('caret', dependencies=TRUE, repos='https://cloud.r-project.org')"

            ## Classification algorithms
            sudo Rscript -e "install.packages(c('PRROC', 'ada', 'adabag', 'fastAdaboost', 'bnclassify', 'kohonen', 'bartMachine', 'arm', 'binda', 'bst', 'C50', 'rrcov', 'deepboost', 'deepnet', 'kerndwd', 'evtree', 'extraTrees', 'frbs', 'mboost', 'xgboost', 'wsrf', 'VGAM', 'LiblineaR', 'sparseLDA', 'snn', 'sdwd', 'sda', 'rrcovHD', 'h2o', 'glmnet', 'hda', 'HDclassif', 'RWeka', 'kknn', 'HiDimDA', 'RSNNS', 'keras', 'monmlp', 'msaenet', 'rrlda', 'RRF', 'rpartScore', 'rotationForest', 'rocc', 'robustDA', 'rFerns', 'Rborist', 'randomGLM', 'protoclass', 'supervisedPRIM', 'stepPlr', 'penalizedLDA', 'partDSA', 'obliqueRF', 'ordinalNet', 'nodeHarvest', 'naivebayes'), repos='https://cloud.r-project.org')"
            sudo Rscript -e "install.packages('CHAID', repos='http://R-Forge.R-project.org')"
            
            sudo Rscript -e "install.packages('mboost', repos='http://R-Forge.R-project.org')"

            ## Set specific version
            sudo Rscript -e "BiocManager::install(version = '3.9', ask = FALSE, force = TRUE)"
            sudo Rscript -e "BiocManager::install('vbmp', version = '3.9', update = FALSE, ask = FALSE)"
            sudo Rscript -e "BiocManager::install('gpls', version = '3.9', update = FALSE, ask = FALSE)"
            sudo Rscript -e "BiocManager::install('logicFS', version = '3.9', update = FALSE, ask = FALSE)"
            sudo Rscript -e "devtools::install_github(c('cran/adaptDA', 'ramhiser/sparsediscrim', 'cran/elmNN', 'rstudio/tensorflow'))"

            sudo Rscript -e "install.packages('Rcpp', repos='https://RcppCore.github.io/drat')"
            sudo Rscript -e "remotes::install_github('cran/FCNN4R')"

            if [ "${R_VERSION}" == "3.6.3" ] ; then
                sudo Rscript -e "devtools::install_github('taiyun/corrplot@bae0207d7560f1afc3e6ba640f7c6924dcba3c66')"
            else
                sudo Rscript -e "devtools::install_github('taiyun/corrplot')"
            fi
            
            echo "${yellow}}==========> Trying to install TensorFlow${clear}"
            echo ""
            ## Install tensorflow requirements
            ## Install pip and virtualenv for Python 2 
            sudo apt-get install python3-pip python3-virtualenv python3-venv
            ## https://tensorflow.rstudio.com/tensorflow/reference/install_tensorflow.html
            sudo Rscript -e "tensorflow::install_tensorflow(method='auto')"
        fi 

        ## PHP Back-end environment
        if [ "${MODS[pandora_api]}" == y ] ; then
            echo "${yellow}}==========> Trying to install pandas${clear}"
            echo ""
            ## Install pandas requirements
            sudo apt-get install python3-pandas

            sudo update-alternatives --install /usr/bin/python python /usr/bin/python3.11 1
            # Optional dependencies for python-pandas
            #     python-pandas-datareader: pandas.io.data replacement (recommended)
            #     python-numexpr: needed for accelerating certain numerical operations (recommended)
            #     python-bottleneck: needed for accelerating certain types of nan evaluations (recommended)
            #     python-beautifulsoup4: needed for read_html function [installed]
            #     python-jinja: needed for conditional HTML formatting [installed]
            #     python-pyqt5: needed for read_clipboard function (only one needed) [installed]
            #     python-pytables: needed for HDF5-based storage
            #     python-sqlalchemy: needed for SQL database support [installed]
            #     python-scipy: needed for miscellaneous statistical functions
            #     python-xlsxwriter: alternative Excel XLSX output
            #     python-blosc: for msgpack compression using blosc
            #     python-html5lib: needed for read_hmlt function (and/or python-lxml) [installed]
            #     python-lxml: needed for read_html function (and/or python-html5lib) [installed]
            #     python-matplotlib: needed for plotting
            #     python-openpyxl: needed for Excel XLSX input/output [installed]
            #     python-psycopg2: needed for PostgreSQL engine for sqlalchemy
            #     python-pymysql: needed for MySQL engine for sqlalchemy
            #     python-qtpy: needed for read_clipboard function (only one needed)
            #     python-tabulate: needed for printing in Markdown-friendly format
            #     python-fsspec: needed for handling files aside from local and HTTP
            #     xclip: needed for read_clipboard function (only one needed)
            #     python-xlrd: needed for Excel XLS input [installed]
            #     python-xlwt: needed for Excel XLS output
        fi
    fi
fi


# -----------------------------------------------------------------------------
# => Clone PANDORA front-end from git
# -----------------------------------------------------------------------------
echo "${yellow}Now when all dependencies are set lets configure system${clear}"
echo ""

if [ "${MODS[pandora_frontend]}" == y ] ; then

    echo "${yellow}Do you want to clone pandora-frontend repository? (y/n) Enter y${clear}"
    read -e clone_frontend
    if [ "${clone_frontend}" == "" ] ; then
        clone_frontend=y
    fi
    echo ""

    if [ "$clone_frontend" == y ] ; then
        echo "${yellow}Path to frontend root directory? (path/n) Enter default${clear}"
        echo "${yellow}eg. /var/www/genular/pandora${clear}"
        read -e GIT_FRONTEND_LOCAL

        if [ "${GIT_FRONTEND_LOCAL}" == "" ] ; then
            ## TODO: TESTING
            sudo mkdir -p "/var/www/genular"
            sudo chown $USER "/var/www/genular"

            GIT_FRONTEND_LOCAL="/var/www/genular/pandora"
        fi
        
        echo ""

        if [ "$GIT_FRONTEND_LOCAL" != n ] ; then
            ## make sure that directory doesn't exist
            if [ ! -d "$GIT_FRONTEND_LOCAL" ]; then
                git clone --recursive $GIT_FRONTEND "$GIT_FRONTEND_LOCAL"
                cd "$GIT_FRONTEND_LOCAL" || exit 1

                git checkout master
                git pull origin master --rebase

                echo ""
                echo "${red}Installing front-end dependencies${clear}"
                yarn install

                echo "${red}Setting basic configuration files in './config' directory${clear}"

                ## Configure front-end configuration files
                cd "$GIT_FRONTEND_LOCAL/config" || exit 1
                cp env_development.example.json env_development.json
                cp env_production.example.json env_production.json

                sed -i 's|"frontend": "PLACEHOLDER"|"frontend": "'"${B_CONF[frontend_url]}"'"|g' "env_development.json"
                sed -i 's|"backend": "PLACEHOLDER"|"backend": "'"${B_CONF[backend_url]}"'"|g' "env_development.json"
                sed -i 's|"homepage": "PLACEHOLDER"|"homepage": "'"${B_CONF[frontend_url]}"'"|g' "env_development.json"

                sed -i 's|"frontend": "PLACEHOLDER"|"frontend": "'"${B_CONF[frontend_url]}"'"|g' "env_production.json"
                sed -i 's|"backend": "PLACEHOLDER"|"backend": "'"${B_CONF[backend_url]}"'"|g' "env_production.json"
                sed -i 's|"homepage": "PLACEHOLDER"|"homepage": "'"${B_CONF[frontend_url]}"'"|g' "env_production.json"

                ## Compile statically for web
                cd "$GIT_FRONTEND_LOCAL" || exit 1
                echo "${yellow}Building static front-end files, please wait. (yarn run webpack:web:prod)${clear}"
                yarn run webpack:web:prod

                sudo chown -hR $USER:www-data "/var/www/genular"

            else
                echo "${red}Directory already exist, stopping, please clone it manually: $GIT_FRONTEND_LOCAL ${clear}"
            fi
        fi
    fi
fi
# -----------------------------------------------------------------------------
# => Clone PANDORA backend-end from git
# -----------------------------------------------------------------------------
if [ "${MODS[pandora_api]}" == y ] || [ "${MODS[pandora_cron]}" == y ] || [ "${MODS[pandora_plots]}" == y ] || [ "${MODS[pandora_analysis]}" == y ] ; then

    echo "${yellow}Do you want to clone pandora-backend repository? (y/n) Enter y${clear}"
    read -e clone_backend
    if [ "${clone_backend}" == "" ] ; then
        clone_backend=y
    fi
    echo ""

    ## Needed for rsvg-convert: svg => png
    apt-get install libxml2-dev librsvg2-bin

    if [ "$clone_backend" == y ] ; then
        echo "${yellow}Please enter path to backend root directory? (path/n) Enter default${clear}"
        echo "${yellow}eg. /var/www/genular/pandora-backend${clear}"
        read -e GIT_BACKEND_LOCAL

        if [ "${GIT_BACKEND_LOCAL}" == "" ] ; then
            ## TODO: TESTING
            sudo mkdir -p "/var/www/genular"
            sudo chown $USER "/var/www/genular"
            
            GIT_BACKEND_LOCAL="/var/www/genular/pandora-backend"
        fi

        echo ""

        if [ "$GIT_BACKEND_LOCAL" != n ] ; then
            ## make sure that directory doesn't exist
            if [ ! -d "$GIT_BACKEND_LOCAL" ]; then
                git clone --recursive $GIT_BACKEND "$GIT_BACKEND_LOCAL"
                cd "$GIT_BACKEND_LOCAL" || exit 1
                
                git checkout master
                git pull origin master --rebase

                cp config.example.yml config.yml
                chmod 0640 config.yml
                sudo chown "$USER:www-data" config.yml
                cp ecosystem.config.example.js ecosystem.config.js

                sed -i 's|const backendPath = PLACEHOLDER|const backendPath = '"\"$GIT_BACKEND_LOCAL\""'|g' "ecosystem.config.js"

                sed -i 's|title: PLACEHOLDER|title: '"\"${B_CONF[details_title]}\""'|g' "config.yml"
                sed -i 's|email: PLACEHOLDER|email: '"\"${B_CONF[details_email]}\""'|g' "config.yml"
                sed -i 's|salt: PLACEHOLDER|salt: '"\"${B_CONF[salt]}\""'|g' "config.yml"
                
                sed -i 's|secret: SECRET_PLACEHOLDER|secret: '"\"${B_CONF[secret]}\""'|g' "config.yml"
                sed -i 's|app_key: ""|app_key: '"\"${B_CONF[app_key]}\""'|' "config.yml"
                sed -i 's|runtime_path: ""|runtime_path: '"\"${B_CONF[runtime_path]}\""'|' "config.yml"
                sed -i 's|data_path: PLACEHOLDER|data_path: '"\"${B_CONF[data_path]}\""'|g' "config.yml"

                sed -i 's|host: PLACEHOLDER|host: '"\"${B_CONF[database_host]}\""'|g' "config.yml"
                sed -i 's|port: PLACEHOLDER|port: '"${B_CONF[database_port]}"'|g' "config.yml"
                sed -i 's|user: PLACEHOLDER|user: '"\"${B_CONF[database_user]}\""'|g' "config.yml"
                sed -i 's|password: PLACEHOLDER|password: '"\"${B_CONF[database_password]}\""'|g' "config.yml"
                sed -i 's|dbname: PLACEHOLDER|dbname: '"\"${B_CONF[database_dbname]}\""'|g' "config.yml"

                sed -i 's|url: PLACEHOLDER_ANALYSIS_URL|url: '"\"${B_CONF[analysis_url]}\""'|g' "config.yml"
                sed -i 's|url: PLACEHOLDER_PLOTS_URL|url: '"\"${B_CONF[plots_url]}\""'|g' "config.yml"
                sed -i 's|url: PLACEHOLDER_BACKEND_URL|url: '"\"${B_CONF[backend_url]}\""'|g' "config.yml"
                sed -i 's|url: PLACEHOLDER_FRONTEND_URL|url: '"\"${B_CONF[frontend_url]}\""'|g' "config.yml"


                cd server/backend/ || exit 1

                chmod 0755 "$GIT_BACKEND_LOCAL/server/backend/public"
                chmod 2775 "$GIT_BACKEND_LOCAL/server/backend/public/assets"

                echo "${red}Installing dependencies..${clear}"
                echo ""
                /usr/bin/php8.2 /usr/local/bin/composer install --no-dev --ignore-platform-reqs

                ## Create logs directory
                mkdir -p "$GIT_BACKEND_LOCAL/server/backend/source/logs"
                touch "$GIT_BACKEND_LOCAL/server/backend/source/logs/pandora.log"
                chmod 2770 "$GIT_BACKEND_LOCAL/server/backend/source/logs"
                chmod 0660 "$GIT_BACKEND_LOCAL/server/backend/source/logs/pandora.log"
                
                chmod 0750 "$GIT_BACKEND_LOCAL/server/backend/public/downloads"

                ## Ensure R/PM2/cron worker user belongs to www-data and set default ACLs so PHP-FPM (www-data)
                ## directories created for newly registered multi-user accounts remain writable by R workers.
                sudo usermod -aG www-data "$USER" 2>/dev/null || true
                mkdir -p "$GIT_BACKEND_LOCAL/server/backend/source/logs/users"
                chmod 2770 "$GIT_BACKEND_LOCAL/server/backend/source/logs/users"

                ## Create private runtime scratch directory (outside /tmp)
                sudo mkdir -p "${B_CONF[data_path]}" "${B_CONF[runtime_path]}"/{downloads,plots_cache,php_cache,php_sessions,uploads,locks,locks/cancel,extract,tmp}
                sudo chown -hR "$USER:www-data" "${B_CONF[data_path]}" "${B_CONF[runtime_path]}" "$GIT_BACKEND_LOCAL/server/backend/source/logs"
                sudo chmod 2770 "${B_CONF[data_path]}" "${B_CONF[runtime_path]}" "${B_CONF[runtime_path]}"/{downloads,plots_cache,php_cache,php_sessions,uploads,locks,locks/cancel,extract,tmp} "$GIT_BACKEND_LOCAL/server/backend/source/logs" "$GIT_BACKEND_LOCAL/server/backend/source/logs/users"
                if command -v setfacl >/dev/null 2>&1; then
                    sudo setfacl -R -m "u:${USER}:rwx,g:www-data:rwx" -d -m "u:${USER}:rwx,g:www-data:rwx" "${B_CONF[data_path]}" "${B_CONF[runtime_path]}" "$GIT_BACKEND_LOCAL/server/backend/source/logs" 2>/dev/null || true
                fi

                touch "/var/log/pandora-cron.log"
                chmod 0640 "/var/log/pandora-cron.log"

                chmod 0750 "$GIT_BACKEND_LOCAL/cron/main.R"
                if [ -f "$GIT_BACKEND_LOCAL/server/includes/scripts/fast_ingest_cli.R" ]; then
                    chmod 0755 "$GIT_BACKEND_LOCAL/server/includes/scripts/fast_ingest_cli.R"
                fi

                sudo chown -hR "$USER:www-data" "/var/www/genular"
                chmod 0640 "$GIT_BACKEND_LOCAL/config.yml"

                echo ""
                echo "${red}Backend installation is successful.${clear}"
                echo "${red}Please adjust configuration variables in './config.yml' file.${clear}"
                echo "${red}Also you need to create necessary vhosts in your nginx/apache. There is a template in './documentation/installation/nginx/vhosts.example.conf'${clear}"
                echo ""

            else
                echo "${red}Directory already exist, stopping, please clone it manually: $GIT_BACKEND_LOCAL ${clear}"
            fi
        fi
    fi
    echo "${red}"
    echo "# Since you will run analysis here on shared server you need to create cron task that will check for any new queues to process"
    echo "# We suggest creating crontab task like this"
    echo "chmod 0750 /var/www/genular/pandora-backend/cron/main.R /var/www/genular/pandora-backend/cron/run_slot.sh /var/www/genular/pandora-backend/cron/maintenance.sh /var/www/genular/pandora-backend/cron/exec_isolated.sh /var/www/genular/pandora-backend/cron/run_model_worker.R /var/www/genular/pandora-backend/cron/run_preprocess_worker.R"
    echo "* * * * * TMPDIR=${B_CONF[runtime_path]}/tmp OPENBLAS_NUM_THREADS=1 OMP_NUM_THREADS=1 MKL_NUM_THREADS=1 BLIS_NUM_THREADS=1 VECLIB_MAXIMUM_THREADS=1 R_DATATABLE_NUM_THREADS=1 PANDORA_RUNTIME_PATH=${B_CONF[runtime_path]} PANDORA_CRON_SLOTS=1 PANDORA_CRON_SLOT=1 /usr/bin/bash /var/www/genular/pandora-backend/cron/run_slot.sh 1 >> /var/log/pandora-cron.log 2>&1"
    echo "* * * * * TMPDIR=${B_CONF[runtime_path]}/tmp PANDORA_RUNTIME_PATH=${B_CONF[runtime_path]} /usr/bin/bash /var/www/genular/pandora-backend/cron/maintenance.sh >> /var/log/pandora-cron.log 2>&1"
    echo "${clear}"
fi

### Database installation
echo "${green}"
echo "================================================================="
echo ""
echo "Should we try to import database schema using credentials you provided? (y/n) Enter y"
echo ""
echo "Host: ${B_CONF[database_host]}:${B_CONF[database_port]}"
echo "Username: ${B_CONF[database_user]}"
echo "Password: *********"
echo "DB name: ${B_CONF[database_dbname]}"
echo ""
echo "Please make sure that blank database and database user are created on the server and that mysql is started before continuing..."
echo ""
echo "================================================================="
echo "${clear}"

read -e install_database
if [ "${install_database}" == "" ] ; then
    install_database=y
fi
echo ""

if [ "$install_database" == y ] ; then
    if [ -d "$GIT_BACKEND_LOCAL" ]; then
        echo "${yellow}Starting database import${clear}"
        MYSQL_PWD="${B_CONF[database_password]}" mysql -u "${B_CONF[database_user]}" -h "${B_CONF[database_host]}" "${B_CONF[database_dbname]}" < "$GIT_BACKEND_LOCAL/documentation/installation/schema.sql"
        sleep 10
        echo "${yellow}Database import done${clear}"
    else
        echo "${red}Cannot locate pandora-backend directory! Exiting..${clear}"
    fi
fi
