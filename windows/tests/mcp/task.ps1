$dir = "C:\Users\tankt\TypeflyTest\mcp"
$cmd = "powershell.exe -NoProfile -ExecutionPolicy Bypass -File $dir\runmcp.ps1"
$a = New-ScheduledTaskAction -Execute "C:\Users\tankt\TypeflyTest\hiddesk.exe" -Argument "run TypeflyMcpDesk $cmd"
$p = New-ScheduledTaskPrincipal -UserId (Get-ScheduledTask -TaskName TypeflyTestGuide).Principal.UserId -LogonType Interactive
Register-ScheduledTask -TaskName TypeflyTestMcp -Action $a -Principal $p -Force -ErrorAction Stop | Out-Null
Remove-Item "$dir\done.txt" -ErrorAction SilentlyContinue
Start-ScheduledTask -TaskName TypeflyTestMcp
for ($i = 0; $i -lt 300; $i++) { if (Test-Path "$dir\done.txt") { break }; Start-Sleep -Seconds 2 }
Unregister-ScheduledTask -TaskName TypeflyTestMcp -Confirm:$false
if (Test-Path "$dir\result.txt") { Get-Content "$dir\result.txt" } else { "no result" }
Get-Content "$dir\out\mcptest.txt" -Encoding UTF8 | Select-String "fixture|NOTE|FAIL|PASSED"

Get-Content "C:\Users\tankt\TypeflyTest\appdata\guide-log.txt" -Encoding UTF8 -Tail 400 | Select-String "mcp:" | Select-Object -Last 40
