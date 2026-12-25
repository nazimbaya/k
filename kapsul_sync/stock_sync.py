"""Synchronisation différentielle des stocks et prix (SQL -> Firestore)."""

from __future__ import annotations

import logging
import threading
from dataclasses import dataclass
from typing import Any, Callable, Optional

from .config import AppConfig
from .firestore_client import (
    FirestoreUpsertOp,
    commit_upsert_batches,
    get_server_timestamp,
    make_product_doc_id,
    maybe_publish_catalog_snapshot,
)
from .sql_client import SqlHealthCoordinator, SqlRepository, StockRow
from .sync_state import SyncStateStore, compute_payload_hash

LOGGER = logging.getLogger("kapsul.stocks")


@dataclass(frozen=True)
class StockSyncResult:
    success: bool
    total_sql_rows: int = 0
    changed_rows: int = 0
    written_rows: int = 0
    dry_run: bool = False
    skipped_unhealthy_sql: bool = False


def build_stock_state_fingerprint(owner_id: str, row: StockRow) -> dict[str, Any]:
    """Champs déterministes utilisés pour le calcul du hash delta (hors SERVER_TIMESTAMP)."""
    return {
        "ownerId": owner_id,
        "ref_code": row.code_produit,
        "price": round(row.price, 4),
        "stock_disponible": round(row.stock, 4),
        "isAvailable": row.stock > 0.0,
    }


def sync_stocks(
    db: Any,
    sql_repo: SqlRepository,
    health: SqlHealthCoordinator,
    state_store: SyncStateStore,
    config: AppConfig,
    dry_run: bool = False,
    force_full: bool = False,
    stop_event: Optional[threading.Event] = None,
    timestamp_provider: Callable[[], Any] = get_server_timestamp,
) -> StockSyncResult:
    """Synchronise uniquement les produits dont le prix ou le stock a changé."""
    if not health.ensure_available(auth_mode=config.auth_mode):
        return StockSyncResult(success=False, dry_run=dry_run, skipped_unhealthy_sql=True)

    LOGGER.info("[WORKER] Vérification des stocks et prix...")
    try:
        rows = sql_repo.fetch_stock_prices()
        health.report_success()
    except Exception as exc:
        health.report_failure(exc, auth_mode=config.auth_mode)
        return StockSyncResult(success=False, dry_run=dry_run)

    full_reconcile = force_full or state_store.needs_full_reconcile(
        "stocks", config.full_reconcile_interval_seconds
    )

    operations: list[FirestoreUpsertOp] = []
    pending_hashes: dict[str, str] = {}
    server_ts = None if dry_run else timestamp_provider()

    for row in rows:
        doc_id = make_product_doc_id(config.pharmacie_uid, row.code_produit, config.product_doc_id_mode)
        fingerprint = build_stock_state_fingerprint(config.pharmacie_uid, row)
        digest = compute_payload_hash(fingerprint)
        if full_reconcile or state_store.has_changed("stocks", doc_id, digest):
            payload = dict(fingerprint)
            payload["last_updated"] = server_ts
            operations.append(FirestoreUpsertOp(collection="products", doc_id=doc_id, payload=payload, merge=True))
            pending_hashes[doc_id] = digest

    if dry_run:
        LOGGER.info(
            "[WORKER] [DRY-RUN] %d produits lus en SQL, %d stocks/prix modifiés à pousser (full=%s).",
            len(rows),
            len(operations),
            full_reconcile,
        )
        return StockSyncResult(
            success=True,
            total_sql_rows=len(rows),
            changed_rows=len(operations),
            written_rows=0,
            dry_run=True,
        )

    if not operations:
        if full_reconcile:
            state_store.update_hashes("stocks", {}, mark_full_reconcile=True)
        LOGGER.info("[WORKER] [OK] Aucun changement de stock/prix (%d produits vérifiés).", len(rows))
        return StockSyncResult(
            success=True,
            total_sql_rows=len(rows),
            changed_rows=0,
            written_rows=0,
        )

    try:
        written = commit_upsert_batches(
            db=db,
            operations=operations,
            batch_size=config.firestore_batch_size,
            stop_event=stop_event,
        )
    except Exception as exc:
        LOGGER.error("[WORKER] Echec d'écriture Firestore stocks : %s", exc)
        return StockSyncResult(
            success=False,
            total_sql_rows=len(rows),
            changed_rows=len(operations),
            written_rows=0,
        )

    if written == len(operations):
        state_store.update_hashes("stocks", pending_hashes, mark_full_reconcile=full_reconcile)
    if written > 0:
        maybe_publish_catalog_snapshot(db, config)

    LOGGER.info(
        "[WORKER] [OK] Stocks/prix mis à jour : %d/%d produits modifiés (total SQL: %d).",
        written,
        len(operations),
        len(rows),
    )
    return StockSyncResult(
        success=True,
        total_sql_rows=len(rows),
        changed_rows=len(operations),
        written_rows=written,
    )
