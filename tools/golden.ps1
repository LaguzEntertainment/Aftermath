# Golden run: unwraps every case of a cases file with --uv-hash and writes one
# line per hash: the model's SHA-256, the UV fingerprints, the written file's
# SHA-256. Compare two runs with fc.exe or diff: any difference means the
# output changed (Aftermath/DESIGN.md §7-8).
#   powershell -File tools\golden.ps1 -Exe PATH -Cases golden\ozoneuv_cases.txt -Out golden\ozoneuv-LABEL.txt
param(
	[Parameter(Mandatory)] [string]$Exe,
	[Parameter(Mandatory)] [string]$Cases,
	[Parameter(Mandatory)] [string]$Out,
	[string]$Assets = "test_assets"
)
$ErrorActionPreference = "Stop"
Set-Location (Split-Path $PSScriptRoot -Parent)
$root = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot ".."))
$target = [IO.Path]::Combine($root, $Out)
[IO.File]::WriteAllText($target, "")
function Add-Lines([string[]]$l) { [IO.File]::AppendAllText($target, (($l -join "`n") + "`n")) }
$tmp = Join-Path $env:TEMP "vc_golden"
New-Item -ItemType Directory -Force $tmp | Out-Null
function Get-Sha([string]$path) { (Get-FileHash -Algorithm SHA256 -LiteralPath $path).Hash.ToLower() }
foreach ($raw in Get-Content $Cases) {
	if ($raw -match '^\s*#' -or $raw.Trim() -eq "") { continue }
	$f = $raw.Split('|')
	$name, $model, $ext = $f[0].Trim(), (Join-Path $Assets $f[1].Trim()), $f[2].Trim()
	$opts = @($f[3].Trim().Split(' ', [StringSplitOptions]::RemoveEmptyEntries))
	$lines = New-Object System.Collections.Generic.List[string]
	$lines.Add("$name model $(Get-Sha $model)")
	$written = Join-Path $tmp "$name.$ext"
	Remove-Item $written -ErrorAction SilentlyContinue
	$sw = [Diagnostics.Stopwatch]::StartNew()
	$log = & $Exe $model $written @opts --uv-hash 2>&1
	$sec = [math]::Round($sw.Elapsed.TotalSeconds, 1)
	if ($LASTEXITCODE -ne 0) { $lines.Add("$name FAILED"); Add-Lines $lines; Write-Host "${name}: FAILED"; continue }
	foreach ($l in $log) { if ("$l" -match '^uv-hash (\w+) ([0-9a-f]+)') { $lines.Add("$name $($Matches[1]) $($Matches[2])") } }
	$lines.Add("$name file $(Get-Sha $written)")
	Add-Lines $lines
	Write-Host "${name}: done ($sec s)"
}
Write-Host "wrote $target"
