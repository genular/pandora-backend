#!/usr/bin/env bash
# Trampoline executed inside a fresh OS session (created natively via processx setsid) for each isolated
# ML model or preprocessing/RFE child step. Closes every inherited file descriptor > 2
# (preventing flock lock or socket inheritance) and raises oom_score_adj so the Linux
# OOM-killer prefers terminating the single greedy ML child over core services.

set -euo pipefail

if [ -d /proc/self/fd ]; then
    for fd_path in /proc/self/fd/*; do
        fd="${fd_path##*/}"
        if [[ "$fd" =~ ^[0-9]+$ ]] && [ "$fd" -gt 2 ]; then
            eval "exec ${fd}>&-" 2>/dev/null || true
        fi
    done
fi
unset PANDORA_SLOT_LOCK_FD

OOM_ADJ="${PANDORA_WORKER_OOM_SCORE_ADJ:-500}"
if [[ "$OOM_ADJ" =~ ^[0-9]+$ ]] && [ "$OOM_ADJ" -le 1000 ] && [ -w /proc/self/oom_score_adj ]; then
    printf '%s' "$OOM_ADJ" > /proc/self/oom_score_adj 2>/dev/null || true
fi

exec "$@"
