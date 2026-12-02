@echo off
setlocal enabledelayedexpansion

:: ============================================================================
:: Screen Mirror & Remote Control Helper for REDONE RO01 (scrcpy + ADB)
:: Usage:
::   control_tv.bat 192.168.1.50             (defaults to port 5555, no audio)
::   control_tv.bat 192.168.1.50:5555 --audio
::   set TVBOX_ADB=192.168.1.50:5555 && control_tv.bat
:: ============================================================================

set "TV_ADDR=%TVBOX_ADB%"
set "TV_PORT=5555"
set "AUDIO_FLAG=--no-audio"

for %%A in (%*) do (
    if /I "%%~A"=="--audio" (
        set "AUDIO_FLAG="
    ) else (
        set "ARG=%%~A"
        echo !ARG! | findstr /C:":" >nul
        if !errorlevel! equ 0 (
            set "TV_ADDR=!ARG!"
        ) else (
            set "TV_ADDR=!ARG!:%TV_PORT%"
        )
    )
)

if "%TV_ADDR%"=="" (
    echo [ERROR] Specify target IP/serial as argument or set TVBOX_ADB.
    echo Example: control_tv.bat 192.168.1.50
    exit /b 1
)

if defined SCRCPY_DIR (
    set "SCRCPY_EXE=%SCRCPY_DIR%\scrcpy.exe"
) else (
    where scrcpy.exe >nul 2>&1
    if !errorlevel! equ 0 (
        for /f "delims=" %%P in ('where scrcpy.exe') do (
            set "SCRCPY_EXE=%%P"
            goto :scrcpy_found
        )
    ) else (
        echo [ERROR] scrcpy.exe not found in PATH. Install scrcpy or set SCRCPY_DIR.
        exit /b 1
    )
)
:scrcpy_found

where adb.exe >nul 2>&1
if %errorlevel% equ 0 (
    for /f "delims=" %%P in ('where adb.exe') do (
        set "ADB=%%P"
        goto :adb_found
    )
) else if defined SCRCPY_DIR (
    set "ADB=%SCRCPY_DIR%\adb.exe"
) else (
    echo [ERROR] adb.exe not found in PATH.
    exit /b 1
)
:adb_found

echo Connecting to %TV_ADDR% ...
"%ADB%" connect %TV_ADDR%
"%ADB%" devices | findstr /C:"%TV_ADDR%" | findstr /C:"device" >nul
if %errorlevel% neq 0 (
    echo [ERROR] Could not connect to %TV_ADDR%. Check network ADB and authorization.
    exit /b 1
)

echo Launching scrcpy for %TV_ADDR% ...
"%SCRCPY_EXE%" --serial=%TV_ADDR% %AUDIO_FLAG% --video-bit-rate=4M --max-fps=30 --window-title="Android TV - RO01 (%TV_ADDR%)"
endlocal
