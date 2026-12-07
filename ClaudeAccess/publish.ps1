# Запускать на СВОЁМ компьютере, не на тестовом ПК. На тестовом ПК вписывается только строка из README.
#
# Кладёт скрипт, который скачивает строка "irm ... | iex", в публичный репозиторий YakubovAmir/t
# (там только этот один файл); GitHub Pages раздаёт его по ссылке $Url. Исходники лежат здесь.
#   .\publish.ps1               создать свежий одноразовый ключ Tailscale, выложить скрипт, дождаться ссылки
#   .\publish.ps1 -Off          выключить ссылку (на её месте заглушка) и отозвать неиспользованные ключи
#   .\publish.ps1 -SaveOAuth    один раз: сохранить OAuth client Tailscale (ID и секрет вводятся скрыто)
#   .\publish.ps1 -ForgetOAuth  удалить сохранённый OAuth client с этого компьютера
#   .\publish.ps1 -AskKey       не создавать ключ, а вставить готовый (tskey-auth-...)
param(
    [switch]$Off,
    [switch]$SaveOAuth,
    [switch]$ForgetOAuth,
    [switch]$AskKey,
    [switch]$NoWait,
    [string]$Url    = 'https://yakubovamir.github.io/t/',
    [string]$Repo   = 'https://github.com/YakubovAmir/t.git',
    [string]$Branch = 'main',
    [string]$Tag    = 'tag:testpc'
)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
Set-Location -LiteralPath $PSScriptRoot

$Api       = 'https://api.tailscale.com/api/v2'
# Зашифровано Windows (DPAPI): расшифровать может только этот пользователь на этом компьютере.
$OAuthFile = Join-Path $env:LOCALAPPDATA 'ClaudeAccess\tailscale-oauth.xml'
$KeyNote   = 'ClaudeAccess testpc'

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

# Отзывает ключи, которые создал этот скрипт и которые ещё не использованы.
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

# --- Текст, который скачает тестовый ПК ---
$haveOAuth = Test-Path -LiteralPath $OAuthFile
$keyId = $null
if ($Off) {
    $text = "Write-Host 'Ссылка выключена. Попроси у владельца новую.' -ForegroundColor Yellow`n"
    $msg  = 'Turn the access link off'
} else {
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
    $src  = [IO.File]::ReadAllText((Join-Path $PSScriptRoot 'setup.ps1'))
    $text = $src.Replace('__TS_AUTHKEY__', $key).Replace('__SELF_URL__', $Url)
    $key  = $null
    $msg  = 'Publish access setup with a fresh auth key'
}

# --- Коммит в репозиторий t без переключения веток здесь: index.html и пустой .nojekyll ---
$tmp = Join-Path ([IO.Path]::GetTempPath()) ('claude-access-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $tmp | Out-Null
try {
    $indexFile = Join-Path $tmp 'index.html'
    $emptyFile = Join-Path $tmp 'empty'
    [IO.File]::WriteAllText($indexFile, $text)          # UTF-8 без BOM: так irm его и прочтёт
    [IO.File]::WriteAllText($emptyFile, '')
    $hIndex = Invoke-Git hash-object -w --no-filters -- $indexFile   # байт в байт, без замены концов строк
    $hEmpty = Invoke-Git hash-object -w --no-filters -- $emptyFile

    $env:GIT_INDEX_FILE = Join-Path $tmp 'index'
    try {
        Invoke-Git update-index --add --cacheinfo "100644,$hIndex,index.html" | Out-Null
        Invoke-Git update-index --add --cacheinfo "100644,$hEmpty,.nojekyll" | Out-Null
        $tree = Invoke-Git write-tree
    } finally { Remove-Item Env:GIT_INDEX_FILE }

    $parentArgs = @()
    $remote = Invoke-Git ls-remote $Repo "refs/heads/$Branch"
    if ($remote) {
        Invoke-Git fetch -q $Repo $Branch | Out-Null
        $parentArgs = @('-p', (($remote -split '\s+')[0]))
    }
    $commit = Invoke-Git commit-tree $tree @parentArgs -m $msg -m 'Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>'
    Invoke-Git push -q $Repo "${commit}:refs/heads/$Branch" | Out-Null
} finally {
    Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
}

if (-not $Off) {
    # Новый ключ = новая установка: у нового тестового ПК другой ключ SSH-сервера, старый забываем.
    Remove-Item -LiteralPath (Join-Path $HOME '.ssh\known_hosts_testpc') -Force -ErrorAction SilentlyContinue
}

if ($Off -and $haveOAuth) {
    try { $n = Revoke-OldKeys (Get-ApiHeaders); Write-Host "Отозвано неиспользованных ключей: $n" }
    catch { Write-Host "Ключи не отозваны: $($_.Exception.Message)" -ForegroundColor Yellow }
}

$what = if ($Off) { 'Ссылка выключена' } else { 'Скрипт выложен' }
if ($NoWait) { Write-Host "$what. GitHub обновит ссылку за 1-2 минуты." -ForegroundColor Green; return }

# Ждём, пока GitHub Pages начнёт отдавать ровно этот файл.
Write-Host "$what. Жду, пока GitHub обновит ссылку..."
$want = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($text))
$text = $null
$deadline = (Get-Date).AddMinutes(5)
$ready = $false
while ((Get-Date) -lt $deadline) {
    try {
        $r = Invoke-WebRequest -Uri $Url -UseBasicParsing -Headers @{ 'Cache-Control' = 'no-cache' } -TimeoutSec 20
        if ([Convert]::ToBase64String($r.RawContentStream.ToArray()) -eq $want) { $ready = $true; break }
    } catch { }
    Start-Sleep -Seconds 10
}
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
} elseif ($Off) {
    Write-Host 'Готово: ссылка выключена.' -ForegroundColor Green
} else {
    Write-Host 'Готово. На тестовом ПК можно вписывать:' -ForegroundColor Green
    Write-Host "  irm $Url | iex" -ForegroundColor White
}
