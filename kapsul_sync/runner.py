"""Point d'entrée CLI, cycle de vie du service, signaux NSSM/SIGINT/SIGTERM et orchestration."""

from __future__ import annotations

import argparse
import logging
import signal
import sys
import threading
import time
from pathlib import Path
from typing import Any, Optional, Sequence

from . import SCHEMA_VERSION, __version__
from .catalogue_sync import sync_catalogue
from .config import (
    AppConfig,
    ConfigError,
    interactive_configure,
    load_config,
    resolve_data_dir,
    store_dpapi_connector_secret,
    store_dpapi_sql_password,
)
from .diagnostics import format_diagnostics_report, run_diagnostics
from .firestore_client import get_server_timestamp, init_firestore_client_from_config
from .logging_setup import configure_logging, ensure_utf8_stdio
from .order_listener import OrderProcessor
from .pos_adapters import PosAdapter, create_pos_adapter
from .sql_client import SqlHealthCoordinator, SqlRepository
from .stock_sync import sync_stocks
from .sync_state import SyncStateStore
from .updater import check_for_update, download_and_verify_update

LOGGER = logging.getLogger("kapsul.runner")


def send_heartbeat(db: Any, config: AppConfig, status: str, sql_healthy: bool) -> None:
    """Met à jour le statut du service dans settings/{PHARMACIE_UID}."""
    try:
        db.collection("settings").document(config.pharmacie_uid).set(
            {
                "last_sync_ping": get_server_timestamp(db),
                "service_status": status,
                "service_version": __version__,
                "schema_version": SCHEMA_VERSION,
                "sql_healthy": sql_healthy,
                "pos_adapter": config.pos_adapter,
            },
            merge=True,
        )
    except Exception as exc:
        LOGGER.warning("[HEARTBEAT] Echec mise à jour statut '%s' : %s", status, exc)


class KapsulServiceRunner:
    """Orchestre catalogue, stocks, heartbeat et commandes avec arrêt propre garanti."""

    def __init__(
        self,
        config: AppConfig,
        db: Any,
        sql_repo: SqlRepository,
        dry_run: bool = False,
        force_full_sync: bool = False,
    ) -> None:
        self._config = config
        self._db = db
        self._sql_repo = sql_repo
        self._dry_run = dry_run
        self._force_full_sync = force_full_sync
        self._stop_event = threading.Event()
        self._state_store = SyncStateStore(None if dry_run else config.state_file)
        self._health = SqlHealthCoordinator(probe_fn=sql_repo.probe_connectivity)
        self._order_processor: Optional[OrderProcessor] = None

    @property
    def stop_event(self) -> threading.Event:
        return self._stop_event

    def request_stop(self, reason: str = "signal") -> None:
        if not self._stop_event.is_set():
            LOGGER.info("[SERVICE] Arrêt propre demandé (%s)...", reason)
            self._stop_event.set()

    def run_once(self) -> int:
        """Exécute un seul cycle catalogue + stocks (utile pour validation --dry-run --once)."""
        cat_res = sync_catalogue(
            db=self._db,
            sql_repo=self._sql_repo,
            health=self._health,
            state_store=self._state_store,
            config=self._config,
            dry_run=self._dry_run,
            force_full=self._force_full_sync,
            stop_event=self._stop_event,
        )
        stock_res = sync_stocks(
            db=self._db,
            sql_repo=self._sql_repo,
            health=self._health,
            state_store=self._state_store,
            config=self._config,
            dry_run=self._dry_run,
            force_full=self._force_full_sync,
            stop_event=self._stop_event,
        )
        return 0 if (cat_res.success and stock_res.success) else 1

    def _catalogue_loop(self) -> None:
        first_run = True
        while not self._stop_event.is_set():
            res = sync_catalogue(
                db=self._db,
                sql_repo=self._sql_repo,
                health=self._health,
                state_store=self._state_store,
                config=self._config,
                dry_run=self._dry_run,
                force_full=(self._force_full_sync and first_run),
                stop_event=self._stop_event,
            )
            if res.success:
                first_run = False
                wait_seconds = float(self._config.catalogue_interval_seconds)
            else:
                # Reprise rapide calée sur le backoff du coordinateur SQL (jamais 1h d'attente au boot !)
                wait_seconds = max(5.0, min(self._health.next_retry_in() or 10.0, 60.0))
            self._stop_event.wait(wait_seconds)

    def _worker_loop(self) -> None:
        last_stock_success = 0.0
        last_heartbeat = 0.0
        first_run = True

        while not self._stop_event.is_set():
            now = time.monotonic()

            if not self._dry_run and (now - last_heartbeat) >= self._config.heartbeat_interval_seconds:
                send_heartbeat(self._db, self._config, status="online", sql_healthy=self._health.is_healthy)
                last_heartbeat = now

            if self._order_processor is not None:
                self._order_processor.ensure_listener_alive()

            due_for_stock = (last_stock_success == 0.0) or (
                (now - last_stock_success) >= self._config.stock_interval_seconds
            )
            if due_for_stock:
                res = sync_stocks(
                    db=self._db,
                    sql_repo=self._sql_repo,
                    health=self._health,
                    state_store=self._state_store,
                    config=self._config,
                    dry_run=self._dry_run,
                    force_full=(self._force_full_sync and first_run),
                    stop_event=self._stop_event,
                )
                if res.success:
                    last_stock_success = time.monotonic()
                    first_run = False

            self._stop_event.wait(5.0)

    def run_forever(self) -> int:
        """Démarre tous les composants coordonnés et attend un signal d'arrêt propre."""
        LOGGER.info(
            "[SERVICE] Démarrage Apotech Sync v%s | ownerId=%s | mode_doc_id=%s | orders=%s | dry_run=%s",
            __version__,
            self._config.pharmacie_uid,
            self._config.product_doc_id_mode,
            self._config.orders_enabled,
            self._dry_run,
        )

        # Sonde SQL unique au démarrage (évite la concurrence 2x3 tentatives entre Catalogue et Worker)
        self._health.ensure_available(auth_mode=self._config.auth_mode)

        if self._config.orders_enabled and not self._dry_run:
            self._order_processor = OrderProcessor(
                db=self._db,
                sql_repo=self._sql_repo,
                health=self._health,
                config=self._config,
                stop_event=self._stop_event,
            )
            self._order_processor.start()
        elif not self._config.orders_enabled:
            LOGGER.info("[SERVICE] Injection commandes désactivée (mode lecture seule SQL).")

        cat_thread = threading.Thread(target=self._catalogue_loop, name="CatalogueSync", daemon=False)
        work_thread = threading.Thread(target=self._worker_loop, name="StockWorker", daemon=False)

        cat_thread.start()
        work_thread.start()

        try:
            while not self._stop_event.is_set():
                self._stop_event.wait(1.0)
        finally:
            self.request_stop("shutdown")
            if self._order_processor is not None:
                self._order_processor.stop(timeout=10.0)
            cat_thread.join(timeout=10.0)
            work_thread.join(timeout=10.0)
            if not self._dry_run and self._db is not None:
                send_heartbeat(self._db, self._config, status="offline", sql_healthy=self._health.is_healthy)
            LOGGER.info("[SERVICE] Arrêt propre terminé.")
        return 0


def build_arg_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        prog="apotech_sync",
        description="Apotech Sync — Service de synchronisation temps réel XpertPharm 5 <-> Firestore.",
    )
    parser.add_argument("--version", action="version", version=f"%(prog)s {__version__}")
    parser.add_argument("--config", type=str, default=None, help="Chemin explicite vers apotech_config.json.")
    parser.add_argument("--data-dir", type=str, default=None, help="Dossier de données (config, cache, logs).")
    parser.add_argument("--log-level", type=str, default=None, help="Override niveau de log (DEBUG, INFO, WARNING, ERROR).")
    parser.add_argument("--check", action="store_true", help="Diagnostic complet SQL + ODBC + Firestore en lecture seule.")
    parser.add_argument("--dry-run", action="store_true", help="Simule la synchronisation sans rien écrire dans Firestore ni SQL.")
    parser.add_argument("--once", action="store_true", help="Exécute un seul cycle catalogue + stocks puis quitte.")
    parser.add_argument("--force-full-sync", action="store_true", help="Force la réécriture complète sans tenir compte du cache delta.")
    parser.add_argument("--read-only", action="store_true", help="Désactive l'écouteur/injection de commandes (lecture SQL uniquement).")
    parser.add_argument("--configure", action="store_true", help="Assistant CLI interactif pour créer/éditer apotech_config.json.")
    parser.add_argument("--set-sql-password", action="store_true", help="Stocke le mot de passe SQL chiffré via DPAPI Windows.")
    parser.add_argument(
        "--set-connector-secret",
        action="store_true",
        help="Stocke le secret connecteur cloisonné (sans clé Admin SDK) chiffré via DPAPI Windows.",
    )
    parser.add_argument(
        "--check-update",
        action="store_true",
        help="Vérifie si une mise à jour Apotech Sync est disponible (avec SHA-256).",
    )
    parser.add_argument(
        "--download-update",
        type=str,
        default=None,
        help="Télécharge et vérifie (SHA-256) la dernière mise à jour dans le dossier indiqué.",
    )
    return parser


def _install_signal_handlers(runner: KapsulServiceRunner) -> None:
    def _handle(signum: int, _frame: Any) -> None:
        runner.request_stop(f"signal {signum}")

    for sig_name in ("SIGINT", "SIGTERM", "SIGBREAK"):
        sig = getattr(signal, sig_name, None)
        if sig is not None:
            try:
                signal.signal(sig, _handle)
            except (OSError, ValueError):
                pass


def main(argv: Optional[Sequence[str]] = None) -> int:
    ensure_utf8_stdio()
    parser = build_arg_parser()
    args = parser.parse_args(argv)

    data_dir = resolve_data_dir(explicit_dir=args.data_dir)
    if args.config:
        cfg_path = Path(args.config).expanduser().resolve()
    else:
        apotech_cfg = data_dir / "apotech_config.json"
        legacy_cfg = data_dir / "kapsul_config.json"
        cfg_path = apotech_cfg if apotech_cfg.exists() or not legacy_cfg.exists() else legacy_cfg

    if args.configure:
        try:
            interactive_configure(cfg_path)
            return 0
        except Exception as exc:
            print(f"[FAIL] {exc}", file=sys.stderr)
            return 1

    if args.set_sql_password:
        try:
            store_dpapi_sql_password(cfg_path)
            return 0
        except Exception as exc:
            print(f"[FAIL] {exc}", file=sys.stderr)
            return 1

    if args.set_connector_secret:
        try:
            store_dpapi_connector_secret(cfg_path)
            return 0
        except Exception as exc:
            print(f"[FAIL] {exc}", file=sys.stderr)
            return 1

    if args.check_update or args.download_update:
        try:
            base_url = "https://europe-west1-forum-fd15c.cloudfunctions.net"
            if cfg_path.exists():
                try:
                    base_url = load_config(config_path=cfg_path, data_dir=data_dir).functions_base_url
                except Exception:
                    pass
            info = check_for_update(functions_base_url=base_url, component="apotech_sync", current_version=__version__)
            print(
                f"[UPDATE] Actuelle={info.current_version} | Dernière={info.latest_version} | "
                f"Min={info.min_version} | Disponible={info.update_available} | Obligatoire={info.update_mandatory}"
            )
            if info.release_notes:
                print(f"[NOTES]  {info.release_notes}")
            if args.download_update and info.update_available:
                dest_dir = Path(args.download_update).expanduser().resolve()
                target = dest_dir / f"apotech_sync_{info.latest_version}.zip"
                download_and_verify_update(info.download_url, info.sha256, target)
                print(f"[OK] Paquet vérifié SHA-256 prêt dans : {target}")
            return 0
        except Exception as exc:
            print(f"[FAIL] Vérification mise à jour échouée : {exc}", file=sys.stderr)
            return 1

    try:
        config = load_config(
            config_path=cfg_path if args.config else None,
            data_dir=data_dir,
            read_only_override=args.read_only,
        )
    except ConfigError as exc:
        print(f"[FAIL] Erreur de configuration : {exc}", file=sys.stderr)
        return 2

    if args.check:
        code, items = run_diagnostics(config)
        print(format_diagnostics_report(items))
        return code

    configure_logging(
        log_file=config.log_file,
        level=args.log_level or config.log_level,
        max_bytes=config.log_max_bytes,
        backup_count=config.log_backup_count,
        enable_console=True,
    )

    try:
        db = init_firestore_client_from_config(config)
    except Exception as exc:
        LOGGER.critical("[FIREBASE] Initialisation impossible : %s", exc)
        return 3

    try:
        sql_repo: Any = create_pos_adapter(config)
    except ConfigError as exc:
        LOGGER.critical("[POS] Adaptateur LGO invalide : %s", exc)
        return 2
    runner = KapsulServiceRunner(
        config=config,
        db=db,
        sql_repo=sql_repo,
        dry_run=args.dry_run,
        force_full_sync=args.force_full_sync,
    )
    _install_signal_handlers(runner)

    if args.once:
        return runner.run_once()
    return runner.run_forever()
