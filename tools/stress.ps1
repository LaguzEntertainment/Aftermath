# Determinism under load: unwraps one model several times at once, for a
# number of rounds, and checks that every run gives the same UV fingerprint.
# A golden run (golden.ps1) runs one model at a time and can miss results
# that depend on memory layout or timing; running several copies at once
# shuffles both. It found OzoneUV's cross-field bug (2026-12-03): the
# border loop iterated a map, whose order depends on the map's address, and
# the fossil clock came out different in about one run in four.
#   powershell -File tools\stress.ps1 -Exe PATH [-Model PATH] [-Rounds 6] [-Parallel 4]
param(
	[Parameter(Mandatory)] [string]$Exe,
	[string]$Model = "test_assets\reloj-foxil\source\reloj fossil.glb",
	[int]$Rounds = 6,
	[int]$Parallel = 4
)
$ErrorActionPreference = "Stop"
$root = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot ".."))
Set-Location $root
$exePath = [IO.Path]::GetFullPath($Exe)
$all = @()
foreach ($round in 1..$Rounds) {
	$jobs = 1..$Parallel | ForEach-Object {
		$i = $_
		Start-Job -ScriptBlock {
			param($root, $exe, $model, $i)
			Set-Location $root
			& $exe $model (Join-Path $env:TEMP "vc_stress_$i.glb") --uv-hash 2>&1 | Where-Object { "$_" -match '^uv-hash all ' }
		} -ArgumentList $root, $exePath, $Model, $i
	}
	$jobs | Wait-Job | Out-Null
	$h = $jobs | ForEach-Object { ("" + (Receive-Job $_)) -replace '^uv-hash all ', '' }
	$jobs | Remove-Job
	$all += $h
	Write-Host ("round ${round}: " + (($h | ForEach-Object { $_.Substring(0, [Math]::Min(12, $_.Length)) }) -join ' '))
}
$distinct = @($all | Select-Object -Unique).Count
if ($distinct -eq 1) { Write-Host "deterministic: $($all.Count) runs, one result"; exit 0 }
Write-Host "NOT deterministic: $($all.Count) runs, $distinct different results"
exit 1
