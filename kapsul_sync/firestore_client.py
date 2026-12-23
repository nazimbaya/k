"""Client Firestore, FieldFilter non déprécié, batching résilient et identifiants produits."""

from __future__ import annotations

import logging
import random
import re
import threading
import time
from dataclasses import dataclass
from pathlib import Path
from typing import Any, Callable, Mapping, Optional, Sequence

LOGGER = logging.getLogger("kapsul.firestore")

FIRESTORE_MAX_BATCH_OPS = 450  # Marge de sécurité sous la limite stricte de 500 opérations
_INVALID_DOC_ID_CHARS = re.compile(r"[/\\#\?\*\[\]]+")


@dataclass(frozen=True)
class FirestoreUpsertOp:
    collection: str
    doc_id: str
    payload: Mapping[str, Any]
    merge: bool = True


def sanitize_doc_id_segment(raw: str) -> str:
    """Nettoie un segment d'identifiant Firestore (interdit '/', '..', espaces superflus)."""
    cleaned = _INVALID_DOC_ID_CHARS.sub("_", raw.strip())
    cleaned = cleaned.replace("..", "__")
    return cleaned.strip("_") or "EMPTY"


def make_product_doc_id(owner_id: str, ref_code: str, mode: str = "scoped") -> str:
    """Construit l'ID document dans ``products`` selon la stratégie configurée.

    - ``scoped`` (recommandé) : ``{owner_id}_{ref_code}`` — élimine les collisions multi-pharmacies.
    - ``legacy`` : ``{ref_code}`` — rétrocompatibilité pour une officine déjà migrée en v1.
    """
    safe_ref = sanitize_doc_id_segment(ref_code)
    if mode == "legacy":
        return safe_ref
    safe_owner = sanitize_doc_id_segment(owner_id)
    return f"{safe_owner}_{safe_ref}"


def build_field_filter(field_path: str, op_string: str, value: Any) -> Any:
    """Construit un ``FieldFilter`` Firestore (évite le warning de filtre positionnel)."""
    from google.cloud.firestore_v1.base_query import FieldFilter  # type: ignore[import-not-found]

    return FieldFilter(field_path, op_string, value)


def get_server_timestamp() -> Any:
    from firebase_admin import firestore  # type: ignore[import-not-found]

    return firestore.SERVER_TIMESTAMP


def init_firestore_client(key_path: Path) -> Any:
    """Initialise Firebase Admin SDK à partir d'une clé externe au binaire."""
    if not key_path.exists():
        raise FileNotFoundError(
            f"Clé de service Firebase introuvable : {key_path}. "
            "Placez kapsul-firebase-adminsdk.json dans le dossier de données "
            "ou définissez FIREBASE_KEY_PATH / GOOGLE_APPLICATION_CREDENTIALS."
        )

    import firebase_admin  # type: ignore[import-not-found]
    from firebase_admin import credentials, firestore  # type: ignore[import-not-found]

    if not firebase_admin._apps:
        cred = credentials.Certificate(str(key_path))
        firebase_admin.initialize_app(cred)
    return firestore.client()


def is_transient_firestore_error(exc: Exception) -> bool:
    """Détermine si une erreur Firestore/gRPC est transitoire et mérite un retry."""
    transient_names = {
        "ServiceUnavailable",
        "DeadlineExceeded",
        "ResourceExhausted",
        "Aborted",
        "InternalServerError",
        "TooManyRequests",
        "RetryError",
        "Unknown",
    }
    for cls in type(exc).__mro__:
        if cls.__name__ in transient_names:
            return True
    msg = str(exc).lower()
    return any(
        token in msg
        for token in (
            "503",
            "504",
            "429",
            "unavailable",
            "deadline exceeded",
            "resource exhausted",
            "connection reset",
            "temporarily unavailable",
        )
    )


def commit_upsert_batches(
    db: Any,
    operations: Sequence[FirestoreUpsertOp],
    batch_size: int = 400,
    max_attempts: int = 4,
    base_delay: float = 1.5,
    stop_event: Optional[threading.Event] = None,
    sleep_fn: Callable[[float], None] = time.sleep,
) -> int:
    """Envoie des opérations d'écriture par lots <= 450 avec retry exponentiel sur erreurs transitoires."""
    if not operations:
        return 0

    effective_batch_size = max(1, min(batch_size, FIRESTORE_MAX_BATCH_OPS))
    committed = 0

    for start in range(0, len(operations), effective_batch_size):
        if stop_event is not None and stop_event.is_set():
            LOGGER.info("[FIRESTORE] Arrêt demandé : interruption après %d écritures.", committed)
            break

        chunk = operations[start : start + effective_batch_size]
        attempt = 0
        while True:
            attempt += 1
            batch = db.batch()
            for op in chunk:
                doc_ref = db.collection(op.collection).document(op.doc_id)
                batch.set(doc_ref, dict(op.payload), merge=op.merge)
            try:
                batch.commit()
                committed += len(chunk)
                break
            except Exception as exc:
                if attempt >= max_attempts or not is_transient_firestore_error(exc):
                    raise
                delay = base_delay * (2 ** (attempt - 1))
                delay += random.uniform(0.0, delay * 0.25)
                LOGGER.warning(
                    "[FIRESTORE] Erreur transitoire sur commit lot (%d ops, tentative %d/%d) : %s - retry dans %.1fs",
                    len(chunk),
                    attempt,
                    max_attempts,
                    exc,
                    delay,
                )
                if stop_event is not None:
                    if stop_event.wait(delay):
                        return committed
                else:
                    sleep_fn(delay)

    return committed
