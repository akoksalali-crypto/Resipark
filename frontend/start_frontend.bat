@echo off
chcp 65001 >nul
cd /d "%~dp0"

if /i "%~1"=="--dev" goto :run_dev

set "EXE_DIR=%~dp0build\windows\x64\runner\Release"
if exist "%EXE_DIR%\Resipark_lpr.exe" (
    if exist "%EXE_DIR%\data\app.so" (
        echo Resipark masaustu uygulamasi baslatiliyor...
        start "" /D "%EXE_DIR%" "Resipark_lpr.exe"
        exit /b 0
    )
    echo [HATA] Release paketi eksik: data\app.so bulunamadi.
    echo Lutfen temiz release derlemesi alin: flutter clean ^&^& flutter build windows --release
    pause
    exit /b 1
)

:run_dev
echo Resipark Flutter gelistirme modunda baslatiliyor...
flutter run -d windows
if errorlevel 1 (
    echo.
    echo Frontend baslatilamadi.
    pause
)
