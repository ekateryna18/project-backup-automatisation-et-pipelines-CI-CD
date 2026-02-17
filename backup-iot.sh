#!/usr/bin/env bash
# =============================================================================
# backup-iot.sh — MongoDB backup script, reads credentials from .env
# Usage: ./backup-iot.sh
# =============================================================================
set -euo pipefail
IFS=$'\n\t'

# ─── LOAD .env ────────────────────────────────────────────────────────────────
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ENV_FILE="${SCRIPT_DIR}/.env"

if [[ -f "${ENV_FILE}" ]]; then
  set -o allexport
  source "${ENV_FILE}"
  set +o allexport
  echo "[INFO] Loaded .env from ${ENV_FILE}"
else
  echo "[WARN] No .env file found at ${ENV_FILE} — falling back to defaults"
fi

# ─── CONFIGURATION ────────────────────────────────────────────────────────────
BACKUP_ROOT="${HOME}/backups"
TIMESTAMP=$(date +"%Y-%m-%d_%H-%M-%S")

# All values come from .env
MONGO_CONTAINER="${MONGO_HOST:-mongo}"
MONGO_USER="${MONGO_USER:-}"
MONGO_PASS="${MONGO_PASS:-}"
MONGO_DB="${MONGO_DB:-}"
RETENTION_DAYS="${BACKUP_RETENTION_DAYS:-7}"
NOTIFICATION_WEBHOOK="${NOTIFICATION_WEBHOOK:-}"

# ─── HELPERS ──────────────────────────────────────────────────────────────────
log()   { echo "[$(date +%T)] $*"; }
error() { echo "[ERROR] $*" >&2; }

on_error() {
  error "Script failed at line $1 (exit code $2)"
  exit "$2"
}
trap 'on_error ${LINENO:-0} "$?"' ERR

# ─── NOTIFICATION ─────────────────────────────────────────────────────────────
notify() {
  local message="$1"
  if [[ -z "${NOTIFICATION_WEBHOOK}" ]]; then
    log "No webhook configured — skipping notification (normal in dev)"
    return
  fi
  curl -s -X POST "${NOTIFICATION_WEBHOOK}" \
    -H "Content-Type: application/json" \
    -d "{\"text\": \"[${ENVIRONMENT:-unknown}] ${message}\"}" \
    && log "Slack notification sent" \
    || log "Slack notification failed (non-blocking)"
}

# ─── MONGODB BACKUP MODULE ────────────────────────────────────────────────────
backup_mongo() {
  local container="$1"
  local workdir="$2"

  mkdir -p "${workdir}"
  log "Starting MongoDB backup → ${workdir}"

  # Use a URI — more reliable than separate --username/--password flags
  # 127.0.0.1 instead of localhost avoids IPv6 resolution issues inside container
  local uri
  if [[ -n "${MONGO_USER}" && -n "${MONGO_PASS}" ]]; then
    uri="mongodb://${MONGO_USER}:${MONGO_PASS}@127.0.0.1:27017/?authSource=admin"
    log "Auth enabled (user: ${MONGO_USER})"
  else
    uri="mongodb://127.0.0.1:27017/"
    log "No auth — connecting without credentials"
  fi

  local dump_cmd="mongodump --uri=\"${uri}\" --archive=/tmp/mongo_backup.archive --gzip"

  if [[ -n "${MONGO_DB}" ]]; then
    dump_cmd+=" --db=${MONGO_DB}"
    log "Backing up database: ${MONGO_DB}"
  else
    log "Backing up ALL databases"
  fi

  # Run inside the container, then copy the archive out to the host
  docker exec "${container}" sh -c "${dump_cmd}"
  docker cp "${container}:/tmp/mongo_backup.archive" "${workdir}/mongo_backup.archive"

  log "Archive created: ${workdir}/mongo_backup.archive"

  # Metadata
  {
    echo "Backup timestamp : ${TIMESTAMP}"
    echo "Container        : ${container}"
    echo "Database         : ${MONGO_DB:-ALL}"
    echo "Environment      : ${ENVIRONMENT:-unknown}"
    echo "Auth user        : ${MONGO_USER:-none}"
  } > "${workdir}/backup_info.txt"

  log "Metadata saved: ${workdir}/backup_info.txt"
}

# ─── TARGET YOUR CONTAINER DIRECTLY ───────────────────────────────────────────
run_backup() {
  log "Targeting container: ${MONGO_CONTAINER}"

  # Verify it is actually running before trying anything
  if ! docker ps --format '{{.Names}}' | grep -q "^${MONGO_CONTAINER}$"; then
    error "Container '${MONGO_CONTAINER}' is not running. Check with: docker ps"
    exit 1
  fi

  local workdir="${BACKUP_ROOT}/${MONGO_CONTAINER}_${TIMESTAMP}"
  backup_mongo "${MONGO_CONTAINER}" "${workdir}"
  log "Backup saved to: ${workdir}"
}

# ─── CLEANUP OLD BACKUPS ──────────────────────────────────────────────────────
cleanup_old_backups() {
  log "Cleaning up backups older than ${RETENTION_DAYS} days..."
  find "${BACKUP_ROOT}" -maxdepth 1 -type d -mtime +"${RETENTION_DAYS}" -exec rm -rf {} +
  log "Cleanup done."
}

# ─── MAIN ─────────────────────────────────────────────────────────────────────
main() {
  log "=== MongoDB Backup started (env: ${ENVIRONMENT:-unknown}) ==="
  mkdir -p "${BACKUP_ROOT}"

  run_backup
  cleanup_old_backups

  notify "Backup complete — env: ${ENVIRONMENT:-unknown}, retention: ${RETENTION_DAYS} days"
  log "=== Backup complete ==="
}

main "$@"