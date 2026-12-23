// Приёмник жестов: получает команды с ноутбука по Tailscale и повторяет их на Mac.
#import <Foundation/Foundation.h>
#import <AppKit/AppKit.h>
#include <arpa/inet.h>
#include <ifaddrs.h>
#include <libproc.h>
#include <sys/socket.h>

static const int kPort = 21190;
// Коды клавиш macOS
enum { kTab = 48, kSpace = 49, kCmd = 55, kShift = 56, kLeft = 123, kRight = 124, kDown = 125, kUp = 126 };

/** Печатает строку с временем */
static void say(NSString *format, ...) {
  va_list a; va_start(a, format);
  NSString *s = [[NSString alloc] initWithFormat:format arguments:a]; va_end(a);
  NSDateFormatter *f = [NSDateFormatter new]; f.dateFormat = @"HH:mm:ss.SSS";
  printf("%s %s\n", [f stringFromDate:[NSDate date]].UTF8String, s.UTF8String); fflush(stdout);
}

/** Отправляет нажатие или отпускание клавиши */
static void key(CGKeyCode code, bool down, CGEventFlags flags) {
  CGEventRef e = CGEventCreateKeyboardEvent(NULL, code, down);
  CGEventSetFlags(e, flags); CGEventPost(kCGHIDEventTap, e); CFRelease(e);
}

/** Какие из наших признаков (Ctrl, Fn) система считает зажатыми */
static CGEventFlags stuckFlags(void) {
  return CGEventSourceFlagsState(kCGEventSourceStateCombinedSessionState) & (kCGEventFlagMaskSecondaryFn | kCGEventFlagMaskControl);
}

/** Отпускает Fn и Ctrl: признаки из нашей стрелки macOS запоминает как зажатые клавиши, и буква Т/N открывает центр уведомлений */
static void releaseFlags(void) {
  // 63 — Fn, 59 — левый Ctrl
  const CGKeyCode codes[] = {63, 59};
  for (int i = 0; i < 2; i++) {
    CGEventRef e = CGEventCreateKeyboardEvent(NULL, codes[i], false);
    CGEventSetType(e, kCGEventFlagsChanged); CGEventSetFlags(e, 0); CGEventPost(kCGHIDEventTap, e); CFRelease(e);
  }
}

/** Нажимает Ctrl + стрелку: этими сочетаниями macOS управляет столами и Mission Control */
static void controlArrow(CGKeyCode code) {
  static CGEventSourceRef source = NULL; if (!source) source = CGEventSourceCreate(kCGEventSourceStatePrivate);
  // Без признака Fn система не узнаёт стрелки в своих сочетаниях
  CGEventFlags f = kCGEventFlagMaskControl | kCGEventFlagMaskSecondaryFn | kCGEventFlagMaskNumericPad;
  for (int down = 1; down >= 0; down--) {
    CGEventRef e = CGEventCreateKeyboardEvent(source, code, down);
    CGEventSetFlags(e, f); CGEventPost(kCGHIDEventTap, e); CFRelease(e);
  }
  releaseFlags();
}

static bool switching = false; static int switchSteps = 0;
/** Шаг по списку программ: Cmd держим зажатым до конца жеста, как при обычном Cmd+Tab */
static void appStep(int direction) {
  if (!switching) { key(kCmd, true, kCGEventFlagMaskCommand); switching = true; }
  switchSteps++;
  CGEventFlags f = kCGEventFlagMaskCommand | (direction < 0 ? kCGEventFlagMaskShift : 0);
  key(kTab, true, f); key(kTab, false, f);
}
/** Заканчивает выбор программы и отпускает Cmd */
static void appEnd(void) { if (switching) { key(kCmd, false, 0); switching = false; say(@"список программ: шагов %d", switchSteps); switchSteps = 0; } }

static bool zooming = false; static double zoomSum = 0; static int zoomCount = 0;
/** Отправляет системный жест масштаба. phase: 1 — начало, 2 — изменение, 4 — конец */
static void magnify(double delta, int phase) {
  // Полей жеста нет в открытых заголовках: 110 — вид (8 = масштаб), 113 — величина, 132 — фаза
  CGEventRef e = CGEventCreate(NULL);
  CGEventSetType(e, 29);
  CGEventSetIntegerValueField(e, 110, 8);
  CGEventSetDoubleValueField(e, 113, delta);
  CGEventSetIntegerValueField(e, 132, phase);
  CGEventPost(kCGSessionEventTap, e); CFRelease(e);
}
/** Имя активной программы для журнала */
static NSString *frontmostApp(void) {
  // Без цикла событий NSWorkspace отдаёт устаревшее значение, поэтому сначала обрабатываем накопившееся
  CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0, false);
  return NSWorkspace.sharedWorkspace.frontmostApplication.localizedName ?: @"?";
}
/** Заканчивает масштабирование */
static void zoomEnd(void) { if (zooming) { magnify(0, 4); zooming = false; say(@"масштаб: шагов %d, всего %+.2f, программа %@", zoomCount, zoomSum, frontmostApp()); zoomCount = 0; zoomSum = 0; } }

// Прокрутка двумя пальцами: сколько точек экрана приходится на ширину тачпада
static const double kPanScale = 1500;
static bool panning = false, gliding = false;
static double speedX = 0, speedY = 0, restX = 0, restY = 0, panTime = 0, panSumX = 0, panSumY = 0;
// Когда ноутбук последний раз касался тачпада двумя пальцами; читает и другой поток
static _Atomic double touchTime = 0;

/** Секунды с момента загрузки */
static double now(void) { return CFAbsoluteTimeGetCurrent(); }

/** Отправляет прокрутку. phase — палец на тачпаде (1, 2, 4), momentum — инерция (1, 2, 3) */
static void scroll(double dx, double dy, int phase, int momentum) {
  // Дробный остаток переносим дальше, иначе медленная прокрутка не двигается
  restX += dx; restY += dy; int ix = (int)restX, iy = (int)restY; restX -= ix; restY -= iy;
  if (!ix && !iy && (phase == 2 || momentum == 2)) return;
  CGEventRef e = CGEventCreateScrollWheelEvent(NULL, kCGScrollEventUnitPixel, 2, iy, ix);
  CGEventSetIntegerValueField(e, kCGScrollWheelEventScrollPhase, phase);
  CGEventSetIntegerValueField(e, kCGScrollWheelEventMomentumPhase, momentum);
  CGEventPost(kCGSessionEventTap, e); CFRelease(e);
}

/** Останавливает инерцию */
static void glideStop(void) { if (gliding) { scroll(0, 0, 0, 3); gliding = false; } }

/** Палец двигается: быстрое движение прокручивает дальше, как на тачпаде Mac */
static void panMove(double dx, double dy) {
  double t = now(), dt = fmin(fmax(t - panTime, 0.004), 0.05); panTime = t;
  double boost = 1 + fmin(sqrt(dx * dx + dy * dy) / dt / 1.5, 2);
  double px = dx * kPanScale * boost, py = dy * kPanScale * boost;
  // Скорость сглаживаем: по ней потом считается инерция
  speedX += (px / dt - speedX) * 0.35; speedY += (py / dt - speedY) * 0.35;
  panSumX += px; panSumY += py; scroll(px, py, 2, 0);
}

/** Пальцы подняты: заканчиваем прокрутку и запускаем инерцию */
static void panEnd(void) {
  if (!panning) return;
  panning = false; scroll(0, 0, 4, 0);
  say(@"прокрутка: x %+.0f y %+.0f, скорость %.0f, программа %@", panSumX, panSumY, hypot(speedX, speedY), frontmostApp());
  // Пальцы остановились до отрыва — инерции быть не должно
  if (now() - panTime < 0.06 && hypot(speedX, speedY) > 150) { gliding = true; panTime = now(); scroll(0, 0, 0, 1); }
}

/** Один шаг инерции, вызывается около 120 раз в секунду */
static void glide(void) {
  double t = now(), dt = t - panTime; if (dt < 0.004) return; panTime = t;
  double k = exp(-dt * 3.2); speedX *= k; speedY *= k;
  if (hypot(speedX, speedY) < 25) { glideStop(); return; }
  scroll(speedX * dt, speedY * dt, 0, 2);
}

/** Проверяет, что процесс — это RustDesk; ответ запоминает, вопрос задаётся на каждое событие */
static bool isRustDesk(pid_t pid) {
  static pid_t known = 0; static bool answer = false;
  if (pid != known) { char path[PROC_PIDPATHINFO_MAXSIZE] = ""; proc_pidpath(pid, path, sizeof path); known = pid; answer = strstr(path, "RustDesk.app") != NULL; }
  return answer;
}

// Alt+Tab с ноутбука: зажат ли Alt, открыт ли им список программ и когда был последний Tab
static bool altDown = false; static _Atomic bool altTab = false; static _Atomic double altTime = 0;

/** Превращает Alt+Tab с ноутбука в Cmd+Tab: сам Mac на Option+Tab ничего не делает. true — событие забрали */
static bool altTabKey(CGEventType type, CGEventRef e) {
  int64_t code = CGEventGetIntegerValueField(e, kCGKeyboardEventKeycode); CGEventFlags f = CGEventGetFlags(e);
  if (type == kCGEventFlagsChanged) {
    // 58 и 61 — левый и правый Option
    if (code == 58 || code == 61) altDown = f & kCGEventFlagMaskAlternate;
    if (!altDown && altTab) { altTab = false; appEnd(); }
    return false;
  }
  if (code != kTab || !(altDown || (f & kCGEventFlagMaskAlternate)) || (f & (kCGEventFlagMaskCommand | kCGEventFlagMaskControl))) return false;
  if (type == kCGEventKeyDown) { if (!altTab) say(@"Alt+Tab с ноутбука"); altTab = true; altTime = now(); appStep(f & kCGEventFlagMaskShift ? -1 : 1); }
  return true;
}

/** Нажимает Cmd+пробел: этим сочетанием macOS меняет раскладку. Cmd нажимаем и отпускаем отдельно, чтобы он не остался зажатым */
static void nextLayout(void) {
  key(kCmd, true, kCGEventFlagMaskCommand);
  key(kSpace, true, kCGEventFlagMaskCommand); key(kSpace, false, kCGEventFlagMaskCommand);
  key(kCmd, false, 0);
}

/** Меняет раскладку по Alt+пробел с ноутбука, как скрипт владельца в Windows. true — событие забрали */
static bool altSpaceKey(CGEventType type, CGEventRef e) {
  // Забрали нажатие — забираем и отпускание, даже если Alt отпустили раньше пробела
  static bool held = false;
  if (type == kCGEventFlagsChanged || CGEventGetIntegerValueField(e, kCGKeyboardEventKeycode) != kSpace) return false;
  if (type == kCGEventKeyUp) { bool ours = held; held = false; return ours; }
  CGEventFlags f = CGEventGetFlags(e);
  // Автоповтор удержанного пробела раскладку не меняет
  if (held) return true;
  if (!(altDown || (f & kCGEventFlagMaskAlternate)) || (f & (kCGEventFlagMaskCommand | kCGEventFlagMaskControl | kCGEventFlagMaskShift))) return false;
  held = true; nextLayout(); say(@"Alt+пробел с ноутбука: меняю раскладку"); return true;
}

static CFMachPortRef tap = NULL;
/** Разбирает ввод от RustDesk: Alt+Tab переводит в Cmd+Tab, Alt+пробел — в смену раскладки, а прокрутку тачпадом убирает, пока её делаем мы */
static CGEventRef onInput(CGEventTapProxy p, CGEventType type, CGEventRef e, void *u) {
  // Система отключает перехват, если он однажды ответил медленно
  if (type == kCGEventTapDisabledByTimeout || type == kCGEventTapDisabledByUserInput) { CGEventTapEnable(tap, true); return e; }
  // Клавиши меняем только у RustDesk: клавиатура самого Mac работает как обычно
  if (type != kCGEventScrollWheel) return isRustDesk((pid_t)CGEventGetIntegerValueField(e, kCGEventSourceUnixProcessID)) && (altTabKey(type, e) || altSpaceKey(type, e)) ? NULL : e;
  // Колесо мыши не трогаем: у него этот признак равен нулю
  if (!CGEventGetIntegerValueField(e, kCGScrollWheelEventIsContinuous)) return e;
  if (now() - touchTime > 5) return e;
  return isRustDesk((pid_t)CGEventGetIntegerValueField(e, kCGEventSourceUnixProcessID)) ? NULL : e;
}

/** Держит перехват прокрутки в отдельном потоке */
static void startTap(void) {
  [NSThread detachNewThreadWithBlock:^{
    tap = CGEventTapCreate(kCGSessionEventTap, kCGHeadInsertEventTap, kCGEventTapOptionDefault, CGEventMaskBit(kCGEventScrollWheel) | CGEventMaskBit(kCGEventKeyDown) | CGEventMaskBit(kCGEventKeyUp) | CGEventMaskBit(kCGEventFlagsChanged), onInput, NULL);
    if (!tap) { say(@"перехват прокрутки не создан"); return; }
    CFRunLoopSourceRef source = CFMachPortCreateRunLoopSource(NULL, tap, 0);
    CFRunLoopAddSource(CFRunLoopGetCurrent(), source, kCFRunLoopCommonModes); CFRunLoopRun();
  }];
}

/** Нажимает мультимедийную клавишу «плей/пауза»: её получает программа, которая играла последней */
static void playPause(void) {
  // 16 — код клавиши, 0xA и 0xB — нажата и отпущена
  for (int state = 0xA; state <= 0xB; state++) {
    NSEvent *e = [NSEvent otherEventWithType:NSEventTypeSystemDefined location:NSZeroPoint modifierFlags:state << 8 timestamp:0 windowNumber:0 context:nil subtype:8 data1:(16 << 16) | (state << 8) data2:-1];
    CGEventPost(kCGHIDEventTap, e.CGEvent);
  }
}

/** Открывает в Shottr выделение области. Не выводим его вперёд сами: снимать нужно то, что сейчас на экране */
static void screenshot(void) {
  NSWorkspaceOpenConfiguration *how = [NSWorkspaceOpenConfiguration configuration]; how.activates = NO;
  [NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:@"shottr://grab/area"] configuration:how completionHandler:^(NSRunningApplication *app, NSError *error) {
    if (error) say(@"Shottr не открылся: %@", error.localizedDescription);
  }];
}

/** Выполняет команду: z b | z <число> | z e | t <1|-1> | t e | s up|down|left|right | p h|b|<x,y>|e | k k (жест ещё идёт) | m play|shot */
static void handle(NSArray<NSString *> *p) {
  NSString *c = p[1], *v = p[2];
  if ([c isEqual:@"z"]) {
    if ([v isEqual:@"e"]) { zoomEnd(); return; }
    if (!zooming) { magnify(0, 1); zooming = true; }
    double d = v.doubleValue;
    // Отсекаем испорченные значения: один кадр не может менять масштаб больше чем на треть
    if (![v isEqual:@"b"] && isfinite(d) && fabs(d) < 0.34) { magnify(d, 2); zoomSum += d; zoomCount++; }
  } else if ([c isEqual:@"p"]) {
    touchTime = now();
    if ([v isEqual:@"h"]) { glideStop(); return; }
    if ([v isEqual:@"e"]) { panEnd(); return; }
    if (!panning) { glideStop(); panning = true; speedX = speedY = restX = restY = panSumX = panSumY = 0; panTime = now(); scroll(0, 0, 1, 0); }
    NSArray<NSString *> *d = [v componentsSeparatedByString:@","];
    double x = d.count == 2 ? d[0].doubleValue : 0, y = d.count == 2 ? d[1].doubleValue : 0;
    if (isfinite(x) && isfinite(y) && fabs(x) < 0.3 && fabs(y) < 0.3 && (x || y)) panMove(x, y);
    return;
  } else if ([c isEqual:@"t"]) {
    // Список программ на Mac в одну строку: шаги вверх и вниз пропускаем
    if ([v isEqual:@"up"] || [v isEqual:@"down"]) return;
    if ([v isEqual:@"e"]) appEnd(); else appStep(v.intValue < 0 ? -1 : 1);
  } else if ([c isEqual:@"m"]) {
    if ([v isEqual:@"play"]) playPause(); else if ([v isEqual:@"shot"]) screenshot(); else return;
  } else if ([c isEqual:@"s"]) {
    NSNumber *k = @{@"up": @(kUp), @"down": @(kDown), @"left": @(kLeft), @"right": @(kRight)}[v];
    if (k) controlArrow(k.unsignedShortValue);
  } else return;
  if ([c isEqual:@"s"] || [c isEqual:@"m"] || [v isEqual:@"b"]) say(@"жест %@ %@, программа %@", c, v, frontmostApp());
}

/** Адрес этого Mac в Tailscale (100.64.0.0/10), 0 — не найден */
static in_addr_t tailscaleAddress(void) {
  struct ifaddrs *list = NULL; in_addr_t found = 0;
  if (getifaddrs(&list)) return 0;
  for (struct ifaddrs *i = list; i; i = i->ifa_next) {
    if (!i->ifa_addr || i->ifa_addr->sa_family != AF_INET || strncmp(i->ifa_name, "utun", 4)) continue;
    in_addr_t a = ((struct sockaddr_in *)i->ifa_addr)->sin_addr.s_addr;
    if ((ntohl(a) & 0xFFC00000) == 0x64400000) found = a;
  }
  freeifaddrs(list); return found;
}

/** Проверяет, что адрес есть в списке ноутбуков, общем с mac-screen */
static bool allowed(struct in_addr a) {
  NSString *f = [NSHomeDirectory() stringByAppendingPathComponent:@".config/mac-screen/laptops"];
  NSString *list = [NSString stringWithContentsOfFile:f encoding:NSUTF8StringEncoding error:nil] ?: @"";
  return [[list componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] containsObject:@(inet_ntoa(a))];
}

/** Номера окон на экране */
static NSSet *screenWindows(void) {
  NSMutableSet *ids = [NSMutableSet set];
  for (NSDictionary *w in CFBridgingRelease(CGWindowListCopyWindowInfo(kCGWindowListOptionOnScreenOnly, kCGNullWindowID))) [ids addObject:w[(id)kCGWindowNumber]];
  return ids;
}

/** Замер: через сколько после Cmd+Tab появляется список. nudge — сделать ещё шаг вперёд и назад */
static void measure(bool nudge) {
  NSSet *before = screenWindows(); double start = now(); int shown = -1;
  appStep(1); if (nudge) { appStep(1); appStep(-1); }
  while (now() - start < 1.0) {
    NSMutableSet *added = [screenWindows() mutableCopy]; [added minusSet:before];
    if (added.count) { shown = (int)((now() - start) * 1000); break; } usleep(5000);
  }
  // Возвращаемся к прежней программе
  appStep(-1); appEnd();
  say(@"замер%@: список через %d мс", nudge ? @" с лишним шагом" : @"", shown); usleep(700000);
}

/** Показывать ли запрос права: после перезапусков в ожидании — не чаще раза в 10 минут */
static bool firstWait(void) {
  NSString *f = [NSTemporaryDirectory() stringByAppendingPathComponent:@"mac-gestures-asked"];
  NSDate *d = [NSFileManager.defaultManager attributesOfItemAtPath:f error:nil].fileModificationDate;
  if (d && -d.timeIntervalSinceNow < 600) return false;
  [@"" writeToFile:f atomically:YES encoding:NSUTF8StringEncoding error:nil]; return true;
}

/** Ждёт права на управление и принимает жесты */
int main(int argc, const char **argv) { @autoreleasepool {
  if (!AXIsProcessTrustedWithOptions((__bridge CFDictionaryRef)@{(__bridge id)kAXTrustedCheckOptionPrompt: @(firstWait())})) {
    say(@"жду «Универсальный доступ»"); sleep(10); return 1;
  }
  if (argc > 1 && !strcmp(argv[1], "--test-keys")) {
    // Открываем и закрываем Mission Control и смотрим, не осталось ли зажатых клавиш
    for (int i = 0; i < 2; i++) { controlArrow(kUp); usleep(900000); say(@"зажато после свайпа: %llx", (unsigned long long)stuckFlags()); }
    return 0;
  }
  // Меняем раскладку туда и обратно: какая включена, смотрят снаружи
  if (argc > 1 && !strcmp(argv[1], "--test-layout")) { for (int i = 0; i < 2; i++) { nextLayout(); say(@"раскладка: нажал"); usleep(700000); } return 0; }
  // Прошлый запуск мог оставить Fn зажатым
  if (stuckFlags() & kCGEventFlagMaskSecondaryFn) { releaseFlags(); usleep(100000); say(@"Fn был зажат, после отпускания: %llx", (unsigned long long)stuckFlags()); }
  if (argc > 1 && !strcmp(argv[1], "--test")) { for (int i = 0; i < 4; i++) measure(i % 2); return 0; }
  // Слушаем только адрес Tailscale: из домашней или чужой сети порт недоступен
  in_addr_t address; while (!(address = tailscaleAddress())) sleep(3);
  int fd = socket(AF_INET, SOCK_DGRAM, 0);
  struct sockaddr_in me = {.sin_family = AF_INET, .sin_port = htons(kPort), .sin_addr.s_addr = address};
  if (bind(fd, (struct sockaddr *)&me, sizeof me)) { say(@"порт %d занят", kPort); sleep(5); return 1; }
  startTap(); bool fast = true;
  say(@"принимаю жесты на %s:%d", inet_ntoa(me.sin_addr), kPort);
  long long last = 0; NSDate *seen = [NSDate date];
  while (true) { @autoreleasepool {
    // Во время инерции просыпаемся около 120 раз в секунду, в покое — 4 раза
    if (fast != gliding) { fast = gliding; struct timeval t = {.tv_usec = fast ? 8000 : 250000}; setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &t, sizeof t); }
    char buf[128]; struct sockaddr_in from; socklen_t n = sizeof from;
    ssize_t r = recvfrom(fd, buf, sizeof buf - 1, 0, (struct sockaddr *)&from, &n);
    if (gliding) glide();
    if (r <= 0) {
      if (gliding) continue;
      // Конец жеста мог потеряться: не оставляем Cmd зажатым
      // Отпускание Alt могло потеряться вместе с сеансом
      if (altTab) { if (now() - altTime > 15) { altTab = false; appEnd(); } }
      else if ((switching || zooming || panning) && -seen.timeIntervalSinceNow > 1.5) { appEnd(); zoomEnd(); panEnd(); }
      // Адрес Tailscale сменился или пропал: перезапускаемся, launchd поднимет заново
      if (tailscaleAddress() != address) return 1;
      continue;
    }
    if (!allowed(from.sin_addr)) { say(@"чужой адрес %s, пропускаю", inet_ntoa(from.sin_addr)); continue; }
    buf[r] = 0;
    NSArray *p = [@(buf) ?: @"" componentsSeparatedByString:@" "];
    // Номер растёт с каждой командой: опоздавшие и повторные отбрасываем
    if (p.count != 3 || [p[0] longLongValue] <= last) continue;
    last = [p[0] longLongValue]; seen = [NSDate date]; handle(p);
  } }
} }
