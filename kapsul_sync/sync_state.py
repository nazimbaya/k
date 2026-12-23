"""Cache d'état différentiel (delta sync) persistant et thread-safe."""

from __future__ import annotations

import hashlib
import json
import logging
import os
import threading
import time
from pathlib import Path
from typing import Any, Mapping, Optional

LOGGER = logging.getLogger("kapsul.state")


def compute_payload_hash(payload: Mapping[str, Any]) -> str:
    """Calcule une empreinte SHA-256 stable pour détecter les changements réels d'un produit."""
    serialized = json.dumps(payload, sort_keys=True, ensure_ascii=False, separators=(",", ":"))
    return hashlib.sha256(serialized.encode("utf-8")).hexdigest()


class SyncStateStore:
    """Stocke les empreintes des derniers documents poussés vers Firestore (catalogue & stocks)."""

    def __init__(self, state_file: Optional[Path] = None) -> None:
        self._state_file = state_file
        self._lock = threading.Lock()
        self._hashes: dict[str, dict[str, str]] = {"catalogue": {}, "stocks": {}}
        self._last_full_reconcile: dict[str, float] = {"catalogue": 0.0, "stocks": 0.0}
        self._load()

    def _load(self) -> None:
        if self._state_file is None or not self._state_file.exists():
            return
        try:
            data = json.loads(self._state_file.read_text(encoding="utf-8"))
            if isinstance(data, dict):
                hashes = data.get("hashes", {})
                reconcile = data.get("last_full_reconcile", {})
                if isinstance(hashes, dict):
                    for scope in ("catalogue", "stocks"):
                        scope_map = hashes.get(scope, {})
                        if isinstance(scope_map, dict):
                            self._hashes[scope] = {str(k): str(v) for k, v in scope_map.items()}
                if isinstance(reconcile, dict):
                    for scope in ("catalogue", "stocks"):
                        val = reconcile.get(scope, 0.0)
                        if isinstance(val, (int, float)):
                            self._last_full_reconcile[scope] = float(val)
        except Exception as exc:
            LOGGER.warning(
                "[STATE] Cache delta illisible (%s), réinitialisation propre : %s",
                self._state_file,
                exc,
            )

    def _save_unlocked(self) -> None:
        if self._state_file is None:
            return
        try:
            self._state_file.parent.mkdir(parents=True, exist_ok=True)
            tmp_file = self._state_file.with_suffix(".tmp")
            payload = {
                "version": 1,
                "hashes": self._hashes,
                "last_full_reconcile": self._last_full_reconcile,
            }
            tmp_file.write_text(json.dumps(payload, ensure_ascii=False), encoding="utf-8")
            os.replace(tmp_file, self._state_file)
        except OSError as exc:
            LOGGER.warning("[STATE] Impossible de persister le cache delta (%s) : %s", self._state_file, exc)

    def needs_full_reconcile(
        self,
        scope: str,
        interval_seconds: int,
        now: Optional[float] = None,
    ) -> bool:
        current = time.time() if now is None else now
        with self._lock:
            last_ts = self._last_full_reconcile.get(scope, 0.0)
            if not self._hashes.get(scope):
                return True
            return (current - last_ts) >= interval_seconds

    def has_changed(self, scope: str, doc_id: str, new_hash: str) -> bool:
        with self._lock:
            return self._hashes.setdefault(scope, {}).get(doc_id) != new_hash

    def update_hashes(
        self,
        scope: str,
        new_hashes: Mapping[str, str],
        mark_full_reconcile: bool = False,
        now: Optional[float] = None,
    ) -> None:
        current = time.time() if now is None else now
        with self._lock:
            target = self._hashes.setdefault(scope, {})
            target.update(new_hashes)
            if mark_full_reconcile:
                self._last_full_reconcile[scope] = current
            self._save_unlocked()

    def clear(self, scope: Optional[str] = None) -> None:
        with self._lock:
            if scope is None:
                self._hashes = {"catalogue": {}, "stocks": {}}
                self._last_full_reconcile = {"catalogue": 0.0, "stocks": 0.0}
            else:
                self._hashes[scope] = {}
                self._last_full_reconcile[scope] = 0.0
            self._save_unlocked()
