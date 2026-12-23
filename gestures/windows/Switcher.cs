// Свой список окон для жеста тремя пальцами: выбор ходит как курсор по сетке и не перескакивает через край.
// Системный Alt+Tab не подходит: он ходит по кругу и не сообщает, где в нём строки.
using System;
using System.Collections.Generic;
using System.Drawing;
using System.Runtime.InteropServices;
using System.Text;
using System.Windows.Forms;

/// <summary>Окно со списком открытых окон и живыми миниатюрами</summary>
class Switcher : Form {
  [StructLayout(LayoutKind.Sequential)] struct Rect { public int L, T, R, B; }
  [StructLayout(LayoutKind.Sequential)] struct Place { public int Size, Flags, Show; public Point Min, Max; public Rect Normal; }
  // Структуры dwmapi упакованы без выравнивания
  [StructLayout(LayoutKind.Sequential, Pack = 1)] struct ThumbInfo { public int Flags; public Rect To, From; public byte Opacity; public int Visible, ClientOnly; }
  [StructLayout(LayoutKind.Sequential)] struct MouseInput { public int Type; public IntPtr Shift; public int Data, Flags, Time; public IntPtr Extra; }
  delegate bool EnumProc(IntPtr w, IntPtr p);
  [DllImport("user32.dll")] static extern bool EnumWindows(EnumProc f, IntPtr p);
  [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr w);
  [DllImport("user32.dll")] static extern bool IsIconic(IntPtr w);
  [DllImport("user32.dll")] static extern IntPtr GetWindow(IntPtr w, int c);
  [DllImport("user32.dll", EntryPoint = "GetWindowLongPtrW")] static extern IntPtr GetLong(IntPtr w, int i);
  [DllImport("user32.dll", EntryPoint = "GetClassLongPtrW")] static extern IntPtr GetClassLong(IntPtr w, int i);
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int InternalGetWindowText(IntPtr w, StringBuilder s, int n);
  [DllImport("user32.dll")] static extern bool GetWindowPlacement(IntPtr w, ref Place p);
  [DllImport("user32.dll")] static extern IntPtr SendMessageTimeout(IntPtr w, int m, IntPtr a, IntPtr b, int f, int ms, out IntPtr r);
  [DllImport("user32.dll")] static extern bool SetWindowPos(IntPtr w, IntPtr after, int x, int y, int cx, int cy, int f);
  [DllImport("user32.dll")] static extern bool ShowWindow(IntPtr w, int c);
  [DllImport("user32.dll")] static extern bool SetForegroundWindow(IntPtr w);
  [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
  [DllImport("user32.dll")] static extern void SwitchToThisWindow(IntPtr w, bool alt);
  [DllImport("user32.dll")] static extern uint SendInput(uint n, MouseInput[] i, int size);
  [DllImport("dwmapi.dll")] static extern int DwmGetWindowAttribute(IntPtr w, int a, out int v, int size);
  [DllImport("dwmapi.dll")] static extern int DwmSetWindowAttribute(IntPtr w, int a, ref int v, int size);
  [DllImport("dwmapi.dll")] static extern int DwmRegisterThumbnail(IntPtr to, IntPtr from, out IntPtr id);
  [DllImport("dwmapi.dll")] static extern int DwmUnregisterThumbnail(IntPtr id);
  [DllImport("dwmapi.dll")] static extern int DwmUpdateThumbnailProperties(IntPtr id, ref ThumbInfo i);

  /// <summary>Одна плитка списка</summary>
  class Tile { public IntPtr Window, Thumb; public string Title; public double Aspect; public Icon Icon; public int Row; public Rectangle Box; }

  readonly List<Tile> tiles = new List<Tile>();
  int selected, header, gap; Font font;
  /// <summary>Открыт ли список</summary>
  public bool Active { get; private set; }

  public Switcher() {
    FormBorderStyle = FormBorderStyle.None; ShowInTaskbar = false; StartPosition = FormStartPosition.Manual;
    BackColor = Color.FromArgb(32, 32, 32); DoubleBuffered = true;
    // Окно создаём заранее, чтобы первый жест не ждал
    int round = 2; DwmSetWindowAttribute(Handle, 33, ref round, 4);
  }

  /// <summary>Окно не забирает фокус и не попадает в список окон</summary>
  protected override CreateParams CreateParams { get { var p = base.CreateParams; p.ExStyle |= 0x08000000 | 0x80 | 0x8; return p; } }
  protected override bool ShowWithoutActivation { get { return true; } }

  /// <summary>Показывать ли окно в списке: те же правила, что у Alt+Tab</summary>
  static bool Listed(IntPtr w) {
    if (!IsWindowVisible(w)) return false;
    long ex = GetLong(w, -20).ToInt64(); bool app = (ex & 0x40000) != 0;
    if (!app && ((ex & 0x80) != 0 || (ex & 0x08000000) != 0 || GetWindow(w, 4) != IntPtr.Zero)) return false;
    // Скрытые системой окна: другие рабочие столы и уснувшие приложения
    int cloaked; return DwmGetWindowAttribute(w, 14, out cloaked, 4) != 0 || cloaked == 0;
  }

  /// <summary>Значок окна; не отвечает — берём значок класса</summary>
  static Icon IconOf(IntPtr w) {
    IntPtr h = IntPtr.Zero;
    foreach (int kind in new[] { 2, 0, 1 }) if (h == IntPtr.Zero) SendMessageTimeout(w, 0x7F, (IntPtr)kind, IntPtr.Zero, 2, 30, out h);
    if (h == IntPtr.Zero) h = GetClassLong(w, -34); if (h == IntPtr.Zero) h = GetClassLong(w, -14);
    try { return h == IntPtr.Zero ? null : Icon.FromHandle(h); } catch (ArgumentException) { return null; }
  }

  /// <summary>Собирает окна; порядок — от последнего использованного</summary>
  void Collect() {
    tiles.Clear();
    EnumWindows(delegate(IntPtr w, IntPtr p) {
      if (w == Handle || !Listed(w)) return true;
      var s = new StringBuilder(200); if (InternalGetWindowText(w, s, 200) == 0) return true;
      var place = new Place { Size = Marshal.SizeOf(typeof(Place)) }; GetWindowPlacement(w, ref place);
      Rect r = place.Normal; double a = r.B > r.T ? (double)(r.R - r.L) / (r.B - r.T) : 1.5;
      if (place.Show == 3) { var b = Screen.FromHandle(w).WorkingArea; a = (double)b.Width / b.Height; }
      tiles.Add(new Tile { Window = w, Title = s.ToString(), Aspect = Math.Max(0.6, Math.Min(2.2, a)), Icon = IconOf(w) });
      return true;
    }, IntPtr.Zero);
  }

  /// <summary>Раскладывает плитки по строкам и ставит окно по центру экрана</summary>
  void Arrange() {
    var area = Screen.FromPoint(Cursor.Position).WorkingArea;
    float dpi; using (var g = CreateGraphics()) dpi = g.DpiX / 96f;
    header = (int)(34 * dpi); gap = (int)(18 * dpi); if (font != null) font.Dispose(); font = new Font("Segoe UI", 12 * dpi, GraphicsUnit.Pixel);
    int width = 0, height = 0; int limit = (int)(area.Width * 0.88);
    // Не помещается по высоте — уменьшаем плитки и раскладываем заново
    for (double h = area.Height * 0.21; ; h *= 0.88) {
      int x = gap, y = gap, row = 0; width = 0;
      foreach (var t in tiles) {
        int w = Math.Max((int)(h * t.Aspect), (int)(130 * dpi));
        if (x > gap && x + w + gap > limit) { x = gap; y += (int)h + header + gap; row++; }
        t.Row = row; t.Box = new Rectangle(x, y, w, (int)h + header); x += w + gap; width = Math.Max(width, x);
      }
      height = y + (int)h + header + gap;
      if (height <= area.Height * 0.9 || h < 60) break;
    }
    // Каждую строку ставим по центру
    for (int row = 0; ; row++) {
      var line = tiles.FindAll(delegate(Tile t) { return t.Row == row; }); if (line.Count == 0) break;
      int shift = (width - gap - line[line.Count - 1].Box.Right) / 2; foreach (var t in line) t.Box.Offset(shift, 0);
    }
    SetWindowPos(Handle, (IntPtr)(-1), area.X + (area.Width - width) / 2, area.Y + (area.Height - height) / 2, width, height, 0x10);
  }

  /// <summary>Открывает список; выбрано предыдущее окно, как в Alt+Tab</summary>
  void Open() {
    Collect(); if (tiles.Count == 0) return;
    selected = Math.Min(1, tiles.Count - 1); Arrange();
    foreach (var t in tiles) {
      if (IsIconic(t.Window) || DwmRegisterThumbnail(Handle, t.Window, out t.Thumb) != 0) { t.Thumb = IntPtr.Zero; continue; }
      var i = new ThumbInfo { Flags = 1 | 4 | 8, Opacity = 255, Visible = 1 };
      i.To = new Rect { L = t.Box.Left, T = t.Box.Top + header, R = t.Box.Right, B = t.Box.Bottom };
      DwmUpdateThumbnailProperties(t.Thumb, ref i);
    }
    Active = true; Invalidate(); ShowWindow(Handle, 4);
    SetWindowPos(Handle, (IntPtr)(-1), 0, 0, 0, 0, 0x13);
  }

  /// <summary>Двигает выбор на одно окно; на краю остаётся на месте</summary>
  public void Go(string way) {
    if (!Active) { Open(); return; }
    var now = tiles[selected]; int next = selected;
    if (way == "1" || way == "-1") {
      int i = selected + (way == "1" ? 1 : -1);
      if (i >= 0 && i < tiles.Count && tiles[i].Row == now.Row) next = i;
    } else {
      // В соседней строке берём плитку, ближайшую по горизонтали
      int row = now.Row + (way == "down" ? 1 : -1), best = int.MaxValue, center = now.Box.Left + now.Box.Width / 2;
      for (int i = 0; i < tiles.Count; i++) {
        int d = Math.Abs(tiles[i].Box.Left + tiles[i].Box.Width / 2 - center);
        if (tiles[i].Row == row && d < best) { best = d; next = i; }
      }
    }
    if (next != selected) { selected = next; Invalidate(); Update(); }
  }

  /// <summary>Самопроверка: проходит по списку до всех краёв и описывает путь без названий окон</summary>
  public string Test() {
    var o = new StringBuilder(); Go("1"); if (!Active) return "окон нет";
    o.Append("окон " + tiles.Count + ", строк " + (tiles[tiles.Count - 1].Row + 1) + ", список " + Width + "x" + Height + ", миниатюр " + tiles.FindAll(delegate(Tile t) { return t.Thumb != IntPtr.Zero; }).Count);
    foreach (string way in new[] { "up", "1", "down", "-1", "up" }) {
      o.Append("; " + way + ":"); for (int i = 0; i < tiles.Count + 2; i++) { Go(way); if (i < 6 || i > tiles.Count) o.Append(" " + selected); }
      Application.DoEvents(); System.Threading.Thread.Sleep(150);
    }
    Active = false; ShowWindow(Handle, 0); foreach (var t in tiles) if (t.Thumb != IntPtr.Zero) DwmUnregisterThumbnail(t.Thumb);
    return o.ToString();
  }

  /// <summary>Закрывает список и переходит в выбранное окно</summary>
  public bool Finish() {
    if (!Active) return true;
    Active = false; var w = tiles[selected].Window;
    // Пустое движение мыши: без ввода от нашей программы Windows не даёт ей менять переднее окно
    SendInput(1, new[] { new MouseInput { Flags = 1 } }, Marshal.SizeOf(typeof(MouseInput)));
    if (IsIconic(w)) ShowWindow(w, 9);
    SetForegroundWindow(w); if (GetForegroundWindow() != w) SwitchToThisWindow(w, true);
    ShowWindow(Handle, 0);
    foreach (var t in tiles) if (t.Thumb != IntPtr.Zero) DwmUnregisterThumbnail(t.Thumb);
    return GetForegroundWindow() == w;
  }

  /// <summary>Рисует подписи, значки и рамку выбора; миниатюры поверх выводит Windows</summary>
  protected override void OnPaint(PaintEventArgs e) {
    var g = e.Graphics; int icon = header * 2 / 3, pad = gap / 3;
    for (int i = 0; i < tiles.Count; i++) {
      var t = tiles[i]; var b = t.Box;
      if (i == selected) {
        var frame = Rectangle.Inflate(b, pad, pad);
        using (var fill = new SolidBrush(Color.FromArgb(58, 58, 58))) g.FillRectangle(fill, frame);
        using (var pen = new Pen(Color.FromArgb(96, 170, 255), Math.Max(3, pad / 2))) g.DrawRectangle(pen, frame);
      }
      if (t.Icon != null) try { g.DrawIcon(t.Icon, new Rectangle(b.Left, b.Top + (header - icon) / 2, icon, icon)); } catch (Exception) { t.Icon = null; }
      TextRenderer.DrawText(g, t.Title, font, new Rectangle(b.Left + icon + pad, b.Top, b.Width - icon - pad, header), Color.White, TextFormatFlags.VerticalCenter | TextFormatFlags.EndEllipsis | TextFormatFlags.NoPrefix);
      // У свёрнутого окна миниатюры нет
      if (t.Thumb == IntPtr.Zero) using (var empty = new SolidBrush(Color.FromArgb(46, 46, 46))) g.FillRectangle(empty, b.Left, b.Top + header, b.Width, b.Height - header);
    }
  }
}
