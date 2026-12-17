@echo off
setlocal
"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -NonInteractive -File "%~dp0KMLink-Diagnostics.ps1"
if errorlevel 1 echo Diagnostics did not finish. See the message above.
pause
