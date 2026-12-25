"""Point d'entrée exécutable du service Apotech Sync (XpertPharm 5 <-> Firestore).

Exemples CLI :
    apotech_sync.exe --check              # Diagnostic complet en lecture seule (ODBC, SQL, Firestore)
    apotech_sync.exe --dry-run --once     # Test d'un cycle complet sans aucune écriture
    apotech_sync.exe --configure          # Assistant interactif de création de apotech_config.json
    apotech_sync.exe --set-sql-password   # Stockage chiffré DPAPI Windows du mot de passe SQL
    apotech_sync.exe                      # Exécution normale en service Windows (NSSM)
"""

from __future__ import annotations

import sys

from kapsul_sync.runner import main

if __name__ == "__main__":
    sys.exit(main())
