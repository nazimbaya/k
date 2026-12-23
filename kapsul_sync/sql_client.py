"""Accès SQL Server (XpertPharm 5), compatibilité ODBC multi-driver et coordination de santé."""

from __future__ import annotations

import datetime
import getpass
import logging
import os
import random
import re
import threading
import time
from contextlib import contextmanager
from dataclasses import dataclass
from typing import Any, Callable, Iterator, Optional, Sequence

from .config import AppConfig
from .security import escape_odbc_value, redact_secrets

LOGGER = logging.getLogger("kapsul.sql")

# Ordre de priorité des drivers ODBC Microsoft du plus moderne au driver legacy Windows
ODBC_DRIVER_PRIORITY: tuple[str, ...] = (
    "ODBC Driver 18 for SQL Server",
    "ODBC Driver 17 for SQL Server",
    "ODBC Driver 13 for SQL Server",
    "SQL Server Native Client 11.0",
    "SQL Server",
)

# Catégories parapharmacie synchronisées (correspondant à STK_PRODUITS.TYPE_PRODUIT)
PRODUCT_CATEGORY_MAP: dict[str, str] = {
    "2": "Parapharmacie",
    "3": "Compléments Alimentaires",
    "4": "Dispositifs Médicaux",
    "5": "Pédiatrie",
    "6": "Hygiène & Entretien",
    "7": "Puériculture",
}

_VALID_PRODUCT_TYPES_SQL = "('2', '3', '4', '5', '6', '7')"

_SQL_SELECT_CATALOGUE = f"""
SELECT
    CODE_PRODUIT,
    DESIGNATION_PRODUIT,
    CODE_BARRE,
    TYPE_PRODUIT
FROM STK_PRODUITS
WHERE ACTIF = 1
  AND LTRIM(RTRIM(TYPE_PRODUIT)) IN {_VALID_PRODUCT_TYPES_SQL}
"""

_SQL_SELECT_STOCKS = f"""
SELECT
    p.CODE_PRODUIT,
    ISNULL(
        NULLIF(MAX(s.PRIX_VENTE), 0),
        ISNULL(
            NULLIF(MAX(s.PPA), 0),
            ISNULL(
                NULLIF(MAX(p.PRIX_VENTE_TTC), 0),
                ISNULL(
                    NULLIF(MAX(p.PRIX_VENTE_HT), 0),
                    ISNULL(NULLIF(MAX(p.PPA), 0), 0)
                )
            )
        )
    ) AS PRIX_FINAL,
    ISNULL(SUM(s.QUANTITE), 0) AS STOCK
FROM STK_PRODUITS p
LEFT JOIN STK_STOCK s ON p.CODE_PRODUIT = s.CODE_PRODUIT
WHERE p.ACTIF = 1
  AND LTRIM(RTRIM(p.TYPE_PRODUIT)) IN {_VALID_PRODUCT_TYPES_SQL}
GROUP BY p.CODE_PRODUIT
"""

_SQL_CHECK_SALE_EXISTS = "SELECT 1 FROM VTE_VENTE WHERE CODE_VENTE = ?"

_SQL_INSERT_VTE_VENTE = """
INSERT INTO VTE_VENTE (
    CODE_VENTE, NUM_VENTE, DATE_VENTE, CODE_TIERS, TYPE_VENTE, CODE_MODE,
    TOTAL_HT, TOTAL_TTC, TOTAL_TVA, TOTAL_PPA, TOTAL_SHP, TOTAL_REMISE,
    TOTAL_RTA, TOTAL_RECU, TOTAL_ARCHIVE, REMISE_GLOBALE, APPLIQUER_TVA,
    AUTO_CREATE, TYPE_VALIDATION, SENS_DOC, TYPE_PRIX_VENTE, MT_TIMBRE,
    TAUX_REMISE, ETAT_VENTE, STATUS_DOC, CREATED_APP, TYPE_CREATE_INSTANCE,
    ID_CAISSE, CREATED_BY
) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
"""

_SQL_INSERT_VTE_VENTE_DETAIL = """
INSERT INTO VTE_VENTE_DETAIL (
    CODE_DETAIL, ORDER_ROW, CODE_VENTE, CODE_PRODUIT, QUANTITE, QTE_LIVREE,
    PRIX_VTE_HT, MT_HT, TAUX_REMISE, MT_REMISE, REMISE, REMISE_GLOBALE,
    TAUX_TVA, MT_TVA, PRIX_VTE_TTC, MT_TTC, RTA, COUT_ACHAT, MT_ACHAT, QTE_BONUS
) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
"""


@dataclass(frozen=True)
class CatalogueRow:
    code_produit: str
    designation: str
    code_barre: str
    category: str


@dataclass(frozen=True)
class StockRow:
    code_produit: str
    price: float
    stock: float


@dataclass(frozen=True)
class OrderLineInput:
    code_detail: str
    order_row: int
    code_produit: str
    quantity: float
    prix_ttc: float
    taux_tva: float


@dataclass(frozen=True)
class SqlErrorDiagnosis:
    category: str
    is_transient: bool
    summary: str
    remediation: str


def get_current_os_user() -> str:
    """Retourne l'utilisateur Windows (DOMAINE\\Utilisateur) ou POSIX actif."""
    domain = os.environ.get("USERDOMAIN", "").strip()
    user = os.environ.get("USERNAME", "").strip()
    if domain and user:
        return f"{domain}\\{user}"
    try:
        return getpass.getuser()
    except Exception:
        return user or "inconnu"


def map_product_category(type_produit: Any) -> Optional[str]:
    if type_produit is None:
        return None
    return PRODUCT_CATEGORY_MAP.get(str(type_produit).strip())


def select_odbc_driver(
    available_drivers: Sequence[str],
    preferred_driver: str = "",
) -> str:
    """Sélectionne le meilleur driver ODBC disponible (ou le driver explicitement demandé)."""
    if preferred_driver:
        if preferred_driver in available_drivers:
            return preferred_driver
        raise RuntimeError(
            f"Driver ODBC configuré introuvable : '{preferred_driver}'. "
            f"Drivers disponibles : {list(available_drivers)}"
        )

    for candidate in ODBC_DRIVER_PRIORITY:
        if candidate in available_drivers:
            return candidate

    # Dernier recours : tout driver contenant 'SQL Server'
    for drv in available_drivers:
        if "sql server" in drv.lower():
            return drv

    raise RuntimeError(
        "Aucun driver ODBC SQL Server installé sur cette machine. "
        f"Drivers détectés : {list(available_drivers)}. "
        "Installez 'ODBC Driver 17 for SQL Server' (recommandé) ou activez le driver Windows 'SQL Server'."
    )


def _is_legacy_sql_server_driver(driver_name: str) -> bool:
    return driver_name.strip().lower() == "sql server"


def _is_odbc_driver_18(driver_name: str) -> bool:
    return "odbc driver 18" in driver_name.strip().lower()


def build_connection_string(
    config: AppConfig,
    driver_name: str,
    password: Optional[str] = None,
    read_only: bool = False,
) -> str:
    """Construit une chaîne ODBC compatible avec le driver sélectionné.

    Règles de compatibilité critiques :
    - Driver legacy ``SQL Server`` (SQLSRV32.DLL) : N'accepte NI ``TrustServerCertificate``,
      NI ``Encrypt=yes`` moderne, NI ``ApplicationIntent``. Les inclure déclenche
      ``[01S00] Attribut de chaîne de connexion non valide (0)``.
    - ``ODBC Driver 18 for SQL Server`` : active ``Encrypt=yes`` par défaut ; on ajoute
      ``Encrypt=yes;TrustServerCertificate=yes`` pour les certificats auto-signés SQL 2014.
    - ``ODBC Driver 17/13`` et ``SQL Server Native Client 11.0`` : supportent
      ``TrustServerCertificate=yes`` et ``ApplicationIntent=ReadOnly``.
    """
    parts: list[str] = [
        f"DRIVER={{{driver_name}}}",
        f"SERVER={escape_odbc_value(config.server_name)}",
        f"DATABASE={escape_odbc_value(config.database_name)}",
    ]

    if config.auth_mode == "windows":
        parts.append("Trusted_Connection=yes")
    elif config.auth_mode == "sql":
        if not config.sql_username:
            raise ValueError("SQL_USERNAME requis pour AUTH_MODE='sql'.")
        if password is None or password == "":
            raise ValueError("Mot de passe SQL requis pour AUTH_MODE='sql'.")
        parts.append(f"UID={escape_odbc_value(config.sql_username)}")
        parts.append(f"PWD={escape_odbc_value(password, force_braces=True)}")
    else:
        raise ValueError(f"AUTH_MODE inconnu : {config.auth_mode!r}")

    if not _is_legacy_sql_server_driver(driver_name):
        if _is_odbc_driver_18(driver_name):
            parts.append("Encrypt=yes")
            parts.append("TrustServerCertificate=yes")
        else:
            parts.append("TrustServerCertificate=yes")

        if read_only:
            parts.append("ApplicationIntent=ReadOnly")

    return ";".join(parts) + ";"


def classify_sql_error(exc: Exception, auth_mode: str = "windows") -> SqlErrorDiagnosis:
    """Analyse une exception pyodbc/SQL Server et produit un diagnostic actionnable."""
    raw = redact_secrets(str(exc))
    low = raw.lower()

    if "(18456)" in raw or "18456" in raw or "ouverture de session" in low or "login failed" in low:
        current_user = get_current_os_user()
        if auth_mode == "windows":
            remediation = (
                f"Le compte Windows actif ('{current_user}') n'est pas autorisé dans SQL Server. "
                "Configurez le service NSSM sous un compte Windows autorisé en lecture sur la base XpertPharm, "
                "OU passez AUTH_MODE='sql' avec un compte SQL dédié à privilèges minimaux (jamais 'sa')."
            )
        else:
            remediation = (
                "Vérifiez SQL_USERNAME, le mot de passe SQL (env/DPAPI) et que le mode mixte "
                "SQL Server Authentication est actif sur l'instance."
            )
        return SqlErrorDiagnosis(
            category="AUTH_18456",
            is_transient=False,
            summary=f"Authentification SQL Server refusée (erreur 18456) : {raw}",
            remediation=remediation,
        )

    if "(4060)" in raw or "cannot open database" in low or "impossible d'ouvrir la base" in low:
        return SqlErrorDiagnosis(
            category="DATABASE_4060",
            is_transient=False,
            summary=f"Base de données introuvable ou inaccessible (erreur 4060) : {raw}",
            remediation=(
                "Vérifiez DATABASE_NAME dans kapsul_config.json et que l'utilisateur SQL "
                "dispose d'un mappage sur cette base."
            ),
        )

    if "(229)" in raw or "(230)" in raw or "permission was denied" in low or "autorisation" in low:
        return SqlErrorDiagnosis(
            category="PERMISSION_229",
            is_transient=False,
            summary=f"Permissions SQL insuffisantes (erreur 229/230) : {raw}",
            remediation=(
                "Accordez uniquement SELECT sur STK_PRODUITS et STK_STOCK (et INSERT sur "
                "VTE_VENTE/VTE_VENTE_DETAIL si ORDERS_ENABLED=true, sinon passez ORDERS_ENABLED=false)."
            ),
        )

    if "01s00" in low or "im002" in low or "attribut de cha" in low or "invalid connection string" in low:
        return SqlErrorDiagnosis(
            category="ODBC_DRIVER",
            is_transient=False,
            summary=f"Erreur driver/attribut ODBC : {raw}",
            remediation=(
                "Vérifiez ODBC_DRIVER dans kapsul_config.json ou installez Microsoft ODBC Driver 17 for SQL Server."
            ),
        )

    network_markers = (
        "08001",
        "08s01",
        "hyt00",
        "10061",
        "named pipes",
        "tcp provider",
        "timeout",
        "délai d'attente",
        "server does not exist",
        "serveur sql n'existe pas",
        "communication link failure",
    )
    if any(m in low for m in network_markers):
        return SqlErrorDiagnosis(
            category="NETWORK_OR_INSTANCE",
            is_transient=True,
            summary=f"Serveur ou instance SQL injoignable : {raw}",
            remediation=(
                "Vérifiez que le service SQL Server et SQL Server Browser sont démarrés, "
                "que SERVER_NAME correspond exactement à l'instance (ex: SERVEUR\\INSTANCE) "
                "et que TCP/IP ou Named Pipes est activé."
            ),
        )

    # Erreur SQL générique : on regarde si c'est un deadlock (1205) ou lock timeout (1222) -> transitoire
    if re.search(r"\((1205|1222|40197|40501|40613)\)", raw):
        return SqlErrorDiagnosis(
            category="SQL_TRANSIENT_LOCK",
            is_transient=True,
            summary=f"Contention/verrou temporaire SQL Server : {raw}",
            remediation="Nouvelle tentative automatique avec backoff.",
        )

    return SqlErrorDiagnosis(
        category="SQL_UNKNOWN",
        is_transient=True,
        summary=f"Erreur SQL : {raw}",
        remediation="Consultez kapsul_service.log pour le détail complet.",
    )


class SqlHealthCoordinator:
    """Coordonne l'état de disponibilité SQL entre tous les threads avec backoff exponentiel + jitter.

    Évite que [CATALOGUE], [WORKER] et [TEMPS REEL] ne lancent chacun leur propre rafale
    de tentatives parallèles quand SQL Server est arrêté ou inaccessible.
    """

    def __init__(
        self,
        probe_fn: Callable[[], None],
        base_delay: float = 5.0,
        max_delay: float = 300.0,
        jitter_ratio: float = 0.2,
        clock: Callable[[], float] = time.monotonic,
        rand: Callable[[float, float], float] = random.uniform,
    ) -> None:
        self._probe_fn = probe_fn
        self._base_delay = base_delay
        self._max_delay = max_delay
        self._jitter_ratio = jitter_ratio
        self._clock = clock
        self._rand = rand

        self._lock = threading.Lock()
        self._healthy: bool = False
        self._ever_checked: bool = False
        self._consecutive_failures: int = 0
        self._next_probe_at: float = 0.0
        self._last_error: Optional[str] = None

    @property
    def is_healthy(self) -> bool:
        with self._lock:
            return self._healthy

    @property
    def consecutive_failures(self) -> int:
        with self._lock:
            return self._consecutive_failures

    @property
    def last_error(self) -> Optional[str]:
        with self._lock:
            return self._last_error

    def next_retry_in(self) -> float:
        with self._lock:
            return max(0.0, self._next_probe_at - self._clock())

    def _compute_backoff(self, failures: int) -> float:
        exp = min(self._max_delay, self._base_delay * (2 ** max(0, failures - 1)))
        jitter = exp * self._jitter_ratio
        return max(1.0, exp + self._rand(-jitter, jitter))

    def report_success(self) -> None:
        with self._lock:
            was_unhealthy = self._ever_checked and not self._healthy
            self._healthy = True
            self._ever_checked = True
            self._consecutive_failures = 0
            self._next_probe_at = 0.0
            self._last_error = None
        if was_unhealthy:
            LOGGER.info("[SQL] Connectivité SQL Server rétablie.")

    def report_failure(self, exc: Exception, auth_mode: str = "windows") -> SqlErrorDiagnosis:
        diag = classify_sql_error(exc, auth_mode=auth_mode)
        with self._lock:
            self._healthy = False
            self._ever_checked = True
            self._consecutive_failures += 1
            delay = self._compute_backoff(self._consecutive_failures)
            self._next_probe_at = self._clock() + delay
            self._last_error = diag.summary
            failures = self._consecutive_failures
        LOGGER.warning(
            "[SQL] Indisponible (%s, échec #%d) - prochaine sonde dans %.1fs. %s",
            diag.category,
            failures,
            delay,
            diag.remediation,
        )
        return diag

    def ensure_available(self, auth_mode: str = "windows") -> bool:
        """Garantit qu'une seule sonde SQL est exécutée à la fois lors d'une panne ou au démarrage.

        Retourne ``True`` si SQL est disponible, ``False`` si SQL est en backoff ou indisponible.
        """
        with self._lock:
            if self._healthy:
                return True
            now = self._clock()
            if self._ever_checked and now < self._next_probe_at:
                return False

            # Exécute la sonde sous verrou afin qu'un seul thread interroge SQL Server
            try:
                self._probe_fn()
            except Exception as exc:
                self._healthy = False
                self._ever_checked = True
                self._consecutive_failures += 1
                delay = self._compute_backoff(self._consecutive_failures)
                self._next_probe_at = self._clock() + delay
                diag = classify_sql_error(exc, auth_mode=auth_mode)
                self._last_error = diag.summary
                LOGGER.warning(
                    "[SQL] Sonde de disponibilité échouée (%s, échec #%d) - nouvel essai dans %.1fs. %s",
                    diag.category,
                    self._consecutive_failures,
                    delay,
                    diag.remediation,
                )
                return False

            self._healthy = True
            self._ever_checked = True
            self._consecutive_failures = 0
            self._next_probe_at = 0.0
            self._last_error = None
            LOGGER.info("[SQL] Sonde de disponibilité SQL Server réussie.")
            return True


def _import_pyodbc() -> Any:
    import pyodbc  # type: ignore[import-not-found]

    return pyodbc


class SqlRepository:
    """Repository SQL Server orienté sécurité caisse : connexions courtes, paramétrées et fermées via ``with``."""

    def __init__(
        self,
        config: AppConfig,
        connector: Optional[Callable[..., Any]] = None,
        drivers_provider: Optional[Callable[[], Sequence[str]]] = None,
    ) -> None:
        self._config = config
        self._connector = connector
        self._drivers_provider = drivers_provider
        self._driver_name: Optional[str] = None
        self._driver_lock = threading.Lock()

    def list_available_drivers(self) -> list[str]:
        if self._drivers_provider is not None:
            return list(self._drivers_provider())
        return list(_import_pyodbc().drivers())

    def get_driver_name(self) -> str:
        with self._driver_lock:
            if self._driver_name is None:
                available = self.list_available_drivers()
                self._driver_name = select_odbc_driver(available, self._config.odbc_driver)
                LOGGER.info(
                    "[SQL] Driver ODBC retenu : '%s' (Serveur: '%s', Auth: '%s')",
                    self._driver_name,
                    self._config.server_name,
                    self._config.auth_mode,
                )
                if self._config.auth_mode == "sql" and self._config.sql_username.lower() == "sa":
                    LOGGER.warning(
                        "[SQL] ATTENTION SECURITE : le compte 'sa' ne doit pas être utilisé en production. "
                        "Créez un compte SQL dédié à privilèges minimaux."
                    )
            return self._driver_name

    def _open_raw_connection(self, read_only: bool, autocommit: bool) -> Any:
        driver = self.get_driver_name()
        password = self._config.resolve_sql_password()
        conn_str = build_connection_string(
            config=self._config,
            driver_name=driver,
            password=password,
            read_only=read_only,
        )
        connect_fn = self._connector if self._connector is not None else _import_pyodbc().connect
        conn = connect_fn(conn_str, timeout=self._config.sql_login_timeout, autocommit=autocommit)
        try:
            conn.timeout = self._config.sql_query_timeout
        except Exception:
            pass
        return conn

    @contextmanager
    def read_only_cursor(self) -> Iterator[Any]:
        """Ouvre une connexion courte en lecture (autocommit=True) et ferme curseur + connexion."""
        conn = self._open_raw_connection(read_only=True, autocommit=True)
        cursor = conn.cursor()
        try:
            if self._config.sql_read_uncommitted:
                cursor.execute("SET TRANSACTION ISOLATION LEVEL READ UNCOMMITTED")
            yield cursor
        finally:
            try:
                cursor.close()
            finally:
                conn.close()

    @contextmanager
    def transaction_cursor(self) -> Iterator[tuple[Any, Any]]:
        """Ouvre une transaction explicite (autocommit=False) avec commit/rollback garanti."""
        conn = self._open_raw_connection(read_only=False, autocommit=False)
        cursor = conn.cursor()
        try:
            yield conn, cursor
            conn.commit()
        except Exception:
            try:
                conn.rollback()
            except Exception:
                pass
            raise
        finally:
            try:
                cursor.close()
            finally:
                conn.close()

    def probe_connectivity(self) -> None:
        """Teste rapidement la connectivité SQL sans lire ni modifier les tables métier."""
        with self.read_only_cursor() as cursor:
            cursor.execute("SELECT 1")
            cursor.fetchone()

    def probe_table_read(self, table_name: str, column_name: str) -> None:
        """Vérifie le droit SELECT sur une table autorisée (liste blanche stricte)."""
        allowed = {
            ("STK_PRODUITS", "CODE_PRODUIT"),
            ("STK_STOCK", "CODE_PRODUIT"),
            ("VTE_VENTE", "CODE_VENTE"),
        }
        if (table_name, column_name) not in allowed:
            raise ValueError(f"Table/colonne non autorisée pour la sonde : {table_name}.{column_name}")
        with self.read_only_cursor() as cursor:
            cursor.execute(f"SELECT TOP 1 {column_name} FROM {table_name}")
            cursor.fetchone()

    def fetch_catalogue_products(self) -> list[CatalogueRow]:
        """Lit les produits actifs du catalogue et ferme immédiatement la connexion SQL."""
        with self.read_only_cursor() as cursor:
            cursor.execute(_SQL_SELECT_CATALOGUE)
            raw_rows = cursor.fetchall()

        rows: list[CatalogueRow] = []
        for row in raw_rows:
            cat = map_product_category(row.TYPE_PRODUIT)
            if not cat:
                continue
            ref_code = str(row.CODE_PRODUIT).strip() if row.CODE_PRODUIT is not None else ""
            if not ref_code:
                continue
            raw_barcode = str(row.CODE_BARRE).strip() if row.CODE_BARRE is not None else ""
            if raw_barcode.upper() == "NULL":
                raw_barcode = ""
            designation = (
                str(row.DESIGNATION_PRODUIT).strip()
                if row.DESIGNATION_PRODUIT is not None and str(row.DESIGNATION_PRODUIT).strip()
                else f"Produit {ref_code}"
            )
            rows.append(
                CatalogueRow(
                    code_produit=ref_code,
                    designation=designation,
                    code_barre=raw_barcode,
                    category=cat,
                )
            )
        return rows

    def fetch_stock_prices(self) -> list[StockRow]:
        """Lit les stocks et prix actuels et ferme immédiatement la connexion SQL."""
        with self.read_only_cursor() as cursor:
            cursor.execute(_SQL_SELECT_STOCKS)
            raw_rows = cursor.fetchall()

        rows: list[StockRow] = []
        for row in raw_rows:
            ref_code = str(row.CODE_PRODUIT).strip() if row.CODE_PRODUIT is not None else ""
            if not ref_code:
                continue
            stock = float(row.STOCK) if row.STOCK is not None else 0.0
            price = float(row.PRIX_FINAL) if row.PRIX_FINAL is not None else 0.0
            rows.append(StockRow(code_produit=ref_code, price=price, stock=stock))
        return rows

    def fetch_products_pricing_and_stock(self, code_produits: Sequence[str]) -> dict[str, StockRow]:
        """Lit le prix et le stock officiels dans XpertPharm pour une liste de CODE_PRODUIT (requête paramétrée)."""
        unique_codes = list(dict.fromkeys(c.strip() for c in code_produits if c and c.strip()))
        if not unique_codes:
            return {}

        result: dict[str, StockRow] = {}
        chunk_size = 100
        with self.read_only_cursor() as cursor:
            for start in range(0, len(unique_codes), chunk_size):
                chunk = unique_codes[start : start + chunk_size]
                placeholders = ", ".join("?" for _ in chunk)
                sql = f"""
SELECT
    p.CODE_PRODUIT,
    ISNULL(
        NULLIF(MAX(s.PRIX_VENTE), 0),
        ISNULL(
            NULLIF(MAX(s.PPA), 0),
            ISNULL(
                NULLIF(MAX(p.PRIX_VENTE_TTC), 0),
                ISNULL(
                    NULLIF(MAX(p.PRIX_VENTE_HT), 0),
                    ISNULL(NULLIF(MAX(p.PPA), 0), 0)
                )
            )
        )
    ) AS PRIX_FINAL,
    ISNULL(SUM(s.QUANTITE), 0) AS STOCK
FROM STK_PRODUITS p
LEFT JOIN STK_STOCK s ON p.CODE_PRODUIT = s.CODE_PRODUIT
WHERE p.ACTIF = 1
  AND LTRIM(RTRIM(p.CODE_PRODUIT)) IN ({placeholders})
GROUP BY p.CODE_PRODUIT
"""
                cursor.execute(sql, tuple(chunk))
                for row in cursor.fetchall():
                    ref_code = str(row.CODE_PRODUIT).strip() if row.CODE_PRODUIT is not None else ""
                    if not ref_code:
                        continue
                    stock = float(row.STOCK) if row.STOCK is not None else 0.0
                    price = float(row.PRIX_FINAL) if row.PRIX_FINAL is not None else 0.0
                    result[ref_code] = StockRow(code_produit=ref_code, price=price, stock=stock)
        return result

    def sale_exists(self, code_vente: str) -> bool:
        """Vérifie si une vente existe déjà dans VTE_VENTE (lecture idempotente)."""
        with self.read_only_cursor() as cursor:
            cursor.execute(_SQL_CHECK_SALE_EXISTS, (code_vente,))
            return cursor.fetchone() is not None

    def insert_order_idempotent(
        self,
        code_vente: str,
        num_vente: str,
        date_vente: datetime.datetime,
        lines: Sequence[OrderLineInput],
    ) -> bool:
        """Injecte une commande dans VTE_VENTE + VTE_VENTE_DETAIL de façon idempotente.

        Retourne ``True`` si la vente a été insérée, ``False`` si ``code_vente`` existait déjà
        (reprise après crash / reconnexion sans doublon).
        """
        if not lines:
            raise ValueError("Aucune ligne valide à injecter.")

        total_ht = 0.0
        total_ttc = 0.0
        total_tva = 0.0
        detail_params: list[tuple[Any, ...]] = []

        for line in lines:
            prix_ht = line.prix_ttc / (1.0 + (line.taux_tva / 100.0))
            mt_ht = line.quantity * prix_ht
            mt_ttc = line.quantity * line.prix_ttc
            mt_tva = mt_ttc - mt_ht

            total_ht += mt_ht
            total_ttc += mt_ttc
            total_tva += mt_tva

            detail_params.append(
                (
                    line.code_detail,
                    line.order_row,
                    code_vente,
                    line.code_produit,
                    line.quantity,
                    line.quantity,
                    round(prix_ht, 4),
                    round(mt_ht, 4),
                    0,
                    0,
                    0,
                    0,
                    line.taux_tva,
                    round(mt_tva, 4),
                    round(line.prix_ttc, 4),
                    round(mt_ttc, 4),
                    0,
                    0,
                    0,
                    0,
                )
            )

        with self.transaction_cursor() as (_, cursor):
            cursor.execute(_SQL_CHECK_SALE_EXISTS, (code_vente,))
            if cursor.fetchone() is not None:
                LOGGER.info(
                    "[SQL] Vente %s déjà présente dans VTE_VENTE (idempotence) : insertion ignorée.",
                    code_vente,
                )
                return False

            cursor.execute(
                _SQL_INSERT_VTE_VENTE,
                (
                    code_vente,
                    num_vente,
                    date_vente,
                    "CLIENT_COMPTOIR",
                    "V",
                    "1",
                    round(total_ht, 4),
                    round(total_ttc, 4),
                    round(total_tva, 4),
                    round(total_ttc, 4),
                    0,
                    0,
                    0,
                    0,
                    0,
                    0,
                    1,
                    0,
                    0,
                    1,
                    1,
                    0,
                    0,
                    "A",
                    "41",
                    "KAPSUL_BORNE",
                    "KAP",
                    "CAISSE_BORNE",
                    "KAPSUL_SYSTEM",
                ),
            )
            for params in detail_params:
                cursor.execute(_SQL_INSERT_VTE_VENTE_DETAIL, params)

        return True
