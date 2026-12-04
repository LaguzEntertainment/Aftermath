# TileIT golden run: tiles every case of a cases file and writes one line per
# output image: the input's SHA-256, then each written image's SHA-256. Compare
# two runs with Compare-Object or diff: any difference means the output
# changed (Aftermath/DESIGN.md §7-8).
#   powershell -File tools\golden_tileit.ps1 -Exe TileIT\release\tileit-cli.exe -Cases golden\tileit_cases.txt -Out golden\tileit-LABEL.txt
# A case's input "set:DIR/FILE" tiles the material set (--set) on a copy of
# DIR's source maps (not the *_tiled ones) in a temporary folder.
param(
	[Parameter(Mandatory)] [string]$Exe,
	[Parameter(Mandatory)] [string]$Cases,
	[Parameter(Mandatory)] [string]$Out,
	[string]$Assets = "TileIT\test_materials"
)
$ErrorActionPreference = "Stop"
Set-Location (Split-Path $PSScriptRoot -Parent)
$root = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot ".."))
$target = [IO.Path]::Combine($root, $Out)
$exePath = [IO.Path]::GetFullPath((Join-Path $root $Exe))
[IO.File]::WriteAllText($target, "")
function Add-Lines([string[]]$l) { [IO.File]::AppendAllText($target, (($l -join "`n") + "`n")) }
$tmp = Join-Path $env:TEMP "vc_golden_tileit"
function Get-Sha([string]$path) { (Get-FileHash -Algorithm SHA256 -LiteralPath $path).Hash.ToLower() }
foreach ($raw in Get-Content $Cases) {
	if ($raw -match '^\s*#' -or $raw.Trim() -eq "") { continue }
	$f = $raw.Split('|')
	$name, $input = $f[0].Trim(), $f[1].Trim()
	$opts = @($f[2].Trim().Split(' ', [StringSplitOptions]::RemoveEmptyEntries))
	if (Test-Path $tmp) { Remove-Item -Recurse -Force $tmp }
	New-Item -ItemType Directory -Force $tmp | Out-Null
	$lines = New-Object System.Collections.Generic.List[string]
	$sw = [Diagnostics.Stopwatch]::StartNew()
	if ($input.StartsWith("set:")) {
		$src = Join-Path $Assets $input.Substring(4)
		$dir = Split-Path $src -Parent
		Get-ChildItem -LiteralPath $dir -File | Where-Object { $_.BaseName -notlike "*_tiled" } | ForEach-Object {
			$lines.Add("$name input $($_.Name) $(Get-Sha $_.FullName)")
			Copy-Item -LiteralPath $_.FullName $tmp
		}
		& $exePath --set (Join-Path $tmp (Split-Path $src -Leaf)) @opts *> $null
		$ok = $LASTEXITCODE -eq 0
		$outputs = Get-ChildItem -LiteralPath $tmp -File -Filter "*_tiled.png" | Sort-Object Name
	} else {
		$src = Join-Path $Assets $input
		$lines.Add("$name input $(Get-Sha $src)")
		$written = Join-Path $tmp "$name.png"
		& $exePath $src $written @opts *> $null
		$ok = $LASTEXITCODE -eq 0 -and (Test-Path $written)
		$outputs = if ($ok) { @(Get-Item -LiteralPath $written) } else { @() }
	}
	$sec = [math]::Round($sw.Elapsed.TotalSeconds, 1)
	if (-not $ok) { $lines.Add("$name FAILED"); Add-Lines $lines; Write-Host "${name}: FAILED"; continue }
	foreach ($o in $outputs) { $lines.Add("$name output $($o.Name -replace '^' + [regex]::Escape($name) + '\.png$', 'png') $(Get-Sha $o.FullName)") }
	Add-Lines $lines
	Write-Host "${name}: done ($sec s)"
}
Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue
Write-Host "wrote $target"
