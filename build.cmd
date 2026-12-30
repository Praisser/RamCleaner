@echo off
rem Builds RamCleaner.exe. Needs Visual Studio with the C++ x86 tools and a Windows SDK.
setlocal
cd /d "%~dp0"
set "VSWHERE=%ProgramFiles(x86)%\Microsoft Visual Studio\Installer\vswhere.exe"
set "VSDIR="
for /f "usebackq delims=" %%i in (`"%VSWHERE%" -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath`) do set "VSDIR=%%i"
if not defined VSDIR echo Visual Studio C++ tools were not found.& exit /b 1
call "%VSDIR%\VC\Auxiliary\Build\vcvars32.bat" >nul 2>nul || exit /b 1
if not exist build mkdir build
ml /nologo /c /coff /safeseh /W2 /WX /Fo build\RamCleaner.obj RamCleaner.asm || exit /b 1
rc /nologo /fo build\RamCleaner.res RamCleaner.rc || exit /b 1
link /nologo /SUBSYSTEM:WINDOWS,5.01 /NODEFAULTLIB /MANIFEST:NO /DYNAMICBASE /NXCOMPAT /SAFESEH /OUT:RamCleaner.exe build\RamCleaner.obj build\RamCleaner.res kernel32.lib user32.lib gdi32.lib advapi32.lib shell32.lib comctl32.lib psapi.lib ntdll.lib || exit /b 1
echo Built RamCleaner.exe
