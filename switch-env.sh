#!/usr/bin/env bash
# =============================================================================
# switch-env.sh — Switch between dev and prod environments
# Usage: ./switch-env.sh [dev|prod]
# =============================================================================
set -euo pipefail

ENV=${1:-dev}

# ─── HELPERS ──────────────────────────────────────────────────────────────────
log()   { echo "[$(date +%T)] $*"; }
error() { echo "[ERROR] $*" >&2; exit 1; }

# ─── CHECKS ───────────────────────────────────────────────────────────────────
if [[ ! -f ".env.${ENV}" ]]; then
  error "File .env.${ENV} not found. Did you create it?"
fi

# ─── SWITCH ───────────────────────────────────────────────────────────────────
log "Switching to environment: ${ENV}"

# Copy the right .env file
cp ".env.${ENV}" .env
log "Copied .env.${ENV} → .env"

if [[ "${ENV}" == "prod" ]]; then
  log "Starting PRODUCTION stack (port closed, resource limits active)..."
  docker compose -f docker-compose.yml -f docker-compose.prod.yml up -d

elif [[ "${ENV}" == "dev" ]]; then
  log "Starting DEVELOPMENT stack (port 27017 exposed, relaxed limits)..."
  docker compose up -d

else
  error "Unknown environment '${ENV}'. Usage: $0 [dev|prod]"
fi

log "Stack is up. Current environment: ${ENV}"
log "Run 'docker ps' to verify."