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

/// <summary>Отключает жесты Windows тремя и четырьмя пальцами на время сеанса и возвращает как было</summary>
static class WindowsGestures {
  const string Key = @"Software\Microsoft\Windows\CurrentVersion\PrecisionTouchPad";
  static readonly string[] Names = { "ThreeFingerSlideEnabled", "FourFingerSlideEnabled" };
  static readonly string Saved = Path.Combine(AppDomain.CurrentDomain.BaseDirectory, "saved-gestures.txt");
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern IntPtr SendMessageTimeout(IntPtr w, uint m, IntPtr a, string b, uint flags, uint ms, out IntPtr r);

  /// <summary>Сообщает системе, что настройки тачпада изменились</summary>
  static void Notify() { IntPtr r; SendMessageTimeout((IntPtr)0xFFFF, 0x1A, IntPtr.Zero, Key, 2, 200, out r); }

  /// <summary>Запоминает настройки пользователя и отключает жесты</summary>
  public static void Disable() {
    using (var k = Registry.CurrentUser.CreateSubKey(Key)) {
      // Файл уже есть — жесты отключены нами, исходные значения не перезаписываем
      if (!File.Exists(Saved)) {
        var lines = new List<string>(); foreach (string n in Names) lines.Add(n + "=" + (k.GetValue(n) ?? "none"));
        File.WriteAllLines(Saved, lines.ToArray());
      }
      foreach (string n in Names) k.SetValue(n, 0, RegistryValueKind.DWord);
    }
    Notify();
  }

  /// <summary>Возвращает настройки пользователя; без сохранённого файла ничего не делает</summary>
  public static bool Restore() {
    if (!File.Exists(Saved)) return false;
    using (var k = Registry.CurrentUser.CreateSubKey(Key))
      foreach (string line in File.ReadAllLines(Saved)) {
        string[] v = line.Split('='); if (v.Length != 2) continue;
        // Значения не было — действовал стандартный вариант Windows
        if (v[1] == "none") k.DeleteValue(v[0], false); else k.SetValue(v[0], unchecked((int)long.Parse(v[1])), RegistryValueKind.DWord);
      }
    File.Delete(Saved); Notify(); return true;
  }
}

/// <summary>Распознаёт жесты по кадрам касаний; размеры — в долях ширины тачпада</summary>
class Recognizer {
  readonly Action<string, string> send; readonly Action<string> log;
  int most; double farX, farY, farGap; int frames;
  Dictionary<int, Touch> start = new Dictionary<int, Touch>();
  int fingers; double startGap, lastGap, stepX; bool zoom, apps, done;
  public Recognizer(Action<string, string> send, Action<string> log) { this.send = send; this.log = log; }

  /// <summary>Заканчивает текущий жест</summary>
  public void End() {
    // Итог касания: по нему видно, чего не хватило до жеста. Одиночные касания не пишем
    if (most > 1) log(string.Format(CultureInfo.InvariantCulture, "касание: пальцев {0}, кадров {1}, сдвиг x {2:F2} y {3:F2}, щипок {4:F2}, итог {5}", most, frames, farX, farY, farGap, zoom ? "щипок" : apps ? "программы" : done ? "свайп" : "нет жеста"));
    most = frames = 0; farX = farY = farGap = 0;
    // Конец отправляем трижды: UDP может потерять пакет
    for (int i = 0; i < 3; i++) { if (zoom) send("z", "e"); if (apps) send("t", "e"); }
    zoom = apps = done = false; fingers = 0; start.Clear();
  }

  /// <summary>Расстояние между двумя пальцами</summary>
  static double Gap(List<Touch> t) { double x = t[0].X - t[1].X, y = t[0].Y - t[1].Y; return Math.Sqrt(x * x + y * y); }

  /// <summary>Обрабатывает один кадр</summary>
  public void Frame(List<Touch> t) {
    if (t.Count == 0) { End(); return; }
    most = Math.Max(most, t.Count); frames++;
    bool same = t.Count == fingers; foreach (var f in t) same = same && start.ContainsKey(f.Id);
    if (!same) {
      // Пальцы убирают не одновременно: после жеста тремя не начинаем щипок двумя
      if (t.Count < fingers && (done || apps || zoom)) { if (zoom) End(); done = true; }
      bool block = done; bool keep = apps; if (!keep && zoom) End();
      start.Clear(); foreach (var f in t) start[f.Id] = f;
      fingers = t.Count; done = block; if (t.Count == 2) startGap = lastGap = Gap(t);
      stepX = 0; return;
    }
    double dx = 0, dy = 0;
    foreach (var f in t) { dx += f.X - start[f.Id].X; dy += f.Y - start[f.Id].Y; }
    dx /= t.Count; dy /= t.Count;
    if (Math.Abs(dx) > Math.Abs(farX)) farX = dx; if (Math.Abs(dy) > Math.Abs(farY)) farY = dy;

    if (t.Count == 2 && !done) {
      double gap = Gap(t), change = Math.Abs(gap - startGap); farGap = Math.Max(farGap, change);
      // Щипок — это когда пальцы расходятся заметнее, чем сдвигаются вместе
      if (!zoom && change > 0.05 && change > 1.5 * Math.Sqrt(dx * dx + dy * dy)) { zoom = true; lastGap = gap; send("z", "b"); }
      else if (zoom && gap > 0.01 && Math.Abs(gap / lastGap - 1) > 0.002) { send("z", (gap / lastGap - 1).ToString("F4", CultureInfo.InvariantCulture)); lastGap = gap; }
    } else if (t.Count == 3 && !done) {
      if (!apps && Math.Abs(dy) > 0.08 && Math.Abs(dy) > Math.Abs(dx)) { done = true; send("s", dy < 0 ? "up" : "down"); }
      // Первый шаг по программам, дальше — ещё шаг на каждые 9% ширины
      else if (Math.Abs(dx - stepX) > (apps ? 0.09 : 0.07) && (apps || Math.Abs(dx) > Math.Abs(dy))) { apps = true; send("t", dx > stepX ? "1" : "-1"); stepX = dx; }
    } else if (t.Count >= 4 && !done && Math.Max(Math.Abs(dx), Math.Abs(dy)) > 0.08) {
      done = true;
      // Как на Mac: столы едут за пальцами
      if (Math.Abs(dx) > Math.Abs(dy)) send("s", dx < 0 ? "right" : "left"); else send("s", dy < 0 ? "up" : "down");
    }
  }
}

/// <summary>Скрытое окно, которое получает касания и отправляет жесты</summary>
class Program : Form {
  [StructLayout(LayoutKind.Sequential)] struct RawDevice { public ushort Page, Usage; public uint Flags; public IntPtr Window; }
  [DllImport("user32.dll", SetLastError = true)] static extern bool RegisterRawInputDevices(RawDevice[] d, uint n, uint size);
  [DllImport("user32.dll")] static extern uint GetRawInputData(IntPtr h, uint command, byte[] data, ref uint size, uint header);
  delegate void WindowEvent(IntPtr hook, uint e, IntPtr w, int o, int c, uint thread, uint time);
  [DllImport("user32.dll")] static extern IntPtr SetWinEventHook(uint min, uint max, IntPtr module, WindowEvent f, uint pid, uint thread, uint flags);
  WindowEvent onWindow; // поле, чтобы сборщик мусора не удалил обработчик
  [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
  [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr w, out uint pid);
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetWindowText(IntPtr w, StringBuilder s, int n);

  static readonly string Dir = AppDomain.CurrentDomain.BaseDirectory;
  readonly Dictionary<IntPtr, Hid.Device> devices = new Dictionary<IntPtr, Hid.Device>();
  readonly List<Touch> touches = new List<Touch>();
  readonly UdpClient udp = new UdpClient();
  readonly Recognizer recognizer;
  int expected, got; long number; IntPtr lastWindow; bool active;

  /// <summary>Пишет строку в журнал рядом с программой</summary>
  static void Log(string s) {
    try {
      string f = Path.Combine(Dir, "gestures.log");
      if (File.Exists(f) && new FileInfo(f).Length > 500000) File.Delete(f);
      File.AppendAllText(f, DateTime.Now.ToString("HH:mm:ss.fff ") + s + Environment.NewLine);
    } catch (IOException) { }
  }

  Program(string mac) {
    udp.Connect(mac, 21190);
    recognizer = new Recognizer(delegate(string c, string v) {
      // Номер — время в миллисекундах, но всегда больше предыдущего
      number = Math.Max(number + 1, (DateTime.UtcNow.Ticks - 621355968000000000L) / 10000);
      byte[] b = Encoding.ASCII.GetBytes(number + " " + c + " " + v);
      try { udp.Send(b, b.Length); } catch (SocketException e) { Log("отправка: " + e.Message); }
      if (c != "z" || v == "b") Log("отправлено " + c + " " + v);
    }, Log);
    // Следим за сменой окна сразу, а не при первом касании: Windows решает о жесте в его начале
    onWindow = delegate { SessionActive(); };
    SetWinEventHook(3, 3, IntPtr.Zero, onWindow, 0, 0, 0);
    FormClosed += delegate { WindowsGestures.Restore(); };
    var d = new[] { new RawDevice { Page = 0x0D, Usage = 5, Flags = 0x100, Window = Handle } };
    Log("запуск, Mac " + mac + ", тачпад " + RegisterRawInputDevices(d, 1, (uint)Marshal.SizeOf(typeof(RawDevice))));
    // Только теперь у окна есть дескриптор, раньше BeginInvoke падает
    BeginInvoke(new Action(delegate { SessionActive(); }));
  }

  /// <summary>Окно остаётся скрытым</summary>
  protected override void SetVisibleCore(bool value) { base.SetVisibleCore(false); }

  /// <summary>Проверяет, что впереди окно сеанса RustDesk, а не его главное окно</summary>
  bool SessionActive() {
    IntPtr w = GetForegroundWindow(); if (w == lastWindow) return active;
    lastWindow = w; bool was = active; active = false; string name = "?";
    try {
      uint pid; GetWindowThreadProcessId(w, out pid); var title = new StringBuilder(256); GetWindowText(w, title, 256);
      using (var p = Process.GetProcessById((int)pid)) { name = p.ProcessName; active = name.ToLowerInvariant() == "rustdesk" && title.ToString() != "RustDesk"; }
    } catch (ArgumentException) { }
    Log("окно: " + name + (active ? " (сеанс)" : ""));
    try {
      if (active && !was) { WindowsGestures.Disable(); Log("жесты Windows отключены"); }
      if (!active && was) { recognizer.End(); expected = 0; if (WindowsGestures.Restore()) Log("жесты Windows возвращены"); }
    } catch (Exception e) { Log("жесты Windows: " + e.Message); }
    return active;
  }

  protected override void WndProc(ref Message m) { if (m.Msg == 0xFF) OnRaw(m.LParam); base.WndProc(ref m); }

  /// <summary>Разбирает системное сообщение с отчётами тачпада</summary>
  void OnRaw(IntPtr handle) {
    if (!SessionActive()) { if (expected != 0) { recognizer.End(); expected = 0; } return; }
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
    // После аварийного завершения сначала возвращаем настройки пользователя
    WindowsGestures.Restore();
    if (args.Length > 0 && args[0] == "--restore") return;
    bool first; using (new Mutex(true, "RdGestures", out first)) {
      if (!first) return;
      try { Application.Run(new Program(File.ReadAllText(Path.Combine(Dir, "mac.txt")).Trim())); } catch (Exception e) { Log("ошибка: " + e); }
    }
  }
}
