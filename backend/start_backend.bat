@echo off
chcp 65001 >nul
cd /d "%~dp0"

echo ==================================================
echo   Resipark - Yerel Backend Baslatiliyor (Port 8001)
echo ==================================================

if not exist ".venv\Scripts\python.exe" (
    echo [1/3] Python sanal ortami .venv olusturuluyor...
    py -3.12 -m venv .venv 2>nul || py -3.11 -m venv .venv 2>nul || python -m venv .venv
    if errorlevel 1 (
        echo HATA: Python 3.11+ kurulu ve PATH icinde olmali.
        pause
        exit /b 1
    )
    echo [2/3] Gerekli paketler yukleniyor...
    .\.venv\Scripts\python.exe -m pip install --upgrade pip
    .\.venv\Scripts\python.exe -m pip install -r requirements.txt
    if errorlevel 1 (
        echo HATA: Paket kurulumu basarisiz oldu.
        pause
        exit /b 1
    )
    if exist "requirements-ai.txt" (
        if not "%ANPR_AUTO_INSTALL%"=="0" (
            echo [3/3] Plaka tanima ^(ANPR/OCR^) paketleri yukleniyor...
            .\.venv\Scripts\python.exe -m pip install -r requirements-ai.txt
            if errorlevel 1 (
                echo UYARI: ANPR/OCR paketleri kurulamadi; sistem manuel/simulasyon modunda baslatilacak.
                set ANPR_AUTO_INSTALL=0
            )
        )
    )
)

echo.
echo Swagger API : http://127.0.0.1:8001/docs
echo WebSocket   : ws://127.0.0.1:8001/ws
echo Veritabani  : Yerel SQLite (WAL) - ayarlar: backend\.env
echo.

.\.venv\Scripts\python.exe main.py
if errorlevel 1 (
    echo.
    echo Backend hata ile durdu.
    pause
)
