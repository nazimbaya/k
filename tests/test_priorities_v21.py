"""Tests unitaires : connecteur cloisonné sans Admin SDK, multi-LGO PosAdapter et auto-updater SHA-256."""

from __future__ import annotations

import hashlib
import json
import tempfile
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch

from kapsul_sync.catalogue_sync import build_catalogue_payload
from kapsul_sync.config import AppConfig, ConfigError, load_config
from kapsul_sync.pos_adapters import PosAdapter, XpertPharm5Adapter, create_pos_adapter, list_pos_adapters
from kapsul_sync.scoped_firestore import (
    SERVER_TIMESTAMP_SENTINEL,
    ConnectorTokenManager,
    ScopedFirestoreClient,
    ScopedFirestoreError,
    decode_firestore_value,
    encode_firestore_value,
)
from kapsul_sync.sql_client import CatalogueRow
from kapsul_sync.updater import check_for_update, compare_semver, download_and_verify_update


class TestScopedConnectorAuthAndRest(unittest.TestCase):
    def test_token_manager_exchange_cache_and_refresh(self) -> None:
        calls: list[tuple[str, str]] = []
        now = [1000.0]

        def fake_http(method, url, payload, headers, timeout):
            calls.append((method, url.split("?")[0]))
            if url.endswith("/exchangeConnectorToken"):
                self.assertEqual(payload["ownerId"], "pharmA")
                self.assertEqual(payload["connectorSecret"], "sec_123")
                return 200, {"customToken": "custom_tok_1", "ownerId": "pharmA"}
            if "accounts:signInWithCustomToken" in url:
                self.assertEqual(payload["token"], "custom_tok_1")
                return 200, {"idToken": "id_tok_1", "refreshToken": "ref_1", "expiresIn": "3600"}
            if "securetoken.googleapis.com" in url:
                self.assertEqual(payload["refresh_token"], "ref_1")
                return 200, {"id_token": "id_tok_2", "refresh_token": "ref_2", "expires_in": "3600"}
            if url.endswith("/publishCatalogSnapshot"):
                self.assertEqual(headers["Authorization"], "Bearer id_tok_2")
                return 200, {"success": True, "count": 42, "gzipBytes": 1234}
            raise AssertionError(f"Unexpected URL: {url}")

        mgr = ConnectorTokenManager(
            owner_id="pharmA",
            connector_secret="sec_123",
            functions_base_url="https://europe-west1-forum-fd15c.cloudfunctions.net",
            web_api_key="fake-api-key",
            http_client=fake_http,
            clock=lambda: now[0],
        )

        # 1er appel -> échange complet
        self.assertEqual(mgr.get_id_token(), "id_tok_1")
        # 2e appel dans la fenêtre -> cache mémoire (aucun nouvel appel réseau)
        now[0] += 600.0
        self.assertEqual(mgr.get_id_token(), "id_tok_1")
        self.assertEqual(len(calls), 2)

        # Proche expiration -> refresh via securetoken
        now[0] += 3000.0
        self.assertEqual(mgr.get_id_token(), "id_tok_2")

        # Publication du snapshot CDN avec le Bearer ID token
        snap = mgr.trigger_catalog_snapshot()
        self.assertEqual(snap["count"], 42)

    def test_scoped_firestore_client_encode_batch_query_and_transaction(self) -> None:
        # Round-trip encode/decode
        sample = {"str": "ok", "int": 42, "float": 12.5, "bool": True, "none": None, "arr": [1, "a"], "map": {"k": "v"}}
        for k, v in sample.items():
            self.assertEqual(decode_firestore_value(encode_firestore_value(v)), v)

        requests_seen: list[tuple[str, str, dict]] = []

        def fake_http(method, url, payload, headers, timeout):
            self.assertEqual(headers["Authorization"], "Bearer tok_scoped")
            requests_seen.append((method, url, payload or {}))
            if "/documents/orders/ord1" in url and method == "GET":
                return 200, {
                    "name": "projects/forum-fd15c/databases/(default)/documents/orders/ord1",
                    "updateTime": "2026-12-25T12:58:01.123456Z",
                    "fields": {"status": {"stringValue": "pending"}, "ownerId": {"stringValue": "pharmA"}},
                }
            if url.endswith("/documents:commit"):
                return 200, {"writeResults": []}
            if url.endswith("/documents:runQuery"):
                return 200, [
                    {
                        "document": {
                            "name": "projects/forum-fd15c/databases/(default)/documents/orders/ord1",
                            "updateTime": "2026-12-25T12:58:01.123456Z",
                            "fields": {"status": {"stringValue": "pending"}},
                        }
                    }
                ]
            raise ScopedFirestoreError("Not found", status_code=404)

        fake_mgr = SimpleNamespace(get_id_token=lambda force_refresh=False: "tok_scoped")
        client = ScopedFirestoreClient(project_id="forum-fd15c", token_manager=fake_mgr, http_client=fake_http)

        # Batch avec SERVER_TIMESTAMP fusionné dans 1 seul Write via updateTransforms
        batch = client.batch()
        batch.set(
            client.collection("products").document("pharmA_P1"),
            {"ownerId": "pharmA", "price": 500.0, "last_updated": SERVER_TIMESTAMP_SENTINEL},
            merge=True,
        )
        batch.commit()
        commit_body = requests_seen[-1][2]
        self.assertEqual(len(commit_body["writes"]), 1)
        self.assertEqual(
            commit_body["writes"][0]["updateTransforms"][0]["setToServerValue"],
            "REQUEST_TIME",
        )

        # Query avec FieldFilter-like object
        flt = SimpleNamespace(field_path="ownerId", op_string="==", value="pharmA")
        docs = list(client.collection("orders").where(filter=flt).stream())
        self.assertEqual(len(docs), 1)
        self.assertEqual(docs[0].id, "ord1")

        # Transaction optimiste atomique (GET updateTime -> :commit avec currentDocument.updateTime, sans :beginTransaction)
        txn = client.transaction()
        def _claim(t):
            snap = client.collection("orders").document("ord1").get(transaction=t)
            t.update(
                client.collection("orders").document("ord1"),
                {"status": "processing", "processingStartedAt": SERVER_TIMESTAMP_SENTINEL},
            )
            return snap.to_dict()

        claimed = txn._run_callable(_claim)
        self.assertEqual(claimed["status"], "pending")
        self.assertFalse(any("beginTransaction" in u for _, u, _ in requests_seen))
        txn_commit = requests_seen[-1][2]
        self.assertEqual(len(txn_commit["writes"]), 1)
        self.assertEqual(
            txn_commit["writes"][0]["currentDocument"],
            {"updateTime": "2026-12-25T12:58:01.123456Z"},
        )
        self.assertEqual(
            txn_commit["writes"][0]["updateTransforms"][0]["fieldPath"],
            "processingStartedAt",
        )


class TestConfigConnectorSecretAndPosAdapters(unittest.TestCase):
    def test_config_rejects_plaintext_connector_secret_and_prefers_scoped_mode(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            cfg_file = Path(tmp) / "apotech_config.json"
            cfg_file.write_text(
                json.dumps(
                    {
                        "SERVER_NAME": r"SRV\SQL",
                        "DATABASE_NAME": "DB1",
                        "PHARMACIE_UID": "uid1",
                        "CONNECTOR_SECRET": "plaintext_forbidden",
                    }
                ),
                encoding="utf-8",
            )
            with self.assertRaises(ConfigError):
                load_config(config_path=cfg_file, data_dir=Path(tmp), app_dir=Path(tmp), env={})

            cfg_file.write_text(
                json.dumps(
                    {
                        "SERVER_NAME": r"SRV\SQL",
                        "DATABASE_NAME": "DB1",
                        "PHARMACIE_UID": "uid1",
                        "FIREBASE_AUTH_MODE": "auto",
                    }
                ),
                encoding="utf-8",
            )
            env = {"APOTECH_CONNECTOR_SECRET": "sec_from_env"}
            cfg = load_config(config_path=cfg_file, data_dir=Path(tmp), app_dir=Path(tmp), env=env)
            self.assertEqual(cfg.resolve_connector_secret(env=env), "sec_from_env")
            self.assertEqual(cfg.effective_firebase_auth_mode(env=env), "scoped_token")
            self.assertEqual(cfg.effective_firebase_auth_mode(env={}), "admin_sdk")

    def test_pos_adapter_factory_and_xpertpharm5(self) -> None:
        self.assertIn("xpertpharm5", list_pos_adapters())
        cfg = AppConfig(server_name=r"S\I", database_name="DB", pharmacie_uid="u1", pos_adapter="xpertpharm5")
        adapter = create_pos_adapter(cfg)
        self.assertIsInstance(adapter, PosAdapter)
        self.assertIsInstance(adapter, XpertPharm5Adapter)
        self.assertEqual(len(adapter.required_tables(orders_enabled=True)), 3)
        self.assertEqual(len(adapter.required_tables(orders_enabled=False)), 2)

        bad_cfg = AppConfig(server_name=r"S\I", database_name="DB", pharmacie_uid="u1", pos_adapter="unknown_lgo")
        with self.assertRaises(ConfigError):
            create_pos_adapter(bad_cfg)

    def test_simulated_pos_adapter_sqlite_seed_and_idempotent_order(self) -> None:
        import datetime
        from kapsul_sync.sql_client import OrderLineInput

        self.assertIn("simulator", list_pos_adapters())
        with tempfile.TemporaryDirectory() as tmp:
            cfg = AppConfig(
                server_name="SIM",
                database_name="SIM_DB",
                pharmacie_uid="u_sim",
                pos_adapter="simulator",
                data_dir=Path(tmp),
            )
            adapter = create_pos_adapter(cfg)
            adapter.probe_connectivity()
            cat = adapter.fetch_catalogue_products()
            self.assertEqual(len(cat), 8)
            stocks = {s.code_produit: s for s in adapter.fetch_stock_prices()}
            self.assertEqual(stocks["SIM1001"].stock, 12.0)
            self.assertEqual(stocks["SIM1008"].stock, 0.0)

            line = OrderLineInput(
                code_detail="DTL1",
                order_row=1,
                code_produit="SIM1001",
                quantity=2.0,
                prix_ttc=2600.0,
                taux_tva=0.0,
            )
            inserted_1 = adapter.insert_order_idempotent("KAPSIM001", "BORNE-4242", datetime.datetime.now(), [line])
            inserted_2 = adapter.insert_order_idempotent("KAPSIM001", "BORNE-4242", datetime.datetime.now(), [line])
            self.assertTrue(inserted_1)
            self.assertFalse(inserted_2)
            self.assertTrue(adapter.sale_exists("KAPSIM001"))
            after = adapter.fetch_products_pricing_and_stock(["SIM1001"])
            self.assertEqual(after["SIM1001"].stock, 10.0)


class TestUpdaterSha256(unittest.TestCase):
    def test_compare_semver_and_check_for_update(self) -> None:
        self.assertEqual(compare_semver("2.1.0", "2.0.0"), 1)
        self.assertEqual(compare_semver("2.0.0", "2.0.0"), 0)
        self.assertEqual(compare_semver("1.8.0", "2.0.0"), -1)

        info = check_for_update(
            functions_base_url="https://europe-west1-forum-fd15c.cloudfunctions.net",
            component="apotech_sync",
            current_version="2.0.0",
            fetch_json=lambda url, t: {
                "latestVersion": "2.2.0",
                "minVersion": "2.1.0",
                "updateAvailable": True,
                "updateMandatory": True,
                "downloadUrl": "https://releases.apotech.dz/apotech_sync_2.2.0.zip",
                "sha256": "a" * 64,
                "releaseNotes": "Sécurité + Snapshot CDN",
            },
        )
        self.assertTrue(info.update_available)
        self.assertTrue(info.update_mandatory)

    def test_download_and_verify_update_enforces_https_and_sha256(self) -> None:
        payload = b"apotech_sync_binary_zip_content"
        good_hash = hashlib.sha256(payload).hexdigest()
        bad_hash = "0" * 64

        with tempfile.TemporaryDirectory() as tmp:
            dest = Path(tmp) / "update.zip"

            # Refus HTTP non chiffré
            with self.assertRaises(ValueError):
                download_and_verify_update("http://insecure.example/update.zip", good_hash, dest)

            class FakeResp:
                def __init__(self, data: bytes) -> None:
                    self._buf = data
                    self._pos = 0

                def read(self, n: int = -1) -> bytes:
                    if self._pos >= len(self._buf):
                        return b""
                    chunk = self._buf[self._pos : self._pos + (n if n > 0 else len(self._buf))]
                    self._pos += len(chunk)
                    return chunk

                def __enter__(self):
                    return self

                def __exit__(self, *args):
                    return False

            # Hash invalide -> exception + aucun fichier résiduel
            with patch("urllib.request.urlopen", return_value=FakeResp(payload)):
                with self.assertRaises(ValueError):
                    download_and_verify_update("https://releases.apotech.dz/u.zip", bad_hash, dest)
            self.assertFalse(dest.exists())

            # Hash valide -> fichier écrit et vérifié
            with patch("urllib.request.urlopen", return_value=FakeResp(payload)):
                out = download_and_verify_update("https://releases.apotech.dz/u.zip", good_hash, dest)
            self.assertEqual(out.read_bytes(), payload)

    def test_catalogue_payload_preserves_manual_media_when_overridden(self) -> None:
        row = CatalogueRow(
            code_produit="P10",
            designation="Crème Visage",
            code_barre="3401500001",
            category="Parapharmacie",
        )
        master = {"3401500001": {"imageUrl": "https://master/img.webp", "texte": "Desc maitre"}}

        normal = build_catalogue_payload(row, "pharmA", "forum-fd15c.appspot.com", master, preserve_manual_media=False)
        self.assertEqual(normal["imageUrl"], "https://master/img.webp")
        self.assertEqual(normal["description"], "Desc maitre")

        protected = build_catalogue_payload(row, "pharmA", "forum-fd15c.appspot.com", master, preserve_manual_media=True)
        self.assertEqual(protected["linked_master_id"], "3401500001")
        self.assertNotIn("imageUrl", protected)
        self.assertNotIn("description", protected)


if __name__ == "__main__":
    unittest.main()
