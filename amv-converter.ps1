param(
  [string]$InputFile = '',
  [string]$OutputFile = '',
  [ValidateSet('high','standard')][string]$Quality = 'high',
  [switch]$Gui
)

$ErrorActionPreference = 'Stop'
$script:Root = Split-Path -Parent $MyInvocation.MyCommand.Path
$script:FFmpeg = Join-Path $script:Root 'bin\ffmpeg.exe'

$script:Presets = @{
  high = @{
    Key = 'high'
    Label = '高清 320×240 / 25fps'
    Width = 320; Height = 240
    InnerW = 320; InnerH = 180
    Fps = 25; Q = 2; Block = 882
    Note = 'AMV 格式的最高常用规格，画质最好，单文件也最大。'
  }
  standard = @{
    Key = 'standard'
    Label = '标准 160×120 / 15fps'
    Width = 160; Height = 120
    InnerW = 160; InnerH = 90
    Fps = 15; Q = 5; Block = 1470
    Note = '兼容性最好，适合只支持 160×120 的老式 AMV 播放器。'
  }
}

function Quote-Arg([string]$value) {
  return '"' + $value + '"'
}

function Format-Time([double]$seconds) {
  if ($seconds -lt 0) { $seconds = 0 }
  $ts = [TimeSpan]::FromSeconds($seconds)
  return ('{0:00}:{1:00}:{2:00}' -f [int]$ts.TotalHours, $ts.Minutes, $ts.Seconds)
}

function Get-DefaultOutput([string]$inputPath) {
  $dir = [IO.Path]::GetDirectoryName($inputPath)
  $name = [IO.Path]::GetFileNameWithoutExtension($inputPath)
  return [IO.Path]::Combine($dir, $name + '.amv')
}

function Ensure-AmvExtension([string]$path) {
  if ([IO.Path]::GetExtension($path).ToLowerInvariant() -ne '.amv') {
    return [IO.Path]::ChangeExtension($path, '.amv')
  }
  return $path
}

function Get-DurationSeconds([string]$path) {
  try {
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $script:FFmpeg
    $psi.Arguments = '-hide_banner -i ' + (Quote-Arg $path)
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.RedirectStandardError = $true
    $psi.RedirectStandardOutput = $true
    $proc = [System.Diagnostics.Process]::Start($psi)
    $stderr = $proc.StandardError.ReadToEnd()
    $proc.WaitForExit()
    $match = [regex]::Match($stderr, 'Duration:\s*(\d+):(\d+):(\d+(?:\.\d+)?)')
    if ($match.Success) {
      return ([double]$match.Groups[1].Value * 3600.0) +
             ([double]$match.Groups[2].Value * 60.0) +
             [double]$match.Groups[3].Value
    }
  } catch {
    return 0
  }
  return 0
}

function Get-ProgressMicroseconds([string]$path) {
  try {
    $text = [IO.File]::ReadAllText($path)
    $match = [regex]::Match($text, 'out_time_us=(\d+)')
    if ($match.Success) { return [int64]$match.Groups[1].Value }
  } catch { }
  return -1
}

function Build-Arguments([string]$inputPath, [string]$outputPath, [hashtable]$preset, [string]$progressPath) {
  $filter = 'scale=' + $preset.InnerW + ':' + $preset.InnerH +
    ':force_original_aspect_ratio=decrease,pad=' + $preset.Width + ':' + $preset.Height +
    ':(ow-iw)/2:(oh-ih)/2:black,fps=' + $preset.Fps
  $parts = @(
    '-y', '-hide_banner', '-nostdin',
    '-i', (Quote-Arg $inputPath),
    '-map', '0:v:0', '-map', '0:a:0',
    '-vf', (Quote-Arg $filter),
    '-c:v', 'amv', '-q:v', [string]$preset.Q, '-pix_fmt', 'yuvj420p',
    '-c:a', 'adpcm_ima_amv', '-block_size', [string]$preset.Block, '-ar', '22050', '-ac', '1',
    '-strict', '-1', '-f', 'amv',
    '-progress', (Quote-Arg $progressPath), '-nostats',
    (Quote-Arg $outputPath)
  )
  return $parts -join ' '
}

function Start-Ffmpeg([string]$inputPath, [string]$outputPath, [hashtable]$preset, [string]$progressPath) {
  if (-not (Test-Path -LiteralPath $script:FFmpeg)) {
    throw '缺少 ffmpeg.exe：' + $script:FFmpeg
  }
  if (-not (Test-Path -LiteralPath $inputPath)) {
    throw '找不到输入文件：' + $inputPath
  }
  $arguments = Build-Arguments $inputPath $outputPath $preset $progressPath
  $psi = New-Object System.Diagnostics.ProcessStartInfo
  $psi.FileName = $script:FFmpeg
  $psi.Arguments = $arguments
  $psi.WorkingDirectory = $script:Root
  $psi.UseShellExecute = $false
  $psi.CreateNoWindow = $true
  $psi.RedirectStandardError = $true
  $psi.RedirectStandardOutput = $true
  $proc = [System.Diagnostics.Process]::Start($psi)
  $task = $proc.StandardError.ReadToEndAsync()
  return @{ Process = $proc; StderrTask = $task; Arguments = $arguments }
}

function Invoke-Headless([string]$inputPath, [string]$outputPath, [string]$quality) {
  $preset = $script:Presets[$quality]
  if ($null -eq $preset) { throw '未知画质档位：' + $quality }
  $outputPath = Ensure-AmvExtension $outputPath
  $progressPath = [IO.Path]::Combine([IO.Path]::GetTempPath(), 'amv-' + [guid]::NewGuid().ToString('N') + '.txt')
  $duration = Get-DurationSeconds $inputPath
  Write-Host ('输入：' + $inputPath)
  Write-Host ('输出：' + $outputPath)
  Write-Host ('画质：' + $preset.Label)
  $started = Start-Ffmpeg $inputPath $outputPath $preset $progressPath
  $proc = $started.Process
  $lastPercent = -1
  try {
    while (-not $proc.HasExited) {
      Start-Sleep -Milliseconds 400
      if (Test-Path -LiteralPath $progressPath) {
        $us = Get-ProgressMicroseconds $progressPath
        if ($duration -gt 0 -and $us -ge 0) {
          $percent = [Math]::Min(100, [int][Math]::Floor(($us / 1000000.0) / $duration * 100.0))
          if ($percent -ne $lastPercent) {
            Write-Host ("`r{0,3}%  {1} / {2}" -f $percent, (Format-Time ($us / 1000000.0)), (Format-Time $duration)) -NoNewline
            $lastPercent = $percent
          }
        }
      }
    }
    $proc.WaitForExit()
  } finally {
    Remove-Item -LiteralPath $progressPath -Force -ErrorAction SilentlyContinue
  }
  $stderr = ''
  try { $stderr = $started.StderrTask.Result } catch { }
  Write-Host ''
  if ($proc.ExitCode -ne 0) {
    Write-Host '转换失败（退出码 ' + $proc.ExitCode + '）。' -ForegroundColor Red
    if ($stderr -ne '') { Write-Host $stderr }
    exit 1
  }
  Write-Host ('完成：' + $outputPath) -ForegroundColor Green
  exit 0
}

# 命令行模式（给批处理或快捷方式用）；没有 -Gui 且给了输入文件时直接转换。
if ($InputFile -ne '' -and -not $Gui) {
  try {
    $out = $OutputFile
    if ($out -eq '') { $out = Get-DefaultOutput $InputFile }
    Invoke-Headless $InputFile $out $Quality
  } catch {
    Write-Host ('错误：' + $_.Exception.Message) -ForegroundColor Red
    exit 1
  }
}

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
[System.Windows.Forms.Application]::EnableVisualStyles()

$script:proc = $null
$script:stderrTask = $null
$script:progressPath = ''
$script:duration = 0
$script:outPath = ''
$script:timer = $null
$script:startedAt = $null

$form = New-Object System.Windows.Forms.Form
$form.Text = 'MP4 → AMV 转换器（高清档）'
$form.ClientSize = New-Object System.Drawing.Size(720, 590)
$form.MinimumSize = New-Object System.Drawing.Size(740, 640)
$form.StartPosition = 'CenterScreen'
$form.Font = New-Object System.Drawing.Font('Microsoft YaHei UI', 9)
$form.Icon = [System.Drawing.SystemIcons]::Application
$iconPath = Join-Path $script:Root 'amv.ico'
if (Test-Path -LiteralPath $iconPath) {
  try { $form.Icon = New-Object System.Drawing.Icon($iconPath) } catch { }
}
$form.AllowDrop = $true

$lblIn = New-Object System.Windows.Forms.Label
$lblIn.Text = '输入视频（MP4 / MKV / MOV / AVI / WMV / FLV / WEBM）'
$lblIn.Location = New-Object System.Drawing.Point(16, 16)
$lblIn.AutoSize = $true

$txtIn = New-Object System.Windows.Forms.TextBox
$txtIn.Location = New-Object System.Drawing.Point(16, 40)
$txtIn.Size = New-Object System.Drawing.Size(560, 26)
$txtIn.Anchor = 'Top,Left,Right'

$btnIn = New-Object System.Windows.Forms.Button
$btnIn.Text = '浏览…'
$btnIn.Location = New-Object System.Drawing.Point(584, 39)
$btnIn.Size = New-Object System.Drawing.Size(120, 28)
$btnIn.Anchor = 'Top,Right'

$lblOut = New-Object System.Windows.Forms.Label
$lblOut.Text = '输出 AMV'
$lblOut.Location = New-Object System.Drawing.Point(16, 82)
$lblOut.AutoSize = $true

$txtOut = New-Object System.Windows.Forms.TextBox
$txtOut.Location = New-Object System.Drawing.Point(16, 106)
$txtOut.Size = New-Object System.Drawing.Size(560, 26)
$txtOut.Anchor = 'Top,Left,Right'

$btnOut = New-Object System.Windows.Forms.Button
$btnOut.Text = '另存为…'
$btnOut.Location = New-Object System.Drawing.Point(584, 105)
$btnOut.Size = New-Object System.Drawing.Size(120, 28)
$btnOut.Anchor = 'Top,Right'

$lblQuality = New-Object System.Windows.Forms.Label
$lblQuality.Text = '画质档位'
$lblQuality.Location = New-Object System.Drawing.Point(16, 148)
$lblQuality.AutoSize = $true

$cmbQuality = New-Object System.Windows.Forms.ComboBox
$cmbQuality.DropDownStyle = 'DropDownList'
$cmbQuality.Location = New-Object System.Drawing.Point(16, 172)
$cmbQuality.Size = New-Object System.Drawing.Size(300, 28)
$cmbQuality.Anchor = 'Top,Left'
$cmbQuality.Items.Add($script:Presets.high.Label) | Out-Null
$cmbQuality.Items.Add($script:Presets.standard.Label) | Out-Null
$cmbQuality.SelectedIndex = 0

$lblNote = New-Object System.Windows.Forms.Label
$lblNote.Text = 'AMV 格式上限为 320×240；16:9 视频会上下补黑边，不变形。'
$lblNote.Location = New-Object System.Drawing.Point(330, 172)
$lblNote.AutoSize = $true
$lblNote.ForeColor = [System.Drawing.Color]::DimGray

$btnStart = New-Object System.Windows.Forms.Button
$btnStart.Text = '开始转换'
$btnStart.Location = New-Object System.Drawing.Point(16, 216)
$btnStart.Size = New-Object System.Drawing.Size(130, 38)
$btnStart.BackColor = [System.Drawing.Color]::FromArgb(255, 117, 0)
$btnStart.ForeColor = [System.Drawing.Color]::White
$btnStart.FlatStyle = 'Flat'

$btnStop = New-Object System.Windows.Forms.Button
$btnStop.Text = '停止'
$btnStop.Location = New-Object System.Drawing.Point(156, 216)
$btnStop.Size = New-Object System.Drawing.Size(90, 38)
$btnStop.Enabled = $false

$btnOpen = New-Object System.Windows.Forms.Button
$btnOpen.Text = '打开输出目录'
$btnOpen.Location = New-Object System.Drawing.Point(256, 216)
$btnOpen.Size = New-Object System.Drawing.Size(130, 38)
$btnOpen.Enabled = $false

$lblStatus = New-Object System.Windows.Forms.Label
$lblStatus.Text = '选择视频后开始转换。'
$lblStatus.Location = New-Object System.Drawing.Point(400, 226)
$lblStatus.AutoSize = $true

$bar = New-Object System.Windows.Forms.ProgressBar
$bar.Location = New-Object System.Drawing.Point(16, 268)
$bar.Size = New-Object System.Drawing.Size(688, 22)
$bar.Anchor = 'Top,Left,Right'
$bar.Minimum = 0
$bar.Maximum = 100

$lblLog = New-Object System.Windows.Forms.Label
$lblLog.Text = '日志'
$lblLog.Location = New-Object System.Drawing.Point(16, 300)
$lblLog.AutoSize = $true

$txtLog = New-Object System.Windows.Forms.TextBox
$txtLog.Location = New-Object System.Drawing.Point(16, 322)
$txtLog.Size = New-Object System.Drawing.Size(688, 250)
$txtLog.Anchor = 'Top,Bottom,Left,Right'
$txtLog.Multiline = $true
$txtLog.ReadOnly = $true
$txtLog.ScrollBars = 'Vertical'
$txtLog.BackColor = [System.Drawing.Color]::FromArgb(250, 250, 250)

$form.Controls.AddRange(@(
  $lblIn, $txtIn, $btnIn,
  $lblOut, $txtOut, $btnOut,
  $lblQuality, $cmbQuality, $lblNote,
  $btnStart, $btnStop, $btnOpen, $lblStatus,
  $bar, $lblLog, $txtLog
))

function Set-InputFile([string]$path) {
  if ($path -eq '') { return }
  $path = [IO.Path]::GetFullPath($path)
  $txtIn.Text = $path
  if ($txtOut.Text.Trim() -eq '' -or $script:outPath -eq '' -or $script:outPath -eq $txtOut.Text.Trim()) {
    $txtOut.Text = Get-DefaultOutput $path
  }
  $script:outPath = $txtOut.Text.Trim()
  $lblStatus.Text = '已选择：' + [IO.Path]::GetFileName($path)
}

function Append-Log([string]$text) {
  if ($text -eq '') { return }
  $txtLog.AppendText($text.TrimEnd() + [Environment]::NewLine)
  $txtLog.SelectionStart = $txtLog.TextLength
  $txtLog.ScrollToCaret()
}

function Stop-Conversion([bool]$quiet = $false) {
  if ($script:timer -ne $null) { $script:timer.Stop() }
  if ($script:proc -ne $null) {
    try {
      if (-not $script:proc.HasExited) { $script:proc.Kill() }
    } catch { }
    try { $script:proc.WaitForExit(2000) | Out-Null } catch { }
  }
  if ($script:progressPath -ne '') {
    Remove-Item -LiteralPath $script:progressPath -Force -ErrorAction SilentlyContinue
  }
  $script:proc = $null
  $script:stderrTask = $null
  $script:progressPath = ''
  $btnStart.Enabled = $true
  $btnStop.Enabled = $false
  if (-not $quiet) { $lblStatus.Text = '已停止。' }
}

function Complete-Conversion() {
  if ($script:timer -ne $null) { $script:timer.Stop() }
  $proc = $script:proc
  if ($proc -eq $null) { return }
  try { $proc.WaitForExit() } catch { }
  $stderr = ''
  try { if ($script:stderrTask -ne $null) { $stderr = $script:stderrTask.Result } } catch { }
  $code = $proc.ExitCode
  if ($script:progressPath -ne '') {
    Remove-Item -LiteralPath $script:progressPath -Force -ErrorAction SilentlyContinue
  }
  $script:proc = $null
  $script:stderrTask = $null
  $script:progressPath = ''
  $btnStart.Enabled = $true
  $btnStop.Enabled = $false
  if ($code -eq 0) {
    $bar.Value = 100
    $lblStatus.Text = '完成：' + [IO.Path]::GetFileName($script:outPath)
    Append-Log ('转换完成：' + $script:outPath)
    $btnOpen.Enabled = $true
  } else {
    $bar.Value = 0
    $lblStatus.Text = '转换失败（退出码 ' + $code + '）。'
    Append-Log ('转换失败，退出码 ' + $code)
    $lines = @($stderr -split "`r?`n")
    $tail = $lines | Select-Object -Last 24
    foreach ($line in $tail) { Append-Log $line }
    [System.Windows.Forms.MessageBox]::Show('转换失败，详情见日志。', 'AMV 转换器', 'OK', 'Warning') | Out-Null
  }
}

function Update-Progress() {
  if ($script:proc -eq $null) { return }
  if ($script:proc.HasExited) {
    Complete-Conversion
    return
  }
  if ($script:progressPath -ne '' -and (Test-Path -LiteralPath $script:progressPath)) {
    $us = Get-ProgressMicroseconds $script:progressPath
    if ($us -ge 0) {
      $seconds = $us / 1000000.0
      if ($script:duration -gt 0) {
        $percent = [Math]::Min(100, [int][Math]::Floor($seconds / $script:duration * 100.0))
        $bar.Value = $percent
        $lblStatus.Text = ('已转换 {0} / {1} · {2}%' -f (Format-Time $seconds), (Format-Time $script:duration), $percent)
      } else {
        $lblStatus.Text = '已转换 ' + (Format-Time $seconds)
      }
    }
  }
}

function Start-GuiConversion {
  $inPath = $txtIn.Text.Trim()
  $outPath = $txtOut.Text.Trim()
  if ($inPath -eq '') {
    [System.Windows.Forms.MessageBox]::Show('请先选择输入视频。', 'AMV 转换器', 'OK', 'Information') | Out-Null
    return
  }
  if (-not (Test-Path -LiteralPath $inPath)) {
    [System.Windows.Forms.MessageBox]::Show('找不到输入文件：' + $inPath, 'AMV 转换器', 'OK', 'Warning') | Out-Null
    return
  }
  if ($outPath -eq '') { $outPath = Get-DefaultOutput $inPath }
  $outPath = Ensure-AmvExtension $outPath
  $txtOut.Text = $outPath
  if (Test-Path -LiteralPath $outPath) {
    $answer = [System.Windows.Forms.MessageBox]::Show('输出文件已存在，要覆盖吗？' + [Environment]::NewLine + $outPath, 'AMV 转换器', 'YesNo', 'Question')
    if ($answer -ne 'Yes') { return }
  }
  $quality = 'high'
  if ($cmbQuality.SelectedIndex -eq 1) { $quality = 'standard' }
  $preset = $script:Presets[$quality]
  $script:outPath = $outPath
  $script:duration = 0
  $txtLog.Clear()
  $bar.Value = 0
  $btnStart.Enabled = $false
  $btnStop.Enabled = $true
  $btnOpen.Enabled = $false
  $lblStatus.Text = '正在读取视频信息…'
  [System.Windows.Forms.Application]::DoEvents()
  try {
    $script:duration = Get-DurationSeconds $inPath
  } catch { $script:duration = 0 }
  $script:progressPath = [IO.Path]::Combine([IO.Path]::GetTempPath(), 'amv-' + [guid]::NewGuid().ToString('N') + '.txt')
  Append-Log ('输入：' + $inPath)
  Append-Log ('输出：' + $outPath)
  Append-Log ('画质：' + $preset.Label)
  Append-Log $preset.Note
  try {
    $started = Start-Ffmpeg $inPath $outPath $preset $script:progressPath
  } catch {
    $lblStatus.Text = '无法启动 ffmpeg。'
    Append-Log ('错误：' + $_.Exception.Message)
    $btnStart.Enabled = $true
    $btnStop.Enabled = $false
    [System.Windows.Forms.MessageBox]::Show($_.Exception.Message, 'AMV 转换器', 'OK', 'Error') | Out-Null
    return
  }
  $script:proc = $started.Process
  $script:stderrTask = $started.StderrTask
  $script:startedAt = Get-Date
  $lblStatus.Text = '正在转换…'
  $script:timer.Start()
}

$btnIn.Add_Click({
  $dlg = New-Object System.Windows.Forms.OpenFileDialog
  $dlg.Title = '选择要转换的视频'
  $dlg.Filter = '视频文件|*.mp4;*.mkv;*.mov;*.avi;*.wmv;*.flv;*.webm;*.m4v;*.ts|所有文件|*.*'
  if ($dlg.ShowDialog() -eq 'OK') { Set-InputFile $dlg.FileName }
})

$btnOut.Add_Click({
  $dlg = New-Object System.Windows.Forms.SaveFileDialog
  $dlg.Title = 'AMV 输出位置'
  $dlg.Filter = 'AMV 视频|*.amv'
  $dlg.DefaultExt = 'amv'
  $dlg.AddExtension = $true
  $dlg.OverwritePrompt = $true
  if ($txtOut.Text.Trim() -ne '') {
    try { $dlg.InitialDirectory = [IO.Path]::GetDirectoryName($txtOut.Text.Trim()) } catch { }
    $dlg.FileName = [IO.Path]::GetFileName($txtOut.Text.Trim())
  }
  if ($dlg.ShowDialog() -eq 'OK') {
    $txtOut.Text = $dlg.FileName
    $script:outPath = $dlg.FileName
  }
})

$txtIn.Add_TextChanged({ $script:outPath = $txtOut.Text.Trim() })

$btnStart.Add_Click({ Start-GuiConversion })

$btnStop.Add_Click({ Stop-Conversion })

$btnOpen.Add_Click({
  if ($script:outPath -ne '' -and (Test-Path -LiteralPath $script:outPath)) {
    Start-Process explorer.exe -ArgumentList ('/select,"' + $script:outPath + '"')
  }
})

$form.Add_DragEnter({
  param($sender, $eventArgs)
  if ($eventArgs.Data.GetDataPresent([System.Windows.Forms.DataFormats]::FileDrop)) {
    $eventArgs.Effect = [System.Windows.Forms.DragDropEffects]::Copy
  }
})

$form.Add_DragDrop({
  param($sender, $eventArgs)
  $files = $eventArgs.Data.GetData([System.Windows.Forms.DataFormats]::FileDrop)
  if ($files -ne $null -and $files.Length -gt 0) { Set-InputFile $files[0] }
})

$form.Add_FormClosing({
  param($sender, $eventArgs)
  if ($script:proc -ne $null) {
    $answer = [System.Windows.Forms.MessageBox]::Show('正在转换，确定要退出吗？', 'AMV 转换器', 'YesNo', 'Question')
    if ($answer -ne 'Yes') {
      $eventArgs.Cancel = $true
      return
    }
    Stop-Conversion $true
  }
})

$script:timer = New-Object System.Windows.Forms.Timer
$script:timer.Interval = 400
$script:timer.Add_Tick({ Update-Progress })

if ($InputFile -ne '') {
  $txtIn.Text = $InputFile
  if ($OutputFile -ne '') { $txtOut.Text = $OutputFile }
  else { $txtOut.Text = Get-DefaultOutput $InputFile }
  $lblStatus.Text = '已选择：' + [IO.Path]::GetFileName($InputFile)
}
if ($Quality -eq 'standard') { $cmbQuality.SelectedIndex = 1 }

[void]$form.ShowDialog()
$script:timer.Dispose()
