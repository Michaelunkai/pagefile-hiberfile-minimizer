@echo off
setlocal
set "ROOT=%~dp0"
set "CSC=%WINDIR%\Microsoft.NET\Framework64\v4.0.30319\csc.exe"
if not exist "%CSC%" (
  echo Missing csc.exe: %CSC% 1>&2
  exit /b 1
)
if not exist "%ROOT%bin" mkdir "%ROOT%bin"
"%CSC%" /nologo /target:exe /platform:anycpu /out:"%ROOT%bin\PagefileHiberfileMinimizer.exe" "%ROOT%src\PagefileHiberfileMinimizerLauncher.cs"
exit /b %ERRORLEVEL%
