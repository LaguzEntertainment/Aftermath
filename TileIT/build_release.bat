@echo off
rem Release build of tileit: optimised, no debug symbols (no .pdb), unused
rem code removed by the linker. Output: release\tileit.exe (the GUI: a Windows
rem program, no console window; raylib's messages go to TileIT.log in the
rem settings folder) and release\tileit-cli.exe (the same program as a console
rem program, for the command line and scripts).
rem
rem Bounds checks stay on on purpose: a clean error beats silent memory
rem corruption on an unexpected input, and they cost little here.

if not exist release mkdir release
odin build . -collection:aftermath=..\Aftermath -out:release\tileit.exe -subsystem:windows -o:speed -disable-assert -vet ^
  -extra-linker-flags:"/DEBUG:NONE /OPT:REF /OPT:ICF"
if errorlevel 1 exit /b 1
odin build . -collection:aftermath=..\Aftermath -out:release\tileit-cli.exe -o:speed -disable-assert -vet ^
  -extra-linker-flags:"/DEBUG:NONE /OPT:REF /OPT:ICF"
if errorlevel 1 exit /b 1
if exist release\tileit.pdb del release\tileit.pdb
if exist release\tileit-cli.pdb del release\tileit-cli.pdb
rem The licences travel with the binary.
copy /y LICENSE release\LICENSE.txt >nul
copy /y THIRD_PARTY_NOTICES.md release\THIRD_PARTY_NOTICES.md >nul
echo Built release\tileit.exe (GUI) and release\tileit-cli.exe (command line)
