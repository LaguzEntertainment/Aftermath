# Counts the differing pixels of same-named PNGs in two folders (made by
# gui_shots.ps1 -Keep) and the box around them, per picture.
#   powershell -File tools\gui_compare.ps1 -A DIR1 -B DIR2
param([Parameter(Mandatory)] [string]$A, [Parameter(Mandatory)] [string]$B)
$ErrorActionPreference = "Stop"
Add-Type -AssemblyName System.Drawing
Add-Type -TypeDefinition @"
using System; using System.Drawing; using System.Drawing.Imaging; using System.Runtime.InteropServices;
public static class PixDiff {
	public static int[] Diff(string a, string b) {
		using (var x = new Bitmap(a)) using (var y = new Bitmap(b)) {
			if (x.Width != y.Width || x.Height != y.Height) return new int[] { -1, 0, 0, 0, 0 };
			var r = new Rectangle(0, 0, x.Width, x.Height);
			var dx = x.LockBits(r, ImageLockMode.ReadOnly, PixelFormat.Format32bppArgb);
			var dy = y.LockBits(r, ImageLockMode.ReadOnly, PixelFormat.Format32bppArgb);
			int n = dx.Stride * x.Height; var px = new byte[n]; var py = new byte[n];
			Marshal.Copy(dx.Scan0, px, 0, n); Marshal.Copy(dy.Scan0, py, 0, n);
			x.UnlockBits(dx); y.UnlockBits(dy);
			int c = 0, x0 = int.MaxValue, y0 = int.MaxValue, x1 = -1, y1 = -1;
			for (int j = 0; j < x.Height; j++) for (int i = 0; i < x.Width; i++) {
				int o = j * dx.Stride + i * 4;
				if (px[o] != py[o] || px[o+1] != py[o+1] || px[o+2] != py[o+2] || px[o+3] != py[o+3]) {
					c++; x0 = Math.Min(x0, i); y0 = Math.Min(y0, j); x1 = Math.Max(x1, i); y1 = Math.Max(y1, j);
				}
			}
			return new int[] { c, x0, y0, x1, y1 };
		}
	}
}
"@ -ReferencedAssemblies System.Drawing
foreach ($f in Get-ChildItem $A -Filter *.png | Sort-Object Name) {
	$other = Join-Path $B $f.Name
	if (-not (Test-Path $other)) { "{0,-16} missing in B" -f $f.BaseName; continue }
	$d = [PixDiff]::Diff($f.FullName, $other)
	if ($d[0] -lt 0) { "{0,-16} sizes differ" -f $f.BaseName }
	elseif ($d[0] -eq 0) { "{0,-16} same" -f $f.BaseName }
	else { "{0,-16} {1} px differ, box {2},{3} - {4},{5}" -f $f.BaseName, $d[0], $d[1], $d[2], $d[3], $d[4] }
}
