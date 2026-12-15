#!/bin/bash
#
# Full filesystem backup of /srv without stopping services.
# Creates a timestamped .tar.gz archive in /backup.
#
# Usage: sudo /srv/scripts/srv-backup.sh
#

set -u

BACKUP_DIR="/backup"
SOURCE_DIR="/srv"
LOG_DIR="/srv/logs/backups"
LOCK_FILE="/var/run/srv-backup.lock"
RETENTION_DAYS=14
MIN_FREE_GB=25

DATE=$(date +%Y-%m-%d_%H%M)
ARCHIVE_NAME="srv_full_${DATE}.tar.gz"
ARCHIVE_PATH="${BACKUP_DIR}/${ARCHIVE_NAME}"
TEMP_PATH="${BACKUP_DIR}/.${ARCHIVE_NAME}.tmp"
LOG_FILE="${LOG_DIR}/srv_backup_${DATE}.log"

log() {
    local msg="[$(date '+%Y-%m-%d %H:%M:%S')] $*"
    echo "$msg"
    echo "$msg" >> "$LOG_FILE"
}

cleanup() {
  local exit_code=$?
  if [[ $exit_code -ne 0 ]]; then
    log "ERROR: Backup failed (exit code: $exit_code)"
    rm -f "$TEMP_PATH"
  fi
  flock -u 200 2>/dev/null || true
}

require_root() {
  if [[ $EUID -ne 0 ]]; then
    echo "This script must be run as root." >&2
    exit 1
  fi
}

check_prerequisites() {
  if [[ ! -d "$SOURCE_DIR" ]]; then
    log "ERROR: Source directory $SOURCE_DIR does not exist."
    exit 1
  fi

  mkdir -p "$BACKUP_DIR" "$LOG_DIR"

  local free_kb
  free_kb=$(df -Pk "$BACKUP_DIR" | awk 'NR==2 {print $4}')
  local free_gb=$((free_kb / 1024 / 1024))

  if [[ $free_gb -lt $MIN_FREE_GB ]]; then
    log "ERROR: Not enough free space on $BACKUP_DIR (${free_gb}G available, ${MIN_FREE_GB}G required)."
    exit 1
  fi

  log "Free space on $BACKUP_DIR: ${free_gb}G"
}

acquire_lock() {
  exec 200>"$LOCK_FILE"
  if ! flock -n 200; then
    log "ERROR: Another backup is already running."
    exit 1
  fi
}

run_backup() {
  log "Starting backup of $SOURCE_DIR -> $ARCHIVE_PATH"

  # Low CPU/IO priority to minimize impact on running services.
  # --one-file-system: stay on /srv mount only.
  # --warning=no-file-changed: tolerate files modified during backup (live services).
  # --ignore-failed-read: skip unreadable files instead of aborting.
  nice -n 19 ionice -c 3 tar \
    --create \
    --gzip \
    --file="$TEMP_PATH" \
    --one-file-system \
    --warning=no-file-changed \
    --ignore-failed-read \
    --exclude='*.tmp' \
    --exclude='*/.srv-backup.lock' \
    -C / \
    srv

  local tar_exit=$?
  if [[ $tar_exit -gt 1 ]]; then
    log "ERROR: tar failed with exit code $tar_exit"
    rm -f "$TEMP_PATH"
    exit "$tar_exit"
  fi

  if [[ $tar_exit -eq 1 ]]; then
    log "WARNING: tar completed with file-change warnings (expected on live server)."
  fi

  mv -f "$TEMP_PATH" "$ARCHIVE_PATH"
  chmod 600 "$ARCHIVE_PATH"

  local size
  size=$(du -h "$ARCHIVE_PATH" | cut -f1)
  log "Backup completed: $ARCHIVE_PATH ($size)"
}

cleanup_old_backups() {
  local removed
  removed=$(find "$BACKUP_DIR" -maxdepth 1 -name 'srv_full_*.tar.gz' -mtime +"$RETENTION_DAYS" -print -delete | wc -l)
  if [[ $removed -gt 0 ]]; then
    log "Removed $removed backup(s) older than ${RETENTION_DAYS} days."
  fi
}

main() {
  require_root
  mkdir -p "$LOG_DIR"
  trap cleanup EXIT

  acquire_lock
  check_prerequisites
  run_backup
  cleanup_old_backups

  log "Done."
}

main "$@"