# Собирает «Каталог условий.md» для команды /задача чата (chat.ps1): по каждой задаче из справочников
# (Разбор/Ответы) — код, файл, раздел и начало условия. По каталогу Claude узнаёт задачу по условию с экзамена,
# потом чат скачивает из репозитория решение этой задачи. Пересобрать после правки справочников:
#   powershell -ExecutionPolicy Bypass -File ClaudeAccess\catalog.ps1
# и отправить каталог на GitHub (чат берёт его из ветки main).
param(
    [string]$Dir = (Join-Path (Split-Path -Parent $PSScriptRoot) 'Разбор\Ответы'),
    [int]$Max = 1200          # сколько символов условия брать в каталог (целыми строками)
)
$ErrorActionPreference = 'Stop'
$utf8 = New-Object Text.UTF8Encoding $false

# Условие: строки после «### 1. Условие» до следующего заголовка; без **, у таблиц — только строка заголовка
function Get-Condition([string[]]$Lines, [int]$From) {
    $out = New-Object Collections.Generic.List[string]
    $inTable = $false
    for ($i = $From; $i -lt $Lines.Count; $i++) {
        $l = $Lines[$i]
        if ($l -match '^#{2,3} ') { break }
        $l = ($l -replace '\*\*', '').TrimEnd()
        if ($l -match '^\s*\|') {
            if ($l -match '^\s*\|[\s|:-]+\|\s*$') { continue }      # |---|---|
            if ($inTable) { continue }
            $inTable = $true
        } else { $inTable = $false }
        if (-not $l.Trim()) { continue }
        if ($l -match '^\s*`[^`]+`\.?\s*$') { continue }                  # ссылка на строки исходника условия
        $out.Add($l)
    }
    $text = ''
    foreach ($l in $out) {
        if ($text.Length + $l.Length + 1 -gt $Max -and $text) { $text += "…`n"; break }
        $text += $l + "`n"
    }
    $text.TrimEnd()
}

$tasks = New-Object Collections.Generic.List[object]
$files = @(Get-ChildItem -LiteralPath $Dir -Filter '*.md' | Where-Object { $_.Name -match '^(Билет \d{2}|Доп )' } | Sort-Object Name)
foreach ($f in $files) {
    $lines = [IO.File]::ReadAllLines($f.FullName, [Text.Encoding]::UTF8)
    if ($f.Name -match '^Билет (\d{2})\.md$') {
        $nn = $Matches[1]
        for ($i = 0; $i -lt $lines.Count; $i++) {
            if ($lines[$i] -notmatch '^## (ОУ|БУ|СПР|УФ|БП)\b(.*)$') { continue }
            $kind = $Matches[1]; $rest = $Matches[2]
            $j = $i + 1
            while ($j -lt $lines.Count -and $lines[$j] -notmatch '^### 1\. Условие' -and $lines[$j] -notmatch '^## ') { $j++ }
            if ($j -ge $lines.Count -or $lines[$j] -notmatch '^### 1\. Условие') { throw "$($f.Name): у раздела «$($lines[$i])» нет «### 1. Условие»" }
            $tasks.Add([pscustomobject]@{ Id = "Б$nn-$kind"; Title = "Билет $nn, $kind$rest"; File = $f.Name; Section = $lines[$i]
                                          Text = (Get-Condition $lines ($j + 1)) })
        }
    } elseif ($lines[0] -match '^# (Доп\. задача (ОУ|БУ|СПР|УФ) № (\d+) «[^»]+»)') {
        $title = $Matches[1]; $id = "Доп-$($Matches[2])$($Matches[3])"
        $j = 0
        while ($j -lt $lines.Count -and $lines[$j] -notmatch '^### 1\. Условие') { $j++ }
        if ($j -ge $lines.Count) { throw "$($f.Name): нет «### 1. Условие»" }
        $tasks.Add([pscustomobject]@{ Id = $id; Title = $title; File = $f.Name; Section = 'весь файл'; Text = (Get-Condition $lines ($j + 1)) })
    } else { throw "$($f.Name): не понял первую строку «$($lines[0])»" }
}

$dup = $tasks | Group-Object Id | Where-Object Count -gt 1
if ($dup) { throw "Повторяются коды: $(($dup | ForEach-Object Name) -join ', ')" }
$empty = $tasks | Where-Object { -not $_.Text }
if ($empty) { throw "Пустое условие: $(($empty | ForEach-Object Id) -join ', ')" }

$sb = New-Object Text.StringBuilder
[void]$sb.AppendLine('# Каталог условий задач (для команды /задача в чате ClaudeAccess)')
[void]$sb.AppendLine('')
[void]$sb.AppendLine('Собран скриптом `ClaudeAccess/catalog.ps1` из справочников этой папки — руками не править, а пересобрать.')
[void]$sb.AppendLine("В каждой записи: код задачи в квадратных скобках, файл справочника и раздел, затем начало условия (до $Max символов; у таблиц-образцов — только строка заголовков). Задач: $($tasks.Count).")
foreach ($t in $tasks) {
    [void]$sb.AppendLine('')
    [void]$sb.AppendLine("[$($t.Id)] $($t.Title)")
    [void]$sb.AppendLine("файл: $($t.File) | раздел: $($t.Section)")
    [void]$sb.AppendLine($t.Text)
}
$out = Join-Path $Dir 'Каталог условий.md'
[IO.File]::WriteAllText($out, $sb.ToString().Replace("`r`n", "`n"), $utf8)
"Каталог: $out — задач $($tasks.Count), символов $($sb.Length)"
$tasks | Group-Object { $_.Id -replace '^Б\d{2}-|^Доп-|\d+$', '' } | ForEach-Object { "  $($_.Name): $($_.Count)" }
