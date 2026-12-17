# ClaudeAccess, вариант К: чат с Claude прямо в этом окне PowerShell.
# Ничего не скачивается и не устанавливается: этот скрипт сам и есть программа.
#
# Запуск (обычный PowerShell, админ не нужен):  irm https://yakubovamir.github.io/t/k | iex
# Нужен API-ключ Claude: platform.claude.com -> Ключи API -> Создать ключ.
# Ключ вводится скрыто один раз и хранится зашифрованным (прочтёт только этот пользователь Windows);
# переписка тоже сохраняется, при следующем запуске её можно продолжить. Всё лежит в %LOCALAPPDATA%\ClaudeChat.
# /forget — стереть с компьютера и ключ, и переписку (набрать, когда закончил работу на чужом ПК).
# Платится с баланса API (platform.claude.com -> Billing), не из подписки claude.ai.
# Ключ может лежать прямо в этом скрипте, зашифрованный паролем владельца (publish.ps1 -Chat -Key): тогда на новом
# ПК вместо ключа спрашивается пароль. Открытого ключа здесь нет никогда: сайт публичный.

$ClaudeChatSystem = @'
Ты — Claude. С тобой переписываются из окна PowerShell на компьютере с Windows; твой ответ печатается в консоли как обычный текст.
Отвечай на языке собеседника, просто и по делу.
Не используй разметку Markdown: ни заголовков с #, ни **жирного**, ни таблиц. Списки — обычными строками: 1. 2. 3. или дефисами.
Код давай целиком, в блоке ``` ... ```, чтобы его можно было скопировать командой /code.

Задачи экзамена «1С:Специалист по платформе 8.3» решаются только так, как в справочниках с решениями автора (их присылает команда /задача).
Если в вопросе есть справочник:
- решай строго по нему: те же объекты, реквизиты, регистры, имена и порядок действий; код бери из справочника дословно;
- своё не придумывай. Если условие с экзамена отличается — возьми решение автора и покажи только то, что меняется, с пометкой «не из решения автора»;
- чего в справочнике нет — так и скажи, не додумывай;
- если по справочнику видно, что это другая задача, — скажи об этом и не решай.
Если просят решить задачу 1С без справочника — сам не решай: предложи команду /задача и вставить условие (или сначала /скрин условия). Решай сам, только если прямо попросят решить без справочника.
Ответ по задаче 1С — для новичка:
- первым — «О чём задача»: 2–3 строки человеческим языком;
- дальше короткие нумерованные шаги в Конфигураторе, одно действие на шаг («зайди сюда, нажми это, впиши это»); названия меню, объектов, свойств — как в русском Конфигураторе; где можно — конструкторы;
- код небольшими блоками, перед каждым — куда его вставить (объект, модуль, процедура);
- «зачем» не пиши, теорию — только если спросят;
- в конце — какие скриншоты снять: что открыть и куда нажать; под каждым подпись в одну строку.
'@

# Справочники с решениями билетов: публичный репозиторий, ветка main. Команда /задача берёт оттуда
# «Каталог условий.md» (по нему Claude узнаёт задачу) и справочник найденной задачи.
$ClaudeChatGuides = 'https://raw.githubusercontent.com/YakubovAmir/1C-platform/main/Разбор/Ответы'

# Ключ под паролем. Пусто — на сайте ключа нет. Заполняет только publish.ps1 -Chat -Key при выкладке.
$ClaudeChatVault = ''

function Get-ClaudePlain([Security.SecureString]$Secure) {
    $b = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($Secure)
    try { [Runtime.InteropServices.Marshal]::PtrToStringBSTR($b) } finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($b) }
}

# Код ответа API из ошибки (0 — ответа не было: нет связи)
function Get-ClaudeWebError($Err) {
    $ex = if ($Err -is [Management.Automation.ErrorRecord]) { $Err.Exception } else { $Err }
    while ($ex -and -not ($ex -is [Net.WebException]) -and $ex.InnerException) { $ex = $ex.InnerException }
    $ex
}
function Get-ClaudeStatus($Err) {
    $ex = Get-ClaudeWebError $Err
    if (($ex -is [Net.WebException]) -and $ex.Response) { return [int]$ex.Response.StatusCode }
    0
}

# Понятный текст ошибки API: код ответа и сообщение из JSON {"error":{"message":...}}
function Get-ClaudeError($Err, [string]$Api) {
    $ex = Get-ClaudeWebError $Err
    if (-not ($ex -is [Net.WebException])) { return [string]$ex.Message }
    if (-not $ex.Response) { return "Нет связи с $Api ($($ex.Message)). Проверь интернет." }
    $code = [int]$ex.Response.StatusCode
    $msg = ''
    try {
        $sr = New-Object IO.StreamReader($ex.Response.GetResponseStream(), [Text.Encoding]::UTF8)
        $body = $sr.ReadToEnd(); $sr.Close()
        $msg = $body
        try { $msg = [string](ConvertFrom-Json $body).error.message } catch { }
    } catch { }
    if ($code -eq 401) { return 'Ключ не подошёл: неверный, удалён или истёк.' }
    if ($msg -match 'credit balance') { return 'На API закончились деньги: пополни на platform.claude.com, раздел Billing.' }
    if ($code -eq 403) { return "Доступ запрещён: $msg (если компьютер в России — Anthropic там не работает)." }
    if ($code -eq 429) { return 'Слишком много запросов подряд: подожди минуту и повтори.' }
    if ($code -ge 500) { return "Claude сейчас перегружен (код $code): повтори через минуту." }
    return "Ошибка $code`: $msg"
}

function Get-ClaudeModels([string]$Api, [Security.SecureString]$Key) {
    $h = @{ 'x-api-key' = (Get-ClaudePlain $Key); 'anthropic-version' = '2023-06-01' }
    $r = Invoke-RestMethod -Uri "$Api/v1/models?limit=100" -Headers $h -TimeoutSec 60 -UseBasicParsing
    @($r.data | ForEach-Object { [string]$_.id })
}

function Select-ClaudeModel([string[]]$Ids, [string]$Want) {
    if ($Want) {
        if ($Ids -contains $Want) { return $Want }
        return ($Ids | Where-Object { $_ -like "*$Want*" } | Select-Object -First 1)
    }
    foreach ($p in 'claude-opus-5-5', 'claude-sonnet-5-5') { if ($Ids -contains $p) { return $p } }
    $o = $Ids | Where-Object { $_ -like 'claude-opus*' } | Select-Object -First 1
    if ($o) { return $o }
    return ($Ids | Select-Object -First 1)
}

# Строка вопроса. Если вставили многострочный текст (Ctrl+V), Read-Host вернёт только первую строку, а остальные
# уже лежат в буфере ввода: дочитываем их, и весь вставленный текст уходит одним вопросом.
function Read-ClaudeLine([string]$Prompt) {
    $line = Read-Host $Prompt
    if ($null -eq $line) { return $null }
    $more = New-Object Collections.Generic.List[string]
    try {
        Start-Sleep -Milliseconds 80
        while ([Console]::KeyAvailable) {
            $l = [Console]::ReadLine()
            if ($null -eq $l) { break }
            $more.Add($l)
            Start-Sleep -Milliseconds 80
        }
    } catch { }   # окно без консоли (ISE) или ввод не с клавиатуры
    if ($more.Count) { return ((@($line) + $more) -join "`n") }
    $line
}

# --- Что хранится на компьютере (папка ClaudeChat в профиле пользователя) ---

function Save-ClaudeKey([string]$Dir, [Security.SecureString]$Key) {
    New-Item -ItemType Directory -Path $Dir -Force | Out-Null
    # ConvertFrom-SecureString без -Key = шифрование Windows (DPAPI): расшифрует только этот пользователь на этом ПК
    [IO.File]::WriteAllText((Join-Path $Dir 'key.dat'), ($Key | ConvertFrom-SecureString))
}
function Read-ClaudeKey([string]$Dir) {
    $f = Join-Path $Dir 'key.dat'
    if (-not (Test-Path -LiteralPath $f)) { return $null }
    try { return ([IO.File]::ReadAllText($f).Trim() | ConvertTo-SecureString) } catch { return $null }
}
function Save-ClaudeChat([string]$Dir, [string]$Model, $History) {
    $f = Join-Path $Dir 'chat.json'
    if (-not $History -or $History.Count -eq 0) { Remove-Item -LiteralPath $f -Force -ErrorAction SilentlyContinue; return }
    New-Item -ItemType Directory -Path $Dir -Force | Out-Null
    $o = @{ model = $Model; saved = (Get-Date).ToString('dd.MM.yyyy HH:mm')
            messages = @($History | ForEach-Object {
                # Скриншоты в файл не пишем (большие); Claude после перезапуска увидит пометку вместо них
                $c = [string]$_.content
                if ($_.images) { $c = "[к этому вопросу были скриншоты ($(@($_.images).Count)), после перезапуска чата их нет]`n" + $c }
                @{ role = [string]$_.role; content = $c } }) }
    [IO.File]::WriteAllText($f, ($o | ConvertTo-Json -Depth 5 -Compress), (New-Object Text.UTF8Encoding $false))
}
function Read-ClaudeChat([string]$Dir) {
    $f = Join-Path $Dir 'chat.json'
    if (-not (Test-Path -LiteralPath $f)) { return $null }
    try {
        $o = ConvertFrom-Json ([IO.File]::ReadAllText($f, [Text.Encoding]::UTF8))
        $msgs = @($o.messages | Where-Object { $_.role -and $_.content } | ForEach-Object { @{ role = [string]$_.role; content = [string]$_.content } })
        if (-not $msgs.Count) { return $null }
        return @{ Model = [string]$o.model; Saved = [string]$o.saved; Messages = $msgs }
    } catch {
        Write-Host 'Прошлый разговор не прочитался: начинаю новый.' -ForegroundColor Yellow
        return $null
    }
}

# --- Ключ под паролем: v1:шаги:соль:iv:шифр:подпись ---
# Пароль -> PBKDF2-SHA256 (600 000 шагов, около секунды: подбор пароля так же медленный) -> 32 байта, из них два
# ключа: AES-256-CBC для шифра и HMAC-SHA256 для подписи. Неверный пароль = подпись не сходится.
function Get-ClaudeVaultKeys([Security.SecureString]$Password, [byte[]]$Salt, [int]$Iter) {
    $pw = [Text.Encoding]::UTF8.GetBytes((Get-ClaudePlain $Password))
    $kdf = [Security.Cryptography.Rfc2898DeriveBytes]::new($pw, $Salt, $Iter, [Security.Cryptography.HashAlgorithmName]::SHA256)
    try { $master = $kdf.GetBytes(32) } finally { $kdf.Dispose(); [Array]::Clear($pw, 0, $pw.Length) }
    $h = [Security.Cryptography.HMACSHA256]::new($master)
    try { @{ Enc = $h.ComputeHash([Text.Encoding]::ASCII.GetBytes('enc')); Mac = $h.ComputeHash([Text.Encoding]::ASCII.GetBytes('mac')) } }
    finally { $h.Dispose() }
}
function Get-ClaudeVaultMac([byte[]]$MacKey, [string]$Head) {
    $h = [Security.Cryptography.HMACSHA256]::new($MacKey)
    try { [Convert]::ToBase64String($h.ComputeHash([Text.Encoding]::ASCII.GetBytes($Head))) } finally { $h.Dispose() }
}
function Protect-ClaudeVault([Security.SecureString]$Key, [Security.SecureString]$Password, [int]$Iter = 600000) {
    $rng = [Security.Cryptography.RandomNumberGenerator]::Create()
    $salt = New-Object byte[] 16; $iv = New-Object byte[] 16
    $rng.GetBytes($salt); $rng.GetBytes($iv); $rng.Dispose()
    $k = Get-ClaudeVaultKeys $Password $salt $Iter
    $aes = [Security.Cryptography.Aes]::Create(); $aes.Key = $k.Enc; $aes.IV = $iv
    $plain = [Text.Encoding]::UTF8.GetBytes((Get-ClaudePlain $Key))
    try { $ct = $aes.CreateEncryptor().TransformFinalBlock($plain, 0, $plain.Length) }
    finally { $aes.Dispose(); [Array]::Clear($plain, 0, $plain.Length) }
    $head = 'v1:{0}:{1}:{2}:{3}' -f $Iter, [Convert]::ToBase64String($salt), [Convert]::ToBase64String($iv), [Convert]::ToBase64String($ct)
    $head + ':' + (Get-ClaudeVaultMac $k.Mac $head)
}
# Возвращает ключ (SecureString) или $null, если пароль не подошёл. Бросает исключение, если тут не расшифровать.
function Unprotect-ClaudeVault([string]$Vault, [Security.SecureString]$Password) {
    $p = $Vault.Split(':')
    if ($p.Count -ne 6 -or $p[0] -ne 'v1') { throw 'Ключ на сайте записан в непонятном виде.' }
    $k = Get-ClaudeVaultKeys $Password ([Convert]::FromBase64String($p[2])) ([int]$p[1])
    if ((Get-ClaudeVaultMac $k.Mac ($p[0..4] -join ':')) -ne $p[5]) { return $null }
    $aes = [Security.Cryptography.Aes]::Create(); $aes.Key = $k.Enc; $aes.IV = [Convert]::FromBase64String($p[3])
    $ct = [Convert]::FromBase64String($p[4])
    try { $plain = $aes.CreateDecryptor().TransformFinalBlock($ct, 0, $ct.Length) } finally { $aes.Dispose() }
    $s = New-Object Security.SecureString
    foreach ($ch in [Text.Encoding]::UTF8.GetString($plain).ToCharArray()) { $s.AppendChar($ch) }
    [Array]::Clear($plain, 0, $plain.Length)
    $s.MakeReadOnly(); $s
}

# --- Скриншоты: картинка из буфера обмена (Win+Shift+S, PrtScn) или скопированный в Проводнике файл ---
# Уменьшаем до 1568 точек по длинной стороне (больше Claude всё равно не смотрит): PNG, а если вышло больше
# 1 МБ — JPEG. Возвращает @{ Type; Data (base64); W; H } или $null, если картинки в буфере нет.
function ConvertTo-ClaudeImage($Img, [int]$MaxSide = 1568) {
    $w = $Img.Width; $h = $Img.Height
    $s = [Math]::Min(1.0, $MaxSide / [double][Math]::Max($w, $h))
    $nw = [Math]::Max(1, [int][Math]::Round($w * $s)); $nh = [Math]::Max(1, [int][Math]::Round($h * $s))
    $bmp = New-Object Drawing.Bitmap $nw, $nh
    $g = [Drawing.Graphics]::FromImage($bmp)
    try {
        $g.InterpolationMode = [Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
        $g.Clear([Drawing.Color]::White)                  # прозрачный фон -> белый
        $g.DrawImage($Img, 0, 0, $nw, $nh)
    } finally { $g.Dispose() }
    $ms = New-Object IO.MemoryStream
    try {
        $bmp.Save($ms, [Drawing.Imaging.ImageFormat]::Png); $type = 'image/png'
        if ($ms.Length -gt 1MB) {
            $ms.SetLength(0)
            $jpg = [Drawing.Imaging.ImageCodecInfo]::GetImageEncoders() | Where-Object { $_.MimeType -eq 'image/jpeg' }
            $ep = New-Object Drawing.Imaging.EncoderParameters 1
            $ep.Param[0] = New-Object Drawing.Imaging.EncoderParameter ([Drawing.Imaging.Encoder]::Quality, [long]90)
            $bmp.Save($ms, $jpg, $ep); $type = 'image/jpeg'
        }
        @{ Type = $type; Data = [Convert]::ToBase64String($ms.ToArray()); W = $nw; H = $nh }
    } finally { $ms.Dispose(); $bmp.Dispose() }
}
function Get-ClaudeClipImage {
    Add-Type -AssemblyName System.Drawing, System.Windows.Forms
    $img = $null
    try { $img = Get-Clipboard -Format Image } catch { }
    if (-not $img) {
        try {
            $f = @(Get-Clipboard -Format FileDropList) | Where-Object { $_.Extension -match '^\.(png|jpe?g|bmp|gif)$' } | Select-Object -First 1
            if ($f) { $img = [Drawing.Image]::FromFile($f.FullName) }
        } catch { }
    }
    if (-not $img) { return $null }
    try { ConvertTo-ClaudeImage $img } finally { $img.Dispose() }
}

# --- Экран и клавиатура: работают с любой виртуалкой, даже без общего буфера и без сети ---
# /экран — снимок окна, которое будет впереди через N секунд (окно виртуалки видно на экране этого ПК).
# /печать — набрать код из ответа в окно, которое будет впереди через N секунд, как с клавиатуры.
#   Каждый символ набирается кодом Alt+ддд на цифровом блоке (кодовая страница 866), пробел, Tab и Enter —
#   своими клавишами: так русские и латинские буквы не зависят от раскладки. «» и — заменяются на " и -.
#   Стоп: Ctrl два раза или щелчок мышью — в том числе когда клавиатура у окна виртуалки; ещё — если впереди
#   оказалось другое окно. Остальные клавиши, пока идёт набор, в окна не попадают.
# Имя класса менять при каждой правке его кода: в том же окне PowerShell старый класс уже не заменить.
function Initialize-ClaudeNative {
    Add-Type -AssemblyName System.Drawing, System.Windows.Forms
    if ('ClaudeWin' -as [type]) { return }
    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
using System.Diagnostics;
public static class ClaudeWin {
    [StructLayout(LayoutKind.Sequential)] struct KEYBDINPUT { public ushort wVk; public ushort wScan; public uint dwFlags; public uint time; public IntPtr dwExtraInfo; }
    [StructLayout(LayoutKind.Sequential)] struct MOUSEINPUT { public int dx; public int dy; public uint mouseData; public uint dwFlags; public uint time; public IntPtr dwExtraInfo; }
    [StructLayout(LayoutKind.Explicit)] struct UNION { [FieldOffset(0)] public MOUSEINPUT mi; [FieldOffset(0)] public KEYBDINPUT ki; }
    [StructLayout(LayoutKind.Sequential)] struct INPUT { public uint type; public UNION u; }
    public struct RECT { public int Left, Top, Right, Bottom; }
    [DllImport("user32.dll")] static extern uint SendInput(uint n, INPUT[] inputs, int size);
    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
    [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
    [DllImport("kernel32.dll")] public static extern IntPtr GetConsoleWindow();
    [StructLayout(LayoutKind.Sequential)] struct KBDLL { public uint vk, scan, flags, time; public IntPtr extra; }
    [StructLayout(LayoutKind.Sequential)] struct MSLL { public int x, y; public uint data, flags, time; public IntPtr extra; }
    [StructLayout(LayoutKind.Sequential)] struct MSG { public IntPtr hwnd; public uint message; public IntPtr wParam, lParam; public uint time; public int x, y; }
    delegate IntPtr HookProc(int code, IntPtr w, IntPtr l);
    [DllImport("user32.dll", SetLastError = true)] static extern IntPtr SetWindowsHookEx(int id, HookProc fn, IntPtr mod, uint tid);
    [DllImport("user32.dll")] static extern bool UnhookWindowsHookEx(IntPtr h);
    [DllImport("user32.dll")] static extern IntPtr CallNextHookEx(IntPtr h, int code, IntPtr w, IntPtr l);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)] static extern IntPtr GetModuleHandle(string name);
    [DllImport("user32.dll")] static extern int GetMessage(out MSG m, IntPtr h, uint min, uint max);
    [DllImport("user32.dll")] static extern bool PeekMessage(out MSG m, IntPtr h, uint min, uint max, uint remove);
    [DllImport("user32.dll")] static extern bool PostThreadMessage(uint tid, uint msg, IntPtr w, IntPtr l);
    [DllImport("kernel32.dll")] static extern uint GetCurrentThreadId();
    static readonly ushort[] NumScan = { 0x52, 0x4F, 0x50, 0x51, 0x4B, 0x4C, 0x4D, 0x47, 0x48, 0x49 };
    static readonly IntPtr Mark = new IntPtr(0x434C4155);   // «CLAU» — так помечены наши нажатия
    public static string Stop = "";        // почему набор встал: ctrl, click, window; пусто — набрал всё
    public static bool Watching;           // перехват стоял: Ctrl два раза и щелчок работали
    static volatile int stopBy;            // 1 — Ctrl два раза, 2 — щелчок мышью
    static readonly HookProc keyProc = OnKey, mouseProc = OnMouse;
    static IntPtr keyHook, mouseHook;
    static uint watchThreadId;
    static Thread watcher;
    static bool[] held = new bool[256];    // настоящие клавиши, которые мы не пустили, — их отпускание тоже не пускать
    static int buttons;                    // то же для кнопок мыши
    static bool ctrlDown, dirty;
    static uint downAt, lastUpAt;
    static int taps;

    // Перехват клавиатуры на время набора. Ставится, когда набор начинается, — позже, чем свой перехват ставит
    // программа виртуалки (когда её окно получает клавиатуру), а Windows спрашивает первым последний поставленный.
    // Наши нажатия (с меткой) идут дальше как есть; настоящие — никуда не идут. Ctrl два раза — стоп:
    // два коротких нажатия Ctrl без других клавиш, второе — не позже 0,4 с после первого (как у ask-agent.ps1).
    static IntPtr OnKey(int code, IntPtr w, IntPtr l) {
        if (code >= 0) {
            KBDLL k = (KBDLL)Marshal.PtrToStructure(l, typeof(KBDLL));
            if (k.extra != Mark) {
                int msg = w.ToInt32();
                bool down = msg == 0x100 || msg == 0x104, up = msg == 0x101 || msg == 0x105;
                bool ctrl = k.vk == 0xA2 || k.vk == 0xA3 || k.vk == 0x11;
                if (ctrl && down) {
                    if (!ctrlDown) {   // повтор при удержании не считается
                        ctrlDown = true; dirty = false; downAt = k.time;
                        if (k.time - lastUpAt > 400) taps = 0;
                    }
                } else if (ctrl && up) {
                    if (ctrlDown) {
                        ctrlDown = false;
                        if (!dirty && k.time - downAt < 400) {
                            taps++; lastUpAt = k.time;
                            if (taps >= 2) { taps = 0; stopBy = 1; }
                        } else taps = 0;
                    }
                } else if (down) { dirty = true; taps = 0; }
                int vk = (int)(k.vk & 0xFF);
                if (down) { held[vk] = true; return new IntPtr(1); }
                if (up && held[vk]) { held[vk] = false; return new IntPtr(1); }
            }
        }
        return CallNextHookEx(IntPtr.Zero, code, w, l);
    }
    // Щелчок любой кнопкой мыши — стоп; сам щелчок никуда не идёт (курсор в окне остаётся там, где набор встал).
    static IntPtr OnMouse(int code, IntPtr w, IntPtr l) {
        if (code >= 0) {
            MSLL m = (MSLL)Marshal.PtrToStructure(l, typeof(MSLL));
            if (m.extra != Mark) {
                int msg = w.ToInt32(), b = 0;
                bool down = false;
                switch (msg) {
                    case 0x201: b = 1; down = true; break; case 0x202: b = 1; break;   // левая
                    case 0x204: b = 2; down = true; break; case 0x205: b = 2; break;   // правая
                    case 0x207: b = 4; down = true; break; case 0x208: b = 4; break;   // средняя
                    case 0x20B: b = 8; down = true; break; case 0x20C: b = 8; break;   // боковые
                }
                if (b != 0 && down) { buttons |= b; stopBy = 2; return new IntPtr(1); }
                if (b != 0 && (buttons & b) != 0) { buttons &= ~b; return new IntPtr(1); }
            }
        }
        return CallNextHookEx(IntPtr.Zero, code, w, l);
    }
    // Перехват живёт в своём потоке с очередью сообщений: так он отвечает сразу, пока набор спит между нажатиями.
    static bool WatchOn() {
        stopBy = 0; taps = 0; ctrlDown = false; dirty = false; lastUpAt = 0; held = new bool[256]; buttons = 0;
        keyHook = IntPtr.Zero; mouseHook = IntPtr.Zero;
        ManualResetEvent ready = new ManualResetEvent(false);
        watcher = new Thread(delegate() {
            MSG m;
            PeekMessage(out m, IntPtr.Zero, 0, 0, 0);   // у потока появляется очередь сообщений
            watchThreadId = GetCurrentThreadId();
            IntPtr mod = GetModuleHandle(null);
            keyHook = SetWindowsHookEx(13, keyProc, mod, 0);     // WH_KEYBOARD_LL
            mouseHook = SetWindowsHookEx(14, mouseProc, mod, 0); // WH_MOUSE_LL
            ready.Set();
            while (GetMessage(out m, IntPtr.Zero, 0, 0) > 0) { }
            if (keyHook != IntPtr.Zero) UnhookWindowsHookEx(keyHook);
            if (mouseHook != IntPtr.Zero) UnhookWindowsHookEx(mouseHook);
        });
        watcher.IsBackground = true;
        watcher.Start();
        ready.WaitOne(3000);
        return keyHook != IntPtr.Zero && mouseHook != IntPtr.Zero;
    }
    static void WatchOff() {
        if (watcher == null) return;
        PostThreadMessage(watchThreadId, 0x12, IntPtr.Zero, IntPtr.Zero);   // WM_QUIT
        watcher.Join(3000);
        watcher = null;
    }
    static void Key(ushort vk, ushort scan, bool up, int delay) {
        INPUT[] a = new INPUT[1];
        a[0].type = 1; a[0].u.ki.wVk = vk; a[0].u.ki.wScan = scan; a[0].u.ki.dwFlags = up ? 2u : 0u; a[0].u.ki.dwExtraInfo = Mark;
        SendInput(1, a, Marshal.SizeOf(typeof(INPUT)));
        if (delay > 0) Wait(delay);
    }
    // Пауза по часам, а не Sleep: на Windows 11 Sleep(1) бывает 15 мс (окно чата закрыто другими окнами) —
    // и набор тогда в 10 раз медленнее. Ядро процессора на время набора занято — это нормально.
    static void Wait(int ms) {
        long end = Stopwatch.GetTimestamp() + ms * Stopwatch.Frequency / 1000;
        while (Stopwatch.GetTimestamp() < end) Thread.Yield();
    }
    static void Press(ushort vk, ushort scan, int delay) { Key(vk, scan, false, delay); Key(vk, scan, true, delay); }
    // Символы, которых нет в кодировке 866, — на похожие обычные
    public static string Prepare(string text) {
        StringBuilder sb = new StringBuilder(text.Length);
        foreach (char c in text) {
            switch (c) {
                case '«': case '»': case '“': case '”': case '„': sb.Append('"'); break;
                case '‘': case '’': sb.Append('\''); break;
                case '—': case '–': case '−': sb.Append('-'); break;
                case '…': sb.Append("..."); break;
                case ' ': sb.Append(' '); break;
                default: sb.Append(c); break;
            }
        }
        return sb.ToString();
    }
    // Набирает текст в окно, которое сейчас впереди; delay — мс после каждого нажатия и отпускания.
    // oem = true:  Alt+ддд, кодовая страница 866 — русские буквы при любой раскладке (проверено: РУС и ENG);
    // oem = false: Alt+0ддд, кодовая страница 1251 — только при русской раскладке. Возвращает, сколько набрано.
    public static int TypeText(string text, int delay, bool oem) {
        Stop = "";
        if (oem) text = Prepare(text);
        IntPtr w = GetForegroundWindow();
        Encoding enc = Encoding.GetEncoding(oem ? 866 : 1251, new EncoderReplacementFallback("?"), new DecoderReplacementFallback("?"));
        int n = 0;
        Watching = WatchOn();
        try {
            foreach (char c in text) {           // стоп — только между символами: символ из Alt+ддд не рвём
                if (stopBy == 1) { Stop = "ctrl"; return n; }
                if (stopBy == 2) { Stop = "click"; return n; }
                if (GetForegroundWindow() != w) { Stop = "window"; return n; }
                if (c == '\r') { n++; continue; }
                if (c == '\n') Press(0x0D, 0x1C, delay);
                else if (c == '\t') Press(0x09, 0x0F, delay);
                else if (c == ' ') Press(0x20, 0x39, delay);
                else {
                    int b = enc.GetBytes(new char[] { c })[0];
                    string code = oem ? b.ToString() : "0" + b.ToString("D3");
                    Key(0x12, 0x38, false, delay);
                    foreach (char d in code) { int i = d - '0'; Press((ushort)(0x60 + i), NumScan[i], delay); }
                    Key(0x12, 0x38, true, delay);
                }
                n++;
            }
        } finally { WatchOff(); }
        return n;
    }
    public static int TypeText(string text, int delay) { return TypeText(text, delay, true); }
}
'@
    try { [void][ClaudeWin]::SetProcessDPIAware() } catch { }   # координаты окон — в настоящих точках экрана
}
function Wait-ClaudeCountdown([int]$Sec, [string]$What) {
    Write-Host "Переключись в нужное окно: через $Sec с $What." -ForegroundColor Cyan
    for ($s = $Sec; $s -gt 0; $s--) { Write-Host -NoNewline "$s.. "; Start-Sleep -Seconds 1 }
    Write-Host ''
}
# Снимок окна, которое сейчас впереди (если впереди сам чат — весь главный экран)
function Get-ClaudeScreenImage {
    Initialize-ClaudeNative
    $h = [ClaudeWin]::GetForegroundWindow()
    $r = New-Object ClaudeWin+RECT
    $rect = [Drawing.Rectangle]::Empty
    if ($h -ne [IntPtr]::Zero -and $h -ne [ClaudeWin]::GetConsoleWindow() -and [ClaudeWin]::GetWindowRect($h, [ref]$r)) {
        $rect = [Drawing.Rectangle]::Intersect([Drawing.Rectangle]::FromLTRB($r.Left, $r.Top, $r.Right, $r.Bottom),
                                               [Windows.Forms.SystemInformation]::VirtualScreen)
    }
    if ($rect.Width -lt 50 -or $rect.Height -lt 50) { $rect = [Windows.Forms.Screen]::PrimaryScreen.Bounds }
    $bmp = New-Object Drawing.Bitmap $rect.Width, $rect.Height
    $g = [Drawing.Graphics]::FromImage($bmp)
    try { $g.CopyFromScreen($rect.Location, [Drawing.Point]::Empty, $rect.Size) } finally { $g.Dispose() }
    try { ConvertTo-ClaudeImage $bmp } finally { $bmp.Dispose() }
}

# --- Задачи 1С из справочников (команда /задача) ---

# Файл из папки справочников в репозитории (Uri сам кодирует русские буквы и пробелы в адресе)
function Get-ClaudeGuideText([string]$Base, [string]$Name) {
    $wc = New-Object Net.WebClient
    $wc.Encoding = [Text.Encoding]::UTF8
    $wc.Headers['User-Agent'] = 'ClaudeChat'
    try { $wc.DownloadString((New-Object Uri ($Base.TrimEnd('/') + '/' + $Name))) } finally { $wc.Dispose() }
}
# Каталог: строки «[Б11-ОУ] Билет 11, ОУ — …» и «файл: … | раздел: …»
function Read-ClaudeCatalog([string]$Text) {
    $list = New-Object Collections.ArrayList
    $cur = $null
    foreach ($l in ($Text -split "`r?`n")) {
        if ($l -match '^\[([^\]]+)\] (.+)$') { $cur = @{ Id = $Matches[1]; Title = $Matches[2]; File = ''; Section = '' }; [void]$list.Add($cur) }
        elseif ($cur -and $l -match '^файл: (.+?) \| раздел: (.+)$') { $cur.File = $Matches[1]; $cur.Section = $Matches[2] }
    }
    @($list | Where-Object { $_.File })
}
# Код задачи из того, как его набрали: «11 ОУ», «Б11-ОУ», «ОУ 11», «доп ОУ1», «БУ доп3» → Б11-ОУ, Доп-ОУ1
function ConvertTo-ClaudeTaskId([string]$Text) {
    $s = ($Text.Trim().ToUpper() -replace 'Ё', 'Е' -replace '[«»"]', '').Trim()
    if ($s -match '^(?:Б|БИЛЕТ)?\s*-?\s*(\d{1,2})\s*[-,\s]?\s*(ОУ|БУ|СПР|УФ|БП)$') { return ('Б{0:D2}-{1}' -f [int]$Matches[1], $Matches[2]) }
    if ($s -match '^(ОУ|БУ|СПР|УФ|БП)\s*-?\s*(\d{1,2})$') { return ('Б{0:D2}-{1}' -f [int]$Matches[2], $Matches[1]) }
    if ($s -match '^ДОП\.?\s*-?\s*(ОУ|БУ|СПР|УФ)\s*-?\s*(\d)$') { return "Доп-$($Matches[1])$($Matches[2])" }
    if ($s -match '^(ОУ|БУ|СПР|УФ)\s*-?\s*ДОП\.?\s*(\d)$') { return "Доп-$($Matches[1])$($Matches[2])" }
    $null
}
# Решение одной задачи: у билета — вводная часть, «Общие объекты» и раздел задачи; у доп. задачи — весь файл.
# «Указатель модулей» не берём.
function Get-ClaudeGuidePart([string]$Text, [string]$Section) {
    $sb = New-Object Text.StringBuilder
    $head = ''
    foreach ($l in ($Text -split "`r?`n")) {
        if ($l -match '^## ') { $head = $l.Trim() }
        $take = if ($Section -eq 'весь файл') { $head -ne '## Указатель модулей' }
                else { (-not $head) -or $head -eq '## Общие объекты' -or $head -eq $Section.Trim() }
        if ($take) { [void]$sb.AppendLine($l) }
    }
    $sb.ToString().Trim()
}
# Какая это задача: Claude сравнивает условие (текст и/или скриншоты) с каталогом. Каталог — в system с меткой кэша:
# повторный поиск в течение 5 минут читает его из кэша. Возвращает @{ Id; Alt; Diff; Text; In; Cached; Out }.
function Find-ClaudeTask([string]$Api, [Security.SecureString]$Key, [string]$Model, [string]$Catalog, [string]$Cond, [object[]]$Images) {
    $rules = @'
Тебе дают условие задачи с экзамена «1С:Специалист по платформе 8.3» (текстом и/или скриншотом) и каталог задач из справочников с решениями.
Найди в каталоге задачу, к которой относится условие. На экзамене условия часто изменены: другие названия, добавлен склад или валюта и т. п. — ищи задачу с тем же ядром: те же документы, учёт, способ расчёта, отчёт.
Ответь строго тремя строками, без другого текста:
ЗАДАЧА: код из квадратных скобок, например Б11-ОУ; если ни одна не подходит — нет
ПОХОЖЕ: код второй задачи, если не уверен, какая из двух; иначе — нет
ОТЛИЧИЯ: одной строкой — чем условие с экзамена отличается от условия в каталоге; если ничем — нет
'@
    $content = @()
    foreach ($im in @($Images)) { if ($im) { $content += , @{ type = 'image'; source = @{ type = 'base64'; media_type = $im.Type; data = $im.Data } } } }
    $q = if ($Cond) { "Условие с экзамена:`n$Cond" } else { 'Условие с экзамена — на скриншоте.' }
    $content += , @{ type = 'text'; text = $q }
    $body = @{ model = $Model; max_tokens = 8000
               system = @(@{ type = 'text'; text = $rules }, @{ type = 'text'; text = $Catalog; cache_control = @{ type = 'ephemeral' } })
               messages = @(@{ role = 'user'; content = $content }) } | ConvertTo-Json -Depth 10 -Compress
    $bytes = [Text.Encoding]::UTF8.GetBytes($body)
    $req = [Net.HttpWebRequest]::Create("$Api/v1/messages")
    $req.Method = 'POST'; $req.ContentType = 'application/json'
    $req.Headers.Add('x-api-key', (Get-ClaudePlain $Key))
    $req.Headers.Add('anthropic-version', '2023-06-01')
    $req.Timeout = 300000; $req.ReadWriteTimeout = 300000
    $req.ContentLength = $bytes.Length
    $rs = $req.GetRequestStream(); $rs.Write($bytes, 0, $bytes.Length); $rs.Close()
    $resp = $req.GetResponse()
    try { $sr = New-Object IO.StreamReader($resp.GetResponseStream(), [Text.Encoding]::UTF8); $json = $sr.ReadToEnd() } finally { $resp.Close() }
    $r = ConvertFrom-Json $json
    $text = (@($r.content | Where-Object { $_.type -eq 'text' } | ForEach-Object { [string]$_.text }) -join "`n").Trim()
    $pick = { param($name) if ($text -match "(?m)^\s*$name\s*:\s*\[?([^\]\r\n]+)") { $v = $Matches[1].Trim(' ', '.', ',', ']'); if ($v -notmatch '^нет$') { $v } } }
    @{ Id = (& $pick 'ЗАДАЧА'); Alt = (& $pick 'ПОХОЖЕ')
       Diff = $(if ($text -match '(?m)^\s*ОТЛИЧИЯ\s*:\s*(.+)$' -and $Matches[1].Trim() -notmatch '^нет\.?$') { $Matches[1].Trim() } else { '' })
       Text = $text; In = [int]$r.usage.input_tokens + [int]$r.usage.cache_creation_input_tokens
       Cached = [int]$r.usage.cache_read_input_tokens; Out = [int]$r.usage.output_tokens }
}

# Один ответ Claude потоком: текст печатается по мере прихода. Esc — остановить ответ.
# Возвращает @{ Text; In; Out; Cached; Stop } или бросает исключение.
# В истории у вопроса со скриншотами есть images; в запрос идут только 8 последних скриншотов
# (каждый оплачивается заново с каждым вопросом, и у запроса есть предел размера).
function Invoke-ClaudeStream([string]$Api, [Security.SecureString]$Key, [string]$Model, [object[]]$History, [int]$MaxTokens = 16000, [int]$MaxImages = 8) {
    $total = 0; foreach ($m in $History) { if ($m.images) { $total += @($m.images).Count } }
    $skip = [Math]::Max(0, $total - $MaxImages)
    # Последнее сообщение помечаем для кэша: в длинной переписке старое не оплачивается заново по полной цене
    $msgs = @()
    for ($i = 0; $i -lt $History.Count; $i++) {
        $m = $History[$i]
        $blocks = @(); $gone = 0
        if ($m.images) {
            foreach ($im in @($m.images)) {
                if ($skip -gt 0) { $skip--; $gone++; continue }
                $blocks += , @{ type = 'image'; source = @{ type = 'base64'; media_type = $im.Type; data = $im.Data } }
            }
        }
        $text = [string]$m.content
        if ($gone) { $text = "[здесь были скриншоты ($gone), они уже не показываются]`n" + $text }
        $block = @{ type = 'text'; text = $text }
        if ($i -eq $History.Count - 1) { $block.cache_control = @{ type = 'ephemeral' } }
        $blocks += , $block
        $msgs += , @{ role = $m.role; content = $blocks }
    }
    $body = @{ model = $Model; max_tokens = $MaxTokens; stream = $true; system = $ClaudeChatSystem; messages = $msgs } |
        ConvertTo-Json -Depth 10 -Compress
    $bytes = [Text.Encoding]::UTF8.GetBytes($body)

    $req = [Net.HttpWebRequest]::Create("$Api/v1/messages")
    $req.Method = 'POST'; $req.ContentType = 'application/json'; $req.Accept = 'text/event-stream'
    $req.Headers.Add('x-api-key', (Get-ClaudePlain $Key))
    $req.Headers.Add('anthropic-version', '2023-06-01')
    $req.Timeout = 600000; $req.ReadWriteTimeout = 600000
    $req.ContentLength = $bytes.Length
    $rs = $req.GetRequestStream(); $rs.Write($bytes, 0, $bytes.Length); $rs.Close()

    $resp = $req.GetResponse()
    $sr = New-Object IO.StreamReader($resp.GetResponseStream(), [Text.Encoding]::UTF8)
    $sb = New-Object Text.StringBuilder
    $res = @{ Text = ''; In = 0; Out = 0; Cached = 0; Stop = '' }
    try {
        while ($null -ne ($line = $sr.ReadLine())) {
            try {
                if ([Console]::KeyAvailable -and [Console]::ReadKey($true).Key -eq 'Escape') { $res.Stop = 'esc'; $req.Abort(); break }
            } catch { }
            if (-not $line.StartsWith('data: ')) { continue }
            $ev = ConvertFrom-Json $line.Substring(6)
            switch ([string]$ev.type) {
                'message_start' {
                    $u = $ev.message.usage
                    $res.In = [int]$u.input_tokens + [int]$u.cache_creation_input_tokens
                    $res.Cached = [int]$u.cache_read_input_tokens
                }
                'content_block_delta' {
                    if ($ev.delta.type -eq 'text_delta') { Write-Host -NoNewline $ev.delta.text; [void]$sb.Append($ev.delta.text) }
                }
                'message_delta' { $res.Out = [int]$ev.usage.output_tokens; $res.Stop = [string]$ev.delta.stop_reason }
                'error' { throw "Ошибка во время ответа: $($ev.error.message)" }
            }
        }
    } finally {
        try { $sr.Close(); $resp.Close() } catch { }
    }
    Write-Host ''
    $res.Text = $sb.ToString()
    $res
}

function Start-ClaudeChat {
    param([string]$Api = 'https://api.anthropic.com', [string]$Model = '',
          [string]$Dir = (Join-Path $env:LOCALAPPDATA 'ClaudeChat'), [string]$Vault = $ClaudeChatVault,
          [string]$Guides = $ClaudeChatGuides)
    if ($ExecutionContext.SessionState.LanguageMode -ne 'FullLanguage') {
        Write-Host 'PowerShell на этом ПК ограничен политикой организации: чат здесь не запустится. Нужен администратор этого ПК.' -ForegroundColor Red
        return
    }
    $ErrorActionPreference = 'Stop'
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    # Прокси организации с входом по учётке Windows: отдаём ему вход текущего пользователя
    try { $px = [Net.WebRequest]::DefaultWebProxy; if ($px) { $px.Credentials = [Net.CredentialCache]::DefaultNetworkCredentials } } catch { }

    Write-Host ''
    Write-Host 'Чат с Claude (вариант К). Ничего не устанавливается.' -ForegroundColor White

    # Ключ: сохранённый на этом ПК, иначе спросить
    $key = $null; $ids = @()
    $saved = Read-ClaudeKey $Dir
    if ($saved) {
        try { $ids = Get-ClaudeModels $Api $saved; $key = $saved; Write-Host 'Ключ — сохранённый на этом ПК.' }
        catch {
            $code = Get-ClaudeStatus $_
            Write-Host (Get-ClaudeError $_ $Api) -ForegroundColor Red
            if ($code -ne 401) { return }   # нет связи, перегрузка, страна — ключ не виноват, не трогаю его
            Remove-Item -LiteralPath (Join-Path $Dir 'key.dat') -Force -ErrorAction SilentlyContinue
            Write-Host 'Сохранённый ключ стёр. Впиши новый.' -ForegroundColor Yellow
        }
    }
    # Ключ на сайте под паролем владельца
    if (-not $key -and $Vault) {
        Write-Host 'Впиши пароль от ключа (символы видны звёздочками). Нет пароля — просто Enter, и вставишь сам ключ.'
        for ($try = 1; $try -le 3 -and -not $key; $try++) {
            $pw = Read-Host -AsSecureString 'Пароль'
            if ($pw.Length -eq 0) { break }
            Write-Host 'Проверяю пароль...' -ForegroundColor DarkGray
            try { $v = Unprotect-ClaudeVault $Vault $pw }
            catch { Write-Host 'Ключ на сайте здесь не расшифровать (слишком старая Windows?). Вставь сам ключ.' -ForegroundColor Yellow; break }
            if (-not $v) { Write-Host 'Пароль не подошёл.' -ForegroundColor Yellow; continue }
            try { $ids = Get-ClaudeModels $Api $v; $key = $v }
            catch {
                Write-Host (Get-ClaudeError $_ $Api) -ForegroundColor Red
                if ((Get-ClaudeStatus $_) -ne 401) { return }
                Write-Host 'Пароль верный, но ключ на сайте уже не действует: выложи новый (publish.ps1 -Chat -Key) или вставь ключ сам.' -ForegroundColor Yellow
                break
            }
        }
        if ($key) {
            Save-ClaudeKey $Dir $key
            Write-Host 'Пароль подошёл. Ключ сохранён на этом ПК зашифрованным: пароль больше не спросит. Стереть: /forget' -ForegroundColor Cyan
        }
    }
    if (-not $key) {
        Write-Host 'Вставь API-ключ (sk-ant-...): правая кнопка мыши или Ctrl+V, потом Enter. Символы видны звёздочками.'
        for ($try = 1; $try -le 3 -and -not $key; $try++) {
            $s = Read-Host -AsSecureString 'API-ключ'
            $plain = (Get-ClaudePlain $s).Trim()
            if (-not $plain) { Write-Host 'Ключ пустой — выхожу.' -ForegroundColor Yellow; return }
            if ($plain -notmatch '^sk-ant-[A-Za-z0-9_-]{20,}$') {
                Write-Host "Это не похоже на ключ ($($plain.Length) символов): он начинается с sk-ant- и идёт без пробелов." -ForegroundColor Yellow
                continue
            }
            $s = ConvertTo-SecureString $plain -AsPlainText -Force; $plain = $null
            try { $ids = Get-ClaudeModels $Api $s; $key = $s }
            catch {
                Write-Host (Get-ClaudeError $_ $Api) -ForegroundColor Red
                if ((Get-ClaudeStatus $_) -ne 401) { return }
            }
        }
        if (-not $key) { Write-Host 'Ключ так и не принят. Запусти строку ещё раз.' -ForegroundColor Yellow; return }
        Save-ClaudeKey $Dir $key
        Write-Host 'Ключ сохранён на этом ПК зашифрованным (прочтёт только этот пользователь Windows). Стереть: /forget' -ForegroundColor Cyan
    }

    $model = Select-ClaudeModel $ids $Model
    if (-not $model) { Write-Host 'Ключ принят, но моделей для него нет.' -ForegroundColor Red; return }

    # Прошлый разговор: продолжить или начать новый
    $history = New-Object Collections.ArrayList
    $prev = Read-ClaudeChat $Dir
    if ($prev) {
        $q = [string](@($prev.Messages | Where-Object { $_.role -eq 'user' }) | Select-Object -Last 1).content
        $q = ($q -replace '\s+', ' ').Trim(); if ($q.Length -gt 70) { $q = $q.Substring(0, 70) + '...' }
        Write-Host ''
        Write-Host "Есть прошлый разговор ($($prev.Saved), сообщений: $($prev.Messages.Count)). Последний вопрос: $q" -ForegroundColor Cyan
        $a = Read-Host 'Продолжить его? Enter — да, н — начать новый'
        if ($a -and $a.Trim() -match '^(н|n|нет|no)$') {
            Save-ClaudeChat $Dir $model @()
            Write-Host 'Прошлый разговор стёрт, начинаем новый.' -ForegroundColor Cyan
        } else {
            foreach ($m in $prev.Messages) { [void]$history.Add($m) }
            if (-not $Model -and $prev.Model -and ($ids -contains $prev.Model)) { $model = $prev.Model }
            Write-Host 'Продолжаем: Claude помнит прошлую переписку.' -ForegroundColor Cyan
        }
    }

    Write-Host ''
    Write-Host "Модель: $model" -ForegroundColor Green
    Write-Host 'Пиши вопрос и жми Enter. Длинный текст просто вставь целиком (правая кнопка мыши или Ctrl+V).' -ForegroundColor Green
    Write-Host 'Команды: /code — скопировать код из ответа, /copy — весь ответ, /new — новый разговор,' -ForegroundColor Green
    Write-Host '         /model sonnet|opus|haiku — сменить модель, /exit — выйти,' -ForegroundColor Green
    Write-Host '         /forget — стереть с ПК ключ и переписку. Esc — остановить ответ.' -ForegroundColor Green
    Write-Host 'Скриншот: Win+Shift+S, выдели область, потом здесь /скрин (или /img) и Enter. Можно сразу с вопросом:' -ForegroundColor Green
    Write-Host '         /скрин что здесь не так?' -ForegroundColor Green
    Write-Host 'Виртуалка без общего буфера: /экран 5 — через 5 с снимет окно, которое впереди (переключись в виртуалку);' -ForegroundColor Green
    Write-Host '         /печать 5 — через 5 с наберёт код из ответа в окно впереди (лучше Блокнот в виртуалке).' -ForegroundColor Green
    Write-Host '         Стоп — Ctrl два раза (или щелчок мышью); продолжить с того же места — /печать дальше.' -ForegroundColor Green
    Write-Host 'Задача 1С: /задача и сразу вставь условие (или сначала /скрин условия) — найду её в справочниках' -ForegroundColor Green
    Write-Host '         и решу так, как у автора. Знаешь номер — /задача 11 ОУ (или /задача доп ОУ1).' -ForegroundColor Green
    Write-Host 'Окно «замерло» и в заголовке «Выделить»? Это щелчок мышью в окне: нажми Esc.' -ForegroundColor DarkGray

    $last = ''; $tIn = 0; $tOut = 0
    $pending = New-Object Collections.ArrayList      # скриншоты, которые уйдут со следующим вопросом
    $typeText = ''; $typeAt = 0                      # что набирает /печать и сколько уже набрано (для «/печать дальше»)
    $catalog = $null; $catalogText = ''              # каталог задач для /задача (скачивается при первой команде)
    $taskCond = ''; $taskImages = @()                # условие последней /задача: для выбора «/задача Б01-ОУ» без повторной вставки
    for ($i = $history.Count - 1; $i -ge 0; $i--) { if ($history[$i].role -eq 'assistant') { $last = $history[$i].content; break } }
    while ($true) {
        Write-Host ''
        $line = Read-ClaudeLine 'Ты'
        if ($null -eq $line) { break }
        $t = $line.Trim()
        if (-not $t) { continue }

        if ($t -match '^/(exit|quit|q|выход)$') { break }
        if ($t -eq '/forget') {
            $history.Clear(); $key = $null
            Remove-Item -LiteralPath $Dir -Recurse -Force -ErrorAction SilentlyContinue
            if (Test-Path -LiteralPath $Dir) { Write-Host "Не всё стёрлось: удали папку $Dir вручную." -ForegroundColor Red }
            else { Write-Host 'Стёрто с этого ПК: ключ и переписка. Окно можно закрыть.' -ForegroundColor Green }
            return
        }
        if ($t -eq '/new') {
            $history.Clear(); $pending.Clear(); $last = ''; Save-ClaudeChat $Dir $model $history
            Write-Host 'Начали заново: Claude больше не помнит прошлую переписку.' -ForegroundColor Cyan; continue
        }
        if ($t -eq '/copy') {
            if ($last) { Set-Clipboard -Value $last; Write-Host 'Ответ скопирован: вставляй Ctrl+V.' -ForegroundColor Cyan } else { Write-Host 'Ответа ещё нет.' -ForegroundColor Yellow }
            continue
        }
        if ($t -eq '/code') {
            $blocks = [regex]::Matches($last, '(?s)```[^\r\n]*\r?\n(.*?)```')
            if ($blocks.Count) {
                Set-Clipboard -Value (($blocks | ForEach-Object { $_.Groups[1].Value.TrimEnd() }) -join "`r`n`r`n")
                Write-Host "Код скопирован (блоков: $($blocks.Count)): вставляй Ctrl+V." -ForegroundColor Cyan
            } else { Write-Host 'В последнем ответе нет блока кода.' -ForegroundColor Yellow }
            continue
        }
        if ($t -match '^/model\s*(.*)$') {
            $w = $Matches[1].Trim()
            if ($w) {
                $m = Select-ClaudeModel $ids $w
                if ($m) { $model = $m; Save-ClaudeChat $Dir $model $history; Write-Host "Модель: $model" -ForegroundColor Cyan }
                else { Write-Host "Нет такой модели: $w" -ForegroundColor Yellow }
            } else { Write-Host "Сейчас: $model. Есть: $(($ids | Select-Object -First 8) -join ', ')" -ForegroundColor Cyan }
            continue
        }
        # Набрать код из последнего ответа в другое окно (виртуалку), как с клавиатуры
        if ($t -match '^[/.](печать|type)(\s+(дальше|next))?(\s+(\d{1,2}))?(\s+(медленно|быстро|slow|fast))?$') {
            $more = [bool]$Matches[3]
            $sec = if ($Matches[5]) { [int]$Matches[5] } else { 5 }
            $delay = switch -regex ([string]$Matches[7]) { '^(медленно|slow)$' { 5 } '^(быстро|fast)$' { 0 } default { 2 } }
            try { Initialize-ClaudeNative } catch { Write-Host "Набор здесь не работает: $($_.Exception.Message)" -ForegroundColor Red; continue }
            if ($more) {
                if (-not $typeText -or $typeAt -ge $typeText.Length) { Write-Host 'Продолжать нечего: остановленного набора нет. Набрать заново — /печать 5' -ForegroundColor Yellow; continue }
                Write-Host "Продолжу с места, где встал: осталось символов $($typeText.Length - $typeAt). Курсор в окне должен стоять там же." -ForegroundColor Cyan
            } else {
                $blocks = [regex]::Matches($last, '(?s)```[^\r\n]*\r?\n(.*?)```')
                $text = if ($blocks.Count) { ($blocks | ForEach-Object { $_.Groups[1].Value.TrimEnd() }) -join "`n`n" } else { $last.Trim() }
                if (-not $text) { Write-Host 'Ответа ещё нет: набирать нечего.' -ForegroundColor Yellow; continue }
                $typeText = [ClaudeWin]::Prepare(($text -replace "`r`n", "`n")); $typeAt = 0
                $what = if ($blocks.Count) { "код ($($blocks.Count) блок.)" } else { 'весь ответ' }
                Write-Host "Наберу $what, символов: $($typeText.Length). Лучше в Блокнот." -ForegroundColor Cyan
            }
            Write-Host 'Стоп — Ctrl два раза (или щелчок мышью). Пока набираю, остальные клавиши не работают.' -ForegroundColor Cyan
            Wait-ClaudeCountdown $sec 'начну набирать'
            $sw = [Diagnostics.Stopwatch]::StartNew()
            $n = [ClaudeWin]::TypeText($typeText.Substring($typeAt), $delay)
            $sw.Stop(); try { [Console]::Beep(880, 200) } catch { }
            $typeAt += $n
            $why = switch ([ClaudeWin]::Stop) { 'ctrl' { 'Ctrl два раза' } 'click' { 'щелчок мышью' } 'window' { 'впереди оказалось другое окно' } default { '' } }
            if ($why) {
                Write-Host "Остановил: $why. Набрано $typeAt из $($typeText.Length) символов." -ForegroundColor Yellow
                $row = ($typeText.Substring(0, $typeAt) -split "`n")[-1]
                if ($row.Length -gt 60) { $row = '...' + $row.Substring($row.Length - 60) }
                if ($row.Trim()) { Write-Host "Встал после: $row" -ForegroundColor Yellow } else { Write-Host 'Встал в начале строки.' -ForegroundColor Yellow }
                Write-Host 'Продолжить: курсор — туда, где встал, потом /печать дальше' -ForegroundColor Yellow
            } else {
                Write-Host ("Набрано {0} символов за {1:N0} с." -f $n, $sw.Elapsed.TotalSeconds) -ForegroundColor Green
                Write-Host 'Потерялись буквы — /печать 5 медленно. Вместо букв цифры или стрелки — включи NumLock в том окне.' -ForegroundColor DarkGray
            }
            if (-not [ClaudeWin]::Watching) { Write-Host 'Ctrl два раза и щелчок здесь не сработали бы (Windows не дала перехват): стоп — только переход в другое окно.' -ForegroundColor DarkGray }
            continue
        }
        # Задача 1С: узнать её по условию в каталоге справочников, скачать решение автора и решать строго по нему
        if ($t -match '(?s)^[/.](задача|task)(\s+(.*))?$') {
            $arg = ([string]$Matches[3]).Trim()
            if (-not $catalog) {
                Write-Host 'Скачиваю каталог задач...' -ForegroundColor DarkGray
                try { $catalogText = Get-ClaudeGuideText $Guides 'Каталог условий.md'; $catalog = @(Read-ClaudeCatalog $catalogText) } catch { $catalog = $null }
                if (-not $catalog) { Write-Host "Каталог задач не скачался ($Guides). Проверь интернет и повтори." -ForegroundColor Red; $catalog = $null; continue }
            }
            $id = ConvertTo-ClaudeTaskId $arg
            $diff = ''
            if (-not $id) {
                if (-not $arg -and -not $pending.Count) {
                    $arg = Read-ClaudeLine 'Вставь условие задачи (Enter — отмена)'
                    $arg = ([string]$arg).Trim()
                    if (-not $arg) { continue }
                }
                $taskCond = $arg; $taskImages = @($pending.ToArray()); $pending.Clear()
                Write-Host 'Ищу эту задачу в справочниках...' -ForegroundColor DarkGray
                try { $f = Find-ClaudeTask $Api $key $model $catalogText $taskCond $taskImages }
                catch {
                    Write-Host (Get-ClaudeError $_ $Api) -ForegroundColor Red
                    foreach ($im in $taskImages) { [void]$pending.Add($im) }
                    continue
                }
                $tIn += $f.In + $f.Cached; $tOut += $f.Out
                Write-Host ("[поиск: вход {0} (из кэша {1}), ответ {2}]" -f ($f.In + $f.Cached), $f.Cached, $f.Out) -ForegroundColor DarkGray
                # Код из ответа — как в каталоге; если Claude написал его иначе («Б 11 ОУ»), приводим к виду каталога
                $fid = if (@($catalog | Where-Object { $_.Id -eq $f.Id }).Count) { $f.Id } elseif ($f.Id) { ConvertTo-ClaudeTaskId $f.Id }
                $aid = if (@($catalog | Where-Object { $_.Id -eq $f.Alt }).Count) { $f.Alt } elseif ($f.Alt) { ConvertTo-ClaudeTaskId $f.Alt }
                $found = @($catalog | Where-Object { $fid -and $_.Id -eq $fid })
                $alt = @($catalog | Where-Object { $aid -and $_.Id -eq $aid -and $_.Id -ne $fid })
                if (-not $found.Count -or $alt.Count) {
                    # решать пока нечего: скриншоты условия — обратно к следующему вопросу или к «/задача код»
                    foreach ($im in $taskImages) { [void]$pending.Add($im) }; $taskImages = @()
                }
                if (-not $f.Id) {
                    Write-Host 'Такой задачи в справочниках нет — решать её «как у автора» не по чему.' -ForegroundColor Yellow
                    Write-Host 'Знаешь, какая это задача, — /задача 11 ОУ. Решить без справочника — попроси обычным вопросом.' -ForegroundColor Yellow
                    continue
                }
                if (-not $found.Count) { Write-Host "Не понял ответ поиска: $($f.Text)" -ForegroundColor Yellow; continue }
                if ($alt.Count) {
                    Write-Host 'Похоже на две задачи — какую взять?' -ForegroundColor Yellow
                    foreach ($c in @($found[0], $alt[0])) { Write-Host "  /задача $($c.Id)   $($c.Title)" -ForegroundColor Yellow }
                    if ($f.Diff) { Write-Host "Отличия от первой: $($f.Diff)" -ForegroundColor DarkGray }
                    Write-Host 'Условие вставлять заново не нужно.' -ForegroundColor DarkGray
                    continue
                }
                $task = $found[0]; $diff = $f.Diff
            } else {
                $task = @($catalog | Where-Object { $_.Id -eq $id })[0]
                if (-not $task) { Write-Host "Нет такой задачи: $arg. Коды — как Б11-ОУ, Б03-УФ, Доп-БУ1." -ForegroundColor Yellow; continue }
                if ($pending.Count) { $taskImages = @($pending.ToArray()); $pending.Clear() }
                if ($taskCond -or $taskImages.Count) { Write-Host 'Условие — из прошлой /задача.' -ForegroundColor DarkGray }
            }
            try { $part = Get-ClaudeGuidePart (Get-ClaudeGuideText $Guides $task.File) $task.Section }
            catch { Write-Host "Справочник «$($task.File)» не скачался: $($_.Exception.Message)" -ForegroundColor Red; continue }
            if (-not $part) { Write-Host "В справочнике «$($task.File)» не нашёл раздел задачи." -ForegroundColor Red; continue }
            Write-Host "Задача: $($task.Title)" -ForegroundColor Cyan
            if ($diff) { Write-Host "Отличия от справочника: $diff" -ForegroundColor Cyan }
            Write-Host "Решение автора скачано ($($part.Length) символов), решаю по нему." -ForegroundColor DarkGray
            $cond = if ($taskCond) { "Условие с экзамена:`n$taskCond" } elseif ($taskImages.Count) { 'Условие с экзамена — на скриншоте.' }
                    else { 'Условие с экзамена не дали: расскажи решение этой задачи из справочника.' }
            $t = "Справочник по задаче «$($task.Title)» — решение автора. Решай строго по нему.`n" +
                 "<<<справочник`n$part`nсправочник>>>`n`n$cond`n" +
                 $(if ($diff) { "Чем условие отличается от справочника (первая проверка): $diff`n" } else { '' }) +
                 'Реши эту задачу по справочнику, в формате из инструкции.'
            foreach ($im in $taskImages) { [void]$pending.Add($im) }
            $taskCond = ''; $taskImages = @()
        }
        # Снимок окна через N секунд (окно виртуалки на этом экране); можно сразу с вопросом
        $img = $null
        if ($t -match '(?s)^[/.](экран|shot)(\s+(\d{1,2}))?(\s+(.*))?$') {
            $q = [string]$Matches[5]
            $sec = if ($Matches[3]) { [int]$Matches[3] } else { 5 }
            try { Initialize-ClaudeNative } catch { Write-Host "Снимок здесь не работает: $($_.Exception.Message)" -ForegroundColor Red; continue }
            Wait-ClaudeCountdown $sec 'сниму это окно'
            try { $img = Get-ClaudeScreenImage } catch { Write-Host "Снимок не вышел: $($_.Exception.Message)" -ForegroundColor Red; continue }
            try { [Console]::Beep(880, 200) } catch { }
        }
        # Скриншот из буфера обмена. «.скрин» — так выходит, если набрать /скрин в русской раскладке
        elseif ($t -match '(?s)^[/.](скрин|скриншот|img)(\s+(.*))?$') {
            $q = [string]$Matches[3]
            Write-Host 'Беру картинку из буфера обмена...' -ForegroundColor DarkGray
            $img = Get-ClaudeClipImage
            if (-not $img) {
                Write-Host 'В буфере обмена нет картинки. Сделай снимок: Win+Shift+S, выдели область — и снова /скрин.' -ForegroundColor Yellow
                continue
            }
        }
        if ($img) {
            [void]$pending.Add($img)
            Write-Host ("Скриншот прикреплён ({0}x{1}). Скриншотов к вопросу: {2}." -f $img.W, $img.H, $pending.Count) -ForegroundColor Cyan
            if (-not $q.Trim()) {
                Write-Host 'Теперь напиши вопрос: скриншот уйдёт вместе с ним. Ещё снимок — Win+Shift+S и снова /скрин.' -ForegroundColor Cyan
                continue
            }
            $t = $q.Trim()
        }
        if ($t -match '^/') { Write-Host 'Команды: /задача /скрин /экран /печать /code /copy /new /model /exit /forget' -ForegroundColor Yellow; continue }

        if ($t -eq '<<') {
            $parts = New-Object Collections.Generic.List[string]
            while ($true) { $l = Read-Host '..'; if ($null -eq $l -or $l.Trim() -eq '>>') { break }; $parts.Add($l) }
            $t = ($parts -join "`n").Trim()
            if (-not $t) { continue }
        }

        $msg = @{ role = 'user'; content = $t }
        if ($pending.Count) { $msg.images = @($pending.ToArray()); $pending.Clear() }
        $taskCond = ''; $taskImages = @()       # условие прошлой /задача после любого вопроса больше не подставляется
        [void]$history.Add($msg)
        Write-Host ''
        Write-Host 'Claude: ' -ForegroundColor Magenta -NoNewline
        try {
            $r = Invoke-ClaudeStream $Api $key $model $history.ToArray()
            if ($r.Stop -eq 'esc') { Write-Host '(ответ остановлен)' -ForegroundColor Yellow }
            if ($r.Stop -eq 'max_tokens') { Write-Host '(ответ упёрся в предел длины — напиши «продолжи»)' -ForegroundColor Yellow }
            if ($r.Text) {
                [void]$history.Add(@{ role = 'assistant'; content = $r.Text }); $last = $r.Text
                Save-ClaudeChat $Dir $model $history
            } else {
                $history.RemoveAt($history.Count - 1)
                if ($msg.images) { foreach ($im in $msg.images) { [void]$pending.Add($im) } }
            }
            $tIn += $r.In + $r.Cached; $tOut += $r.Out
            Write-Host ("[токены: вход {0} (из кэша {1}), ответ {2}; за окно всего {3} / {4}]" -f ($r.In + $r.Cached), $r.Cached, $r.Out, $tIn, $tOut) -ForegroundColor DarkGray
        } catch {
            $history.RemoveAt($history.Count - 1)
            Write-Host ''
            Write-Host (Get-ClaudeError $_ $Api) -ForegroundColor Red
            if ($msg.images) {
                foreach ($im in $msg.images) { [void]$pending.Add($im) }
                Write-Host 'Скриншоты остались прикреплены: повтори вопрос.' -ForegroundColor Yellow
            }
        }
    }
    Write-Host 'Чат закрыт. Ключ и переписка остались на этом ПК: в следующий раз — только строка. Стереть: /forget' -ForegroundColor Green
}

Start-ClaudeChat
