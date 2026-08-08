@echo off
rem Entrainement VISIBLE : fenetre de jeu + boutons de vitesse x1..x32.
rem Le serveur python demarre, attend que le port 11008 soit ouvert,
rem puis lance le jeu automatiquement (pas besoin de F5 ni de l'editeur).
rem Suis la progression dans la fenetre "AI Trainer" (rollouts).
set PYTHONPATH=
cd /d "%~dp0"
start "AI Trainer (GPU)" venv\Scripts\python.exe -u train_dual.py
:wait_port
timeout /t 1 /nobreak >nul
netstat -ano | findstr ":11008" | findstr "LISTENING" >nul 2>&1
if errorlevel 1 goto wait_port
start "" "C:\Users\DaGz05\Desktop\GODOT4\Godot_v4.7.1-stable_win64.exe" --path "%~dp0" --speedup=1 --action-repeat=8
pause
