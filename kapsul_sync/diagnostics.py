"""Utilitaire de diagnostic terrain (--check) 100 % lecture seule, sans SSMS ni sqlcmd."""

from __future__ import annotations

import platform
import sys
from dataclasses import dataclass
from typing import Any, Callable, Optional

from . import SCHEMA_VERSION, __version__
from .config import AppConfig, _is_directory_writable
from .firestore_client import init_firestore_client, init_firestore_client_from_config
from .pos_adapters import create_pos_adapter
from .security import redact_secrets
from .sql_client import SqlRepository, build_connection_string, classify_sql_error, get_current_os_user


@dataclass(frozen=True)
class CheckItem:
    name: str
    status: str  # OK | WARN | FAIL
    detail: str
    remediation: str = ""


def run_diagnostics(
    config: AppConfig,
    sql_repo: Optional[SqlRepository] = None,
    firestore_factory: Optional[Callable[[Any], Any]] = None,
) -> tuple[int, list[CheckItem]]:
    """Exécute tous les contrôles de santé en lecture seule sans modifier aucune donnée."""
    repo: Any = sql_repo if sql_repo is not None else create_pos_adapter(config)
    results: list[CheckItem] = []

    # 1. Contexte système & utilisateur Windows actif
    os_user = get_current_os_user()
    results.append(
        CheckItem(
            name="Environnement & Utilisateur OS",
            status="OK",
            detail=(
                f"apotech_sync v{__version__} (schema v{SCHEMA_VERSION}, LGO={config.pos_adapter}) | "
                f"Python {platform.python_version()} | Frozen={getattr(sys, 'frozen', False)} | Utilisateur='{os_user}'"
            ),
        )
    )

    if config.auth_mode == "windows" and ("invit" in os_user.lower() or "guest" in os_user.lower()):
        results.append(
            CheckItem(
                name="Compte Windows restreint détecté",
                status="WARN",
                detail=f"Session active '{os_user}' avec AUTH_MODE='windows'.",
                remediation=(
                    "Un compte Invité échoue généralement avec l'erreur SQL 18456. "
                    "Exécutez le service NSSM sous un compte Windows autorisé en lecture sur SQL Server "
                    "ou basculez sur AUTH_MODE='sql' avec un login dédié à privilèges minimaux."
                ),
            )
        )

    if config.auth_mode == "sql" and config.sql_username.lower() == "sa":
        results.append(
            CheckItem(
                name="Principe de moindre privilège SQL",
                status="WARN",
                detail="SQL_USERNAME='sa' détecté.",
                remediation="Créez un compte SQL dédié en lecture seule (et INSERT VTE_VENTE uniquement si besoin).",
            )
        )

    # 2. Dossier de données & logs inscriptible
    writable = _is_directory_writable(config.data_dir)
    results.append(
        CheckItem(
            name="Dossier données & logs",
            status="OK" if writable else "FAIL",
            detail=f"data_dir='{config.data_dir}' | log_file='{config.log_file}'",
            remediation="" if writable else "Vérifiez les permissions NTFS ou configurez APOTECH_DATA_DIR vers C:\\Apotech\\data.",
        )
    )

    # 3. Drivers ODBC / LGO & chaîne de connexion
    driver_ok = False
    try:
        available = repo.list_available_drivers()
        driver = repo.get_driver_name()
        if getattr(repo, "adapter_name", "xpertpharm5") == "simulator":
            results.append(
                CheckItem(
                    name="Adaptateur LGO (Mode Simulateur SQLite)",
                    status="OK",
                    detail=f"Driver='{driver}' | Base simulée='{getattr(repo, 'db_path', '')}'",
                )
            )
            driver_ok = True
        else:
            pwd = config.resolve_sql_password()
            conn_str_redacted = redact_secrets(
                build_connection_string(config, driver_name=driver, password=pwd, read_only=True)
            )
            results.append(
                CheckItem(
                    name="Driver ODBC SQL Server",
                    status="OK",
                    detail=f"Retenu='{driver}' | Disponibles={available} | Chaîne='{conn_str_redacted}'",
                )
            )
            driver_ok = True
    except Exception as exc:
        results.append(
            CheckItem(
                name="Driver ODBC SQL Server",
                status="FAIL",
                detail=redact_secrets(str(exc)),
                remediation="Installez Microsoft ODBC Driver 17 for SQL Server ou vérifiez AUTH_MODE/mot de passe.",
            )
        )

    # 4. Connectivité SQL Server + lecture tables XpertPharm
    if driver_ok:
        try:
            repo.probe_connectivity()
            results.append(
                CheckItem(
                    name="Connectivité SQL Server",
                    status="OK",
                    detail=f"Connexion réussie vers '{config.server_name}' / base '{config.database_name}'.",
                )
            )
            sql_connected = True
        except Exception as exc:
            diag = classify_sql_error(exc, auth_mode=config.auth_mode)
            results.append(
                CheckItem(
                    name=f"Connectivité SQL Server ({diag.category})",
                    status="FAIL",
                    detail=diag.summary,
                    remediation=diag.remediation,
                )
            )
            sql_connected = False

        if sql_connected:
            if hasattr(repo, "required_tables"):
                tables_to_check = list(repo.required_tables(config.orders_enabled))
            else:
                tables_to_check = [("STK_PRODUITS", "CODE_PRODUIT"), ("STK_STOCK", "CODE_PRODUIT")]
                if config.orders_enabled:
                    tables_to_check.append(("VTE_VENTE", "CODE_VENTE"))
            for table, col in tables_to_check:
                try:
                    repo.probe_table_read(table, col)
                    results.append(
                        CheckItem(
                            name=f"Lecture table {table}",
                            status="OK",
                            detail=f"SELECT TOP 1 {col} FROM {table} réussi.",
                        )
                    )
                except Exception as exc:
                    diag = classify_sql_error(exc, auth_mode=config.auth_mode)
                    results.append(
                        CheckItem(
                            name=f"Lecture table {table} ({diag.category})",
                            status="FAIL",
                            detail=diag.summary,
                            remediation=diag.remediation,
                        )
                    )

    # 5. Authentification Firebase (mode cloisonné prioritaire vs Admin SDK legacy)
    fb_mode = config.effective_firebase_auth_mode()
    if fb_mode == "scoped_token":
        try:
            db = firestore_factory(config) if firestore_factory is not None else init_firestore_client_from_config(config)
            doc = db.collection("settings").document(config.pharmacie_uid).get()
            exists_txt = "document settings trouvé" if getattr(doc, "exists", False) else "document settings absent (sera créé au heartbeat)"
            results.append(
                CheckItem(
                    name="Connectivité Firestore (Mode cloisonné sans Admin SDK)",
                    status="OK",
                    detail=f"Accès cloisonné OK pour ownerId='{config.pharmacie_uid}' ({exists_txt}).",
                )
            )
        except Exception as exc:
            results.append(
                CheckItem(
                    name="Connectivité Firestore (Mode cloisonné)",
                    status="FAIL",
                    detail=redact_secrets(str(exc)),
                    remediation="Vérifiez le secret connecteur (--set-connector-secret) et que la licence pharmacie est active.",
                )
            )
    elif not config.firebase_key_path.exists():
        results.append(
            CheckItem(
                name="Authentification Firebase",
                status="FAIL",
                detail=f"Aucun secret connecteur configuré et clé Admin introuvable : {config.firebase_key_path}",
                remediation="Recommandé : générez un secret connecteur dans Apotech Manager puis lancez 'apotech_sync.exe --set-connector-secret'.",
            )
        )
    else:
        results.append(
            CheckItem(
                name="Mode d'authentification Firebase",
                status="WARN",
                detail="Clé Firebase Admin SDK globale détectée (mode legacy).",
                remediation="Migrez vers un secret connecteur cloisonné (--set-connector-secret) afin de supprimer le fichier Admin SDK de ce PC.",
            )
        )
        try:
            fs_init = firestore_factory if firestore_factory is not None else init_firestore_client
            db = fs_init(config.firebase_key_path)
            doc = db.collection("settings").document(config.pharmacie_uid).get()
            exists_txt = "document settings trouvé" if getattr(doc, "exists", False) else "document settings absent (sera créé au heartbeat)"
            results.append(
                CheckItem(
                    name="Connectivité Firestore",
                    status="OK",
                    detail=f"Accès Firestore OK pour ownerId='{config.pharmacie_uid}' ({exists_txt}).",
                )
            )
        except Exception as exc:
            results.append(
                CheckItem(
                    name="Connectivité Firestore",
                    status="FAIL",
                    detail=redact_secrets(str(exc)),
                    remediation="Vérifiez la connexion Internet (HTTPS 443), l'horloge système Windows et la validité de la clé JSON.",
                )
            )

    has_failure = any(item.status == "FAIL" for item in results)
    return (1 if has_failure else 0), results


def format_diagnostics_report(items: list[CheckItem]) -> str:
    lines = ["=" * 70, "DIAGNOSTIC APOTECH SYNC (--check / LECTURE SEULE)", "=" * 70]
    for item in items:
        lines.append(f"[{item.status}] {item.name}: {item.detail}")
        if item.remediation:
            lines.append(f"       -> Action recommandée : {item.remediation}")
    lines.append("=" * 70)
    ok_count = sum(1 for i in items if i.status == "OK")
    warn_count = sum(1 for i in items if i.status == "WARN")
    fail_count = sum(1 for i in items if i.status == "FAIL")
    lines.append(f"Bilan : {ok_count} OK, {warn_count} WARN, {fail_count} FAIL")
    return "\n".join(lines)
