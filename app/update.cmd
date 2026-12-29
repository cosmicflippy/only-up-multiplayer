@echo off
rem Used by the starter (Scripts\main.lua) to fetch updates. Not meant to be opened by hand.
rem   update.cmd check  <page> <folder>          gets latest.txt
rem   update.cmd get    <page> <folder> <hash>   gets update.zip, checks and unpacks it
rem   update.cmd place  <folder> <new version's folder>
setlocal
title Only Up! Multiplayer
if "%~1"=="check" goto check
if "%~1"=="get" goto get
if "%~1"=="place" goto place
exit /b 2

:check
echo Checking for updates...
if not exist "%~3" mkdir "%~3"
del /q "%~3\latest.txt" 2>nul
curl.exe -sSfL --connect-timeout 4 --max-time 8 -o "%~3\latest.txt" "%~2/latest.txt"
if errorlevel 1 exit /b 10
exit /b 0

:get
echo Updating Only Up! Multiplayer...
del /q "%~3\update.zip" 2>nul
if exist "%~3\new" rmdir /s /q "%~3\new"
curl.exe -sSfL --connect-timeout 5 --max-time 40 -o "%~3\update.zip" "%~2/update.zip"
if errorlevel 1 exit /b 20
certutil.exe -hashfile "%~3\update.zip" SHA256 | findstr.exe /i /x "%~4" >nul
if errorlevel 1 exit /b 21
mkdir "%~3\new"
tar.exe -xf "%~3\update.zip" -C "%~3\new"
if errorlevel 1 exit /b 22
del /q "%~3\update.zip" 2>nul
exit /b 0

:place
if exist "%~3" rmdir /s /q "%~3"
move "%~2\new" "%~3" >nul
if errorlevel 1 exit /b 30
exit /b 0
