# Ставит клавиши паузы Claude (Ctrl+Alt+0 / Ctrl+Alt+1) тому, кто сидит за тестовым ПК.
# Запускает Claude по SSH сразу после входа: bash ClaudeAccess/tpc.sh --install
# Рядом должны лежать pause-keys.ps1 и pause-wait.ps1. Повторный запуск ставит заново.
param([switch]$NoModifiers)
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [Text.Encoding]::UTF8
$Dir = Join-Path $env:ProgramData 'ClaudeAccess'
$K   = Join-Path $Dir 'keys'
if (-not (Test-Path $Dir)) { throw "Нет $Dir — ClaudeAccess на этом ПК не стоит." }

# Кто сидит за ПК: владельцы explorer.exe, кроме самого Claude
$users = @(Get-CimInstance Win32_Process -Filter "Name='explorer.exe'" | ForEach-Object {
    $o = Invoke-CimMethod -InputObject $_ -MethodName GetOwner
    if ($o.ReturnValue -eq 0 -and $o.User -ne $env:USERNAME) { "$($o.Domain)\$($o.User)" }
} | Sort-Object -Unique)
if (-not $users) { 'За ПК никто не вошёл в Windows — клавиши ставить некому. Попроси войти и запусти снова.'; exit 2 }

# Прошлая установка: попросить выйти, убрать задания
if (Test-Path $K) { New-Item (Join-Path $K 'quit') -ItemType File -Force | Out-Null; Start-Sleep -Seconds 3 }
Get-ScheduledTask -TaskName 'ClaudeAccess-Keys*' -ErrorAction SilentlyContinue | Unregister-ScheduledTask -Confirm:$false
Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" |
    Where-Object { $_.CommandLine -like '*ClaudeAccess\keys\pause-keys.ps1*' } |
    ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
if (Test-Path $K) { Remove-Item $K -Recurse -Force }

# Папка keys: как ClaudeAccess (SYSTEM и администраторы) + запись тем, кто за ПК.
# Уборка (SYSTEM) отсюда ничего не запускает.
New-Item -ItemType Directory -Path $K -Force | Out-Null
foreach ($u in $users) {
    $sid = (New-Object Security.Principal.NTAccount $u).Translate([Security.Principal.SecurityIdentifier]).Value
    & icacls.exe $K /grant "*${sid}:(OI)(CI)M" | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "icacls не дал права $u на $K" }
}
Copy-Item (Join-Path $PSScriptRoot 'pause-keys.ps1'), (Join-Path $PSScriptRoot 'pause-wait.ps1') $K -Force
[IO.File]::WriteAllText((Join-Path $K 'state.txt'), "1`r`n$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') установка`r`n", (New-Object Text.UTF8Encoding $false))

# Уборка через 5 часов: сначала попросить выйти (значок у часов исчезнет), потом добить и снять задания
$extra = Join-Path $Dir 'cleanup-extra.ps1'
$mark  = '# ClaudeAccess-Keys: pause keys Ctrl+Alt+0/1'
if (-not ((Test-Path $extra) -and (Select-String -Path $extra -SimpleMatch $mark -Quiet))) {
    Add-Content -Path $extra -Encoding ASCII -Value @(
        $mark
        'New-Item "$env:ProgramData\ClaudeAccess\keys\quit" -ItemType File -Force -ErrorAction SilentlyContinue | Out-Null; Start-Sleep -Seconds 3'
        'Get-ScheduledTask -TaskName ''ClaudeAccess-Keys*'' -ErrorAction SilentlyContinue | Unregister-ScheduledTask -Confirm:$false'
        'Get-CimInstance Win32_Process -Filter "Name=''powershell.exe''" | Where-Object { $_.CommandLine -like ''*ClaudeAccess\keys\pause-keys.ps1*'' } | ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }'
    )
}

# Задание на каждого, кто за ПК: запуск сейчас и при каждом его входе в Windows, в его сеансе, без прав администратора
$i = 0
foreach ($u in $users) {
    $i++
    $arg = "-NoProfile -Sta -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$K\pause-keys.ps1`""
    if ($NoModifiers) { $arg += ' -NoModifiers' }
    $task = "ClaudeAccess-Keys-$i"
    Register-ScheduledTask -TaskName $task -Force `
        -Action (New-ScheduledTaskAction -Execute 'powershell.exe' -Argument $arg) `
        -Trigger (New-ScheduledTaskTrigger -AtLogOn -User $u) `
        -Principal (New-ScheduledTaskPrincipal -UserId $u -LogonType Interactive -RunLevel Limited) `
        -Settings (New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
                   -ExecutionTimeLimit ([TimeSpan]::Zero) -MultipleInstances IgnoreNew) | Out-Null
    Start-ScheduledTask -TaskName $task
    "Задание $task — для $u"
}

# Проверка: дождаться строки OK или ERROR от каждого
$log = Join-Path $K 'listener.log'
for ($t = 0; $t -lt 20; $t++) {
    $text = @(Get-Content $log -Encoding UTF8 -ErrorAction SilentlyContinue)
    if (@($text | Where-Object { $_ -match ' (OK|ERROR): ' }).Count -ge $users.Count) { break }
    Start-Sleep -Seconds 1
}
$text
$procs = @(Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" |
    Where-Object { $_.CommandLine -like '*ClaudeAccess\keys\pause-keys.ps1*' })
"Работает: $($procs.Count) (сеансы: $(($procs | ForEach-Object SessionId) -join ', '))"
if ($procs.Count -lt $users.Count -or -not ($text -match ' OK: ')) { exit 1 }
