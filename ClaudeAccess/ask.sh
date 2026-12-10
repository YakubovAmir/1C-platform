#!/usr/bin/env bash
# «Вопрос — ответ» с тестовым ПК: Амир жмёт Ctrl+Alt+Q, вставляет вопрос (текст или скриншот), жмёт Ctrl+Alt+Q
# ещё раз — Claude отвечает в Блокнот на ПК. На ПК работает ask-agent.ps1 (ставит --install), команды идут через
# tpc.sh — с паузой Ctrl+Alt+0.
#
#   bash ask.sh --install          поставить помощника тому, кто за ПК (после входа по SSH)
#   bash ask.sh --wait [мин]       ждать новый вопрос (запускать в фоне); выход 0 — есть, 3 — не пришёл, 4 — помощник выключен
#   bash ask.sh --get DIR          забрать новые вопросы в DIR/ask-ЧЧММСС, напечатать пути к файлам
#   bash ask.sh --answer FILE      отправить ответ: на ПК он сам откроется в Блокноте поверх окон
#   bash ask.sh --stop             выключить помощника
#
# Хост — TPC_HOST, как у tpc.sh: testpc (А), testpc-b-out (Б), имя@testpc-c-out (В).
# Проверка без SSH: ASK_LOCAL=<папка помощника> — «ПК» становится этот компьютер (кроме --install).
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
HOST="${TPC_HOST:-testpc}"

if [ -n "${ASK_LOCAL:-}" ]; then
  BASE="\$b = '$ASK_LOCAL'; "
  run()   { powershell.exe -NoProfile -ExecutionPolicy Bypass -EncodedCommand "$(printf '%s' "[Console]::OutputEncoding=[Text.Encoding]::UTF8; \$ProgressPreference='SilentlyContinue'; $1" | iconv -f UTF-8 -t UTF-16LE | base64 -w0)"; }
  put()   { cp "$1" "$HOME/$2"; }
  fetch() { cp -r "$HOME/$1" "$2"; }
else
  # Папка помощника на ПК: А/Б — ProgramData, В — LOCALAPPDATA того, кто за ПК (он же пользователь SSH)
  BASE='$b = Join-Path $env:ProgramData "ClaudeAccess\ask"; if (-not (Test-Path $b)) { $b = Join-Path $env:LOCALAPPDATA "ClaudeAccessUser\ask" }; '
  run()   { bash "$HERE/tpc.sh" "$1"; }
  put()   { scp -q -o BatchMode=yes "$1" "$HOST:$2"; }
  fetch() { scp -q -r -o BatchMode=yes "$HOST:$1" "$2"; }
fi

bom() { # копия файла с BOM (PowerShell 5.1 и старый Блокнот иначе не узнают UTF-8); печатает путь
  local t; t=$(mktemp)
  if [ "$(head -c 3 "$1" | od -An -tx1 | tr -d ' ')" = "efbbbf" ]; then cat "$1" > "$t"; else { printf '\xEF\xBB\xBF'; cat "$1"; } > "$t"; fi
  echo "$t"
}

case "${1:-}" in
  --install)
    shift
    [ -z "${ASK_LOCAL:-}" ] || { echo "ask.sh: --install только на тестовом ПК" >&2; exit 2; }
    a=$(bom "$HERE/ask-agent.ps1"); i=$(bom "$HERE/ask-install.ps1")
    put "$a" ask-agent.ps1 && put "$i" ask-install.ps1; rc=$?
    rm -f "$a" "$i"; [ $rc -eq 0 ] || exit $rc
    run "try { & (Join-Path \$HOME 'ask-install.ps1') $*; \$c = \$LASTEXITCODE } catch { \$_; \$c = 1 } finally { Remove-Item (Join-Path \$HOME 'ask-*.ps1') -ErrorAction SilentlyContinue }; exit \$c"
    ;;
  --wait)
    min="${2:-50}"
    run "${BASE}\$end = (Get-Date).AddMinutes($min); while (\$true) { if (-not (Test-Path \$b) -or (Test-Path (Join-Path \$b 'quit'))) { 'помощник выключен'; exit 4 }; \$n = @(Get-ChildItem (Join-Path \$b 'in') -File -ErrorAction SilentlyContinue | Where-Object { \$_.Extension -in '.png', '.txt' }).Count; if (\$n) { \"вопросов: \$n\"; exit 0 }; if ((Get-Date) -ge \$end) { 'вопросов нет'; exit 3 }; Start-Sleep -Seconds 1 }"
    ;;
  --get)
    dir="${2:?куда класть: bash ask.sh --get DIR}"
    # Копировать (не переносить): перенесённый файл унёс бы права старой папки
    run "${BASE}\$t = Join-Path \$HOME 'ask-in'; Remove-Item \$t -Recurse -Force -ErrorAction SilentlyContinue; New-Item -ItemType Directory \$t -Force | Out-Null; \$done = Join-Path \$b 'in\\done'; New-Item -ItemType Directory \$done -Force | Out-Null; foreach (\$f in @(Get-ChildItem (Join-Path \$b 'in') -File | Where-Object { \$_.Extension -in '.png', '.txt' } | Sort-Object Name)) { Copy-Item \$f.FullName \$t; Move-Item \$f.FullName \$done -Force }" >/dev/null || exit $?
    dest="$dir/ask-$(date +%H%M%S)"
    mkdir -p "$dir"
    fetch ask-in "$dest" || exit $?
    run "Remove-Item (Join-Path \$HOME 'ask-in') -Recurse -Force -ErrorAction SilentlyContinue" >/dev/null
    ls -1 "$dest" | sed "s|^|$dest/|"
    ;;
  --answer)
    file="${2:?какой файл: bash ask.sh --answer FILE}"
    t=$(bom "$file"); put "$t" ask-answer.txt; rc=$?; rm -f "$t"; [ $rc -eq 0 ] || exit $rc
    # Copy-Item, а не Move-Item: файл должен получить права папки ответов, иначе тот, кто за ПК, его не откроет
    run "${BASE}\$src = Join-Path \$HOME 'ask-answer.txt'; \$n = @(Get-ChildItem (Join-Path \$b 'answers'), (Join-Path \$b 'out') -File -Filter *.txt -ErrorAction SilentlyContinue).Count + 1; \$d = Join-Path \$b ('out\\Ответ ' + \$n + '.txt'); Copy-Item \$src (\$d + '.part') -Force; Remove-Item \$src -Force; Move-Item (\$d + '.part') \$d -Force; 'отправлен: Ответ ' + \$n"
    ;;
  --stop)
    run "${BASE}New-Item (Join-Path \$b 'quit') -ItemType File -Force | Out-Null; 'помощник выключится через пару секунд'"
    ;;
  ''|-h|--help)
    sed -n '2,13p' "$0"
    ;;
  *)
    echo "ask.sh: не знаю «$1» — см. bash ask.sh --help" >&2; exit 2
    ;;
esac
