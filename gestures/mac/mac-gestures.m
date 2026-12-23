// Приёмник жестов: получает команды с ноутбука по Tailscale и повторяет их на Mac.
#import <Foundation/Foundation.h>
#import <AppKit/AppKit.h>
#include <arpa/inet.h>
#include <ifaddrs.h>
#include <sys/socket.h>

static const int kPort = 21190;
// Коды клавиш macOS
enum { kTab = 48, kCmd = 55, kShift = 56, kLeft = 123, kRight = 124, kDown = 125, kUp = 126 };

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

/** Нажимает Ctrl + стрелку: этими сочетаниями macOS управляет столами и Mission Control */
static void controlArrow(CGKeyCode code) {
  // Без признака Fn система не узнаёт стрелки в своих сочетаниях
  CGEventFlags f = kCGEventFlagMaskControl | kCGEventFlagMaskSecondaryFn | kCGEventFlagMaskNumericPad;
  key(code, true, f); key(code, false, f);
}

static bool switching = false;
/** Шаг по списку программ: Cmd держим зажатым до конца жеста, как при обычном Cmd+Tab */
static void appStep(int direction) {
  if (!switching) { key(kCmd, true, kCGEventFlagMaskCommand); switching = true; }
  CGEventFlags f = kCGEventFlagMaskCommand | (direction < 0 ? kCGEventFlagMaskShift : 0);
  key(kTab, true, f); key(kTab, false, f);
}
/** Заканчивает выбор программы и отпускает Cmd */
static void appEnd(void) { if (switching) { key(kCmd, false, 0); switching = false; } }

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

/** Выполняет команду: z b | z <число> | z e | t <1|-1> | t e | s up|down|left|right */
static void handle(NSArray<NSString *> *p) {
  NSString *c = p[1], *v = p[2];
  if ([c isEqual:@"z"]) {
    if ([v isEqual:@"e"]) { zoomEnd(); return; }
    if (!zooming) { magnify(0, 1); zooming = true; }
    double d = v.doubleValue;
    // Отсекаем испорченные значения: один кадр не может менять масштаб больше чем на треть
    if (![v isEqual:@"b"] && isfinite(d) && fabs(d) < 0.34) { magnify(d, 2); zoomSum += d; zoomCount++; }
  } else if ([c isEqual:@"t"]) {
    if ([v isEqual:@"e"]) appEnd(); else appStep(v.intValue < 0 ? -1 : 1);
  } else if ([c isEqual:@"s"]) {
    NSNumber *k = @{@"up": @(kUp), @"down": @(kDown), @"left": @(kLeft), @"right": @(kRight)}[v];
    if (k) controlArrow(k.unsignedShortValue);
  } else return;
  if (![c isEqual:@"z"] || [v isEqual:@"b"]) say(@"жест %@ %@, программа %@", c, v, frontmostApp());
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

/** Ждёт права на управление и принимает жесты */
int main(void) { @autoreleasepool {
  if (!AXIsProcessTrustedWithOptions((__bridge CFDictionaryRef)@{(__bridge id)kAXTrustedCheckOptionPrompt: @YES})) {
    say(@"жду «Универсальный доступ»"); while (!AXIsProcessTrusted()) sleep(1);
  }
  // Слушаем только адрес Tailscale: из домашней или чужой сети порт недоступен
  in_addr_t address; while (!(address = tailscaleAddress())) sleep(3);
  int fd = socket(AF_INET, SOCK_DGRAM, 0);
  struct sockaddr_in me = {.sin_family = AF_INET, .sin_port = htons(kPort), .sin_addr.s_addr = address};
  if (bind(fd, (struct sockaddr *)&me, sizeof me)) { say(@"порт %d занят", kPort); sleep(5); return 1; }
  struct timeval t = {.tv_usec = 250000}; setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &t, sizeof t);
  say(@"принимаю жесты на %s:%d", inet_ntoa(me.sin_addr), kPort);
  long long last = 0; NSDate *seen = [NSDate date];
  while (true) { @autoreleasepool {
    char buf[128]; struct sockaddr_in from; socklen_t n = sizeof from;
    ssize_t r = recvfrom(fd, buf, sizeof buf - 1, 0, (struct sockaddr *)&from, &n);
    if (r <= 0) {
      // Конец жеста мог потеряться: не оставляем Cmd зажатым
      if ((switching || zooming) && -seen.timeIntervalSinceNow > 1.5) { appEnd(); zoomEnd(); }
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
