#!/usr/bin/env bash
#===============================================================================
# 08_cron_audit.sh
# Purpose : Inventory all scheduled work (system cron, per-user cron,
#           /etc/cron.d, systemd timers) and flag insecure job scripts.
# Usage   : ./08_cron_audit.sh
# Notes   : Read-only. Root recommended to see all users' crontabs.
#===============================================================================
source "$(dirname "$0")/lib_common.sh"
need_root || :

hdr "/etc/crontab"
[ -f /etc/crontab ] && grep -vE '^\s*#|^\s*$' /etc/crontab | tee -a "$OUTFILE"

hdr "/etc/cron.d/*"
if [ -d /etc/cron.d ]; then
    for f in /etc/cron.d/*; do
        [ -f "$f" ] || continue
        echo "--- $f ---" | tee -a "$OUTFILE"
        grep -vE '^\s*#|^\s*$' "$f" | tee -a "$OUTFILE"
    done
fi

hdr "/etc/cron.{hourly,daily,weekly,monthly}"
for d in hourly daily weekly monthly; do
    DIR="/etc/cron.${d}"
    [ -d "$DIR" ] || continue
    echo "--- $DIR ---" | tee -a "$OUTFILE"
    collect ls -l "$DIR" | tee -a "$OUTFILE"
done

hdr "Per-user crontabs"
user_crontabs=()
spool_found=false
for spool in /var/spool/cron /var/spool/cron/crontabs; do
    [[ -d $spool ]] || continue
    spool_found=true
    if [[ ! -r $spool || ! -x $spool ]]; then
        unknown "Cannot enumerate cron spool: $spool"
        continue
    fi
    for file in "$spool"/*; do
        [[ -f $file ]] || continue
        if [[ -L $file || ! -r $file ]]; then
            unknown "Cannot verify cron entry: $file"
            continue
        fi
        user_crontabs+=("$file")
        log "--- user: ${file##*/} ---"
        # awk succeeds for a readable crontab containing only comments.
        collect awk '!/^[[:space:]]*(#|$)/' "$file" | tee -a "$OUTFILE"
    done
done
if [[ $spool_found == false ]] && command -v crontab >/dev/null 2>&1; then
    for u in $(cut -f1 -d: /etc/passwd); do
        CT=$(crontab -l -u "$u" 2>/dev/null); rc=$?
        ((rc == 0)) || unknown "Crontab unavailable/absent for $u (exit $rc); not classified as clean"
        if [ -n "$CT" ]; then
            echo "--- user: $u ---" | tee -a "$OUTFILE"
            echo "$CT" | grep -vE '^\s*#|^\s*$' | tee -a "$OUTFILE"
        fi
    done
fi

hdr "systemd timers (modern cron replacement)"
collect systemctl list-timers --all --no-legend 2>/dev/null | tee -a "$OUTFILE"

hdr "Security check: cron job scripts that are world-writable"
FOUND_INSECURE=0
for src in /etc/crontab /etc/cron.d/* "${user_crontabs[@]}"; do
    [ -f "$src" ] || continue
    collect awk '
        /^[[:space:]]*#/ { next }
        { while (match($0, /\/[^[:space:]]+\.(sh|py|pl)/)) {
            print substr($0, RSTART, RLENGTH)
            $0 = substr($0, RSTART + RLENGTH)
        } }
    ' "$src" | while IFS= read -r script; do
        if [ -f "$script" ] && mode=$(collect stat -c %a -- "$script") && (( (8#$mode & 0002) != 0 )); then
            crit "Cron job script is world-writable: $script (referenced in $src)"
            FOUND_INSECURE=1
        fi
    done
done
if ((FOUND_INSECURE == 0)) && [[ ! -s $RUN_DIR/unknown ]]; then
    log "No world-writable scripts detected among recognized cron references."
fi

summary_exit
