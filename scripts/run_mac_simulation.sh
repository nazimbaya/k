#!/usr/bin/env bash
# Lance une simulation complète Apotech Sync <-> Firebase (forum-fd15c) directement sur Mac
# sans Docker, sans SQL Server et sans clé Firebase Admin SDK (utilise le simulateur SQLite + secret cloisonné).
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
SIM_DIR="/tmp/apotech_sim_mac"
mkdir -p "$SIM_DIR/logs"

echo "============================================================"
echo "  SIMULATION COMPLETE APOTECH SUR MAC (XpertPharm SQLite)"
echo "============================================================"
echo "1. Ouvre https://apotech-manager.web.app avec ton compte pharmacien de test"
echo "2. Dans Parametres -> 'Generer / Renouveler la cle PC' -> copie la cle"
echo "3. Recupere l'OwnerId (UID) du compte pharmacien"
echo ""

if [ -z "${APOTECH_PHARMACIE_UID:-}" ]; then
  read -r -p "OwnerId (UID) de la pharmacie de test : " APOTECH_PHARMACIE_UID
fi
if [ -z "${APOTECH_CONNECTOR_SECRET:-}" ]; then
  read -r -s -p "Cle connecteur PC (saisie masquee) : " APOTECH_CONNECTOR_SECRET
  echo ""
fi

export APOTECH_CONNECTOR_SECRET

cat > "$SIM_DIR/apotech_config.json" <<EOF
{
  "SERVER_NAME": "MAC_SIMULATOR\\\\XPERTPHARM5",
  "DATABASE_NAME": "XPERTPHARM5_SIM",
  "PHARMACIE_UID": "$APOTECH_PHARMACIE_UID",
  "POS_ADAPTER": "simulator",
  "AUTH_MODE": "windows",
  "FIREBASE_AUTH_MODE": "scoped_token",
  "CONNECTOR_SECRET_ENV": "APOTECH_CONNECTOR_SECRET",
  "PUBLISH_CATALOG_SNAPSHOT": true,
  "PRODUCT_DOC_ID_MODE": "scoped",
  "ORDERS_ENABLED": true,
  "CATALOGUE_INTERVAL_SECONDS": 120,
  "STOCK_INTERVAL_SECONDS": 20,
  "HEARTBEAT_INTERVAL_SECONDS": 30
}
EOF

cd "$PROJECT_DIR"

echo ""
echo "[1/3] Diagnostic complet lecture seule (--check)..."
python3 apotech_sync.py --check --data-dir "$SIM_DIR"

echo ""
echo "[2/3] Simulation cycle a blanc (--dry-run --once)..."
python3 apotech_sync.py --dry-run --once --data-dir "$SIM_DIR"

echo ""
echo "[3/3] Demarrage d'Apotech Sync en direct (Ctrl+C pour arreter proprement)..."
echo "      -> Ouvre https://apotech-manager.web.app (bandeau VERT + 8 produits)"
echo "      -> Ouvre https://apotech.web.app (voyant VERT + passe une commande BORNE-XXXX)"
echo "      -> Base SQLite simulee : $SIM_DIR/xpertpharm_sim.db"
echo ""
python3 apotech_sync.py --data-dir "$SIM_DIR"
