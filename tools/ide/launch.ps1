# zig-world IDE 的桌面启动器（桌面快捷方式调它，项目是这个仓库）：
# - 这个项目的 IDE 已经开着：把窗口提到前面，不再起第二个（第二个会因为 exe 被占用编译失败、一闪就没）；
# - 否则先编译（build-ide，代码没变时一两秒），编译久时托盘气泡提示“正在编译”，失败弹框给出报错，
#   成功后直接起 IDE（工作目录是仓库根目录，IDE 把它当项目）、自己退出。
# 用法：powershell -File tools\ide\launch.ps1            启动
#       powershell -File tools\ide\launch.ps1 -Install   画图标、在桌面建“zig-world IDE”快捷方式
param([switch]$Install)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
$root = (Resolve-Path "$PSScriptRoot\..\..").Path
$zig = "$env:LOCALAPPDATA\zig\0.17.1\zig.exe"
$data = "$env:LOCALAPPDATA\zig-world\ide"
$icon = "$data\zig-world-ide.ico"

# 图标：圆角蓝底、白色 </>（同标题栏的 logo），256×256 的 PNG 装进 .ico
function New-Icon {
    New-Item -ItemType Directory -Force $data | Out-Null
    $bmp = New-Object Drawing.Bitmap 256, 256
    $g = [Drawing.Graphics]::FromImage($bmp); $g.SmoothingMode = 'AntiAlias'
    $path = New-Object Drawing.Drawing2D.GraphicsPath; $r = 56
    $path.AddArc(8, 8, $r, $r, 180, 90); $path.AddArc(248 - $r, 8, $r, $r, 270, 90)
    $path.AddArc(248 - $r, 248 - $r, $r, $r, 0, 90); $path.AddArc(8, 248 - $r, $r, $r, 90, 90); $path.CloseFigure()
    $g.FillPath((New-Object Drawing.SolidBrush ([Drawing.Color]::FromArgb(255, 53, 116, 240))), $path)
    $pen = New-Object Drawing.Pen ([Drawing.Color]::White), 22
    $pen.StartCap = 'Round'; $pen.EndCap = 'Round'; $pen.LineJoin = 'Round'
    $g.DrawLines($pen, [Drawing.Point[]]@((New-Object Drawing.Point 96, 80), (New-Object Drawing.Point 52, 128), (New-Object Drawing.Point 96, 176)))
    $g.DrawLines($pen, [Drawing.Point[]]@((New-Object Drawing.Point 160, 80), (New-Object Drawing.Point 204, 128), (New-Object Drawing.Point 160, 176)))
    $g.DrawLine($pen, 142, 66, 114, 190)
    $g.Dispose()
    $ms = New-Object IO.MemoryStream; $bmp.Save($ms, [Drawing.Imaging.ImageFormat]::Png); $png = $ms.ToArray()
    $w = New-Object IO.BinaryWriter ([IO.File]::Create($icon))
    $w.Write([UInt16]0); $w.Write([UInt16]1); $w.Write([UInt16]1)
    $w.Write([Byte[]](0, 0, 0, 0)); $w.Write([UInt16]1); $w.Write([UInt16]32); $w.Write([UInt32]$png.Length); $w.Write([UInt32]22)
    $w.Write($png); $w.Close()
}

if ($Install) {
    New-Icon
    $lnk = Join-Path ([Environment]::GetFolderPath('Desktop')) 'zig-world IDE.lnk'
    $s = (New-Object -ComObject WScript.Shell).CreateShortcut($lnk)
    # 用 PowerShell 7：脚本是不带 BOM 的 UTF-8，Windows PowerShell 5.1 会按本地代码页读错中文
    $pwsh = (Get-Command pwsh -ErrorAction SilentlyContinue).Source
    if (-not $pwsh) { throw '要装 PowerShell 7（pwsh）' }
    $s.TargetPath = $pwsh
    $s.Arguments = "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$PSCommandPath`""
    $s.WorkingDirectory = $root
    $s.IconLocation = "$icon,0"; $s.WindowStyle = 7; $s.Description = "zig-world IDE（打开 $root）"
    $s.Save()
    "快捷方式：$lnk"
    return
}

Add-Type -Namespace ZigWorld -Name Win -MemberDefinition @'
[DllImport("user32.dll")] public static extern bool SetForegroundWindow(System.IntPtr h);
[DllImport("user32.dll")] public static extern bool ShowWindow(System.IntPtr h, int cmd);
[DllImport("user32.dll")] public static extern bool IsIconic(System.IntPtr h);
'@

# 这个项目的 IDE 开着就把它提到前面（发现文件是 IDE 的控制端口写的：进程号、工作目录）；提了返回 $true
function Show-Running {
    foreach ($f in Get-ChildItem "$env:LOCALAPPDATA\zig-world\control\zig-world-ide-*.json" -ErrorAction SilentlyContinue) {
        $info = try { Get-Content $f.FullName -Raw | ConvertFrom-Json } catch { continue }
        $p = Get-Process -Id $info.pid -ErrorAction SilentlyContinue
        if (-not $p -or $p.MainWindowHandle -eq 0 -or $info.cwd -ne $root) { continue }
        if ([ZigWorld.Win]::IsIconic($p.MainWindowHandle)) { [void][ZigWorld.Win]::ShowWindow($p.MainWindowHandle, 9) }
        [void][ZigWorld.Win]::SetForegroundWindow($p.MainWindowHandle)
        return $true
    }
    return $false
}

# 1. 同一个项目只让一个启动器编译、启动：编译时又双击的，等前一个做完再把它起的 IDE 提到前面（实测过两个启动器各起一个 IDE）
$key = [BitConverter]::ToString([Security.Cryptography.SHA1]::Create().ComputeHash([Text.Encoding]::UTF8.GetBytes($root.ToLowerInvariant()))).Replace('-', '').Substring(0, 16)
$lock = New-Object Threading.Mutex($false, "Local\zig-world-ide-launch-$key")
try { [void]$lock.WaitOne() } catch [Threading.AbandonedMutexException] {}
try {
if (Show-Running) { return }

# 2. 编译；超过 1.5 秒在托盘提示，失败弹框
if (-not (Test-Path $icon)) { New-Icon }
$log = "$data\build.log"
# 不加 -fincremental：不带 --watch 时它让缓存失效，每次都从头编 77 秒；不加时没改动 2 秒（docs/environment.md）
$build = Start-Process $zig -ArgumentList 'build', 'build-ide' -WorkingDirectory $root -WindowStyle Hidden -RedirectStandardError $log -RedirectStandardOutput "$data\build.out" -PassThru
$tray = $null
if (-not $build.WaitForExit(1500)) {
    $tray = New-Object Windows.Forms.NotifyIcon
    $tray.Icon = New-Object Drawing.Icon $icon
    $tray.Text = 'zig-world IDE：正在编译'
    $tray.Visible = $true
    $tray.ShowBalloonTip(5000, 'zig-world IDE', '代码改过，正在编译（一两分钟），好了自己打开。', 'Info')
    $build.WaitForExit()
}
try {
    if ($build.ExitCode -ne 0) {
        $tail = (Get-Content $log -Tail 25 -ErrorAction SilentlyContinue) -join "`n"
        [void][Windows.Forms.MessageBox]::Show("编译失败（完整日志：$log）：`n`n$tail", 'zig-world IDE', 'OK', 'Error')
        return
    }
    # build-ide 不安装（开发构建不走安装步骤），产物在 .zig-cache\o\<哈希>\ 里：取刚编好的那个
    $exe = Get-ChildItem "$root\.zig-cache\o\*\zig-world-ide.exe" | Sort-Object LastWriteTime -Descending | Select-Object -First 1
    $ide = Start-Process $exe.FullName -WorkingDirectory $root -PassThru
    # 等窗口出来再收托盘图标（起不来就报错）
    for ($i = 0; $i -lt 100 -and -not $ide.HasExited; $i++) { $ide.Refresh(); if ($ide.MainWindowHandle -ne 0) { break }; Start-Sleep -Milliseconds 200 }
    if ($ide.HasExited) { [void][Windows.Forms.MessageBox]::Show("IDE 一启动就退出了（退出码 $($ide.ExitCode)）。在仓库里跑 zig build run-ide 看输出。", 'zig-world IDE', 'OK', 'Error') }
    # 等控制端口写好发现文件再放锁，后面排队的启动器才找得到这个 IDE
    for ($i = 0; $i -lt 50 -and -not $ide.HasExited -and -not (Test-Path "$env:LOCALAPPDATA\zig-world\control\zig-world-ide-$($ide.Id).json"); $i++) { Start-Sleep -Milliseconds 200 }
} finally {
    if ($tray) { $tray.Dispose() }
}
} finally {
    $lock.ReleaseMutex()
}
