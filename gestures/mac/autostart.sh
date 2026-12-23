#!/bin/bash
# Приёмник жестов: on собирает и ставит в автозапуск, off убирает, status показывает состояние
DIR="$(cd "$(dirname "$0")" && pwd)"; NAME=local.mac-gestures
# Оформлено приложением, чтобы его было видно в списке «Универсального доступа»
APP="$HOME/Applications/Mac Gestures.app"; BIN="$APP/Contents/MacOS/mac-gestures"; TMP="$(mktemp -d)"
PLIST="$HOME/Library/LaunchAgents/$NAME.plist"; LOG="$HOME/Library/Logs/mac-gestures.log"; DOMAIN="gui/$(id -u)"
case "$1" in
  on)
    mkdir -p "$(dirname "$BIN")" "$(dirname "$PLIST")"
    clang -O2 -fobjc-arc -framework Foundation -framework AppKit "$DIR/mac-gestures.m" -o "$TMP/mac-gestures" || exit 1
    launchctl bootout "$DOMAIN/$NAME" 2>/dev/null; sleep 1
    mv "$TMP/mac-gestures" "$BIN"
    cat > "$APP/Contents/Info.plist" <<X
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>$NAME</string>
<key>CFBundleName</key><string>Mac Gestures</string>
<key>CFBundleExecutable</key><string>mac-gestures</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>LSUIElement</key><true/>
</dict></plist>
X
    codesign -s - -f "$APP" 2>/dev/null
    # Право от прошлой сборки к новой не подходит, а запись в списке мешает: убираем её
    /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$APP"
    tccutil reset Accessibility "$NAME" >/dev/null 2>&1
    cat > "$PLIST" <<X
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>Label</key><string>$NAME</string>
<key>ProgramArguments</key><array><string>$BIN</string></array>
<key>RunAtLoad</key><true/><key>KeepAlive</key><true/>
<key>ProcessType</key><string>Interactive</string>
<key>LimitLoadToSessionType</key><string>Aqua</string>
<key>StandardOutPath</key><string>$LOG</string><key>StandardErrorPath</key><string>$LOG</string>
</dict></plist>
X
    launchctl bootstrap "$DOMAIN" "$PLIST" && echo "приёмник включён, журнал: $LOG"
    echo "После каждой пересборки macOS просит «Универсальный доступ» заново" ;;
  off) launchctl bootout "$DOMAIN/$NAME" 2>/dev/null; rm -f "$PLIST"; echo "приёмник выключен" ;;
  status) launchctl print "$DOMAIN/$NAME" 2>/dev/null | grep -E '^\s*(state|pid) =' || echo "выключен"; tail -8 "$LOG" 2>/dev/null ;;
  *) echo "использование: autostart.sh on | off | status"; exit 1 ;;
esac
