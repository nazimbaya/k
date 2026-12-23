"""Tests unitaires : batching Firestore, synchronisation différentielle catalogue/stocks et fermeture SQL."""

from __future__ import annotations

import tempfile
import unittest
from pathlib import Path
from types import SimpleNamespace
from typing import Any

from kapsul_sync.catalogue_sync import sync_catalogue
from kapsul_sync.config import AppConfig
from kapsul_sync.firestore_client import FirestoreUpsertOp, commit_upsert_batches, make_product_doc_id
from kapsul_sync.sql_client import CatalogueRow, SqlHealthCoordinator, SqlRepository, StockRow
from kapsul_sync.stock_sync import sync_stocks
from kapsul_sync.sync_state import SyncStateStore


class FakeTransientError(Exception):
    pass


class ServiceUnavailable(Exception):
    pass


class FakeDocRef:
    def __init__(self, collection: str, doc_id: str) -> None:
        self.collection = collection
        self.id = doc_id


class FakeBatch:
    def __init__(self, db: "FakeFirestore") -> None:
        self._db = db
        self.ops: list[tuple[str, str, dict[str, Any], bool]] = []

    def set(self, doc_ref: FakeDocRef, payload: dict[str, Any], merge: bool = False) -> None:
        self.ops.append((doc_ref.collection, doc_ref.id, payload, merge))

    def commit(self) -> None:
        if self._db.fail_next_commits > 0:
            self._db.fail_next_commits -= 1
            raise self._db.fail_exception
        self._db.committed_batches.append(list(self.ops))
        for col, doc_id, payload, merge in self.ops:
            store = self._db.collections.setdefault(col, {})
            if merge and doc_id in store:
                store[doc_id].update(payload)
            else:
                store[doc_id] = dict(payload)


class FakeCollection:
    def __init__(self, db: "FakeFirestore", name: str) -> None:
        self._db = db
        self._name = name

    def document(self, doc_id: str) -> FakeDocRef:
        return FakeDocRef(self._name, doc_id)

    def stream(self):
        for doc_id, data in self._db.collections.get(self._name, {}).items():
            yield SimpleNamespace(id=doc_id, to_dict=lambda d=data: dict(d))


class FakeFirestore:
    def __init__(self) -> None:
        self.collections: dict[str, dict[str, dict[str, Any]]] = {}
        self.committed_batches: list[list[tuple[str, str, dict[str, Any], bool]]] = []
        self.fail_next_commits: int = 0
        self.fail_exception: Exception = ServiceUnavailable("503 unavailable")

    def collection(self, name: str) -> FakeCollection:
        return FakeCollection(self, name)

    def batch(self) -> FakeBatch:
        return FakeBatch(self)


class FakeSqlCursor:
    def __init__(self, rows: list[Any], conn: "FakeSqlConnection") -> None:
        self._rows = rows
        self._conn = conn
        self.executed: list[str] = []
        self.closed = False

    def execute(self, sql: str, *args: Any) -> None:
        self.executed.append(sql)

    def fetchall(self) -> list[Any]:
        return list(self._rows)

    def fetchone(self) -> Any:
        return self._rows[0] if self._rows else None

    def close(self) -> None:
        self.closed = True


class FakeSqlConnection:
    def __init__(self, rows: list[Any]) -> None:
        self._rows = rows
        self.timeout = 0
        self.closed = False
        self.cursors: list[FakeSqlCursor] = []

    def cursor(self) -> FakeSqlCursor:
        c = FakeSqlCursor(self._rows, self)
        self.cursors.append(c)
        return c

    def close(self) -> None:
        self.closed = True


class TestSyncAndFirestore(unittest.TestCase):
    def _config(self, **overrides: Any) -> AppConfig:
        base = dict(
            server_name=r"SRV\SQL",
            database_name="XPERT_DB",
            pharmacie_uid="pharmA",
            product_doc_id_mode="scoped",
            firestore_batch_size=400,
        )
        base.update(overrides)
        return AppConfig(**base)

    def test_make_product_doc_id_scoped_vs_legacy_and_sanitization(self) -> None:
        self.assertEqual(make_product_doc_id("pharmA", "100/20", "scoped"), "pharmA_100_20")
        self.assertEqual(make_product_doc_id("pharmB", "100/20", "scoped"), "pharmB_100_20")
        self.assertEqual(make_product_doc_id("pharmA", "100/20", "legacy"), "100_20")

    def test_commit_upsert_batches_respects_limit_and_retries_transient_errors(self) -> None:
        db = FakeFirestore()
        db.fail_next_commits = 2
        ops = [
            FirestoreUpsertOp("products", f"doc_{i}", {"n": i})
            for i in range(950)
        ]
        written = commit_upsert_batches(db, ops, batch_size=400, max_attempts=4, base_delay=0.01, sleep_fn=lambda _: None)
        self.assertEqual(written, 950)
        # 400 + 400 + 150 = 3 lots
        self.assertEqual([len(b) for b in db.committed_batches], [400, 400, 150])

    def test_sql_repo_closes_cursor_and_connection_and_sets_read_uncommitted(self) -> None:
        cfg = self._config(sql_read_uncommitted=True)
        opened_conns: list[FakeSqlConnection] = []
        raw_rows = [
            SimpleNamespace(CODE_PRODUIT="P1", DESIGNATION_PRODUIT="Crème", CODE_BARRE="12345", TYPE_PRODUIT="2"),
            SimpleNamespace(CODE_PRODUIT="P2", DESIGNATION_PRODUIT="Med", CODE_BARRE="999", TYPE_PRODUIT="1"),
        ]

        def fake_connect(conn_str: str, timeout: int = 5, autocommit: bool = False) -> FakeSqlConnection:
            self.assertTrue(autocommit)
            c = FakeSqlConnection(raw_rows)
            opened_conns.append(c)
            return c

        repo = SqlRepository(cfg, connector=fake_connect, drivers_provider=lambda: ["SQL Server"])
        products = repo.fetch_catalogue_products()

        self.assertEqual(len(products), 1)
        self.assertEqual(products[0].code_produit, "P1")
        self.assertTrue(opened_conns[0].closed)
        self.assertTrue(opened_conns[0].cursors[0].closed)
        self.assertIn("SET TRANSACTION ISOLATION LEVEL READ UNCOMMITTED", opened_conns[0].cursors[0].executed[0])

    def test_delta_sync_stocks_writes_only_changes_and_persists_state(self) -> None:
        cfg = self._config()
        db = FakeFirestore()
        current_rows = [
            StockRow("P1", price=1200.0, stock=5.0),
            StockRow("P2", price=800.0, stock=0.0),
        ]

        class StubRepo(SqlRepository):
            def __init__(self) -> None:
                super().__init__(cfg)

            def probe_connectivity(self) -> None:
                return None

            def fetch_stock_prices(self) -> list[StockRow]:
                return list(current_rows)

        repo = StubRepo()
        health = SqlHealthCoordinator(probe_fn=repo.probe_connectivity)

        with tempfile.TemporaryDirectory() as tmp:
            state_path = Path(tmp) / "state.json"
            state = SyncStateStore(state_path)

            # 1er passage -> écrit 2 produits
            r1 = sync_stocks(db, repo, health, state, cfg, timestamp_provider=lambda: "TS1")
            self.assertTrue(r1.success)
            self.assertEqual(r1.written_rows, 2)
            self.assertIn("pharmA_P1", db.collections["products"])
            self.assertTrue(db.collections["products"]["pharmA_P1"]["isAvailable"])
            self.assertFalse(db.collections["products"]["pharmA_P2"]["isAvailable"])

            # 2e passage identique -> 0 écriture Firestore !
            db.committed_batches.clear()
            r2 = sync_stocks(db, repo, health, state, cfg, timestamp_provider=lambda: "TS2")
            self.assertTrue(r2.success)
            self.assertEqual(r2.changed_rows, 0)
            self.assertEqual(r2.written_rows, 0)
            self.assertEqual(len(db.committed_batches), 0)

            # Rechargement du cache depuis disque + changement de stock sur P2 uniquement -> 1 seule écriture !
            state_reloaded = SyncStateStore(state_path)
            current_rows[1] = StockRow("P2", price=800.0, stock=3.0)
            r3 = sync_stocks(db, repo, health, state_reloaded, cfg, timestamp_provider=lambda: "TS3")
            self.assertTrue(r3.success)
            self.assertEqual(r3.changed_rows, 1)
            self.assertEqual(r3.written_rows, 1)
            self.assertTrue(db.collections["products"]["pharmA_P2"]["isAvailable"])

    def test_catalogue_dry_run_writes_nothing_and_encodes_barcode_url(self) -> None:
        cfg = self._config(firebase_storage_bucket="custom-bucket.appspot.com")
        db = FakeFirestore()
        db.collections["master_descriptions"] = {
            "34015 999": {"texte": "Description master", "imageUrl": ""},
        }

        class StubRepo(SqlRepository):
            def __init__(self) -> None:
                super().__init__(cfg)

            def probe_connectivity(self) -> None:
                return None

            def fetch_catalogue_products(self) -> list[CatalogueRow]:
                return [CatalogueRow("P1", "Crème Hydra", "34015 999", "Parapharmacie")]

        repo = StubRepo()
        health = SqlHealthCoordinator(probe_fn=repo.probe_connectivity)
        state = SyncStateStore(None)

        dry = sync_catalogue(db, repo, health, state, cfg, dry_run=True)
        self.assertTrue(dry.success)
        self.assertEqual(dry.changed_rows, 1)
        self.assertEqual(dry.written_rows, 0)
        self.assertEqual(db.collections.get("products", {}), {})

        real = sync_catalogue(db, repo, health, state, cfg, dry_run=False)
        self.assertTrue(real.success)
        self.assertEqual(real.written_rows, 1)
        doc = db.collections["products"]["pharmA_P1"]
        self.assertIn("custom-bucket.appspot.com", doc["imageUrl"])
        self.assertIn("34015%20999.webp", doc["imageUrl"])
        self.assertEqual(doc["description"], "Description master")


if __name__ == "__main__":
    unittest.main()
