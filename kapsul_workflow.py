"""Point d'entrée exécutable du service Kapsul Workflow (XpertPharm 5 <-> Firestore).

Exemples CLI :
    kapsul_workflow.exe --check              # Diagnostic complet en lecture seule (ODBC, SQL, Firestore)
    kapsul_workflow.exe --dry-run --once     # Test d'un cycle complet sans aucune écriture
    kapsul_workflow.exe --configure          # Assistant interactif de création de kapsul_config.json
    kapsul_workflow.exe --set-sql-password   # Stockage chiffré DPAPI Windows du mot de passe SQL
    kapsul_workflow.exe                      # Exécution normale en service Windows (NSSM)
"""

from __future__ import annotations

import sys

from kapsul_sync.runner import main

if __name__ == "__main__":
    sys.exit(main())
