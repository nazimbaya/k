"""Utilitaires de sécurité : échappement ODBC, masquage de secrets et DPAPI Windows."""

from __future__ import annotations

import base64
import ctypes
import re
import sys
from typing import Optional

_SECRET_PATTERNS: tuple[tuple[re.Pattern[str], str], ...] = (
    # Attributs de chaîne ODBC : valeur entre accolades avec échappement '}}' ou valeur simple
    (re.compile(r"(?i)(PWD\s*=\s*)\{(?:[^}]|\}\})*\}"), r"\1{***REDACTED***}"),
    (re.compile(r"(?i)(PWD\s*=\s*)(?!\{)[^;]+"), r"\1***REDACTED***"),
    (re.compile(r"(?i)(Password\s*=\s*)\{(?:[^}]|\}\})*\}"), r"\1{***REDACTED***}"),
    (re.compile(r"(?i)(Password\s*=\s*)(?!\{)[^;]+"), r"\1***REDACTED***"),
    # Clés privées PEM / tokens Bearer
    (
        re.compile(
            r"-----BEGIN [A-Z ]*PRIVATE KEY-----.*?-----END [A-Z ]*PRIVATE KEY-----",
            re.DOTALL,
        ),
        "***REDACTED_PRIVATE_KEY***",
    ),
    (re.compile(r"(?i)(Bearer\s+)[A-Za-z0-9._\-]+"), r"\1***REDACTED***"),
)

_ODBC_SPECIAL_CHARS = set(";{}()=?*!@ ")


def escape_odbc_value(value: str, force_braces: bool = False) -> str:
    """Échappe une valeur ODBC selon la spécification Microsoft (accolades + doublement de '}')."""
    if not force_braces and not any(ch in _ODBC_SPECIAL_CHARS for ch in value):
        return value
    escaped = value.replace("}", "}}")
    return "{" + escaped + "}"


def redact_secrets(text: str) -> str:
    """Masque mots de passe ODBC, clés privées et tokens dans une chaîne de log."""
    result = text
    for pattern, replacement in _SECRET_PATTERNS:
        result = pattern.sub(replacement, result)
    return result


def sanitize_error_for_firestore(exc: Exception) -> str:
    """Retourne un message d'erreur sûr à enregistrer dans Firestore sans fuiter l'infra SQL."""
    if isinstance(exc, ValueError):
        return f"VALIDATION_ERROR: {str(exc)[:200]}"
    return "SQL_SYNC_ERROR: Echec de traitement local. Consultez les logs du service."


def dpapi_encrypt(plaintext: str, machine_scope: bool = True) -> str:
    """Chiffre un secret avec Windows DPAPI (CryptProtectData) et retourne du base64.

    Par défaut ``machine_scope=True`` (CRYPTPROTECT_LOCAL_MACHINE) afin qu'un
    administrateur puisse chiffrer le secret lors de l'installation et que le
    service NSSM (tournant sous un autre compte sur la même machine) puisse le lire.
    """
    if sys.platform != "win32":
        raise RuntimeError("Le chiffrement DPAPI n'est disponible que sous Windows.")

    class DATA_BLOB(ctypes.Structure):
        _fields_ = [("cbData", ctypes.c_uint32), ("pbData", ctypes.POINTER(ctypes.c_char))]

    crypt32 = ctypes.windll.crypt32
    kernel32 = ctypes.windll.kernel32

    raw = plaintext.encode("utf-8")
    in_buf = ctypes.create_string_buffer(raw, len(raw))
    in_blob = DATA_BLOB(len(raw), in_buf)
    out_blob = DATA_BLOB()

    # CRYPTPROTECT_UI_FORBIDDEN (0x1) | CRYPTPROTECT_LOCAL_MACHINE (0x4)
    flags = 0x1 | (0x4 if machine_scope else 0x0)
    ok = crypt32.CryptProtectData(
        ctypes.byref(in_blob),
        "KapsulSyncSqlSecret",
        None,
        None,
        None,
        flags,
        ctypes.byref(out_blob),
    )
    if not ok:
        raise OSError(f"CryptProtectData a échoué (erreur Win32: {ctypes.GetLastError()}).")

    try:
        encrypted = ctypes.string_at(out_blob.pbData, out_blob.cbData)
        return base64.b64encode(encrypted).decode("ascii")
    finally:
        kernel32.LocalFree(out_blob.pbData)


def dpapi_decrypt(ciphertext_b64: str) -> str:
    """Déchiffre une chaîne base64 chiffrée par Windows DPAPI (CryptUnprotectData)."""
    if sys.platform != "win32":
        raise RuntimeError("Le déchiffrement DPAPI n'est disponible que sous Windows.")

    class DATA_BLOB(ctypes.Structure):
        _fields_ = [("cbData", ctypes.c_uint32), ("pbData", ctypes.POINTER(ctypes.c_char))]

    crypt32 = ctypes.windll.crypt32
    kernel32 = ctypes.windll.kernel32

    raw = base64.b64decode(ciphertext_b64.encode("ascii"))
    in_buf = ctypes.create_string_buffer(raw, len(raw))
    in_blob = DATA_BLOB(len(raw), in_buf)
    out_blob = DATA_BLOB()

    flags = 0x1  # CRYPTPROTECT_UI_FORBIDDEN
    ok = crypt32.CryptUnprotectData(
        ctypes.byref(in_blob),
        None,
        None,
        None,
        None,
        flags,
        ctypes.byref(out_blob),
    )
    if not ok:
        raise OSError(f"CryptUnprotectData a échoué (erreur Win32: {ctypes.GetLastError()}).")

    try:
        decrypted = ctypes.string_at(out_blob.pbData, out_blob.cbData)
        return decrypted.decode("utf-8")
    finally:
        kernel32.LocalFree(out_blob.pbData)


def try_read_keyring_password(service_name: str, username: str) -> Optional[str]:
    """Tente de lire un mot de passe depuis Windows Credential Manager via ``keyring`` si installé."""
    if not service_name or not username:
        return None
    try:
        import keyring  # type: ignore[import-not-found]
    except ImportError:
        return None
    return keyring.get_password(service_name, username)
