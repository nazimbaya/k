; Script Inno Setup pour Kapsul Borne
; A SAUVEGARDER DANS LE DOSSIER DU PROJET (C:\Users\Nazim\Desktop\kapsul\)

#define MyAppName "Kapsul Borne"
#define MyAppVersion "1.0"
#define MyAppPublisher "Kapsul Tech"
#define MyAppExeName "catalogue_borne.exe"

[Setup]
; Identifiant unique de l'app (généré aléatoirement pour vous)
AppId={{A3D2F1E0-9999-0000-KAPSUL-BORNE}}
AppName={#MyAppName}
AppVersion={#MyAppVersion}
AppPublisher={#MyAppPublisher}
DefaultDirName={autopf}\{#MyAppName}
DisableProgramGroupPage=yes
; Créer l'installateur sur le Bureau
OutputDir=C:\Users\Nazim\Desktop
OutputBaseFilename=Installation_Borne
Compression=lzma
SolidCompression=yes
WizardStyle=modern
; Icône de l'installateur (optionnel, sinon supprimer la ligne)
; SetupIconFile=assets\icon.ico 

[Languages]
Name: "french"; MessagesFile: "compiler:Languages\French.isl"

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"; Flags: unchecked

[Files]
; 1. Les fichiers de l'application Flutter (le dossier Release complet)
; Le chemin est relatif à l'emplacement de ce script
Source: "build\windows\x64\runner\Release\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

; 2. Le fichier d'installation C++ (qu'on a mis à la racine du projet)
Source: "vc_redist.x64.exe"; DestDir: "{tmp}"; Flags: deleteafterinstall

[Icons]
Name: "{autoprograms}\{#MyAppName}"; Filename: "{app}\{#MyAppExeName}"
Name: "{autodesktop}\{#MyAppName}"; Filename: "{app}\{#MyAppExeName}"; Tasks: desktopicon

[Run]
; 1. INSTALLATION AUTOMATIQUE DU C++
; On lance l'installation en mode passif (sans interface bloquante) et sans redémarrage forcé
Filename: "{tmp}\vc_redist.x64.exe"; Parameters: "/install /passive /norestart"; StatusMsg: "Installation des composants Microsoft Visual C++ nécessaires..."; Flags: waituntilterminated

; 2. Lancer l'application à la fin
Filename: "{app}\{#MyAppExeName}"; Description: "{cm:LaunchProgram,{#StringChange(MyAppName, '&', '&&')}}"; Flags: nowait postinstall skipifsilent