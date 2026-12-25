# Guide d'installation terrain — Technicien Officine (Apotech v2.0)

Ce manuel est destiné au technicien chargé d'installer, diagnostiquer ou mettre à jour une borne **Apotech Kiosk** et son service de synchronisation **Apotech Sync (`ApotechSyncService`)** pour **XpertPharm 5** chez un pharmacien, **sans SSMS ni `sqlcmd`**.

---

## 0. Préparation avant départ (Contenu du Kit USB)

Vérifiez que votre clé USB contient bien :
- [ ] **`Installation_Apotech_Kiosk.exe`** *(téléchargé depuis GitHub Actions → Artifacts)* **ou** le dossier **`apotech_sync\`** (`--onedir`) + **`scripts\nssm\`**
- [ ] **`nssm.exe`** (version **64-bit** — *Non-Sucking Service Manager*)
- [ ] **`apotech-firebase-adminsdk.json`** *(ou `kapsul-firebase-adminsdk.json` — clé confidentielle, ne jamais laisser trainer sur le Bureau du client)*
- [ ] **Le code de licence de la pharmacie** (`XXXX-XXXX`), généré dans l'espace Super Admin d'**Apotech Manager**
- [ ] **L'`OwnerId` (`PHARMACIE_UID`)** du compte pharmacien *(visible dans Firebase Auth / Firestore ou après activation dans Apotech Manager)*

> **Prérequis côté pharmacien avant activation de la borne :**
> Le pharmacien doit déjà avoir créé son compte sur **https://apotech-manager.web.app** (Apotech Manager) et saisi son code licence `XXXX-XXXX` (sinon la borne affichera *« Clé non configurée »*).

---

## 1. Règles d'or en officine (Sécurité XpertPharm 5)

1. **Ne jamais toucher à XpertPharm 5** : aucune modification des tables, schémas, mot de passe `sa` ou fichiers dans `D:\xpertpharm5`.
2. **Ne jamais utiliser le compte SQL `sa`** : utiliser en priorité **`AUTH_MODE: "windows"`** (aucun mot de passe SQL requis), ou en dernier recours un login SQL dédié (`apotech_sync`) en moindres privilèges.
3. **Tout installer proprement dans `C:\Apotech\`** : binaires dans `C:\Apotech\apotech_sync\`, données/config/logs dans **`C:\Apotech\data\`** (dossier inscriptible par le service sans session Administrateur).
4. **Toujours valider avec `--check` puis `--dry-run --once`** avant de démarrer le service en production.

---

## 2. Étape 1 — Repérage du poste serveur XpertPharm (sans SSMS ni `sqlcmd`)

Ouvrez **PowerShell en tant qu'Administrateur** sur le PC serveur XpertPharm et lancez ces 3 commandes de lecture seule :

```powershell
# 1. Vérifier l'utilisateur Windows de la session actuelle (attention si "Invité" !)
whoami

# 2. Trouver le nom exact de l'instance SQL Server locale (ex: SQLXPERT2014, SQLEXPRESS...)
Get-Service -Name "*SQL*" | Format-Table Name, DisplayName, Status -AutoSize
Get-ItemProperty "HKLM:\SOFTWARE\Microsoft\Microsoft SQL Server\Instance Names\SQL" -ErrorAction SilentlyContinue

# 3. Vérifier les drivers ODBC SQL Server installés sur le PC
Get-OdbcDriver | Where-Object { $_.Name -like "*SQL*" } | Select-Object Name, Platform
```

**Ce qu'il faut noter :**
- **Nom du serveur / instance (`SERVER_NAME`)** : `NOM_DU_PC\NOM_INSTANCE` (ex. `SERV-XPERT\SQLXPERT2014` ou `localhost\SQLEXPRESS`).
  - *Astuce* : le nom du PC s'obtient via `hostname`, et le nom d'instance est ce qui suit `MSSQL$` dans `Get-Service *SQL*`.
- **Nom de la base XpertPharm (`DATABASE_NAME`)** : demander au pharmacien ou lire le nom de base affiché dans XpertPharm / sa fenêtre de connexion (ex. `XPERTPHARM5_xxxx`).
- **Driver ODBC** : même si seul le vieux driver Windows **`SQL Server`** est présent (sans ODBC Driver 17/18), `apotech_sync.exe` le gère nativement automatiquement.

---

## 3. Étape 2 — Installation des fichiers & configuration

### 3.1 Installer les binaires dans `C:\Apotech\`
- **Option A (installateur complet)** : exécutez **`Installation_Apotech_Kiosk.exe`** (installe Apotech Kiosk dans `C:\Apotech\`, `C:\Apotech\apotech_sync\`, `C:\Apotech\scripts\nssm\`, `C:\Apotech\data\` et Visual C++ Redistributable).
- **Option B (connecteur seul sur PC serveur caisse)** : copiez `apotech_sync\` et `scripts\nssm\` dans `C:\Apotech\`, et copiez `nssm.exe` (64-bit) dans `C:\Windows\System32\` (ou dans `C:\Apotech\scripts\nssm\`).

### 3.2 Déposer la clé Firebase & lancer l'assistant de configuration
```powershell
# 1. Créer le dossier de données sécurisé et y copier la clé Firebase depuis la clé USB (adapter E:\)
New-Item -ItemType Directory -Force -Path "C:\Apotech\data\logs" | Out-Null
Copy-Item "E:\Kit_Apotech\apotech-firebase-adminsdk.json" "C:\Apotech\data\apotech-firebase-adminsdk.json"

# 2. Lancer l'assistant interactif de configuration
& "C:\Apotech\apotech_sync\apotech_sync.exe" --configure --data-dir "C:\Apotech\data"
```

L'assistant vous demandera :
1. **`SERVER_NAME`** : ex. `NOM_PC\INSTANCE` (noté à l'étape 1).
2. **`DATABASE_NAME`** : nom exact de la base XpertPharm.
3. **`PHARMACIE_UID`** : `OwnerId` de la pharmacie.
4. **`AUTH_MODE`** :
   - `windows` *(recommandé par défaut)* : aucun mot de passe SQL requis si le compte Windows est autorisé dans SQL Server.
   - `sql` : uniquement si Windows Auth échoue avec erreur `18456` (voir section **8.1** ci-dessous). L'assistant chiffre le mot de passe via **Windows DPAPI** (jamais en clair).
   - *Pour changer le mot de passe SQL plus tard :*
     ```powershell
     & "C:\Apotech\apotech_sync\apotech_sync.exe" --set-sql-password --data-dir "C:\Apotech\data"
     ```
5. **Injection commandes (`ORDERS_ENABLED`)** : `o` (normal) ou `n` (mode 100 % lecture seule catalogue + stocks).
6. **Mode ID produits (`PRODUCT_DOC_ID_MODE`)** :
   - **Nouvelle officine** : choisir **`scoped`** *(recommandé, évite toute collision entre officines)*.
   - **Ancienne officine déjà synchronisée en v1** : choisir **`legacy`** pour ne pas dupliquer les fiches produits existantes.

---

## 4. Étape 3 — Diagnostic sans risque (`--check` puis `--dry-run`)

**Ne sautez jamais cette étape** : elle vérifie tout en lecture seule sans rien écrire ni en SQL ni dans Firestore.

```powershell
# 1. Diagnostic complet (Utilisateur OS, dossier inscriptible, driver ODBC, SQL 18456/4060/229, tables, Firestore)
& "C:\Apotech\apotech_sync\apotech_sync.exe" --check --data-dir "C:\Apotech\data"
```

Vérifiez que toutes les lignes affichent **`[OK]`** (0 `FAIL`). En cas de `[FAIL]`, reportez-vous directement à la section **8 (Dépannage & Plan B Authentification SQL)**.

```powershell
# 2. Test d'un cycle complet catalogue + stocks à blanc (zéro écriture)
& "C:\Apotech\apotech_sync\apotech_sync.exe" --dry-run --once --data-dir "C:\Apotech\data"
```
Vérifiez dans la sortie que le nombre de produits lus en SQL correspond bien au rayon parapharmacie de l'officine (ex. `[DRY-RUN] 1420 produits lus en SQL`).

---

## 5. Étape 4 — Installer & démarrer le service Windows (`ApotechSyncService`)

Toujours en **PowerShell Administrateur** :

```powershell
# Cas A : Auth SQL dédiée ou LocalSystem autorisé sur SQL Server
& "C:\Apotech\scripts\nssm\install_service.ps1" -DataDir "C:\Apotech\data"

# Cas B : Auth Windows nécessitant un compte Windows dédié (recommandé si session Invité)
& "C:\Apotech\scripts\nssm\install_service.ps1" `
  -DataDir "C:\Apotech\data" `
  -ServiceAccount ".\NOM_COMPTE_WINDOWS"
```

*(Si `nssm.exe` n'est pas dans le PATH, ajoutez `-NssmPath "C:\chemin\vers\nssm.exe"`. Pour un poste 100 % lecture seule, ajoutez `-ReadOnly`.)*

### Vérification immédiate après installation
```powershell
& "C:\Apotech\scripts\nssm\diagnose_service.ps1" -DataDir "C:\Apotech\data"
```
Vérifiez :
1. État du service : **`Running`** et démarrage **`Auto`**.
2. Dans `C:\Apotech\data\logs\apotech_sync.log` :
   - `[SQL] Sonde de disponibilité SQL Server réussie.`
   - `[CATALOGUE] [OK] Synchronisation terminée...`
   - `[WORKER] [OK] Stocks/prix mis à jour...`
   - 5 minutes plus tard (2e cycle) : `[WORKER] [OK] Aucun changement de stock/prix` (**delta sync actif**).
   - **0 erreur** dans `C:\Apotech\data\logs\nssm_stderr.log`.

---

## 6. Étape 5 — Installation & réglage d'Apotech Kiosk (Totem / Tablette / Web)

### 6.1 Borne Windows (Totem 43" 4K Portrait)
1. **Écran Windows** : *Paramètres → Système → Affichage* → Orientation **Portrait**, mise à l'échelle recommandée, résolution native.
2. **Veille Windows** : *Alimentation et mise en veille* → Écran = **Jamais**, Veille = **Jamais**.
3. **Démarrage automatique d'Apotech Kiosk** :
   - Appuyez sur `Win + R`, tapez `shell:startup`, validez.
   - Créez un raccourci vers `C:\Apotech\catalogue_borne.exe` dans ce dossier.
4. **Lancer Apotech Kiosk** et saisir le code **`XXXX-XXXX`** → appuyer sur **ACTIVER LA BORNE**.

### 6.2 Borne Web / Tablette Android (`dz.apotech.kiosk`)
1. Ouvrir **https://apotech.web.app** (plein écran) ou l'application **Apotech Kiosk**.
2. Saisir le code **`XXXX-XXXX`** → **ACTIVER LA BORNE**.

### 6.3 Personnaliser le Code PIN Maintenance (Obligatoire)
1. Connectez-vous avec le pharmacien sur **https://apotech-manager.web.app → Paramètres (⚙️)**.
2. Remplacez le **Code PIN Maintenance Borne** par un code à 4–8 chiffres connu uniquement du pharmacien *(le défaut `0000` ne doit pas rester en production)*.
3. Cliquez sur **ENREGISTRER LES PARAMÈTRES**.
4. Vérifiez sur la borne : **appui long dans le coin supérieur gauche** → le dialogue *Mode Maintenance* demande le PIN → testez le nouveau PIN puis cliquez *Annuler*.

---

## 7. Étape 6 — Checklist de recette finale (avant de quitter l'officine)

Ne quittez la pharmacie qu'une fois toutes ces cases cochées :

- [ ] **Apotech Manager** (`https://apotech-manager.web.app`) : bandeau **vert** `Service XpertPharm en ligne (v2.0.0) • Dernier ping HH:MM`.
- [ ] **Apotech Kiosk** : voyant **vert** en haut à droite, nom de la pharmacie et couleur corrects, produits & photos affichés.
- [ ] **Recherche & rupture** : rechercher un produit en stock et un produit en rupture (badge rouge *Rupture de stock* non commandable).
- [ ] **Test commande bout-en-bout** :
  - Ajouter 1 article au panier sur la borne → **VALIDER LA COMMANDE** → apparition du ticket **`BORNE-XXXX`** + QR Code.
  - Vérifier dans **Apotech Manager → Commandes Borne** (icône ticket) : statut **`Injectée en caisse`** (`processed`) + `codeVente`.
  - Vérifier au comptoir dans **XpertPharm 5** que la vente en attente `BORNE-XXXX` apparaît avec le bon prix (puis l'annuler en caisse si c'est un test).
- [ ] **Test résilience & redémarrage** : exécuter `Restart-Service ApotechSyncService` en PowerShell → le service repart en `Running` en < 5 s, **aucun doublon** de la commande de test dans XpertPharm.
- [ ] **Sécurité poste** : retirer la clé USB, vérifier qu'aucune copie de `apotech-firebase-adminsdk.json` ne reste sur le Bureau ou dans `Téléchargements`, et vérifier que le PIN personnalisé fonctionne.

---

## 8. Dépannage terrain rapide

### 8.1 Que faire si `AUTH_MODE = "windows"` ne passe pas (Erreur `AUTH_18456`) ?
1. **Plan A (sans mot de passe SQL)** : vérifiez quel compte Windows administre le PC (`net user` / session habituelle du pharmacien). Testez `--check` sous une session **Administrateur**, puis installez NSSM avec `-ServiceAccount ".\Administrateur"` (ou un compte Windows dédié autorisé sur SQL Server).
2. **Plan B (si l'instance SQL Server bloque totalement Windows Auth)** : demandez à l'administrateur/éditeur XpertPharm de créer un **compte SQL dédié à privilèges minimaux** (jamais `sa`, sans toucher aux mots de passe existants) :
   ```sql
   CREATE LOGIN apotech_sync WITH PASSWORD = 'MotDePasseRobusteAChanger!';
   USE [NOM_BASE_XPERTPHARM];
   CREATE USER apotech_sync FOR LOGIN apotech_sync;
   GRANT SELECT ON dbo.STK_PRODUITS TO apotech_sync;
   GRANT SELECT ON dbo.STK_STOCK TO apotech_sync;
   -- Uniquement si ORDERS_ENABLED = true :
   GRANT SELECT, INSERT ON dbo.VTE_VENTE TO apotech_sync;
   GRANT INSERT ON dbo.VTE_VENTE_DETAIL TO apotech_sync;
   ```
   Puis configurez `AUTH_MODE: "sql"`, `SQL_USERNAME: "apotech_sync"` et enregistrez le mot de passe chiffré DPAPI via :
   ```powershell
   & "C:\Apotech\apotech_sync\apotech_sync.exe" --set-sql-password --data-dir "C:\Apotech\data"
   ```

### 8.2 Tableau des codes d'erreur `--check`

| Symptôme / Code `--check` | Cause probable | Solution immédiate |
|---|---|---|
| **`AUTH_18456`** (`Échec de l'ouverture de session de '...\Invité'` ou `SYSTEM`) | Le compte Windows qui exécute le service n'a pas de login dans SQL Server. | Voir section **8.1** ci-dessus (`-ServiceAccount` ou compte SQL dédié `apotech_sync`). |
| **`ODBC_DRIVER`** (`01S00` / `IM002`) | Driver ODBC manquant ou mal forcé dans la config. | Laisser `"ODBC_DRIVER": ""` (détection auto gère `'SQL Server'` legacy) ; si aucun driver SQL n'existe, installer *Microsoft ODBC Driver 17 for SQL Server*. |
| **`DATABASE_4060`** | Nom de base incorrect ou utilisateur non mappé. | Vérifier `DATABASE_NAME` dans `C:\Apotech\data\apotech_config.json`. |
| **`PERMISSION_229`** | Compte SQL sans droit `SELECT` (ou `INSERT` sur `VTE_VENTE`). | Accorder `SELECT` sur `STK_PRODUITS`/`STK_STOCK` (ou passer `"ORDERS_ENABLED": false` si lecture seule). |
| **`NETWORK_OR_INSTANCE`** (`08001` / `HYT00`) | Service SQL Server arrêté, instance mal orthographiée ou SQL Browser éteint. | Vérifier `Get-Service *SQL*`, démarrer *SQL Server* / *SQL Server Browser*, vérifier `SERVER_NAME`. |
| **Voyant Borne ORANGE** (*Caisse locale hors ligne*) | Internet OK sur la borne, mais `ApotechSyncService` ou SQL Server est arrêté / dernier ping > 4 min. | Lancer `diagnose_service.ps1` sur le PC serveur XpertPharm et lire les 30 dernières lignes de `apotech_sync.log`. |
| **Voyant Borne ROUGE** (*Hors ligne*) | La borne n'a plus accès à Internet (Wi-Fi/Ethernet). | Vérifier la connexion réseau de la borne (port HTTPS 443 vers `*.googleapis.com` / `*.cloudfunctions.net`). |
| **`Clé non configurée`** à l'activation borne | Le code `XXXX-XXXX` n'a pas encore été lié dans Apotech Manager. | Connecter le pharmacien sur `https://apotech-manager.web.app` et activer le code d'abord. |
| **Erreur `PermissionError` sur logs/config** | Tentative d'écriture dans un dossier protégé. | Toujours passer `--data-dir "C:\Apotech\data"` et vérifier les droits NTFS sur ce dossier. |

---

## 9. Maintenance : Mise à jour & Désinstallation

### Mettre à jour `apotech_sync` sur une officine déjà installée (sans perdre la config)
```powershell
& "C:\Apotech\scripts\nssm\update_service.ps1" `
  -SourceDir "E:\Kit_Apotech\apotech_sync" `
  -DataDir "C:\Apotech\data"
```
*(Arrêt propre → sauvegarde des anciens binaires → copie nouvelle version → test `--check` avec rollback automatique en cas d'échec → redémarrage. `C:\Apotech\data\` n'est jamais touché.)*

### Désinstaller proprement le service Windows
```powershell
& "C:\Apotech\scripts\nssm\uninstall_service.ps1"
```
*(Supprime le service Windows tout en conservant `C:\Apotech\data\` pour sauvegarde/audit.)*
