// Экран Mac под ноутбук: создаёт виртуальный дисплей и на время отключает физический монитор.
// Использует недокументированные функции macOS, после обновления системы может перестать работать.
#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import <CoreAudio/CoreAudio.h>
#include <arpa/inet.h>
#include <sys/socket.h>
#include <sys/wait.h>
#include <mach-o/dyld.h>

// Объявления закрытых классов CoreGraphics
@interface CGVirtualDisplayMode : NSObject
- (instancetype)initWithWidth:(unsigned)w height:(unsigned)h refreshRate:(double)r;
@end
@interface CGVirtualDisplaySettings : NSObject
@property(retain) NSArray *modes;
@property unsigned hiDPI;
@end
@interface CGVirtualDisplayDescriptor : NSObject
@property(retain) dispatch_queue_t queue;
@property(retain) NSString *name;
@property unsigned maxPixelsWide, maxPixelsHigh, productID, vendorID, serialNum;
@property CGSize sizeInMillimeters;
@end
@interface CGVirtualDisplay : NSObject
@property(readonly) CGDirectDisplayID displayID;
- (instancetype)initWithDescriptor:(CGVirtualDisplayDescriptor *)d;
- (BOOL)applySettings:(CGVirtualDisplaySettings *)s;
@end
// Закрытая функция: включает или отключает дисплей
extern CGError CGSConfigureDisplayEnabled(CGDisplayConfigRef c, CGDirectDisplayID d, bool on);

// Физический монитор MG34WQ180
static const uint32_t kMonitorVendor = 13924, kMonitorModel = 13312;
// Ширины интерфейса с пропорциями MateBook 3:2; пикселей всегда вдвое больше. 1440 — точка в точку с его экраном
static const unsigned kWidths[] = {1440, 1620, 1800, 1920};
static const unsigned kDefaultWidth = 1800;
static const double kRefresh = 120;

/** Печатает строку с точным временем */
static void say(NSString *format, ...) {
  va_list a; va_start(a, format);
  NSString *s = [[NSString alloc] initWithFormat:format arguments:a]; va_end(a);
  NSDateFormatter *f = [NSDateFormatter new]; f.dateFormat = @"HH:mm:ss.SSS";
  printf("%s %s\n", [f stringFromDate:[NSDate date]].UTF8String, s.UTF8String); fflush(stdout);
}

/** Файл, где хранится номер монитора: отключённого монитора нет в списке дисплеев */
static NSString *idFile(void) { return [NSHomeDirectory() stringByAppendingPathComponent:@".mac-screen-monitor-id"]; }

/** Ищет физический монитор среди подключённых, 0 — не найден */
static CGDirectDisplayID findMonitor(void) {
  CGDirectDisplayID ids[16]; uint32_t n = 0; CGGetOnlineDisplayList(16, ids, &n);
  for (uint32_t i = 0; i < n; i++)
    if (CGDisplayVendorNumber(ids[i]) == kMonitorVendor && CGDisplayModelNumber(ids[i]) == kMonitorModel) return ids[i];
  return 0;
}

/** Печатает все дисплеи */
static void printState(void) {
  CGDirectDisplayID ids[16]; uint32_t n = 0; CGGetOnlineDisplayList(16, ids, &n);
  for (uint32_t i = 0; i < n; i++) {
    CGDisplayModeRef m = CGDisplayCopyDisplayMode(ids[i]); CGRect b = CGDisplayBounds(ids[i]);
    say(@"дисплей %u%@ active=%d main=%d место=(%.0f,%.0f) %zux%zu пиксели=%zux%zu %.0f Гц", ids[i], ids[i] == findMonitor() ? @" [монитор]" : @"",
        CGDisplayIsActive(ids[i]), CGDisplayIsMain(ids[i]), b.origin.x, b.origin.y,
        CGDisplayModeGetWidth(m), CGDisplayModeGetHeight(m), CGDisplayModeGetPixelWidth(m), CGDisplayModeGetPixelHeight(m), CGDisplayModeGetRefreshRate(m));
    CGDisplayModeRelease(m);
  }
}

/** Включает или отключает монитор; настройка действует, пока жива программа */
static bool setMonitor(CGDirectDisplayID d, bool on, CGConfigureOption option) {
  CGDisplayConfigRef c; if (CGBeginDisplayConfiguration(&c) != kCGErrorSuccess) return false;
  CGError a = CGSConfigureDisplayEnabled(c, d, on), b = CGCompleteDisplayConfiguration(c, option);
  say(@"%@ монитор %u: %d/%d", on ? @"включаю" : @"отключаю", d, a, b);
  return a == kCGErrorSuccess && b == kCGErrorSuccess;
}

/** Ширина интерфейса из ~/.config/mac-screen/width; чем больше число, тем мельче интерфейс */
static unsigned uiWidth(void) {
  NSString *f = [NSHomeDirectory() stringByAppendingPathComponent:@".config/mac-screen/width"];
  unsigned w = (unsigned)[[NSString stringWithContentsOfFile:f encoding:NSUTF8StringEncoding error:nil] intValue];
  for (unsigned i = 0; i < sizeof kWidths / sizeof *kWidths; i++) if (kWidths[i] == w) return w;
  return kDefaultWidth;
}

/** Создаёт виртуальный дисплей; он существует, пока жив возвращённый объект */
static CGVirtualDisplay *createDisplay(void) {
  CGVirtualDisplayDescriptor *d = [CGVirtualDisplayDescriptor new];
  d.queue = dispatch_get_global_queue(QOS_CLASS_USER_INTERACTIVE, 0);
  d.name = @"Laptop"; d.maxPixelsWide = 3840; d.maxPixelsHigh = 2560;
  d.sizeInMillimeters = CGSizeMake(300, 200); d.vendorID = 0x1234; d.productID = 0x2880; d.serialNum = 1;
  CGVirtualDisplay *v = [[CGVirtualDisplay alloc] initWithDescriptor:d];
  CGVirtualDisplaySettings *s = [CGVirtualDisplaySettings new];
  s.hiDPI = 1;
  // Для чёткого режима macOS нужны оба размера: интерфейса и вдвое больший в пикселях
  NSMutableArray *modes = [NSMutableArray array];
  for (unsigned i = 0; i < sizeof kWidths / sizeof *kWidths; i++)
    for (unsigned k = 1; k <= 2; k++)
      [modes addObject:[[CGVirtualDisplayMode alloc] initWithWidth:kWidths[i] * k height:kWidths[i] * k * 2 / 3 refreshRate:kRefresh]];
  s.modes = modes;
  return v && [v applySettings:s] ? v : nil;
}

/** Ставит чёткий режим: интерфейс вдвое меньше числа пикселей (как 200% в Windows) */
static bool setHiDPI(CGDirectDisplayID d, unsigned width) {
  NSArray *modes = CFBridgingRelease(CGDisplayCopyAllDisplayModes(d, (__bridge CFDictionaryRef)@{(__bridge id)kCGDisplayShowDuplicateLowResolutionModes: @YES}));
  for (id o in modes) {
    CGDisplayModeRef m = (__bridge CGDisplayModeRef)o;
    if (CGDisplayModeGetWidth(m) == width && CGDisplayModeGetPixelWidth(m) == width * 2)
      return CGDisplaySetDisplayMode(d, m, NULL) == kCGErrorSuccess;
  }
  return false;
}

/** Ждёт заданное число секунд, не блокируя системные события */
static void pump(double seconds) { CFRunLoopRunInMode(kCFRunLoopDefaultMode, seconds, false); }

/** Ждёт, пока условие не выполнится; false — не дождались за limit секунд */
static bool waitFor(double limit, bool (^ready)(void)) {
  NSDate *start = [NSDate date];
  while (!ready()) { if (-start.timeIntervalSinceNow > limit) return false; pump(0.05); }
  return true;
}

static volatile sig_atomic_t stopped = 0;
/** Обработчик сигналов: только просит основной цикл завершиться */
static void onSignal(int s) { stopped = 1; }

/** Возвращает монитор по сохранённому номеру, даже если его нет в списке дисплеев */
static bool restoreMonitor(void) {
  CGDirectDisplayID d = findMonitor();
  if (!d) d = (CGDirectDisplayID)[[NSString stringWithContentsOfFile:idFile() encoding:NSUTF8StringEncoding error:nil] intValue];
  if (!d) { say(@"номер монитора неизвестен"); return false; }
  setMonitor(d, true, kCGConfigurePermanently); pump(2);
  return findMonitor() != 0;
}

/** Коротко подключается к RustDesk на этом же Mac: при новом соединении он перечитывает размер экрана */
static void pokeRustDesk(void) {
  int fd = socket(AF_INET, SOCK_STREAM, 0); if (fd < 0) return;
  struct sockaddr_in a = {.sin_family = AF_INET, .sin_port = htons(21118), .sin_addr.s_addr = htonl(INADDR_LOOPBACK)};
  int r = connect(fd, (struct sockaddr *)&a, sizeof a); close(fd);
  say(@"толкнул RustDesk: %@", r == 0 ? @"ок" : @"порт закрыт");
}

/** Режим экрана под ноутбук. seconds = 0 — без ограничения; child — завершиться вместе с родителем */
static int runMode(double seconds, bool keep, bool child) {
  // Сразу после прошлого переключения монитор на мгновение пропадает из списка
  waitFor(5, ^bool { return findMonitor() != 0; });
  CGDirectDisplayID monitor = findMonitor();
  if (!monitor) { say(@"монитор не найден, ничего не меняю"); return 1; }
  [[NSString stringWithFormat:@"%u", monitor] writeToFile:idFile() atomically:YES encoding:NSUTF8StringEncoding error:nil];
  pid_t parent = getppid();

  CGVirtualDisplay *v = createDisplay();
  if (!v) { say(@"виртуальный экран не создался, ничего не меняю"); return 1; }
  CGDirectDisplayID vid = v.displayID; unsigned width = uiWidth();
  // Ждём ровно столько, сколько нужно macOS, а не фиксированное время
  bool ok = waitFor(5, ^bool { return CGDisplayIsActive(vid) && setHiDPI(vid, width); }) &&
            waitFor(3, ^bool { CGDisplayModeRef m = CGDisplayCopyDisplayMode(vid); size_t w = CGDisplayModeGetPixelWidth(m), l = CGDisplayModeGetWidth(m); CGDisplayModeRelease(m); return w == width * 2 && l == width; });
  if (!ok) { say(@"виртуальный экран не готов"); return 1; }
  printState();
  // Монитор отключаем, только когда виртуальный экран точно работает: без экранов остаться нельзя
  if (!keep && !setMonitor(monitor, false, kCGConfigureForAppOnly)) { setMonitor(monitor, true, kCGConfigureForAppOnly); return 1; }

  NSDate *start = [NSDate date]; bool poked = false, returned = false;
  while (!stopped && (seconds <= 0 || -start.timeIntervalSinceNow < seconds)) {
    pump(0.1);
    // Родитель умер: следить за подключением некому, поэтому возвращаем монитор
    if (child && getppid() != parent) { say(@"родитель завершился"); break; }
    double age = -start.timeIntervalSinceNow;
    if (!poked && age > 2) { pokeRustDesk(); poked = true; }
    // Монитор включил кто-то другой (пользователь или BetterDisplay): не спорим и выходим
    if (!keep && age > 1 && findMonitor()) { say(@"монитор включён извне"); returned = true; break; }
  }
  // Виртуальный экран убираем только после возврата монитора
  if (!keep) { setMonitor(monitor, true, kCGConfigureForAppOnly); waitFor(5, ^bool { return findMonitor() && CGDisplayIsActive(findMonitor()); }); }
  say(@"конец"); printState();
  (void)v; return returned ? 3 : 0;
}

/** Запускает программу и возвращает её вывод; nil — запустить не удалось */
static NSString *output(NSString *path, NSArray *args) {
  NSTask *t = [NSTask new]; NSPipe *p = [NSPipe pipe];
  t.executableURL = [NSURL fileURLWithPath:path]; t.arguments = args; t.standardOutput = p; t.standardError = NSFileHandle.fileHandleWithNullDevice;
  NSError *error = nil;
  if (![t launchAndReturnError:&error]) { say(@"не запустилась %@: %@", path.lastPathComponent, error.localizedDescription); return nil; }
  NSData *d = [p.fileHandleForReading readDataToEndOfFile]; [t waitUntilExit];
  // Закрываем сразу: иначе открытые файлы копятся, и через несколько минут проверка перестаёт работать
  [p.fileHandleForReading closeFile];
  return [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] ?: @"";
}

/** Адреса ноутбуков, по одному в строке; файл перечитывается при каждой проверке */
static NSString *laptopsFile(void) {
  const char *e = getenv("MAC_SCREEN_LAPTOPS");
  return e ? @(e) : [NSHomeDirectory() stringByAppendingPathComponent:@".config/mac-screen/laptops"];
}

/** Проверяет, управляет ли сейчас ноутбук этим Mac: 1 — да, 0 — нет, -1 — проверить не удалось */
static int laptopConnected(void) { @autoreleasepool {
  // Смотрим только серверный процесс: у остальных бывают исходящие сеансы с Mac на ноутбук
  NSString *found = output(@"/usr/bin/pgrep", @[@"-f", @"MacOS/RustDesk --server"]);
  if (!found) return -1;
  NSString *pids = [found stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
  if (!pids.length) return 0;
  NSString *list = output(@"/usr/sbin/lsof", @[@"-nP", @"-a", @"-p", [pids stringByReplacingOccurrencesOfString:@"\n" withString:@","], @"-iTCP", @"-sTCP:ESTABLISHED", @"-Fn"]);
  if (!list) return -1;
  NSString *ips = [NSString stringWithContentsOfFile:laptopsFile() encoding:NSUTF8StringEncoding error:nil] ?: @"";
  for (NSString *line in [ips componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet]) {
    NSString *ip = [line stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    if (ip.length && ![ip hasPrefix:@"#"] && [list containsString:[NSString stringWithFormat:@"->%@:", ip]]) return 1;
  }
  return 0;
} }

/** Запускает режим экрана отдельным процессом: если он упадёт, монитор вернёт родитель */
static pid_t startChild(bool keep) {
  char path[4096]; uint32_t n = sizeof path; if (_NSGetExecutablePath(path, &n)) return -1;
  pid_t pid = fork();
  if (pid == 0) { execl(path, path, "run", "0", "--child", keep ? "--keep-monitor" : NULL, NULL); _exit(127); }
  return pid;
}

/** Останавливает режим экрана; если процесс завис, завершает его принудительно */
static void stopChild(pid_t pid) {
  kill(pid, SIGTERM);
  for (int i = 0; i < 200; i++) { if (waitpid(pid, NULL, WNOHANG) == pid) return; pump(0.05); }
  say(@"процесс завис, завершаю принудительно"); kill(pid, SIGKILL); waitpid(pid, NULL, 0);
}

/** Устройство, на которое сейчас выводится звук */
static AudioDeviceID outputDevice(void) {
  AudioObjectPropertyAddress a = {kAudioHardwarePropertyDefaultOutputDevice, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain};
  AudioDeviceID d = 0; UInt32 n = sizeof d; AudioObjectGetPropertyData(kAudioObjectSystemObject, &a, 0, NULL, &n, &d); return d;
}

/** Постоянный идентификатор устройства: обычный номер меняется после переподключения */
static NSString *deviceUID(AudioDeviceID d) {
  AudioObjectPropertyAddress a = {kAudioDevicePropertyDeviceUID, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain};
  CFStringRef uid = NULL; UInt32 n = sizeof uid;
  return AudioObjectGetPropertyData(d, &a, 0, NULL, &n, &uid) ? nil : CFBridgingRelease(uid);
}

/** Находит устройство по постоянному идентификатору, 0 — не подключено */
static AudioDeviceID deviceByUID(NSString *uid) {
  AudioObjectPropertyAddress a = {kAudioHardwarePropertyTranslateUIDToDevice, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain};
  CFStringRef u = (__bridge CFStringRef)uid; AudioDeviceID d = 0; UInt32 n = sizeof d;
  AudioObjectGetPropertyData(kAudioObjectSystemObject, &a, sizeof u, &u, &n, &d); return d;
}

static const AudioObjectPropertyAddress kMute = {kAudioDevicePropertyMute, kAudioObjectPropertyScopeOutput, kAudioObjectPropertyElementMain};
/** Выключен ли звук устройства: 1 — да, 0 — нет, -1 — устройство этого не умеет */
static int muted(AudioDeviceID d) {
  UInt32 v = 0, n = sizeof v; Boolean can = false;
  if (!AudioObjectHasProperty(d, &kMute) || AudioObjectIsPropertySettable(d, &kMute, &can) || !can) return -1;
  return AudioObjectGetPropertyData(d, &kMute, 0, NULL, &n, &v) ? -1 : v != 0;
}
/** Включает или выключает звук устройства */
static bool setMuted(AudioDeviceID d, bool on) { UInt32 v = on; return AudioObjectSetPropertyData(d, &kMute, 0, NULL, sizeof v, &v) == 0; }

/** Файл со списком устройств, которые выключили мы: по нему звук вернётся и после сбоя */
static NSString *mutedFile(void) { return [NSHomeDirectory() stringByAppendingPathComponent:@".mac-screen-muted"]; }

/** Выключает звук Mac на время сеанса; RustDesk берёт звук из системы, на ноутбуке он остаётся */
static void muteForSession(void) {
  static AudioDeviceID last = 0; AudioDeviceID d = outputDevice();
  // Одно устройство выключаем один раз: если пользователь сам включит звук, не спорим
  bool session = [NSFileManager.defaultManager fileExistsAtPath:mutedFile()];
  if (!d || (session && d == last)) return;
  last = d; NSString *uid = deviceUID(d); int m = muted(d);
  NSMutableArray *list = [[NSArray arrayWithContentsOfFile:mutedFile()] mutableCopy] ?: [NSMutableArray array];
  // Уже выключенное пользователем не записываем, иначе потом включили бы лишнее
  if (m == 0 && uid && ![list containsObject:uid]) [list addObject:uid];
  // Сначала список, потом звук: после сбоя между ними Mac не останется немым
  [list writeToFile:mutedFile() atomically:YES];
  if (m == 0) say(@"звук Mac выключен: %@", setMuted(d, true) ? @"ок" : @"ошибка"); else say(@"звук Mac: %@", m == 1 ? @"уже выключен" : @"это устройство не умеет выключаться");
}

/** Возвращает звук устройствам, которые выключили мы */
static void unmuteAfterSession(void) {
  NSArray *list = [NSArray arrayWithContentsOfFile:mutedFile()]; if (!list) return;
  for (NSString *uid in list) { AudioDeviceID d = deviceByUID(uid); say(@"звук Mac возвращён: %@", d && setMuted(d, false) ? @"ок" : @"устройство не подключено"); }
  [NSFileManager.defaultManager removeItemAtPath:mutedFile() error:nil];
}

/** Следит за подключением ноутбука и переключает экраны. max = 0 — без ограничения */
static int watchMode(double max, double grace, bool keep) {
  say(@"слежу за подключениями, пауза перед возвратом %.0f с", grace);
  // Прошлый запуск мог оборваться с отключённым монитором
  if (!waitFor(2, ^bool { return findMonitor() != 0; })) { say(@"монитора нет, возвращаю"); restoreMonitor(); }
  pid_t child = 0; int seen = 0; bool skip = false; NSDate *start = [NSDate date], *last = nil;
  while (!stopped && (max <= 0 || -start.timeIntervalSinceNow < max)) { @autoreleasepool {
    int state = laptopConnected();
    // Сбой проверки — не отключение ноутбука: сохраняем прошлое состояние
    if (state < 0) { if (last) last = [NSDate date]; pump(2); continue; }
    bool on = state == 1;
    seen = on ? seen + 1 : 0; if (on) last = [NSDate date];
    // Звук не зависит от экрана: выключаем при подключении, возвращаем после той же паузы
    if (seen >= 2) muteForSession(); else if (!on && (!last || -last.timeIntervalSinceNow > grace)) unmuteAfterSession();
    if (child) {
      int st = 0;
      if (waitpid(child, &st, WNOHANG) == child) {
        say(@"режим завершился сам, статус %d", st); child = 0; skip = true;
        if (!findMonitor()) { say(@"монитора нет, возвращаю"); say(@"монитор %@", restoreMonitor() ? @"вернулся" : @"НЕ ВЕРНУЛСЯ"); }
      } else if (!on && -last.timeIntervalSinceNow > grace) {
        say(@"ноутбук отключился"); stopChild(child); child = 0;
        if (!waitFor(2, ^bool { return findMonitor() != 0; })) restoreMonitor();
      }
    // Две проверки подряд отсекают случайные короткие соединения
    } else if (seen >= 2 && !skip) { say(@"ноутбук подключился"); child = startChild(keep); if (child < 0) child = 0; }
    // После сбоя не включаем режим повторно, пока ноутбук не переподключится
    if (!on && !child) skip = false;
    pump(0.5);
  } }
  if (child) stopChild(child);
  unmuteAfterSession();
  if (!waitFor(2, ^bool { return findMonitor() != 0; })) restoreMonitor();
  say(@"слежение остановлено"); return 0;
}

/** Ищет числовой параметр вида --имя число */
static double number(int argc, const char **argv, const char *name, double def) {
  for (int i = 1; i < argc - 1; i++) if (!strcmp(argv[i], name)) return atof(argv[i + 1]);
  return def;
}
/** Проверяет, передан ли флаг */
static bool flag(int argc, const char **argv, const char *name) {
  for (int i = 1; i < argc; i++) if (!strcmp(argv[i], name)) return true;
  return false;
}

/** Команды: state | restore | connected | run <секунды> | watch [--max с] [--grace с]; флаг --keep-monitor не трогает монитор */
int main(int argc, const char **argv) { @autoreleasepool {
  NSString *cmd = argc > 1 ? @(argv[1]) : @"";
  bool keep = flag(argc, argv, "--keep-monitor"), child = flag(argc, argv, "--child");
  signal(SIGTERM, onSignal); signal(SIGINT, onSignal); signal(SIGHUP, onSignal);
  if ([cmd isEqual:@"state"]) { printState(); return 0; }
  if ([cmd isEqual:@"restore"]) { bool ok = restoreMonitor(); printState(); return ok ? 0 : 1; }
  if ([cmd isEqual:@"connected"]) { bool on = laptopConnected() == 1; say(@"ноутбук %@", on ? @"подключён" : @"не подключён"); return on ? 0 : 1; }
  if ([cmd isEqual:@"watch"]) return watchMode(number(argc, argv, "--max", 0), number(argc, argv, "--grace", 5), keep);
  double seconds = argc > 2 ? atof(argv[2]) : 0;
  if ([cmd isEqual:@"run"] && (seconds > 0 || child)) return runMode(seconds, keep, child);
  say(@"использование: mac-screen state | restore | connected | run <секунды> | watch [--max с] [--grace с] [--keep-monitor]"); return 1;
} }
