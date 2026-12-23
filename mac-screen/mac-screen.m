// Экран Mac под ноутбук: создаёт виртуальный дисплей и на время отключает физический монитор.
// Использует недокументированные функции macOS, после обновления системы может перестать работать.
#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>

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

// Физический монитор MG34WQ180 и размер экрана MateBook
static const uint32_t kMonitorVendor = 13924, kMonitorModel = 13312;
static const unsigned kWidth = 2880, kHeight = 1920;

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
    say(@"дисплей %u%@ active=%d main=%d место=(%.0f,%.0f) %zux%zu пиксели=%zux%zu", ids[i], ids[i] == findMonitor() ? @" [монитор]" : @"",
        CGDisplayIsActive(ids[i]), CGDisplayIsMain(ids[i]), b.origin.x, b.origin.y,
        CGDisplayModeGetWidth(m), CGDisplayModeGetHeight(m), CGDisplayModeGetPixelWidth(m), CGDisplayModeGetPixelHeight(m));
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

/** Создаёт виртуальный дисплей; он существует, пока жив возвращённый объект */
static CGVirtualDisplay *createDisplay(void) {
  CGVirtualDisplayDescriptor *d = [CGVirtualDisplayDescriptor new];
  d.queue = dispatch_get_global_queue(QOS_CLASS_USER_INTERACTIVE, 0);
  d.name = @"Laptop"; d.maxPixelsWide = kWidth; d.maxPixelsHigh = kHeight;
  d.sizeInMillimeters = CGSizeMake(300, 200); d.vendorID = 0x1234; d.productID = 0x2880; d.serialNum = 1;
  CGVirtualDisplay *v = [[CGVirtualDisplay alloc] initWithDescriptor:d];
  CGVirtualDisplaySettings *s = [CGVirtualDisplaySettings new];
  s.hiDPI = 1;
  s.modes = @[ [[CGVirtualDisplayMode alloc] initWithWidth:kWidth height:kHeight refreshRate:60],
               [[CGVirtualDisplayMode alloc] initWithWidth:kWidth / 2 height:kHeight / 2 refreshRate:60] ];
  return v && [v applySettings:s] ? v : nil;
}

/** Ставит чёткий режим: интерфейс вдвое меньше числа пикселей (как 200% в Windows) */
static bool setHiDPI(CGDirectDisplayID d) {
  NSArray *modes = CFBridgingRelease(CGDisplayCopyAllDisplayModes(d, (__bridge CFDictionaryRef)@{(__bridge id)kCGDisplayShowDuplicateLowResolutionModes: @YES}));
  for (id o in modes) {
    CGDisplayModeRef m = (__bridge CGDisplayModeRef)o;
    if (CGDisplayModeGetWidth(m) == kWidth / 2 && CGDisplayModeGetPixelWidth(m) == kWidth)
      return CGDisplaySetDisplayMode(d, m, NULL) == kCGErrorSuccess;
  }
  return false;
}

/** Ждёт заданное число секунд, не блокируя системные события */
static void pump(double seconds) { CFRunLoopRunInMode(kCFRunLoopDefaultMode, seconds, false); }

static volatile sig_atomic_t stopped = 0;
/** Обработчик сигналов: только просит основной цикл завершиться */
static void onSignal(int s) { stopped = 1; }

/** Команды: state | restore | run <секунды> [--keep-monitor] */
int main(int argc, const char **argv) { @autoreleasepool {
  NSString *cmd = argc > 1 ? @(argv[1]) : @"";
  if ([cmd isEqual:@"state"]) { printState(); return 0; }
  if ([cmd isEqual:@"restore"]) {
    CGDirectDisplayID d = findMonitor();
    if (!d) d = (CGDirectDisplayID)[[NSString stringWithContentsOfFile:idFile() encoding:NSUTF8StringEncoding error:nil] intValue];
    if (!d) { say(@"номер монитора неизвестен"); return 1; }
    bool ok = setMonitor(d, true, kCGConfigurePermanently); pump(2); printState(); return ok && findMonitor() ? 0 : 1;
  }
  double seconds = argc > 2 ? atof(argv[2]) : 0;
  if (![cmd isEqual:@"run"] || seconds <= 0) { say(@"использование: mac-screen state | restore | run <секунды> [--keep-monitor]"); return 1; }
  bool keep = argc > 3 && !strcmp(argv[3], "--keep-monitor");

  CGDirectDisplayID monitor = findMonitor();
  if (!monitor) { say(@"монитор не найден, ничего не меняю"); return 1; }
  [[NSString stringWithFormat:@"%u", monitor] writeToFile:idFile() atomically:YES encoding:NSUTF8StringEncoding error:nil];
  signal(SIGTERM, onSignal); signal(SIGINT, onSignal); signal(SIGHUP, onSignal);

  CGVirtualDisplay *v = createDisplay();
  if (!v) { say(@"виртуальный экран не создался, ничего не меняю"); return 1; }
  pump(2);
  if (!CGDisplayIsActive(v.displayID) || !setHiDPI(v.displayID)) { say(@"виртуальный экран не готов"); return 1; }
  pump(1); printState();
  // Монитор отключаем, только когда виртуальный экран точно работает: без экранов остаться нельзя
  if (!keep && !setMonitor(monitor, false, kCGConfigureForAppOnly)) { setMonitor(monitor, true, kCGConfigureForAppOnly); return 1; }

  // Следим, не включил ли монитор кто-то другой
  bool was = keep; NSDate *end = [NSDate dateWithTimeIntervalSinceNow:seconds];
  while (!stopped && end.timeIntervalSinceNow > 0) {
    pump(0.25); bool now = findMonitor() != 0;
    if (now != was) { say(@"монитор %@", now ? @"ВЕРНУЛСЯ САМ" : @"пропал из списка"); printState(); was = now; }
  }
  if (!keep) { setMonitor(monitor, true, kCGConfigureForAppOnly); pump(2); }
  say(@"конец"); printState();
  (void)v; return 0;
} }
