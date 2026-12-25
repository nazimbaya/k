"""Configuration typée, résolution des chemins Windows/PyInstaller et secrets externes."""

from __future__ import annotations

import getpass
import json
import logging
import os
import sys
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any, Mapping, Optional

from .security import dpapi_decrypt, dpapi_encrypt, try_read_keyring_password

LOGGER = logging.getLogger("kapsul.config")

VALID_AUTH_MODES = ("windows", "sql")
VALID_PRODUCT_DOC_ID_MODES = ("scoped", "legacy")
VALID_FIREBASE_AUTH_MODES = ("auto", "scoped_token", "admin_sdk")
DEFAULT_FIREBASE_PROJECT_ID = "forum-fd15c"
DEFAULT_FIREBASE_WEB_API_KEY = "AIzaSyCDi4uWqqW7AdfqzFLLmbr4B-OiR-8Q4qM"
DEFAULT_FUNCTIONS_BASE_URL = "https://europe-west1-forum-fd15c.cloudfunctions.net"


class ConfigError(ValueError):
    """Erreur de configuration bloquante avec message actionnable."""


def get_app_dir() -> Path:
    """Retourne le dossier contenant l'exécutable PyInstaller ou le script principal."""
    if getattr(sys, "frozen", False):
        return Path(sys.executable).resolve().parent
    return Path(__file__).resolve().parent.parent


def _is_directory_writable(directory: Path) -> bool:
    try:
        directory.mkdir(parents=True, exist_ok=True)
        probe = directory / f".kapsul_write_probe_{os.getpid()}"
        probe.write_text("ok", encoding="utf-8")
        probe.unlink(missing_ok=True)
        return True
    except OSError:
        return False


def _is_under_program_files(path: Path) -> bool:
    resolved = str(path.resolve()).lower()
    for env_key in ("ProgramFiles", "ProgramFiles(x86)"):
        pf = os.environ.get(env_key)
        if pf and resolved.startswith(str(Path(pf).resolve()).lower()):
            return True
    return False


def resolve_data_dir(
    explicit_dir: Optional[str] = None,
    app_dir: Optional[Path] = None,
    env: Optional[Mapping[str, str]] = None,
) -> Path:
    """Détermine un dossier de données/config/logs inscriptible (compatible C:\\Apotech & NSSM).

    Priorité :
    1. Argument ``--data-dir`` ou variable ``APOTECH_DATA_DIR`` (fallback ``KAPSUL_DATA_DIR``)
    2. Si ``apotech_config.json`` ou ``kapsul_config.json`` existe à côté de l'exe ET dossier inscriptible : mode portable
    3. Sous Windows, si l'exe est dans Program Files ou non inscriptible :
       - conserve ``%ProgramData%\\KapsulSync`` si une ancienne config y existe déjà
       - sinon utilise ``C:\\Apotech\\data`` (ou ``%ProgramData%\\ApotechSync``)
    4. Sinon : dossier de l'application (mode portable/dev)
    """
    environ = env if env is not None else os.environ
    base_app_dir = app_dir if app_dir is not None else get_app_dir()

    chosen = (
        explicit_dir
        or environ.get("APOTECH_DATA_DIR", "").strip()
        or environ.get("KAPSUL_DATA_DIR", "").strip()
    )
    if chosen:
        return Path(chosen).expanduser().resolve()

    if (
        (base_app_dir / "apotech_config.json").exists()
        or (base_app_dir / "kapsul_config.json").exists()
    ) and _is_directory_writable(base_app_dir):
        return base_app_dir

    if sys.platform == "win32":
        program_data = environ.get("PROGRAMDATA", "").strip()
        if program_data and (_is_under_program_files(base_app_dir) or not _is_directory_writable(base_app_dir)):
            legacy_dir = Path(program_data) / "KapsulSync"
            if (legacy_dir / "kapsul_config.json").exists():
                return legacy_dir
            return Path("C:/Apotech/data")

    return base_app_dir


def _parse_bool(value: Any, default: bool) -> bool:
    if isinstance(value, bool):
        return value
    if value is None:
        return default
    if isinstance(value, (int, float)):
        return bool(value)
    text = str(value).strip().lower()
    if text in ("1", "true", "yes", "oui", "on"):
        return True
    if text in ("0", "false", "no", "non", "off"):
        return False
    return default


def _parse_int(value: Any, default: int, minimum: int = 1, maximum: Optional[int] = None) -> int:
    if value is None or value == "":
        return default
    try:
        parsed = int(value)
    except (TypeError, ValueError) as exc:
        raise ConfigError(f"Valeur entière invalide : {value!r}") from exc
    if parsed < minimum:
        raise ConfigError(f"Valeur entière {parsed} inférieure au minimum autorisé ({minimum}).")
    if maximum is not None and parsed > maximum:
        raise ConfigError(f"Valeur entière {parsed} supérieure au maximum autorisé ({maximum}).")
    return parsed


@dataclass(frozen=True)
class AppConfig:
    """Configuration complète et validée du service Apotech Sync."""

    server_name: str
    database_name: str
    pharmacie_uid: str
    pos_adapter: str = "xpertpharm5"
    auth_mode: str = "windows"
    sql_username: str = ""
    sql_password_env: str = "APOTECH_SQL_PASSWORD"
    sql_password_dpapi: str = ""
    sql_password_keyring_service: str = ""
    odbc_driver: str = ""
    sql_login_timeout: int = 5
    sql_query_timeout: int = 15
    sql_read_uncommitted: bool = True
    firebase_auth_mode: str = "auto"
    firebase_project_id: str = DEFAULT_FIREBASE_PROJECT_ID
    firebase_web_api_key: str = DEFAULT_FIREBASE_WEB_API_KEY
    functions_base_url: str = DEFAULT_FUNCTIONS_BASE_URL
    connector_secret_env: str = "APOTECH_CONNECTOR_SECRET"
    connector_secret_dpapi: str = ""
    publish_catalog_snapshot: bool = True
    firebase_key_path: Path = field(default_factory=lambda: Path("apotech-firebase-adminsdk.json"))
    firebase_storage_bucket: str = "forum-fd15c.appspot.com"
    product_doc_id_mode: str = "scoped"
    orders_enabled: bool = True
    orders_filter_pending_in_query: bool = True
    verify_sql_price_on_order: bool = True
    enforce_stock_on_order: bool = True
    catalogue_interval_seconds: int = 3600
    stock_interval_seconds: int = 300
    heartbeat_interval_seconds: int = 60
    full_reconcile_interval_seconds: int = 86400
    firestore_batch_size: int = 400
    log_level: str = "INFO"
    log_max_bytes: int = 10 * 1024 * 1024
    log_backup_count: int = 5
    data_dir: Path = field(default_factory=get_app_dir)
    config_file: Path = field(default_factory=lambda: get_app_dir() / "apotech_config.json")
    log_file: Path = field(default_factory=lambda: get_app_dir() / "logs" / "apotech_sync.log")
    state_file: Path = field(default_factory=lambda: get_app_dir() / "apotech_sync_state.json")

    def resolve_sql_password(self, env: Optional[Mapping[str, str]] = None) -> Optional[str]:
        """Résout le mot de passe SQL hors code source (env -> DPAPI -> keyring)."""
        if self.auth_mode != "sql":
            return None
        environ = env if env is not None else os.environ

        if self.sql_password_env:
            env_pwd = environ.get(self.sql_password_env)
            if env_pwd:
                return env_pwd
            # Compatibilité ascendante avec les installations Kapsul existantes
            if self.sql_password_env == "APOTECH_SQL_PASSWORD":
                legacy_pwd = environ.get("KAPSUL_SQL_PASSWORD")
                if legacy_pwd:
                    return legacy_pwd

        if self.sql_password_dpapi:
            return dpapi_decrypt(self.sql_password_dpapi)

        if self.sql_password_keyring_service and self.sql_username:
            kr_pwd = try_read_keyring_password(self.sql_password_keyring_service, self.sql_username)
            if kr_pwd:
                return kr_pwd

        raise ConfigError(
            "Authentification SQL sélectionnée (AUTH_MODE='sql') mais aucun mot de passe trouvé. "
            f"Définissez la variable d'environnement '{self.sql_password_env}', "
            "ou exécutez 'apotech_sync.exe --set-sql-password' pour le stocker chiffré (DPAPI)."
        )

    def resolve_connector_secret(self, env: Optional[Mapping[str, str]] = None) -> Optional[str]:
        """Résout le secret connecteur cloisonné par pharmacie (env -> DPAPI), ou None si absent."""
        environ = env if env is not None else os.environ
        if self.connector_secret_env:
            env_val = environ.get(self.connector_secret_env, "").strip()
            if env_val:
                return env_val
            if self.connector_secret_env == "APOTECH_CONNECTOR_SECRET":
                legacy_val = environ.get("KAPSUL_CONNECTOR_SECRET", "").strip()
                if legacy_val:
                    return legacy_val
        if self.connector_secret_dpapi:
            return dpapi_decrypt(self.connector_secret_dpapi)
        return None

    def effective_firebase_auth_mode(self, env: Optional[Mapping[str, str]] = None) -> str:
        """Retourne le mode Firebase effectif : 'scoped_token' (recommandé) ou 'admin_sdk'."""
        if self.firebase_auth_mode == "scoped_token":
            return "scoped_token"
        if self.firebase_auth_mode == "admin_sdk":
            return "admin_sdk"
        # Mode 'auto' : privilégie toujours le secret cloisonné s'il est configuré
        if self.resolve_connector_secret(env=env):
            return "scoped_token"
        return "admin_sdk"

    def safe_summary(self) -> dict[str, Any]:
        """Retourne un résumé non sensible de la configuration (sans secrets)."""
        return {
            "server_name": self.server_name,
            "database_name": self.database_name,
            "pharmacie_uid": self.pharmacie_uid,
            "pos_adapter": self.pos_adapter,
            "auth_mode": self.auth_mode,
            "firebase_auth_mode": self.firebase_auth_mode,
            "sql_username": self.sql_username if self.auth_mode == "sql" else "(Windows Auth)",
            "odbc_driver": self.odbc_driver or "(auto)",
            "sql_read_uncommitted": self.sql_read_uncommitted,
            "firebase_key_path": str(self.firebase_key_path),
            "product_doc_id_mode": self.product_doc_id_mode,
            "orders_enabled": self.orders_enabled,
            "data_dir": str(self.data_dir),
            "log_file": str(self.log_file),
        }


def _resolve_firebase_key_path(
    raw_value: str,
    data_dir: Path,
    app_dir: Path,
    environ: Mapping[str, str],
) -> Path:
    candidates: list[Path] = []
    if raw_value:
        p = Path(raw_value).expanduser()
        candidates.append(p if p.is_absolute() else (data_dir / p))
        if not p.is_absolute():
            candidates.append(app_dir / p)

    for env_key in ("APOTECH_FIREBASE_KEY_PATH", "KAPSUL_FIREBASE_KEY_PATH", "GOOGLE_APPLICATION_CREDENTIALS"):
        env_val = environ.get(env_key, "").strip()
        if env_val:
            candidates.append(Path(env_val).expanduser())

    candidates.append(data_dir / "apotech-firebase-adminsdk.json")
    candidates.append(app_dir / "apotech-firebase-adminsdk.json")
    candidates.append(data_dir / "kapsul-firebase-adminsdk.json")
    candidates.append(app_dir / "kapsul-firebase-adminsdk.json")

    for candidate in candidates:
        if candidate.exists():
            return candidate.resolve()

    return candidates[0].resolve()


def load_config(
    config_path: Optional[Path] = None,
    data_dir: Optional[Path] = None,
    app_dir: Optional[Path] = None,
    env: Optional[Mapping[str, str]] = None,
    read_only_override: bool = False,
) -> AppConfig:
    """Charge et valide la configuration depuis le JSON externe + variables d'environnement.

    Ne appelle JAMAIS ``input()`` : utilisable sans risque dans un service NSSM et en tests.
    """
    environ = env if env is not None else os.environ
    resolved_app_dir = app_dir if app_dir is not None else get_app_dir()
    resolved_data_dir = data_dir if data_dir is not None else resolve_data_dir(app_dir=resolved_app_dir, env=environ)
    if config_path is not None:
        cfg_file = Path(config_path).expanduser().resolve()
    else:
        apotech_cfg = resolved_data_dir / "apotech_config.json"
        legacy_cfg = resolved_data_dir / "kapsul_config.json"
        cfg_file = apotech_cfg if apotech_cfg.exists() or not legacy_cfg.exists() else legacy_cfg

    raw: dict[str, Any] = {}
    if cfg_file.exists():
        try:
            loaded = json.loads(cfg_file.read_text(encoding="utf-8"))
        except json.JSONDecodeError as exc:
            raise ConfigError(
                f"Fichier de configuration JSON invalide ({cfg_file}) : {exc}"
            ) from exc
        if not isinstance(loaded, dict):
            raise ConfigError(f"Le fichier de configuration ({cfg_file}) doit contenir un objet JSON.")
        raw = loaded

    def get_str(json_key: str, env_key: str, default: str = "") -> str:
        # Priorité : APOTECH_* puis fallback KAPSUL_* pour compatibilité ascendante
        apotech_env_key = env_key.replace("KAPSUL_", "APOTECH_", 1) if env_key.startswith("KAPSUL_") else env_key
        for k in (apotech_env_key, env_key):
            env_val = environ.get(k)
            if env_val is not None and env_val.strip() != "":
                return env_val.strip()
        val = raw.get(json_key, default)
        return str(val).strip() if val is not None else default

    server_name = get_str("SERVER_NAME", "KAPSUL_SERVER_NAME")
    database_name = get_str("DATABASE_NAME", "KAPSUL_DATABASE_NAME")
    pharmacie_uid = get_str("PHARMACIE_UID", "KAPSUL_PHARMACIE_UID")

    missing = [
        name
        for name, val in (
            ("SERVER_NAME", server_name),
            ("DATABASE_NAME", database_name),
            ("PHARMACIE_UID", pharmacie_uid),
        )
        if not val
    ]
    if missing:
        raise ConfigError(
            f"Configuration incomplète ({cfg_file}) : champs requis manquants : {', '.join(missing)}. "
            "Créez apotech_config.json (voir apotech_config.example.json) ou lancez "
            "'apotech_sync.exe --configure'."
        )

    auth_mode = get_str("AUTH_MODE", "KAPSUL_AUTH_MODE", "windows").lower()
    if auth_mode not in VALID_AUTH_MODES:
        raise ConfigError(f"AUTH_MODE invalide : {auth_mode!r}. Valeurs acceptées : {VALID_AUTH_MODES}.")

    sql_username = get_str("SQL_USERNAME", "KAPSUL_SQL_USERNAME")
    if auth_mode == "sql" and not sql_username:
        raise ConfigError("SQL_USERNAME est obligatoire lorsque AUTH_MODE='sql'.")

    if "SQL_PASSWORD" in raw and str(raw.get("SQL_PASSWORD") or "").strip():
        raise ConfigError(
            "Mot de passe SQL en clair détecté dans la configuration (clé 'SQL_PASSWORD' interdite). "
            "Supprimez-la et utilisez 'SQL_PASSWORD_ENV' (variable d'environnement) ou "
            "'apotech_sync.exe --set-sql-password' (DPAPI)."
        )

    if "CONNECTOR_SECRET" in raw and str(raw.get("CONNECTOR_SECRET") or "").strip():
        raise ConfigError(
            "Secret connecteur en clair détecté dans la configuration (clé 'CONNECTOR_SECRET' interdite). "
            "Supprimez-la et utilisez 'CONNECTOR_SECRET_ENV' (variable d'environnement) ou "
            "'apotech_sync.exe --set-connector-secret' (DPAPI)."
        )

    firebase_auth_mode = get_str("FIREBASE_AUTH_MODE", "KAPSUL_FIREBASE_AUTH_MODE", "auto").lower()
    if firebase_auth_mode not in VALID_FIREBASE_AUTH_MODES:
        raise ConfigError(
            f"FIREBASE_AUTH_MODE invalide : {firebase_auth_mode!r}. "
            f"Valeurs acceptées : {VALID_FIREBASE_AUTH_MODES}."
        )

    pos_adapter = get_str("POS_ADAPTER", "KAPSUL_POS_ADAPTER", "xpertpharm5").lower()

    product_doc_id_mode = get_str("PRODUCT_DOC_ID_MODE", "KAPSUL_PRODUCT_DOC_ID_MODE", "scoped").lower()
    if product_doc_id_mode not in VALID_PRODUCT_DOC_ID_MODES:
        raise ConfigError(
            f"PRODUCT_DOC_ID_MODE invalide : {product_doc_id_mode!r}. "
            f"Valeurs acceptées : {VALID_PRODUCT_DOC_ID_MODES}."
        )

    orders_enabled_raw = environ.get(
        "APOTECH_ORDERS_ENABLED",
        environ.get("KAPSUL_ORDERS_ENABLED", raw.get("ORDERS_ENABLED", True)),
    )
    orders_enabled = False if read_only_override else _parse_bool(orders_enabled_raw, True)

    log_dir_raw = get_str("LOG_DIR", "KAPSUL_LOG_DIR", "")
    log_file_path = (
        Path(log_dir_raw).expanduser().resolve() / "apotech_sync.log"
        if log_dir_raw
        else (resolved_data_dir / "logs" / "apotech_sync.log")
    )

    firebase_key = _resolve_firebase_key_path(
        raw_value=get_str("FIREBASE_KEY_PATH", "KAPSUL_FIREBASE_KEY_PATH"),
        data_dir=resolved_data_dir,
        app_dir=resolved_app_dir,
        environ=environ,
    )

    return AppConfig(
        server_name=server_name,
        database_name=database_name,
        pharmacie_uid=pharmacie_uid,
        pos_adapter=pos_adapter,
        auth_mode=auth_mode,
        sql_username=sql_username,
        sql_password_env=get_str("SQL_PASSWORD_ENV", "KAPSUL_SQL_PASSWORD_ENV", "APOTECH_SQL_PASSWORD"),
        sql_password_dpapi=str(raw.get("SQL_PASSWORD_DPAPI", "") or "").strip(),
        sql_password_keyring_service=get_str("SQL_PASSWORD_KEYRING_SERVICE", "KAPSUL_KEYRING_SERVICE", ""),
        odbc_driver=get_str("ODBC_DRIVER", "KAPSUL_ODBC_DRIVER", ""),
        sql_login_timeout=_parse_int(raw.get("SQL_LOGIN_TIMEOUT"), 5, minimum=1, maximum=120),
        sql_query_timeout=_parse_int(raw.get("SQL_QUERY_TIMEOUT"), 15, minimum=1, maximum=300),
        sql_read_uncommitted=_parse_bool(raw.get("SQL_READ_UNCOMMITTED"), True),
        firebase_auth_mode=firebase_auth_mode,
        firebase_project_id=get_str(
            "FIREBASE_PROJECT_ID", "KAPSUL_FIREBASE_PROJECT_ID", DEFAULT_FIREBASE_PROJECT_ID
        ),
        firebase_web_api_key=get_str(
            "FIREBASE_WEB_API_KEY", "KAPSUL_FIREBASE_WEB_API_KEY", DEFAULT_FIREBASE_WEB_API_KEY
        ),
        functions_base_url=get_str(
            "FUNCTIONS_BASE_URL", "KAPSUL_FUNCTIONS_BASE_URL", DEFAULT_FUNCTIONS_BASE_URL
        ),
        connector_secret_env=get_str(
            "CONNECTOR_SECRET_ENV", "KAPSUL_CONNECTOR_SECRET_ENV", "APOTECH_CONNECTOR_SECRET"
        ),
        connector_secret_dpapi=str(raw.get("CONNECTOR_SECRET_DPAPI", "") or "").strip(),
        publish_catalog_snapshot=_parse_bool(raw.get("PUBLISH_CATALOG_SNAPSHOT"), True),
        firebase_key_path=firebase_key,
        firebase_storage_bucket=get_str(
            "FIREBASE_STORAGE_BUCKET", "KAPSUL_FIREBASE_STORAGE_BUCKET", "forum-fd15c.appspot.com"
        ),
        product_doc_id_mode=product_doc_id_mode,
        orders_enabled=orders_enabled,
        orders_filter_pending_in_query=_parse_bool(raw.get("ORDERS_FILTER_PENDING_IN_QUERY"), True),
        verify_sql_price_on_order=_parse_bool(raw.get("VERIFY_SQL_PRICE_ON_ORDER"), True),
        enforce_stock_on_order=_parse_bool(raw.get("ENFORCE_STOCK_ON_ORDER"), True),
        catalogue_interval_seconds=_parse_int(raw.get("CATALOGUE_INTERVAL_SECONDS"), 3600, minimum=60),
        stock_interval_seconds=_parse_int(raw.get("STOCK_INTERVAL_SECONDS"), 300, minimum=15),
        heartbeat_interval_seconds=_parse_int(raw.get("HEARTBEAT_INTERVAL_SECONDS"), 60, minimum=15),
        full_reconcile_interval_seconds=_parse_int(
            raw.get("FULL_RECONCILE_INTERVAL_SECONDS"), 86400, minimum=300
        ),
        firestore_batch_size=_parse_int(raw.get("FIRESTORE_BATCH_SIZE"), 400, minimum=1, maximum=450),
        log_level=get_str("LOG_LEVEL", "KAPSUL_LOG_LEVEL", "INFO").upper(),
        log_max_bytes=_parse_int(raw.get("LOG_MAX_BYTES"), 10 * 1024 * 1024, minimum=1024 * 100),
        log_backup_count=_parse_int(raw.get("LOG_BACKUP_COUNT"), 5, minimum=1, maximum=30),
        data_dir=resolved_data_dir,
        config_file=cfg_file,
        log_file=log_file_path,
        state_file=resolved_data_dir / "apotech_sync_state.json",
    )


def interactive_configure(config_file: Path) -> Path:
    """Assistant CLI explicite (--configure) pour initialiser apotech_config.json."""
    existing: dict[str, Any] = {}
    if config_file.exists():
        try:
            existing = json.loads(config_file.read_text(encoding="utf-8"))
        except json.JSONDecodeError:
            existing = {}

    print("=" * 60)
    print("ASSISTANT DE CONFIGURATION - SERVICE APOTECH SYNC")
    print(f"Fichier cible : {config_file}")
    print("=" * 60)

    def ask(prompt: str, default: str = "") -> str:
        suffix = f" [{default}]" if default else ""
        val = input(f"{prompt}{suffix} : ").strip()
        return val if val else default

    server_name = ask(r"Serveur / Instance SQL Server (ex: SERV-XPERT\SQLXPERT2014)", existing.get("SERVER_NAME", ""))
    database_name = ask("Nom exact de la base XpertPharm", existing.get("DATABASE_NAME", ""))
    pharmacie_uid = ask("OwnerId Firestore de la pharmacie", existing.get("PHARMACIE_UID", ""))
    auth_mode = ask("Mode d'authentification SQL (windows ou sql)", existing.get("AUTH_MODE", "windows")).lower()
    if auth_mode not in VALID_AUTH_MODES:
        raise ConfigError(f"Mode d'authentification invalide : {auth_mode}")

    sql_username = existing.get("SQL_USERNAME", "")
    sql_password_dpapi = existing.get("SQL_PASSWORD_DPAPI", "")
    if auth_mode == "sql":
        sql_username = ask("Utilisateur SQL dédié (moindres privilèges, jamais 'sa')", sql_username)
        if sql_username.lower() == "sa":
            print("[ATTENTION] L'utilisation du compte 'sa' est fortement déconseillée en officine.")
        if sys.platform == "win32":
            store_dpapi = ask("Stocker le mot de passe SQL chiffré DPAPI sur cette machine ? (o/n)", "o").lower()
            if store_dpapi in ("o", "oui", "y", "yes"):
                pwd = getpass.getpass("Mot de passe SQL (saisie masquée) : ")
                if pwd:
                    sql_password_dpapi = dpapi_encrypt(pwd, machine_scope=True)

    orders_str = ask("Activer l'injection temps réel des commandes borne ? (o/n)", "o").lower()
    orders_enabled = orders_str in ("o", "oui", "y", "yes", "true", "1")
    doc_id_mode = ask("Mode d'ID produits Firestore (scoped recommandé / legacy)", existing.get("PRODUCT_DOC_ID_MODE", "scoped")).lower()

    payload = {
        **existing,
        "SERVER_NAME": server_name,
        "DATABASE_NAME": database_name,
        "PHARMACIE_UID": pharmacie_uid,
        "AUTH_MODE": auth_mode,
        "SQL_USERNAME": sql_username if auth_mode == "sql" else "",
        "SQL_PASSWORD_ENV": existing.get("SQL_PASSWORD_ENV", "APOTECH_SQL_PASSWORD"),
        "SQL_PASSWORD_DPAPI": sql_password_dpapi if auth_mode == "sql" else "",
        "ODBC_DRIVER": existing.get("ODBC_DRIVER", ""),
        "ORDERS_ENABLED": orders_enabled,
        "PRODUCT_DOC_ID_MODE": doc_id_mode if doc_id_mode in VALID_PRODUCT_DOC_ID_MODES else "scoped",
    }
    payload.pop("SQL_PASSWORD", None)

    config_file.parent.mkdir(parents=True, exist_ok=True)
    config_file.write_text(json.dumps(payload, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
    print(f"[OK] Configuration sauvegardée dans {config_file}")
    return config_file


def store_dpapi_sql_password(config_file: Path) -> None:
    """Chiffre un mot de passe SQL via DPAPI Windows et le sauvegarde dans apotech_config.json."""
    if not config_file.exists():
        raise ConfigError(f"Fichier de configuration introuvable : {config_file}. Lancez --configure d'abord.")
    data = json.loads(config_file.read_text(encoding="utf-8"))
    pwd = getpass.getpass("Nouveau mot de passe SQL (saisie masquée) : ")
    if not pwd:
        raise ConfigError("Mot de passe vide : opération annulée.")
    data["SQL_PASSWORD_DPAPI"] = dpapi_encrypt(pwd, machine_scope=True)
    data.pop("SQL_PASSWORD", None)
    config_file.write_text(json.dumps(data, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
    print(f"[OK] Mot de passe SQL chiffré (DPAPI machine) enregistré dans {config_file}")


def store_dpapi_connector_secret(config_file: Path) -> None:
    """Chiffre le secret connecteur cloisonné (émis par Apotech Manager) via DPAPI Windows."""
    if not config_file.exists():
        raise ConfigError(f"Fichier de configuration introuvable : {config_file}. Lancez --configure d'abord.")
    data = json.loads(config_file.read_text(encoding="utf-8"))
    secret = getpass.getpass("Secret connecteur officine (généré dans Apotech Manager) : ").strip()
    if not secret:
        raise ConfigError("Secret vide : opération annulée.")
    data["CONNECTOR_SECRET_DPAPI"] = dpapi_encrypt(secret, machine_scope=True)
    data["FIREBASE_AUTH_MODE"] = "scoped_token"
    data.pop("CONNECTOR_SECRET", None)
    config_file.write_text(json.dumps(data, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
    print(f"[OK] Secret connecteur chiffré (DPAPI machine) enregistré dans {config_file}")
