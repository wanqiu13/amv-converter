@echo off
setlocal EnableExtensions EnableDelayedExpansion
if "%~1"=="" (
  echo Drag one or more video files onto this .cmd file.
  echo.
  echo Output: next to each input file, same name with .amv
  pause
  exit /b 0
)

set "FF=%~dp0bin\ffmpeg.exe"
if not exist "%FF%" (
  echo ffmpeg.exe was not found:
  echo   %FF%
  pause
  exit /b 1
)

for %%F in (%*) do call :convert "%%~fF"
echo.
echo All done.
pause
exit /b 0

:convert
set "IN=%~1"
if not exist "!IN!" (
  echo File not found: "!IN!"
  exit /b 1
)
set "BASE=%~dpn1"
set "OUT=!BASE!.amv"
set /a N=1
:unique
if exist "!OUT!" (
  set "OUT=!BASE! (!N!).amv"
  set /a N+=1
  goto unique
)
echo.
echo Converting: "!IN!"
"%FF%" -y -hide_banner -nostdin -i "!IN!" -map 0:v:0 -map 0:a:0 -vf "scale=320:180:force_original_aspect_ratio=decrease,pad=320:240:(ow-iw)/2:(oh-ih)/2:black,fps=25" -c:v amv -q:v 2 -pix_fmt yuvj420p -c:a adpcm_ima_amv -block_size 882 -ar 22050 -ac 1 -strict -1 -f amv "!OUT!"
if errorlevel 1 (
  echo Failed: "!IN!"
  del /q "!OUT!" 2>nul
  exit /b 1
)
echo Done: "!OUT!"
exit /b 0
