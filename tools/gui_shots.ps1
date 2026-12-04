# GUI screenshots: runs a tool's --autotest once per case of a cases file and
# writes one line per picture: its name and SHA-256. Compare two runs with
# Compare-Object or diff: a difference means the interface looks different
# (used when GUI code moves into Aftermath's ui, DESIGN.md §12 step 8).
#   powershell -File tools\gui_shots.ps1 -Tool ozoneuv -Exe Ozone\release\OzoneUV.exe -Cases golden\ozoneuv_gui.txt -Out golden\ozoneuv-gui-LABEL.txt [-Keep DIR]
# Cases: name | input ("-": none) | VAR=value VAR=value ...
# OzoneUV runs "--autotest OUT [model]"; TileIT "--autotest IN OUT" (always
# with an input).
param(
	[Parameter(Mandatory)] [ValidateSet("ozoneuv", "tileit")] [string]$Tool,
	[Parameter(Mandatory)] [string]$Exe,
	[Parameter(Mandatory)] [string]$Cases,
	[Parameter(Mandatory)] [string]$Out,
	[string]$Keep = ""
)
$ErrorActionPreference = "Stop"
Set-Location (Split-Path $PSScriptRoot -Parent)
$root = (Get-Location).Path
$exePath = [IO.Path]::GetFullPath((Join-Path $root $Exe))
$dir = if ($Keep -ne "") { [IO.Path]::GetFullPath((Join-Path $root $Keep)) } else { Join-Path $env:TEMP "vc_gui_shots" }
New-Item -ItemType Directory -Force $dir | Out-Null
Get-ChildItem $dir -Filter *.png | Remove-Item
$lines = New-Object System.Collections.Generic.List[string]
foreach ($raw in Get-Content $Cases) {
	if ($raw -match '^\s*#' -or $raw.Trim() -eq "") { continue }
	$f = $raw.Split('|')
	$name, $input = $f[0].Trim(), $f[1].Trim()
	$vars = @()
	if ($f.Count -gt 2) { $vars = @($f[2].Trim().Split(' ', [StringSplitOptions]::RemoveEmptyEntries)) }
	foreach ($v in $vars) { $k, $val = $v.Split('=', 2); Set-Item "env:$k" ($val -replace '_', ' ') }
	$shot = "$name.png" # raylib saves screenshots relative to the working directory
	$inPath = if ($input -ne "-") { [IO.Path]::GetFullPath((Join-Path $root $input)) } else { "" }
	if ($Tool -eq "ozoneuv") {
		$a = @("--autotest", $shot); if ($inPath -ne "") { $a += $inPath }
	} else {
		$a = @("--autotest", $inPath, $shot)
	}
	$p = Start-Process -FilePath $exePath -ArgumentList ($a | ForEach-Object { '"' + $_ + '"' }) -Wait -PassThru -WorkingDirectory $dir
	foreach ($v in $vars) { $k = $v.Split('=', 2)[0]; Remove-Item "env:$k" }
	$stem = [IO.Path]::GetFileNameWithoutExtension($shot)
	$pics = @(Get-ChildItem $dir -Filter "$stem*.png" | Where-Object { $_.BaseName -eq $stem -or $_.BaseName.StartsWith("${stem}_") } | Sort-Object Name)
	if ($pics.Count -eq 0) { $lines.Add("$name MISSING (exit $($p.ExitCode))") }
	foreach ($pic in $pics) { $lines.Add("$($pic.BaseName) $((Get-FileHash -Algorithm SHA256 $pic.FullName).Hash.ToLower())") }
	Write-Host "${name}: $($pics.Count) picture(s)"
}
[IO.File]::WriteAllText((Join-Path $root $Out), (($lines -join "`n") + "`n"))
Write-Host "wrote $Out"
