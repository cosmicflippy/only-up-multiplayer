@echo off
title Only Up! Multiplayer - uninstall
if exist "%~dp0files\setup.ps1" goto run
echo Unzip the whole download first, then run Uninstall.bat again.
goto end
:run
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0files\setup.ps1" -Remove %*
:end
echo.
pause
