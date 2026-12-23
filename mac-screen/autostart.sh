#!/bin/bash
# Автозапуск слежения за ноутбуком: on включает, off выключает, status показывает состояние
DIR="$(cd "$(dirname "$0")" && pwd)"
NAME=local.mac-screen
# Рабочая копия лежит вне «Документов»: иначе macOS спрашивает доступ к папке после каждой сборки
BIN="$HOME/Library/Application Support/mac-screen/mac-screen"
PLIST="$HOME/Library/LaunchAgents/$NAME.plist"
LOG="$HOME/Library/Logs/mac-screen.log"
DOMAIN="gui/$(id -u)"

# Выгружает слежение и ждёт, пока процессы завершатся и вернут монитор
stop() {
  launchctl bootout "$DOMAIN/$NAME" 2>/dev/null
  for _ in $(seq 1 30); do pgrep -f 'mac-screen (watch|run 0)' >/dev/null || return 0; sleep 0.5; done
}

case "$1" in
  on)
    [ -x "$DIR/mac-screen" ] || "$DIR/build.sh" || exit 1
    stop; mkdir -p "$(dirname "$PLIST")" "$(dirname "$BIN")"
    # Замена через mv: файл работающей программы перезаписывать на месте нельзя
    cp "$DIR/mac-screen" "$BIN.new" && mv "$BIN.new" "$BIN" || exit 1
    # AbandonProcessGroup: если слежение упадёт, macOS не должна убить дочерний процесс — он вернёт монитор
    cat > "$PLIST" <<X
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>Label</key><string>$NAME</string>
<key>ProgramArguments</key><array><string>$BIN</string><string>watch</string></array>
<key>RunAtLoad</key><true/>
<key>KeepAlive</key><true/>
<key>AbandonProcessGroup</key><true/>
<key>ProcessType</key><string>Interactive</string>
<key>LimitLoadToSessionType</key><string>Aqua</string>
<key>StandardOutPath</key><string>$LOG</string>
<key>StandardErrorPath</key><string>$LOG</string>
</dict></plist>
X
    launchctl bootstrap "$DOMAIN" "$PLIST" && echo "автозапуск включён, журнал: $LOG" ;;
  off) stop; rm -f "$PLIST"; "$DIR/mac-screen" state; echo "автозапуск выключен" ;;
  status) launchctl print "$DOMAIN/$NAME" 2>/dev/null | grep -E '^\s*(state|pid|runs) =' || echo "выключен"; tail -5 "$LOG" 2>/dev/null ;;
  *) echo "использование: autostart.sh on | off | status"; exit 1 ;;
esac
