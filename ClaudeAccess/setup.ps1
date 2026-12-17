# ClaudeAccess: временный удалённый доступ Claude к этому компьютеру с Windows.
#
# Что делает:
#   - ставит OpenSSH Server (официальный установщик Microsoft, около минуты): вход только по ключу;
#   - создаёт локального администратора "claude" со случайным паролем, которого никто не знает;
#   - вариант А: ставит Tailscale и подключает этот ПК к сети владельца под именем "testpc";
#   - вариант Б: без Tailscale, ПК сам держит обратный SSH-туннель к серверу-посреднику владельца.
# Через 5 часов всё это удаляется само (Планировщик заданий, от имени SYSTEM).
# Что было на ПК до запуска, скрипт не трогает.
#
# Запуск:          irm https://yakubovamir.github.io/t | iex      (А)
#                  irm https://yakubovamir.github.io/t/b | iex    (Б)
# Удалить сейчас:  Start-ScheduledTask ClaudeAccess-Cleanup   (PowerShell от администратора)
# Ещё 5 часов:     запустить ту же строку ещё раз

function Install-ClaudeAccess {
    $ErrorActionPreference = 'Stop'
    $ProgressPreference = 'SilentlyContinue'
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

    # Заполняет publish.ps1. Вариант "tailscale": связь через Tailscale.
    # Вариант "tunnel": ПК сам держит обратный SSH-туннель к серверу-посреднику, Claude заходит через него.
    $Mode         = '__MODE__'
    $SelfUrl      = '__SELF_URL__'
    $TsAuthKey    = '__TS_AUTHKEY__'
    $RelayHost    = '__RELAY_HOST__'
    $RelayPort    = '__RELAY_PORT__'
    $RelayHostKey = '__RELAY_HOSTKEY__'
    $TunnelPort   = '__TUNNEL_PORT__'
    $TunnelKey    = '__TUNNEL_KEY__'
    $RelayUser    = 'claudetunnel'
    $TunnelTask   = 'ClaudeAccess-Tunnel'

    $PubKey     = 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOxCEnp0weH3FUkUatMbpg/DLlzDVMBNxC/XQf6UMNJE claude-testpc'
    $UserName   = 'claude'
    $TsName     = 'testpc'
    $Hours      = 5
    $TaskName   = 'ClaudeAccess-Cleanup'
    $FwRule     = 'ClaudeAccess-SSH'
    $Dir        = Join-Path $env:ProgramData 'ClaudeAccess'
    $StateFile  = Join-Path $Dir 'state.json'
    $RemovePath = Join-Path $Dir 'remove.ps1'
    $LogFile    = Join-Path $Dir 'setup.log'
    $PsExe      = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $TsExe      = Join-Path $env:ProgramFiles 'Tailscale\tailscale.exe'

    # OpenSSH: официальный установщик Microsoft с GitHub (PowerShell/Win32-OpenSSH). Версия и контрольные
    # суммы закреплены: скачанный файл, который не совпал с ними, не запускается.
    # Компонент Windows (через Windows Update) остался запасным путём: он бывает очень медленным.
    $SshRel  = 'https://github.com/PowerShell/Win32-OpenSSH/releases/download/10.4.0.0p1-Preview/'
    $SshArch = switch ($env:PROCESSOR_ARCHITECTURE) { 'ARM64' { 'ARM64' } 'x86' { 'Win32' } default { 'Win64' } }
    $SshMsi  = @{
        Win64 = 'OpenSSH-Win64-v10.4.0.0.msi', '788D8643464A01EB63640A2FD746F9ED23D106B5A901A35F88DC8CD40E446AC9'
        ARM64 = 'OpenSSH-ARM64-v10.4.0.0.msi', '75FA139D8975EEDB706D9180F454E2148AF09D417692825F383FE00610B00E21'
        Win32 = 'OpenSSH-Win32-v10.4.0.0.msi', 'CC16BB7BE31CE517887864DFECFE12FED8355959E28F9C2075C39F6311B53A51'
    }[$SshArch]
    $SshZip  = @{
        Win64 = 'OpenSSH-Win64.zip', 'B67FF8BECD203502190EC42AC7787C24C2CD3325ED7700485FE7A1C83D2A7957'
        ARM64 = 'OpenSSH-ARM64.zip', 'D2B1928225479FEC9E0C938F527FDB5ED676446CCA1BBCC5AF84ACA1F272842E'
        Win32 = 'OpenSSH-Win32.zip', '4F7218EC8F1DF9217ED17FBFAF16057D7D40559A04EEAE710CE234FEABBD618B'
    }[$SshArch]
    $SshCap  = 'OpenSSH.Server~~~~0.0.1.0'

    # Уборка. Кладётся на ПК при установке и запускается Планировщиком через 5 часов
    # или сразу, если установка не удалась.
    $RemoveScript = @'
# ClaudeAccess: убирает всё, что поставил установочный скрипт.
# Запускается Планировщиком заданий (SYSTEM) или вручную от администратора.
$ErrorActionPreference = 'Continue'
$ProgressPreference = 'SilentlyContinue'
$Dir       = Join-Path $env:ProgramData 'ClaudeAccess'
$StateFile = Join-Path $Dir 'state.json'
$TaskName  = 'ClaudeAccess-Cleanup'
$LogPath   = Join-Path $env:windir 'Temp\ClaudeAccess-cleanup.log'
$TsExe     = Join-Path $env:ProgramFiles 'Tailscale\tailscale.exe'

function Write-Log([string]$Text) {
    $line = "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')  $Text"
    Write-Host $line
    Add-Content -Path $LogPath -Value $line -Encoding UTF8
}
function Invoke-Step([string]$What, [scriptblock]$Do) {
    try { $ErrorActionPreference = 'Stop'; & $Do; Write-Log "ok      $What" }
    catch { Write-Log "ОШИБКА  $What : $($_.Exception.Message)" }
}
function Find-Uninstall([string]$Pattern) {
    Get-ChildItem 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall' -ErrorAction SilentlyContinue |
        ForEach-Object { Get-ItemProperty -Path $_.PSPath -ErrorAction SilentlyContinue } |
        Where-Object { $_.DisplayName -like $Pattern -and $_.PSChildName -match '^\{[0-9A-Fa-f-]+\}$' } |
        Select-Object -First 1
}
function Remove-Msi([string]$Code) {
    if (-not $Code) { return }
    $p = Start-Process -FilePath msiexec.exe -ArgumentList "/x $Code /quiet /norestart" -PassThru
    $null = $p.Handle
    if (-not $p.WaitForExit(600000)) { throw 'не уложился в 10 минут' }
    if ($p.ExitCode -notin 0, 1605, 3010) { throw "msiexec вернул код $($p.ExitCode)" }
}
# dism с ограничением по времени: компонент Windows иногда висит часами. -1 = не успел.
function Invoke-Dism([string]$Arguments, [int]$Seconds, [string]$OutFile) {
    $a = @{ FilePath = 'dism.exe'; ArgumentList = "/Online /English $Arguments"; PassThru = $true; NoNewWindow = $true }
    if ($OutFile) { $a.RedirectStandardOutput = $OutFile }
    $p = Start-Process @a
    $null = $p.Handle
    if (-not $p.WaitForExit($Seconds * 1000)) { try { $p.Kill() } catch { }; return -1 }
    return $p.ExitCode
}
# Компонент Windows (OpenSSH от прошлых версий скрипта). Если Windows занята и не отдаёт его,
# его удалит одноразовое задание при следующем включении ПК.
function Remove-Cap([string]$Cap, [string]$What) {
    $out = Join-Path $env:windir 'Temp\ClaudeAccess-dism.txt'
    $rc = Invoke-Dism "/Get-CapabilityInfo /CapabilityName:$Cap" 120 $out
    $state = ''
    if ($rc -eq 0) {
        $m = Select-String -Path $out -Pattern '^\s*State\s*:\s*(.+)$' -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($m) { $state = $m.Matches[0].Groups[1].Value.Trim() }
    }
    Remove-Item $out -Force -ErrorAction SilentlyContinue
    if ($state -eq 'Not Present') { Write-Log "ok      ${What}: не стоит, удалять нечего"; return }
    if ($rc -ne -1) {
        $rc = Invoke-Dism "/Quiet /NoRestart /Remove-Capability /CapabilityName:$Cap" 600
        if ($rc -in 0, 3010) { Write-Log "ok      $What"; return }
    }
    try {
        $t = 'ClaudeAccess-SshCleanup-' + (($Cap -split '[.~]')[1])
        $boot = @"
`$ProgressPreference = 'SilentlyContinue'
`$p = Start-Process -FilePath dism.exe -ArgumentList '/Online /Quiet /NoRestart /Remove-Capability /CapabilityName:$Cap' -Wait -PassThru -WindowStyle Hidden
Add-Content -Path '$LogPath' -Encoding UTF8 -Value "`$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')  после перезагрузки: $What, код `$(`$p.ExitCode)"
Unregister-ScheduledTask -TaskName '$t' -Confirm:`$false
"@
        $enc = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($boot))
        $act = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument "-NoProfile -ExecutionPolicy Bypass -EncodedCommand $enc"
        $who = New-ScheduledTaskPrincipal -UserId 'S-1-5-18' -LogonType ServiceAccount -RunLevel Highest
        Register-ScheduledTask -TaskName $t -Action $act -Trigger (New-ScheduledTaskTrigger -AtStartup) `
            -Principal $who -Description 'ClaudeAccess: удалит OpenSSH после перезагрузки' -Force -ErrorAction Stop | Out-Null
        Write-Log "позже   ${What}: Windows занята (код $rc), удалится сам при следующем включении ПК"
    } catch { Write-Log "ОШИБКА  ${What}: $($_.Exception.Message)" }
}

Write-Log '=== ClaudeAccess: уборка началась ==='
if (-not (Test-Path $StateFile)) {
    Write-Log 'Нет state.json: убирать нечего, удаляю только задание и папку.'
    Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false -ErrorAction SilentlyContinue
    if (Test-Path $Dir) { Remove-Item $Dir -Recurse -Force -ErrorAction SilentlyContinue }
    return
}
$S = Get-Content $StateFile -Raw -Encoding UTF8 | ConvertFrom-Json
$U = [string]$S.user

# 1. То, что Claude поставил во время работы (Claude дописывает сюда команды удаления)
$extra = Join-Path $Dir 'cleanup-extra.ps1'
if (Test-Path $extra) { Invoke-Step 'то, что ставилось во время работы (cleanup-extra.ps1)' { & $extra } }

# 2. Туннель к серверу-посреднику (вариант без Tailscale): задание и его процессы
if ($S.tunnelTask) {
    Invoke-Step 'туннель: задание и процессы' {
        Stop-ScheduledTask -TaskName $S.tunnelTask -ErrorAction SilentlyContinue
        Unregister-ScheduledTask -TaskName $S.tunnelTask -Confirm:$false -ErrorAction SilentlyContinue
        Get-CimInstance Win32_Process -Filter "Name='powershell.exe' OR Name='ssh.exe'" |
            Where-Object { $_.CommandLine -like '*ClaudeAccess\tunnel*' } |
            ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
    }
}
if ($S.sshClientCap) { Remove-Cap $S.sshClientCap 'OpenSSH Client: удаление компонента Windows' }

# 2б. Tailscale: выйти из сети и удалить программу со всеми её папками
if ($S.tsInstalled) {
    if (Test-Path $TsExe) {
        Invoke-Step 'Tailscale: выход из сети' {
            $p = Start-Process -FilePath $TsExe -ArgumentList 'logout' -WindowStyle Hidden -PassThru
            if (-not $p.WaitForExit(30000)) { $p.Kill(); throw 'не ответил за 30 секунд' }
        }
    }
    Invoke-Step 'Tailscale: закрыть значок в трее' { Get-Process -Name 'tailscale-ipn' -ErrorAction SilentlyContinue | Stop-Process -Force }
    Invoke-Step 'Tailscale: удаление программы' { $u = Find-Uninstall 'Tailscale*'; if ($u) { Remove-Msi $u.PSChildName } }
    Invoke-Step 'Tailscale: оставшиеся папки' {
        foreach ($p in @((Join-Path $env:ProgramData 'Tailscale'), (Join-Path $env:ProgramFiles 'Tailscale'))) {
            if (Test-Path $p) { Remove-Item $p -Recurse -Force }
        }
        Get-ChildItem (Join-Path $env:SystemDrive 'Users') -Directory -ErrorAction SilentlyContinue | ForEach-Object {
            $p = Join-Path $_.FullName 'AppData\Local\Tailscale'
            if (Test-Path $p) { Remove-Item $p -Recurse -Force }
        }
    }
}

# 3. Остановить OpenSSH: это закрывает все сеансы Claude
if (Get-Service -Name sshd -ErrorAction SilentlyContinue) { Invoke-Step 'OpenSSH: остановка службы' { Stop-Service -Name sshd -Force } }

# 4. Пользователь claude (его папка убирается в шаге 6б, когда OpenSSH уже возвращён)
$profSid = $null; $profPath = $null
if ($S.userCreated) {
    $acc = Get-LocalUser -Name $U -ErrorAction SilentlyContinue
    if ($acc) {
        $profSid = $acc.SID.Value
        $prof = Get-CimInstance -ClassName Win32_UserProfile -Filter "SID='$profSid'" -ErrorAction SilentlyContinue
        if ($prof) { $profPath = $prof.LocalPath }
        Invoke-Step "процессы пользователя $U" {
            Get-Process -IncludeUserName -ErrorAction SilentlyContinue |
                Where-Object { $_.UserName -and ($_.UserName -split '\\')[-1] -eq $U } |
                Stop-Process -Force -ErrorAction SilentlyContinue
        }
        Invoke-Step "пользователь $U" { Remove-LocalUser -SID $profSid }
    }
}

# 5. Наше правило брандмауэра
Invoke-Step 'брандмауэр: правило ClaudeAccess' { Remove-NetFirewallRule -Name $S.fwRule -ErrorAction SilentlyContinue }

# 6. OpenSSH: если он был до нас, вернуть как было, иначе удалить целиком
if ($S.sshPre) {
    $ak = Join-Path $env:ProgramData 'ssh\administrators_authorized_keys'
    Invoke-Step 'OpenSSH: убрать ключ Claude' {
        if (Test-Path $ak) {
            if ($S.akPre) {
                $rest = @([IO.File]::ReadAllLines($ak) | Where-Object { $_ -ne $S.pubKey })
                [IO.File]::WriteAllLines($ak, [string[]]$rest)
            } else { Remove-Item $ak -Force }
        }
    }
    Invoke-Step 'OpenSSH: вернуть службу как было' {
        $mode = switch ([string]$S.sshStartType) { 'Auto' { 'Automatic' } 'Disabled' { 'Disabled' } default { 'Manual' } }
        Set-Service -Name sshd -StartupType $mode
        if ($S.sshWasRunning) { Start-Service -Name sshd }
    }
} else {
    if ($S.sshMsiTried) {
        Invoke-Step 'OpenSSH: удаление программы' {
            $code = [string]$S.sshMsiCode
            if (-not $code) { $u = Find-Uninstall 'OpenSSH*'; if ($u) { $code = $u.PSChildName } }
            Remove-Msi $code
        }
    }
    if ($S.sshCap) { Remove-Cap $S.sshCap 'OpenSSH: удаление компонента Windows' }
    Invoke-Step 'OpenSSH: его правила брандмауэра' {
        $rules = @($S.sshFwNew)
        if ($S.PSObject.Properties.Name -contains 'sshFwPre') {
            # Правила, которых не было до установки (даже если установка оборвалась на середине)
            $rules += @(Get-NetFirewallRule -ErrorAction SilentlyContinue |
                Where-Object { ($_.Name -like '*ssh*' -or $_.DisplayName -like '*ssh*') -and $_.Name -ne $S.fwRule -and @($S.sshFwPre) -notcontains $_.Name } |
                ForEach-Object { $_.Name })
        }
        foreach ($r in $rules) { if ($r) { Remove-NetFirewallRule -Name $r -ErrorAction SilentlyContinue } }
    }
    if (-not $S.sshDataPre) {
        Invoke-Step 'OpenSSH: папка настроек и ключей' {
            $p = Join-Path $env:ProgramData 'ssh'
            if (Test-Path $p) { Remove-Item $p -Recurse -Force }
        }
    }
    if (-not $S.regKeyPre) {
        Invoke-Step 'OpenSSH: запись в реестре' { if (Test-Path 'HKLM:\SOFTWARE\OpenSSH') { Remove-Item 'HKLM:\SOFTWARE\OpenSSH' -Recurse -Force } }
    } else {
        Invoke-Step 'OpenSSH: оболочка по умолчанию' { Remove-ItemProperty -Path 'HKLM:\SOFTWARE\OpenSSH' -Name DefaultShell -ErrorAction SilentlyContinue }
    }
}

# 6б. Папка пользователя claude. Если в него входили по SSH, Windows часто держит его профиль до перезагрузки:
# пробуем 30 секунд, а если не вышло, папку удалит одноразовое задание при следующем включении ПК.
if ($profSid) {
    $until = (Get-Date).AddSeconds(30)
    while ($true) {
        try {
            $ErrorActionPreference = 'Stop'
            Get-CimInstance -ClassName Win32_UserProfile -Filter "SID='$profSid'" | Remove-CimInstance
            if ($profPath -and (Test-Path $profPath)) { Remove-Item $profPath -Recurse -Force }
            $ErrorActionPreference = 'Continue'
            Write-Log "ok      папка пользователя $U"
            break
        } catch {
            $ErrorActionPreference = 'Continue'
            if ((Get-Date) -lt $until) { Start-Sleep -Seconds 5; continue }
            try {
                $profTask = 'ClaudeAccess-ProfileCleanup-' + ($profSid -split '-')[-1]
                $boot = @"
`$ProgressPreference = 'SilentlyContinue'
Get-CimInstance Win32_UserProfile -Filter "SID='$profSid'" | Remove-CimInstance -ErrorAction SilentlyContinue
if (Test-Path '$profPath') { Remove-Item '$profPath' -Recurse -Force -ErrorAction SilentlyContinue }
Add-Content -Path '$LogPath' -Encoding UTF8 -Value "`$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')  после перезагрузки: папка $profPath удалена: `$(-not (Test-Path '$profPath'))"
Unregister-ScheduledTask -TaskName '$profTask' -Confirm:`$false
"@
                $enc = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($boot))
                $act = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument "-NoProfile -ExecutionPolicy Bypass -EncodedCommand $enc"
                $who = New-ScheduledTaskPrincipal -UserId 'S-1-5-18' -LogonType ServiceAccount -RunLevel Highest
                Register-ScheduledTask -TaskName $profTask -Action $act -Trigger (New-ScheduledTaskTrigger -AtStartup) `
                    -Principal $who -Description 'ClaudeAccess: удалит папку пользователя claude после перезагрузки' -Force -ErrorAction Stop | Out-Null
                Write-Log "позже   папка пользователя $U ($profPath): Windows держит её до перезагрузки, удалится сама при следующем включении ПК"
            } catch { Write-Log "ОШИБКА  папка пользователя $U ($profPath): $($_.Exception.Message)" }
            break
        }
    }
}

# 7. Папка ClaudeAccess и само задание
Invoke-Step 'папка ClaudeAccess' { Remove-Item $Dir -Recurse -Force }
Write-Log '=== уборка закончена ==='
Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false -ErrorAction SilentlyContinue
'@

    function Write-Info([string]$Text, [string]$Color = 'Gray') {
        Write-Host $Text -ForegroundColor $Color
        if (Test-Path $Dir) { Add-Content -Path $LogFile -Value "$(Get-Date -Format 'HH:mm:ss')  $Text" -Encoding UTF8 }
    }
    function Write-Step([string]$Text) { Write-Info ''; Write-Info "==> $Text" 'Cyan' }
    function Stop-WithError([string]$Text) { throw $Text }
    function Save-State { $S | ConvertTo-Json | Set-Content -Path $StateFile -Encoding UTF8 }
    function Register-Cleanup([datetime]$At) {
        $action  = New-ScheduledTaskAction -Execute $PsExe -Argument "-NoProfile -ExecutionPolicy Bypass -File `"$RemovePath`""
        $trigger = New-ScheduledTaskTrigger -Once -At $At
        $set     = New-ScheduledTaskSettingsSet -StartWhenAvailable -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit (New-TimeSpan -Hours 1)
        $desc    = 'ClaudeAccess: убирает временный доступ Claude'
        try {
            $who = New-ScheduledTaskPrincipal -UserId 'S-1-5-18' -LogonType ServiceAccount -RunLevel Highest
            Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $trigger -Principal $who -Settings $set -Description $desc -Force | Out-Null
        } catch {
            $who = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest
            Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $trigger -Principal $who -Settings $set -Description $desc -Force | Out-Null
        }
    }
    function Find-Uninstall([string]$Pattern) {
        Get-ChildItem 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall' -ErrorAction SilentlyContinue |
            ForEach-Object { Get-ItemProperty -Path $_.PSPath -ErrorAction SilentlyContinue } |
            Where-Object { $_.DisplayName -like $Pattern -and $_.PSChildName -match '^\{[0-9A-Fa-f-]+\}$' } |
            Select-Object -First 1
    }
    function Install-Msi([string]$Path, [string]$Name, [int]$Minutes = 10) {
        $p = Start-Process -FilePath msiexec.exe -ArgumentList "/i `"$Path`" /quiet /norestart" -PassThru
        $null = $p.Handle
        if (-not $p.WaitForExit($Minutes * 60000)) { Stop-WithError "Установщик $Name не уложился в $Minutes минут." }
        Remove-Item $Path -Force -ErrorAction SilentlyContinue
        if ($p.ExitCode -notin 0, 3010) { Stop-WithError "Установщик $Name завершился с кодом $($p.ExitCode)." }
    }
    # Скачивает файл OpenSSH с GitHub и сверяет контрольную сумму: несовпавший файл удаляется и не запускается
    function Get-SshFile([string[]]$File) {
        $out = Join-Path $Dir $File[0]
        Invoke-WebRequest -Uri ($SshRel + $File[0]) -OutFile $out -UseBasicParsing -TimeoutSec 300
        if ((Get-FileHash -Path $out -Algorithm SHA256).Hash -ne $File[1]) {
            Remove-Item $out -Force -ErrorAction SilentlyContinue
            throw "файл $($File[0]) не совпал с контрольной суммой"
        }
        return $out
    }
    # dism с ограничением по времени. -1 = не успел.
    function Invoke-Dism([string]$Arguments, [int]$Seconds) {
        $p = Start-Process -FilePath dism.exe -ArgumentList "/Online /English $Arguments" -PassThru -NoNewWindow
        $null = $p.Handle
        if (-not $p.WaitForExit($Seconds * 1000)) { try { $p.Kill() } catch { }; return -1 }
        return $p.ExitCode
    }
    function Get-SshFirewallRules {
        Get-NetFirewallRule | Where-Object { ($_.Name -like '*ssh*' -or $_.DisplayName -like '*ssh*') -and $_.Name -ne $FwRule } |
            ForEach-Object { $_.Name }
    }
    function Install-OpenSsh {
        # 1. Официальный установщик Microsoft с GitHub: 7 МБ, обычно меньше минуты
        $msi = $null
        try {
            Write-Info 'Скачиваю OpenSSH от Microsoft (7 МБ)...'
            $msi = Get-SshFile $SshMsi
        } catch { Write-Info "С GitHub скачать не вышло: $($_.Exception.Message)" 'Yellow' }
        if ($msi) {
            Write-Info 'Устанавливаю (обычно меньше минуты)...'
            $S.sshMsiTried = $true; Save-State
            Install-Msi $msi 'OpenSSH' 10
            $u = Find-Uninstall 'OpenSSH*'
            if ($u) { $S.sshMsiCode = [string]$u.PSChildName; Save-State }
            if (-not (Get-Service -Name sshd -ErrorAction SilentlyContinue)) { Stop-WithError 'OpenSSH поставился, но службы sshd нет.' }
            return
        }
        # 2. Запасной путь: компонент Windows через Windows Update, не дольше 10 минут
        Write-Info 'Ставлю OpenSSH через Windows Update (не дольше 10 минут)...'
        $S.sshCap = $SshCap; Save-State
        $rc = Invoke-Dism "/Quiet /NoRestart /Add-Capability /CapabilityName:$SshCap" 600
        if ($rc -eq -1) { Stop-WithError 'Windows Update не поставил OpenSSH за 10 минут.' }
        if ($rc -notin 0, 3010) { Stop-WithError "Windows Update не поставил OpenSSH (код $rc)." }
        if (-not (Get-Service -Name sshd -ErrorAction SilentlyContinue)) { Stop-WithError 'OpenSSH поставился, но службы sshd нет.' }
    }

    $rollback = $false
    try {
        # Права администратора: если их нет, перезапускаемся с ними (одно «Да» в окне Windows).
        # Новое окно начинает со старого TLS (чистая Windows 10), а сайт принимает только TLS 1.2: включаем его первым.
        $me = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
        if (-not $me.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
            if ($SelfUrl -notlike 'https://*') { Stop-WithError 'Запусти PowerShell от имени администратора.' }
            Write-Host 'Нужны права администратора. Windows сейчас спросит разрешение: нажми «Да».' -ForegroundColor Yellow
            try {
                Start-Process -FilePath $PsExe -Verb RunAs -ArgumentList "-NoProfile -NoExit -ExecutionPolicy Bypass -Command `"[Net.ServicePointManager]::SecurityProtocol=3072; irm '$SelfUrl' | iex`""
                Write-Host 'Дальше всё идёт в новом окне.' -ForegroundColor Yellow
            } catch {
                Write-Host 'Без прав администратора настроить доступ нельзя.' -ForegroundColor Red
            }
            return
        }
        if ([Environment]::Is64BitOperatingSystem -and -not [Environment]::Is64BitProcess) {
            Stop-WithError 'Это PowerShell (x86). Запусти обычный 64-битный PowerShell.'
        }
        if ([Environment]::OSVersion.Version.Build -lt 17763) { Stop-WithError 'Нужна Windows 10 версии 1809 или новее.' }
        if ($Mode -eq 'tailscale') {
            if ($TsAuthKey -notlike 'tskey-*') { Stop-WithError 'Скрипт не заполнен: в нём нет ключа Tailscale.' }
        } elseif ($Mode -eq 'tunnel') {
            if ($TunnelKey -notlike '-----BEGIN OPENSSH PRIVATE KEY-----*' -or $RelayHostKey -notlike 'ssh-*' -or
                $TunnelPort -notmatch '^\d+$' -or $RelayPort -notmatch '^\d+$') {
                Stop-WithError 'Скрипт не заполнен: в нём нет данных туннеля.'
            }
        } else { Stop-WithError 'Скрипт не заполнен: неизвестный вариант.' }

        # Повторный запуск: доступ уже есть, значит продлеваем ещё на 5 часов
        if (Test-Path $StateFile) {
            $old = Get-Content $StateFile -Raw -Encoding UTF8 | ConvertFrom-Json
            $oldMode = if ($old.mode) { [string]$old.mode } else { 'tailscale' }
            if ($old.complete -and $oldMode -ne $Mode) {
                Stop-WithError "Здесь уже настроен другой вариант доступа ($oldMode). Сначала убери его: Start-ScheduledTask ClaudeAccess-Cleanup"
            }
            if ($old.complete) {
                $deadline = (Get-Date).AddHours($Hours)
                $old.deadline = $deadline.ToString('o')
                $old | ConvertTo-Json | Set-Content -Path $StateFile -Encoding UTF8
                Register-Cleanup $deadline
                Write-Info "Доступ уже настроен. Продлил: всё удалится $($deadline.ToString('dd.MM.yyyy HH:mm'))." 'Green'
                return
            }
            Write-Info 'Нашёл незаконченную прошлую установку, сначала убираю её (обычно меньше минуты).' 'Yellow'
            # Уборка всегда новой версии: в старой не было ограничений по времени
            Set-Content -Path $RemovePath -Value $RemoveScript -Encoding UTF8
            & $PsExe -NoProfile -ExecutionPolicy Bypass -File $RemovePath
        }
        if (Get-ScheduledTask -TaskName 'ClaudeAccess-SshCleanup-*' -ErrorAction SilentlyContinue) {
            Stop-WithError 'Windows ещё не убрала OpenSSH от прошлой попытки. Перезагрузи ПК и запусти эту строку снова.'
        }

        # Чужое не трогаем
        if (Get-LocalUser -Name $UserName -ErrorAction SilentlyContinue) {
            Stop-WithError "На этом ПК уже есть пользователь $UserName. Скрипт чужое не трогает."
        }
        if ($Mode -eq 'tailscale' -and ((Test-Path $TsExe) -or (Get-Service -Name Tailscale -ErrorAction SilentlyContinue))) {
            Stop-WithError 'Tailscale на этом ПК уже установлен. Скрипт чужое не трогает: нужен вариант без Tailscale.'
        }

        Write-Host ''
        Write-Host 'ClaudeAccess: временный доступ для Claude' -ForegroundColor White
        Write-Host "Через $Hours часов всё, что поставит этот скрипт, удалится само." -ForegroundColor White

        # Папка с уборкой: доступ только у SYSTEM и администраторов
        New-Item -ItemType Directory -Path $Dir -Force | Out-Null
        $rollback = $true
        & icacls.exe $Dir /inheritance:r /grant:r '*S-1-5-18:(OI)(CI)F' '*S-1-5-32-544:(OI)(CI)F' | Out-Null
        if ($LASTEXITCODE -ne 0) { Stop-WithError 'Не смог закрыть папку ClaudeAccess от посторонних.' }

        $deadline = (Get-Date).AddHours($Hours)
        $S = [ordered]@{
            complete = $false; mode = $Mode; created = (Get-Date).ToString('o'); deadline = $deadline.ToString('o')
            user = $UserName; pubKey = $PubKey; fwRule = $FwRule; port = 22
            sshPre = $false; sshStartType = ''; sshWasRunning = $false
            sshCap = ''; sshMsiTried = $false; sshMsiCode = ''; sshFwNew = @()
            sshDataPre = $false; regKeyPre = $true; akPre = $false
            userCreated = $false; tsInstalled = $false; tunnelTask = ''; sshClientCap = ''
        }
        Save-State
        Set-Content -Path $RemovePath -Value $RemoveScript -Encoding UTF8
        Register-Cleanup $deadline
        Write-Info "Уборка назначена на $($deadline.ToString('dd.MM.yyyy HH:mm'))."

        # OpenSSH Server
        Write-Step 'OpenSSH Server'
        $svc = Get-Service -Name sshd -ErrorAction SilentlyContinue
        if ($svc) {
            $S.sshPre = $true
            $S.sshStartType = [string](Get-CimInstance -ClassName Win32_Service -Filter "Name='sshd'").StartMode
            $S.sshWasRunning = ($svc.Status -eq 'Running')
            Save-State
            Write-Info 'OpenSSH уже был на этом ПК: пользуюсь им, потом верну как было.'
        } else {
            $S.sshDataPre = Test-Path (Join-Path $env:ProgramData 'ssh')
            $S.regKeyPre  = Test-Path 'HKLM:\SOFTWARE\OpenSSH'
            $S.sshFwPre   = @(Get-SshFirewallRules)
            Save-State
            Install-OpenSsh
            $S.sshFwNew = @(Get-SshFirewallRules | Where-Object { $S.sshFwPre -notcontains $_ })
            Save-State
        }
        if (-not ($S.sshPre -and $S.sshWasRunning)) {
            Set-Service -Name sshd -StartupType Automatic
            Start-Service -Name sshd
        }
        $cfg = Join-Path $env:ProgramData 'ssh\sshd_config'
        for ($i = 0; $i -lt 20 -and -not (Test-Path $cfg); $i++) { Start-Sleep -Seconds 1 }
        $port = 22
        if (Test-Path $cfg) {
            $m = Select-String -Path $cfg -Pattern '^\s*Port\s+(\d+)' | Select-Object -First 1
            if ($m) { $port = [int]$m.Matches[0].Groups[1].Value }
        }
        $S.port = $port; Save-State
        if (-not $S.sshPre) {
            # Наш OpenSSH: пароли выключены, войти можно только пользователю claude
            $head = "# ClaudeAccess: temporary, removed together with OpenSSH`r`nPasswordAuthentication no`r`nAllowUsers $UserName`r`n"
            # Вариант с туннелем: снаружи OpenSSH не виден вообще, к нему ходит только туннель на этом же ПК
            if ($Mode -eq 'tunnel') { $head += "ListenAddress 127.0.0.1`r`n" }
            $head += "`r`n"
            [IO.File]::WriteAllText($cfg, $head + [IO.File]::ReadAllText($cfg))
            if (-not (Test-Path 'HKLM:\SOFTWARE\OpenSSH')) { New-Item -Path 'HKLM:\SOFTWARE\OpenSSH' | Out-Null }
            New-ItemProperty -Path 'HKLM:\SOFTWARE\OpenSSH' -Name DefaultShell -Value $PsExe -PropertyType String -Force | Out-Null
        }

        # Пользователь claude: случайный пароль, вход только по ключу
        Write-Step "Пользователь $UserName"
        $bytes = New-Object byte[] 24
        [Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($bytes)
        $pw = ConvertTo-SecureString ([Convert]::ToBase64String($bytes) + 'Aa1!') -AsPlainText -Force
        $S.userCreated = $true; Save-State
        New-LocalUser -Name $UserName -Password $pw -PasswordNeverExpires -AccountNeverExpires -FullName 'Claude' -Description 'Временный доступ Claude, удалится сам' | Out-Null
        Add-LocalGroupMember -SID 'S-1-5-32-544' -Member $UserName

        $ak = Join-Path $env:ProgramData 'ssh\administrators_authorized_keys'
        $S.akPre = Test-Path $ak; Save-State
        $lines = @()
        if ($S.akPre) { $lines = @([IO.File]::ReadAllLines($ak) | Where-Object { $_ -ne $PubKey }) }
        $lines += $PubKey
        [IO.File]::WriteAllLines($ak, [string[]]$lines)
        & icacls.exe $ak /inheritance:r /grant:r '*S-1-5-32-544:F' '*S-1-5-18:F' | Out-Null
        if ($LASTEXITCODE -ne 0) { Stop-WithError 'Не смог выставить права на файл ключей.' }
        if (-not $S.sshPre) { Restart-Service -Name sshd }
        Write-Info 'Готово: пароль никто не знает, войти можно только ключом Claude.'

        if ($Mode -eq 'tunnel') {
            # Входящих портов не открываем: к OpenSSH ходит только туннель с этого же ПК
            Write-Step 'Брандмауэр'
            foreach ($r in @($S.sshFwNew)) { Disable-NetFirewallRule -Name $r -ErrorAction SilentlyContinue }
            Write-Info 'Входящих портов не открываю: Claude заходит через туннель, который этот ПК держит сам.'

            Write-Step "Туннель к серверу-посреднику $RelayHost"
            $sshExe = @((Join-Path $env:SystemRoot 'System32\OpenSSH\ssh.exe'), (Join-Path $env:ProgramFiles 'OpenSSH\ssh.exe')) |
                Where-Object { Test-Path $_ } | Select-Object -First 1
            if (-not $sshExe) {
                # Клиента SSH нет: берём его из архива Microsoft в папку ClaudeAccess, ничего не устанавливая
                # (уходит вместе с папкой при уборке)
                Write-Info 'Клиента SSH нет: скачиваю его от Microsoft (6 МБ)...'
                try { $zip = Get-SshFile $SshZip } catch { Stop-WithError "Не смог скачать клиент SSH: $($_.Exception.Message)" }
                Expand-Archive -Path $zip -DestinationPath (Join-Path $Dir 'ssh-client') -Force
                Remove-Item $zip -Force -ErrorAction SilentlyContinue
                $sshExe = Get-ChildItem (Join-Path $Dir 'ssh-client') -Recurse -Filter 'ssh.exe' | Select-Object -First 1 -ExpandProperty FullName
                if (-not $sshExe) { Stop-WithError 'В архиве Microsoft не нашёлся ssh.exe.' }
            }
            $keyFile = Join-Path $Dir 'tunnel_key'
            $runFile = Join-Path $Dir 'tunnel.ps1'
            $tunLog  = Join-Path $Dir 'tunnel.log'
            [IO.File]::WriteAllText($keyFile, (($TunnelKey.Trim() -replace "`r", '') + "`n"))
            & icacls.exe $keyFile /setowner '*S-1-5-18' | Out-Null
            & icacls.exe $keyFile /inheritance:r /grant:r '*S-1-5-18:F' '*S-1-5-32-544:F' | Out-Null
            if ($LASTEXITCODE -ne 0) { Stop-WithError 'Не смог закрыть ключ туннеля от посторонних.' }
            [IO.File]::WriteAllText((Join-Path $Dir 'relay_known_hosts'), "relay $RelayHostKey`n")
            $run = @'
# ClaudeAccess: держит обратный SSH-туннель к серверу-посреднику. Запускается заданием ClaudeAccess-Tunnel (SYSTEM).
$Dir = Join-Path $env:ProgramData 'ClaudeAccess'
$Log = Join-Path $Dir 'tunnel.log'
while ($true) {
    if ((Test-Path $Log) -and (Get-Item $Log).Length -gt 1MB) { Remove-Item $Log -Force }
    Add-Content -Path $Log -Value "$(Get-Date -Format s)  connect"
    # Журнал ssh пишем построчно сами: так его можно читать, пока туннель работает
    & 'SSH_EXE' -F none -N -T -p RELAY_PORT -i "$Dir\tunnel_key" -o LogLevel=VERBOSE `
        -o BatchMode=yes -o IdentitiesOnly=yes -o ExitOnForwardFailure=yes -o ConnectTimeout=30 `
        -o ServerAliveInterval=30 -o ServerAliveCountMax=3 -o StrictHostKeyChecking=yes `
        -o HostKeyAlias=relay -o "UserKnownHostsFile=$Dir\relay_known_hosts" `
        -R '127.0.0.1:TUNNEL_PORT:127.0.0.1:SSH_PORT' 'RELAY_USER@RELAY_HOST' 2>&1 |
        ForEach-Object { Add-Content -Path $Log -Value "$(Get-Date -Format s)  $_" }
    Add-Content -Path $Log -Value "$(Get-Date -Format s)  exit $LASTEXITCODE"
    Start-Sleep -Seconds 15
}
'@
            $run = $run.Replace('SSH_EXE', $sshExe).Replace('RELAY_PORT', $RelayPort).Replace('TUNNEL_PORT', $TunnelPort).
                Replace('SSH_PORT', [string]$port).Replace('RELAY_USER', $RelayUser).Replace('RELAY_HOST', $RelayHost)
            Set-Content -Path $runFile -Value $run -Encoding UTF8

            $S.tunnelTask = $TunnelTask; Save-State
            $act = New-ScheduledTaskAction -Execute $PsExe -Argument "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$runFile`""
            $trg = New-ScheduledTaskTrigger -AtStartup
            $set = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit ([TimeSpan]::Zero) `
                -RestartCount 999 -RestartInterval (New-TimeSpan -Minutes 1) -MultipleInstances IgnoreNew
            $desc = 'ClaudeAccess: временный туннель для Claude, удалится сам'
            try {
                $who = New-ScheduledTaskPrincipal -UserId 'S-1-5-18' -LogonType ServiceAccount -RunLevel Highest
                Register-ScheduledTask -TaskName $TunnelTask -Action $act -Trigger $trg -Principal $who -Settings $set -Description $desc -Force | Out-Null
            } catch {
                $who = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest
                Register-ScheduledTask -TaskName $TunnelTask -Action $act -Trigger $trg -Principal $who -Settings $set -Description $desc -Force | Out-Null
            }
            Start-ScheduledTask -TaskName $TunnelTask

            # Ждём: последняя попытка в журнале прошла вход и ssh ещё жив (ошибка с портом закрыла бы его сразу)
            Write-Info "Подключаюсь к $RelayHost (до минуты)..."
            $up = $false; $txt = ''
            for ($i = 0; $i -lt 15 -and -not $up; $i++) {
                Start-Sleep -Seconds 4
                if (-not (Test-Path $tunLog)) { continue }
                try {
                    $fs = [IO.File]::Open($tunLog, 'Open', 'Read', 'ReadWrite')
                    $sr = New-Object IO.StreamReader($fs); $txt = $sr.ReadToEnd(); $sr.Close()
                } catch { continue }   # журнал как раз дописывается: прочтём в следующий раз
                $last = $txt.Substring([Math]::Max(0, $txt.LastIndexOf('  connect')))
                if ($last -match 'Authenticated to' -and $last -notmatch '  exit ') {
                    Start-Sleep -Seconds 6
                    $alive = Get-CimInstance Win32_Process -Filter "Name='ssh.exe'" | Where-Object { $_.CommandLine -like '*ClaudeAccess\tunnel_key*' }
                    if ($alive) { $up = $true }
                }
            }
            if (-not $up) {
                $tail = ($txt -split "`r?`n" | Where-Object { $_ -match '\S' } | Select-Object -Last 6) -join ' | '
                Stop-WithError "Туннель к $RelayHost не поднялся. Журнал: $tail"
            }
            $where = "Туннель поднят: $RelayHost, порт $TunnelPort на нём"
            $how   = 'ssh testpc-b  (через сервер-посредник, только по ключу)'
        } else {
        # Брандмауэр: порт SSH открыт только для адресов Tailscale
        Write-Step 'Брандмауэр'
        Remove-NetFirewallRule -Name $FwRule -ErrorAction SilentlyContinue
        New-NetFirewallRule -Name $FwRule -DisplayName 'ClaudeAccess SSH (только Tailscale, временно)' -Direction Inbound `
            -Protocol TCP -LocalPort $port -RemoteAddress '100.64.0.0/10', 'fd7a:115c:a1e0::/48' -Action Allow -Profile Any | Out-Null
        foreach ($r in @($S.sshFwNew)) { Disable-NetFirewallRule -Name $r -ErrorAction SilentlyContinue }
        Write-Info "Порт $port открыт только для сети Tailscale."

        # Tailscale
        Write-Step 'Tailscale'
        $arch = if ($env:PROCESSOR_ARCHITECTURE -eq 'ARM64') { 'arm64' } else { 'amd64' }
        $msi = Join-Path $Dir "tailscale-setup-$arch.msi"
        $S.tsInstalled = $true; Save-State
        Write-Info 'Скачиваю установщик...'
        try { Invoke-WebRequest -Uri "https://pkgs.tailscale.com/stable/tailscale-setup-latest-$arch.msi" -OutFile $msi -UseBasicParsing -TimeoutSec 300 }
        catch { Stop-WithError "Не смог скачать Tailscale: $($_.Exception.Message) Похоже, из этой сети он недоступен." }
        Write-Info 'Устанавливаю...'
        Install-Msi $msi 'Tailscale'
        for ($i = 0; $i -lt 60; $i++) {
            $ts = Get-Service -Name Tailscale -ErrorAction SilentlyContinue
            if ($ts -and $ts.Status -eq 'Running' -and (Test-Path $TsExe)) { break }
            Start-Sleep -Seconds 2
        }
        Write-Info 'Подключаюсь к сети Tailscale (до 2 минут)...'
        & $TsExe up "--auth-key=$TsAuthKey" "--hostname=$TsName" --unattended --accept-dns=false --accept-routes=false --timeout=120s
        if ($LASTEXITCODE -ne 0) { Stop-WithError 'Tailscale не смог подключиться. Похоже, из этой сети он не работает.' }
        $tsIp = [string](& $TsExe ip -4 | Select-Object -First 1)
        $tsDns = ''
        try { $tsDns = ([string](& $TsExe status --json | ConvertFrom-Json).Self.DNSName).TrimEnd('.') } catch { }
        $where = "Этот ПК в Tailscale: $TsName  $tsIp  $tsDns"
        $how   = "ssh $UserName@$TsName  (только по ключу)"
        }

        if (-not (Get-NetTCPConnection -LocalPort $port -State Listen -ErrorAction SilentlyContinue)) {
            Stop-WithError "OpenSSH не слушает порт $port."
        }

        $S.complete = $true; Save-State
        Write-Info ''
        Write-Info '=== Готово ===' 'Green'
        Write-Info $where 'Green'
        Write-Info "Claude входит так:   $how" 'Green'
        Write-Info "Всё удалится само:   $($deadline.ToString('dd.MM.yyyy HH:mm'))" 'Green'
        Write-Info 'Удалить раньше:      Start-ScheduledTask ClaudeAccess-Cleanup' 'Green'
        Write-Info 'Ещё 5 часов:         запусти ту же строку ещё раз' 'Green'
        Write-Info 'Окно можно закрыть.' 'Green'
    } catch {
        Write-Host ''
        Write-Host "ОШИБКА: $($_.Exception.Message)" -ForegroundColor Red
        if ($rollback -and (Test-Path $RemovePath)) {
            Copy-Item $LogFile (Join-Path $env:windir 'Temp\ClaudeAccess-setup.log') -Force -ErrorAction SilentlyContinue
            Write-Host 'Откатываю всё, что успел поставить...' -ForegroundColor Yellow
            & $PsExe -NoProfile -ExecutionPolicy Bypass -File $RemovePath
            Write-Host 'Откат закончен: на ПК ничего не осталось.' -ForegroundColor Yellow
        }
        Write-Host 'Пришли Claude текст ошибки выше.' -ForegroundColor Yellow
    }
}

Install-ClaudeAccess
