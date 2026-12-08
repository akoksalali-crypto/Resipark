@echo off
chcp 65001 >nul

echo ============================================================
echo   SmartPark LPR - LAN Guvenlik Duvari Kurali (TCP 8000)
echo ============================================================
echo Not: Bu script Yonetici (Run as Administrator) olarak calistirilmalidir.
echo.

netsh advfirewall firewall delete rule name="SmartPark LPR Backend (TCP 8000)" >nul 2>&1
netsh advfirewall firewall add rule name="SmartPark LPR Backend (TCP 8000)" dir=in action=allow protocol=TCP localport=8000 profile=private,domain
if errorlevel 1 (
    echo.
    echo HATA: Kural eklenemedi. Lutfen sag tiklayip "Yonetici olarak calistir" secin.
    pause
    exit /b 1
)

echo.
echo Basarili! Yerel agdaki (LAN) Yonetim PC'si bu bilgisayara 8000 portundan baglanabilir.
echo backend\.env dosyasinda API_HOST=0.0.0.0 ayarli oldugundan emin olun.
pause
