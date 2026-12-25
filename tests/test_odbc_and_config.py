"""Tests unitaires : configuration, sécurité, chaînes ODBC, diagnostics SQL et coordination santé."""

from __future__ import annotations

import json
import logging
import tempfile
import threading
import unittest
from pathlib import Path

from kapsul_sync.config import AppConfig, ConfigError, load_config
from kapsul_sync.logging_setup import SecretRedactingFilter, configure_logging
from kapsul_sync.security import escape_odbc_value, redact_secrets, sanitize_error_for_firestore
from kapsul_sync.sql_client import (
    SqlHealthCoordinator,
    build_connection_string,
    classify_sql_error,
    select_odbc_driver,
)


class TestOdbcAndSecurity(unittest.TestCase):
    def _make_config(self, **overrides) -> AppConfig:
        defaults = dict(
            server_name=r"SERV-XPERT\SQLXPERT2014",
            database_name="XPERTPHARM5_TEST",
            pharmacie_uid="owner_123",
            auth_mode="windows",
            sql_username="",
        )
        defaults.update(overrides)
        return AppConfig(**defaults)

    def test_select_odbc_driver_priority_and_legacy_fallback(self) -> None:
        self.assertEqual(
            select_odbc_driver(["SQL Server", "ODBC Driver 17 for SQL Server"]),
            "ODBC Driver 17 for SQL Server",
        )
        self.assertEqual(
            select_odbc_driver(["SQL Server", "SQL Server Native Client 11.0"]),
            "SQL Server Native Client 11.0",
        )
        self.assertEqual(select_odbc_driver(["SQL Server"]), "SQL Server")
        self.assertEqual(
            select_odbc_driver(["SQL Server", "ODBC Driver 18 for SQL Server"], preferred_driver="SQL Server"),
            "SQL Server",
        )
        with self.assertRaises(RuntimeError):
            select_odbc_driver(["PostgreSQL Unicode"])

    def test_connection_string_legacy_driver_omits_unsupported_attributes(self) -> None:
        cfg = self._make_config(auth_mode="windows")
        conn_str = build_connection_string(cfg, driver_name="SQL Server", read_only=True)
        self.assertIn("DRIVER={SQL Server};", conn_str)
        self.assertIn(r"SERVER=SERV-XPERT\SQLXPERT2014;", conn_str)
        self.assertIn("DATABASE=XPERTPHARM5_TEST;", conn_str)
        self.assertIn("Trusted_Connection=yes;", conn_str)
        self.assertNotIn("TrustServerCertificate", conn_str)
        self.assertNotIn("Encrypt", conn_str)
        self.assertNotIn("ApplicationIntent", conn_str)

    def test_connection_string_odbc18_and_odbc17_attributes(self) -> None:
        cfg = self._make_config(auth_mode="windows")
        conn18 = build_connection_string(cfg, driver_name="ODBC Driver 18 for SQL Server", read_only=True)
        self.assertIn("Encrypt=yes;", conn18)
        self.assertIn("TrustServerCertificate=yes;", conn18)
        self.assertIn("ApplicationIntent=ReadOnly;", conn18)

        conn17 = build_connection_string(cfg, driver_name="ODBC Driver 17 for SQL Server", read_only=False)
        self.assertIn("TrustServerCertificate=yes;", conn17)
        self.assertNotIn("ApplicationIntent", conn17)

    def test_connection_string_sql_auth_escapes_special_chars_and_redacts_logs(self) -> None:
        cfg = self._make_config(auth_mode="sql", sql_username="kapsul_ro")
        secret = "P@ss;w0rd}with{chars=1;TAIL_SECRET"
        conn_str = build_connection_string(cfg, driver_name="SQL Server", password=secret)
        self.assertIn("UID=kapsul_ro;", conn_str)
        self.assertIn("PWD={P@ss;w0rd}}with{chars=1;TAIL_SECRET};", conn_str)
        self.assertNotIn("Trusted_Connection", conn_str)

        redacted = redact_secrets(conn_str)
        self.assertNotIn("P@ss", redacted)
        self.assertNotIn("TAIL_SECRET", redacted)
        self.assertIn("PWD={***REDACTED***}", redacted)

    def test_escape_odbc_value(self) -> None:
        self.assertEqual(escape_odbc_value("simple"), "simple")
        self.assertEqual(escape_odbc_value("a;b}c"), "{a;b}}c}")

    def test_logging_filter_redacts_passwords_in_log_file(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            log_file = Path(tmp) / "logs" / "kapsul_service.log"
            root_logger = logging.getLogger()
            try:
                logger = configure_logging(log_file=log_file, level="INFO", enable_console=False)
                logger.error("Echec ODBC: DRIVER={SQL Server};UID=user;PWD={TopSecret!123};")
                for h in list(root_logger.handlers):
                    h.flush()
                content = log_file.read_text(encoding="utf-8")
                self.assertNotIn("TopSecret!123", content)
                self.assertIn("***REDACTED***", content)

                # Vérifie aussi SecretRedactingFilter directement avec args
                flt = SecretRedactingFilter()
                rec = logging.LogRecord("t", logging.INFO, "", 0, "Conn=%s", ("PWD=MySecret99;",), None)
                flt.filter(rec)
                self.assertNotIn("MySecret99", str(rec.args))
            finally:
                # Fermeture explicite des file handlers obligatoire sous Windows (évite WinError 32)
                for h in list(root_logger.handlers):
                    try:
                        h.flush()
                        h.close()
                    finally:
                        root_logger.removeHandler(h)

    def test_sanitize_error_for_firestore_hides_sql_details(self) -> None:
        sql_exc = RuntimeError(r"('28000', '[28000] Login failed for SERV-XPERT\SQLXPERT2014 (18456)')")
        msg = sanitize_error_for_firestore(sql_exc)
        self.assertNotIn("SERV-XPERT", msg)
        self.assertNotIn("18456", msg)
        self.assertTrue(msg.startswith("SQL_SYNC_ERROR"))

        val_msg = sanitize_error_for_firestore(ValueError("Le panier est vide."))
        self.assertEqual(val_msg, "VALIDATION_ERROR: Le panier est vide.")

    def test_classify_sql_errors(self) -> None:
        d18456 = classify_sql_error(
            RuntimeError("('28000', \"[28000] Échec de l'ouverture de session (18456)\")"),
            auth_mode="windows",
        )
        self.assertEqual(d18456.category, "AUTH_18456")
        self.assertFalse(d18456.is_transient)

        d_odbc = classify_sql_error(RuntimeError("('01S00', '[01S00] Attribut de chaîne de connexion non valide (0)')"))
        self.assertEqual(d_odbc.category, "ODBC_DRIVER")
        self.assertFalse(d_odbc.is_transient)

        d_net = classify_sql_error(RuntimeError("('08001', '[08001] Named Pipes Provider: Could not open a connection')"))
        self.assertEqual(d_net.category, "NETWORK_OR_INSTANCE")
        self.assertTrue(d_net.is_transient)

        d_perm = classify_sql_error(RuntimeError("('42000', '[42000] The SELECT permission was denied (229)')"))
        self.assertEqual(d_perm.category, "PERMISSION_229")
        self.assertFalse(d_perm.is_transient)


class TestConfigLoading(unittest.TestCase):
    def test_load_config_non_interactive_missing_fields_raises(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            with self.assertRaises(ConfigError):
                load_config(data_dir=Path(tmp), app_dir=Path(tmp), env={})

    def test_load_config_rejects_plaintext_sql_password(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            cfg_file = Path(tmp) / "kapsul_config.json"
            cfg_file.write_text(
                json.dumps(
                    {
                        "SERVER_NAME": r"SRV\INST",
                        "DATABASE_NAME": "DB1",
                        "PHARMACIE_UID": "uid1",
                        "AUTH_MODE": "sql",
                        "SQL_USERNAME": "kapsul_ro",
                        "SQL_PASSWORD": "clear_text_forbidden",
                    }
                ),
                encoding="utf-8",
            )
            with self.assertRaises(ConfigError):
                load_config(config_path=cfg_file, data_dir=Path(tmp), app_dir=Path(tmp), env={})

    def test_load_config_sql_password_from_env_and_read_only_override(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            cfg_file = Path(tmp) / "kapsul_config.json"
            cfg_file.write_text(
                json.dumps(
                    {
                        "SERVER_NAME": r"SRV\INST",
                        "DATABASE_NAME": "DB1",
                        "PHARMACIE_UID": "uid1",
                        "AUTH_MODE": "sql",
                        "SQL_USERNAME": "kapsul_ro",
                        "ORDERS_ENABLED": True,
                    }
                ),
                encoding="utf-8",
            )
            env = {"KAPSUL_SQL_PASSWORD": "env_secret_value"}
            cfg = load_config(
                config_path=cfg_file,
                data_dir=Path(tmp),
                app_dir=Path(tmp),
                env=env,
                read_only_override=True,
            )
            self.assertFalse(cfg.orders_enabled)
            self.assertEqual(cfg.resolve_sql_password(env=env), "env_secret_value")

    def test_load_config_apotech_primary_and_legacy_fallback(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            # 1. Fallback transparent vers kapsul_config.json si apotech_config.json absent
            legacy = Path(tmp) / "kapsul_config.json"
            legacy.write_text(
                json.dumps(
                    {
                        "SERVER_NAME": r"SRV\LEGACY",
                        "DATABASE_NAME": "DB_LEG",
                        "PHARMACIE_UID": "uid_leg",
                    }
                ),
                encoding="utf-8",
            )
            cfg_leg = load_config(data_dir=Path(tmp), app_dir=Path(tmp), env={})
            self.assertEqual(cfg_leg.database_name, "DB_LEG")

            # 2. Priorité à apotech_config.json et variables APOTECH_*
            apotech = Path(tmp) / "apotech_config.json"
            apotech.write_text(
                json.dumps(
                    {
                        "SERVER_NAME": r"SRV\APOTECH",
                        "DATABASE_NAME": "DB_APO",
                        "PHARMACIE_UID": "uid_apo",
                        "AUTH_MODE": "sql",
                        "SQL_USERNAME": "apotech_sync",
                    }
                ),
                encoding="utf-8",
            )
            env = {"APOTECH_SQL_PASSWORD": "apotech_secret_value"}
            cfg_apo = load_config(data_dir=Path(tmp), app_dir=Path(tmp), env=env)
            self.assertEqual(cfg_apo.database_name, "DB_APO")
            self.assertEqual(cfg_apo.resolve_sql_password(env=env), "apotech_secret_value")


class TestSqlHealthCoordinator(unittest.TestCase):
    def test_concurrent_workers_share_single_probe_and_exponential_backoff(self) -> None:
        now = [100.0]
        probe_calls = [0]
        should_fail = [True]

        def probe() -> None:
            probe_calls[0] += 1
            if should_fail[0]:
                raise RuntimeError("('08001', 'SQL unreachable')")

        coord = SqlHealthCoordinator(
            probe_fn=probe,
            base_delay=5.0,
            max_delay=40.0,
            jitter_ratio=0.0,
            clock=lambda: now[0],
            rand=lambda a, b: 0.0,
        )

        # Deux threads appellent ensure_available simultanément -> 1 seule sonde SQL !
        results: list[bool] = []
        barrier = threading.Barrier(2)

        def worker() -> None:
            barrier.wait()
            results.append(coord.ensure_available())

        t1 = threading.Thread(target=worker)
        t2 = threading.Thread(target=worker)
        t1.start()
        t2.start()
        t1.join()
        t2.join()

        self.assertEqual(results, [False, False])
        self.assertEqual(probe_calls[0], 1)
        self.assertAlmostEqual(coord.next_retry_in(), 5.0)

        # Appel pendant la fenêtre de backoff -> toujours 1 seule sonde
        now[0] += 3.0
        self.assertFalse(coord.ensure_available())
        self.assertEqual(probe_calls[0], 1)

        # Après 5s -> 2e sonde échoue -> backoff passe à 10s
        now[0] += 3.0
        self.assertFalse(coord.ensure_available())
        self.assertEqual(probe_calls[0], 2)
        self.assertAlmostEqual(coord.next_retry_in(), 10.0)

        # SQL revient en ligne après 10s -> sonde réussit et réinitialise le backoff
        now[0] += 11.0
        should_fail[0] = False
        self.assertTrue(coord.ensure_available())
        self.assertTrue(coord.is_healthy)
        self.assertEqual(coord.consecutive_failures, 0)


if __name__ == "__main__":
    unittest.main()
