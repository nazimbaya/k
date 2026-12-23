"""Tests unitaires : idempotence commandes Firestore, FieldFilter, reprises sur crash et --check."""

from __future__ import annotations

import datetime
import tempfile
import threading
import unittest
from pathlib import Path
from types import SimpleNamespace
from typing import Any

from kapsul_sync.config import AppConfig
from kapsul_sync.diagnostics import format_diagnostics_report, run_diagnostics
from kapsul_sync.order_listener import (
    MAX_TRANSIENT_ORDER_RETRIES,
    OrderProcessor,
    compute_deterministic_code_vente,
    validate_order_items,
)
from kapsul_sync.sql_client import SqlHealthCoordinator, SqlRepository


class FakeFieldFilter:
    def __init__(self, field_path: str, op_string: str, value: Any) -> None:
        self.field_path = field_path
        self.op_string = op_string
        self.value = value


class FakeOrderDocRef:
    def __init__(self, store: dict[str, dict[str, Any]], doc_id: str) -> None:
        self._store = store
        self.id = doc_id

    def get(self, transaction: Any = None) -> Any:
        exists = self.id in self._store
        data = dict(self._store[self.id]) if exists else None
        return SimpleNamespace(exists=exists, id=self.id, to_dict=lambda: data)

    def update(self, fields: dict[str, Any]) -> None:
        self._store[self.id].update(fields)


class FakeTransaction:
    def __init__(self, lock: threading.Lock) -> None:
        self._lock = lock

    def update(self, doc_ref: FakeOrderDocRef, fields: dict[str, Any]) -> None:
        doc_ref.update(fields)

    def _run_callable(self, fn: Any) -> Any:
        with self._lock:
            return fn(self)


class FakeWatch:
    def __init__(self) -> None:
        self._closed = False

    def unsubscribe(self) -> None:
        self._closed = True


class FakeOrderQuery:
    def __init__(self, db: "FakeOrdersFirestore", collection: str, filters: list[FakeFieldFilter]) -> None:
        self._db = db
        self._collection = collection
        self._filters = filters

    def where(self, *args: Any, filter: Any = None) -> "FakeOrderQuery":
        if args:
            raise AssertionError("Filtre positionnel déprécié détecté ! Utilisez filter=FieldFilter(...).")
        self._db.seen_filters.append(filter)
        return FakeOrderQuery(self._db, self._collection, [*self._filters, filter])

    def stream(self):
        store = self._db.collections.get(self._collection, {})
        for doc_id, data in list(store.items()):
            matched = True
            for flt in self._filters:
                if flt.op_string == "==" and data.get(flt.field_path) != flt.value:
                    matched = False
                    break
            if matched:
                yield SimpleNamespace(id=doc_id, to_dict=lambda d=data: dict(d))

    def on_snapshot(self, callback: Any) -> FakeWatch:
        self._db.last_snapshot_callback = callback
        w = FakeWatch()
        self._db.watches.append(w)
        return w


class FakeOrdersCollection:
    def __init__(self, db: "FakeOrdersFirestore", name: str) -> None:
        self._db = db
        self._name = name

    def document(self, doc_id: str) -> FakeOrderDocRef:
        return FakeOrderDocRef(self._db.collections.setdefault(self._name, {}), doc_id)

    def where(self, *args: Any, filter: Any = None) -> FakeOrderQuery:
        return FakeOrderQuery(self._db, self._name, []).where(*args, filter=filter)


class FakeOrdersFirestore:
    def __init__(self) -> None:
        self.collections: dict[str, dict[str, dict[str, Any]]] = {"orders": {}, "settings": {}}
        self.seen_filters: list[FakeFieldFilter] = []
        self.watches: list[FakeWatch] = []
        self.last_snapshot_callback: Any = None
        self._txn_lock = threading.Lock()

    def collection(self, name: str) -> FakeOrdersCollection:
        return FakeOrdersCollection(self, name)

    def transaction(self) -> FakeTransaction:
        return FakeTransaction(self._txn_lock)


class InMemorySqlCursor:
    def __init__(
        self,
        inserted_codes: set[str],
        insert_calls: list[str],
        fail_exc: list[Any],
        catalog: dict[str, tuple[float, float]],
        inserted_totals: list[float],
    ) -> None:
        self._inserted_codes = inserted_codes
        self._insert_calls = insert_calls
        self._fail_exc = fail_exc
        self._catalog = catalog
        self._inserted_totals = inserted_totals
        self._last_result: Any = None
        self._last_rows: list[Any] = []
        self.closed = False

    def execute(self, sql: str, params: tuple[Any, ...] = ()) -> None:
        if self._fail_exc[0] is not None:
            raise self._fail_exc[0]
        if "SELECT 1 FROM VTE_VENTE" in sql:
            code_vente = params[0]
            self._last_result = (1,) if code_vente in self._inserted_codes else None
        elif "FROM STK_PRODUITS p" in sql:
            self._last_rows = [
                SimpleNamespace(CODE_PRODUIT=code, PRIX_FINAL=self._catalog[code][0], STOCK=self._catalog[code][1])
                for code in params
                if code in self._catalog
            ]
        elif "INSERT INTO VTE_VENTE (" in sql:
            code_vente = params[0]
            total_ttc = float(params[7])
            self._inserted_codes.add(code_vente)
            self._insert_calls.append(code_vente)
            self._inserted_totals.append(total_ttc)
        elif "INSERT INTO VTE_VENTE_DETAIL" in sql:
            pass

    def fetchone(self) -> Any:
        return self._last_result

    def fetchall(self) -> list[Any]:
        return list(self._last_rows)

    def close(self) -> None:
        self.closed = True


class InMemorySqlConnection:
    def __init__(
        self,
        inserted_codes: set[str],
        insert_calls: list[str],
        fail_exc: list[Any],
        catalog: dict[str, tuple[float, float]] | None = None,
        inserted_totals: list[float] | None = None,
    ) -> None:
        self._inserted_codes = inserted_codes
        self._insert_calls = insert_calls
        self._fail_exc = fail_exc
        self._catalog = catalog if catalog is not None else {"P1": (450.0, 10.0), "P2": (900.0, 5.0)}
        self._inserted_totals = inserted_totals if inserted_totals is not None else []
        self.timeout = 0
        self.committed = False
        self.rolled_back = False
        self.closed = False

    def cursor(self) -> InMemorySqlCursor:
        return InMemorySqlCursor(
            self._inserted_codes,
            self._insert_calls,
            self._fail_exc,
            self._catalog,
            self._inserted_totals,
        )

    def commit(self) -> None:
        self.committed = True

    def rollback(self) -> None:
        self.rolled_back = True

    def close(self) -> None:
        self.closed = True


class TestOrderValidationAndIdempotence(unittest.TestCase):
    def _config(self) -> AppConfig:
        return AppConfig(
            server_name=r"SRV\SQL",
            database_name="XPERT_DB",
            pharmacie_uid="pharmA",
        )

    def test_validate_order_items_rejects_bad_types_and_zero_division(self) -> None:
        code = compute_deterministic_code_vente("pharmA", "ord-1")
        self.assertEqual(len(code), 23)
        self.assertTrue(code.startswith("KAP"))

        with self.assertRaises(ValueError):
            validate_order_items([], code)

        with self.assertRaises(ValueError):
            validate_order_items(
                [
                    {"ref_code": "P1", "quantity": None, "price": 100},
                    {"ref_code": "P2", "quantity": True, "price": 100},
                    {"ref_code": "P3", "quantity": 1, "price": 100, "taux_tva": -100},
                    {"ref_code": "P4", "quantity": float("nan"), "price": 50},
                ],
                code,
            )

        lines = validate_order_items(
            [{"ref_code": "P10", "quantity": 2, "price": 500, "taux_tva": 19}],
            code,
        )
        self.assertEqual(len(lines), 1)
        self.assertEqual(lines[0].code_produit, "P10")
        self.assertTrue(lines[0].code_detail.startswith("DTL"))

    def test_order_idempotence_and_crash_recovery_prevent_duplicate_sales(self) -> None:
        cfg = self._config()
        db = FakeOrdersFirestore()
        inserted_codes: set[str] = set()
        insert_calls: list[str] = []
        fail_exc: list[Any] = [None]

        repo = SqlRepository(
            cfg,
            connector=lambda *_a, **_kw: InMemorySqlConnection(inserted_codes, insert_calls, fail_exc),
            drivers_provider=lambda: ["SQL Server"],
        )
        health = SqlHealthCoordinator(probe_fn=lambda: None)
        stop_event = threading.Event()

        proc = OrderProcessor(
            db=db,
            sql_repo=repo,
            health=health,
            config=cfg,
            stop_event=stop_event,
            timestamp_provider=lambda: "TS",
            field_filter_factory=FakeFieldFilter,
            now_provider=lambda: datetime.datetime(2026, 7, 15, 10, 30, 0),
            transient_retry_wait_seconds=0.0,
        )

        # 1. Démarrage écouteur : vérifie que seuls des FieldFilter keyword sont utilisés
        self.assertTrue(proc.start_listener())
        self.assertEqual(len(db.seen_filters), 2)
        self.assertEqual(db.seen_filters[0].field_path, "ownerId")
        self.assertEqual(db.seen_filters[1].field_path, "status")

        # 2. Traitement normal + tentative de rejeu immédiat -> 1 seule insertion SQL
        db.collections["orders"]["ord-42"] = {
            "ownerId": "pharmA",
            "status": "pending",
            "ticketNumber": 1234,
            "items": [{"ref_code": "P1", "quantity": 2, "price": 450, "taux_tva": 0}],
        }
        self.assertTrue(proc.process_order_by_id("ord-42"))
        self.assertFalse(proc.process_order_by_id("ord-42"))  # Rejeu bloqué par transaction Firestore
        self.assertEqual(len(insert_calls), 1)
        self.assertEqual(db.collections["orders"]["ord-42"]["status"], "processed")

        # 3. Simulation crash APRES commit SQL mais AVANT acquittement Firestore ('processing' coincé)
        expected_code = compute_deterministic_code_vente("pharmA", "ord-crash")
        inserted_codes.add(expected_code)  # Déjà committé en SQL avant crash
        db.collections["orders"]["ord-crash"] = {
            "ownerId": "pharmA",
            "status": "processing",
            "codeVente": expected_code,
            "ticketNumber": 5678,
            "items": [{"ref_code": "P2", "quantity": 1, "price": 900, "taux_tva": 0}],
        }
        recovered = proc.reconcile_processing_orders()
        self.assertEqual(recovered, 1)
        self.assertEqual(len(insert_calls), 1)  # AUCUN nouvel INSERT SQL !
        self.assertEqual(db.collections["orders"]["ord-crash"]["status"], "processed")

        proc.stop()

    def test_transient_sql_error_requeues_order_then_fails_cleanly_without_leak(self) -> None:
        cfg = self._config()
        db = FakeOrdersFirestore()
        inserted_codes: set[str] = set()
        insert_calls: list[str] = []
        fail_exc: list[Any] = [RuntimeError("('08001', 'SQL Server SERV-XPERT unreachable')")]

        repo = SqlRepository(
            cfg,
            connector=lambda *_a, **_kw: InMemorySqlConnection(inserted_codes, insert_calls, fail_exc),
            drivers_provider=lambda: ["SQL Server"],
        )
        health = SqlHealthCoordinator(probe_fn=lambda: None, base_delay=0.0, jitter_ratio=0.0)
        stop_event = threading.Event()
        proc = OrderProcessor(
            db=db,
            sql_repo=repo,
            health=health,
            config=cfg,
            stop_event=stop_event,
            timestamp_provider=lambda: "TS",
            field_filter_factory=FakeFieldFilter,
            transient_retry_wait_seconds=0.0,
        )

        db.collections["orders"]["ord-net"] = {
            "ownerId": "pharmA",
            "status": "pending",
            "items": [{"ref_code": "P1", "quantity": 1, "price": 200}],
        }

        # 1er échec transitoire -> remis en 'pending' (pas 'error' !)
        self.assertFalse(proc.process_order_by_id("ord-net"))
        self.assertEqual(db.collections["orders"]["ord-net"]["status"], "pending")
        self.assertEqual(db.collections["orders"]["ord-net"]["retryCount"], 1)

        # Après atteindre le plafond de retries -> 'error' avec message nettoyé (sans nom de serveur)
        db.collections["orders"]["ord-net"]["retryCount"] = MAX_TRANSIENT_ORDER_RETRIES - 1
        self.assertFalse(proc.process_order_by_id("ord-net"))
        self.assertEqual(db.collections["orders"]["ord-net"]["status"], "error")
        self.assertNotIn("SERV-XPERT", db.collections["orders"]["ord-net"]["errorMessage"])

    def test_order_revalidates_tampered_price_applies_verified_promo_and_checks_stock(self) -> None:
        cfg = self._config()
        db = FakeOrdersFirestore()
        # Promo officielle de pharmA sur P2 (-20 %), fausse promo d'un autre owner sur P1
        db.collections["products"] = {
            "pharmA_P2": {"ownerId": "pharmA", "isPromo": True, "promoRate": 20},
            "pharmA_P1": {"ownerId": "autrePharm", "isPromo": True, "promoRate": 90},
        }
        inserted_codes: set[str] = set()
        insert_calls: list[str] = []
        inserted_totals: list[float] = []
        catalog = {"P1": (1500.0, 5.0), "P2": (1000.0, 3.0)}

        repo = SqlRepository(
            cfg,
            connector=lambda *_a, **_kw: InMemorySqlConnection(
                inserted_codes, insert_calls, [None], catalog=catalog, inserted_totals=inserted_totals
            ),
            drivers_provider=lambda: ["SQL Server"],
        )
        health = SqlHealthCoordinator(probe_fn=lambda: None)
        proc = OrderProcessor(
            db=db,
            sql_repo=repo,
            health=health,
            config=cfg,
            stop_event=threading.Event(),
            timestamp_provider=lambda: "TS",
            field_filter_factory=FakeFieldFilter,
            transient_retry_wait_seconds=0.0,
        )

        # 1. Prix falsifié à 0 DA et 1 DA par la borne -> remplacé par prix SQL (P1=1500, P2=1000-20%=800)
        db.collections["orders"]["ord-tampered"] = {
            "ownerId": "pharmA",
            "status": "pending",
            "items": [
                {"ref_code": "P1", "quantity": 2, "price": 0.0},
                {"ref_code": "P2", "quantity": 1, "price": 1.0},
            ],
        }
        self.assertTrue(proc.process_order_by_id("ord-tampered"))
        # Total attendu : 2 * 1500 + 1 * 800 = 3800 DA (PAS 1 DA !)
        self.assertEqual(inserted_totals[-1], 3800.0)
        self.assertTrue(db.collections["orders"]["ord-tampered"]["priceAdjusted"])
        self.assertEqual(db.collections["orders"]["ord-tampered"]["verifiedTotalAmount"], 3800.0)

        # 2. Quantité dépassant le stock caisse -> rejeté proprement sans INSERT
        db.collections["orders"]["ord-nostock"] = {
            "ownerId": "pharmA",
            "status": "pending",
            "items": [{"ref_code": "P2", "quantity": 10, "price": 1000.0}],
        }
        self.assertFalse(proc.process_order_by_id("ord-nostock"))
        self.assertEqual(db.collections["orders"]["ord-nostock"]["status"], "error")
        self.assertIn("Stock insuffisant", db.collections["orders"]["ord-nostock"]["errorMessage"])
        self.assertEqual(len(insert_calls), 1)

        # 3. Produit inexistant en caisse -> rejeté proprement sans INSERT
        db.collections["orders"]["ord-unknown"] = {
            "ownerId": "pharmA",
            "status": "pending",
            "items": [{"ref_code": "INCONNU", "quantity": 1, "price": 500.0}],
        }
        self.assertFalse(proc.process_order_by_id("ord-unknown"))
        self.assertEqual(db.collections["orders"]["ord-unknown"]["status"], "error")
        self.assertIn("introuvable", db.collections["orders"]["ord-unknown"]["errorMessage"])
        self.assertEqual(len(insert_calls), 1)


class TestDiagnosticsCheck(unittest.TestCase):
    def test_diagnostics_check_ok_and_redacts_password(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            key_file = Path(tmp) / "kapsul-firebase-adminsdk.json"
            key_file.write_text("{}", encoding="utf-8")
            cfg = AppConfig(
                server_name=r"SRV\SQL",
                database_name="XPERT_DB",
                pharmacie_uid="pharmA",
                auth_mode="sql",
                sql_username="kapsul_ro",
                sql_password_env="TEST_KAPSUL_PWD_CHECK",
                firebase_key_path=key_file,
                data_dir=Path(tmp),
                log_file=Path(tmp) / "logs" / "kapsul_service.log",
            )

            import os

            old = os.environ.get("TEST_KAPSUL_PWD_CHECK")
            os.environ["TEST_KAPSUL_PWD_CHECK"] = "SuperSecretPwd#42"
            try:
                fake_conn = InMemorySqlConnection(set(), [], [None])
                repo = SqlRepository(
                    cfg,
                    connector=lambda *_a, **_kw: fake_conn,
                    drivers_provider=lambda: ["SQL Server"],
                )
                fs = FakeOrdersFirestore()
                code, items = run_diagnostics(cfg, sql_repo=repo, firestore_factory=lambda _: fs)
                report = format_diagnostics_report(items)
                self.assertEqual(code, 0)
                self.assertNotIn("SuperSecretPwd#42", report)
                self.assertIn("Driver ODBC SQL Server", report)
            finally:
                if old is None:
                    os.environ.pop("TEST_KAPSUL_PWD_CHECK", None)
                else:
                    os.environ["TEST_KAPSUL_PWD_CHECK"] = old

    def test_diagnostics_check_reports_18456_actionably(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            key_file = Path(tmp) / "kapsul-firebase-adminsdk.json"
            key_file.write_text("{}", encoding="utf-8")
            cfg = AppConfig(
                server_name=r"SRV\SQL",
                database_name="XPERT_DB",
                pharmacie_uid="pharmA",
                auth_mode="windows",
                firebase_key_path=key_file,
                data_dir=Path(tmp),
                log_file=Path(tmp) / "logs" / "kapsul_service.log",
            )

            def failing_connect(*_a: Any, **_kw: Any) -> Any:
                raise RuntimeError("('28000', \"[28000] Échec de l'ouverture de session de 'SRV\\Invité' (18456)\")")

            repo = SqlRepository(cfg, connector=failing_connect, drivers_provider=lambda: ["SQL Server"])
            code, items = run_diagnostics(cfg, sql_repo=repo, firestore_factory=lambda _: FakeOrdersFirestore())
            report = format_diagnostics_report(items)
            self.assertEqual(code, 1)
            self.assertIn("AUTH_18456", report)
            self.assertIn("NSSM", report)


if __name__ == "__main__":
    unittest.main()
