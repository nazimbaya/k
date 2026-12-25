"""Adaptateur LGO officiel pour XpertPharm 5 (SQL Server local)."""

from __future__ import annotations

from ..sql_client import SqlRepository
from .base import PosAdapter


class XpertPharm5Adapter(SqlRepository, PosAdapter):
    """Implémentation XpertPharm 5 basée sur SqlRepository (moindres privilèges, READ UNCOMMITTED)."""

    adapter_name: str = "xpertpharm5"

    def required_tables(self, orders_enabled: bool) -> list[tuple[str, str]]:
        tables = [("STK_PRODUITS", "CODE_PRODUIT"), ("STK_STOCK", "CODE_PRODUIT")]
        if orders_enabled:
            tables.append(("VTE_VENTE", "CODE_VENTE"))
        return tables
