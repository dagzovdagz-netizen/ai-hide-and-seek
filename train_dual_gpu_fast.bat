@echo off
rem Entrainement RAPIDE des deux cerveaux (hider + seeker) sur la GTX 1080.
rem - Headless : pas de fenetre de jeu, rien a l'ecran
rem - ~8x plus de pas/seconde qu'en F5 (vitesse reelle mesuree)
rem - Suis la progression dans la fenetre "AI Trainer" (rollouts)
rem Vide PYTHONPATH pour eviter le numpy casse du venv Hermes.
set PYTHONPATH=
cd /d "%~dp0"
start "AI Trainer (GPU)" venv\Scripts\python.exe train_dual.py
rem laisse python charger les modeles et ouvrir le port avant de lancer le jeu
timeout /t 8 /nobreak >nul
start "AI Hide and Seek (headless)" "C:\Users\DaGz05\Desktop\GODOT4\Godot_v4.7.1-stable_win64.exe" --path "%~dp0" --speedup=4 --fixed-fps 2000 --headless --action-repeat=1
pause
