"""Vérification de mises à jour distantes (OTA) avec contrôle strict HTTPS + SHA-256."""

from __future__ import annotations

import hashlib
import json
import logging
import urllib.parse
import urllib.request
from dataclasses import dataclass
from pathlib import Path
from typing import Any, Callable, Optional

from . import __version__
from .scoped_firestore import build_ssl_context

LOGGER = logging.getLogger("kapsul.updater")


@dataclass(frozen=True)
class UpdateCheckResult:
    component: str
    current_version: str
    latest_version: str
    min_version: str
    update_available: bool
    update_mandatory: bool
    download_url: str
    sha256: str
    release_notes: str


def parse_semver(version: str) -> tuple[int, int, int]:
    cleaned = str(version or "0.0.0").strip().lstrip("vV").split("+", 1)[0].split("-", 1)[0]
    parts = cleaned.split(".")
    nums: list[int] = []
    for idx in range(3):
        try:
            nums.append(int(parts[idx]))
        except (IndexError, ValueError):
            nums.append(0)
    return nums[0], nums[1], nums[2]


def compare_semver(a: str, b: str) -> int:
    pa = parse_semver(a)
    pb = parse_semver(b)
    if pa > pb:
        return 1
    if pa < pb:
        return -1
    return 0


def _default_fetch_json(url: str, timeout: float = 10.0) -> dict[str, Any]:
    req = urllib.request.Request(url=url, headers={"Accept": "application/json"}, method="GET")
    with urllib.request.urlopen(req, timeout=timeout, context=build_ssl_context()) as resp:
        return json.loads(resp.read().decode("utf-8"))


def check_for_update(
    functions_base_url: str,
    component: str = "apotech_sync",
    current_version: str = __version__,
    fetch_json: Callable[[str, float], dict[str, Any]] = _default_fetch_json,
) -> UpdateCheckResult:
    """Interroge la Cloud Function ``checkUpdates`` pour savoir si une version est disponible."""
    query = urllib.parse.urlencode({"component": component, "currentVersion": current_version})
    url = f"{functions_base_url.rstrip('/')}/checkUpdates?{query}"
    data = fetch_json(url, 10.0)

    latest = str(data.get("latestVersion") or current_version)
    min_ver = str(data.get("minVersion") or "0.0.0")
    download_url = str(data.get("downloadUrl") or "")
    sha256 = str(data.get("sha256") or "").strip().lower()
    release_notes = str(data.get("releaseNotes") or "")

    update_available = bool(data.get("updateAvailable")) or (
        compare_semver(latest, current_version) > 0 and bool(download_url)
    )
    update_mandatory = bool(data.get("updateMandatory")) or (compare_semver(min_ver, current_version) > 0)

    return UpdateCheckResult(
        component=component,
        current_version=current_version,
        latest_version=latest,
        min_version=min_ver,
        update_available=update_available,
        update_mandatory=update_mandatory,
        download_url=download_url,
        sha256=sha256,
        release_notes=release_notes,
    )


def download_and_verify_update(
    download_url: str,
    expected_sha256: str,
    dest_file: Path,
    timeout: float = 120.0,
) -> Path:
    """Télécharge un paquet de mise à jour en HTTPS et vérifie son intégrité SHA-256."""
    parsed = urllib.parse.urlparse(download_url)
    if parsed.scheme.lower() != "https":
        raise ValueError(f"URL de mise à jour refusée (HTTPS obligatoire) : {download_url}")
    clean_expected = expected_sha256.strip().lower()
    if len(clean_expected) != 64:
        raise ValueError("Hash SHA-256 attendu invalide (64 caractères hexadécimaux requis).")

    dest_file.parent.mkdir(parents=True, exist_ok=True)
    tmp_file = dest_file.with_suffix(dest_file.suffix + ".part")
    hasher = hashlib.sha256()

    try:
        with urllib.request.urlopen(download_url, timeout=timeout, context=build_ssl_context()) as resp, tmp_file.open("wb") as out:
            while True:
                chunk = resp.read(65536)
                if not chunk:
                    break
                hasher.update(chunk)
                out.write(chunk)

        actual = hasher.hexdigest().lower()
        if actual != clean_expected:
            tmp_file.unlink(missing_ok=True)
            raise ValueError(
                f"Intégrité SHA-256 invalide pour la mise à jour ! attendu={clean_expected}, reçu={actual}."
            )
        tmp_file.replace(dest_file)
        LOGGER.info("[UPDATER] Mise à jour téléchargée et vérifiée (SHA-256 OK) : %s", dest_file)
        return dest_file
    except Exception:
        tmp_file.unlink(missing_ok=True)
        raise
