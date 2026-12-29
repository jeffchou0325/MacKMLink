@echo off
setlocal DisableDelayedExpansion
"%~dp0NativeKM.exe" --enable-login
if errorlevel 1 (
  echo Unable to change login. Check the existing shortcut or policy.
  pause
  exit /b 1
)
echo NativeKM login enabled.
pause
