#!/bin/bash
# Применяет патч nginx из noble-security автоматически, как только он появится.
# Пока установлена уязвимая 1.24.0-2ubuntu7.19 — ничего не делает.
set -euo pipefail

BASELINE="1.24.0-2ubuntu7.19"
STATE_DIR="${STATE_DIR:-/var/lib/nginx-security-watch}"
MARKER="$STATE_DIR/applied"
LOG="${LOG:-/var/log/nginx-security-watch.log}"
DRY_RUN="${DRY_RUN:-0}"

mkdir -p "$STATE_DIR"

CUR="${VERSION_OVERRIDE:-$(dpkg-query -W -f='${Version}' nginx)}"

log() { echo "$(date -u +%FT%TZ) $*" >> "$LOG"; }

if ! dpkg --compare-versions "$CUR" gt "$BASELINE"; then
    exit 0
fi

if [ -f "$MARKER" ] && [ "$(cut -d' ' -f1 "$MARKER")" = "$CUR" ]; then
    exit 0
fi

if [ "$DRY_RUN" = "1" ]; then
    echo "DRY-RUN: would test config and restart nginx for $CUR"
    exit 0
fi

if ! nginx -t >/dev/null 2>&1; then
    log "ERROR: nginx -t failed after upgrade to $CUR, restart skipped"
    exit 1
fi

systemctl restart nginx
echo "$CUR $(date -u +%FT%TZ)" > "$MARKER"
log "patched: nginx $CUR installed, nginx restarted"
exit 0
