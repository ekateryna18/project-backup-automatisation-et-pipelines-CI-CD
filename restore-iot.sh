#!/usr/bin/env bash
# =============================================================================
# restore-iot.sh — Script de restauration MongoDB
# Usage: ./restore-iot.sh [--dev] [chemin/vers/archive]
# Exemples:
#   ./restore-iot.sh --dev                                  (dernière sauvegarde)
#   ./restore-iot.sh --dev ~/backups/mongo_2026-02-17_13-12-22
#   ./restore-iot.sh                                        (mode interactif prod)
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
  echo "[INFO] .env chargé depuis ${ENV_FILE}"
else
  echo "[WARN] Aucun fichier .env trouvé — utilisation des valeurs par défaut"
fi

# ─── CONFIGURATION ────────────────────────────────────────────────────────────
BACKUP_ROOT="${HOME}/backups"
MONGO_CONTAINER="${MONGO_HOST:-mongo}"
MONGO_USER="${MONGO_USER:-}"
MONGO_PASS="${MONGO_PASS:-}"
MONGO_DB="${MONGO_DB:-}"
NOTIFICATION_WEBHOOK="${NOTIFICATION_WEBHOOK:-}"

# ─── HELPERS ──────────────────────────────────────────────────────────────────
log()     { echo "[$(date +%T)] $*"; }
error()   { echo "[ERREUR] $*" >&2; }
success() { echo "[$(date +%T)] ✅ $*"; }

on_error() {
  error "Échec à la ligne $1 (code $2)"
  exit "$2"
}
trap 'on_error ${LINENO:-0} "$?"' ERR

# ─── NOTIFICATION ─────────────────────────────────────────────────────────────
notify() {
  local message="$1"
  if [[ -z "${NOTIFICATION_WEBHOOK}" ]]; then
    log "Pas de webhook configuré — notification ignorée"
    return
  fi
  curl -s -X POST "${NOTIFICATION_WEBHOOK}" \
    -H "Content-Type: application/json" \
    -d "{\"text\": \"[${ENVIRONMENT:-unknown}] ${message}\"}" \
    && log "Notification Slack envoyée" \
    || log "Notification Slack échouée (non bloquant)"
}

# ─── TROUVER LA DERNIÈRE SAUVEGARDE ───────────────────────────────────────────
find_latest_backup() {
  # Cherche le dossier de backup le plus récent pour ce conteneur
  local latest
  latest=$(find "${BACKUP_ROOT}" -maxdepth 1 -type d -name "${MONGO_CONTAINER}_*" \
    | sort | tail -n 1)

  if [[ -z "${latest}" ]]; then
    error "Aucune sauvegarde trouvée dans ${BACKUP_ROOT} pour le conteneur '${MONGO_CONTAINER}'"
    exit 1
  fi

  echo "${latest}"
}

# ─── VÉRIFIER LE CHECKSUM ─────────────────────────────────────────────────────
verify_checksum() {
  local backup_dir="$1"

  if [[ ! -f "${backup_dir}/checksums.sha256" ]]; then
    log "⚠️  Pas de fichier checksums.sha256 — vérification ignorée"
    return
  fi

  log "Vérification du checksum..."
  if (cd "${backup_dir}" && sha256sum -c checksums.sha256 --quiet); then
    success "Checksum OK — archive intègre"
  else
    error "Checksum INVALIDE — l'archive est corrompue ou modifiée !"
    exit 1
  fi
}

# ─── RESTAURATION MONGODB ─────────────────────────────────────────────────────
restore_mongo() {
  local backup_dir="$1"
  local archive="${backup_dir}/mongo_backup.archive"

  if [[ ! -f "${archive}" ]]; then
    error "Archive introuvable : ${archive}"
    exit 1
  fi

  # Vérifier le checksum avant de restaurer
  verify_checksum "${backup_dir}"

  log "Copie de l'archive dans le conteneur..."
  docker cp "${archive}" "${MONGO_CONTAINER}:/tmp/mongo_restore.archive"

  # Construire l'URI de connexion
  local uri
  if [[ -n "${MONGO_USER}" && -n "${MONGO_PASS}" ]]; then
    uri="mongodb://${MONGO_USER}:${MONGO_PASS}@127.0.0.1:27017/?authSource=admin"
    log "Authentification activée (user: ${MONGO_USER})"
  else
    uri="mongodb://127.0.0.1:27017/"
  fi

  local restore_cmd="mongorestore --uri=\"${uri}\" --archive=/tmp/mongo_restore.archive --gzip"

  # Si une DB spécifique est ciblée
  if [[ -n "${MONGO_DB}" ]]; then
    restore_cmd+=" --nsInclude=${MONGO_DB}.*"
    log "Restauration de la base : ${MONGO_DB}"
  else
    log "Restauration de TOUTES les bases"
    restore_cmd+=" --drop"   # supprime les collections existantes avant de restaurer
  fi

  log "Lancement de mongorestore..."
  docker exec "${MONGO_CONTAINER}" sh -c "${restore_cmd}"

  # Nettoyage de l'archive temporaire dans le conteneur
  docker exec "${MONGO_CONTAINER}" rm -f /tmp/mongo_restore.archive

  success "Restauration terminée depuis : ${backup_dir}"
}

# ─── AFFICHER LE RÉSUMÉ DU BACKUP ─────────────────────────────────────────────
show_backup_info() {
  local backup_dir="$1"
  if [[ -f "${backup_dir}/backup_info.txt" ]]; then
    echo ""
    echo "────── Informations de la sauvegarde ──────"
    cat "${backup_dir}/backup_info.txt"
    echo "───────────────────────────────────────────"
    echo ""
  fi
}

# ─── MODE DEV (rapide, sans confirmation) ─────────────────────────────────────
mode_dev() {
  local backup_dir="$1"

  log "=== MODE DEV — Restauration sans confirmation ==="
  log "Conteneur cible : ${MONGO_CONTAINER}"

  show_backup_info "${backup_dir}"
  restore_mongo "${backup_dir}"
  notify "🔄 Restauration DEV effectuée depuis : ${backup_dir}"
}

# ─── MODE PROD (interactif, avec confirmations) ────────────────────────────────
mode_prod() {
  local backup_dir="$1"

  echo ""
  echo "🚨 ATTENTION : Restauration en cours sur PRODUCTION"
  echo ""
  show_backup_info "${backup_dir}"
  echo "Archive  : ${backup_dir}/mongo_backup.archive"
  echo "Conteneur: ${MONGO_CONTAINER}"
  echo ""

  read -rp "Environnement cible [dev/prod] : " restore_target
  if [[ "${restore_target}" != "prod" && "${restore_target}" != "dev" ]]; then
    error "Environnement invalide. Abandon."
    exit 1
  fi

  read -rp "⚠️  Confirmer la restauration sur '${restore_target}' ? [yes/no] : " confirm
  if [[ "${confirm}" != "yes" ]]; then
    log "Restauration annulée."
    exit 0
  fi

  log "=== MODE PROD — Restauration confirmée sur '${restore_target}' ==="
  restore_mongo "${backup_dir}"
  notify "🔄 Restauration PROD effectuée depuis : ${backup_dir}"
}

# ─── MAIN ─────────────────────────────────────────────────────────────────────
main() {
  local dev_mode=false
  local backup_dir=""

  # Lire les arguments
  for arg in "$@"; do
    case "${arg}" in
      --dev) dev_mode=true ;;
      *)     backup_dir="${arg}" ;;
    esac
  done

  # Si aucun dossier précisé, prendre le plus récent
  if [[ -z "${backup_dir}" ]]; then
    backup_dir=$(find_latest_backup)
    log "Aucun dossier précisé — utilisation du plus récent : ${backup_dir}"
  fi

  # Vérifier que le conteneur tourne
  if ! docker ps --format '{{.Names}}' | grep -q "^${MONGO_CONTAINER}$"; then
    error "Conteneur '${MONGO_CONTAINER}' introuvable. Vérifiez avec : docker ps"
    exit 1
  fi

  if [[ "${dev_mode}" == true ]]; then
    mode_dev "${backup_dir}"
  else
    mode_prod "${backup_dir}"
  fi
}

main "$@"