# Ждёт, пока за тестовым ПК нажмут Ctrl+Alt+1 (в state.txt станет 1).
# Выход 0 — можно продолжать; 1 — время вышло, всё ещё стоп (запустить ещё раз).
param([int]$MaxMinutes = 50)
[Console]::OutputEncoding = [Text.Encoding]::UTF8
$f = Join-Path $PSScriptRoot 'state.txt'
$end = (Get-Date).AddMinutes($MaxMinutes)
while ((Get-Date) -lt $end) {
    $lines = @(Get-Content $f -Encoding UTF8 -ErrorAction SilentlyContinue)
    if (-not (Test-Path $f) -or $lines[0] -eq '1') { "ПРОДОЛЖАЮ: $($lines[1])"; exit 0 }
    Start-Sleep -Seconds 2
}
"ВСЁ ЕЩЁ СТОП (ждал $MaxMinutes мин)"
exit 1
