@echo off
rem Tests every Aftermath package: `odin test` where a package has tests,
rem `odin check` (compile and vet only) where it has none yet. Stops at the
rem first failure and says which package. Run before every change lands.

setlocal
cd /d "%~dp0"
set FLAGS=-collection:aftermath=. -vet -strict-style

for %%p in (par solve mesh spatial remesh graph bitmap bake model model/fbx uv gpu ui) do (
	echo == %%p
	odin test %%p %FLAGS% -define:ODIN_TEST_LOG_LEVEL=warning
	if errorlevel 1 ( echo FAILED: %%p & exit /b 1 )
)
for %%p in (platform uv/xatlas) do (
	echo == %%p ^(compile only^)
	odin check %%p -no-entry-point %FLAGS%
	if errorlevel 1 ( echo FAILED: %%p & exit /b 1 )
)
echo All Aftermath packages passed.
