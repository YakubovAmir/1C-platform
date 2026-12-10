# Ставит помощника «вопрос — ответ» (ask-agent.ps1) тому, кто сидит за тестовым ПК.
# Запускает Claude по SSH: bash ClaudeAccess/ask.sh --install. Рядом должен лежать ask-agent.ps1.
# Повторный запуск ставит заново. Помощник сам выходит через $Hours часов и снимает своё задание.
param([int]$Hours = 5)
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [Text.Encoding]::UTF8

# А и Б: Claude входит отдельным пользователем claude, общая папка в ProgramData.
# В (без прав администратора): Claude входит тем же пользователем, что сидит за ПК, — папка в его LOCALAPPDATA.
$pd = Join-Path $env:ProgramData 'ClaudeAccess'
$Shared = Test-Path $pd
$Base = if ($Shared) { Join-Path $pd 'ask' } else { Join-Path $env:LOCALAPPDATA 'ClaudeAccessUser\ask' }

# Кто сидит за ПК: владельцы explorer.exe
$owners = @(Get-CimInstance Win32_Process -Filter "Name='explorer.exe'" | ForEach-Object {
    $o = Invoke-CimMethod -InputObject $_ -MethodName GetOwner
    if ($o.ReturnValue -eq 0) { [pscustomobject]@{ User = $o.User; Full = "$($o.Domain)\$($o.User)" } }
})
$sel = if ($Shared) { $owners | Where-Object { $_.User -ne $env:USERNAME } } else { $owners | Where-Object { $_.User -eq $env:USERNAME } }
$users = @($sel | ForEach-Object Full | Sort-Object -Unique)
if (-not $users) { 'За ПК никто не вошёл в Windows — помощника ставить некому. Попроси войти и запусти снова.'; exit 2 }

# Прошлая установка: попросить выйти, убрать задания и процессы
if (Test-Path $Base) { New-Item (Join-Path $Base 'quit') -ItemType File -Force | Out-Null; Start-Sleep -Seconds 3 }
Get-ScheduledTask -TaskName 'ClaudeAccess-Ask*' -ErrorAction SilentlyContinue | Unregister-ScheduledTask -Confirm:$false -ErrorAction SilentlyContinue
Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" |
    Where-Object { $_.CommandLine -like '*\ask\ask-agent.ps1*' } |
    ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
if (Test-Path $Base) { Remove-Item $Base -Recurse -Force }

New-Item -ItemType Directory -Path $Base -Force | Out-Null
if ($Shared) {
    foreach ($u in $users) {
        $sid = (New-Object Security.Principal.NTAccount $u).Translate([Security.Principal.SecurityIdentifier]).Value
        & icacls.exe $Base /grant "*${sid}:(OI)(CI)M" | Out-Null
        if ($LASTEXITCODE -ne 0) { throw "icacls не дал права $u на $Base" }
    }
    # Уборка через 5 часов (общая уборка ClaudeAccess)
    $extra = Join-Path $pd 'cleanup-extra.ps1'
    $mark  = '# ClaudeAccess-Ask: helper question/answer'
    if (-not ((Test-Path $extra) -and (Select-String -Path $extra -SimpleMatch $mark -Quiet))) {
        Add-Content -Path $extra -Encoding ASCII -Value @(
            $mark
            'New-Item "$env:ProgramData\ClaudeAccess\ask\quit" -ItemType File -Force -ErrorAction SilentlyContinue | Out-Null; Start-Sleep -Seconds 3'
            'Get-ScheduledTask -TaskName ''ClaudeAccess-Ask*'' -ErrorAction SilentlyContinue | Unregister-ScheduledTask -Confirm:$false'
            'Get-CimInstance Win32_Process -Filter "Name=''powershell.exe''" | Where-Object { $_.CommandLine -like ''*\ask\ask-agent.ps1*'' } | ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }'
            'Remove-Item "$env:ProgramData\ClaudeAccess\ask" -Recurse -Force -ErrorAction SilentlyContinue'
        )
    }
}
Copy-Item (Join-Path $PSScriptRoot 'ask-agent.ps1') $Base -Force

# Задание на каждого, кто за ПК: запуск сейчас, в его сеансе, без прав администратора
# Windows 11 и Server 2025 открывают консоль в Windows Terminal, и -WindowStyle Hidden её не прячет: окно видно,
# его закрывают — и помощник умирает (код 0xC000013A). conhost --headless (Windows 10 1809+) не показывает окна вовсе.
$headless = [Environment]::OSVersion.Version.Build -ge 17763
$i = 0
foreach ($u in $users) {
    $i++
    $task = "ClaudeAccess-Ask-$i"
    $arg = "-NoProfile -Sta -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$Base\ask-agent.ps1`" -ExitAfterSeconds $($Hours * 3600) -TaskName $task"
    $act = if ($headless) { New-ScheduledTaskAction -Execute 'conhost.exe' -Argument "--headless powershell.exe $arg" }
           else { New-ScheduledTaskAction -Execute 'powershell.exe' -Argument $arg }
    Register-ScheduledTask -TaskName $task -Force `
        -Action $act `
        -Principal (New-ScheduledTaskPrincipal -UserId $u -LogonType Interactive -RunLevel Limited) `
        -Settings (New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
                   -ExecutionTimeLimit ([TimeSpan]::Zero) -MultipleInstances IgnoreNew) | Out-Null
    Start-ScheduledTask -TaskName $task
    "Задание $task — для $u"
}

# Проверка: дождаться строки OK от помощника
$log = Join-Path $Base 'agent.log'
function Test-Ok { (Test-Path $log) -and (Select-String -Path $log -Pattern ' OK: ' -Quiet) }
for ($t = 0; $t -lt 20; $t++) {
    if (Test-Ok) { break }
    Start-Sleep -Seconds 1
}
if (Test-Path $log) { Get-Content $log -Encoding UTF8 }
$procs = @(Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" |
    Where-Object { $_.CommandLine -like '*\ask\ask-agent.ps1*' })
"Работает: $($procs.Count) (сеансы: $(($procs | ForEach-Object SessionId) -join ', ')); папка: $Base"
if ($procs.Count -lt 1 -or -not (Test-Ok)) { exit 1 }
