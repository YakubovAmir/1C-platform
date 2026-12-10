# Помощник «вопрос — ответ» между тестовым ПК и Claude.
# Работает в сеансе того, кто сидит за ПК (ставит ask-install.ps1; Claude запускает: bash ClaudeAccess/ask.sh --install).
#   Ctrl два раза подряд — открыть окно «Вопрос Claude».
#   В окне Ctrl+V вставляет текст или скриншот.
#   Ctrl два раза ещё раз (или Ctrl+Enter, или кнопка) — отправить Claude.
#   Ответ Claude сам открывается в Блокноте поверх всех окон.
#   Запасные способы: Ctrl+Alt+Q (если занята — Ctrl+Alt+W или Ctrl+Alt+J), двойной щелчок по синему значку у часов.
# Папки рядом: in — вопросы для Claude, out — ответы от Claude, answers — уже показанные ответы.
param(
    [string]$BaseDir = $PSScriptRoot,
    [int]$ExitAfterSeconds = 18000,    # 5 часов, как весь доступ
    [string]$TaskName = ''             # задание, которое запустило помощника: снять при выходе
)
$ErrorActionPreference = 'Stop'
$In   = Join-Path $BaseDir 'in'
$Out  = Join-Path $BaseDir 'out'
$Ans  = Join-Path $BaseDir 'answers'
$Log  = Join-Path $BaseDir 'agent.log'
$Quit = Join-Path $BaseDir 'quit'
$Utf8 = New-Object Text.UTF8Encoding $false
foreach ($d in $In, $Out, $Ans) { New-Item -ItemType Directory -Path $d -Force | Out-Null }

function Write-Log([string]$Text) {
    try { [IO.File]::AppendAllText($Log, ('{0:yyyy-MM-dd HH:mm:ss} {1}{2}' -f (Get-Date), $Text, "`r`n"), $Utf8) } catch { }
}

# Один экземпляр на сеанс
$created = $false
$mutex = New-Object Threading.Mutex($true, 'Local\ClaudeAccessAsk', [ref]$created)
if (-not $created) { Write-Log 'уже запущен в этом сеансе — выхожу'; return }

Add-Type -AssemblyName System.Windows.Forms, System.Drawing
Add-Type -ReferencedAssemblies System.Windows.Forms -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Windows.Forms;
public class AskHotkeys : NativeWindow, IDisposable {
    [DllImport("user32.dll", SetLastError = true)] static extern bool RegisterHotKey(IntPtr h, int id, uint mods, uint vk);
    [DllImport("user32.dll")] static extern bool UnregisterHotKey(IntPtr h, int id);
    public event Action<int> Pressed;
    readonly List<int> ids = new List<int>();
    public AskHotkeys() { CreateHandle(new CreateParams()); }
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
// Ctrl два раза подряд: два коротких нажатия одного Ctrl без других клавиш, второе — не позже 0,4 с после первого.
// Ловится низкоуровневым перехватом клавиатуры; сам перехват только смотрит и ничего не задерживает:
// событие уходит сообщением в своё окно и обрабатывается после возврата из перехвата.
public class AskDoubleCtrl : NativeWindow, IDisposable {
    delegate IntPtr HookProc(int code, IntPtr wParam, IntPtr lParam);
    [DllImport("user32.dll", SetLastError = true)] static extern IntPtr SetWindowsHookEx(int id, HookProc fn, IntPtr mod, uint tid);
    [DllImport("user32.dll")] static extern bool UnhookWindowsHookEx(IntPtr h);
    [DllImport("user32.dll")] static extern IntPtr CallNextHookEx(IntPtr h, int code, IntPtr w, IntPtr l);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)] static extern IntPtr GetModuleHandle(string name);
    [DllImport("user32.dll")] static extern bool PostMessage(IntPtr h, uint msg, IntPtr w, IntPtr l);
    [StructLayout(LayoutKind.Sequential)] struct Kbd { public uint vk, scan, flags, time; public IntPtr extra; }
    readonly HookProc proc;
    IntPtr hook;
    bool down, dirty;
    uint downAt, lastUpAt;
    int taps;
    public event Action Fired;
    public bool Ok { get { return hook != IntPtr.Zero; } }
    public AskDoubleCtrl() {
        CreateHandle(new CreateParams());
        proc = OnKey;
        hook = SetWindowsHookEx(13, proc, GetModuleHandle(null), 0);   // WH_KEYBOARD_LL
    }
    // Windows молча снимает перехват, если поток хоть раз ответил слишком долго, — поэтому ставить заново время от времени
    public void Rehook() {
        if (hook != IntPtr.Zero) UnhookWindowsHookEx(hook);
        hook = SetWindowsHookEx(13, proc, GetModuleHandle(null), 0);
    }
    IntPtr OnKey(int code, IntPtr w, IntPtr l) {
        if (code >= 0) {
            Kbd k = (Kbd)Marshal.PtrToStructure(l, typeof(Kbd));
            int msg = w.ToInt32();
            bool isDown = msg == 0x100 || msg == 0x104, isUp = msg == 0x101 || msg == 0x105;
            bool ctrl = k.vk == 0xA2 || k.vk == 0xA3 || k.vk == 0x11;
            if (ctrl && isDown) {
                if (!down) {   // повтор при удержании не считается
                    down = true; dirty = false; downAt = k.time;
                    if (k.time - lastUpAt > 400) taps = 0;
                }
            } else if (ctrl && isUp) {
                if (down) {
                    down = false;
                    if (!dirty && k.time - downAt < 400) {
                        taps++; lastUpAt = k.time;
                        if (taps >= 2) { taps = 0; PostMessage(Handle, 0x8001, IntPtr.Zero, IntPtr.Zero); }
                    } else taps = 0;
                }
            } else if (isDown) { dirty = true; taps = 0; }   // Ctrl+V, Ctrl+C и т. п. — не двойной Ctrl
        }
        return CallNextHookEx(hook, code, w, l);
    }
    protected override void WndProc(ref Message m) {
        if (m.Msg == 0x8001 && Fired != null) Fired();
        base.WndProc(ref m);
    }
    public void Dispose() { if (hook != IntPtr.Zero) UnhookWindowsHookEx(hook); hook = IntPtr.Zero; DestroyHandle(); }
}
public static class AskWin {
    [DllImport("user32.dll")] static extern bool SetWindowPos(IntPtr h, IntPtr after, int x, int y, int cx, int cy, uint flags);
    [DllImport("user32.dll")] static extern bool ShowWindow(IntPtr h, int cmd);
    [DllImport("user32.dll")] static extern bool IsIconic(IntPtr h);
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
    // Поднять окно над всеми (в том числе над окном удалённого доступа), не оставляя его «всегда сверху»
    public static void Raise(IntPtr h) {
        if (IsIconic(h)) ShowWindow(h, 9);
        SetWindowPos(h, new IntPtr(-1), 0, 0, 0, 0, 0x43);   // HWND_TOPMOST; NOSIZE | NOMOVE | SHOWWINDOW
        SetWindowPos(h, new IntPtr(-2), 0, 0, 0, 0, 0x43);   // HWND_NOTOPMOST
        SetForegroundWindow(h);
    }
}
'@

function New-Stamp { (Get-Date).ToString('yyyyMMdd-HHmmss-fff') }

# ---------- окно «Вопрос Claude» ----------
$script:Images = New-Object Collections.ArrayList
$form = New-Object Windows.Forms.Form
$form.Text = 'Вопрос Claude'
$form.StartPosition = 'CenterScreen'
$form.Size = New-Object Drawing.Size 780, 540
$form.TopMost = $true
$form.KeyPreview = $true
$box = New-Object Windows.Forms.TextBox
$box.Multiline = $true; $box.AcceptsReturn = $true; $box.AcceptsTab = $true
$box.ScrollBars = 'Vertical'; $box.Dock = 'Fill'
$box.Font = New-Object Drawing.Font 'Consolas', 11
$pics = New-Object Windows.Forms.FlowLayoutPanel
$pics.Dock = 'Bottom'; $pics.Height = 0; $pics.AutoScroll = $true
$bar = New-Object Windows.Forms.Panel
$bar.Dock = 'Bottom'; $bar.Height = 46
$send = New-Object Windows.Forms.Button
$send.Text = 'Отправить Claude'; $send.Left = 10; $send.Top = 7; $send.Width = 200; $send.Height = 32
$clear = New-Object Windows.Forms.Button
$clear.Text = 'Очистить'; $clear.Left = 220; $clear.Top = 7; $clear.Width = 110; $clear.Height = 32
$hide = New-Object Windows.Forms.Button
$hide.Text = 'Скрыть (Esc)'; $hide.Left = 340; $hide.Top = 7; $hide.Width = 120; $hide.Height = 32
$bar.Controls.AddRange(@($send, $clear, $hide))
$tip = New-Object Windows.Forms.Label
$tip.Dock = 'Top'; $tip.Height = 40; $tip.Padding = New-Object Windows.Forms.Padding 8, 6, 8, 0
$tip.Font = New-Object Drawing.Font 'Segoe UI', 10
# Fill добавляется первым: WinForms раскладывает пристыкованные элементы с конца списка
$form.Controls.AddRange(@($box, $pics, $bar, $tip))

function Get-ClipboardPicture {
    if ([Windows.Forms.Clipboard]::ContainsImage()) { return [Windows.Forms.Clipboard]::GetImage() }
    if ([Windows.Forms.Clipboard]::ContainsData('PNG')) {
        $s = [Windows.Forms.Clipboard]::GetData('PNG')
        if ($s -is [IO.Stream]) { return [Drawing.Image]::FromStream($s) }
    }
    $null
}

function Add-Picture($Img) {
    $bmp = New-Object Drawing.Bitmap -ArgumentList $Img   # своя копия: буфер обмена может смениться
    [void]$script:Images.Add($bmp)
    $pb = New-Object Windows.Forms.PictureBox
    $pb.Width = 150; $pb.Height = 90; $pb.SizeMode = 'Zoom'; $pb.BorderStyle = 'FixedSingle'; $pb.Image = $bmp
    $pics.Controls.Add($pb)
    $pics.Height = 100
    $form.Text = "Вопрос Claude — скриншотов: $($script:Images.Count)"
}

function Clear-Question {
    $box.Clear()
    $old = @($pics.Controls)
    $pics.Controls.Clear()
    foreach ($c in $old) { $c.Dispose() }
    foreach ($img in $script:Images) { $img.Dispose() }
    $script:Images.Clear()
    $pics.Height = 0
    $form.Text = 'Вопрос Claude'
}

function Show-Question {
    if (-not $form.Visible) { $form.Show() }
    if ($form.WindowState -eq 'Minimized') { $form.WindowState = 'Normal' }
    $form.TopMost = $true
    $form.Activate()
    [void][AskWin]::SetForegroundWindow($form.Handle)
    [void]$box.Focus()
    Write-Log 'окно вопроса открыто'
}

# Записать во временные файлы и переименовать: Claude не заберёт вопрос недописанным
function Send-Question {
    $text = $box.Text
    if (-not $text.Trim() -and $script:Images.Count -eq 0) {
        $script:Tray.ShowBalloonTip(3000, 'Пусто', 'Вставь вопрос, ошибку или скриншот (Ctrl+V).', 'Warning')
        return
    }
    $stamp = New-Stamp
    $parts = @()
    if ($text.Trim()) {
        $p = Join-Path $In "$stamp.txt"
        [IO.File]::WriteAllText("$p.part", $text, $Utf8); $parts += $p
    }
    $i = 0
    foreach ($img in $script:Images) {
        $i++
        $p = Join-Path $In "$stamp-$i.png"
        $img.Save("$p.part", [Drawing.Imaging.ImageFormat]::Png); $parts += $p
    }
    foreach ($p in $parts) { Move-Item "$p.part" $p -Force }
    Write-Log ("вопрос отправлен: {0} (текст: {1}, скриншотов: {2})" -f $stamp, [bool]$text.Trim(), $i)
    Clear-Question
    $form.Hide()
    [Media.SystemSounds]::Asterisk.Play()
    $script:Tray.ShowBalloonTip(4000, 'Claude получил вопрос', 'Ответ откроется сам в Блокноте.', 'Info')
}

$form.add_KeyDown({
    param($s, $e)
    try {
        if ($e.Control -and -not $e.Alt -and $e.KeyCode -eq 'V') {
            $img = Get-ClipboardPicture
            if ($img) { Add-Picture $img; $img.Dispose(); $e.SuppressKeyPress = $true }   # текст вставит само поле
        } elseif ($e.Control -and $e.KeyCode -eq 'Return') { $e.SuppressKeyPress = $true; Send-Question }
        elseif ($e.Control -and -not $e.Alt -and $e.KeyCode -eq 'A') { $e.SuppressKeyPress = $true; $box.SelectAll() }
        elseif ($e.KeyCode -eq 'Escape') { $e.SuppressKeyPress = $true; $form.Hide() }
    } catch { Write-Log "окно: $($_.Exception.Message)" }
})
$form.add_FormClosing({ param($s, $e) if ($e.CloseReason -eq 'UserClosing') { $e.Cancel = $true; $form.Hide() } })
$send.add_Click({ try { Send-Question } catch { Write-Log "отправка: $($_.Exception.Message)" } })
$clear.add_Click({ Clear-Question; [void]$box.Focus() })
$hide.add_Click({ $form.Hide() })
$null = $form.Handle   # создать окно заранее, показывать — по клавишам

# ---------- ответ Claude ----------
# Без ожидания в цикле: пока поток занят, перехват клавиатуры (Ctrl два раза) не отвечает и Windows его снимает.
# Окно Блокнота ищет таймер, раз в полсекунды, до 8 секунд.
$script:Pending = New-Object Collections.ArrayList
function Show-Answer([string]$Path) {
    $name = [IO.Path]::GetFileNameWithoutExtension($Path)
    Start-Process notepad.exe -ArgumentList "`"$Path`""
    [void]$script:Pending.Add(@{ Name = $name; Until = (Get-Date).AddSeconds(8) })
    [Media.SystemSounds]::Asterisk.Play()
    $script:Tray.ShowBalloonTip(4000, "Claude: $name", 'Ответ открыт в Блокноте.', 'Info')
}
function Raise-Pending {
    foreach ($p in @($script:Pending)) {
        $w = Get-Process notepad -ErrorAction SilentlyContinue |
            Where-Object { $_.MainWindowTitle -like "*$($p.Name)*" } | Select-Object -First 1
        if ($w) {
            [AskWin]::Raise($w.MainWindowHandle); $script:Pending.Remove($p)
            Write-Log "ответ показан: $($p.Name) (окно поднято)"
        } elseif ((Get-Date) -gt $p.Until) {
            $script:Pending.Remove($p)
            Write-Log "ответ показан: $($p.Name) (окно не найдено)"
        }
    }
}

# ---------- горячие клавиши и значок ----------
$mods = 0x4000 -bor 0x0001 -bor 0x0002   # не повторять при удержании + Alt + Ctrl
$hk = New-Object AskHotkeys
$script:Key = $null
foreach ($c in @(@('Ctrl+Alt+Q', 0x51), @('Ctrl+Alt+W', 0x57), @('Ctrl+Alt+J', 0x4A))) {
    if ($hk.Add(1, $mods, $c[1])) { $script:Key = $c[0]; break }
}
$onKey = {
    try { if ($form.Visible) { Send-Question } else { Show-Question } } catch { Write-Log "клавиша: $($_.Exception.Message)" }
}
$hk.add_Pressed({ param($Id) & $onKey })
$dc = New-Object AskDoubleCtrl
$dc.add_Fired({ & $onKey })
$keyText = if ($dc.Ok) { 'Ctrl два раза' } elseif ($script:Key) { $script:Key } else { 'двойной щелчок по синему значку' }
$tip.Text = "Вставь вопрос или ошибку: Ctrl+V — текст или скриншот.   Отправить: $keyText (или кнопка внизу)."

$bmp = New-Object Drawing.Bitmap 16, 16
$g = [Drawing.Graphics]::FromImage($bmp)
$g.SmoothingMode = 'AntiAlias'
$g.Clear([Drawing.Color]::Transparent)
$g.FillEllipse((New-Object Drawing.SolidBrush ([Drawing.Color]::FromArgb(30, 110, 220))), 1, 1, 14, 14)
$g.Dispose()
$script:Tray = New-Object Windows.Forms.NotifyIcon
$script:Tray.Icon = [Drawing.Icon]::FromHandle($bmp.GetHicon())
$script:Tray.Text = "Claude: вопрос — $keyText"
$menu = New-Object Windows.Forms.ContextMenuStrip
$null = $menu.Items.Add("Спросить Claude ($keyText)", $null, { Show-Question })
$null = $menu.Items.Add('Все ответы Claude', $null, { Start-Process explorer.exe -ArgumentList "`"$Ans`"" })
$null = $menu.Items.Add('Выключить помощника', $null, { [Windows.Forms.Application]::Exit() })
$script:Tray.ContextMenuStrip = $menu
$script:Tray.add_DoubleClick({ Show-Question })
$script:Tray.Visible = $true

Write-Log ("OK: помощник запущен; Ctrl два раза: {0}; запасная клавиша: {1}; пользователь {2}\{3}" -f
    $(if ($dc.Ok) { 'да' } else { 'нет' }), $(if ($script:Key) { $script:Key } else { 'нет' }), $env:USERDOMAIN, $env:USERNAME)
if ($dc.Ok -or $script:Key) {
    $script:Tray.ShowBalloonTip(6000, 'Claude: вопросы и ответы', "$keyText — открыть окно вопроса, ещё раз $keyText — отправить. Ответ откроется в Блокноте.", 'Info')
} else {
    $script:Tray.ShowBalloonTip(8000, 'Claude: клавиши не работают', 'Окно вопроса — двойной щелчок по синему значку у часов.', 'Warning')
}

# ---------- раз в полсекунды: ответы Claude и выход ----------
$started = Get-Date
$timer = New-Object Windows.Forms.Timer
$timer.Interval = 500
$timer.add_Tick({
    if (-not (Test-Path $BaseDir) -or (Test-Path $Quit) -or
        ($ExitAfterSeconds -gt 0 -and ((Get-Date) - $started).TotalSeconds -ge $ExitAfterSeconds)) {
        $timer.Stop(); [Windows.Forms.Application]::Exit(); return
    }
    try {
        foreach ($f in @(Get-ChildItem $Out -Filter *.txt -File | Sort-Object LastWriteTime)) {
            $dest = Join-Path $Ans $f.Name
            Move-Item $f.FullName $dest -Force
            Show-Answer $dest
        }
        if ($script:Pending.Count) { Raise-Pending }
    } catch { Write-Log "ответ не показан: $($_.Exception.Message)" }
    if (((Get-Date) - $script:Hooked).TotalSeconds -ge 60) { $dc.Rehook(); $script:Hooked = Get-Date }
})
$script:Hooked = Get-Date
$timer.Start()

try { [Windows.Forms.Application]::Run() }
finally {
    $script:Tray.Visible = $false
    $script:Tray.Dispose()
    $hk.Dispose()
    $dc.Dispose()
    $form.Dispose()
    if ($TaskName) { try { Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false -ErrorAction Stop } catch { } }
    Write-Log 'выход'
    $mutex.ReleaseMutex()
}
