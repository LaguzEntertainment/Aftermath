@echo off
rem Release build of adsorption: optimised, no debug symbols (no .pdb), unused
rem code removed by the linker. Output: release\adsorption.exe (the GUI: a Windows
rem program, no console window; raylib's messages go to Adsorption.log in the
rem settings folder) and release\adsorption-cli.exe (the same program as a console
rem program, for the command line and scripts).
rem
rem Bounds checks stay on on purpose: a clean error beats silent memory
rem corruption on an unexpected input, and they cost little here.

if not exist release mkdir release
odin build . -collection:aftermath=..\Aftermath -out:release\adsorption.exe -subsystem:windows -o:speed -disable-assert -vet ^
  -extra-linker-flags:"/DEBUG:NONE /OPT:REF /OPT:ICF"
if errorlevel 1 exit /b 1
odin build . -collection:aftermath=..\Aftermath -out:release\adsorption-cli.exe -o:speed -disable-assert -vet ^
  -extra-linker-flags:"/DEBUG:NONE /OPT:REF /OPT:ICF"
if errorlevel 1 exit /b 1
if exist release\adsorption.pdb del release\adsorption.pdb
if exist release\adsorption-cli.pdb del release\adsorption-cli.pdb
rem The licences travel with the binary.
copy /y LICENSE release\LICENSE.txt >nul
copy /y THIRD_PARTY_NOTICES.md release\THIRD_PARTY_NOTICES.md >nul
echo Built release\adsorption.exe (GUI) and release\adsorption-cli.exe (command line)
