# Guide de déploiement, mise à jour & recette — Écosystème Kapsul v2.0

Ce document couvre la mise en production sécurisée des 3 composants (**Firebase Backend**, **Connecteur local `kapsul_workflow`** et **Apps Flutter Borne / Manager**) ainsi que les procédures de recette sans accès à une vraie officine.

---

## 1. Ordre impératif de déploiement Firebase (sans coupure de parc)

> **Important** : respectez cet ordre afin de ne jamais couper les bornes déjà déployées.

1. **Déployer les Cloud Functions v2 et les index composites** (depuis `admin_pharmacie/`) :
   ```bash
   cd admin_pharmacie/functions && npm install && npm test
   cd ..
   firebase deploy --only functions,firestore:indexes
   ```
2. **Attribuer le Custom Claim `admin: true` au compte Super Admin** :
   ```bash
   GOOGLE_APPLICATION_CREDENTIALS=/chemin/cle-admin.json \
     node admin_pharmacie/functions/scripts/set_superadmin_claim.js <email-superadmin>
   ```
   *(L'administrateur doit se déconnecter/reconnecter dans Kapsul Manager pour rafraîchir son jeton.)*
3. **Mettre à jour la Borne (`catalogue_borne-main`) et Manager (`admin_pharmacie`)** :
   - Exécuter `flutter pub get && flutter analyze && flutter test` dans chacun des deux projets.
   - Compiler et déployer Manager (`flutter build web --release && firebase deploy --only hosting`) et la Borne Windows/Android.
   - Vérifier que les bornes se ré-authentifient via `activateKiosk` (Custom Token).
4. **Activer les règles strictes multi-tenant** :
   ```bash
   cd admin_pharmacie
   firebase deploy --only firestore:rules,storage
   ```
5. **Migration progressive hors clé Admin SDK sur les postes officines** :
   - Utiliser `issueConnectorSecret` pour émettre un secret rotatif dédié à chaque officine et `exchangeConnectorToken` pour obtenir un Custom Token `{ role: "connector", ownerId }`.
   - Révoquer et régénérer toute clé `kapsul-firebase-adminsdk.json` ayant circulé.

---

## 2. Build Windows (Machine de compilation)

Depuis `catalogue_borne-main\` :
```bat
pip install -r requirements.txt
python -m unittest discover -s tests -v
build_installer.bat
```
Le script compile automatiquement :
1. `dist\kapsul_workflow\` en mode PyInstaller **`--onedir`** (`upx=False`, aucune clé ni config embarquée).
2. `build\windows\x64\runner\Release\` (Borne Flutter Windows).
3. `dist\Installation_Kapsul_Borne.exe` (Inno Setup + scripts NSSM).

---

## 3. Installation & diagnostic sur un poste officine (sans SSMS ni `sqlcmd`)

Exécuter dans PowerShell **en tant qu'Administrateur** :

```powershell
# 1. Configurer l'officine (crée C:\ProgramData\KapsulSync\kapsul_config.json)
& "C:\Program Files\Kapsul Borne\kapsul_workflow\kapsul_workflow.exe" --configure --data-dir "C:\ProgramData\KapsulSync"

# (Si AUTH_MODE = "sql" avec un login dédié à privilèges minimaux, jamais 'sa')
& "C:\Program Files\Kapsul Borne\kapsul_workflow\kapsul_workflow.exe" --set-sql-password --data-dir "C:\ProgramData\KapsulSync"

# 2. Diagnostic 100 % lecture seule (compte Windows, driver ODBC legacy/17/18, SQL 18456/4060/229, Firestore)
& "C:\Program Files\Kapsul Borne\kapsul_workflow\kapsul_workflow.exe" --check --data-dir "C:\ProgramData\KapsulSync"

# 3. Test d'un cycle catalogue + stocks à blanc sans aucune écriture
& "C:\Program Files\Kapsul Borne\kapsul_workflow\kapsul_workflow.exe" --dry-run --once --data-dir "C:\ProgramData\KapsulSync"

# 4. Installation du service Windows via NSSM (avec -ServiceAccount si Windows Auth dédié)
& "C:\Program Files\Kapsul Borne\scripts\nssm\install_service.ps1" -DataDir "C:\ProgramData\KapsulSync"

# 5. Vérification post-installation
& "C:\Program Files\Kapsul Borne\scripts\nssm\diagnose_service.ps1" -DataDir "C:\ProgramData\KapsulSync"
```

### Mise à jour d'un poste existant (sans perte de configuration ni logs)
```powershell
& "C:\Program Files\Kapsul Borne\scripts\nssm\update_service.ps1" `
  -SourceDir "E:\Kit_Kapsul_v2\kapsul_workflow" `
  -DataDir "C:\ProgramData\KapsulSync"
```
Le script arrête proprement `KapsulSync`, sauvegarde les anciens binaires, copie la nouvelle version, valide `--check` (rollback automatique en cas d'échec) puis redémarre le service sans jamais toucher `C:\ProgramData\KapsulSync\`.

---

## 4. Stratégie de tests & recette sans officine réelle

| Couche | Commande | Ce qui est validé |
|---|---|---|
| **Connecteur Python + E2E** | `cd catalogue_borne-main && python3 -m unittest discover -s tests -v` | Chaînes ODBC (`SQL Server` legacy vs 17/18), échappement/masquage secrets, coordination santé SQL + backoff, delta sync, revalidation prix/stocks SQL, idempotence `VTE_VENTE`, diagnostic `--check`, scénario E2E complet. |
| **Cloud Functions v2** | `cd admin_pharmacie/functions && npm test` | Normalisation licences, expiration 365j, transaction `claimLicense`, Custom Token `activateKiosk`, secrets connecteur par tenant (`scrypt` + `timingSafeEqual`), nettoyage `deleteUserAccount`. |
| **Borne Flutter** | `cd catalogue_borne-main && flutter pub get && flutter analyze && flutter test` | Modèle `Product`, plafond stock & promo `CartService`, hash/vérif PIN & expiration `ActivationService`, `ServiceHealthSnapshot` hors ligne. |
| **Manager Flutter** | `cd admin_pharmacie && flutter pub get && flutter analyze && flutter test` | Modèle `Product`, parité SHA-256 PIN Borne/Manager, IDs scoped `{ownerId}_{ref_code}`, expiration licence. |
| **Rules Firebase (Émulateur)** | `cd admin_pharmacie && firebase emulators:start --only firestore,auth,functions,storage` | Cloisonnement multi-tenant `ownerId`, Borne en lecture seule sur `products`, blocage écriture client sur `activations` et `connector_credentials`. |
