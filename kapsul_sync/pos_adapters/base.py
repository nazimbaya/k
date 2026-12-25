"""Contrat abstrait multi-LGO (Logiciel de Gestion d'Officine) pour Apotech Sync."""

from __future__ import annotations

import datetime
from abc import ABC, abstractmethod
from typing import Sequence

from ..sql_client import CatalogueRow, OrderLineInput, StockRow


class PosAdapter(ABC):
    """Interface commune à implémenter pour chaque logiciel de caisse officine supporté.

    Permet d'ajouter de nouveaux LGO (Chifa, PharmSoft, WinPharm, etc.) sans modifier
    la synchronisation Firestore, les règles métier ou l'écouteur temps réel.
    """

    adapter_name: str = "generic"

    @abstractmethod
    def list_available_drivers(self) -> list[str]:
        """Retourne la liste des drivers/connecteurs locaux détectés."""

    @abstractmethod
    def get_driver_name(self) -> str:
        """Retourne le nom du driver actif sélectionné."""

    @abstractmethod
    def probe_connectivity(self) -> None:
        """Vérifie rapidement l'accessibilité du LGO en lecture seule (lève une exception si KO)."""

    @abstractmethod
    def probe_table_read(self, table_name: str, column_name: str) -> None:
        """Vérifie le droit de lecture minimal sur une table requise."""

    def required_tables(self, orders_enabled: bool) -> list[tuple[str, str]]:
        """Retourne la liste (table, colonne) vérifiée par --check."""
        return []

    @abstractmethod
    def fetch_catalogue_products(self) -> list[CatalogueRow]:
        """Lit le catalogue actif (produits parapharmacie/OTC autorisés)."""

    @abstractmethod
    def fetch_stock_prices(self) -> list[StockRow]:
        """Lit les prix et stocks actuels."""

    @abstractmethod
    def fetch_products_pricing_and_stock(self, code_produits: Sequence[str]) -> dict[str, StockRow]:
        """Lit le prix officiel et le stock en caisse pour une liste de références (anti-fraude)."""

    @abstractmethod
    def sale_exists(self, code_vente: str) -> bool:
        """Vérifie si une vente borne existe déjà en caisse (idempotence)."""

    @abstractmethod
    def insert_order_idempotent(
        self,
        code_vente: str,
        num_vente: str,
        date_vente: datetime.datetime,
        lines: Sequence[OrderLineInput],
    ) -> bool:
        """Injecte une commande en vente en attente de manière transactionnelle et idempotente."""
