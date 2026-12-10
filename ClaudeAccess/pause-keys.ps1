# Клавиши паузы для Claude на тестовом ПК.
# Работает в сеансе того, кто сидит за ПК (его запускает задание ClaudeAccess-Keys-N, ставит pause-install.ps1).
#   Ctrl+Alt+0 — Claude, стоп (закончит текущую команду и дальше не пойдёт)
#   Ctrl+Alt+1 — Claude, продолжай
# То же — в меню значка у часов (правая кнопка). Состояние — в state.txt рядом: первая строка 0 или 1.
# Claude читает его перед каждой командой на ПК (ClaudeAccess/tpc.sh).
param(
    [int]$ExitAfterSeconds = 0,   # для проверки: выйти самому через столько секунд (0 — работать, пока есть папка)
    [switch]$NoModifiers          # просто 0 и 1 без Ctrl+Alt; тогда цифры 0 и 1 больше нигде на ПК не наберутся
)
$ErrorActionPreference = 'Stop'
$Here  = $PSScriptRoot
$State = Join-Path $Here 'state.txt'
$Log   = Join-Path $Here 'listener.log'
$Quit  = Join-Path $Here 'quit'
$Utf8  = New-Object Text.UTF8Encoding $false

function Write-Log([string]$Text) {
    try { [IO.File]::AppendAllText($Log, ('{0:yyyy-MM-dd HH:mm:ss} {1}{2}' -f (Get-Date), $Text, "`r`n"), $Utf8) } catch { }
}

# Один экземпляр на сеанс
$created = $false
$mutex = New-Object Threading.Mutex($true, 'Local\ClaudeAccessKeys', [ref]$created)
if (-not $created) { Write-Log 'уже запущен в этом сеансе — выхожу'; return }

Add-Type -AssemblyName System.Windows.Forms, System.Drawing
Add-Type -ReferencedAssemblies System.Windows.Forms -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Windows.Forms;
public class ClaudeHotkeys : NativeWindow, IDisposable {
    [DllImport("user32.dll", SetLastError = true)] static extern bool RegisterHotKey(IntPtr h, int id, uint mods, uint vk);
    [DllImport("user32.dll")] static extern bool UnregisterHotKey(IntPtr h, int id);
    public event Action<int> Pressed;
    readonly List<int> ids = new List<int>();
    public ClaudeHotkeys() { CreateHandle(new CreateParams()); }
    public bool Add(int id, uint mods, uint vk) {
        if (!RegisterHotKey(Handle, id, mods, vk)) return false;
        ids.Add(id); return true;
    }
    protected override void WndProc(ref Message m) {
        if (m.Msg == 0x0312 && Pressed != null) Pressed(m.WParam.ToInt32());
        base.WndProc(ref m);
    }
    public void Dispose() { foreach (int id in ids) UnregisterHotKey(Handle, id); DestroyHandle(); }
}
'@

function New-DotIcon([Drawing.Color]$Color) {
    $bmp = New-Object Drawing.Bitmap 16, 16
    $g = [Drawing.Graphics]::FromImage($bmp)
    $g.SmoothingMode = 'AntiAlias'
    $g.Clear([Drawing.Color]::Transparent)
    $g.FillEllipse((New-Object Drawing.SolidBrush $Color), 1, 1, 14, 14)
    $g.Dispose()
    [Drawing.Icon]::FromHandle($bmp.GetHicon())
}
$IconGo   = New-DotIcon ([Drawing.Color]::FromArgb(40, 160, 60))
$IconStop = New-DotIcon ([Drawing.Color]::FromArgb(210, 40, 40))

$Keys = if ($NoModifiers) { @{ Stop = '0'; Go = '1' } } else { @{ Stop = 'Ctrl+Alt+0'; Go = 'Ctrl+Alt+1' } }

function Read-State {
    for ($i = 0; $i -lt 5; $i++) {
        try {
            $v = ([IO.File]::ReadAllLines($State, $Utf8) | Select-Object -First 1)
            if ($v -eq '0' -or $v -eq '1') { return $v }
        } catch { }
        Start-Sleep -Milliseconds 100
    }
    '1'
}

function Show-State([string]$Value, [bool]$Balloon) {
    if ($Value -eq '0') {
        $script:Tray.Icon = $IconStop
        $script:Tray.Text = "Claude: СТОП. $($Keys.Go) — продолжить"
        if ($Balloon) { $script:Tray.ShowBalloonTip(4000, 'Claude: стоп', "Закончу текущую команду и жду $($Keys.Go).", 'Warning') }
    } else {
        $script:Tray.Icon = $IconGo
        $script:Tray.Text = "Claude работает. $($Keys.Stop) — стоп"
        if ($Balloon) { $script:Tray.ShowBalloonTip(3000, 'Claude: продолжаю', "$($Keys.Stop) — снова стоп.", 'Info') }
    }
    $script:Shown = $Value
}

function Set-State([string]$Value, [string]$How) {
    $text = "$Value`r`n$((Get-Date).ToString('yyyy-MM-dd HH:mm:ss')) $How`r`n"
    $tmp = "$State.tmp"
    for ($i = 0; $i -lt 10; $i++) {
        try {
            [IO.File]::WriteAllText($tmp, $text, $Utf8)
            # [NullString]::Value: обычный $null PowerShell передал бы как пустую строку, и Replace упал бы
            if (Test-Path $State) { [IO.File]::Replace($tmp, $State, [NullString]::Value) } else { [IO.File]::Move($tmp, $State) }
            break
        } catch {
            if ($i -eq 9) { Write-Log "ERROR: не записал state.txt: $($_.Exception.Message)" }
            Start-Sleep -Milliseconds 100
        }
    }
    Write-Log "состояние $Value ($How)"
    if ($Value -eq '0') { [Media.SystemSounds]::Hand.Play() } else { [Media.SystemSounds]::Asterisk.Play() }
    Show-State $Value $true
}

$script:Tray = New-Object Windows.Forms.NotifyIcon
$menu = New-Object Windows.Forms.ContextMenuStrip
$null = $menu.Items.Add("Claude, стоп ($($Keys.Stop))", $null, { Set-State '0' 'меню' })
$null = $menu.Items.Add("Claude, продолжай ($($Keys.Go))", $null, { Set-State '1' 'меню' })
$script:Tray.ContextMenuStrip = $menu

if (-not (Test-Path $State)) { Set-State '1' 'запуск' } else { Show-State (Read-State) $false }
$script:Tray.Visible = $true

# Горячие клавиши: 0 и 1 в верхнем ряду и на цифровом блоке. 0x4000 — не повторять при удержании.
$mods = if ($NoModifiers) { 0x4000 } else { 0x4000 -bor 0x0001 -bor 0x0002 }   # + Alt + Ctrl
$hk = New-Object ClaudeHotkeys
$ok0 = $hk.Add(10, $mods, 0x30); $ok1 = $hk.Add(11, $mods, 0x31)
$null = $hk.Add(20, $mods, 0x60); $null = $hk.Add(21, $mods, 0x61)
$hk.add_Pressed({
    param($Id)
    Write-Log "клавиша $Id"
    if ($Id -eq 10 -or $Id -eq 20) { Set-State '0' $Keys.Stop } else { Set-State '1' $Keys.Go }
})
if ($ok0 -and $ok1) {
    Write-Log "OK: $($Keys.Stop) и $($Keys.Go) заняты, пользователь $env:USERDOMAIN\$env:USERNAME"
    $script:Tray.ShowBalloonTip(5000, 'Claude на этом ПК', "$($Keys.Stop) — стоп, $($Keys.Go) — продолжать.", 'Info')
} else {
    Write-Log "ERROR: не смог занять $($Keys.Stop) / $($Keys.Go) (их держит другая программа); работает только меню значка"
    $script:Tray.ShowBalloonTip(8000, 'Claude: клавиши заняты', 'Другая программа держит эти клавиши. Стоп и продолжить — правой кнопкой по значку у часов.', 'Error')
}

# Раз в 2 секунды: сверить значок с файлом; выйти, если уборка удалила папку или попросила выйти
$started = Get-Date
$timer = New-Object Windows.Forms.Timer
$timer.Interval = 2000
$timer.add_Tick({
    if (-not (Test-Path $Here) -or (Test-Path $Quit) -or
        ($ExitAfterSeconds -gt 0 -and ((Get-Date) - $started).TotalSeconds -ge $ExitAfterSeconds)) {
        $timer.Stop(); [Windows.Forms.Application]::Exit(); return
    }
    $v = Read-State
    if ($v -ne $script:Shown) { Show-State $v $false }
})
$timer.Start()

try { [Windows.Forms.Application]::Run() }
finally {
    $script:Tray.Visible = $false
    $script:Tray.Dispose()
    $hk.Dispose()
    Write-Log 'выход'
    $mutex.ReleaseMutex()
}
