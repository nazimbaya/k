"""Utilitaire de réparation d'images/descriptions produits par officine (sécurisé avec --dry-run)."""

from __future__ import annotations

import argparse
from pathlib import Path
import sys
from urllib.parse import quote

from kapsul_sync.config import resolve_data_dir
from kapsul_sync.firestore_client import build_field_filter, init_firestore_client
from kapsul_sync.logging_setup import ensure_utf8_stdio


def fix_products_for_owner(
    db: object,
    owner_id: str,
    storage_bucket: str = "forum-fd15c.appspot.com",
    execute: bool = False,
) -> int:
    """Enrichit les produits d'UNE seule officine depuis master_descriptions (sans requêtes N+1)."""
    print(f"[INFO] Chargement du catalogue maître (master_descriptions)...")
    master_catalog: dict[str, dict] = {}
    for mdoc in db.collection("master_descriptions").stream():  # type: ignore[attr-defined]
        mdata = mdoc.to_dict()
        if isinstance(mdata, dict):
            master_catalog[mdoc.id] = mdata

    print(f"[INFO] Analyse des produits pour ownerId='{owner_id}'...")
    query = db.collection("products").where(  # type: ignore[attr-defined]
        filter=build_field_filter("ownerId", "==", owner_id)
    )

    fixed_count = 0
    batch = db.batch()  # type: ignore[attr-defined]
    pending_in_batch = 0

    for doc in query.stream():
        data = doc.to_dict() or {}
        linked_id = str(data.get("linked_master_id", "") or "").strip()
        if not linked_id:
            continue

        image_url = str(data.get("imageUrl", "") or "").strip()
        desc = str(data.get("description", "") or "").strip()
        new_image_url = image_url
        new_desc = desc

        if not new_image_url:
            encoded = quote(linked_id, safe="")
            new_image_url = (
                f"https://firebasestorage.googleapis.com/v0/b/{storage_bucket}"
                f"/o/produits%2F{encoded}.webp?alt=media"
            )

        master_data = master_catalog.get(linked_id)
        if master_data:
            if master_data.get("imageUrl"):
                new_image_url = str(master_data["imageUrl"]).strip()
            if not desc and master_data.get("texte"):
                new_desc = str(master_data["texte"])

        update_payload: dict[str, str] = {}
        if new_image_url != image_url:
            update_payload["imageUrl"] = new_image_url
        if new_desc != desc:
            update_payload["description"] = new_desc

        if not update_payload:
            continue

        fixed_count += 1
        if execute:
            batch.update(doc.reference, update_payload)
            pending_in_batch += 1
            if pending_in_batch >= 400:
                batch.commit()
                batch = db.batch()  # type: ignore[attr-defined]
                pending_in_batch = 0
        else:
            print(f"[DRY-RUN] Mettrait à jour {doc.id} ({data.get('name')}): {list(update_payload.keys())}")

    if execute and pending_in_batch > 0:
        batch.commit()

    mode = "EXECUTION" if execute else "DRY-RUN"
    print(f"[FIN] [{mode}] {fixed_count} produit(s) concerné(s) pour ownerId='{owner_id}'.")
    return fixed_count


def main() -> int:
    ensure_utf8_stdio()
    parser = argparse.ArgumentParser(description="Réparation ciblée image/description produits par officine.")
    parser.add_argument("--owner-id", required=True, help="ownerId de la pharmacie ciblée.")
    parser.add_argument("--bucket", default="forum-fd15c.appspot.com", help="Bucket Firebase Storage.")
    parser.add_argument("--key", type=str, default=None, help="Chemin vers kapsul-firebase-adminsdk.json.")
    parser.add_argument("--execute", action="store_true", help="Applique les écritures Firestore (sinon dry-run).")
    args = parser.parse_args()

    key_path = (
        Path(args.key).expanduser().resolve()
        if args.key
        else (resolve_data_dir() / "kapsul-firebase-adminsdk.json")
    )
    db = init_firestore_client(key_path)
    fix_products_for_owner(db, owner_id=args.owner_id, storage_bucket=args.bucket, execute=args.execute)
    return 0


if __name__ == "__main__":
    sys.exit(main())
