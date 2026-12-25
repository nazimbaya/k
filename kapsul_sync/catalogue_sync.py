"""Synchronisation structurelle du catalogue produits (SQL -> Firestore) avec delta sync."""

from __future__ import annotations

import logging
import threading
from dataclasses import dataclass
from typing import Any, Mapping, Optional
from urllib.parse import quote

from .config import AppConfig
from .firestore_client import (
    FirestoreUpsertOp,
    build_field_filter,
    commit_upsert_batches,
    make_product_doc_id,
    maybe_publish_catalog_snapshot,
)
from .sql_client import CatalogueRow, SqlHealthCoordinator, SqlRepository
from .sync_state import SyncStateStore, compute_payload_hash

LOGGER = logging.getLogger("kapsul.catalogue")


@dataclass(frozen=True)
class CatalogueSyncResult:
    success: bool
    total_sql_rows: int = 0
    changed_rows: int = 0
    written_rows: int = 0
    dry_run: bool = False
    skipped_unhealthy_sql: bool = False


def build_catalogue_payload(
    row: CatalogueRow,
    owner_id: str,
    storage_bucket: str,
    master_catalog: Mapping[str, Mapping[str, Any]],
    preserve_manual_media: bool = False,
) -> dict[str, Any]:
    """Construit le document produit Firestore à partir d'une ligne SQL et du master_catalog.

    Si ``preserve_manual_media=True`` (produit personnalisé manuellement dans Apotech Manager),
    ``imageUrl`` et ``description`` ne sont pas réécrits afin de ne jamais écraser l'édition du pharmacien.
    """
    payload: dict[str, Any] = {
        "ownerId": owner_id,
        "ref_code": row.code_produit,
        "name": row.designation,
        "category": row.category,
    }

    if row.code_barre:
        encoded_barcode = quote(row.code_barre, safe="")
        payload["linked_master_id"] = row.code_barre
        if not preserve_manual_media:
            payload["imageUrl"] = (
                f"https://firebasestorage.googleapis.com/v0/b/{storage_bucket}"
                f"/o/produits%2F{encoded_barcode}.webp?alt=media"
            )
            master_entry = master_catalog.get(row.code_barre)
            if master_entry:
                master_img = master_entry.get("imageUrl")
                if master_img:
                    payload["imageUrl"] = str(master_img)
                if "texte" in master_entry and master_entry["texte"] is not None:
                    payload["description"] = master_entry["texte"]

    return payload


def _load_manual_override_ids(db: Any, owner_id: str) -> set[str]:
    """Récupère les IDs produits marqués manualOverride=True dans Apotech Manager (coût quasi nul)."""
    protected: set[str] = set()
    if db is None:
        return protected
    try:
        query = (
            db.collection("products")
            .where(filter=build_field_filter("ownerId", "==", owner_id))
            .where(filter=build_field_filter("manualOverride", "==", True))
        )
        for doc in query.stream():
            protected.add(doc.id)
    except Exception as exc:
        LOGGER.debug("[CATALOGUE] Lecture manualOverride ignorée (index absent ou mode offline) : %s", exc)
    return protected


def _load_master_catalog(db: Any) -> dict[str, dict[str, Any]]:
    master_catalog: dict[str, dict[str, Any]] = {}
    try:
        for doc in db.collection("master_descriptions").stream():
            data = doc.to_dict()
            if isinstance(data, dict):
                master_catalog[doc.id] = data
    except Exception as exc:
        LOGGER.warning("[CATALOGUE] Lecture master_descriptions échouée (poursuite sans enrichissement) : %s", exc)
    return master_catalog


def sync_catalogue(
    db: Any,
    sql_repo: SqlRepository,
    health: SqlHealthCoordinator,
    state_store: SyncStateStore,
    config: AppConfig,
    dry_run: bool = False,
    force_full: bool = False,
    stop_event: Optional[threading.Event] = None,
) -> CatalogueSyncResult:
    """Synchronise le catalogue structurel avec filtrage delta et fermeture SQL avant I/O Firestore."""
    if not health.ensure_available(auth_mode=config.auth_mode):
        return CatalogueSyncResult(success=False, dry_run=dry_run, skipped_unhealthy_sql=True)

    LOGGER.info("[CATALOGUE] Démarrage de la synchronisation structurelle...")
    try:
        rows = sql_repo.fetch_catalogue_products()
        health.report_success()
    except Exception as exc:
        health.report_failure(exc, auth_mode=config.auth_mode)
        return CatalogueSyncResult(success=False, dry_run=dry_run)

    master_catalog = _load_master_catalog(db) if db is not None else {}
    manual_override_ids = _load_manual_override_ids(db, config.pharmacie_uid)
    full_reconcile = force_full or state_store.needs_full_reconcile(
        "catalogue", config.full_reconcile_interval_seconds
    )

    operations: list[FirestoreUpsertOp] = []
    pending_hashes: dict[str, str] = {}

    for row in rows:
        doc_id = make_product_doc_id(config.pharmacie_uid, row.code_produit, config.product_doc_id_mode)
        payload = build_catalogue_payload(
            row=row,
            owner_id=config.pharmacie_uid,
            storage_bucket=config.firebase_storage_bucket,
            master_catalog=master_catalog,
            preserve_manual_media=(doc_id in manual_override_ids),
        )
        digest = compute_payload_hash(payload)
        if full_reconcile or state_store.has_changed("catalogue", doc_id, digest):
            operations.append(FirestoreUpsertOp(collection="products", doc_id=doc_id, payload=payload, merge=True))
            pending_hashes[doc_id] = digest

    if dry_run:
        LOGGER.info(
            "[CATALOGUE] [DRY-RUN] %d produits lus en SQL, %d à écrire dans Firestore (full=%s).",
            len(rows),
            len(operations),
            full_reconcile,
        )
        return CatalogueSyncResult(
            success=True,
            total_sql_rows=len(rows),
            changed_rows=len(operations),
            written_rows=0,
            dry_run=True,
        )

    if not operations:
        if full_reconcile:
            state_store.update_hashes("catalogue", {}, mark_full_reconcile=True)
        LOGGER.info("[CATALOGUE] [OK] Aucun changement détecté (%d produits vérifiés).", len(rows))
        return CatalogueSyncResult(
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
        LOGGER.error("[CATALOGUE] Echec d'écriture Firestore : %s", exc)
        return CatalogueSyncResult(
            success=False,
            total_sql_rows=len(rows),
            changed_rows=len(operations),
            written_rows=0,
        )

    if written == len(operations):
        state_store.update_hashes("catalogue", pending_hashes, mark_full_reconcile=full_reconcile)
    if written > 0:
        maybe_publish_catalog_snapshot(db, config)

    LOGGER.info(
        "[CATALOGUE] [OK] Synchronisation terminée : %d/%d produits mis à jour (total SQL: %d).",
        written,
        len(operations),
        len(rows),
    )
    return CatalogueSyncResult(
        success=True,
        total_sql_rows=len(rows),
        changed_rows=len(operations),
        written_rows=written,
    )
