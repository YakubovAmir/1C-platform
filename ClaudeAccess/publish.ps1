# Запускать на СВОЁМ компьютере, не на тестовом ПК. На тестовом ПК вписывается только строка из README.
#
# Кладёт скрипт, который скачивает строка "irm ... | iex", в публичный репозиторий YakubovAmir/t
# (там только эти файлы); GitHub Pages раздаёт их по ссылкам:
#   вариант А (Tailscale):                  https://yakubovamir.github.io/t/    -> index.html
#   вариант Б (туннель через офисный сервер): https://yakubovamir.github.io/t/b/  -> b/index.html
#   вариант В (Б без прав администратора):    https://yakubovamir.github.io/t/c/  -> c/index.html (из setup-c.ps1)
#   вариант К (чат с Claude в PowerShell):    https://yakubovamir.github.io/t/k/  -> k/index.html (из chat.ps1, без секретов)
# Исходники лежат здесь.
#   .\publish.ps1               А: создать свежий одноразовый ключ Tailscale, выложить скрипт, дождаться ссылки
#   .\publish.ps1 -Tunnel       Б и В: создать свежий ключ туннеля, разрешить его на сервере-посреднике, выложить оба скрипта
#   .\publish.ps1 -Off          выключить ссылки А, Б, В (заглушки), отозвать ключи Tailscale и ключ туннеля
#   .\publish.ps1 -Chat         К: выложить чат chat.ps1 (открытых ключей в нём нет; -Off его не трогает)
#   .\publish.ps1 -Chat -Key    К с ключом под паролем: спросить API-ключ и пароль (скрыто), зашифровать, выложить;
#                               на другом ПК тогда спрашивается пароль. Потом и простой -Chat выкладывает тот же ключ.
#   .\publish.ps1 -Chat -NoKey  К без ключа: убрать ключ с сайта (на ПК снова вставляют сам ключ)
#   .\publish.ps1 -SaveOAuth    один раз: сохранить OAuth client Tailscale (ID и секрет вводятся скрыто)
#   .\publish.ps1 -ForgetOAuth  удалить сохранённый OAuth client с этого компьютера
#   .\publish.ps1 -AskKey       А без OAuth: вставить готовый ключ (tskey-auth-...)
param(
    [switch]$Off,
    [switch]$Tunnel,
    [switch]$SaveOAuth,
    [switch]$ForgetOAuth,
    [switch]$AskKey,
    [switch]$NoWait,
    [switch]$Chat,
    [Alias('Key')][switch]$ChatKey,        # не $Key: это имя уже занято ключом Tailscale ниже
    [Alias('NoKey')][switch]$NoChatKey,
    [string]$BaseUrl    = 'https://yakubovamir.github.io/t/',
    [string]$Repo       = 'https://github.com/YakubovAmir/t.git',
    [string]$Branch     = 'main',
    [string]$Tag        = 'tag:testpc',
    # Сервер-посредник для варианта Б: офисный WIN-DB. Снаружи он виден как 87.192.229.11:2222.
    [string]$RelayHost  = '87.192.229.11',
    [int]$RelayPort     = 2222,
    [string]$RelayKnown = '[87.192.229.11]:2222',          # под этим именем его ключ записан в known_hosts здесь
    [string[]]$RelayAdmin = @('sdq-server', 'sdq-server-out'), # как отсюда зайти на него администратором (офис / снаружи)
    [int]$TunnelPort    = 22201
)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
Set-Location -LiteralPath $PSScriptRoot

$Api       = 'https://api.tailscale.com/api/v2'
# Зашифровано Windows (DPAPI): расшифровать может только этот пользователь на этом компьютере.
$OAuthFile = Join-Path $env:LOCALAPPDATA 'ClaudeAccess\tailscale-oauth.xml'
# Ключ чата К, зашифрованный паролем (тот же текст, что лежит на сайте): чтобы простой -Chat его не терял.
$VaultFile = Join-Path $env:LOCALAPPDATA 'ClaudeAccess\chat-vault.txt'
$KeyNote   = 'ClaudeAccess testpc'
$UrlA      = $BaseUrl
$UrlB      = $BaseUrl.TrimEnd('/') + '/b/'
$UrlC      = $BaseUrl.TrimEnd('/') + '/c/'
$UrlK      = $BaseUrl.TrimEnd('/') + '/k/'
$RelayAk   = 'C:\Users\claudetunnel\.ssh\authorized_keys'
$Stub      = "Write-Host 'Ссылка выключена. Попроси у владельца новую.' -ForegroundColor Yellow`n"

function Invoke-Git {
    # Сообщения git в stderr (например "remote: ...") показываем, но не считаем ошибкой; ошибка = код выхода.
    $ErrorActionPreference = 'Continue'
    $out = & git @args 2>&1 | ForEach-Object {
        if ($_ -is [Management.Automation.ErrorRecord]) { Write-Host $_.ToString() } else { $_ }
    }
    if ($LASTEXITCODE -ne 0) { throw "git $($args[0]) не прошёл." }
    $out
}

function Invoke-Api([string]$Method, [string]$Path, $Headers, $Body, [string]$ContentType) {
    $p = @{ Method = $Method; Uri = "$Api/$Path"; TimeoutSec = 30 }
    if ($Headers)     { $p.Headers = $Headers }
    if ($Body)        { $p.Body = $Body }
    if ($ContentType) { $p.ContentType = $ContentType }
    try { Invoke-RestMethod @p }
    catch {
        $why = $_.ErrorDetails.Message
        if (-not $why) { $why = $_.Exception.Message }
        throw "Tailscale API ($Method $Path): $why"
    }
}

function Get-ApiHeaders {
    $c = Import-Clixml -LiteralPath $OAuthFile
    $r = Invoke-Api POST 'oauth/token' -Body @{
        client_id = $c.UserName; client_secret = $c.GetNetworkCredential().Password; grant_type = 'client_credentials' }
    if (-not $r.access_token) { throw 'Tailscale не выдал токен.' }
    @{ Authorization = "Bearer $($r.access_token)" }
}

# Отзывает ключи Tailscale, которые создал этот скрипт и которые ещё не использованы.
# Устройства, уже вошедшие по ключу, это не трогает.
function Revoke-OldKeys($Headers) {
    $n = 0
    $list = Invoke-Api GET 'tailnet/-/keys?all=true' -Headers $Headers   # в списке только id
    foreach ($k in @($list.keys)) {
        if (-not $k.id) { continue }
        $d = Invoke-Api GET "tailnet/-/keys/$($k.id)" -Headers $Headers
        if ($d.description -eq $KeyNote -and -not $d.invalid) {
            Invoke-Api DELETE "tailnet/-/keys/$($k.id)" -Headers $Headers | Out-Null
            $n++
        }
    }
    $n
}

function New-AuthKey($Headers) {
    $body = @{
        capabilities  = @{ devices = @{ create = @{
            # ephemeral: после уборки (tailscale logout) устройство сразу исчезает из сети, имя testpc свободно
            reusable = $false; ephemeral = $true; preauthorized = $true; tags = @($Tag) } } }
        expirySeconds = 86400
        description   = $KeyNote
    } | ConvertTo-Json -Depth 6
    $r = Invoke-Api POST 'tailnet/-/keys' -Headers $Headers -Body $body -ContentType 'application/json'
    if ($r.key -notlike 'tskey-auth-*') { throw 'Tailscale не вернул ключ.' }
    $r
}

# Выполняет PowerShell на сервере-посреднике под администратором: сначала из офиса, потом снаружи.
function Invoke-Relay([string]$Script) {
    $b64 = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($Script))
    foreach ($h in $RelayAdmin) {
        $ErrorActionPreference = 'Continue'
        $out = & ssh -o ConnectTimeout=8 $h "powershell -NoProfile -NonInteractive -EncodedCommand $b64" 2>&1 | ForEach-Object { "$_" }
        $code = $LASTEXITCODE
        if ($code -eq 255) { continue }                     # не дошли до сервера: пробуем другой путь
        if ($code -ne 0) { throw "Сервер-посредник: $($out -join ' ')" }
        return $out
    }
    throw "Не достучался до сервера-посредника ($($RelayAdmin -join ', '))."
}

# Оставляет на посреднике для claudetunnel только этот ключ (пустая строка: ни одного ключа туннеля).
function Set-RelayKey([string]$Line) {
    $lineB64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($Line))
    Invoke-Relay @"
`$ak = '$RelayAk'
`$keep = @([IO.File]::ReadAllLines(`$ak) | Where-Object { `$_ -and `$_ -notlike '* claudeaccess-b-*' })
`$new = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String('$lineB64'))
if (`$new) { `$keep += `$new }
[IO.File]::WriteAllLines(`$ak, [string[]]`$keep)
"@ | Out-Null
}

# Кладёт файлы в репозиторий t одним коммитом, не трогая остальные и не переключая веток здесь.
function Publish-Files([hashtable]$Files, [string]$Message) {
    $tmp = Join-Path ([IO.Path]::GetTempPath()) ('claude-access-' + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $tmp | Out-Null
    try {
        $parentArgs = @()
        $remote = Invoke-Git ls-remote $Repo "refs/heads/$Branch"
        $env:GIT_INDEX_FILE = Join-Path $tmp 'index'
        if ($remote) {
            $parent = ($remote -split '\s+')[0]
            Invoke-Git fetch -q $Repo $Branch | Out-Null
            Invoke-Git read-tree $parent | Out-Null
            $parentArgs = @('-p', $parent)
        }
        $all = @{ '.nojekyll' = '' } + $Files
        $i = 0
        foreach ($path in $all.Keys) {
            $file = Join-Path $tmp "f$i"; $i++
            [IO.File]::WriteAllText($file, [string]$all[$path])         # UTF-8 без BOM: так irm его и прочтёт
            $h = Invoke-Git hash-object -w --no-filters -- $file           # байт в байт, без замены концов строк
            Invoke-Git update-index --add --cacheinfo "100644,$h,$path" | Out-Null
        }
        $tree   = Invoke-Git write-tree
        $commit = Invoke-Git commit-tree $tree @parentArgs -m $Message -m 'Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>'
        Invoke-Git push -q $Repo "${commit}:refs/heads/$Branch" | Out-Null
    } finally {
        Remove-Item Env:GIT_INDEX_FILE -ErrorAction SilentlyContinue
        Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# Ждёт, пока GitHub Pages начнёт отдавать ровно этот текст.
function Wait-Url([string]$Url, [string]$Text) {
    $want = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($Text))
    $deadline = (Get-Date).AddMinutes(5)
    while ((Get-Date) -lt $deadline) {
        try {
            $r = Invoke-WebRequest -Uri $Url -UseBasicParsing -Headers @{ 'Cache-Control' = 'no-cache' } -TimeoutSec 20
            if ([Convert]::ToBase64String($r.RawContentStream.ToArray()) -eq $want) { return $true }
        } catch { }
        Start-Sleep -Seconds 10
    }
    $false
}

# Новая выкладка = новая установка: у нового тестового ПК другой ключ SSH-сервера, старый забываем.
function Clear-TestPcHostKey { Remove-Item -LiteralPath (Join-Path $HOME '.ssh\known_hosts_testpc') -Force -ErrorAction SilentlyContinue }

# --- Разовые действия с OAuth client ---
if ($ForgetOAuth) {
    Remove-Item -LiteralPath $OAuthFile -Force -ErrorAction SilentlyContinue
    Write-Host 'OAuth client удалён с этого компьютера.' -ForegroundColor Green
    Write-Host 'Удали его и в панели Tailscale: Settings → Trust credentials → Revoke.'
    return
}
if ($SaveOAuth) {
    $id  = (Read-Host 'Client ID').Trim()
    $sec = Read-Host 'Client secret (tskey-client-...)' -AsSecureString
    $plain = (New-Object Management.Automation.PSCredential('x', $sec)).GetNetworkCredential().Password.Trim()
    if (-not $id) { throw 'Client ID пустой.' }
    if ($plain -notlike 'tskey-client-*') { throw 'Это не похоже на секрет OAuth client (он начинается с tskey-client-).' }
    $cred  = New-Object Management.Automation.PSCredential($id, (ConvertTo-SecureString $plain -AsPlainText -Force))
    $plain = $null
    New-Item -ItemType Directory -Force -Path (Split-Path $OAuthFile) | Out-Null
    $cred | Export-Clixml -LiteralPath $OAuthFile
    try {
        $h = Get-ApiHeaders
        Invoke-Api GET 'tailnet/-/keys' -Headers $h | Out-Null
    } catch {
        Remove-Item -LiteralPath $OAuthFile -Force -ErrorAction SilentlyContinue
        throw "Не сохранено, Tailscale не принял эти данные. $($_.Exception.Message)"
    }
    Write-Host 'Сохранено и проверено: Tailscale принял OAuth client.' -ForegroundColor Green
    return
}

$src = [IO.File]::ReadAllText((Join-Path $PSScriptRoot 'setup.ps1'))
$haveOAuth = Test-Path -LiteralPath $OAuthFile

# --- Выключить обе ссылки ---
if ($Off) {
    Publish-Files @{ 'index.html' = $Stub; 'b/index.html' = $Stub; 'c/index.html' = $Stub } 'Turn the access links off'
    if ($haveOAuth) {
        try { $n = Revoke-OldKeys (Get-ApiHeaders); Write-Host "Tailscale: отозвано неиспользованных ключей: $n" }
        catch { Write-Host "Ключи Tailscale не отозваны: $($_.Exception.Message)" -ForegroundColor Yellow }
    }
    try { Set-RelayKey ''; Write-Host 'Сервер-посредник: ключ туннеля убран.' }
    catch { Write-Host "Ключ туннеля на посреднике не убран: $($_.Exception.Message)" -ForegroundColor Yellow }
    if ($NoWait) { Write-Host 'Ссылки выключены. GitHub обновит их за 1-2 минуты.' -ForegroundColor Green; return }
    Write-Host 'Жду, пока GitHub обновит ссылки...'
    if ((Wait-Url $UrlA $Stub) -and (Wait-Url $UrlB $Stub) -and (Wait-Url $UrlC $Stub)) { Write-Host 'Готово: все ссылки выключены.' -ForegroundColor Green }
    else { Write-Host 'За 5 минут ссылки не обновились. Проверь на GitHub: YakubovAmir/t → Settings → Pages.' -ForegroundColor Yellow }
    return
}

# --- Вариант К: чат с Claude прямо в PowerShell. Открытых секретов в скрипте нет: API-ключ либо вписывают на ПК,
#     либо он лежит в скрипте зашифрованным паролем владельца (-Key) ---
if ($Chat) {
    $textK = [IO.File]::ReadAllText((Join-Path $PSScriptRoot 'chat.ps1'))
    if ($NoChatKey) {
        Remove-Item -LiteralPath $VaultFile -Force -ErrorAction SilentlyContinue
        Write-Host 'Ключ убираю: чат выложится без него.'
    }
    if ($ChatKey) {
        # Шифрование берём из самого chat.ps1, чтобы выложенное точно расшифровалось там
        $names = 'Get-ClaudePlain', 'Get-ClaudeWebError', 'Get-ClaudeStatus', 'Get-ClaudeError', 'Get-ClaudeModels',
                 'Get-ClaudeVaultKeys', 'Get-ClaudeVaultMac', 'Protect-ClaudeVault', 'Unprotect-ClaudeVault'
        $ast = [Management.Automation.Language.Parser]::ParseInput($textK, [ref]$null, [ref]$null)
        $defs = $ast.FindAll({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $names -contains $n.Name }, $true)
        foreach ($d in $defs) { . ([scriptblock]::Create($d.Extent.Text)) }
        if (@($defs).Count -ne $names.Count) { throw 'В chat.ps1 не нашлись функции шифрования.' }

        Write-Host 'Вставь API-ключ для чата (sk-ant-...): правая кнопка мыши или Ctrl+V, потом Enter. Видны звёздочки.'
        $plain = (Get-ClaudePlain (Read-Host -AsSecureString 'API-ключ')).Trim()
        if ($plain -notmatch '^sk-ant-[A-Za-z0-9_-]{20,}$') { throw 'Это не похоже на API-ключ: он начинается с sk-ant- и идёт без пробелов.' }
        $apiKey = ConvertTo-SecureString $plain -AsPlainText -Force; $plain = $null
        try { $null = Get-ClaudeModels 'https://api.anthropic.com' $apiKey }
        catch { throw "Ключ не прошёл проверку: $(Get-ClaudeError $_ 'https://api.anthropic.com')" }
        Write-Host 'Ключ рабочий. Теперь пароль: от 10 символов, лучше латиницей (на чужом ПК раскладка может быть другой),'
        Write-Host 'и не тот, что уже стоит где-то ещё: зашифрованный ключ лежит на публичном сайте.'
        $pw1 = Read-Host -AsSecureString 'Пароль'
        $pw2 = Read-Host -AsSecureString 'Пароль ещё раз'
        if ((Get-ClaudePlain $pw1) -cne (Get-ClaudePlain $pw2)) { throw 'Пароли не совпали. Запусти ещё раз.' }
        if ($pw1.Length -lt 10) { throw "Пароль короче 10 символов ($($pw1.Length)). Запусти ещё раз." }
        Write-Host 'Шифрую...' -ForegroundColor DarkGray
        $vault = Protect-ClaudeVault $apiKey $pw1
        $back = Unprotect-ClaudeVault $vault $pw2
        if (-not $back -or (Get-ClaudePlain $back) -cne (Get-ClaudePlain $apiKey)) { throw 'Проверка шифрования не прошла: ничего не выложено.' }
        $apiKey = $null; $back = $null; $pw1 = $null; $pw2 = $null
        New-Item -ItemType Directory -Force -Path (Split-Path $VaultFile) | Out-Null
        [IO.File]::WriteAllText($VaultFile, $vault)
        Write-Host 'Ключ зашифрован паролем.' -ForegroundColor Green
    }
    $vault = if (Test-Path -LiteralPath $VaultFile) { [IO.File]::ReadAllText($VaultFile).Trim() } else { '' }
    if ($vault) {
        if ($vault -notmatch '^v1:\d+(:[A-Za-z0-9+/=]+){4}$') { throw "Файл $VaultFile испорчен: выложи ключ заново (-Chat -Key)." }
        $line = "`$ClaudeChatVault = ''"
        if (([regex]::Matches($textK, [regex]::Escape($line))).Count -ne 1) { throw 'В chat.ps1 нет ровно одной строки $ClaudeChatVault = ''''.' }
        $textK = $textK.Replace($line, "`$ClaudeChatVault = '$vault'")
        Write-Host 'Чат выложится с ключом под паролем.'
    }
    Publish-Files @{ 'k/index.html' = $textK } 'Publish the Claude chat script (variant K)'
    if ($NoWait) { Write-Host 'Чат К выложен. GitHub обновит ссылку за 1-2 минуты.' -ForegroundColor Green; return }
    Write-Host 'Чат К выложен. Жду, пока GitHub обновит ссылку...'
    if (Wait-Url $UrlK $textK) {
        Write-Host 'Готово. На любом ПК в обычном PowerShell:' -ForegroundColor Green
        Write-Host "  irm $($UrlK.TrimEnd('/')) | iex" -ForegroundColor White
        Write-Host 'Ошибка «защищенный канал SSL/TLS» (чистая Windows 10) — тогда так:' -ForegroundColor Green
        Write-Host "  [Net.ServicePointManager]::SecurityProtocol=3072;irm $($UrlK.TrimEnd('/'))|iex" -ForegroundColor White
        if ($vault) { Write-Host 'На новом ПК чат спросит пароль вместо ключа.' -ForegroundColor Green }
    } else { Write-Host 'За 5 минут ссылка не обновилась. Проверь на GitHub: YakubovAmir/t → Settings → Pages.' -ForegroundColor Yellow }
    return
}

# --- Вариант Б: туннель через сервер-посредник ---
if ($Tunnel) {
    $hk = & ssh-keygen -F $RelayKnown 2>$null | Where-Object { $_ -and $_ -notmatch '^#' } |
        ForEach-Object { $p = $_ -split '\s+'; "$($p[1]) $($p[2])" } | Where-Object { $_ -like 'ssh-ed25519 *' } | Select-Object -First 1
    if (-not $hk) { throw "Нет ключа сервера $RelayKnown в known_hosts этого компьютера." }

    $stamp = Get-Date -Format 'yyyyMMdd-HHmm'
    $kdir = Join-Path ([IO.Path]::GetTempPath()) ('claude-tunnel-' + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $kdir | Out-Null
    try {
        $kfile = Join-Path $kdir 'k'
        & ssh-keygen -q -t ed25519 -N '""' -C "claudeaccess-b-$stamp" -f $kfile | Out-Null   # '""' = пустой пароль в PowerShell 5.1
        if ($LASTEXITCODE -ne 0 -or -not (Test-Path "$kfile.pub")) { throw 'ssh-keygen не создал ключ туннеля.' }
        $priv = [IO.File]::ReadAllText($kfile).Trim()
        $pub  = [IO.File]::ReadAllText("$kfile.pub").Trim()
    } finally { Remove-Item -LiteralPath $kdir -Recurse -Force -ErrorAction SilentlyContinue }

    # На посреднике этим ключом можно только держать туннель на одном порту: ни команд, ни других портов,
    # ни выхода в офисную сеть. Через сутки ключ перестаёт работать сам.
    $exp  = (Get-Date).ToUniversalTime().AddHours(24).ToString('yyyyMMddHHmm') + 'Z'
    $line = "restrict,port-forwarding,permitlisten=`"127.0.0.1:$TunnelPort`",permitopen=`"127.0.0.1:1`"," +
            "expiry-time=`"$exp`",command=`"cmd.exe /c exit`" $pub"
    Set-RelayKey $line
    Write-Host "Сервер-посредник: разрешён новый ключ туннеля (порт $TunnelPort, на сутки)."

    # Б (с администратором) и В (без него) — один и тот же туннель и ключ
    $fill = { param($s) $s.Replace('__RELAY_HOSTKEY__', $hk).Replace('__RELAY_HOST__', $RelayHost).Replace('__RELAY_PORT__', [string]$RelayPort).
        Replace('__TUNNEL_PORT__', [string]$TunnelPort).Replace('__TUNNEL_KEY__', $priv) }
    $text  = & $fill ($src.Replace('__MODE__', 'tunnel').Replace('__SELF_URL__', $UrlB))
    $textC = & $fill ([IO.File]::ReadAllText((Join-Path $PSScriptRoot 'setup-c.ps1')))
    $priv = $null
    $files = @{ 'b/index.html' = $text; 'c/index.html' = $textC }
    Publish-Files $files 'Publish access setup B and C with a fresh tunnel key'
    Clear-TestPcHostKey
    if ($NoWait) { Write-Host 'Скрипты Б и В выложены. GitHub обновит ссылки за 1-2 минуты.' -ForegroundColor Green; return }
    Write-Host 'Скрипты Б и В выложены. Жду, пока GitHub обновит ссылки...'
    if ((Wait-Url $UrlB $text) -and (Wait-Url $UrlC $textC)) {
        Write-Host 'Готово. На тестовом ПК можно вписывать:' -ForegroundColor Green
        Write-Host "  irm $($UrlB.TrimEnd('/')) | iex     (PowerShell от администратора)" -ForegroundColor White
        Write-Host "  irm $($UrlC.TrimEnd('/')) | iex     (без прав администратора)" -ForegroundColor White
        Write-Host 'Ошибка «защищенный канал SSL/TLS» (чистая Windows 10) — тогда так:' -ForegroundColor Green
        Write-Host "  [Net.ServicePointManager]::SecurityProtocol=3072;irm $($UrlB.TrimEnd('/'))|iex" -ForegroundColor White
        Write-Host "  [Net.ServicePointManager]::SecurityProtocol=3072;irm $($UrlC.TrimEnd('/'))|iex" -ForegroundColor White
    } else { Write-Host 'За 5 минут ссылки не обновились. Проверь на GitHub: YakubovAmir/t → Settings → Pages.' -ForegroundColor Yellow }
    return
}

# --- Вариант А: Tailscale ---
$keyId = $null
if ($AskKey -or -not $haveOAuth) {
    if (-not $AskKey) { Write-Host 'OAuth client не сохранён (.\publish.ps1 -SaveOAuth), поэтому ключ нужен готовый.' -ForegroundColor Yellow }
    $sec  = Read-Host 'Вставь auth key Tailscale (tskey-auth-...)' -AsSecureString
    $key  = (New-Object Management.Automation.PSCredential('x', $sec)).GetNetworkCredential().Password.Trim()
    if ($key -notmatch '^tskey-auth-[\w-]+$') { throw 'Это не похоже на auth key Tailscale (он начинается с tskey-auth-).' }
} else {
    $h = Get-ApiHeaders
    try { $n = Revoke-OldKeys $h; if ($n) { Write-Host "Отозвано старых неиспользованных ключей: $n" } }
    catch { Write-Host "Старые ключи не отозваны: $($_.Exception.Message)" -ForegroundColor Yellow }
    $created = New-AuthKey $h
    $key = $created.key; $keyId = $created.id; $created = $null
    Write-Host "Создан одноразовый ключ Tailscale (ephemeral) на 1 день с тегом $Tag."
}
$text = $src.Replace('__MODE__', 'tailscale').Replace('__TS_AUTHKEY__', $key).Replace('__SELF_URL__', $UrlA)
$key  = $null
Publish-Files @{ 'index.html' = $text } 'Publish access setup with a fresh auth key'
Clear-TestPcHostKey
if ($NoWait) { Write-Host 'Скрипт выложен. GitHub обновит ссылку за 1-2 минуты.' -ForegroundColor Green; return }

Write-Host 'Скрипт выложен. Жду, пока GitHub обновит ссылку...'
$ready = Wait-Url $UrlA $text
$text = $null

# GitHub ищет ключи в публичных репозиториях и может сообщить о нашем Tailscale, а тот его отзовёт.
if ($keyId) {
    try {
        $d = Invoke-Api GET "tailnet/-/keys/$keyId" -Headers (Get-ApiHeaders)
        if ($d.invalid) {
            Write-Host 'Ключ уже недействителен: похоже, GitHub нашёл его в публичном репозитории и Tailscale его отозвал. Скажи Claude.' -ForegroundColor Red
            return
        }
        Write-Host 'Ключ проверен: действует.'
    } catch { Write-Host "Не удалось проверить ключ: $($_.Exception.Message)" -ForegroundColor Yellow }
}

if (-not $ready) {
    Write-Host 'За 5 минут ссылка не обновилась. Проверь на GitHub: YakubovAmir/t → Settings → Pages.' -ForegroundColor Yellow
} else {
    Write-Host 'Готово. На тестовом ПК можно вписывать:' -ForegroundColor Green
    Write-Host "  irm $($UrlA.TrimEnd('/')) | iex" -ForegroundColor White
    Write-Host 'Ошибка «защищенный канал SSL/TLS» (чистая Windows 10) — тогда так:' -ForegroundColor Green
    Write-Host "  [Net.ServicePointManager]::SecurityProtocol=3072;irm $($UrlA.TrimEnd('/'))|iex" -ForegroundColor White
}
