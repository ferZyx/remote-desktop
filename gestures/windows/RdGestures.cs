// Жесты тачпада для RustDesk: читает касания, пока открыт сеанс, и отправляет жесты на Mac.
// Собирается компилятором из состава Windows (C# 5), установка ничего не требует.
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Net.Sockets;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
using System.Windows.Forms;
using Microsoft.Win32;

/// <summary>Одно касание тачпада</summary>
struct Touch { public int Id; public double X, Y; }

/// <summary>Чтение касаний из отчётов тачпада через системную hid.dll</summary>
static class Hid {
  [DllImport("hid.dll")] static extern int HidP_GetCaps(byte[] prep, byte[] caps);
  [DllImport("hid.dll")] static extern int HidP_GetValueCaps(int type, byte[] caps, ref ushort count, byte[] prep);
  [DllImport("hid.dll")] static extern int HidP_GetUsageValue(int type, ushort page, ushort link, ushort usage, out uint value, byte[] prep, byte[] report, uint length);
  [DllImport("hid.dll")] static extern int HidP_GetUsages(int type, ushort page, ushort link, [Out] ushort[] list, ref uint count, byte[] prep, byte[] report, uint length);
  [DllImport("user32.dll")] static extern uint GetRawInputDeviceInfo(IntPtr device, uint command, byte[] data, ref uint size);
  const int Ok = 0x00110000;

  /// <summary>Описание тачпада: куда в отчёте кладутся пальцы и какой он ширины</summary>
  public class Device { public byte[] Prep; public List<ushort> Fingers = new List<ushort>(); public double Width = 1; }

  /// <summary>Читает описание устройства</summary>
  public static Device Open(IntPtr handle) {
    uint size = 0; GetRawInputDeviceInfo(handle, 0x20000005, null, ref size);
    var d = new Device { Prep = new byte[size] };
    GetRawInputDeviceInfo(handle, 0x20000005, d.Prep, ref size);
    var caps = new byte[64]; if (HidP_GetCaps(d.Prep, caps) != Ok) return null;
    ushort n = BitConverter.ToUInt16(caps, 48); var values = new byte[n * 72];
    if (HidP_GetValueCaps(0, values, ref n, d.Prep) != Ok) return null;
    for (int i = 0; i < n; i++) {
      int o = i * 72;
      // Страница 1, назначение 0x30 — координата X; у каждого пальца своя группа
      if (BitConverter.ToUInt16(values, o) == 1 && BitConverter.ToUInt16(values, o + 56) == 0x30) {
        d.Fingers.Add(BitConverter.ToUInt16(values, o + 6)); d.Width = BitConverter.ToInt32(values, o + 44);
      }
    }
    d.Fingers.Sort(); return d;
  }

  /// <summary>Сколько пальцев в кадре; 0 — это продолжение предыдущего отчёта</summary>
  public static int Count(Device d, byte[] r) { uint v; return HidP_GetUsageValue(0, 0x0D, 0, 0x54, out v, d.Prep, r, (uint)r.Length) == Ok ? (int)v : 0; }

  /// <summary>Достаёт из отчёта до limit пальцев; поднятые учитываются в счёте, но не возвращаются</summary>
  public static int Read(Device d, byte[] r, int limit, List<Touch> result) {
    int used = 0;
    foreach (ushort link in d.Fingers) {
      if (used >= limit) break;
      uint id, x, y, len = 16; var on = new ushort[16];
      if (HidP_GetUsageValue(0, 0x0D, link, 0x51, out id, d.Prep, r, (uint)r.Length) != Ok) continue;
      HidP_GetUsageValue(0, 1, link, 0x30, out x, d.Prep, r, (uint)r.Length);
      HidP_GetUsageValue(0, 1, link, 0x31, out y, d.Prep, r, (uint)r.Length);
      bool down = HidP_GetUsages(0, 0x0D, link, on, ref len, d.Prep, r, (uint)r.Length) == Ok && Array.IndexOf(on, (ushort)0x42, 0, (int)len) >= 0;
      used++;
      if (down) result.Add(new Touch { Id = (int)id, X = x / d.Width, Y = y / d.Width });
    }
    return used;
  }
}

/// <summary>Вне сеанса повторяет стандартные жесты Windows: в её настройках они выключены, чтобы не мешать RustDesk</summary>
static class WindowsActions {
  [DllImport("user32.dll")] static extern void keybd_event(byte key, byte scan, uint flags, UIntPtr extra);
  const byte Tab = 0x09, Ctrl = 0x11, Win = 0x5B, Left = 0x25, Right = 0x27, D = 0x44;
  static Switcher list;

  /// <summary>Нажимает или отпускает клавишу</summary>
  static void Key(byte k, bool down) { bool extended = k == Win || k == Left || k == Right; keybd_event(k, 0, (extended ? 1u : 0u) | (down ? 0u : 2u), UIntPtr.Zero); }

  /// <summary>Нажимает сочетание клавиш</summary>
  static void Chord(params byte[] keys) { used = Environment.TickCount; foreach (byte k in keys) Key(k, true); for (int i = keys.Length - 1; i >= 0; i--) Key(keys[i], false); }

  static int used = Environment.TickCount - 100000;
  /// <summary>Повторно отпускает наши клавиши: RustDesk, выйдя вперёд, перехватывает клавиатуру и может не пропустить отпускание</summary>
  public static void ReleaseAll() {
    // Только сразу после нашего жеста, иначе отпустили бы то, что держит сам пользователь
    if (Environment.TickCount - used > 3000) return;
    foreach (byte k in new[] { Win, Ctrl, Tab }) Key(k, false);
  }

  /// <summary>Выполняет жест; щипок пропускает, его Windows обрабатывает сама</summary>
  public static void Run(string c, string v) {
    if (c == "t") {
      if (list == null) list = new Switcher();
      if (v != "e") list.Go(v); else if (!list.Finish()) Program.Log("Windows не дала перейти в выбранное окно");
    } else if (c == "s") {
      if (v == "up") Chord(Win, Tab); else if (v == "down") Chord(Win, D);
      else Chord(Ctrl, Win, v == "right" ? Right : Left);
    }
  }
}

/// <summary>Распознаёт жесты по кадрам касаний; размеры — в долях ширины тачпада</summary>
class Recognizer {
  // Пороги подобраны по журналу: обычный свайп владельца — 0,05–0,06, дрожание пальцев — до 0,01
  const double First = 0.008, RowStep = 0.07, Vertical = 0.04, Four = 0.04, Pinch = 0.03, Pan = 0.006;
  /// <summary>Какие жесты выключены в Windows и достаются нам; включённые она выполняет сама</summary>
  public bool Three = true, FourOn = true;
  /// <summary>Сколько вести пальцы до следующего окна: чем больше, тем медленнее листание</summary>
  public double Step = 0.065;
  readonly Action<string, string> send; readonly Action<string> log;
  Dictionary<int, Touch> last = new Dictionary<int, Touch>();
  int most, frames, steps; double x, y, sumX, sumY, startGap, lastGap, farGap; bool zoom, pan, apps, done;
  public int Seen { get { return frames; } }
  int touched, began; int firstStep;
  /// <summary>Идёт ли жест, у которого Mac ждёт конца. Без касаний дольше 20 секунд считаем, что конец потерян</summary>
  public bool Held { get { return (apps || zoom || pan) && Environment.TickCount - touched < 20000; } }
  public Recognizer(Action<string, string> send, Action<string> log) { this.send = send; this.log = log; }

  /// <summary>Заканчивает жест: все пальцы подняты</summary>
  public void End() {
    // Короткое касание тремя пальцами без движения — нажатие: плей/пауза. Вне сеанса его выполняет сама Windows
    bool tap = most == 3 && !apps && !done && Environment.TickCount - began < 350 && sumX < 0.03 && sumY < 0.03;
    if (tap) send("m", "play");
    // Итог касания: по нему видно, чего не хватило до жеста. Одиночные касания не пишем
    if (most > 1) log(string.Format(CultureInfo.InvariantCulture, "касание: пальцев {0}, кадров {1}, путь x {2:F2} y {3:F2}, щипок {4:F2}, шагов {5}, до первого {7} мс, итог {6}", most, frames, sumX, sumY, farGap, steps, zoom ? "щипок" : pan ? "прокрутка" : apps ? "программы" : done ? "свайп" : tap ? "нажатие" : "нет жеста", firstStep)); firstStep = 0;
    // Конец отправляем трижды: UDP может потерять пакет
    for (int i = 0; i < 3; i++) { if (zoom) send("z", "e"); if (pan) send("p", "e"); if (apps) send("t", "e"); }
    zoom = pan = apps = done = false; most = frames = steps = 0; x = y = sumX = sumY = farGap = 0; last.Clear();
  }

  /// <summary>Расстояние между двумя пальцами</summary>
  static double Gap(List<Touch> t) { double a = t[0].X - t[1].X, b = t[0].Y - t[1].Y; return Math.Sqrt(a * a + b * b); }

  /// <summary>Обрабатывает один кадр</summary>
  public void Frame(List<Touch> t) {
    if (t.Count == 0) { End(); return; }
    frames++; touched = Environment.TickCount; if (frames == 1) began = touched;
    // Сдвиг считаем только по пальцам, которые были и в прошлом кадре: потерянный на миг палец жест не обрывает
    double dx = 0, dy = 0; int common = 0;
    foreach (var f in t) { Touch old; if (last.TryGetValue(f.Id, out old)) { dx += f.X - old.X; dy += f.Y - old.Y; common++; } }
    if (common > 0) { dx /= common; dy /= common; }
    bool same = common == t.Count && t.Count == last.Count;
    last.Clear(); foreach (var f in t) last[f.Id] = f;
    if (t.Count > most) {
      // Добавился палец: это уже другой жест
      most = t.Count; x = y = 0; if (!apps && (pan || zoom)) { send(pan ? "p" : "z", "e"); pan = zoom = false; }
      if (most == 2) { startGap = lastGap = Gap(t); send("p", "h"); }
      return;
    }
    x += dx; y += dy; sumX += Math.Abs(dx); sumY += Math.Abs(dy);
    if (most == 2) { if (t.Count == 2) Two(t, dx, dy, same); }
    else if (apps) Apps(dx, dy);
    else if (done) return;
    else if (most == 3 && Three) {
      if (Math.Abs(y) > Vertical && Math.Abs(y) > Math.Abs(x)) { done = true; send("s", y < 0 ? "up" : "down"); }
      else if (Math.Abs(x) > First && Math.Abs(x) > 1.5 * Math.Abs(y)) { apps = true; steps++; firstStep = Environment.TickCount - began; send("t", x > 0 ? "1" : "-1"); x = y = 0; }
    } else if (most >= 4 && FourOn && Math.Max(Math.Abs(x), Math.Abs(y)) > Four) {
      done = true;
      // Столы едут за пальцами, так принято и на Mac, и в Windows
      if (Math.Abs(x) > Math.Abs(y)) send("s", x < 0 ? "right" : "left"); else send("s", y < 0 ? "up" : "down");
    }
  }

  /// <summary>Листает список программ: быстрое движение проходит больше, медленное остаётся точным</summary>
  void Apps(double dx, double dy) {
    x += dx * Gain(dx); y += dy;
    while (true) {
      // Второй шаг труднее остальных: короткий жест должен перейти ровно на одно окно
      double k = steps == 1 ? 1.7 : 1;
      if (Math.Abs(x) >= Step * k) { int d = Math.Sign(x); send("t", d > 0 ? "1" : "-1"); x -= d * Step * k; y = 0; steps++; }
      else if (Math.Abs(y) >= RowStep * k) { int d = Math.Sign(y); send("t", d > 0 ? "down" : "up"); y -= d * RowStep * k; x = 0; steps++; }
      else break;
    }
  }
  /// <summary>Множитель от скорости: 1 для медленного движения, до 1,6 для быстрого</summary>
  static double Gain(double d) { return 1 + Math.Min(0.6, Math.Abs(d) / 0.015); }

  /// <summary>Два пальца: прокрутка или щипок, что началось первым</summary>
  void Two(List<Touch> t, double dx, double dy, bool same) {
    double gap = Gap(t); if (!same) { lastGap = gap; return; }
    double change = Math.Abs(gap - startGap), moved = Math.Sqrt(x * x + y * y); farGap = Math.Max(farGap, change);
    if (!zoom && !pan) {
      // Щипок — это когда пальцы расходятся заметнее, чем сдвигаются вместе
      if (change > Pinch && change > 1.5 * moved) { zoom = true; lastGap = gap; send("z", "b"); }
      else if (moved > Pan && moved > change) { pan = true; send("p", "b"); dx = x; dy = y; }
    }
    if (zoom && gap > 0.01 && Math.Abs(gap / lastGap - 1) > 0.002) { send("z", (gap / lastGap - 1).ToString("F4", CultureInfo.InvariantCulture)); lastGap = gap; }
    if (pan && (dx != 0 || dy != 0)) send("p", dx.ToString("F5", CultureInfo.InvariantCulture) + "," + dy.ToString("F5", CultureInfo.InvariantCulture));
  }
}

/// <summary>Ловит PrintScreen, пока впереди сеанс: RustDesk эту клавишу на Mac не передаёт</summary>
class PrintKey {
  delegate IntPtr Hook(int code, IntPtr message, IntPtr data);
  [DllImport("user32.dll", SetLastError = true)] static extern IntPtr SetWindowsHookEx(int type, Hook f, IntPtr module, uint thread);
  [DllImport("user32.dll")] static extern bool UnhookWindowsHookEx(IntPtr hook);
  [DllImport("user32.dll")] static extern IntPtr CallNextHookEx(IntPtr hook, int code, IntPtr message, IntPtr data);
  [DllImport("kernel32.dll", CharSet = CharSet.Unicode)] static extern IntPtr GetModuleHandle(string name);
  readonly Action pressed; readonly Hook onKey; // поле, чтобы сборщик мусора не удалил обработчик
  IntPtr hook; bool down;
  public PrintKey(Action pressed) { this.pressed = pressed; onKey = OnKey; }

  /// <summary>Включает или снимает перехват. Включаем при входе в сеанс: последний поставленный получает клавишу раньше RustDesk</summary>
  public void Set(bool on) {
    if (on == (hook != IntPtr.Zero)) return;
    if (!on) { UnhookWindowsHookEx(hook); hook = IntPtr.Zero; return; }
    down = false; hook = SetWindowsHookEx(13, onKey, GetModuleHandle(null), 0);
    if (hook == IntPtr.Zero) Program.Log("перехват PrintScreen не создан: " + Marshal.GetLastWin32Error());
  }

  /// <summary>Забирает только PrintScreen, остальные клавиши сразу передаёт дальше</summary>
  IntPtr OnKey(int code, IntPtr message, IntPtr data) {
    // 0x2C — код PrintScreen
    if (code != 0 || Marshal.ReadInt32(data) != 0x2C) return CallNextHookEx(hook, code, message, data);
    int m = message.ToInt32(); bool press = m == 0x100 || m == 0x104;
    // Если RustDesk оказался первым, нажатие он съел и до нас дошло только отпускание. Автоповтор не считаем
    if (!down) pressed();
    down = press; return (IntPtr)1;
  }
}

/// <summary>Скрытое окно, которое получает касания и отправляет жесты</summary>
class Program : Form {
  [StructLayout(LayoutKind.Sequential)] struct RawDevice { public ushort Page, Usage; public uint Flags; public IntPtr Window; }
  [DllImport("user32.dll", SetLastError = true)] static extern bool RegisterRawInputDevices(RawDevice[] d, uint n, uint size);
  [DllImport("user32.dll")] static extern uint GetRawInputData(IntPtr h, uint command, byte[] data, ref uint size, uint header);
  delegate void WindowEvent(IntPtr hook, uint e, IntPtr w, int o, int c, uint thread, uint time);
  [DllImport("user32.dll")] static extern IntPtr SetWinEventHook(uint min, uint max, IntPtr module, WindowEvent f, uint pid, uint thread, uint flags);
  readonly System.Windows.Forms.Timer release = new System.Windows.Forms.Timer { Interval = 400 };
  readonly System.Windows.Forms.Timer alive = new System.Windows.Forms.Timer { Interval = 300 };
  WindowEvent onWindow; // поле, чтобы сборщик мусора не удалил обработчик
  [DllImport("user32.dll")] static extern bool SetProcessDpiAwarenessContext(IntPtr c);
  [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
  [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr w, out uint pid);
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetWindowText(IntPtr w, StringBuilder s, int n);

  static readonly string Dir = AppDomain.CurrentDomain.BaseDirectory;
  readonly Dictionary<IntPtr, Hid.Device> devices = new Dictionary<IntPtr, Hid.Device>();
  readonly List<Touch> touches = new List<Touch>();
  readonly UdpClient udp = new UdpClient();
  readonly Recognizer recognizer; readonly PrintKey print;
  int expected, got; long number; IntPtr lastWindow; bool active, toMac;

  /// <summary>Пишет строку в журнал рядом с программой</summary>
  public static void Log(string s) {
    try {
      string f = Path.Combine(Dir, "gestures.log");
      if (File.Exists(f) && new FileInfo(f).Length > 500000) File.Delete(f);
      File.AppendAllText(f, DateTime.Now.ToString("HH:mm:ss.fff ") + s + Environment.NewLine);
    } catch (IOException) { }
  }

  Program(string mac) {
    udp.Connect(mac, 21190);
    recognizer = new Recognizer(delegate(string c, string v) {
      if (!toMac) { WindowsActions.Run(c, v); if (c == "s") Log("Windows: " + c + " " + v); return; }
      Send(c, v);
      if (c == "s" || c == "m" || v == "b") Log("отправлено " + c + " " + v);
    }, delegate(string t) { if (toMac || !t.StartsWith("касание: пальцев 2")) Log(t); });
    // Отправляем уже после выхода из перехвата: Windows ждёт его ответа и держит всю клавиатуру
    print = new PrintKey(delegate { BeginInvoke(new Action(delegate { Send("m", "shot"); Log("отправлено m shot"); })); });
    // Следим за сменой окна сразу, а не при первом касании: Windows решает о жесте в его начале
    // Неподвижные пальцы ничего не присылают, а Mac через 1,5 секунды тишины закрыл бы список программ
    alive.Tick += delegate { if (toMac && recognizer.Held) Send("k", "k"); };
    alive.Start();
    onWindow = delegate { SessionActive(); };
    release.Tick += delegate { release.Stop(); WindowsActions.ReleaseAll(); };
    SetWinEventHook(3, 3, IntPtr.Zero, onWindow, 0, 0, 0);
    var d = new[] { new RawDevice { Page = 0x0D, Usage = 5, Flags = 0x100, Window = Handle } };
    Log("запуск, Mac " + mac + ", тачпад " + RegisterRawInputDevices(d, 1, (uint)Marshal.SizeOf(typeof(RawDevice))));
    // Только теперь у окна есть дескриптор, раньше BeginInvoke падает
    BeginInvoke(new Action(delegate { SessionActive(); }));
  }

  /// <summary>Отправляет команду на Mac</summary>
  void Send(string c, string v) {
    // Номер — время в миллисекундах, но всегда больше предыдущего
    number = Math.Max(number + 1, (DateTime.UtcNow.Ticks - 621355968000000000L) / 10000);
    byte[] b = Encoding.ASCII.GetBytes(number + " " + c + " " + v);
    try { udp.Send(b, b.Length); } catch (SocketException e) { Log("отправка: " + e.Message); }
  }

  /// <summary>Окно остаётся скрытым</summary>
  protected override void SetVisibleCore(bool value) { base.SetVisibleCore(false); }

  /// <summary>Выключен ли жест в настройках Windows: иначе он сработал бы дважды</summary>
  static bool Off(string name) {
    object v = Registry.GetValue(@"HKEY_CURRENT_USER\Software\Microsoft\Windows\CurrentVersion\PrecisionTouchPad", name, null);
    return v is int && (int)v == 0;
  }

  /// <summary>Проверяет, что впереди окно сеанса RustDesk, а не его главное окно</summary>
  bool SessionActive() {
    IntPtr w = GetForegroundWindow(); if (w == lastWindow) return active;
    lastWindow = w; bool was = active; active = false; string name = "?";
    try {
      uint pid; GetWindowThreadProcessId(w, out pid); var title = new StringBuilder(256); GetWindowText(w, title, 256);
      using (var p = Process.GetProcessById((int)pid)) { name = p.ProcessName; active = name.ToLowerInvariant() == "rustdesk" && title.ToString() != "RustDesk"; }
    } catch (ArgumentException) { }
    if (active != was) Log(active ? "сеанс впереди" : "сеанс не впереди");
    print.Set(active);
    // Клавиши отпускаем дважды: сразу и когда RustDesk уже точно забрал клавиатуру
    if (active && !was) { WindowsActions.ReleaseAll(); release.Stop(); release.Start(); }
    return active;
  }

  protected override void WndProc(ref Message m) { if (m.Msg == 0xFF) OnRaw(m.LParam); base.WndProc(ref m); }

  /// <summary>Разбирает системное сообщение с отчётами тачпада</summary>
  void OnRaw(IntPtr handle) {
    // Куда идёт жест, решаем в его начале: список окон Alt+Tab сам становится передним окном
    if (recognizer.Seen == 0) { toMac = SessionActive(); recognizer.Step = toMac ? 0.065 : 0.07; recognizer.Three = Off("ThreeFingerSlideEnabled"); recognizer.FourOn = Off("FourFingerSlideEnabled"); }
    uint size = 0; GetRawInputData(handle, 0x10000003, null, ref size, 24);
    var raw = new byte[size]; if (GetRawInputData(handle, 0x10000003, raw, ref size, 24) != size || BitConverter.ToInt32(raw, 0) != 2) return;
    IntPtr id = (IntPtr)BitConverter.ToInt64(raw, 8); Hid.Device d;
    if (!devices.TryGetValue(id, out d)) { d = devices[id] = Hid.Open(id); Log(d == null ? "тачпад не читается" : "тачпад: групп пальцев " + d.Fingers.Count + ", ширина " + d.Width); }
    if (d == null) return;
    int length = BitConverter.ToInt32(raw, 24), count = BitConverter.ToInt32(raw, 28);
    for (int i = 0; i < count; i++) {
      var r = new byte[length]; Array.Copy(raw, 32 + i * length, r, 0, length);
      // Кадр с несколькими пальцами может прийти частями: число пальцев указано только в первой
      int n = Hid.Count(d, r); if (n > 0) { expected = n; got = 0; touches.Clear(); }
      if (expected == 0) continue;
      got += Hid.Read(d, r, expected - got, touches);
      if (got >= expected) { recognizer.Frame(new List<Touch>(touches)); expected = touches.Count == 0 ? 0 : expected; got = 0; touches.Clear(); }
    }
  }

  /// <summary>Адрес Mac берётся из файла mac.txt рядом с программой</summary>
  [STAThread] static void Main(string[] args) {
    // --test: показать список на секунду и записать в журнал, как ходит выбор
    if (args.Length > 0 && args[0] == "--test") {
      SetProcessDpiAwarenessContext((IntPtr)(-4));
      try { Log("проверка: " + new Switcher().Test()); } catch (Exception e) { Log("проверка: " + e); } return;
    }
    bool first; using (new Mutex(true, "RdGestures", out first)) {
      if (!first) return;
      // Без этого список окон на экране с масштабом 200% был бы размытым
      SetProcessDpiAwarenessContext((IntPtr)(-4));
      // Планировщик Windows запускает задачи с пониженным приоритетом, для жестов это заметная задержка
      using (var me = Process.GetCurrentProcess()) me.PriorityClass = ProcessPriorityClass.High;
      try { Application.Run(new Program(File.ReadAllText(Path.Combine(Dir, "mac.txt")).Trim())); } catch (Exception e) { Log("ошибка: " + e); }
    }
  }
}
