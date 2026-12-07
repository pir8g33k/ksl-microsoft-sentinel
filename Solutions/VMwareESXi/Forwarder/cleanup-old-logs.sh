#!/usr/bin/env bash
# Housekeeping for ESXi logs on the custom partition.
#   - gzips daily files that are no longer being written (older than today)
#   - deletes files older than N days (default 30)
#
# rsyslog already writes one file per host per day (<YYYY-MM-DD>.log), so
# logrotate is not needed. install-forwarder.sh adds this to cron:
#   /etc/cron.d/esxi-log-cleanup:  15 2 * * * root /opt/esxi-forwarder/cleanup-old-logs.sh 30
set -euo pipefail

DAYS="${1:-30}"
LOG_ROOT="/data/syslog/exsivmware"
TODAY="$(date +%F)"

[[ -d "$LOG_ROOT" ]] || exit 0

# Compress finished daily files (not today's file, which rsyslog still has open)
find "$LOG_ROOT" -type f -name '*.log' ! -name "${TODAY}.log" -mmin +60 -exec gzip -9 {} \;

# Expire old files and empty host folders
find "$LOG_ROOT" -type f -name '*.log.gz' -mtime +"$DAYS" -delete
find "$LOG_ROOT" -mindepth 1 -type d -empty -delete
