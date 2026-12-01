@echo off
chcp 65001 >nul
setlocal
rem One-click launcher written by app-debloat (New-AppScript -LauncherDir). UTF-8, read after chcp 65001.
rem It runs only the script next to it and never downloads anything.
rem It elevates powershell.exe itself, not this file: cmd /C would split a quoted path at "&".
set "AD_PS1=%~dp0ContosoPinyinDebloat.ps1"
title Contoso Pinyin IME 撤销
if not exist "%AD_PS1%" goto :missing
fltmc >nul 2>&1
if errorlevel 1 goto :elevate
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%AD_PS1%" -Uninstall -Interactive
set "AD_CODE=%errorlevel%"
endlocal & exit /b %AD_CODE%

:elevate
echo 正在请求管理员权限，弹窗问是否允许时请点“是”。
powershell.exe -NoProfile -ExecutionPolicy Bypass -Command "try { $q = [char]34; Start-Process -FilePath (Join-Path $PSHOME 'powershell.exe') -Verb RunAs -ArgumentList ('-NoProfile -ExecutionPolicy Bypass -File ' + $q + $env:AD_PS1 + $q + ' -Uninstall -Interactive') -ErrorAction Stop } catch { exit 1 }"
if errorlevel 1 goto :declined
endlocal & exit /b 0

:declined
echo 没有拿到管理员权限，什么都没改。
pause
endlocal & exit /b 2

:missing
echo 找不到 ContosoPinyinDebloat.ps1，请把它和本文件放在同一个文件夹里再双击。
pause
endlocal & exit /b 2
