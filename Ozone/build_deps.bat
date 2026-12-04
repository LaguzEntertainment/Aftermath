@echo off
rem OzoneUV's C and C++ dependencies (xatlas, ufbx, stb_image) are
rem Aftermath's: this rebuilds them with ..\Aftermath\build_deps.bat. Only
rem needed when a third_party source changes: the built .lib files are kept
rem in the repository, so a normal build needs nothing but the Odin compiler.
call "%~dp0..\Aftermath\build_deps.bat"
