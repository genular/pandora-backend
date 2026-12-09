/**
This file is used as pm2 process manager configuration file

R_CONFIG_ACTIVE = "production"
pm2 start ecosystem.config.js --only pandora-analysis-1,pandora-analysis-2
pm2 start ecosystem.config.js --only pandora-general
pm2 start ecosystem.config.js --only pandora-plots

pm2 status
pm2 logs --raw pandora-general
*/

const backendPath = PLACEHOLDER;

const ignoreWatch = [
    "[/\\]./",
    "documentation",
    "cron",
    "SHARED_DATA",
    "*.config.js",
    "*.yml",
    ".Rhistory",
    ".Rprofile",
    "*.md",
    "*.pid",
    "Rplots*",
    "server/backend/*",
    "logs",
    "*.log",
    "*.php",
    ".git"
];

const watchOptions = {
    usePolling: true,
    alwaysStat: true,
    useFsEvents: false
};

const analysisWorkerPorts = [8181, 8182];

// Shared log file preserved so PHP /backend/system/live-logs continues streaming all analysis worker output
const analysisWorkers = analysisWorkerPorts.map((port, idx) => ({
    name: `pandora-analysis-${idx + 1}`,
    cwd: backendPath,
    script: "./server/analysis/index.R",
    args: "analysis",
    watch: true,
    ignore_watch: ignoreWatch,
    watch_options: watchOptions,
    interpreter: "/usr/bin/Rscript",
    env: {
        NODE_ENV: "development",
        PANDORA_PORT: String(port),
        PANDORA_MAX_CORES: "6"
    },
    output: "./server/backend/source/logs/pandora-analysis.log", // Custom log file for stdout
    error: "./server/backend/source/logs/pandora-analysis-error.log" // Custom log file for stderr
}));

const plotsWorkerPorts = [8184, 8185, 8186, 8187];

// Shared log file preserved so PHP /backend/system/live-logs continues streaming all plots worker output
const plotsWorkers = plotsWorkerPorts.map((port, idx) => ({
    name: `pandora-plots-${idx + 1}`,
    cwd: backendPath,
    script: "./server/plots/index.R",
    args: "plots",
    watch: true,
    ignore_watch: ignoreWatch,
    watch_options: watchOptions,
    interpreter: "/usr/bin/Rscript",
    env: {
        NODE_ENV: "development",
        PANDORA_PORT: String(port),
        PANDORA_MAX_CORES: "6"
    },
    output: "./server/backend/source/logs/pandora-plots.log", // Custom log file for stdout
    error: "./server/backend/source/logs/pandora-plots-error.log" // Custom log file for stderr
}));

module.exports = {
    apps: [
        ...analysisWorkers,
        ...plotsWorkers
        // {
        //     name: "pandora-analysis-python",
        //     cwd: backendPath,
        //     script: "./server/python/run.py",
        //     args: "analysis-python",
        //     watch: ["server/python"],
        //     watch_options: watchOptions,
        //     interpreter: "/usr/bin/python3.7"
        // }
    ]
};
