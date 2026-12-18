# Typefly Desk：卸载（只删它自己的东西，Typefly AI 键盘不动）
$dest = Join-Path $env:LOCALAPPDATA 'Programs\Typefly\Guide'
$exe = Join-Path $dest 'TypeflyGuide.exe'
if (Test-Path $exe) { Start-Process $exe -ArgumentList '--quit' -Wait -ErrorAction SilentlyContinue }
Start-Sleep -Milliseconds 800
Get-Process -Name 'TypeflyGuide' -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
Remove-ItemProperty -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run' -Name 'TypeflyGuide' -ErrorAction SilentlyContinue
Remove-Item -Path 'HKCU:\Software\Typefly\Guide' -Recurse -Force -ErrorAction SilentlyContinue
# 0.9.0：小飞自己的设置（界面语言、语气、接入其他 AI 的开关和令牌）和 mcp.json
Remove-Item -Path 'HKCU:\Software\Typefly\Desk' -Recurse -Force -ErrorAction SilentlyContinue
Remove-Item (Join-Path $env:APPDATA 'Typefly Desk') -Recurse -Force -ErrorAction SilentlyContinue
foreach ($name in 'Typefly Desk.lnk', 'Typefly 屏幕向导.lnk') {
  Remove-Item (Join-Path ([Environment]::GetFolderPath('Programs')) $name) -Force -ErrorAction SilentlyContinue
}
# 存下的 AI 设置、加密的 Key 和登录凭证
Remove-Item (Join-Path $env:LOCALAPPDATA 'Typefly Desk') -Recurse -Force -ErrorAction SilentlyContinue
Start-Sleep -Milliseconds 300
Remove-Item $dest -Recurse -Force -ErrorAction SilentlyContinue
Write-Host ''
Write-Host 'Typefly Desk 已经卸载。' -ForegroundColor Green
Write-Host ''
Read-Host '按回车关闭这个窗口'
