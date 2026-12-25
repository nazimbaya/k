; Script Inno Setup pour Apotech Kiosk + Service Apotech Sync (--onedir)
; Génère un fichier d'installation auto-contenu (.exe) prêt pour tout PC Windows

#define MyAppName "Apotech Kiosk"
#define MyAppVersion "2.0.0"
#define MyAppPublisher "Apotech"
#define MyAppExeName "catalogue_borne.exe"

[Setup]
AppId={{A3D2F1E0-9999-0000-APOTECH-KIOSK}}
AppName={#MyAppName}
AppVersion={#MyAppVersion}
AppPublisher={#MyAppPublisher}
DefaultDirName=C:\Apotech
DisableProgramGroupPage=yes
SetupIconFile=assets\apotech_sync.ico
; Emplacement de sortie de l'installateur généré (.exe)
OutputDir=dist
OutputBaseFilename=Installation_Apotech_Kiosk
Compression=lzma2/max
SolidCompression=yes
WizardStyle=modern

[Languages]
Name: "french"; MessagesFile: "compiler:Languages\French.isl"

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"; Flags: checkedonce

[Dirs]
; Dossier de données/config/logs inscriptible dans C:\Apotech\data (sécurisé pour service NSSM)
Name: "{app}\data"; Permissions: users-modify
Name: "{app}\data\logs"; Permissions: users-modify

[Files]
; 1. Fichiers de l'application Flutter Release (toutes les DLLs, exécutable et assets)
Source: "build\windows\x64\runner\Release\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs; Excludes: "Output\*,installer\*,*.iss,*.lib,*.exp"

; 2. Service Python Apotech Sync en mode --onedir (sans clés ni config privée)
Source: "dist\apotech_sync\*"; DestDir: "{app}\apotech_sync"; Flags: ignoreversion recursesubdirs createallsubdirs

; 3. Modèle de configuration et scripts NSSM d'installation/diagnostic
Source: "apotech_config.example.json"; DestDir: "{app}\data"; Flags: onlyifdoesntexist
Source: "scripts\nssm\*"; DestDir: "{app}\scripts\nssm"; Flags: ignoreversion recursesubdirs createallsubdirs

; 4. Fichier d'installation Visual C++ Redistributable
Source: "VC_redist.x64.exe"; DestDir: "{tmp}"; Flags: deleteafterinstall

[Icons]
Name: "{autoprograms}\{#MyAppName}"; Filename: "{app}\{#MyAppExeName}"
Name: "{autodesktop}\{#MyAppName}"; Filename: "{app}\{#MyAppExeName}"; Tasks: desktopicon
Name: "{autoprograms}\Apotech Sync (Diagnostic)"; Filename: "{app}\apotech_sync\apotech_sync.exe"; Parameters: "--check --data-dir C:\Apotech\data"

[Run]
; 1. Installation silencieuse et automatique des Runtime Visual C++ si non installés sur la machine cible
Filename: "{tmp}\VC_redist.x64.exe"; Parameters: "/install /passive /norestart"; StatusMsg: "Installation des composants Microsoft Visual C++ requis..."; Flags: waituntilterminated

; 2. Lancement de l'application à la fin de l'installation
Filename: "{app}\{#MyAppExeName}"; Description: "{cm:LaunchProgram,{#StringChange(MyAppName, '&', '&&')}}"; Flags: nowait postinstall skipifsilent
