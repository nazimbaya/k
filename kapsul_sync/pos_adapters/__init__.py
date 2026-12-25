"""Registre et fabrique d'adaptateurs LGO (multi-logiciels d'officine)."""

from __future__ import annotations

from typing import Any, Callable, Optional, Sequence, Type

from ..config import AppConfig, ConfigError
from .base import PosAdapter
from .simulator import SimulatedPosAdapter
from .xpertpharm5 import XpertPharm5Adapter

POS_ADAPTER_REGISTRY: dict[str, Type[PosAdapter]] = {
    "xpertpharm5": XpertPharm5Adapter,
    "simulator": SimulatedPosAdapter,
}


def list_pos_adapters() -> list[str]:
    return sorted(POS_ADAPTER_REGISTRY.keys())


def create_pos_adapter(
    config: AppConfig,
    connector: Optional[Callable[..., Any]] = None,
    drivers_provider: Optional[Callable[[], Sequence[str]]] = None,
) -> PosAdapter:
    """Instancie l'adaptateur LGO configuré dans ``AppConfig.pos_adapter``."""
    key = (config.pos_adapter or "xpertpharm5").strip().lower()
    adapter_cls = POS_ADAPTER_REGISTRY.get(key)
    if adapter_cls is None:
        raise ConfigError(
            f"POS_ADAPTER inconnu : {key!r}. Adaptateurs disponibles : {list_pos_adapters()}."
        )
    return adapter_cls(config=config, connector=connector, drivers_provider=drivers_provider)  # type: ignore[call-arg]


__all__ = [
    "PosAdapter",
    "XpertPharm5Adapter",
    "POS_ADAPTER_REGISTRY",
    "list_pos_adapters",
    "create_pos_adapter",
]
