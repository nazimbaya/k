"""Écouteur temps réel Firestore des commandes borne avec idempotence stricte."""

from __future__ import annotations

import datetime
import hashlib
import logging
import math
import queue
import random
import socket
import threading
import time
from typing import Any, Callable, Optional

from .config import AppConfig
from .firestore_client import build_field_filter, get_server_timestamp, make_product_doc_id
from .security import sanitize_error_for_firestore
from .sql_client import OrderLineInput, SqlHealthCoordinator, SqlRepository, StockRow

LOGGER = logging.getLogger("kapsul.orders")

MAX_TRANSIENT_ORDER_RETRIES = 5


def compute_deterministic_code_vente(owner_id: str, order_id: str) -> str:
    """Génère un CODE_VENTE déterministe de 23 caractères ('KAP' + 20 hex) depuis l'ID commande Firestore."""
    digest = hashlib.sha256(f"{owner_id}:{order_id}".encode("utf-8")).hexdigest()[:20].upper()
    return f"KAP{digest}"


def compute_deterministic_code_detail(code_vente: str, order_row: int) -> str:
    """Génère un CODE_DETAIL déterministe de 23 caractères ('DTL' + 20 hex) par ligne de commande."""
    digest = hashlib.sha256(f"{code_vente}:{order_row}".encode("utf-8")).hexdigest()[:20].upper()
    return f"DTL{digest}"


def _parse_finite_float(raw: Any, default: Optional[float] = None) -> Optional[float]:
    if raw is None or isinstance(raw, bool):
        return default
    try:
        val = float(raw)
    except (TypeError, ValueError):
        return None
    if not math.isfinite(val):
        return None
    return val


def validate_order_items(items: Any, code_vente: str) -> list[OrderLineInput]:
    """Valide strictement le panier et retourne les lignes prêtes à l'injection SQL."""
    if not isinstance(items, list) or not items:
        raise ValueError("Le panier est vide.")

    valid_lines: list[OrderLineInput] = []
    for item in items:
        if not isinstance(item, dict):
            continue
        ref = str(item.get("ref_code", "") or "").strip()
        qte = _parse_finite_float(item.get("quantity"))
        prix = _parse_finite_float(item.get("price"))
        taux_tva = _parse_finite_float(item.get("taux_tva", 0.0), default=0.0)

        if not ref:
            continue
        if qte is None or qte <= 0.0:
            continue
        if prix is None or prix < 0.0:
            continue
        if taux_tva is None or taux_tva < 0.0 or taux_tva >= 1000.0:
            continue

        row_idx = len(valid_lines) + 1
        valid_lines.append(
            OrderLineInput(
                code_detail=compute_deterministic_code_detail(code_vente, row_idx),
                order_row=row_idx,
                code_produit=ref,
                quantity=qte,
                prix_ttc=prix,
                taux_tva=taux_tva,
            )
        )

    if not valid_lines:
        raise ValueError("Aucun article valide trouvé dans le panier.")
    return valid_lines


def claim_order_in_firestore(
    db: Any,
    order_id: str,
    code_vente: str,
    worker_id: str,
    timestamp_provider: Callable[[], Any] = get_server_timestamp,
) -> Optional[dict[str, Any]]:
    """Verrouille atomiquement une commande ``pending`` -> ``processing`` via transaction Firestore.

    Retourne le dictionnaire de données si cette instance a obtenu le verrou, sinon ``None``.
    """
    doc_ref = db.collection("orders").document(order_id)

    def _txn_body(transaction: Any) -> Optional[dict[str, Any]]:
        snapshot = doc_ref.get(transaction=transaction)
        if not snapshot.exists:
            return None
        data = snapshot.to_dict() or {}
        if data.get("status") != "pending":
            return None
        transaction.update(
            doc_ref,
            {
                "status": "processing",
                "codeVente": code_vente,
                "processingWorker": worker_id,
                "processingStartedAt": timestamp_provider(),
            },
        )
        return data

    # Utilise firestore.transactional en production, ou un fake transaction.run en tests
    if hasattr(db, "transaction"):
        txn = db.transaction()
        if hasattr(txn, "_run_callable"):
            return txn._run_callable(_txn_body)
        from google.cloud import firestore as gc_firestore  # type: ignore[import-not-found]

        wrapped = gc_firestore.transactional(_txn_body)
        return wrapped(txn)

    raise RuntimeError("Client Firestore incompatible : méthode transaction() manquante.")


class OrderProcessor:
    """Écoute les commandes Firestore et les traite de façon asynchrone, résiliente et idempotente."""

    def __init__(
        self,
        db: Any,
        sql_repo: SqlRepository,
        health: SqlHealthCoordinator,
        config: AppConfig,
        stop_event: threading.Event,
        timestamp_provider: Callable[[], Any] = get_server_timestamp,
        field_filter_factory: Callable[[str, str, Any], Any] = build_field_filter,
        now_provider: Callable[[], datetime.datetime] = datetime.datetime.now,
        transient_retry_wait_seconds: Optional[float] = None,
    ) -> None:
        self._db = db
        self._sql_repo = sql_repo
        self._health = health
        self._config = config
        self._stop_event = stop_event
        self._timestamp_provider = timestamp_provider
        self._field_filter_factory = field_filter_factory
        self._now_provider = now_provider
        self._transient_retry_wait_seconds = transient_retry_wait_seconds

        self._worker_id = f"{socket.gethostname()}-{threading.get_ident()}"
        self._queue: queue.Queue[str] = queue.Queue()
        self._inflight_lock = threading.Lock()
        self._inflight_ids: set[str] = set()
        self._watch: Any = None
        self._watch_lock = threading.Lock()
        self._consumer_thread: Optional[threading.Thread] = None
        self._use_pending_filter = config.orders_filter_pending_in_query

    def enqueue_order(self, order_id: str) -> bool:
        """Ajoute une commande à la file interne en dédupliquant les événements concurrents."""
        with self._inflight_lock:
            if order_id in self._inflight_ids:
                return False
            self._inflight_ids.add(order_id)
        self._queue.put(order_id)
        return True

    def _release_inflight(self, order_id: str) -> None:
        with self._inflight_lock:
            self._inflight_ids.discard(order_id)

    def _build_orders_query(self) -> Any:
        query = self._db.collection("orders").where(
            filter=self._field_filter_factory("ownerId", "==", self._config.pharmacie_uid)
        )
        if self._use_pending_filter:
            query = query.where(filter=self._field_filter_factory("status", "==", "pending"))
        return query

    def _on_snapshot(self, col_snapshot: Any, changes: Any, read_time: Any) -> None:
        """Callback ultra-rapide sur le thread gRPC : ne fait AUCUN appel SQL bloquant."""
        for change in changes:
            if change.type.name in ("ADDED", "MODIFIED"):
                doc = change.document
                data = doc.to_dict() or {}
                if data.get("status") == "pending":
                    self.enqueue_order(doc.id)

    def start_listener(self) -> bool:
        """Démarre l'écouteur Firestore temps réel avec fallback propre si index composite absent."""
        with self._watch_lock:
            self._stop_watch_unlocked()
            LOGGER.info("[TEMPS REEL] Activation de l'écouteur Firestore pour les commandes...")
            try:
                query = self._build_orders_query()
                self._watch = query.on_snapshot(self._on_snapshot)
                return True
            except Exception as exc:
                if self._use_pending_filter and "index" in str(exc).lower():
                    LOGGER.warning(
                        "[TEMPS REEL] Index composite Firestore (ownerId, status) manquant : "
                        "bascule temporaire sur filtre ownerId seul. Créez l'index pour réduire les lectures."
                    )
                    self._use_pending_filter = False
                    try:
                        query = self._build_orders_query()
                        self._watch = query.on_snapshot(self._on_snapshot)
                        return True
                    except Exception as inner_exc:
                        LOGGER.error("[TEMPS REEL] Echec démarrage écouteur fallback : %s", inner_exc)
                        return False
                LOGGER.error("[TEMPS REEL] Echec démarrage écouteur Firestore : %s", exc)
                return False

    def ensure_listener_alive(self) -> None:
        """Vérifie que l'écouteur Firestore est toujours actif et le relance si nécessaire."""
        with self._watch_lock:
            watch = self._watch
            closed = watch is None or bool(getattr(watch, "_closed", False))
        if closed and not self._stop_event.is_set():
            LOGGER.warning("[TEMPS REEL] Écouteur Firestore inactif/fermé : reconnexion...")
            self.start_listener()

    def _stop_watch_unlocked(self) -> None:
        if self._watch is not None:
            try:
                self._watch.unsubscribe()
            except Exception as exc:
                LOGGER.warning("[TEMPS REEL] Erreur lors de la fermeture de l'écouteur : %s", exc)
            finally:
                self._watch = None

    def start(self) -> None:
        """Démarre la reprise sur crash, l'écouteur temps réel et le thread consommateur."""
        self.reconcile_processing_orders()
        self.start_listener()
        self._consumer_thread = threading.Thread(
            target=self._consumer_loop, name="OrderConsumer", daemon=False
        )
        self._consumer_thread.start()

    def stop(self, timeout: float = 10.0) -> None:
        with self._watch_lock:
            self._stop_watch_unlocked()
        if self._consumer_thread is not None and self._consumer_thread.is_alive():
            self._consumer_thread.join(timeout=timeout)

    def _consumer_loop(self) -> None:
        while not self._stop_event.is_set():
            try:
                order_id = self._queue.get(timeout=1.0)
            except queue.Empty:
                continue
            try:
                self.process_order_by_id(order_id)
            except Exception as exc:
                LOGGER.error("[TEMPS REEL] Erreur inattendue sur commande %s : %s", order_id, exc)
            finally:
                self._release_inflight(order_id)
                self._queue.task_done()

    def reconcile_processing_orders(self) -> int:
        """Reprend les commandes restées en 'processing' après un crash précédent sans doublon."""
        recovered = 0
        try:
            query = self._db.collection("orders").where(
                filter=self._field_filter_factory("ownerId", "==", self._config.pharmacie_uid)
            ).where(
                filter=self._field_filter_factory("status", "==", "processing")
            )
            docs = list(query.stream())
        except Exception as exc:
            LOGGER.debug("[TEMPS REEL] Reprise commandes 'processing' ignorée : %s", exc)
            return 0

        for doc in docs:
            data = doc.to_dict() or {}
            LOGGER.info("[TEMPS REEL] Reprise commande interrompue '%s' après redémarrage...", doc.id)
            if self._execute_claimed_order(doc.id, data):
                recovered += 1
        return recovered

    def process_order_by_id(self, order_id: str) -> bool:
        """Réclame une commande ``pending`` via transaction Firestore puis l'injecte de manière idempotente."""
        code_vente = compute_deterministic_code_vente(self._config.pharmacie_uid, order_id)

        try:
            data = claim_order_in_firestore(
                db=self._db,
                order_id=order_id,
                code_vente=code_vente,
                worker_id=self._worker_id,
                timestamp_provider=self._timestamp_provider,
            )
        except Exception as exc:
            LOGGER.warning("[TEMPS REEL] Echec transaction de verrouillage pour %s : %s", order_id, exc)
            return False

        if data is None:
            LOGGER.debug("[TEMPS REEL] Commande %s déjà traitée ou non 'pending' (ignorée).", order_id)
            return False

        return self._execute_claimed_order(order_id, data, code_vente=code_vente)

    def _execute_claimed_order(
        self,
        order_id: str,
        data: dict[str, Any],
        code_vente: Optional[str] = None,
    ) -> bool:
        doc_ref = self._db.collection("orders").document(order_id)
        final_code_vente = code_vente or str(
            data.get("codeVente") or compute_deterministic_code_vente(self._config.pharmacie_uid, order_id)
        )

        # 1. Validation métier stricte (erreur permanente si panier invalide)
        try:
            lines = validate_order_items(data.get("items"), final_code_vente)
        except ValueError as exc:
            LOGGER.error("[TEMPS REEL] Commande %s invalide : %s", order_id, exc)
            doc_ref.update(
                {
                    "status": "error",
                    "errorMessage": sanitize_error_for_firestore(exc),
                    "failedAt": self._timestamp_provider(),
                }
            )
            return False

        # 2. Vérification santé SQL partagée avant injection
        if not self._health.ensure_available(auth_mode=self._config.auth_mode):
            self._handle_transient_failure(order_id, data, RuntimeError("SQL Server temporairement indisponible"))
            return False

        # 2a. Idempotence prioritaire : si la vente existe déjà en SQL (reprise après crash),
        # on acquitte directement 'processed' sans rebloquer sur un stock déjà décrémenté.
        try:
            if self._sql_repo.sale_exists(final_code_vente):
                self._health.report_success()
                doc_ref.update(
                    {
                        "status": "processed",
                        "codeVente": final_code_vente,
                        "processedAt": self._timestamp_provider(),
                    }
                )
                LOGGER.info(
                    "[TEMPS REEL] [OK] Commande %s déjà présente en caisse (%s) -> marquée processed.",
                    order_id,
                    final_code_vente,
                )
                return True
        except Exception as exc:
            diag = self._health.report_failure(exc, auth_mode=self._config.auth_mode)
            if diag.is_transient:
                self._handle_transient_failure(order_id, data, exc)
            else:
                doc_ref.update(
                    {
                        "status": "error",
                        "errorMessage": sanitize_error_for_firestore(exc),
                        "failedAt": self._timestamp_provider(),
                    }
                )
            return False

        # 2bis. Revalidation stricte des prix et stocks côté SQL XpertPharm (ne jamais faire confiance au prix client)
        verified_lines = lines
        price_adjusted = False
        if self._config.verify_sql_price_on_order:
            try:
                verified_lines, price_adjusted = self._verify_and_reprice_lines(order_id, lines)
                self._health.report_success()
            except ValueError as exc:
                LOGGER.error("[TEMPS REEL] Commande %s rejetée après contrôle caisse : %s", order_id, exc)
                doc_ref.update(
                    {
                        "status": "error",
                        "errorMessage": sanitize_error_for_firestore(exc),
                        "failedAt": self._timestamp_provider(),
                    }
                )
                return False
            except Exception as exc:
                diag = self._health.report_failure(exc, auth_mode=self._config.auth_mode)
                if diag.is_transient:
                    self._handle_transient_failure(order_id, data, exc)
                else:
                    doc_ref.update(
                        {
                            "status": "error",
                            "errorMessage": sanitize_error_for_firestore(exc),
                            "failedAt": self._timestamp_provider(),
                        }
                    )
                return False

        ticket_num = data.get("ticketNumber") or random.randint(1000, 9999)
        num_vente = f"BORNE-{ticket_num}"
        date_vente = self._now_provider()
        verified_total = round(sum(line.quantity * line.prix_ttc for line in verified_lines), 4)

        # 3. Injection SQL idempotente (vérifie CODE_VENTE avant INSERT)
        try:
            inserted = self._sql_repo.insert_order_idempotent(
                code_vente=final_code_vente,
                num_vente=num_vente,
                date_vente=date_vente,
                lines=verified_lines,
            )
            self._health.report_success()
        except Exception as exc:
            diag = self._health.report_failure(exc, auth_mode=self._config.auth_mode)
            if diag.is_transient:
                self._handle_transient_failure(order_id, data, exc)
            else:
                LOGGER.error("[TEMPS REEL] Echec permanent commande %s (%s)", order_id, diag.category)
                doc_ref.update(
                    {
                        "status": "error",
                        "errorMessage": sanitize_error_for_firestore(exc),
                        "failedAt": self._timestamp_provider(),
                    }
                )
            return False

        # 4. Acquittement Firestore
        doc_ref.update(
            {
                "status": "processed",
                "codeVente": final_code_vente,
                "verifiedTotalAmount": verified_total,
                "priceAdjusted": price_adjusted,
                "processedAt": self._timestamp_provider(),
            }
        )
        if inserted:
            LOGGER.info(
                "[TEMPS REEL] [OK] Commande %s injectée en caisse (%s, total vérifié=%.2f DA, ajusté=%s).",
                order_id,
                final_code_vente,
                verified_total,
                price_adjusted,
            )
        else:
            LOGGER.info(
                "[TEMPS REEL] [OK] Commande %s déjà présente en caisse (%s) -> marquée processed.",
                order_id,
                final_code_vente,
            )
        return True

    def _get_verified_promo_rate(self, code_produit: str) -> float:
        """Lit le taux promotionnel officiel (0..99) du produit appartenant à cette officine."""
        doc_id = make_product_doc_id(
            self._config.pharmacie_uid, code_produit, self._config.product_doc_id_mode
        )
        try:
            snap = self._db.collection("products").document(doc_id).get()
            if not getattr(snap, "exists", False):
                return 0.0
            pdata = snap.to_dict() or {}
            if pdata.get("ownerId") != self._config.pharmacie_uid:
                return 0.0
            if pdata.get("isPromo") is True:
                rate = _parse_finite_float(pdata.get("promoRate"), default=0.0)
                if rate is not None and 0.0 < rate < 100.0:
                    return rate
        except Exception as exc:
            LOGGER.warning(
                "[TEMPS REEL] Lecture promo Firestore impossible pour %s (tarif SQL appliqué) : %s",
                code_produit,
                exc,
            )
        return 0.0

    def _verify_and_reprice_lines(
        self,
        order_id: str,
        lines: list[OrderLineInput],
    ) -> tuple[list[OrderLineInput], bool]:
        """Remplace les prix envoyés par la borne par les prix officiels XpertPharm (+ promo officine)."""
        requested_codes = [line.code_produit for line in lines]
        sql_catalog: dict[str, StockRow] = self._sql_repo.fetch_products_pricing_and_stock(requested_codes)

        # Cumule les quantités si le même CODE_PRODUIT apparaît sur plusieurs lignes
        qty_by_code: dict[str, float] = {}
        for line in lines:
            qty_by_code[line.code_produit] = qty_by_code.get(line.code_produit, 0.0) + line.quantity

        verified: list[OrderLineInput] = []
        price_adjusted = False

        for line in lines:
            stock_row = sql_catalog.get(line.code_produit)
            if stock_row is None:
                raise ValueError(f"Produit introuvable ou inactif en caisse : {line.code_produit}.")
            if stock_row.price <= 0.0:
                raise ValueError(f"Prix caisse invalide pour le produit : {line.code_produit}.")
            if self._config.enforce_stock_on_order and stock_row.stock < qty_by_code[line.code_produit]:
                raise ValueError(
                    f"Stock insuffisant en caisse pour {line.code_produit} "
                    f"(demandé={qty_by_code[line.code_produit]}, dispo={stock_row.stock})."
                )

            promo_rate = self._get_verified_promo_rate(line.code_produit)
            authoritative_price = round(stock_row.price * (1.0 - promo_rate / 100.0), 4)
            if abs(authoritative_price - line.prix_ttc) > 0.01:
                price_adjusted = True
                LOGGER.warning(
                    "[SECURITE] Écart de prix détecté sur commande %s (produit %s) : "
                    "prix_borne=%.2f DA remplacé par prix_caisse=%.2f DA (promo=%.0f%%).",
                    order_id,
                    line.code_produit,
                    line.prix_ttc,
                    authoritative_price,
                    promo_rate,
                )

            verified.append(
                OrderLineInput(
                    code_detail=line.code_detail,
                    order_row=line.order_row,
                    code_produit=line.code_produit,
                    quantity=line.quantity,
                    prix_ttc=authoritative_price,
                    taux_tva=line.taux_tva,
                )
            )

        return verified, price_adjusted

    def _handle_transient_failure(self, order_id: str, data: dict[str, Any], exc: Exception) -> None:
        doc_ref = self._db.collection("orders").document(order_id)
        retry_count = int(data.get("retryCount", 0) or 0) + 1
        if retry_count >= MAX_TRANSIENT_ORDER_RETRIES:
            LOGGER.error(
                "[TEMPS REEL] Commande %s en échec après %d tentatives SQL : passage en status='error'.",
                order_id,
                retry_count,
            )
            doc_ref.update(
                {
                    "status": "error",
                    "retryCount": retry_count,
                    "errorMessage": sanitize_error_for_firestore(exc),
                    "failedAt": self._timestamp_provider(),
                }
            )
            return

        wait_s = (
            self._transient_retry_wait_seconds
            if self._transient_retry_wait_seconds is not None
            else min(max(self._health.next_retry_in(), 5.0), 30.0)
        )
        LOGGER.warning(
            "[TEMPS REEL] Erreur SQL transitoire sur commande %s (tentative %d/%d) : "
            "attente %.1fs puis remise en 'pending'.",
            order_id,
            retry_count,
            MAX_TRANSIENT_ORDER_RETRIES,
            wait_s,
        )
        if wait_s > 0:
            self._stop_event.wait(wait_s)
        doc_ref.update(
            {
                "status": "pending",
                "retryCount": retry_count,
                "lastRetryAt": self._timestamp_provider(),
            }
        )
