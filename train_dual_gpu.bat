@echo off
rem Lance l'entrainement dual (hider + seeker) sur la GTX 1080.
rem Vide PYTHONPATH pour eviter le numpy casse du venv Hermes qui
rem ecrase celui du projet quand on lance depuis un terminal Hermes.
set PYTHONPATH=
cd /d "%~dp0"
venv\Scripts\python.exe train_dual.py
pause
