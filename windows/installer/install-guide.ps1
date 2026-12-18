# Typefly Desk：安装。不要管理员权限，只装给你自己：
# 复制到 %LOCALAPPDATA%\Programs\Typefly\Guide，登录时在后台等双击 Ctrl，开始菜单加「Typefly Desk」。
# 文件夹、TypeflyGuide.exe、注册表的名字和旧版（「Typefly 屏幕向导」）一样：原地升级，输入法也找得到它
$ErrorActionPreference = 'Stop'
try {
  $src = $PSScriptRoot
  $dest = Join-Path $env:LOCALAPPDATA 'Programs\Typefly\Guide'
  New-Item -ItemType Directory -Force -Path $dest | Out-Null
  $exe = Join-Path $dest 'TypeflyGuide.exe'
  # 关掉旧版：先请它自己退出，不行再结束
  if (Test-Path $exe) { Start-Process $exe -ArgumentList '--quit' -Wait -ErrorAction SilentlyContinue }
  Start-Sleep -Milliseconds 800
  Get-Process -Name 'TypeflyGuide' -ErrorAction SilentlyContinue | Where-Object { $_.Path -like "$dest\*" } | Stop-Process -Force -ErrorAction SilentlyContinue
  Get-ChildItem $dest -Filter '*.old' -ErrorAction SilentlyContinue | ForEach-Object { Remove-Item $_.FullName -Force -ErrorAction SilentlyContinue }
  if (Test-Path $exe) {
    try { Remove-Item $exe -Force } catch { Rename-Item $exe ('TypeflyGuide.' + [guid]::NewGuid().ToString('N') + '.old') }
  }
  Copy-Item (Join-Path $src 'TypeflyGuide.exe') -Destination $dest -Force
  Copy-Item (Join-Path $src 'uninstall-guide.ps1') -Destination $dest -Force
  # 说话提问用的本机语音识别（和 Typefly 输入法同一个 whisper 模型，模型文件共用 %LOCALAPPDATA%\Typefly\models，不重复下载）
  foreach ($f in 'typefly_asr.dll','typefly_asr_sse.dll','WHISPER_LICENSE.txt') {
    $to = Join-Path $dest $f
    try { Copy-Item (Join-Path $src $f) -Destination $to -Force -ErrorAction Stop }
    catch { Rename-Item $to ($f + '.' + [guid]::NewGuid().ToString('N') + '.old') -ErrorAction SilentlyContinue; Copy-Item (Join-Path $src $f) -Destination $to -Force }
  }
  # 浏览器扩展：放在向导旁边一个固定的文件夹里（你在 Edge/Chrome 里「加载解压缩的扩展」选它；装新版时就地更新，浏览器里不用重新加载）
  $ext = Join-Path $dest '浏览器扩展'
  if (Test-Path (Join-Path $src 'extension')) {
    New-Item -ItemType Directory -Force -Path $ext | Out-Null
    Copy-Item (Join-Path $src 'extension\*') -Destination $ext -Recurse -Force
  }
  Get-ChildItem $dest -File | Unblock-File -ErrorAction SilentlyContinue
  # 告诉输入法装在哪；登录时在后台运行，等双击 Ctrl（你在设置里关掉过就不再打开）
  if (-not (Test-Path 'HKCU:\Software\Typefly\Guide')) { New-Item -Path 'HKCU:\Software\Typefly\Guide' -Force | Out-Null }
  Set-ItemProperty -Path 'HKCU:\Software\Typefly\Guide' -Name 'Path' -Value $exe
  # 装了新版：下次打开提问框先一步一步看一遍设置（都好就不打扰）
  Remove-ItemProperty -Path 'HKCU:\Software\Typefly\Guide' -Name 'SetupChecked' -ErrorAction SilentlyContinue
  $auto = (Get-ItemProperty -Path 'HKCU:\Software\Typefly\Guide' -Name 'Autostart' -ErrorAction SilentlyContinue).Autostart
  if ($auto -ne 0 -or $null -eq $auto) {
    Set-ItemProperty -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run' -Name 'TypeflyGuide' -Value "`"$exe`" --background"
  }
  # 开始菜单：Typefly Desk（旧名字的快捷方式换掉）
  $programs = [Environment]::GetFolderPath('Programs')
  Remove-Item -LiteralPath (Join-Path $programs 'Typefly 屏幕向导.lnk') -Force -ErrorAction SilentlyContinue
  $shell = New-Object -ComObject WScript.Shell
  $sc = $shell.CreateShortcut((Join-Path $programs 'Typefly Desk.lnk'))
  $sc.TargetPath = $exe
  $sc.Arguments = '--ask'
  $sc.WorkingDirectory = $dest
  $sc.Description = 'Typefly Desk'
  $sc.Save()
  # 现在就打开：设置窗口停在「开始使用」，告诉你以后怎么叫小飞（装好就看得见，不会找不到）
  Start-Process $exe -ArgumentList '--welcome'
  Write-Host ''
  Write-Host 'Typefly Desk 装好了。' -ForegroundColor Green
  Write-Host ''
  Write-Host '小飞的设置窗口已经打开。以后叫它：连按两下 Ctrl，或者按 Ctrl+Alt+G，或者在开始菜单里打开 Typefly Desk，或者点右下角的小飞图标。'
  Write-Host '提问框下面选做法：指给我看（你自己点）、一起做（能做的它直接做，不一步步问你）、帮我做（先问完要问的，再一口气做完，最后告诉你结果）。发送、付款、删除留给你自己按。提问框打开就在听，直接说（用 Typefly 输入法同一个本机语音模型，不弹 Win+H）；Esc 停。'
  Write-Host '还没接 AI 的话，它会带你打开设置：ChatGPT 订阅、Claude 或者别家都行。装了 Typefly AI 键盘的不用再接，直接用键盘里接好的。'
  Write-Host ''
  Write-Host "浏览器扩展在：$ext" -ForegroundColor Cyan
  Write-Host '要让它在网页里帮你点、填，请照「装浏览器扩展.txt」在你的 Edge 或 Chrome 里加载这个文件夹（只要做一次）。'
  # 最后一行写装好的版本号，你可以和发给你的版本对一下（提问框、设置最下面也有）
  $gv = ((Get-Item $exe).VersionInfo.ProductVersion -split '\+')[0]
  Write-Host ''
  Write-Host "装好的是：Typefly Desk $gv 版（提问框最下面也写着这个版本号）" -ForegroundColor Green
} catch {
  Write-Host ''
  Write-Host "安装没成功：$($_.Exception.Message)" -ForegroundColor Red
}
Write-Host ''
Read-Host '按回车关闭这个窗口'
