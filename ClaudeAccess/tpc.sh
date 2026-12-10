#!/usr/bin/env bash
# Команды Claude на тестовом ПК — с паузой с клавиатуры этого ПК:
# Ctrl+Alt+0 — стоп, Ctrl+Alt+1 — продолжать (ставит --install, см. README, раздел «Пауза»).
#
#   bash tpc.sh --install            поставить клавиши паузы — сразу после входа по SSH
#   bash tpc.sh 'код PowerShell'     выполнить код; на паузе не выполняет и выходит с кодом 75
#   bash tpc.sh -f файл.ps1 [арг…]   скопировать скрипт на ПК и выполнить так же
#   bash tpc.sh --state              состояние: первая строка 1 — работать, 0 — стоп
#   bash tpc.sh --wait               ждать Ctrl+Alt+1 (запускать в фоне); выход 0 — продолжать
#
# Хост — TPC_HOST (по умолчанию testpc; вариант Б — testpc-b или testpc-b-out).
set -uo pipefail
HOST="${TPC_HOST:-testpc}"
KEYS="${TPC_KEYS:-C:\\ProgramData\\ClaudeAccess\\keys}"
HERE="$(cd "$(dirname "$0")" && pwd)"
SSH=(ssh -o ServerAliveInterval=30 -o BatchMode=yes)
SCP=(scp -q -o BatchMode=yes)
PRE='[Console]::OutputEncoding=[Text.Encoding]::UTF8; $ProgressPreference="SilentlyContinue"; '
GATE="\$s='$KEYS\\state.txt'; if ((Test-Path \$s) -and ((Get-Content \$s -TotalCount 1) -eq '0')) { 'ПАУЗА: за ПК нажали Ctrl+Alt+0, команда не выполнялась. Ждать: bash tpc.sh --wait (в фоне).'; exit 75 }; "

ps() { # $1 — код PowerShell; передаётся как -EncodedCommand (на ПК может открываться cmd)
  local b64
  b64=$(printf '%s' "$1" | iconv -f UTF-8 -t UTF-16LE | base64 -w0)
  if [ "${#b64}" -gt 7500 ]; then echo "tpc.sh: код длинный для командной строки — положи в файл и вызови -f" >&2; return 2; fi
  "${SSH[@]}" "$HOST" "powershell -NoProfile -ExecutionPolicy Bypass -EncodedCommand $b64"
}

case "${1:-}" in
  --install)
    shift
    "${SCP[@]}" "$HERE/pause-keys.ps1" "$HERE/pause-wait.ps1" "$HERE/pause-install.ps1" "$HOST:" || exit $?
    ps "${PRE}try { & (Join-Path \$HOME 'pause-install.ps1') $*; \$c = \$LASTEXITCODE } catch { \$_; \$c = 1 } finally { Remove-Item (Join-Path \$HOME 'pause-*.ps1') -ErrorAction SilentlyContinue }; exit \$c"
    ;;
  --state)
    ps "${PRE}Get-Content '$KEYS\\state.txt' -Encoding UTF8 -ErrorAction SilentlyContinue"
    ;;
  --wait)
    shift
    "${SSH[@]}" "$HOST" "powershell -NoProfile -ExecutionPolicy Bypass -File \"$KEYS\\pause-wait.ps1\" $*"
    ;;
  -f)
    file="$2"; shift 2
    tmp=$(mktemp)
    # PowerShell 5.1 читает .ps1 без BOM не как UTF-8: добавить BOM, если его нет
    if [ "$(head -c 3 "$file" | od -An -tx1 | tr -d ' ')" = "efbbbf" ]; then cat "$file" > "$tmp"; else { printf '\xEF\xBB\xBF'; cat "$file"; } > "$tmp"; fi
    "${SCP[@]}" "$tmp" "$HOST:tpc-run.ps1"; rc=$?; rm -f "$tmp"; [ $rc -eq 0 ] || exit $rc
    ps "${PRE}${GATE}& (Join-Path \$HOME 'tpc-run.ps1') $*; exit \$LASTEXITCODE"
    ;;
  ''|-h|--help)
    sed -n '2,12p' "$0"
    ;;
  *)
    ps "${PRE}${GATE}$*"
    ;;
esac
