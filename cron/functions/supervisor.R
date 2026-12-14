# OS-isolated child worker supervision helpers for cron/main.R.
# Runs each ML model or preprocessing/RFE step inside its own session/process group
# via processx + setsid + cron/exec_isolated.sh, enforcing hard wall-clock deadlines,
# proportional physical memory (PSS/RSS) limits, live rolling DB lease heartbeats,
# and rapid Pause/Cancel/Delete teardown.

.pandora_supervisor_state <- new.env(parent = emptyenv())
.pandora_supervisor_state$active <- NULL
.pandora_supervisor_state$page_kb <- NULL

pandora_get_page_size_kb <- function() {
    cached <- .pandora_supervisor_state$page_kb
    if (!is.null(cached) && is.finite(cached) && cached > 0) {
        return(cached)
    }
    raw <- tryCatch(
        suppressWarnings(system2("getconf", "PAGESIZE", stdout = TRUE, stderr = FALSE)),
        error = function(e) character(0)
    )
    bytes <- if (length(raw) >= 1L) suppressWarnings(as.numeric(trimws(raw[1L]))) else NA_real_
    kb <- if (is.finite(bytes) && bytes >= 512) bytes / 1024 else 4
    .pandora_supervisor_state$page_kb <- kb
    kb
}

pandora_detect_effective_mem_mb <- function() {
    host_mb <- NA_real_
    if (file.exists("/proc/meminfo")) {
        lines <- tryCatch(readLines("/proc/meminfo", n = 10L, warn = FALSE), error = function(e) character(0))
        hit <- grep("^MemTotal:", lines, value = TRUE)
        if (length(hit) >= 1L) {
            kb <- suppressWarnings(as.numeric(gsub("[^0-9]", "", hit[1L])))
            if (is.finite(kb) && kb > 0) {
                host_mb <- kb / 1024
            }
        }
    }
    cg_mb <- NA_real_
    # cgroup v2
    if (file.exists("/sys/fs/cgroup/memory.max")) {
        raw_v2 <- tryCatch(trimws(readLines("/sys/fs/cgroup/memory.max", n = 1L, warn = FALSE)[1L]), error = function(e) "")
        if (nzchar(raw_v2) && grepl("^[0-9]+$", raw_v2)) {
            b_v2 <- suppressWarnings(as.numeric(raw_v2))
            if (is.finite(b_v2) && b_v2 > 64 * 1024 * 1024 && b_v2 < 2^50) {
                cg_mb <- b_v2 / (1024 * 1024)
            }
        }
    }
    # cgroup v1 fallback
    if (!is.finite(cg_mb) && file.exists("/sys/fs/cgroup/memory/memory.limit_in_bytes")) {
        raw_v1 <- tryCatch(trimws(readLines("/sys/fs/cgroup/memory/memory.limit_in_bytes", n = 1L, warn = FALSE)[1L]), error = function(e) "")
        if (nzchar(raw_v1) && grepl("^[0-9]+$", raw_v1)) {
            b_v1 <- suppressWarnings(as.numeric(raw_v1))
            if (is.finite(b_v1) && b_v1 > 64 * 1024 * 1024 && b_v1 < 2^50) {
                cg_mb <- b_v1 / (1024 * 1024)
            }
        }
    }
    if (is.finite(cg_mb) && is.finite(host_mb)) {
        return(min(cg_mb, host_mb))
    }
    if (is.finite(cg_mb)) return(cg_mb)
    if (is.finite(host_mb)) return(host_mb)
    4096
}

pandora_detect_effective_cpus <- function() {
    host_cpus <- suppressWarnings(as.integer(parallel::detectCores(logical = FALSE))[1L])
    if (is.na(host_cpus) || host_cpus < 1L) {
        host_cpus <- suppressWarnings(as.integer(parallel::detectCores(logical = TRUE))[1L])
    }
    if (is.na(host_cpus) || host_cpus < 1L) {
        host_cpus <- 2L
    }
    eff_cpus <- host_cpus

    if (file.exists("/sys/fs/cgroup/cpu.max")) {
        raw_v2 <- tryCatch(trimws(readLines("/sys/fs/cgroup/cpu.max", n = 1L, warn = FALSE)[1L]), error = function(e) "")
        if (nzchar(raw_v2)) {
            parts <- strsplit(raw_v2, "\\s+", perl = TRUE)[[1L]]
            if (length(parts) >= 2L && !identical(parts[1L], "max") && grepl("^[0-9]+$", parts[1L]) && grepl("^[0-9]+$", parts[2L])) {
                quota <- suppressWarnings(as.numeric(parts[1L]))
                period <- suppressWarnings(as.numeric(parts[2L]))
                if (is.finite(quota) && is.finite(period) && quota > 0 && period > 0) {
                    cg_cpus <- max(1L, as.integer(floor(quota / period)))
                    eff_cpus <- min(host_cpus, cg_cpus)
                }
            }
        }
    } else if (file.exists("/sys/fs/cgroup/cpu/cpu.cfs_quota_us") && file.exists("/sys/fs/cgroup/cpu/cpu.cfs_period_us")) {
        raw_q <- tryCatch(trimws(readLines("/sys/fs/cgroup/cpu/cpu.cfs_quota_us", n = 1L, warn = FALSE)[1L]), error = function(e) "")
        raw_p <- tryCatch(trimws(readLines("/sys/fs/cgroup/cpu/cpu.cfs_period_us", n = 1L, warn = FALSE)[1L]), error = function(e) "")
        if (nzchar(raw_q) && nzchar(raw_p) && grepl("^[0-9]+$", raw_q) && grepl("^[0-9]+$", raw_p)) {
            quota <- suppressWarnings(as.numeric(raw_q))
            period <- suppressWarnings(as.numeric(raw_p))
            if (is.finite(quota) && is.finite(period) && quota > 0 && period > 0) {
                cg_cpus <- max(1L, as.integer(floor(quota / period)))
                eff_cpus <- min(host_cpus, cg_cpus)
            }
        }
    }
    as.integer(max(1L, eff_cpus))
}

pandora_resolve_worker_mem_limit_mb <- function(max_mem_env_mb = NULL, cron_slots = NULL, margin = 0.85) {
    override_raw <- trimws(Sys.getenv("PANDORA_MODEL_MAX_RSS_MB", unset = ""))
    if (nzchar(override_raw) && grepl("^[0-9]+$", override_raw)) {
        override_val <- suppressWarnings(as.integer(override_raw))
        if (!is.na(override_val)) {
            if (override_val <= 0L) return(0L)
            return(as.integer(max(128L, override_val)))
        }
    }
    env_cap <- suppressWarnings(as.numeric(if (is.null(max_mem_env_mb)) Sys.getenv("PANDORA_MAX_MEM_MB", "") else max_mem_env_mb)[1L])

    worker_mem_raw <- trimws(Sys.getenv("PANDORA_CRON_WORKER_MEM_MB", unset = ""))
    if (nzchar(worker_mem_raw) && grepl("^[0-9]+$", worker_mem_raw)) {
        worker_mem_val <- suppressWarnings(as.numeric(worker_mem_raw))
        if (is.finite(worker_mem_val) && worker_mem_val > 0) {
            if (is.finite(env_cap) && env_cap > 0) {
                worker_mem_val <- min(worker_mem_val, env_cap)
            }
            return(as.integer(max(256L, floor(worker_mem_val))))
        }
    }

    total_mb <- pandora_detect_effective_mem_mb()
    reserve_mb <- max(2560, floor(total_mb * 0.42))
    avail_mb <- max(1024, total_mb - reserve_mb)

    slots_i <- suppressWarnings(as.integer(if (is.null(cron_slots)) Sys.getenv("PANDORA_CRON_SLOTS", "1") else cron_slots)[1L])
    if (is.na(slots_i) || slots_i < 1L) slots_i <- 1L
    slot_budget_mb <- avail_mb / slots_i

    if (is.finite(env_cap) && env_cap > 0) {
        slot_budget_mb <- min(slot_budget_mb, env_cap)
    }
    as.integer(max(1024L, floor(slot_budget_mb * margin)))
}

pandora_read_proc_stat_entry <- function(pid_int) {
    stat_path <- paste0("/proc/", pid_int, "/stat")
    line <- suppressWarnings(tryCatch(readLines(stat_path, n = 1L, warn = FALSE), error = function(e) character(0)))
    if (length(line) != 1L || !nzchar(line)) return(NULL)
    rparen <- regexpr("\\)[^)]*$", line, perl = TRUE)
    if (rparen < 1L) return(NULL)
    rest <- trimws(substr(line, rparen + 1L, nchar(line)))
    parts <- strsplit(rest, "\\s+", perl = TRUE)[[1L]]
    if (length(parts) < 3L) return(NULL)
    ppid <- suppressWarnings(as.integer(parts[2L]))
    pgrp <- suppressWarnings(as.integer(parts[3L]))
    if (is.na(ppid) || is.na(pgrp)) return(NULL)
    list(pid = pid_int, state = parts[1L], ppid = ppid, pgrp = pgrp)
}

pandora_collect_tree_pids <- function(root_pid, pgid = root_pid, tag_token = NULL, scan_environ = FALSE) {
    r_pid <- suppressWarnings(as.integer(root_pid)[1L])
    p_grp <- suppressWarnings(as.integer(pgid)[1L])
    if (is.na(r_pid) || r_pid <= 0L) return(integer(0))
    if (!dir.exists("/proc")) return(r_pid)

    entries <- list.files("/proc", pattern = "^[0-9]+$", full.names = FALSE)
    if (length(entries) == 0L) return(integer(0))
    all_pids <- suppressWarnings(as.integer(entries))
    all_pids <- all_pids[!is.na(all_pids) & all_pids > 0L]

    n <- length(all_pids)
    ppids <- rep.int(NA_integer_, n)
    pgrps <- rep.int(NA_integer_, n)
    alive_mask <- rep.int(FALSE, n)
    for (i in seq_len(n)) {
        info <- pandora_read_proc_stat_entry(all_pids[i])
        if (!is.null(info) && !identical(info$state, "Z")) {
            ppids[i] <- info$ppid
            pgrps[i] <- info$pgrp
            alive_mask[i] <- TRUE
        }
    }
    all_pids <- all_pids[alive_mask]
    ppids <- ppids[alive_mask]
    pgrps <- pgrps[alive_mask]

    matched <- integer(0)
    if (r_pid %in% all_pids) matched <- c(matched, r_pid)
    if (!is.na(p_grp) && p_grp > 0L) {
        matched <- unique(c(matched, all_pids[pgrps == p_grp]))
    }

    frontier <- unique(c(r_pid, matched))
    my_info <- pandora_read_proc_stat_entry(as.integer(Sys.getpid()))
    my_pgrp <- if (!is.null(my_info)) my_info$pgrp else NA_integer_
    while (length(frontier) > 0L) {
        kids <- setdiff(all_pids[ppids %in% frontier], matched)
        f_pgrps <- unique(pgrps[all_pids %in% c(frontier, kids)])
        f_pgrps <- f_pgrps[!is.na(f_pgrps) & f_pgrps > 1L & (is.na(my_pgrp) | f_pgrps != my_pgrp)]
        pg_peers <- if (length(f_pgrps) > 0L) setdiff(all_pids[pgrps %in% f_pgrps], c(matched, kids)) else integer(0)
        found <- unique(c(kids, pg_peers))
        if (length(found) == 0L) break
        matched <- c(matched, found)
        frontier <- found
    }

    if (isTRUE(scan_environ) && !is.null(tag_token) && nzchar(tag_token)) {
        needle <- paste0("PANDORA_WORKER_TAG=", tag_token)
        remaining <- setdiff(all_pids, c(matched, as.integer(Sys.getpid())))
        for (cand in remaining) {
            env_path <- paste0("/proc/", cand, "/environ")
            raw_b <- suppressWarnings(tryCatch(readBin(env_path, what = "raw", n = 65536L), error = function(e) raw(0)))
            if (length(raw_b) > 0L) {
                raw_b[raw_b == as.raw(0L)] <- as.raw(10L)
                txt <- tryCatch(rawToChar(raw_b), error = function(e) "")
                if (nzchar(txt) && grepl(needle, txt, fixed = TRUE)) {
                    matched <- c(matched, cand)
                }
            }
        }
    }
    unique(setdiff(matched, as.integer(Sys.getpid())))
}

pandora_read_tree_memory_mb <- function(pids, root_pid = NA_integer_) {
    if (length(pids) == 0L || !dir.exists("/proc")) return(0L)
    page_kb <- pandora_get_page_size_kb()
    total_kb <- 0
    for (p in pids) {
        got_pss <- FALSE
        rollup_path <- paste0("/proc/", p, "/smaps_rollup")
        if (file.exists(rollup_path)) {
            lines <- suppressWarnings(tryCatch(readLines(rollup_path, n = 12L, warn = FALSE), error = function(e) character(0)))
            hit <- grep("^Pss:", lines, value = TRUE)
            if (length(hit) >= 1L) {
                val <- suppressWarnings(as.numeric(gsub("[^0-9]", "", hit[1L])))
                if (is.finite(val) && val >= 0) {
                    total_kb <- total_kb + val
                    got_pss <- TRUE
                }
            }
        }
        if (!got_pss) {
            statm_path <- paste0("/proc/", p, "/statm")
            line <- suppressWarnings(tryCatch(readLines(statm_path, n = 1L, warn = FALSE), error = function(e) character(0)))
            if (length(line) == 1L && nzchar(line)) {
                parts <- suppressWarnings(as.numeric(strsplit(trimws(line), "\\s+", perl = TRUE)[[1L]]))
                if (length(parts) >= 3L && is.finite(parts[2L]) && is.finite(parts[3L])) {
                    pages <- if (!is.na(root_pid) && identical(as.integer(p), as.integer(root_pid))) {
                        parts[2L]
                    } else {
                        max(0, parts[2L] - parts[3L])
                    }
                    total_kb <- total_kb + (pages * page_kb)
                }
            }
        }
    }
    as.integer(round(total_kb / 1024))
}

pandora_signal_pgid <- function(pgid, sig_num) {
    pg <- suppressWarnings(as.integer(pgid)[1L])
    if (is.na(pg) || pg <= 1L || identical(pg, as.integer(Sys.getpid()))) {
        return(invisible(FALSE))
    }
    try(suppressWarnings(system2("kill", c(paste0("-", as.integer(sig_num)), paste0("-", pg)), stdout = FALSE, stderr = FALSE)), silent = TRUE)
    invisible(TRUE)
}

pandora_terminate_worker_tree <- function(proc, root_pid, pgid, tag_token = NULL, grace_sec = 5) {
    # Fast-path immediate SIGKILL when grace_sec <= 0 (used on client disconnect / tab switch)
    if (as.numeric(grace_sec) <= 0) {
        pandora_signal_pgid(pgid, 9L)
        if (!is.na(root_pid) && root_pid > 1L) {
            try(tools::pskill(as.integer(root_pid), signal = 9L), silent = TRUE)
        }
        if (!is.null(proc)) {
            try(proc$kill_tree(), silent = TRUE)
            try(proc$wait(timeout = 500L), silent = TRUE)
        }
        return(invisible(TRUE))
    }

    pids <- pandora_collect_tree_pids(root_pid, pgid, tag_token = tag_token, scan_environ = TRUE)
    pandora_signal_pgid(pgid, 15L)
    for (p in rev(pids)) {
        try(tools::pskill(p, signal = 15L), silent = TRUE)
    }

    deadline <- proc.time()[["elapsed"]] + max(0.2, as.numeric(grace_sec))
    repeat {
        proc_alive <- !is.null(proc) && isTRUE(tryCatch(proc$is_alive(), error = function(e) FALSE))
        rem <- pandora_collect_tree_pids(root_pid, pgid, tag_token = tag_token, scan_environ = FALSE)
        if (!proc_alive && length(rem) == 0L) break
        if (proc.time()[["elapsed"]] >= deadline) break
        Sys.sleep(0.1)
    }

    rem_all <- pandora_collect_tree_pids(root_pid, pgid, tag_token = tag_token, scan_environ = TRUE)
    pandora_signal_pgid(pgid, 9L)
    for (p in rev(rem_all)) {
        try(tools::pskill(p, signal = 9L), silent = TRUE)
    }
    if (!is.null(proc)) {
        try(proc$kill_tree(), silent = TRUE)
        try(proc$wait(timeout = 2000L), silent = TRUE)
    }
    invisible(TRUE)
}

pandora_kill_active_isolated_worker <- function(grace_sec = 2) {
    act <- .pandora_supervisor_state$active
    if (is.null(act)) return(invisible(FALSE))
    .pandora_supervisor_state$active <- NULL
    try(pandora_terminate_worker_tree(act$proc, act$root_pid, act$pgid, act$tag_token, grace_sec = grace_sec), silent = TRUE)
    invisible(TRUE)
}

pandora_write_stage_atomic <- function(stage_file, stage_name) {
    if (is.null(stage_file) || !is.character(stage_file) || !nzchar(stage_file)) return(invisible(FALSE))
    tmp <- paste0(stage_file, ".tmp.", Sys.getpid())
    tryCatch({
        writeLines(as.character(stage_name)[1L], con = tmp)
        file.rename(tmp, stage_file)
        invisible(TRUE)
    }, error = function(e) {
        if (file.exists(tmp)) try(unlink(tmp), silent = TRUE)
        invisible(FALSE)
    })
}

pandora_read_stage_file <- function(stage_file, default_stage = "loading") {
    if (is.null(stage_file) || !file.exists(stage_file)) return(default_stage)
    raw <- tryCatch(trimws(readLines(stage_file, n = 1L, warn = FALSE)[1L]), error = function(e) "")
    if (length(raw) == 1L && !is.na(raw) && nzchar(raw) && grepl("^[a-z_]{2,32}$", raw)) {
        return(raw)
    }
    default_stage
}

pandora_read_log_tail <- function(log_file, max_lines = 25L, max_chars = 1800L) {
    if (is.null(log_file) || !file.exists(log_file)) return("")
    lines <- tryCatch(readLines(log_file, warn = FALSE), error = function(e) character(0))
    if (length(lines) == 0L) return("")
    lines <- trimws(lines)
    lines <- lines[nzchar(lines)]
    if (length(lines) == 0L) return("")
    if (length(lines) > max_lines) {
        lines <- utils::tail(lines, max_lines)
    }
    joined <- paste(lines, collapse = "\n")
    if (nchar(joined) > max_chars) {
        joined <- substr(joined, nchar(joined) - max_chars + 1L, nchar(joined))
    }
    joined
}

pandora_normalize_signal_num <- function(exit_status) {
    code <- suppressWarnings(as.integer(exit_status)[1L])
    if (is.na(code)) return(NA_integer_)
    if (code < 0L) return(abs(code))
    if (code > 128L && code <= 192L) return(code - 128L)
    NA_integer_
}

pandora_signal_label <- function(sig_num) {
    if (is.na(sig_num)) return("UNKNOWN")
    map <- c(
        "4" = "SIGILL",
        "6" = "SIGABRT",
        "7" = "SIGBUS",
        "8" = "SIGFPE",
        "9" = "SIGKILL",
        "11" = "SIGSEGV",
        "15" = "SIGTERM"
    )
    key <- as.character(as.integer(sig_num))
    if (key %in% names(map)) unname(map[[key]]) else paste0("SIG", key)
}

pandora_classify_worker_exit <- function(exit_status, kill_reason, elapsed_sec, peak_rss_mb, mem_limit_mb, timeout_sec, active_stage = "training", log_tail = "") {
    kr <- if (is.null(kill_reason) || is.na(kill_reason)) "" else as.character(kill_reason)[1L]
    if (identical(kr, "timeout")) {
        return(list(
            error_code = "TIMEOUT",
            message = sprintf(
                "Worker exceeded the wall-clock limit of %ds during stage '%s' (elapsed %.1fs) and its isolated process group was terminated.",
                as.integer(round(timeout_sec)),
                as.character(active_stage),
                as.numeric(elapsed_sec)
            )
        ))
    }
    if (identical(kr, "memory")) {
        return(list(
            error_code = "MEMORY",
            message = sprintf(
                "Worker exceeded the physical memory ceiling (%d MB / %d MB) during stage '%s' and was terminated safely before triggering an out-of-memory kill.",
                as.integer(peak_rss_mb),
                as.integer(mem_limit_mb),
                as.character(active_stage)
            )
        ))
    }
    if (kr %in% c("paused", "canceled", "deleted", "lease_lost")) {
        return(list(
            error_code = "WORKER_INTERRUPTED",
            message = sprintf("Worker stopped cleanly (%s).", kr)
        ))
    }

    sig_num <- pandora_normalize_signal_num(exit_status)
    if (!is.na(sig_num)) {
        sig_lbl <- pandora_signal_label(sig_num)
        if (sig_num == 9L) {
            return(list(
                error_code = "MEMORY",
                message = sprintf(
                    "Worker was terminated by the OS (SIGKILL / exit %d) during stage '%s', typically due to insufficient memory. Peak observed memory: %d MB.",
                    as.integer(exit_status),
                    as.character(active_stage),
                    as.integer(peak_rss_mb)
                )
            ))
        }
        if (sig_num %in% c(4L, 6L, 7L, 8L, 11L)) {
            return(list(
                error_code = "WORKER_CRASH",
                message = sprintf(
                    "Worker crashed inside native C/C++/Fortran/Java code (%s / exit %d) during stage '%s'. Isolated cleanly so remaining steps continue.",
                    sig_lbl,
                    as.integer(exit_status),
                    as.character(active_stage)
                )
            ))
        }
        return(list(
            error_code = "WORKER_INTERRUPTED",
            message = sprintf("Worker exited due to signal %s (exit %d) during stage '%s'.", sig_lbl, as.integer(exit_status), as.character(active_stage))
        ))
    }

    clean_tail <- if (nzchar(log_tail)) {
        if (exists("pandora_sanitize_log", mode = "function")) pandora_sanitize_log(log_tail) else log_tail
    } else {
        ""
    }
    classified <- if (nzchar(clean_tail) && exists("pandora_classify_model_error", mode = "function")) {
        c0 <- pandora_classify_model_error(clean_tail)
        if (identical(c0, "UNKNOWN")) "WORKER_CRASH" else c0
    } else {
        "WORKER_CRASH"
    }
    suffix <- if (nzchar(clean_tail)) paste0(" Detail: ", substr(gsub("[\r\n]+", " | ", clean_tail), 1L, 600L)) else ""
    list(
        error_code = classified,
        message = sprintf(
            "Isolated worker exited unexpectedly (exit %s) during stage '%s' without writing a result.%s",
            ifelse(is.na(exit_status), "NA", as.character(exit_status)),
            as.character(active_stage),
            suffix
        )
    )
}

pandora_run_isolated_step <- function(
    worker_script,
    worker_args,
    stage_file,
    log_file,
    backend_dir,
    runtime_dir,
    timeout_sec = 300,
    post_train_grace_sec = NULL,
    post_train_stages = c("evaluating", "saving"),
    initial_stage = "loading",
    mem_limit_mb = NULL,
    stop_flag_file = NULL,
    poll_interval_sec = 0.5,
    lease_renew_interval_sec = 15.0,
    progress_interval_sec = 5.0,
    db_error_grace_sec = 65.0,
    grace_kill_sec = 5.0,
    check_lease_fn = NULL,
    on_progress_fn = NULL,
    abort_check_fn = NULL,
    abort_grace_sec = 0.0,
    extra_env = character(0),
    oom_score_adj = 500L
) {
    if (!requireNamespace("processx", quietly = TRUE)) {
        stop("R package 'processx' is required for isolated cron worker execution.")
    }
    rscript_bin <- Sys.getenv("PANDORA_RSCRIPT_BIN", unset = "")
    if (!nzchar(rscript_bin) || !file.exists(rscript_bin)) {
        rscript_bin <- file.path(R.home("bin"), "Rscript")
    }
    exec_wrapper <- file.path(backend_dir, "cron", "exec_isolated.sh")
    worker_script_abs <- normalizePath(worker_script, mustWork = TRUE)
    inner_cmd <- if (file.exists(exec_wrapper)) {
        c(exec_wrapper, rscript_bin, "--vanilla", worker_script_abs, as.character(worker_args))
    } else {
        c(rscript_bin, "--vanilla", worker_script_abs, as.character(worker_args))
    }
    # processx::process$new() on Linux invokes setsid() natively after fork(), placing the direct
    # worker child in its own session and process group (pid == pgid == sid) without an extra
    # util-linux setsid wrapper that can fork or rewrite fatal signal numbers (e.g. SIGKILL -> 9).
    launch_cmd <- inner_cmd[1L]
    launch_args <- inner_cmd[-1L]

    rand_bytes <- tryCatch({
        con <- file("/dev/urandom", "rb", raw = TRUE)
        on.exit(close(con), add = TRUE)
        readBin(con, what = "raw", n = 6L)
    }, error = function(e) {
        as.raw(as.integer(floor(stats::runif(6L, min = 0, max = 256))))
    })
    rand_hex <- paste(sprintf("%02x", as.integer(rand_bytes)), collapse = "")
    tag_token <- sprintf("q_%d_%d_%s", as.integer(Sys.getpid()), as.integer(floor(as.numeric(Sys.time()))), rand_hex)

    runtime_tmp_root <- file.path(as.character(runtime_dir), "tmp")
    if (!dir.exists(runtime_tmp_root)) {
        dir.create(runtime_tmp_root, recursive = TRUE, showWarnings = FALSE, mode = "02770")
    }
    child_tmpdir <- file.path(runtime_tmp_root, sprintf("worker_p%d_%s", as.integer(Sys.getpid()), rand_hex))
    dir.create(child_tmpdir, recursive = TRUE, showWarnings = FALSE, mode = "0700")

    cur_env <- Sys.getenv()
    cur_env <- cur_env[setdiff(names(cur_env), "PANDORA_SLOT_LOCK_FD")]
    overrides <- c(
        PANDORA_ISOLATED_WORKER = "1",
        PANDORA_SUPERVISOR_PID = as.character(as.integer(Sys.getpid())),
        PANDORA_WORKER_TAG = tag_token,
        PANDORA_WORKER_OOM_SCORE_ADJ = as.character(as.integer(oom_score_adj)),
        PANDORA_RUNTIME_PATH = as.character(runtime_dir),
        TMPDIR = child_tmpdir,
        TMP = child_tmpdir,
        TEMP = child_tmpdir,
        OPENBLAS_NUM_THREADS = "1",
        OMP_NUM_THREADS = "1",
        MKL_NUM_THREADS = "1",
        BLIS_NUM_THREADS = "1",
        VECLIB_MAXIMUM_THREADS = "1",
        R_DATATABLE_NUM_THREADS = "1"
    )
    for (nm in names(overrides)) {
        cur_env[[nm]] <- overrides[[nm]]
    }
    if (length(extra_env) > 0L && !is.null(names(extra_env))) {
        for (nm in names(extra_env)) {
            if (nzchar(nm)) cur_env[[nm]] <- as.character(extra_env[[nm]])[1L]
        }
    }

    eff_mem_limit <- if (is.null(mem_limit_mb)) pandora_resolve_worker_mem_limit_mb() else as.integer(max(0L, suppressWarnings(as.integer(mem_limit_mb)[1L])))
    if (is.na(eff_mem_limit)) eff_mem_limit <- 0L
    eff_timeout <- max(1, as.numeric(timeout_sec))
    eff_post_grace <- if (is.null(post_train_grace_sec)) NULL else max(1, as.numeric(post_train_grace_sec))

    pandora_write_stage_atomic(stage_file, initial_stage)

    started_mono <- proc.time()[["elapsed"]]
    post_train_started_mono <- NULL
    active_deadline_sec <- eff_timeout
    last_lease_mono <- started_mono
    last_progress_mono <- started_mono - progress_interval_sec
    first_db_err_mono <- NULL
    current_stage <- initial_stage
    current_rss_mb <- 0L
    peak_rss_mb <- 0L
    over_mem_ticks <- 0L
    kill_reason <- NULL

    on.exit({
        if (!is.null(.pandora_supervisor_state$active) && identical(.pandora_supervisor_state$active$tag_token, tag_token)) {
            pandora_kill_active_isolated_worker(grace_sec = 2)
        }
        if (!is.null(child_tmpdir) && nzchar(child_tmpdir) && dir.exists(child_tmpdir)) {
            try(unlink(child_tmpdir, recursive = TRUE, force = TRUE), silent = TRUE)
        }
    }, add = TRUE)

    proc <- processx::process$new(
        command = launch_cmd,
        args = launch_args,
        wd = backend_dir,
        env = cur_env,
        stdout = log_file,
        stderr = "2>&1",
        supervise = TRUE,
        cleanup = TRUE,
        cleanup_tree = TRUE
    )
    root_pid <- as.integer(proc$get_pid())
    pgid_info <- pandora_read_proc_stat_entry(root_pid)
    pgid <- if (!is.null(pgid_info) && pgid_info$pgrp > 0L && !identical(pgid_info$pgrp, as.integer(Sys.getpid()))) {
        pgid_info$pgrp
    } else {
        root_pid
    }
    .pandora_supervisor_state$active <- list(proc = proc, root_pid = root_pid, pgid = pgid, tag_token = tag_token)

    poll_ms <- as.integer(max(50L, round(poll_interval_sec * 1000)))
    while (isTRUE(proc$is_alive())) {
        now_mono <- proc.time()[["elapsed"]]
        elapsed_sec <- max(0, now_mono - started_mono)

        # Ultra-fast client-disconnect / cancel check (default 120ms for Plumber endpoints)
        if (is.function(abort_check_fn) && isTRUE(tryCatch(abort_check_fn(), error = function(e) FALSE))) {
            kill_reason <- "aborted"
            break
        }

        new_stage <- pandora_read_stage_file(stage_file, default_stage = current_stage)
        stage_changed <- !identical(new_stage, current_stage)
        if (stage_changed) {
            current_stage <- new_stage
            if (!is.null(eff_post_grace) && is.null(post_train_started_mono) && (current_stage %in% post_train_stages)) {
                post_train_started_mono <- now_mono
                active_deadline_sec <- eff_post_grace
            }
        }

        # Fast stop-flag check (0.5 s latency); inspect DB status first so cancel/delete/lease_lost are never misclassified as paused
        if (!is.null(stop_flag_file) && nzchar(stop_flag_file) && file.exists(stop_flag_file)) {
            kill_reason <- "paused"
            if (is.function(check_lease_fn)) {
                lres_sf <- tryCatch(check_lease_fn(), error = function(e) NULL)
                if (is.list(lres_sf)) {
                    qst_sf <- if (!is.null(lres_sf$queue_status)) suppressWarnings(as.integer(lres_sf$queue_status)[1L]) else NA_integer_
                    if (isTRUE(lres_sf$deleted)) {
                        kill_reason <- "deleted"
                    } else if (!is.na(qst_sf) && qst_sf == 2L) {
                        kill_reason <- "canceled"
                    } else if (!is.na(qst_sf) && qst_sf == 7L) {
                        kill_reason <- "paused"
                    } else if (identical(lres_sf$state, "lost")) {
                        kill_reason <- "lease_lost"
                    }
                }
            }
            break
        }

        # Two-tier physical memory watchdog (skip full /proc scan when no memory cap or progress callback is active)
        if (eff_mem_limit > 0L || is.function(on_progress_fn)) {
            tree_pids <- pandora_collect_tree_pids(root_pid, pgid, scan_environ = FALSE)
            if (length(tree_pids) > 0L) {
                current_rss_mb <- pandora_read_tree_memory_mb(tree_pids, root_pid = root_pid)
                if (current_rss_mb > peak_rss_mb) {
                    peak_rss_mb <- current_rss_mb
                }
                if (eff_mem_limit > 0L && current_rss_mb > eff_mem_limit) {
                    over_mem_ticks <- over_mem_ticks + 1L
                    if (current_rss_mb >= (eff_mem_limit * 1.15) || over_mem_ticks >= 3L) {
                        kill_reason <- "memory"
                        break
                    }
                } else {
                    over_mem_ticks <- 0L
                }
            }
        }

        # Stage-aware hard wall-clock deadline
        budget_elapsed <- if (!is.null(post_train_started_mono)) (now_mono - post_train_started_mono) else elapsed_sec
        if (budget_elapsed >= active_deadline_sec) {
            kill_reason <- "timeout"
            break
        }

        # Rolling short lease renewal (retries every 5 s on transient DB errors up to db_error_grace_sec)
        if (is.function(check_lease_fn)) {
            renew_due <- if (!is.null(first_db_err_mono)) 5.0 else lease_renew_interval_sec
            if ((now_mono - last_lease_mono) >= renew_due) {
                last_lease_mono <- now_mono
                lres <- tryCatch(check_lease_fn(), error = function(e) list(state = "db_error", queue_status = NA_integer_))
                lstate <- if (is.list(lres) && !is.null(lres$state)) as.character(lres$state)[1L] else if (isTRUE(lres)) "ok" else "lost"
                if (identical(lstate, "ok")) {
                    first_db_err_mono <- NULL
                } else if (identical(lstate, "lost")) {
                    qst <- if (is.list(lres) && !is.null(lres$queue_status)) suppressWarnings(as.integer(lres$queue_status)[1L]) else NA_integer_
                    if (!is.na(qst) && qst == 7L) {
                        kill_reason <- "paused"
                    } else if (!is.na(qst) && qst == 2L) {
                        kill_reason <- "canceled"
                    } else if (is.list(lres) && isTRUE(lres$deleted)) {
                        kill_reason <- "deleted"
                    } else {
                        kill_reason <- "lease_lost"
                    }
                    break
                } else {
                    if (is.null(first_db_err_mono)) {
                        first_db_err_mono <- now_mono
                    } else if ((now_mono - first_db_err_mono) >= db_error_grace_sec) {
                        kill_reason <- "lease_lost"
                        break
                    }
                }
            }
        }

        # Periodic live telemetry snapshot (immediate on stage change)
        if (is.function(on_progress_fn) && (stage_changed || (now_mono - last_progress_mono) >= progress_interval_sec)) {
            last_progress_mono <- now_mono
            try(on_progress_fn(list(
                stage = current_stage,
                stage_changed = stage_changed,
                elapsed_ms = as.integer(round(elapsed_sec * 1000)),
                rss_mb = as.integer(current_rss_mb),
                peak_rss_mb = as.integer(peak_rss_mb),
                memory_limit_mb = as.integer(eff_mem_limit),
                child_pid = root_pid
            )), silent = TRUE)
        }

        proc$wait(timeout = poll_ms)
    }

    if (!is.null(kill_reason)) {
        eff_grace <- if (identical(kill_reason, "aborted")) as.numeric(abort_grace_sec) else as.numeric(grace_kill_sec)
        pandora_terminate_worker_tree(proc, root_pid, pgid, tag_token = tag_token, grace_sec = eff_grace)
    } else {
        # Ensure any lingering backgrounded descendant of a normally exited worker is swept
        rem <- pandora_collect_tree_pids(root_pid, pgid, tag_token = tag_token, scan_environ = TRUE)
        if (length(rem) > 0L) {
            pandora_terminate_worker_tree(proc, root_pid, pgid, tag_token = tag_token, grace_sec = 1.0)
        }
    }
    .pandora_supervisor_state$active <- NULL
    if (!is.null(child_tmpdir) && nzchar(child_tmpdir) && dir.exists(child_tmpdir)) {
        try(unlink(child_tmpdir, recursive = TRUE, force = TRUE), silent = TRUE)
    }

    exit_status <- suppressWarnings(as.integer(tryCatch(proc$get_exit_status(), error = function(e) NA_integer_))[1L])
    total_elapsed_sec <- max(0, proc.time()[["elapsed"]] - started_mono)
    final_stage <- pandora_read_stage_file(stage_file, default_stage = current_stage)
    log_tail <- pandora_read_log_tail(log_file)

    diag <- if (identical(kill_reason, "aborted")) {
        list(error_code = "CLIENT_ABORTED", message = "Request cancelled by client.")
    } else if (!is.null(kill_reason) || is.na(exit_status) || exit_status != 0L) {
        pandora_classify_worker_exit(
            exit_status = exit_status,
            kill_reason = kill_reason,
            elapsed_sec = total_elapsed_sec,
            peak_rss_mb = peak_rss_mb,
            mem_limit_mb = eff_mem_limit,
            timeout_sec = active_deadline_sec,
            active_stage = final_stage,
            log_tail = log_tail
        )
    } else {
        list(error_code = NULL, message = NULL)
    }

    list(
        ok = is.null(kill_reason) && !is.na(exit_status) && exit_status == 0L,
        exit_status = exit_status,
        kill_reason = kill_reason,
        stage = final_stage,
        elapsed_sec = total_elapsed_sec,
        peak_rss_mb = as.integer(peak_rss_mb),
        memory_limit_mb = as.integer(eff_mem_limit),
        child_pid = root_pid,
        error_code = diag$error_code,
        error_message = diag$message,
        log_tail = log_tail
    )
}

# ---------------------------------------------------------------------------
# Plumber Isolated Subprocess & <0.5s Dual-Trigger Client-Disconnect Helpers
# ---------------------------------------------------------------------------

pandora_sanitize_error_message <- function(msg) {
    if (is.null(msg) || length(msg) == 0L) return("Internal server error.")
    s <- paste(as.character(msg), collapse = " ")
    s <- gsub("[\r\n\t]+", " ", s, perl = TRUE)
    # Strip absolute UNIX filesystem paths while retaining statistical diagnostics
    s <- gsub("(?<![A-Za-z0-9_])/(?:mnt|var|home|tmp|etc|usr|srv|opt|root)/[^\\s'\"`,;)]+", "[path]", s, perl = TRUE)
    s <- trimws(s)
    if (!nzchar(s)) return("Internal server error.")
    substr(s, 1L, 600L)
}

pandora_ipv4_to_proc_hex <- function(ip_str) {
    if (is.null(ip_str) || length(ip_str) != 1L || is.na(ip_str)) return(NULL)
    s <- trimws(as.character(ip_str))
    s <- sub("^::ffff:", "", s, ignore.case = TRUE)
    parts <- strsplit(s, ".", fixed = TRUE)[[1L]]
    if (length(parts) != 4L) return(NULL)
    octs <- suppressWarnings(as.integer(parts))
    if (any(is.na(octs)) || any(octs < 0L | octs > 255L)) return(NULL)
    # Linux /proc/self/net/tcp stores IPv4 in host little-endian byte order (127.0.0.1 -> 0100007F)
    sprintf("%02X%02X%02X%02X", octs[4L], octs[3L], octs[2L], octs[1L])
}

pandora_tcp_build_needle <- function(req) {
    if (!is.environment(req) && !is.list(req)) return(NULL)
    srv_port <- suppressWarnings(as.integer(req$SERVER_PORT)[1L])
    rem_port <- suppressWarnings(as.integer(req$REMOTE_PORT)[1L])
    rem_addr <- if (!is.null(req$REMOTE_ADDR)) trimws(as.character(req$REMOTE_ADDR)[1L]) else ""
    if (is.na(srv_port) || srv_port <= 0L || is.na(rem_port) || rem_port <= 0L || !nzchar(rem_addr)) {
        return(NULL)
    }
    rem_hex <- pandora_ipv4_to_proc_hex(rem_addr)
    if (!is.null(rem_hex)) {
        # Match local loopback port -> remote exact ip:port regardless of local bind IP
        return(list(
            proc_file = "/proc/self/net/tcp",
            needle = sprintf(":%04X %s:%04X ", srv_port, rem_hex, rem_port)
        ))
    }
    if (identical(rem_addr, "::1")) {
        return(list(
            proc_file = "/proc/self/net/tcp6",
            needle = sprintf(":%04X 00000000000000000000000001000000:%04X ", srv_port, rem_port)
        ))
    }
    NULL
}

pandora_is_tcp_peer_closed <- function(needle_info) {
    if (is.null(needle_info) || !is.list(needle_info)) return(FALSE)
    pf <- needle_info$proc_file
    needle <- needle_info$needle
    if (is.null(pf) || !nzchar(pf) || is.null(needle) || !nzchar(needle) || !file.exists(pf)) {
        return(FALSE)
    }
    lines <- tryCatch(readLines(pf, warn = FALSE), error = function(e) NULL)
    if (is.null(lines) || length(lines) < 2L) return(FALSE)
    hits <- grep(needle, lines, fixed = TRUE, value = TRUE)
    if (length(hits) == 0L) {
        # Socket vanished from kernel table (RST / closed)
        return(TRUE)
    }
    # Field 4 after whitespace trim is hex TCP state ("01" = TCP_ESTABLISHED, "08" = TCP_CLOSE_WAIT)
    parts <- strsplit(trimws(hits[1L]), "\\s+", perl = TRUE)[[1L]]
    if (length(parts) < 4L) return(FALSE)
    !identical(toupper(parts[4L]), "01")
}

pandora_cancel_tombstone_path <- function(uid, req_id) {
    uid_i <- suppressWarnings(as.integer(uid)[1L])
    if (is.na(uid_i) || uid_i <= 0L) return("")
    if (is.null(req_id) || length(req_id) != 1L || is.na(req_id)) return("")
    rid <- trimws(as.character(req_id))
    if (!grepl("^[A-Za-z0-9_-]{16,64}$", rid, perl = TRUE)) return("")
    rt <- if (base::exists("TEMP_DIR", inherits = TRUE)) as.character(base::get("TEMP_DIR", inherits = TRUE))[1L] else Sys.getenv("PANDORA_RUNTIME_PATH", "")
    if (!nzchar(rt)) return("")
    file.path(rt, "locks", "cancel", sprintf("uid_%d_%s.cancel", uid_i, rid))
}

pandora_wrap_isolated_handler <- function(
    module_scripts,
    handler_path,
    timeout_sec = 300L,
    poll_ms = 120L,
    step_label = "plumber",
    server_name = "plots",
    cacheable = identical(server_name, "plots")
) {
    force(module_scripts)
    force(handler_path)
    force(timeout_sec)
    force(poll_ms)
    force(step_label)
    force(server_name)
    force(cacheable)

    is_truthy_flag <- function(v) {
        if (isTRUE(v)) return(TRUE)
        if (is.numeric(v) && length(v) >= 1L && is.finite(v[1L]) && v[1L] != 0) return(TRUE)
        if (is.character(v) && length(v) >= 1L && tolower(trimws(v[1L])) %in% c("true", "1", "yes")) return(TRUE)
        FALSE
    }

    extract_request_force_refresh <- function(req, dots) {
        if (is_truthy_flag(dots$forceRefresh)) return(TRUE)
        if (!is.null(req$argsQuery) && is_truthy_flag(req$argsQuery$forceRefresh)) return(TRUE)
        if (!is.null(req$argsBody) && is_truthy_flag(req$argsBody$forceRefresh)) return(TRUE)
        s_raw <- dots$settings
        if (is.null(s_raw) && !is.null(req$argsQuery)) s_raw <- req$argsQuery$settings
        if (is.null(s_raw) && !is.null(req$argsBody)) s_raw <- req$argsBody$settings
        if (is.character(s_raw) && length(s_raw) >= 1L && nzchar(s_raw[1L])) {
            parsed_s <- tryCatch(jsonlite::fromJSON(s_raw[1L]), error = function(e) NULL)
            if (is.list(parsed_s) && is_truthy_flag(parsed_s$forceRefresh)) return(TRUE)
        } else if (is.list(s_raw) && is_truthy_flag(s_raw$forceRefresh)) {
            return(TRUE)
        }
        if (is.character(req$postBody) && length(req$postBody) >= 1L && nzchar(req$postBody[1L]) && grepl("forceRefresh", req$postBody[1L], fixed = TRUE)) {
            parsed_b <- tryCatch(jsonlite::fromJSON(req$postBody[1L]), error = function(e) NULL)
            if (is.list(parsed_b) && (is_truthy_flag(parsed_b$forceRefresh) || (is.list(parsed_b$settings) && is_truthy_flag(parsed_b$settings$forceRefresh)))) {
                return(TRUE)
            }
        }
        FALSE
    }

    build_fast_cache_path <- function(uid, req, dots) {
        if (!isTRUE(cacheable) || is.na(uid) || uid <= 0L) return(NULL)
        if (!exists("get_plots_cache_dir", mode = "function")) return(NULL)
        cache_dir <- tryCatch(get_plots_cache_dir(uid = uid), error = function(e) "")
        if (!nzchar(cache_dir) || !dir.exists(cache_dir)) return(NULL)

        # Include live DB file identity when selectedFileID is present so replaced/deleted files invalidate instantly
        file_ident <- ""
        sel_fid <- dots$selectedFileID
        if (is.null(sel_fid) && !is.null(req$argsQuery)) sel_fid <- req$argsQuery$selectedFileID
        if (is.null(sel_fid) && !is.null(req$argsBody)) sel_fid <- req$argsBody$selectedFileID
        sel_fid_num <- suppressWarnings(as.numeric(if (!is.null(sel_fid) && length(sel_fid) >= 1L) sel_fid[1L] else NA_real_))
        if (is.finite(sel_fid_num) && sel_fid_num > 0) {
            if (exists("pandora_assert_owns_files", mode = "function")) {
                # Only allow fast cache hit when caller still owns the file
                fd_check <- tryCatch(db.apps.getFileDetails(sel_fid_num), error = function(e) NULL)
                if (is.null(fd_check) || nrow(fd_check) == 0L) return(NULL)
                owner_col <- if ("uid" %in% names(fd_check)) suppressWarnings(as.integer(fd_check$uid[1L])) else NA_integer_
                if (!is.na(owner_col) && owner_col != uid && !isTRUE(req$is_admin)) return(NULL)
                file_ident <- paste(c(
                    as.character(fd_check$file_path[1L]),
                    if ("size" %in% names(fd_check)) as.character(fd_check$size[1L]) else "",
                    if ("file_size" %in% names(fd_check)) as.character(fd_check$file_size[1L]) else "",
                    if ("updated" %in% names(fd_check)) as.character(fd_check$updated[1L]) else ""
                ), collapse = "|")
            }
        }

        dummy_res <- new.env(parent = emptyenv())
        dummy_res$status <- 200L
        rid_raw <- dots$resampleID
        if (is.null(rid_raw) && !is.null(req$argsQuery)) rid_raw <- req$argsQuery$resampleID
        if (is.null(rid_raw) && !is.null(req$argsBody)) rid_raw <- req$argsBody$resampleID
        rid_num <- suppressWarnings(as.numeric(if (!is.null(rid_raw) && length(rid_raw) >= 1L) rid_raw[1L] else NA_real_))
        if (is.finite(rid_num) && rid_num > 0 && exists("pandora_assert_owns_resamples", mode = "function")) {
            if (!isTRUE(tryCatch(pandora_assert_owns_resamples(req, dummy_res, rid_num), error = function(e) FALSE))) return(NULL)
        }
        mids_raw <- dots$modelsIDs
        if (is.null(mids_raw) && !is.null(req$argsQuery)) mids_raw <- req$argsQuery$modelsIDs
        if (is.null(mids_raw) && !is.null(req$argsBody)) mids_raw <- req$argsBody$modelsIDs
        if (!is.null(mids_raw) && exists("pandora_assert_owns_models", mode = "function")) {
            mids_val <- if (is.character(mids_raw) && length(mids_raw) == 1L) tryCatch(jsonlite::fromJSON(mids_raw), error = function(e) mids_raw) else mids_raw
            if (length(mids_val) > 0L && !isTRUE(tryCatch(pandora_assert_owns_models(req, dummy_res, mids_val), error = function(e) FALSE))) return(NULL)
        }

        norm_dots <- dots
        if (is.list(norm_dots)) {
            norm_dots$forceRefresh <- NULL
            if (is.character(norm_dots$settings) && length(norm_dots$settings) == 1L && nzchar(norm_dots$settings)) {
                ps <- tryCatch(jsonlite::fromJSON(norm_dots$settings), error = function(e) NULL)
                if (is.list(ps)) {
                    ps$forceRefresh <- NULL
                    norm_dots$settings <- as.character(jsonlite::toJSON(ps, auto_unbox = TRUE, null = "null"))
                }
            }
        }
        norm_post <- if (!is.null(req$postBody)) as.character(req$postBody)[1L] else ""
        if (nzchar(norm_post) && grepl("forceRefresh", norm_post, fixed = TRUE)) {
            pb <- tryCatch(jsonlite::fromJSON(norm_post), error = function(e) NULL)
            if (is.list(pb)) {
                pb$forceRefresh <- NULL
                if (is.list(pb$settings)) pb$settings$forceRefresh <- NULL
                norm_post <- as.character(jsonlite::toJSON(pb, auto_unbox = TRUE, null = "null"))
            }
        }
        key_obj <- list(
            v = "plm_fast_v1",
            uid = as.integer(uid),
            step = as.character(step_label),
            path = if (!is.null(req$PATH_INFO)) as.character(req$PATH_INFO)[1L] else "",
            post = norm_post,
            dots = norm_dots,
            file_ident = file_ident
        )
        key_hash <- tolower(digest::digest(key_obj, algo = "md5", serialize = TRUE))
        list(
            cache_dir = cache_dir,
            path = file.path(cache_dir, sprintf("plm_fast_%s_%s.rds", gsub("[^A-Za-z0-9_-]", "", step_label), key_hash))
        )
    }

    verify_fast_cached_payload <- function(obj, cache_dir, uid) {
        if (!is.list(obj) || !isTRUE(obj$success)) return(FALSE)
        if (exists("pandora_verify_response_assets", mode = "function")) {
            if (!isTRUE(pandora_verify_response_assets(obj, cache_dir))) return(FALSE)
        }
        msg <- obj$message
        if (is.list(msg)) {
            check_and_reg <- function(h, ext, mime) {
                if (!is.character(h) || length(h) != 1L || is.na(h) || !nzchar(h)) return(TRUE)
                fp <- file.path(cache_dir, paste0(h, ".", ext))
                if (!file.exists(fp)) return(FALSE)
                if (exists("pandora_register_temp_artifact", mode = "function")) {
                    try(pandora_register_temp_artifact(uid, fp, mime, h), silent = TRUE)
                }
                TRUE
            }
            if (!check_and_reg(msg$saveObjectHash, "Rdata", "application/octet-stream")) return(FALSE)
            if (!check_and_reg(msg$saveDatasetHash, "csv", "text/csv; charset=utf-8")) return(FALSE)
            if (!check_and_reg(msg$saveMarkerTableHash, "csv", "text/csv; charset=utf-8")) return(FALSE)
        }
        TRUE
    }

    function(req, res, ...) {
        dots <- list(...)
        uid <- if (!is.null(req$uid)) suppressWarnings(as.integer(req$uid)[1L]) else NA_integer_
        req_id <- if (!is.null(req$pandora_request_id)) as.character(req$pandora_request_id)[1L] else ""
        cancel_file <- pandora_cancel_tombstone_path(uid, req_id)
        tcp_needle <- if (!is.null(req$pandora_tcp_needle)) req$pandora_tcp_needle else pandora_tcp_build_needle(req)

        # Pre-spawn race guard: abort immediately if cancel beacon arrived before dispatch
        if (nzchar(cancel_file) && file.exists(cancel_file)) {
            try(unlink(cancel_file), silent = TRUE)
            res$status <- 499L
            return(list(success = FALSE, status = FALSE, cancelled = TRUE, errorCode = "CLIENT_ABORTED", message = "Request cancelled by client."))
        }
        if (pandora_is_tcp_peer_closed(tcp_needle)) {
            res$status <- 499L
            return(list(success = FALSE, status = FALSE, cancelled = TRUE, errorCode = "CLIENT_ABORTED", message = "Client disconnected before execution."))
        }

        # Parent-level fast cache hit (serves verified warm RDS in ~10ms without spawning Rscript child)
        force_ref <- extract_request_force_refresh(req, dots)
        fast_cache <- build_fast_cache_path(uid, req, dots)
        if (!is.null(fast_cache)) {
            if (isTRUE(force_ref)) {
                if (file.exists(fast_cache$path)) try(unlink(fast_cache$path), silent = TRUE)
            } else if (file.exists(fast_cache$path)) {
                cached_obj <- tryCatch(readRDS(fast_cache$path), error = function(e) NULL)
                if (verify_fast_cached_payload(cached_obj, fast_cache$cache_dir, uid)) {
                    return(cached_obj)
                }
            }
        }

        backend_dir <- getwd()
        rt_dir <- if (base::exists("TEMP_DIR", inherits = TRUE)) as.character(base::get("TEMP_DIR", inherits = TRUE))[1L] else Sys.getenv("PANDORA_RUNTIME_PATH", tempdir())
        step_root <- file.path(rt_dir, "tmp", sprintf("plm_%s_p%d_%s", gsub("[^A-Za-z0-9_-]", "", step_label), as.integer(Sys.getpid()), sprintf("%08x", as.integer(stats::runif(1, 0, 2147483647)))))
        dir.create(step_root, recursive = TRUE, showWarnings = FALSE, mode = "0700")
        on.exit({
            if (nzchar(cancel_file) && file.exists(cancel_file)) {
                try(unlink(cancel_file), silent = TRUE)
            }
            if (dir.exists(step_root)) {
                try(unlink(step_root, recursive = TRUE, force = TRUE), silent = TRUE)
            }
        }, add = TRUE)

        input_rds <- file.path(step_root, "input.rds")
        output_rds <- file.path(step_root, "output.rds")
        stage_file <- file.path(step_root, "stage.txt")
        log_file <- file.path(step_root, "worker.log")

        # Extract serializable request metadata needed by Plumber handlers
        req_snapshot <- list(
            uid = uid,
            sid = req$sid,
            salt = req$salt,
            is_admin = isTRUE(req$is_admin),
            account_type = req$account_type,
            auth_type = req$auth_type,
            PATH_INFO = if (!is.null(req$PATH_INFO)) as.character(req$PATH_INFO)[1L] else "",
            REQUEST_METHOD = if (!is.null(req$REQUEST_METHOD)) as.character(req$REQUEST_METHOD)[1L] else "GET",
            QUERY_STRING = if (!is.null(req$QUERY_STRING)) as.character(req$QUERY_STRING)[1L] else "",
            postBody = if (!is.null(req$postBody)) req$postBody else "",
            argsQuery = if (!is.null(req$argsQuery)) as.list(req$argsQuery) else list(),
            argsBody = if (!is.null(req$argsBody)) as.list(req$argsBody) else list(),
            args = if (!is.null(req$args)) as.list(req$args) else list(),
            pandora_request_id = req_id
        )

        payload <- list(
            server_name = server_name,
            module_scripts = as.character(module_scripts),
            handler_path = as.character(handler_path),
            req = req_snapshot,
            dot_args = dots
        )
        saveRDS(payload, file = input_rds, compress = FALSE)

        abort_fn <- function() {
            if (nzchar(cancel_file) && file.exists(cancel_file)) {
                return(TRUE)
            }
            pandora_is_tcp_peer_closed(tcp_needle)
        }

        soft_cap_mb <- suppressWarnings(as.integer(Sys.getenv("PANDORA_PLOT_CHILD_MAX_RSS_MB", "0"))[1L])
        if (is.na(soft_cap_mb) || soft_cap_mb < 0L) soft_cap_mb <- 0L

        step_res <- pandora_run_isolated_step(
            worker_script = file.path(backend_dir, "server", "includes", "scripts", "run_isolated_plumber_job.R"),
            worker_args = c(server_name, input_rds, output_rds, stage_file),
            stage_file = stage_file,
            log_file = log_file,
            backend_dir = backend_dir,
            runtime_dir = rt_dir,
            timeout_sec = as.numeric(timeout_sec),
            initial_stage = "running",
            mem_limit_mb = soft_cap_mb,
            poll_interval_sec = max(0.05, as.numeric(poll_ms) / 1000.0),
            grace_kill_sec = 1.0,
            abort_check_fn = abort_fn,
            abort_grace_sec = 0.0,
            oom_score_adj = 600L
        )

        if (identical(step_res$kill_reason, "aborted")) {
            res$status <- 499L
            return(list(success = FALSE, status = FALSE, cancelled = TRUE, errorCode = "CLIENT_ABORTED", message = "Request cancelled by client."))
        }
        if (identical(step_res$kill_reason, "timeout")) {
            res$status <- 504L
            return(list(success = FALSE, status = FALSE, errorCode = "TIMEOUT", message = "Plot/analysis computation timed out."))
        }
        if (identical(step_res$kill_reason, "memory")) {
            res$status <- 500L
            return(list(success = FALSE, status = FALSE, errorCode = "MEMORY", message = "Plot/analysis worker exceeded memory limit."))
        }

        if (file.exists(output_rds)) {
            worker_out <- tryCatch(readRDS(output_rds), error = function(e) NULL)
            if (is.list(worker_out)) {
                if (isTRUE(worker_out$logged_custom) && is.environment(req)) {
                    req$.pandora_logged_custom <- TRUE
                }
                if (!is.null(worker_out$http_status) && is.numeric(worker_out$http_status) && worker_out$http_status != 200L) {
                    res$status <- as.integer(worker_out$http_status)
                }
                if (isTRUE(worker_out$ok)) {
                    if (!is.null(fast_cache) &&
                        (is.null(worker_out$http_status) || as.integer(worker_out$http_status) == 200L) &&
                        is.list(worker_out$result) && isTRUE(worker_out$result$success)) {
                        try({
                            if (exists("atomicSaveRDS", mode = "function")) {
                                atomicSaveRDS(worker_out$result, fast_cache$path)
                            } else {
                                tf <- paste0(fast_cache$path, ".tmp.", Sys.getpid())
                                saveRDS(worker_out$result, tf, compress = FALSE)
                                invisible(file.rename(tf, fast_cache$path))
                            }
                        }, silent = TRUE)
                    }
                    return(worker_out$result)
                }
                if (is.null(res$status) || res$status == 200L) {
                    res$status <- 500L
                }
                return(list(
                    success = FALSE,
                    status = FALSE,
                    errorCode = if (!is.null(worker_out$error_code)) as.character(worker_out$error_code)[1L] else "INTERNAL_ERROR",
                    message = pandora_sanitize_error_message(worker_out$error_message)
                ))
            }
        }

        res$status <- 500L
        err_msg <- if (!is.null(step_res$error_message) && nzchar(step_res$error_message)) {
            pandora_sanitize_error_message(step_res$error_message)
        } else {
            "Isolated plot/analysis worker terminated unexpectedly."
        }
        list(
            success = FALSE,
            status = FALSE,
            errorCode = if (!is.null(step_res$error_code)) as.character(step_res$error_code)[1L] else "WORKER_CRASH",
            message = err_msg
        )
    }
}
