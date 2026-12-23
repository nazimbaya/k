"""Test de recette bout-en-bout : XpertPharm SQL (mock) <-> Kapsul Sync <-> Firestore (mock)."""

from __future__ import annotations

import datetime
import tempfile
import threading
import unittest
from pathlib import Path
from types import SimpleNamespace
from typing import Any

from kapsul_sync.catalogue_sync import sync_catalogue
from kapsul_sync.config import AppConfig
from kapsul_sync.order_listener import OrderProcessor
from kapsul_sync.runner import KapsulServiceRunner
from kapsul_sync.sql_client import SqlHealthCoordinator, SqlRepository
from kapsul_sync.stock_sync import sync_stocks
from kapsul_sync.sync_state import SyncStateStore


class _E2EFieldFilter:
    def __init__(self, field_path: str, op_string: str, value: Any) -> None:
        self.field_path = field_path
        self.op_string = op_string
        self.value = value


class _E2EDocRef:
    def __init__(self, db: "_E2EFirestore", col: str, doc_id: str) -> None:
        self._db = db
        self.collection = col
        self.id = doc_id

    def get(self, transaction: Any = None) -> Any:
        store = self._db.collections.setdefault(self.collection, {})
        exists = self.id in store
        data = dict(store[self.id]) if exists else None
        return SimpleNamespace(exists=exists, id=self.id, to_dict=lambda: data)

    def set(self, fields: dict[str, Any], merge: bool = False) -> None:
        store = self._db.collections.setdefault(self.collection, {})
        if merge and self.id in store:
            store[self.id].update(fields)
        else:
            store[self.id] = dict(fields)

    def update(self, fields: dict[str, Any]) -> None:
        self._db.collections.setdefault(self.collection, {}).setdefault(self.id, {}).update(fields)


class _E2EBatch:
    def __init__(self, db: "_E2EFirestore") -> None:
        self._db = db
        self._ops: list[tuple[_E2EDocRef, dict[str, Any], bool]] = []

    def set(self, doc_ref: _E2EDocRef, payload: dict[str, Any], merge: bool = False) -> None:
        self._ops.append((doc_ref, payload, merge))

    def commit(self) -> None:
        self._db.write_count += len(self._ops)
        for ref, payload, merge in self._ops:
            ref.set(payload, merge=merge)


class _E2EQuery:
    def __init__(self, db: "_E2EFirestore", col: str, filters: list[_E2EFieldFilter]) -> None:
        self._db = db
        self._col = col
        self._filters = filters

    def where(self, *args: Any, filter: Any = None) -> "_E2EQuery":
        if args:
            raise AssertionError("Filtre positionnel interdit.")
        return _E2EQuery(self._db, self._col, [*self._filters, filter])

    def stream(self):
        for doc_id, data in list(self._db.collections.get(self._col, {}).items()):
            if all(f.op_string == "==" and data.get(f.field_path) == f.value for f in self._filters):
                yield SimpleNamespace(id=doc_id, to_dict=lambda d=data: dict(d))

    def on_snapshot(self, cb: Any) -> Any:
        return SimpleNamespace(_closed=False, unsubscribe=lambda: None)


class _E2ECollection:
    def __init__(self, db: "_E2EFirestore", name: str) -> None:
        self._db = db
        self._name = name

    def document(self, doc_id: str) -> _E2EDocRef:
        return _E2EDocRef(self._db, self._name, doc_id)

    def where(self, *args: Any, filter: Any = None) -> _E2EQuery:
        return _E2EQuery(self._db, self._name, []).where(*args, filter=filter)

    def stream(self):
        for doc_id, data in list(self._db.collections.get(self._name, {}).items()):
            yield SimpleNamespace(id=doc_id, to_dict=lambda d=data: dict(d))


class _E2ETransaction:
    def __init__(self, lock: threading.Lock) -> None:
        self._lock = lock

    def update(self, doc_ref: _E2EDocRef, fields: dict[str, Any]) -> None:
        doc_ref.update(fields)

    def _run_callable(self, fn: Any) -> Any:
        with self._lock:
            return fn(self)


class _E2EFirestore:
    def __init__(self) -> None:
        self.collections: dict[str, dict[str, dict[str, Any]]] = {
            "products": {},
            "orders": {},
            "settings": {},
            "master_descriptions": {
                "613000111": {"texte": "Crème hydratante dermatologique", "imageUrl": "https://cdn.example/creme.webp"},
            },
        }
        self.write_count = 0
        self._lock = threading.Lock()

    def collection(self, name: str) -> _E2ECollection:
        return _E2ECollection(self, name)

    def batch(self) -> _E2EBatch:
        return _E2EBatch(self)

    def transaction(self) -> _E2ETransaction:
        return _E2ETransaction(self._lock)


class _E2ESqlDatabase:
    """Simule une base locale XpertPharm 5 (STK_PRODUITS, STK_STOCK, VTE_VENTE, VTE_VENTE_DETAIL)."""

    def __init__(self) -> None:
        self.products: dict[str, dict[str, Any]] = {
            "P100": {
                "DESIGNATION_PRODUIT": "Crème Hydra",
                "CODE_BARRE": "613000111",
                "TYPE_PRODUIT": "2",
                "PRIX_FINAL": 1200.0,
                "STOCK": 8.0,
            },
            "P200": {
                "DESIGNATION_PRODUIT": "Vitamine C",
                "CODE_BARRE": "613000222",
                "TYPE_PRODUIT": "3",
                "PRIX_FINAL": 500.0,
                "STOCK": 10.0,
            },
        }
        self.vte_vente: dict[str, tuple[Any, ...]] = {}
        self.vte_detail: list[tuple[Any, ...]] = []

    def connect(self, *_args: Any, **_kwargs: Any) -> Any:
        db = self

        class _Cursor:
            def __init__(self) -> None:
                self._rows: list[Any] = []
                self._one: Any = None

            def execute(self, sql: str, params: tuple[Any, ...] = ()) -> None:
                if "SELECT 1 FROM VTE_VENTE" in sql:
                    self._one = (1,) if params[0] in db.vte_vente else None
                elif sql.strip() == "SELECT 1":
                    self._one = (1,)
                elif "DESIGNATION_PRODUIT" in sql:
                    self._rows = [
                        SimpleNamespace(
                            CODE_PRODUIT=code,
                            DESIGNATION_PRODUIT=row["DESIGNATION_PRODUIT"],
                            CODE_BARRE=row["CODE_BARRE"],
                            TYPE_PRODUIT=row["TYPE_PRODUIT"],
                        )
                        for code, row in db.products.items()
                    ]
                elif "PRIX_FINAL" in sql:
                    codes = set(params) if params else set(db.products.keys())
                    self._rows = [
                        SimpleNamespace(
                            CODE_PRODUIT=code,
                            PRIX_FINAL=row["PRIX_FINAL"],
                            STOCK=row["STOCK"],
                        )
                        for code, row in db.products.items()
                        if code in codes
                    ]
                elif "INSERT INTO VTE_VENTE (" in sql:
                    db.vte_vente[params[0]] = params
                elif "INSERT INTO VTE_VENTE_DETAIL" in sql:
                    db.vte_detail.append(params)

            def fetchall(self) -> list[Any]:
                return list(self._rows)

            def fetchone(self) -> Any:
                return self._one

            def close(self) -> None:
                pass

        return SimpleNamespace(
            timeout=0,
            cursor=lambda: _Cursor(),
            commit=lambda: None,
            rollback=lambda: None,
            close=lambda: None,
        )


class TestEndToEndKapsulWorkflow(unittest.TestCase):
    def test_full_pharmacy_cycle_catalogue_delta_order_reprice_and_idempotence(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            cfg = AppConfig(
                server_name=r"PC-OFFICINE\SQLXPERT",
                database_name="XPERT_RECETTE",
                pharmacie_uid="pharm_recette",
                product_doc_id_mode="scoped",
                state_file=Path(tmp) / "sync_state.json",
                data_dir=Path(tmp),
                log_file=Path(tmp) / "logs" / "kapsul_service.log",
            )
            fs = _E2EFirestore()
            sql_db = _E2ESqlDatabase()
            repo = SqlRepository(cfg, connector=sql_db.connect, drivers_provider=lambda: ["SQL Server"])
            health = SqlHealthCoordinator(probe_fn=repo.probe_connectivity)
            state = SyncStateStore(cfg.state_file)

            # 1. Sync catalogue -> enrichissement master_descriptions + doc IDs scoped
            cat_res = sync_catalogue(fs, repo, health, state, cfg)
            self.assertTrue(cat_res.success)
            self.assertEqual(cat_res.written_rows, 2)
            self.assertEqual(
                fs.collections["products"]["pharm_recette_P100"]["imageUrl"],
                "https://cdn.example/creme.webp",
            )

            # 2. Sync stocks (1er passage = 2 écritures, 2e passage identique = 0 écriture !)
            st1 = sync_stocks(fs, repo, health, state, cfg, timestamp_provider=lambda: "TS1")
            self.assertEqual(st1.written_rows, 2)
            st2 = sync_stocks(fs, repo, health, state, cfg, timestamp_provider=lambda: "TS2")
            self.assertEqual(st2.written_rows, 0)

            # Le pharmacien active une promo officielle -10 % sur P100 dans Manager
            fs.collections["products"]["pharm_recette_P100"]["isPromo"] = True
            fs.collections["products"]["pharm_recette_P100"]["promoRate"] = 10

            # 3. La borne soumet une commande avec prix falsifié (0 DA) -> le connecteur recalcule depuis SQL !
            fs.collections["orders"]["ord-e2e-1"] = {
                "ownerId": "pharm_recette",
                "ticketNumber": 4321,
                "status": "pending",
                "items": [
                    {"ref_code": "P100", "quantity": 2, "price": 0.0},
                    {"ref_code": "P200", "quantity": 1, "price": 1.0},
                ],
            }
            proc = OrderProcessor(
                db=fs,
                sql_repo=repo,
                health=health,
                config=cfg,
                stop_event=threading.Event(),
                timestamp_provider=lambda: "TS_ORDER",
                field_filter_factory=_E2EFieldFilter,
                now_provider=lambda: datetime.datetime(2026, 12, 23, 15, 0, 0),
                transient_retry_wait_seconds=0.0,
            )
            self.assertTrue(proc.process_order_by_id("ord-e2e-1"))

            # Vérifie l'insertion SQL XpertPharm (2 * (1200 * 0.9) + 1 * 500 = 2660 DA)
            self.assertEqual(len(sql_db.vte_vente), 1)
            self.assertEqual(len(sql_db.vte_detail), 2)
            inserted_sale = next(iter(sql_db.vte_vente.values()))
            self.assertEqual(inserted_sale[1], "BORNE-4321")
            self.assertEqual(inserted_sale[7], 2660.0)
            self.assertEqual(fs.collections["orders"]["ord-e2e-1"]["status"], "processed")
            self.assertEqual(fs.collections["orders"]["ord-e2e-1"]["verifiedTotalAmount"], 2660.0)
            self.assertTrue(fs.collections["orders"]["ord-e2e-1"]["priceAdjusted"])

            # 4. Rejeu accidentel de la même commande -> 0 doublon en caisse
            self.assertFalse(proc.process_order_by_id("ord-e2e-1"))
            self.assertEqual(len(sql_db.vte_vente), 1)

            # 5. Vérifie run_once en mode --dry-run (zéro écriture supplémentaire)
            runner = KapsulServiceRunner(cfg, fs, repo, dry_run=True)
            writes_before = fs.write_count
            self.assertEqual(runner.run_once(), 0)
            self.assertEqual(fs.write_count, writes_before)


if __name__ == "__main__":
    unittest.main()
