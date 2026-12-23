---
name: gestures
description: "Жесты с тачпада MateBook на Mac без форка RustDesk: две программы, UDP через Tailscale, право «Универсальный доступ», ловушки Windows и RustDesk"
metadata:
  type: project
---
# Жесты

- **MateBook:** `gestures/windows/RdGestures.cs` читает касания (Raw Input). Впереди сеанс RustDesk — жест уходит на Mac, иначе повторяет стандартный жест Windows. Ставит `install.ps1`, папка `%LOCALAPPDATA%\RdGestures`, журнал `gestures.log` там же, автозапуск — задача планировщика `RdGestures`.
- **Mac:** `gestures/mac/mac-gestures.m`, приложение `~/Applications/Mac Gestures.app`. Ставит `gestures/mac/autostart.sh on`, журнал `~/Library/Logs/mac-gestures.log`. Слушает UDP 21190 только на адресе Tailscale и только от адресов из `~/.config/mac-screen/laptops`.

## Что неочевидно

- Жесты Windows тремя и четырьмя пальцами выключаются только в её «Параметрах», из реестра на ходу они не меняются. Программа берёт жест, если в реестре стоит `ThreeFingerSlideEnabled` / `FourFingerSlideEnabled` = 0, иначе он сработал бы дважды.
- RustDesk выбрасывает прокрутку, если между двумя пальцами хоть немного изменилось расстояние (`flutter/lib/models/input_model.dart#onPointerPanZoomUpdate`). Поэтому прокрутку делаем сами, а такую же от RustDesk приёмник убирает (`mac-gestures.m#onScroll`). Колесо мыши не трогается.
- Палец на тачпаде может на миг потеряться: движение считается от кадра к кадру по общим пальцам, а не от начальной точки.
- Выдача права не доходит до работающего процесса: в ожидании приёмник перезапускается каждые 10 секунд.
- Приёмник подписан сертификатом Apple Development, если он есть: право сохраняется между сборками. Без сертификата его надо выдавать заново.

## Состояние на 23.12.2026

Щипок, листание программ и свайп вверх проверены вживую. Прокрутка с инерцией, строки в Alt+Tab и сохранение права после пересборки ещё не проверены.
