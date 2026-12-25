# -*- mode: python ; coding: utf-8 -*-
"""Spec PyInstaller en mode --onedir pour Apotech Sync (recommandé pour NSSM & antivirus en officine).

Avantages de --onedir + upx=False par rapport à --onefile + upx=True :
- Démarrage instantané du service Windows (aucune extraction dans %TEMP%\\_MEI*)
- Nettement moins de faux positifs antivirus (Windows Defender, Avast, Kaspersky)
- Aucun fichier temporaire orphelin en cas de redémarrage brutal du PC caisse
- Les clés Firebase et la configuration restent STRICTEMENT externes au binaire
"""

hiddenimports = [
    "pyodbc",
    "firebase_admin",
    "firebase_admin.credentials",
    "firebase_admin.firestore",
    "google.cloud.firestore",
    "google.cloud.firestore_v1",
    "google.cloud.firestore_v1.base_query",
    "google.api_core",
    "google.api_core.exceptions",
    "google.auth",
    "google.auth.transport.requests",
    "grpc",
    "grpc._cython.cygrpc",
    "kapsul_sync",
    "kapsul_sync.config",
    "kapsul_sync.security",
    "kapsul_sync.logging_setup",
    "kapsul_sync.sql_client",
    "kapsul_sync.firestore_client",
    "kapsul_sync.scoped_firestore",
    "kapsul_sync.updater",
    "kapsul_sync.pos_adapters",
    "kapsul_sync.pos_adapters.base",
    "kapsul_sync.pos_adapters.simulator",
    "kapsul_sync.pos_adapters.xpertpharm5",
    "kapsul_sync.sync_state",
    "kapsul_sync.catalogue_sync",
    "kapsul_sync.stock_sync",
    "kapsul_sync.order_listener",
    "kapsul_sync.diagnostics",
    "kapsul_sync.runner",
]

a = Analysis(
    ["apotech_sync.py"],
    pathex=["."],
    binaries=[],
    datas=[],  # Ne JAMAIS embarquer de clé Firebase Admin SDK ni apotech_config.json
    hiddenimports=hiddenimports,
    hookspath=[],
    hooksconfig={},
    runtime_hooks=[],
    excludes=["tkinter", "matplotlib", "PIL", "pytest"],
    noarchive=False,
    optimize=0,
)
pyz = PYZ(a.pure)

exe = EXE(
    pyz,
    a.scripts,
    [],
    exclude_binaries=True,
    name="apotech_sync",
    icon="assets/apotech_sync.ico",
    debug=False,
    bootloader_ignore_signals=False,
    strip=False,
    upx=False,
    console=True,
    disable_windowed_traceback=False,
    argv_emulation=False,
    target_arch=None,
    codesign_identity=None,
    entitlements_file=None,
)

coll = COLLECT(
    exe,
    a.binaries,
    a.datas,
    strip=False,
    upx=False,
    upx_exclude=[],
    name="apotech_sync",
)
