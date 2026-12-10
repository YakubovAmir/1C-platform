# ClaudeAccess, вариант В: временный доступ Claude к этому компьютеру БЕЗ прав администратора.
#
# Что делает:
#   - скачивает SSH от Microsoft (архив с GitHub, сумма сверяется) в папку пользователя, ничего не устанавливая;
#   - запускает его под этим пользователем, в фоне, без окон: войти можно только ключом Claude;
#   - этот компьютер сам держит туннель к серверу-посреднику владельца, Claude заходит через него.
#     Наружу на компьютере ничего не открывается.
# Работает, пока пользователь в Windows. Через 5 часов всё выключается и папка удаляется сама.
#
# Запуск (обычный PowerShell, админ не нужен):  irm https://yakubovamir.github.io/t/c | iex
# Выключить раньше:  выйти из Windows или перезагрузить компьютер
# Ещё 5 часов:       запустить ту же строку ещё раз (всё начнётся заново)

function Install-ClaudeAccessUser {
    $ErrorActionPreference = 'Stop'
    $ProgressPreference = 'SilentlyContinue'
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

    # Заполняет publish.ps1 -Tunnel
    $RelayHost    = '__RELAY_HOST__'
    $RelayPort    = '__RELAY_PORT__'
    $RelayHostKey = '__RELAY_HOSTKEY__'
    $TunnelPort   = '__TUNNEL_PORT__'
    $TunnelKey    = '__TUNNEL_KEY__'
    $RelayUser    = 'claudetunnel'

    $PubKey = 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOxCEnp0weH3FUkUatMbpg/DLlzDVMBNxC/XQf6UMNJE claude-testpc'
    $Hours  = 5
    $Dir    = Join-Path $env:LOCALAPPDATA 'ClaudeAccessUser'
    $Bin    = Join-Path $Dir 'bin'
    $PsExe  = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'

    # Архив OpenSSH от Microsoft: версия и контрольная сумма закреплены (как в вариантах А и Б)
    $SshRel  = 'https://github.com/PowerShell/Win32-OpenSSH/releases/download/10.4.0.0p1-Preview/'
    $SshArch = switch ($env:PROCESSOR_ARCHITECTURE) { 'ARM64' { 'ARM64' } 'x86' { 'Win32' } default { 'Win64' } }
    $SshZip  = @{
        Win64 = 'OpenSSH-Win64.zip', 'B67FF8BECD203502190EC42AC7787C24C2CD3325ED7700485FE7A1C83D2A7957'
        ARM64 = 'OpenSSH-ARM64.zip', 'D2B1928225479FEC9E0C938F527FDB5ED676446CCA1BBCC5AF84ACA1F272842E'
        Win32 = 'OpenSSH-Win32.zip', '4F7218EC8F1DF9217ED17FBFAF16057D7D40559A04EEAE710CE234FEABBD618B'
    }[$SshArch]

    # Останавливает прошлый запуск (если был) и удаляет папку
    function Stop-Previous {
        $pidFile = Join-Path $Dir 'keeper.pid'
        if (Test-Path $pidFile) {
            $k = 0; [void][int]::TryParse(([IO.File]::ReadAllText($pidFile)).Trim(), [ref]$k)
            if ($k) { Get-Process -Id $k -ErrorAction SilentlyContinue | Where-Object { $_.ProcessName -eq 'powershell' } | Stop-Process -Force -ErrorAction SilentlyContinue }
        }
        Get-Process -ErrorAction SilentlyContinue | Where-Object { $_.Path -and $_.Path.StartsWith("$Dir\", 'OrdinalIgnoreCase') } |
            Stop-Process -Force -ErrorAction SilentlyContinue
        if (Test-Path $Dir) {
            for ($i = 0; $i -lt 10; $i++) {
                try { Remove-Item $Dir -Recurse -Force; break } catch { Start-Sleep -Seconds 1 }
            }
            if (Test-Path $Dir) { throw "Не смог удалить старую папку $Dir." }
        }
    }

    # Этот процесс держит всё, пока не выйдет время: SSH, туннель (переподключает), не даёт ПК уснуть.
    # Потом всё останавливает и удаляет папку.
    $Keeper = @'
$ErrorActionPreference = 'Continue'
$Dir = 'DIR_'; $Deadline = [datetime]::FromFileTime(DEADLINE_)
$Log = "$Dir\keeper.log"
function L([string]$t) { Add-Content -LiteralPath $Log -Value "$(Get-Date -Format s)  $t" -Encoding UTF8 }
try {
    Add-Type -Namespace CA -Name Power -MemberDefinition '[DllImport("kernel32.dll")] public static extern uint SetThreadExecutionState(uint f);'
} catch { }
$relay = @([Net.Dns]::GetHostAddresses('RELAY_HOST_') | ForEach-Object { $_.ToString() })
$sshd = $null; $tun = $null; $up = $false; $since = Get-Date
L 'start'
while ((Get-Date) -lt $Deadline) {
    try { [void][CA.Power]::SetThreadExecutionState([uint32]'2147483649') } catch { }   # не засыпать, пока работаем
    if (-not $sshd -or $sshd.HasExited) {
        if ($sshd) { L "sshd exit $($sshd.ExitCode)" }
        $sshd = Start-Process -FilePath "$Dir\bin\sshd.exe" -ArgumentList '-f', "`"$Dir\sshd_config`"", '-E', "`"$Dir\sshd.log`"" -NoNewWindow -PassThru
        $null = $sshd.Handle
    }
    if (-not $tun -or $tun.HasExited) {
        if ($tun) {
            $why = (Get-Content -LiteralPath "$Dir\tunnel.log" -Tail 3 -ErrorAction SilentlyContinue) -join ' | '
            L "tunnel exit $($tun.ExitCode): $why"
            $up = $false; Start-Sleep -Seconds 15
        }
        L 'tunnel connect'
        $tun = Start-Process -FilePath "$Dir\bin\ssh.exe" -NoNewWindow -PassThru -ArgumentList @(
            '-F', 'none', '-N', '-T', '-p', 'RELAY_PORT_', '-i', "`"$Dir\tunnel_key`"", '-E', "`"$Dir\tunnel.log`"",
            '-o', 'LogLevel=VERBOSE', '-o', 'BatchMode=yes', '-o', 'IdentitiesOnly=yes', '-o', 'ExitOnForwardFailure=yes',
            '-o', 'ConnectTimeout=30', '-o', 'ServerAliveInterval=30', '-o', 'ServerAliveCountMax=3',
            '-o', 'StrictHostKeyChecking=yes', '-o', 'HostKeyAlias=relay', '-o', "`"UserKnownHostsFile=$Dir\relay_known_hosts`"",
            '-R', '127.0.0.1:TUNNEL_PORT_:127.0.0.1:LOCAL_PORT_', 'RELAY_USER_@RELAY_HOST_')
        $null = $tun.Handle; $since = Get-Date
    } elseif (-not $up) {
        # Туннель поднят: соединение с посредником установлено и ssh жив после входа (ошибка закрыла бы его сразу)
        $age = ((Get-Date) - $since).TotalSeconds
        $est = [Net.NetworkInformation.IPGlobalProperties]::GetIPGlobalProperties().GetActiveTcpConnections() |
            Where-Object { $_.State -eq 'Established' -and $_.RemoteEndPoint.Port -eq RELAY_PORT_ -and $relay -contains $_.RemoteEndPoint.Address.ToString() }
        if (($age -ge 8 -and $est) -or $age -ge 40) { $up = $true; L 'tunnel up' }
    }
    Start-Sleep -Seconds 3
}
L 'time is up, removing'
if (Test-Path "$Dir\cleanup-extra.ps1") { & "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy Bypass -File "$Dir\cleanup-extra.ps1" }
Get-Process -ErrorAction SilentlyContinue | Where-Object { $_.Path -and $_.Path.StartsWith("$Dir\", 'OrdinalIgnoreCase') } | Stop-Process -Force -ErrorAction SilentlyContinue
Start-Sleep -Seconds 2
Remove-Item -LiteralPath $Dir -Recurse -Force -ErrorAction SilentlyContinue
'@

    $started = $false
    try {
        if ([Environment]::Is64BitOperatingSystem -and -not [Environment]::Is64BitProcess) {
            throw 'Это PowerShell (x86). Открой обычный PowerShell (без «x86» в названии).'
        }
        if ($TunnelKey -notlike '-----BEGIN OPENSSH PRIVATE KEY-----*' -or $RelayHostKey -notlike 'ssh-*' -or
            $TunnelPort -notmatch '^\d+$' -or $RelayPort -notmatch '^\d+$') {
            throw 'Скрипт не заполнен: в нём нет данных туннеля.'
        }

        Write-Host ''
        Write-Host 'ClaudeAccess (без прав администратора): временный доступ для Claude' -ForegroundColor White
        Write-Host "Ничего не устанавливаю. Через $Hours часов всё выключится и удалится само." -ForegroundColor White

        if (Test-Path $Dir) { Write-Host 'Убираю прошлый запуск...' -ForegroundColor Yellow }
        Stop-Previous
        New-Item -ItemType Directory -Path $Bin -Force | Out-Null
        $started = $true

        Write-Host ''; Write-Host '==> SSH от Microsoft (6 МБ)' -ForegroundColor Cyan
        $zip = Join-Path $Dir $SshZip[0]
        try { Invoke-WebRequest -Uri ($SshRel + $SshZip[0]) -OutFile $zip -UseBasicParsing -TimeoutSec 300 }
        catch { throw "Не смог скачать SSH с GitHub: $($_.Exception.Message)" }
        if ((Get-FileHash -Path $zip -Algorithm SHA256).Hash -ne $SshZip[1]) { throw 'Скачанный файл не совпал с контрольной суммой: не запускаю его.' }
        $x = Join-Path $Dir 'x'
        Expand-Archive -Path $zip -DestinationPath $x -Force
        $src = Get-ChildItem $x -Recurse -Filter 'sshd.exe' | Select-Object -First 1
        if (-not $src) { throw 'В архиве Microsoft нет sshd.exe.' }
        Get-ChildItem $src.DirectoryName -File | Move-Item -Destination $Bin
        Remove-Item $zip, $x -Recurse -Force -ErrorAction SilentlyContinue
        Write-Host 'Скачан, сумма совпала.'

        Write-Host ''; Write-Host '==> Ключи' -ForegroundColor Cyan
        $hostKey = Join-Path $Dir 'host_ed25519'
        & "$Bin\ssh-keygen.exe" -q -t ed25519 -N '""' -C 'claudeaccess-c' -f $hostKey | Out-Null
        if ($LASTEXITCODE -ne 0 -or -not (Test-Path $hostKey)) { throw 'Не смог создать ключ SSH.' }
        [IO.File]::WriteAllText((Join-Path $Dir 'authorized_keys'), "$PubKey`n")
        $keyFile = Join-Path $Dir 'tunnel_key'
        [IO.File]::WriteAllText($keyFile, (($TunnelKey.Trim() -replace "`r", '') + "`n"))
        $sid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
        & icacls.exe $keyFile /inheritance:r /grant:r "*${sid}:F" '*S-1-5-18:F' '*S-1-5-32-544:F' | Out-Null
        if ($LASTEXITCODE -ne 0) { throw 'Не смог закрыть ключ туннеля от посторонних.' }
        [IO.File]::WriteAllText((Join-Path $Dir 'relay_known_hosts'), "relay $RelayHostKey`n")
        Write-Host 'Войти можно только ключом Claude, пароли выключены.'

        # Свободный порт на 127.0.0.1: SSH слушает только сам компьютер, снаружи его не видно
        $l = New-Object Net.Sockets.TcpListener([Net.IPAddress]::Loopback, 0); $l.Start()
        $port = $l.LocalEndpoint.Port; $l.Stop()
        $p = { param($f) '"' + $f.Replace('\', '/') + '"' }   # в кавычках: в имени пользователя бывают пробелы
        $cfg = @(
            "Port $port", 'ListenAddress 127.0.0.1',
            "HostKey $(& $p $hostKey)",
            "AuthorizedKeysFile $(& $p (Join-Path $Dir 'authorized_keys'))",
            "PidFile $(& $p (Join-Path $Dir 'sshd.pid'))",
            'PubkeyAuthentication yes', 'PasswordAuthentication no', 'KbdInteractiveAuthentication no',
            'StrictModes no',   # права на папку проверены: она в профиле пользователя
            "Subsystem sftp $(& $p (Join-Path $Bin 'sftp-server.exe'))"
        ) -join "`r`n"
        [IO.File]::WriteAllText((Join-Path $Dir 'sshd_config'), $cfg + "`r`n")

        Write-Host ''; Write-Host "==> Туннель к серверу-посреднику $RelayHost" -ForegroundColor Cyan
        $deadline = (Get-Date).AddHours($Hours)
        $k = $Keeper.Replace('DIR_', $Dir.Replace("'", "''")).Replace('DEADLINE_', [string]$deadline.ToFileTime()).
            Replace('RELAY_HOST_', $RelayHost).Replace('RELAY_PORT_', $RelayPort).Replace('RELAY_USER_', $RelayUser).
            Replace('TUNNEL_PORT_', $TunnelPort).Replace('LOCAL_PORT_', [string]$port)
        $b64 = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($k))
        $kp = Start-Process -FilePath $PsExe -WindowStyle Hidden -WorkingDirectory $env:TEMP -PassThru `
            -ArgumentList '-NoProfile', '-NonInteractive', '-WindowStyle', 'Hidden', '-EncodedCommand', $b64
        [IO.File]::WriteAllText((Join-Path $Dir 'keeper.pid'), [string]$kp.Id)

        Write-Host 'Подключаюсь (до минуты)...'
        $log = Join-Path $Dir 'keeper.log'; $txt = ''; $up = $false
        for ($i = 0; $i -lt 30 -and -not $up; $i++) {
            Start-Sleep -Seconds 3
            if ($kp.HasExited) { throw 'Фоновый процесс сразу закрылся: похоже, PowerShell здесь ограничен.' }
            if (Test-Path $log) { $txt = [IO.File]::ReadAllText($log) }
            if ($txt -match 'tunnel up') { $up = $true }
            elseif ($txt -match 'tunnel exit') {
                $why = ($txt -split "`r?`n" | Where-Object { $_ -match 'tunnel exit' } | Select-Object -Last 1)
                throw "Туннель к $RelayHost не поднялся. $why"
            }
        }
        if (-not $up) { throw "Туннель к $RelayHost не поднялся за полторы минуты." }

        $login = if ($env:USERDOMAIN -and $env:USERDOMAIN -ne $env:COMPUTERNAME) { "$env:USERNAME@$env:USERDOMAIN" } else { $env:USERNAME }
        Write-Host ''
        Write-Host '=== Готово ===' -ForegroundColor Green
        Write-Host "Имя для входа:        $login   <- напиши его Claude" -ForegroundColor Green
        Write-Host "Всё выключится само:  $($deadline.ToString('dd.MM.yyyy HH:mm'))" -ForegroundColor Green
        Write-Host 'Работает, пока ты в Windows: удалённый стол закрывай крестиком, «Выход» не нажимай.' -ForegroundColor Green
        Write-Host 'Выключить раньше:     выйди из Windows или перезагрузи компьютер' -ForegroundColor Green
        Write-Host 'Ещё 5 часов:          запусти ту же строку ещё раз' -ForegroundColor Green
        Write-Host 'Это окно можно закрыть.' -ForegroundColor Green
    } catch {
        Write-Host ''
        Write-Host "ОШИБКА: $($_.Exception.Message)" -ForegroundColor Red
        if ($started) {
            try { Stop-Previous; Write-Host 'Всё, что успел скачать, убрал.' -ForegroundColor Yellow } catch { }
        }
        Write-Host 'Пришли Claude текст ошибки выше.' -ForegroundColor Yellow
    }
}

Install-ClaudeAccessUser
