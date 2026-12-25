# Tutoriel Technicien Terrain — Installation Complète Apotech (PC XpertPharm + Totem 43")

Ce guide explique **pas à pas** comment installer **Apotech** chez un pharmacien sur les **2 postes de l'officine** :
1. **Poste 1 — PC Serveur XpertPharm 5** : installation du connecteur **`Apotech Sync`** (service Windows `ApotechSyncService`).
2. **Poste 2 — Totem Windows 43" Portrait** : installation de l'application tactile **`Apotech Kiosk`**.

> Aucun besoin de SSMS, de `sqlcmd`, ni de copier une clé Firebase Admin SDK sur le PC du client.

---

## 0. Contenu de la clé USB Technicien (`E:\Kit_Apotech\`)

Avant de partir chez le client, vérifiez que votre clé USB contient bien :
- [ ] **`Installation_Apotech_Kiosk.exe`** *(extrait de `apotech-kiosk-installer-windows.zip`)* — pour le **Totem 43"**
- [ ] Le dossier **`apotech_sync\`** et le dossier **`scripts\nssm\`** *(extraits de `apotech-sync-windows-onedir.zip`)* — pour le **PC Serveur XpertPharm**
- [ ] **`nssm.exe`** (version **64-bit**) — à copier sur le PC Serveur XpertPharm
- [ ] Le **Code Licence** de la pharmacie (`XXXX-XXXX`), généré par le Super Admin dans **https://apotech-manager.web.app**

---

## Règles d'or en officine (À RESPECTER IMPÉRATIVEMENT)

1. **Ne jamais toucher à XpertPharm 5** : ne modifiez aucune table, aucun mot de passe existant, ni aucun fichier dans `D:\xpertpharm5`.
2. **Ne jamais utiliser le compte SQL `sa`**.
3. **Tout installer dans `C:\Apotech\`** (binaires dans `C:\Apotech\apotech_sync\`, config & logs dans `C:\Apotech\data\`).
4. **Toujours valider `--check` (0 FAIL) puis `--dry-run --once`** avant de démarrer le service Windows.

---

## PARTIE 1 — Préparer le compte pharmacien sur Apotech Manager (5 min)

À faire depuis un ordinateur ou un téléphone connecté à Internet :

1. Ouvrez **https://apotech-manager.web.app**.
2. Créez le compte du pharmacien (e-mail + mot de passe) et connectez-vous.
3. Saisissez le **code licence `XXXX-XXXX`** pour activer la pharmacie.
4. Allez dans **Paramètres (⚙️)** :
   - Renseignez le **Nom de la pharmacie** et choisissez sa **Couleur**.
   - Définissez un **Code PIN Maintenance** personnel (4 à 8 chiffres, ex. choisi par le pharmacien — **ne jamais laisser `0000`**).
   - Cliquez sur **ENREGISTRER LES PARAMÈTRES**.
   - Descendez à la section **« Sécurité Connecteur PC (Apotech Sync) & CDN »** → cliquez sur **« Générer / Renouveler la clé PC »** → **copiez/notez cette clé secrète** *(elle ne s'affiche qu'une seule fois)*.
5. Récupérez l'**`OwnerId` (`PHARMACIE_UID`)** du compte pharmacien *(fourni par l'admin Apotech ou visible dans Firebase Console → Authentication → UID)*.

---

## PARTIE 2 — Installation sur le PC Serveur XpertPharm 5 (10–15 min)

> **Important :** travaillez sur le PC où la base SQL Server d'XpertPharm est installée. Ouvrez **PowerShell en tant qu'Administrateur** *(clic droit sur le menu Démarrer → Terminal / Windows PowerShell (Admin))*.

### Étape 2.1 — Repérer l'instance SQL Server (sans SSMS ni `sqlcmd`)
Copiez-collez ces commandes dans PowerShell :

```powershell
# 1. Vérifier l'utilisateur Windows actif (attention si "Invité" !)
whoami

# 2. Trouver le nom du PC et le nom de l'instance SQL Server (ce qui suit MSSQL$)
hostname
Get-Service -Name "*SQL*" | Format-Table Name, DisplayName, Status -AutoSize
```

Notez :
- **`SERVER_NAME`** : `NOM_DU_PC\NOM_INSTANCE` *(ex. `SERV-XPERT\SQLXPERT2014` ou `PC-CAISSE\SQLEXPRESS`)*.
- **`DATABASE_NAME`** : nom exact de la base XpertPharm *(visible au lancement d'XpertPharm ou connu du pharmacien, ex. `XPERTPHARM5_6277_ALMI`)*.

### Étape 2.2 — Copier les fichiers dans `C:\Apotech\`
Adaptez la lettre `E:\` à la lettre de votre clé USB :

```powershell
# Créer les dossiers Apotech
New-Item -ItemType Directory -Force -Path "C:\Apotech\apotech_sync" | Out-Null
New-Item -ItemType Directory -Force -Path "C:\Apotech\scripts\nssm" | Out-Null
New-Item -ItemType Directory -Force -Path "C:\Apotech\data\logs" | Out-Null

# Copier le connecteur et les scripts depuis la clé USB
Copy-Item "E:\Kit_Apotech\apotech_sync\*" "C:\Apotech\apotech_sync\" -Recurse -Force
Copy-Item "E:\Kit_Apotech\scripts\nssm\*" "C:\Apotech\scripts\nssm\" -Recurse -Force
Copy-Item "E:\Kit_Apotech\nssm.exe" "C:\Windows\System32\nssm.exe" -Force
```

*(Si XpertPharm et la borne sont sur le **même** PC, vous pouvez simplement lancer `Installation_Apotech_Kiosk.exe` et copier `nssm.exe` dans `C:\Windows\System32\`.)*

### Étape 2.3 — Configurer `Apotech Sync`
```powershell
& "C:\Apotech\apotech_sync\apotech_sync.exe" --configure --data-dir "C:\Apotech\data"
```

Répondez aux questions :
1. **`Serveur / Instance SQL Server`** : `NOM_DU_PC\NOM_INSTANCE`
2. **`Nom exact de la base XpertPharm`** : `NOM_BASE_XPERTPHARM`
3. **`OwnerId Firestore`** : l'`OwnerId` noté en Partie 1
4. **`Mode d'authentification SQL`** : tapez **`windows`** *(aucun mot de passe SQL nécessaire)*
5. **`Activer l'injection temps réel des commandes`** : **`o`**
6. **`Mode d'ID produits Firestore`** : **`scoped`** *(toujours `scoped` pour une nouvelle pharmacie)*

### Étape 2.4 — Enregistrer la clé connecteur PC (chiffrée Windows DPAPI)
```powershell
& "C:\Apotech\apotech_sync\apotech_sync.exe" --set-connector-secret --data-dir "C:\Apotech\data"
```
→ Collez la clé générée en Partie 1 dans Apotech Manager et appuyez sur **Entrée**.

### Étape 2.5 — Lancer le diagnostic sans risque (`--check` puis `--dry-run`)
```powershell
# 1. Contrôle complet en lecture seule (ODBC, SQL, tables, Firestore cloisonné)
& "C:\Apotech\apotech_sync\apotech_sync.exe" --check --data-dir "C:\Apotech\data"
```
- **Objectif : `0 FAIL`** (toutes les lignes doivent afficher `[OK]`).
- *En cas d'erreur `AUTH_18456` (Windows Auth refusé, ex. session `Invité`), suivez le **Plan B** en Partie 5 ci-dessous.*

Ensuite, testez un cycle à blanc (zéro écriture) :
```powershell
& "C:\Apotech\apotech_sync\apotech_sync.exe" --dry-run --once --data-dir "C:\Apotech\data"
```
→ Vérifiez que le nombre de produits parapharmacie lus en SQL correspond bien au stock de la pharmacie.

### Étape 2.6 — Installer et démarrer le service Windows (`ApotechSyncService`)
```powershell
# Installation standard
& "C:\Apotech\scripts\nssm\install_service.ps1" -DataDir "C:\Apotech\data"

# (OU si un compte Windows spécifique est requis pour accéder à SQL Server)
& "C:\Apotech\scripts\nssm\install_service.ps1" -DataDir "C:\Apotech\data" -ServiceAccount ".\NOM_COMPTE_WINDOWS"
```

Vérifiez immédiatement l'état du service et les logs :
```powershell
& "C:\Apotech\scripts\nssm\diagnose_service.ps1" -DataDir "C:\Apotech\data"
```
Vérifiez que :
1. Le service **`ApotechSyncService`** est **`Running`** (démarrage **`Auto`**).
2. Les logs affichent `[SQL] Sonde de disponibilité SQL Server réussie`, `[CATALOGUE] [OK]` et `[WORKER] [OK]`.
3. Dans **Apotech Manager** (`https://apotech-manager.web.app`), le bandeau en haut du tableau de bord passe au **VERT** (*`Service XpertPharm en ligne • Dernier ping HH:MM`*).
4. Dans **Apotech Manager → Paramètres**, cliquez sur **« Publier le snapshot CDN »** pour accélérer le démarrage de la borne.

---

## PARTIE 3 — Installation sur le Totem Windows 43" Portrait (10 min)

### Étape 3.1 — Préparer Windows sur le Totem
1. **Connexion Internet** : connectez le Totem en Ethernet (recommandé) ou Wi-Fi stable. Vérifiez qu'Internet fonctionne.
2. **Orientation Portrait** : *Paramètres Windows → Système → Affichage* → Orientation de l'écran = **Portrait** (résolution native 4K ou Full HD).
3. **Désactiver toute mise en veille** : *Paramètres → Système → Alimentation et mise en veille* :
   - Éteindre l'écran = **Jamais**
   - Mettre le PC en veille = **Jamais**
4. **Désactiver les notifications Windows** : *Paramètres → Système → Notifications* → Désactivé (pour éviter les pop-ups sur la borne).

### Étape 3.2 — Installer l'application `Apotech Kiosk`
1. Branchez la clé USB sur le Totem et exécutez **`Installation_Apotech_Kiosk.exe`** *(en tant qu'Administrateur)*.
2. Suivez l'assistant jusqu'au bout : l'application s'installe dans **`C:\Apotech\catalogue_borne.exe`** (avec Visual C++ Redistributable installé automatiquement).

### Étape 3.3 — Configurer le démarrage automatique du Totem
Pour que la borne se relance toute seule après chaque coupure de courant ou redémarrage :
1. Appuyez sur **`Win + R`**, tapez **`shell:startup`** et validez.
2. Copiez le raccourci **Apotech Kiosk** (présent sur le Bureau) dans ce dossier `Démarrage`.

### Étape 3.4 — Activer la Borne
1. Lancez **Apotech Kiosk** : l'écran passe automatiquement en **plein écran verrouillé**.
2. Saisissez le **code licence `XXXX-XXXX`** de la pharmacie sur le clavier tactile.
3. Appuyez sur **ACTIVER LA BORNE**.
4. Le nom de la pharmacie, sa couleur et tout le catalogue produits s'affichent immédiatement.

> **Rappel Menu Maintenance (réservé technicien / pharmacien) :**
> Maintenez appuyé le **coin supérieur gauche** de l'écran (zone invisible) pendant ~1 seconde — ou appuyez sur **`Échap`** sur un clavier USB. Saisissez le **Code PIN** défini en Partie 1 pour voir le **Statut rapide** (dernier ping SQL, mode *CDN Snapshot*, bouton *Forcer rafraîchissement*), **Dissocier la borne** ou **Fermer l'app**.

---

## PARTIE 4 — Recette finale obligatoire (5 min avant de quitter l'officine)

Cochez **toutes** les cases avant de repartir :

- [ ] **Apotech Manager** (`https://apotech-manager.web.app`) : bandeau **VERT** (`Service XpertPharm en ligne`).
- [ ] **Totem Apotech Kiosk** : voyant **VERT** en haut à droite, nom/couleur de l'officine corrects, photos et prix visibles.
- [ ] **Test commande bout-en-bout** :
  1. Sur le Totem, ajoutez **1 produit en stock** au panier → **VALIDER LA COMMANDE**.
  2. Le ticket **`BORNE-XXXX`** + QR Code s'affiche sur l'écran.
  3. Vérifiez dans **Apotech Manager → Commandes Borne** (icône ticket) : statut **`Injectée en caisse`**.
  4. Vérifiez au comptoir dans **XpertPharm 5** que la vente en attente **`BORNE-XXXX`** est bien arrivée avec le bon prix *(puis annulez cette vente de test dans XpertPharm)*.
- [ ] **Test Menu Maintenance** : appui long coin supérieur gauche → vérifiez le **Statut rapide** (*Dernier ping SQL* récent) et validez que le **Code PIN** personnalisé fonctionne.
- [ ] **Test redémarrage** : redémarrez le Totem → **Apotech Kiosk** doit s'ouvrir tout seul en plein écran sans intervention.
- [ ] **Sécurité** : retirez votre clé USB et assurez-vous qu'aucun mot de passe/secret ne traîne dans un fichier texte sur le Bureau.

---

## PARTIE 5 — Dépannage rapide terrain

### 5.1 Si `--check` affiche `AUTH_18456` (Windows Auth refusé)
- **Plan A (sans mot de passe SQL)** : connectez-vous sur la session Windows habituelle du pharmacien (ou Administrateur) pour tester `--check`, puis installez le service avec :
  ```powershell
  & "C:\Apotech\scripts\nssm\install_service.ps1" -DataDir "C:\Apotech\data" -ServiceAccount ".\NOM_COMPTE"
  ```
- **Plan B (si l'instance SQL bloque Windows Auth)** : demandez à l'administrateur/éditeur XpertPharm de créer un compte SQL dédié **en moindres privilèges** (jamais `sa`) :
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
  Puis passez `"AUTH_MODE": "sql"` et `"SQL_USERNAME": "apotech_sync"` dans `C:\Apotech\data\apotech_config.json`, et enregistrez le mot de passe chiffré DPAPI :
  ```powershell
  & "C:\Apotech\apotech_sync\apotech_sync.exe" --set-sql-password --data-dir "C:\Apotech\data"
  ```

### 5.2 Tableau des incidents courants

| Symptôme / Code `--check` | Cause | Solution immédiate |
|---|---|---|
| **`AUTH_18456`** | Compte Windows actif non autorisé sur SQL Server (`Invité` / `SYSTEM`). | Voir **5.1** (`-ServiceAccount` ou compte SQL `apotech_sync`). |
| **`DATABASE_4060`** | Nom de base XpertPharm erroné. | Corriger `DATABASE_NAME` dans `C:\Apotech\data\apotech_config.json`. |
| **`PERMISSION_229`** | Droits `SELECT`/`INSERT` manquants sur le compte SQL. | Accorder `SELECT` sur `STK_PRODUITS`/`STK_STOCK` (ou `"ORDERS_ENABLED": false` pour lecture seule). |
| **`ODBC_DRIVER`** | Driver SQL manquant ou mal forcé. | Laisser `"ODBC_DRIVER": ""` (détection auto gère `'SQL Server'` legacy), ou installer *Microsoft ODBC Driver 17*. |
| **`NETWORK_OR_INSTANCE`** | Service SQL arrêté ou nom d'instance incorrect. | Vérifier `Get-Service *SQL*` et démarrer *SQL Server* + *SQL Server Browser*. |
| **Voyant Totem ORANGE** | Internet OK, mais `ApotechSyncService` ou SQL est arrêté. | Sur le PC XpertPharm, lancer `C:\Apotech\scripts\nssm\diagnose_service.ps1`. |
| **Voyant Totem ROUGE** | Le Totem n'a plus accès à Internet. | Vérifier câble Ethernet / Wi-Fi sur le Totem. |
| **« Clé non configurée »** sur le Totem | Le code licence n'a pas encore été lié dans Apotech Manager. | Compléter la **Partie 1** sur `https://apotech-manager.web.app`. |

---

## PARTIE 6 — Mettre à jour un poste déjà installé (sans rien perdre)

```powershell
& "C:\Apotech\scripts\nssm\update_service.ps1" `
  -SourceDir "E:\Kit_Apotech\apotech_sync" `
  -DataDir "C:\Apotech\data"
```
*(Arrêt propre → sauvegarde automatique → mise à jour des binaires → test `--check` avec rollback auto en cas d'erreur → redémarrage. `C:\Apotech\data\` n'est jamais modifié.)*
