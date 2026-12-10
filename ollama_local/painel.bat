@echo off
cd /d "%~dp0"
if not exist "streamlit-env\Scripts\streamlit.exe" (
    echo Streamlit nao instalado. Abra o menu.bat e use a opcao S para instalar.
    pause
    exit /b
)
streamlit-env\Scripts\streamlit.exe run app.py --server.address 127.0.0.1 --browser.gatherUsageStats false
