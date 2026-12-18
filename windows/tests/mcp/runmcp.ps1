$dir = "C:\Users\tankt\TypeflyTest\mcp"
Remove-Item "$dir\done.txt", "$dir\result.txt" -ErrorAction SilentlyContinue
$fx = Start-Process powershell -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File $dir\fixture.ps1" -PassThru
for ($i = 0; $i -lt 90; $i++) { $fx.Refresh(); if ($fx.MainWindowHandle -ne 0) { break }; Start-Sleep -Seconds 1 }
Start-Sleep -Seconds 2
$t = Measure-Command { & "$dir\TypeflyGuide.exe" --mcp-selftest "$dir\out" | Out-Null }
$lines = @("selftest seconds: $($t.TotalSeconds)")
try { Stop-Process -Id $fx.Id -Force -ErrorAction Stop; $lines += "fixture stopped" } catch { $lines += "fixture already gone" }
$lines | Set-Content "$dir\result.txt" -Encoding UTF8
"done" | Set-Content "$dir\done.txt"
