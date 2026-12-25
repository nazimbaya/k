# Apotech Kiosk & Apotech Sync (`catalogue_borne-main`)

Ce dépôt contient :
- **Apotech Kiosk** (Flutter — Web `https://apotech.web.app`, Windows 43" portrait, Android `dz.apotech.kiosk`) : borne libre-service tactile en officine.
- **Apotech Sync** (`apotech_sync.py` + `kapsul_sync/` + `apotech_sync.spec` `--onedir` + `scripts/nssm/`) : service Windows **`ApotechSyncService`** (NSSM) de synchronisation temps réel **XpertPharm 5 (SQL Server) ↔ Apotech Cloud (Firestore)** déployé dans `C:\Apotech\`.

---

## Documentation
- **Manuel complet (Pharmacien, Borne, Super Admin, Développeur)** : voir [../README.md](../README.md)
- **Guide terrain Technicien Officine (installation sans SSMS/`sqlcmd`)** : voir [docs/GUIDE_TECHNICIEN.md](docs/GUIDE_TECHNICIEN.md)
- **Recette & Déploiement production** : voir [docs/RECETTE_ET_DEPLOIEMENT.md](docs/RECETTE_ET_DEPLOIEMENT.md)

## Commandes rapides

### Tests (sans officine réelle)
```bash
# Connecteur Python Apotech Sync (25 tests unitaires + E2E)
python3 -m unittest discover -s tests -v

# Borne Flutter Apotech Kiosk (6 tests)
flutter pub get && flutter test
```

### Exploitation connecteur (`apotech_sync.exe`)
```powershell
# Assistant interactif de configuration (C:\Apotech\data\apotech_config.json)
.\apotech_sync.exe --configure --data-dir "C:\Apotech\data"

# Diagnostic 100 % lecture seule (ODBC, compte Windows, SQL, Firestore)
.\apotech_sync.exe --check --data-dir "C:\Apotech\data"

# Simulation d'un cycle complet sans écriture
.\apotech_sync.exe --dry-run --once --data-dir "C:\Apotech\data"

# Installation du service Windows NSSM (ApotechSyncService)
.\scripts\nssm\install_service.ps1 -DataDir "C:\Apotech\data"
```

### Déploiement Web (`https://apotech.web.app`)
```bash
flutter build web --release --no-wasm-dry-run
firebase deploy --only hosting:apotech --project forum-fd15c
```
