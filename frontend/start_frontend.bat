@echo off
chcp 65001 >nul
cd /d "%~dp0"

set "EXE_PATH=build\windows\x64\runner\Release\resipark.exe"

if /i "%~1"=="--dev" goto :run_dev
if exist "%EXE_PATH%" (
    echo Resipark masaustu uygulamasi baslatiliyor...
    start "" "%EXE_PATH%"
    exit /b 0
)

:run_dev
echo Resipark Flutter gelistirme modunda baslatiliyor...
flutter run -d windows
if errorlevel 1 (
    echo.
    echo Frontend baslatilamadi.
    pause
)
