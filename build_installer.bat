@echo off
setlocal
chcp 65001 > nul
echo ========================================================
echo   GENERATEUR D'EXECUTABLE ET INSTALLATEUR KAPSUL BORNE
echo ========================================================
echo.

echo [1/3] Compilation du service Python kapsul_workflow (--onedir)...
pyinstaller --clean --noconfirm kapsul_workflow.spec
if %ERRORLEVEL% NEQ 0 (
    echo.
    echo [ERREUR] La compilation PyInstaller de kapsul_workflow a echoue.
    pause
    exit /b %ERRORLEVEL%
)

echo.
echo [2/3] Compilation du projet Flutter en Release Windows...
call flutter build windows --release
if %ERRORLEVEL% NEQ 0 (
    echo.
    echo [ERREUR] La compilation Flutter a echoue.
    pause
    exit /b %ERRORLEVEL%
)

echo.
echo [3/3] Generation de l'installateur Windows (.exe) avec Inno Setup...
set "ISCC_CMD="
where ISCC >nul 2>nul
if %ERRORLEVEL% EQU 0 (
    set "ISCC_CMD=ISCC"
) else if exist "%LOCALAPPDATA%\Programs\Inno Setup 6\ISCC.exe" (
    set "ISCC_CMD=%LOCALAPPDATA%\Programs\Inno Setup 6\ISCC.exe"
) else if exist "%ProgramFiles(x86)%\Inno Setup 6\ISCC.exe" (
    set "ISCC_CMD=%ProgramFiles(x86)%\Inno Setup 6\ISCC.exe"
) else if exist "%ProgramFiles%\Inno Setup 6\ISCC.exe" (
    set "ISCC_CMD=%ProgramFiles%\Inno Setup 6\ISCC.exe"
)

if "%ISCC_CMD%"=="" (
    echo.
    echo [ERREUR] Inno Setup (ISCC.exe) est introuvable. Installez Inno Setup 6 ou ajoutez-le au PATH.
    pause
    exit /b 1
)

"%ISCC_CMD%" setup_script.iss
if %ERRORLEVEL% EQ 0 (
    echo.
    echo ========================================================
    echo [OK] INSTALLATEUR CREE AVEC SUCCES !
    echo Fichier disponible dans : dist\Installation_Kapsul_Borne.exe
    echo ========================================================
) else (
    echo.
    echo [ERREUR] Echec lors de la generation de l'installateur Inno Setup.
)

pause
endlocal
