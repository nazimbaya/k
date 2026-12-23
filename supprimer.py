"""Utilitaire de maintenance Firestore : suppression ciblée par date (sécurisé avec --dry-run)."""

from __future__ import annotations

import argparse
import datetime
from datetime import timezone
from pathlib import Path
import sys

from kapsul_sync.config import resolve_data_dir
from kapsul_sync.firestore_client import build_field_filter, init_firestore_client
from kapsul_sync.logging_setup import ensure_utf8_stdio


def supprimer_produits_par_date(
    db: object,
    target_date: datetime.date,
    owner_id: str,
    execute: bool = False,
) -> int:
    """Recherche (et supprime uniquement si execute=True) les produits d'une officine modifiés à une date UTC."""
    date_debut = datetime.datetime(
        target_date.year, target_date.month, target_date.day, 0, 0, 0, tzinfo=timezone.utc
    )
    date_fin = datetime.datetime(
        target_date.year, target_date.month, target_date.day, 23, 59, 59, 999999, tzinfo=timezone.utc
    )

    print(
        f"[INFO] Recherche produits ownerId='{owner_id}' avec last_updated entre {date_debut} et {date_fin}..."
    )

    query = (
        db.collection("products")  # type: ignore[attr-defined]
        .where(filter=build_field_filter("ownerId", "==", owner_id))
        .where(filter=build_field_filter("last_updated", ">=", date_debut))
        .where(filter=build_field_filter("last_updated", "<=", date_fin))
    )

    docs = list(query.stream())
    total_docs = len(docs)
    if total_docs == 0:
        print("[INFO] Aucun produit trouvé.")
        return 0

    if not execute:
        print(
            f"[DRY-RUN] {total_docs} produit(s) correspondraient à la suppression. "
            "Relancez avec --execute --confirm pour appliquer."
        )
        return total_docs

    batch = db.batch()  # type: ignore[attr-defined]
    compteur = 0
    for doc in docs:
        batch.delete(doc.reference)
        compteur += 1
        if compteur % 400 == 0:
            batch.commit()
            print(f"[INFO] {compteur}/{total_docs} produits supprimés...")
            batch = db.batch()

    if compteur % 400 != 0:
        batch.commit()

    print(f"[OK] {total_docs} produit(s) supprimé(s).")
    return total_docs


def main() -> int:
    ensure_utf8_stdio()
    parser = argparse.ArgumentParser(description="Nettoyage ciblé de produits Firestore par date UTC.")
    parser.add_argument("--date", required=True, help="Date cible au format YYYY-MM-DD (UTC).")
    parser.add_argument("--owner-id", required=True, help="ownerId de la pharmacie ciblée.")
    parser.add_argument("--key", type=str, default=None, help="Chemin vers kapsul-firebase-adminsdk.json.")
    parser.add_argument("--execute", action="store_true", help="Effectue réellement la suppression (sinon dry-run).")
    parser.add_argument("--confirm", action="store_true", help="Confirmation obligatoire avec --execute.")
    args = parser.parse_args()

    if args.execute and not args.confirm:
        print("[FAIL] --execute nécessite également --confirm pour éviter toute suppression accidentelle.", file=sys.stderr)
        return 2

    target_date = datetime.date.fromisoformat(args.date)
    key_path = Path(args.key).expanduser().resolve() if args.key else (resolve_data_dir() / "kapsul-firebase-adminsdk.json")
    db_client = init_firestore_client(key_path)
    supprimer_produits_par_date(db_client, target_date=target_date, owner_id=args.owner_id, execute=args.execute)
    return 0


if __name__ == "__main__":
    sys.exit(main())
