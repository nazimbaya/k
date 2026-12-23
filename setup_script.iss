; Script Inno Setup pour Kapsul Borne Interactive + Service Workflow (--onedir)
; Génère un fichier d'installation auto-contenu (.exe) prêt pour tout PC Windows

#define MyAppName "Kapsul Borne"
#define MyAppVersion "2.0.0"
#define MyAppPublisher "Kapsul Tech"
#define MyAppExeName "catalogue_borne.exe"

[Setup]
AppId={{A3D2F1E0-9999-0000-KAPSUL-BORNE}}
AppName={#MyAppName}
AppVersion={#MyAppVersion}
AppPublisher={#MyAppPublisher}
DefaultDirName={autopf}\{#MyAppName}
DisableProgramGroupPage=yes
; Emplacement de sortie de l'installateur généré (.exe)
OutputDir=dist
OutputBaseFilename=Installation_Kapsul_Borne
Compression=lzma2/max
SolidCompression=yes
WizardStyle=modern

[Languages]
Name: "french"; MessagesFile: "compiler:Languages\French.isl"

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"; Flags: checkedonce

[Dirs]
; Dossier de données/config/logs inscriptible hors Program Files (sécurisé pour service NSSM)
Name: "{commonappdata}\KapsulSync"; Permissions: users-modify
Name: "{commonappdata}\KapsulSync\logs"; Permissions: users-modify

[Files]
; 1. Fichiers de l'application Flutter Release (toutes les DLLs, exécutable et assets)
Source: "build\windows\x64\runner\Release\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs; Excludes: "Output\*,installer\*,*.iss,*.lib,*.exp"

; 2. Service Python Workflow en mode --onedir (sans clés ni config privée)
Source: "dist\kapsul_workflow\*"; DestDir: "{app}\kapsul_workflow"; Flags: ignoreversion recursesubdirs createallsubdirs

; 3. Modèle de configuration et scripts NSSM d'installation/diagnostic
Source: "kapsul_config.example.json"; DestDir: "{commonappdata}\KapsulSync"; Flags: onlyifdoesntexist
Source: "scripts\nssm\*"; DestDir: "{app}\scripts\nssm"; Flags: ignoreversion recursesubdirs createallsubdirs

; 4. Fichier d'installation Visual C++ Redistributable
Source: "VC_redist.x64.exe"; DestDir: "{tmp}"; Flags: deleteafterinstall

[Icons]
Name: "{autoprograms}\{#MyAppName}"; Filename: "{app}\{#MyAppExeName}"
Name: "{autodesktop}\{#MyAppName}"; Filename: "{app}\{#MyAppExeName}"; Tasks: desktopicon
Name: "{autoprograms}\Kapsul Service Sync (Diagnostic)"; Filename: "{app}\kapsul_workflow\kapsul_workflow.exe"; Parameters: "--check"

[Run]
; 1. Installation silencieuse et automatique des Runtime Visual C++ si non installés sur la machine cible
Filename: "{tmp}\VC_redist.x64.exe"; Parameters: "/install /passive /norestart"; StatusMsg: "Installation des composants Microsoft Visual C++ requis..."; Flags: waituntilterminated

; 2. Lancement de l'application à la fin de l'installation
Filename: "{app}\{#MyAppExeName}"; Description: "{cm:LaunchProgram,{#StringChange(MyAppName, '&', '&&')}}"; Flags: nowait postinstall skipifsilent
