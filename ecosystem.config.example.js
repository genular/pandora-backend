/**
 * PM2 process manager configuration template for PANDORA R Plumber worker pools.
 *
 * Sizing is derived automatically from container cgroup v2/v1 CPU and memory limits
 * (falling back to host totals) and can be overridden via environment variables:
 *   PANDORA_ANALYSIS_WORKERS, PANDORA_PLOTS_FAST_WORKERS, PANDORA_PLOTS_HEAVY_WORKERS (0 allowed)
 *   PANDORA_ANALYSIS_MAX_CORES, PANDORA_PLOTS_FAST_MAX_CORES, PANDORA_PLOTS_HEAVY_MAX_CORES
 *   PANDORA_R_DB_POOL_MAX, PANDORA_R_LRU_MAX_MB, PANDORA_R_MAX_MEMORY_RESTART
 *   PANDORA_PM2_WATCH ("true" to enable targeted non-polling watch), PANDORA_RUNTIME_PATH
 *
 * Commands:
 *   pm2 start ecosystem.config.js
 *   pm2 status
 *   pm2 logs --raw pandora-analysis-1
 */

const fs = require("fs");
const os = require("os");
const path = require("path");

const backendPath = PLACEHOLDER;

function readTrimmed(filePath) {
    try {
        return fs.readFileSync(filePath, "utf8").trim();
    } catch (_) {
        return null;
    }
}

function readEffectiveMemoryBytes() {
    const hostMem = os.totalmem();
    const v2 = readTrimmed("/sys/fs/cgroup/memory.max");
    if (v2 && v2 !== "max" && /^\d+$/.test(v2)) {
        const parsed = Number(v2);
        if (Number.isFinite(parsed) && parsed > 0) {
            return Math.min(parsed, hostMem);
        }
    }
    const v1 = readTrimmed("/sys/fs/cgroup/memory/memory.limit_in_bytes");
    if (v1 && /^\d+$/.test(v1)) {
        const parsed = Number(v1);
        if (Number.isFinite(parsed) && parsed > 0) {
            return Math.min(parsed, hostMem);
        }
    }
    return hostMem;
}

function readEffectiveCpus() {
    const hostCpus = Math.max(1, (os.cpus() || []).length || 1);
    const v2 = readTrimmed("/sys/fs/cgroup/cpu.max");
    if (v2) {
        const parts = v2.split(/\s+/);
        if (parts.length >= 2 && parts[0] !== "max" && /^\d+$/.test(parts[0]) && /^\d+$/.test(parts[1])) {
            const quota = Number(parts[0]);
            const period = Number(parts[1]);
            if (Number.isFinite(quota) && Number.isFinite(period) && quota > 0 && period > 0) {
                return Math.max(1, Math.min(hostCpus, Math.floor(quota / period)));
            }
        }
    }
    const v1Quota = readTrimmed("/sys/fs/cgroup/cpu/cpu.cfs_quota_us");
    const v1Period = readTrimmed("/sys/fs/cgroup/cpu/cpu.cfs_period_us");
    if (v1Quota && v1Period && /^\d+$/.test(v1Quota) && /^\d+$/.test(v1Period)) {
        const quota = Number(v1Quota);
        const period = Number(v1Period);
        if (Number.isFinite(quota) && Number.isFinite(period) && quota > 0 && period > 0) {
            return Math.max(1, Math.min(hostCpus, Math.floor(quota / period)));
        }
    }
    return hostCpus;
}

function computeTierDefaults(memBytes, cpuCount) {
    const memGiB = memBytes / (1024 * 1024 * 1024);
    if (memGiB <= 10) {
        return {
            analysisWorkers: 1,
            analysisMaxCores: Math.max(1, Math.floor(cpuCount / 2)),
            plotsFastWorkers: 2,
            plotsFastMaxCores: 1,
            plotsHeavyWorkers: 1,
            plotsHeavyMaxCores: Math.max(2, Math.floor(cpuCount / 2)),
            dbPoolMax: 3,
            lruMaxMb: 256,
            maxMemRestart: "2G"
        };
    }
    if (memGiB <= 32) {
        return {
            analysisWorkers: 2,
            analysisMaxCores: 4,
            plotsFastWorkers: 4,
            plotsFastMaxCores: 2,
            plotsHeavyWorkers: 2,
            plotsHeavyMaxCores: 4,
            dbPoolMax: 4,
            lruMaxMb: 384,
            maxMemRestart: "4G"
        };
    }
    return {
        analysisWorkers: 4,
        analysisMaxCores: 4,
        plotsFastWorkers: 8,
        plotsFastMaxCores: 2,
        plotsHeavyWorkers: 4,
        plotsHeavyMaxCores: 6,
        dbPoolMax: 4,
        lruMaxMb: 512,
        maxMemRestart: "8G"
    };
}

function parseIntEnv(name, fallback, minVal, maxVal) {
    const raw = process.env[name];
    if (typeof raw !== "string" || !/^\s*\d+\s*$/.test(raw)) {
        return fallback;
    }
    const parsed = parseInt(raw.trim(), 10);
    if (!Number.isFinite(parsed) || parsed < minVal) {
        return fallback;
    }
    return Math.min(parsed, maxVal);
}

function parseMemoryRestartEnv(name, fallback) {
    const raw = process.env[name];
    if (typeof raw !== "string") {
        return fallback;
    }
    const trimmed = raw.trim().toUpperCase();
    return /^\d+[KMG]$/.test(trimmed) && parseInt(trimmed, 10) > 0 ? trimmed : fallback;
}

function buildPorts(legacyPorts, overflowBase, count) {
    const ports = [];
    for (let i = 0; i < count; i++) {
        if (i < legacyPorts.length) {
            ports.push(legacyPorts[i]);
        } else {
            ports.push(overflowBase + (i - legacyPorts.length));
        }
    }
    return ports;
}

function resolveRuntimePath(rootDir) {
    const envRuntime = process.env.PANDORA_RUNTIME_PATH;
    if (typeof envRuntime === "string" && envRuntime.trim() !== "") {
        return path.resolve(envRuntime.trim());
    }
    const cfgRaw = readTrimmed(path.join(rootDir, "config.yml"));
    if (cfgRaw) {
        const lines = cfgRaw.split(/\r?\n/);
        for (let i = 0; i < lines.length; i++) {
            const line = lines[i];
            if (/^\s*#/.test(line)) {
                continue;
            }
            const match = line.match(/^\s*runtime_path\s*:\s*(.*)$/);
            if (!match) {
                continue;
            }
            let val = match[1].trim();
            if (val.startsWith("\"") && val.indexOf("\"", 1) !== -1) {
                val = val.slice(1, val.indexOf("\"", 1)).trim();
            } else if (val.startsWith("'") && val.indexOf("'", 1) !== -1) {
                val = val.slice(1, val.indexOf("'", 1)).trim();
            } else {
                val = val.replace(/\s+#.*$/, "").trim();
            }
            if (val !== "" && val !== "PLACEHOLDER") {
                return path.resolve(val);
            }
        }
    }
    if (fs.existsSync("/mnt/usrdata")) {
        return "/mnt/usrdata/runtime";
    }
    if (fs.existsSync("/mnt/runtime")) {
        return "/mnt/runtime";
    }
    return path.resolve(rootDir, "..", "runtime");
}

function writeWorkerPoolManifest(runtimePath, workers) {
    const targetPath = path.join(runtimePath, "worker_pool.json");
    const tmpPath = path.join(runtimePath, `.worker_pool.json.tmp.${process.pid}.${Date.now()}`);
    const payload = JSON.stringify({
        version: 2,
        updated_at: new Date().toISOString(),
        workers: workers
    }, null, 2) + "\n";
    try {
        if (!fs.existsSync(runtimePath)) {
            fs.mkdirSync(runtimePath, { recursive: true, mode: 0o2770 });
        }
        fs.writeFileSync(tmpPath, payload, { encoding: "utf8", mode: 0o664 });
        try {
            fs.chmodSync(tmpPath, 0o664);
        } catch (_) {
            // Keep temp file mode if ownership/filesystem rejects chmod
        }
        fs.renameSync(tmpPath, targetPath);
    } catch (_) {
        try {
            if (fs.existsSync(tmpPath)) {
                fs.unlinkSync(tmpPath);
            }
        } catch (__) {
            // Never fail PM2 config loading on a read-only runtime directory
        }
    }
}

const effectiveMemBytes = readEffectiveMemoryBytes();
const effectiveCpus = readEffectiveCpus();
const defaults = computeTierDefaults(effectiveMemBytes, effectiveCpus);
const maxCoresCeiling = Math.min(64, Math.max(24, effectiveCpus));

const analysisCount = parseIntEnv("PANDORA_ANALYSIS_WORKERS", defaults.analysisWorkers, 1, 24);
const plotsFastCount = parseIntEnv("PANDORA_PLOTS_FAST_WORKERS", defaults.plotsFastWorkers, 1, 24);
const plotsHeavyCount = parseIntEnv("PANDORA_PLOTS_HEAVY_WORKERS", defaults.plotsHeavyWorkers, 0, 24);

const analysisMaxCores = parseIntEnv("PANDORA_ANALYSIS_MAX_CORES", defaults.analysisMaxCores, 1, maxCoresCeiling);
const plotsFastMaxCores = parseIntEnv("PANDORA_PLOTS_FAST_MAX_CORES", defaults.plotsFastMaxCores, 1, maxCoresCeiling);
const plotsHeavyMaxCores = parseIntEnv("PANDORA_PLOTS_HEAVY_MAX_CORES", defaults.plotsHeavyMaxCores, 1, maxCoresCeiling);

const dbPoolMax = parseIntEnv("PANDORA_R_DB_POOL_MAX", defaults.dbPoolMax, 1, 16);
const lruMaxMb = parseIntEnv("PANDORA_R_LRU_MAX_MB", defaults.lruMaxMb, 1, 16384);
const maxMemoryRestart = parseMemoryRestartEnv("PANDORA_R_MAX_MEMORY_RESTART", defaults.maxMemRestart);
const watchEnabled = process.env.PANDORA_PM2_WATCH === "true";

const ignoreWatch = [
    "[/\\\\]\\.",
    "documentation",
    "SHARED_DATA",
    "*.config.js",
    ".Rhistory",
    ".Rprofile",
    "*.md",
    "*.pid",
    "Rplots*",
    "server/backend",
    "logs",
    "*.log",
    "*.php",
    ".git"
];

const watchOptions = {
    usePolling: false,
    ignoreInitial: true
};

function resolveSystemTimezone() {
    const zoneinfoRoot = "/usr/share/zoneinfo";
    const normalize = (raw) => {
        if (!raw || typeof raw !== "string") return null;
        let cand = raw.trim();
        if (!cand || cand === ":/etc/localtime" || cand === "/etc/localtime") return null;
        if (cand.startsWith(":")) cand = cand.slice(1).trim();
        const prefix = zoneinfoRoot + "/";
        if (cand.startsWith(prefix)) cand = cand.slice(prefix.length);
        cand = cand.replace(/^(posix|right)\//, "").replace(/^\/+|\/+$/g, "");
        if (!cand || cand.includes("..") || !/^[A-Za-z0-9._+\/-]{1,64}$/.test(cand)) return null;
        try {
            return fs.statSync(path.join(zoneinfoRoot, cand)).isFile() ? cand : null;
        } catch (_) {
            return null;
        }
    };
    const isMountpoint = (targetPath) => {
        const mounts = readTrimmed("/proc/mounts");
        if (!mounts) return false;
        return mounts.split("\n").some((line) => line.split(" ")[1] === targetPath);
    };
    const fromEnv = normalize(process.env.TZ);
    if (fromEnv) return fromEnv;
    try {
        if (fs.lstatSync("/etc/localtime").isSymbolicLink()) {
            const real = fs.realpathSync("/etc/localtime");
            const fromLink = !isMountpoint(real) ? normalize(real) : null;
            if (fromLink) return fromLink;
        }
    } catch (_) { /* ignore */ }
    const fromFile = normalize(readTrimmed("/etc/timezone"));
    if (fromFile && !isMountpoint(path.join(zoneinfoRoot, fromFile))) {
        try {
            const ltBuf = fs.readFileSync("/etc/localtime");
            const ziBuf = fs.readFileSync(path.join(zoneinfoRoot, fromFile));
            if (ltBuf.equals(ziBuf)) return fromFile;
        } catch (_) {
            return fromFile;
        }
    }
    return null;
}

const systemTimezone = resolveSystemTimezone();
const sharedEnv = {
    NODE_ENV: process.env.NODE_ENV || "production",
    ...(systemTimezone ? { TZ: systemTimezone } : {})
};

const threadEnv = {
    OPENBLAS_NUM_THREADS: "1",
    OMP_NUM_THREADS: "1",
    MKL_NUM_THREADS: "1",
    BLIS_NUM_THREADS: "1",
    VECLIB_MAXIMUM_THREADS: "1",
    R_DATATABLE_NUM_THREADS: "2"
};

const analysisSpecs = buildPorts([8181, 8182], 8201, analysisCount).map((port, idx) => ({
    name: `pandora-analysis-${idx + 1}`,
    service: "analysis",
    tier: "analysis",
    host: "127.0.0.1",
    port: port,
    max_cores: analysisMaxCores
}));

const plotsFastSpecs = buildPorts([8184, 8185, 8186, 8187], 8221, plotsFastCount).map((port, idx) => ({
    name: `pandora-plots-${idx + 1}`,
    service: "plots",
    tier: "fast",
    host: "127.0.0.1",
    port: port,
    max_cores: plotsFastMaxCores
}));

const plotsHeavySpecs = buildPorts([], 8251, plotsHeavyCount).map((port, idx) => ({
    name: `pandora-plots-heavy-${idx + 1}`,
    service: "plots",
    tier: "heavy",
    host: "127.0.0.1",
    port: port,
    max_cores: plotsHeavyMaxCores
}));

const allSpecs = [
    ...analysisSpecs,
    ...plotsFastSpecs,
    ...plotsHeavySpecs
];

writeWorkerPoolManifest(resolveRuntimePath(backendPath), allSpecs);

const analysisWatchPaths = ["server/analysis", "server/includes", "cron/functions", "config.yml"];
const plotsWatchPaths = ["server/plots", "server/includes", "cron/functions", "config.yml"];

// Shared log files preserved so PHP /backend/system/live-logs continues streaming worker output
function buildWorkerApp(spec) {
    const isAnalysis = spec.service === "analysis";
    const logBase = isAnalysis ? "pandora-analysis" : "pandora-plots";
    const app = {
        name: spec.name,
        cwd: backendPath,
        script: isAnalysis ? "./server/analysis/index.R" : "./server/plots/index.R",
        args: spec.service,
        watch: watchEnabled ? (isAnalysis ? analysisWatchPaths : plotsWatchPaths) : false,
        interpreter: "/usr/bin/Rscript",
        restart_delay: 2000,
        max_restarts: 10,
        max_memory_restart: maxMemoryRestart,
        kill_timeout: 5000,
        env: Object.assign({}, sharedEnv, threadEnv, {
            PANDORA_PORT: String(spec.port),
            PANDORA_POOL_TIER: spec.tier,
            PANDORA_MAX_CORES: String(spec.max_cores),
            PANDORA_R_DB_POOL_MAX: String(dbPoolMax),
            PANDORA_R_LRU_MAX_MB: String(lruMaxMb)
        }),
        output: `./server/backend/source/logs/${logBase}.log`,
        error: `./server/backend/source/logs/${logBase}-error.log`
    };
    if (watchEnabled) {
        app.ignore_watch = ignoreWatch;
        app.watch_options = watchOptions;
    }
    return app;
}

module.exports = {
    apps: allSpecs.map(buildWorkerApp)
};
