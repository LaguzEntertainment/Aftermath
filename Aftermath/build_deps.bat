@echo off
rem Rebuilds Aftermath's C dependencies as static libraries. They use the DLL
rem C runtime (/MD), like the raylib.lib that ships with Odin. Only needed when
rem a third_party source changes: the built .lib files are kept in the
rem repository, so a normal build needs nothing but the Odin compiler.
rem
rem Needs Visual Studio's C++ tools (found with vswhere).

setlocal
cd /d "%~dp0"
where cl >nul 2>nul
if not errorlevel 1 goto have_cl
set "VSWHERE=%ProgramFiles(x86)%\Microsoft Visual Studio\Installer\vswhere.exe"
for /f "usebackq delims=" %%i in (`"%VSWHERE%" -latest -property installationPath`) do set "VS=%%i"
call "%VS%\VC\Auxiliary\Build\vcvars64.bat" >nul
:have_cl

rem bitmap: a private copy of stb_image behind a small shim.
cl /nologo /c /O2 /MD /DNDEBUG bitmap\native\aftermath_image.c /Fo:bitmap\lib\aftermath_image.obj
if errorlevel 1 exit /b 1
lib /nologo /OUT:bitmap\lib\aftermath_image.lib bitmap\lib\aftermath_image.obj
if errorlevel 1 exit /b 1
del bitmap\lib\aftermath_image.obj
echo Built bitmap\lib\aftermath_image.lib

rem model/fbx: ufbx (MIT) plus the shim that flattens a scene into triangles.
cl /nologo /c /O2 /MD /DNDEBUG model\fbx\third_party\ufbx\ufbx.c /Fo:model\fbx\lib\ufbx.obj
if errorlevel 1 exit /b 1
cl /nologo /c /O2 /MD /DNDEBUG model\fbx\native\aftermath_fbx.c /Fo:model\fbx\lib\aftermath_fbx.obj
if errorlevel 1 exit /b 1
lib /nologo /OUT:model\fbx\lib\aftermath_fbx.lib model\fbx\lib\ufbx.obj model\fbx\lib\aftermath_fbx.obj
if errorlevel 1 exit /b 1
del model\fbx\lib\ufbx.obj model\fbx\lib\aftermath_fbx.obj
echo Built model\fbx\lib\aftermath_fbx.lib

rem uv/xatlas: xatlas (MIT, with OzoneUV's opt-in patch), C API.
cl /nologo /c /O2 /MD /EHsc /std:c++17 /DXATLAS_C_API=1 /DNDEBUG uv\xatlas\third_party\xatlas\source\xatlas\xatlas.cpp /Fo:uv\xatlas\lib\xatlas.obj
if errorlevel 1 exit /b 1
lib /nologo /OUT:uv\xatlas\lib\xatlas.lib uv\xatlas\lib\xatlas.obj
if errorlevel 1 exit /b 1
del uv\xatlas\lib\xatlas.obj
echo Built uv\xatlas\lib\xatlas.lib
