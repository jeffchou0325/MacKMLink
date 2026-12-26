@echo off
setlocal
cd /d "%~dp0"
for /f "usebackq tokens=*" %%v in (`"%ProgramFiles(x86)%\Microsoft Visual Studio\Installer\vswhere.exe" -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath`) do set "VSROOT=%%v"
if not defined VSROOT exit /b 2
call "%VSROOT%\VC\Auxiliary\Build\vcvars64.bat" >nul
if errorlevel 1 exit /b 3
cl /nologo /std:c++17 /EHsc /W4 /WX /utf-8 /O2 /MT /DUNICODE /D_UNICODE /Fe:NativeKM.exe main.cpp setupapi.lib cfgmgr32.lib winusb.lib ole32.lib advapi32.lib wtsapi32.lib bcrypt.lib user32.lib shell32.lib oleaut32.lib uuid.lib
if errorlevel 1 exit /b 4
NativeKM.exe --offline
exit /b %errorlevel%
