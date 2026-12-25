"""Adaptateur LGO simulateur basé sur SQLite (stdlib) pour tester tout Apotech sur Mac/Windows sans XpertPharm."""

from __future__ import annotations

import contextlib
import datetime
import logging
import sqlite3
import threading
from pathlib import Path
from typing import Any, Callable, Iterator, Optional, Sequence

from ..config import AppConfig
from ..sql_client import CatalogueRow, OrderLineInput, StockRow, map_product_category
from .base import PosAdapter

LOGGER = logging.getLogger("kapsul.simulator")

_SEED_PRODUCTS: tuple[tuple[str, str, str, str, float, float], ...] = (
    ("SIM1001", "Ecran Solaire Visage SPF50+ 50ml", "3337875546430", "2", 2600.0, 12.0),
    ("SIM1002", "Lait Apres-Soleil Apaisant Hydratant 200ml", "3337872413735", "2", 1950.0, 8.0),
    ("SIM1003", "Gel Nettoyant Purifiant Moussant 200ml", "3337872411991", "2", 1850.0, 15.0),
    ("SIM1004", "Creme Hydratante Visage Peau Sensible 40ml", "3337875588621", "2", 2200.0, 10.0),
    ("SIM1005", "Shampoing Anti-Chute Fortifiant 250ml", "3337871311292", "2", 2100.0, 6.0),
    ("SIM1006", "Vitamine D3 + Zinc Immunite 60 Gelules", "3401560000011", "3", 1450.0, 20.0),
    ("SIM1007", "Magnesium Marin + Vitamine B6 30 Comprimes", "3401560000028", "3", 1250.0, 14.0),
    ("SIM1008", "Serum Acide Hyaluronique (Test Rupture)", "3401560000035", "2", 3400.0, 0.0),
)


class SimulatedPosAdapter(PosAdapter):
    """Simule localement une base XpertPharm 5 (STK_PRODUITS, STK_STOCK, VTE_VENTE, VTE_VENTE_DETAIL) en SQLite."""

    adapter_name: str = "simulator"

    def __init__(
        self,
        config: AppConfig,
        connector: Optional[Callable[..., Any]] = None,
        drivers_provider: Optional[Callable[[], Sequence[str]]] = None,
    ) -> None:
        self._config = config
        self._lock = threading.Lock()
        self._db_path = Path(config.data_dir) / "xpertpharm_sim.db"
        self._db_path.parent.mkdir(parents=True, exist_ok=True)
        self._init_schema_and_seed()

    @property
    def db_path(self) -> Path:
        return self._db_path

    @contextlib.contextmanager
    def _connect(self) -> Iterator[sqlite3.Connection]:
        conn = sqlite3.connect(str(self._db_path), timeout=10.0)
        conn.row_factory = sqlite3.Row
        try:
            yield conn
            conn.commit()
        except Exception:
            conn.rollback()
            raise
        finally:
            conn.close()

    def _init_schema_and_seed(self) -> None:
        with self._lock, self._connect() as conn:
            conn.executescript(
                """
                CREATE TABLE IF NOT EXISTS STK_PRODUITS (
                    CODE_PRODUIT TEXT PRIMARY KEY,
                    DESIGNATION_PRODUIT TEXT NOT NULL,
                    CODE_BARRE TEXT,
                    TYPE_PRODUIT TEXT NOT NULL,
                    ACTIF INTEGER NOT NULL DEFAULT 1,
                    PRIX_VENTE_TTC REAL NOT NULL DEFAULT 0,
                    PRIX_VENTE_HT REAL NOT NULL DEFAULT 0,
                    PPA REAL NOT NULL DEFAULT 0
                );
                CREATE TABLE IF NOT EXISTS STK_STOCK (
                    ID INTEGER PRIMARY KEY AUTOINCREMENT,
                    CODE_PRODUIT TEXT NOT NULL,
                    PRIX_VENTE REAL NOT NULL DEFAULT 0,
                    PPA REAL NOT NULL DEFAULT 0,
                    QUANTITE REAL NOT NULL DEFAULT 0
                );
                CREATE TABLE IF NOT EXISTS VTE_VENTE (
                    CODE_VENTE TEXT PRIMARY KEY,
                    NUM_VENTE TEXT NOT NULL,
                    DATE_VENTE TEXT NOT NULL,
                    TOTAL_HT REAL NOT NULL,
                    TOTAL_TTC REAL NOT NULL,
                    TOTAL_TVA REAL NOT NULL,
                    ETAT_VENTE TEXT NOT NULL,
                    CREATED_APP TEXT NOT NULL
                );
                CREATE TABLE IF NOT EXISTS VTE_VENTE_DETAIL (
                    CODE_DETAIL TEXT PRIMARY KEY,
                    ORDER_ROW INTEGER NOT NULL,
                    CODE_VENTE TEXT NOT NULL,
                    CODE_PRODUIT TEXT NOT NULL,
                    QUANTITE REAL NOT NULL,
                    PRIX_VTE_TTC REAL NOT NULL,
                    MT_TTC REAL NOT NULL
                );
                """
            )
            count = conn.execute("SELECT COUNT(*) FROM STK_PRODUITS").fetchone()[0]
            if count == 0:
                for code, name, barcode, ptype, price, qty in _SEED_PRODUCTS:
                    conn.execute(
                        """
                        INSERT INTO STK_PRODUITS (
                            CODE_PRODUIT, DESIGNATION_PRODUIT, CODE_BARRE, TYPE_PRODUIT,
                            ACTIF, PRIX_VENTE_TTC, PRIX_VENTE_HT, PPA
                        ) VALUES (?, ?, ?, ?, 1, ?, ?, ?)
                        """,
                        (code, name, barcode, ptype, price, price, price),
                    )
                    conn.execute(
                        "INSERT INTO STK_STOCK (CODE_PRODUIT, PRIX_VENTE, PPA, QUANTITE) VALUES (?, ?, ?, ?)",
                        (code, price, price, qty),
                    )
                conn.commit()
                LOGGER.info(
                    "[SIMULATEUR] Base XpertPharm SQLite initialisée (%d produits) : %s",
                    len(_SEED_PRODUCTS),
                    self._db_path,
                )

    def list_available_drivers(self) -> list[str]:
        return [f"SQLite Simulator ({sqlite3.sqlite_version})"]

    def get_driver_name(self) -> str:
        return f"SQLite Simulator ({sqlite3.sqlite_version})"

    def probe_connectivity(self) -> None:
        with self._lock, self._connect() as conn:
            conn.execute("SELECT 1").fetchone()

    def required_tables(self, orders_enabled: bool) -> list[tuple[str, str]]:
        tables = [("STK_PRODUITS", "CODE_PRODUIT"), ("STK_STOCK", "CODE_PRODUIT")]
        if orders_enabled:
            tables.append(("VTE_VENTE", "CODE_VENTE"))
        return tables

    def probe_table_read(self, table_name: str, column_name: str) -> None:
        allowed = {
            ("STK_PRODUITS", "CODE_PRODUIT"),
            ("STK_STOCK", "CODE_PRODUIT"),
            ("VTE_VENTE", "CODE_VENTE"),
        }
        if (table_name, column_name) not in allowed:
            raise ValueError(f"Table non autorisée : {table_name}.{column_name}")
        with self._lock, self._connect() as conn:
            conn.execute(f"SELECT {column_name} FROM {table_name} LIMIT 1").fetchone()

    def fetch_catalogue_products(self) -> list[CatalogueRow]:
        with self._lock, self._connect() as conn:
            raw_rows = conn.execute(
                """
                SELECT CODE_PRODUIT, DESIGNATION_PRODUIT, CODE_BARRE, TYPE_PRODUIT
                FROM STK_PRODUITS
                WHERE ACTIF = 1 AND TRIM(TYPE_PRODUIT) IN ('2', '3', '4', '5', '6', '7')
                """
            ).fetchall()

        rows: list[CatalogueRow] = []
        for row in raw_rows:
            cat = map_product_category(row["TYPE_PRODUIT"])
            if not cat:
                continue
            rows.append(
                CatalogueRow(
                    code_produit=str(row["CODE_PRODUIT"]).strip(),
                    designation=str(row["DESIGNATION_PRODUIT"]).strip(),
                    code_barre=str(row["CODE_BARRE"] or "").strip(),
                    category=cat,
                )
            )
        return rows

    def fetch_stock_prices(self) -> list[StockRow]:
        with self._lock, self._connect() as conn:
            raw_rows = conn.execute(
                """
                SELECT
                    p.CODE_PRODUIT,
                    COALESCE(NULLIF(MAX(s.PRIX_VENTE), 0), NULLIF(MAX(p.PRIX_VENTE_TTC), 0), 0) AS PRIX_FINAL,
                    COALESCE(SUM(s.QUANTITE), 0) AS STOCK
                FROM STK_PRODUITS p
                LEFT JOIN STK_STOCK s ON p.CODE_PRODUIT = s.CODE_PRODUIT
                WHERE p.ACTIF = 1 AND TRIM(p.TYPE_PRODUIT) IN ('2', '3', '4', '5', '6', '7')
                GROUP BY p.CODE_PRODUIT
                """
            ).fetchall()

        return [
            StockRow(
                code_produit=str(r["CODE_PRODUIT"]).strip(),
                price=float(r["PRIX_FINAL"] or 0.0),
                stock=float(r["STOCK"] or 0.0),
            )
            for r in raw_rows
        ]

    def fetch_products_pricing_and_stock(self, code_produits: Sequence[str]) -> dict[str, StockRow]:
        unique_codes = list(dict.fromkeys(c.strip() for c in code_produits if c and c.strip()))
        if not unique_codes:
            return {}
        placeholders = ", ".join("?" for _ in unique_codes)
        with self._lock, self._connect() as conn:
            raw_rows = conn.execute(
                f"""
                SELECT
                    p.CODE_PRODUIT,
                    COALESCE(NULLIF(MAX(s.PRIX_VENTE), 0), NULLIF(MAX(p.PRIX_VENTE_TTC), 0), 0) AS PRIX_FINAL,
                    COALESCE(SUM(s.QUANTITE), 0) AS STOCK
                FROM STK_PRODUITS p
                LEFT JOIN STK_STOCK s ON p.CODE_PRODUIT = s.CODE_PRODUIT
                WHERE p.ACTIF = 1 AND p.CODE_PRODUIT IN ({placeholders})
                GROUP BY p.CODE_PRODUIT
                """,
                tuple(unique_codes),
            ).fetchall()

        return {
            str(r["CODE_PRODUIT"]).strip(): StockRow(
                code_produit=str(r["CODE_PRODUIT"]).strip(),
                price=float(r["PRIX_FINAL"] or 0.0),
                stock=float(r["STOCK"] or 0.0),
            )
            for r in raw_rows
        }

    def sale_exists(self, code_vente: str) -> bool:
        with self._lock, self._connect() as conn:
            return (
                conn.execute("SELECT 1 FROM VTE_VENTE WHERE CODE_VENTE = ?", (code_vente,)).fetchone()
                is not None
            )

    def insert_order_idempotent(
        self,
        code_vente: str,
        num_vente: str,
        date_vente: datetime.datetime,
        lines: Sequence[OrderLineInput],
    ) -> bool:
        if not lines:
            raise ValueError("Aucune ligne valide à injecter.")

        with self._lock, self._connect() as conn:
            if conn.execute("SELECT 1 FROM VTE_VENTE WHERE CODE_VENTE = ?", (code_vente,)).fetchone():
                return False

            total_ht = 0.0
            total_ttc = 0.0
            total_tva = 0.0
            for line in lines:
                prix_ht = line.prix_ttc / (1.0 + (line.taux_tva / 100.0))
                mt_ht = line.quantity * prix_ht
                mt_ttc = line.quantity * line.prix_ttc
                total_ht += mt_ht
                total_ttc += mt_ttc
                total_tva += mt_ttc - mt_ht

            conn.execute(
                """
                INSERT INTO VTE_VENTE (
                    CODE_VENTE, NUM_VENTE, DATE_VENTE, TOTAL_HT, TOTAL_TTC, TOTAL_TVA, ETAT_VENTE, CREATED_APP
                ) VALUES (?, ?, ?, ?, ?, ?, 'A', 'APOTECH_SYNC')
                """,
                (code_vente, num_vente, date_vente.isoformat(), round(total_ht, 4), round(total_ttc, 4), round(total_tva, 4)),
            )
            for line in lines:
                conn.execute(
                    """
                    INSERT INTO VTE_VENTE_DETAIL (
                        CODE_DETAIL, ORDER_ROW, CODE_VENTE, CODE_PRODUIT, QUANTITE, PRIX_VTE_TTC, MT_TTC
                    ) VALUES (?, ?, ?, ?, ?, ?, ?)
                    """,
                    (
                        line.code_detail,
                        line.order_row,
                        code_vente,
                        line.code_produit,
                        line.quantity,
                        round(line.prix_ttc, 4),
                        round(line.quantity * line.prix_ttc, 4),
                    ),
                )
                # Décrémente le stock simulé pour rendre le test encore plus réaliste !
                conn.execute(
                    "UPDATE STK_STOCK SET QUANTITE = MAX(0, QUANTITE - ?) WHERE CODE_PRODUIT = ?",
                    (line.quantity, line.code_produit),
                )
            conn.commit()
            LOGGER.info(
                "[SIMULATEUR XPERTPHARM] Vente en attente insérée : %s (%s) | Total=%.2f DA | %d ligne(s)",
                num_vente,
                code_vente,
                total_ttc,
                len(lines),
            )
            return True
