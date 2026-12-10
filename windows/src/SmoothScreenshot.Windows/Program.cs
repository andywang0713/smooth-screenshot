using System.Drawing.Imaging;
using System.Runtime.InteropServices;

namespace SmoothScreenshot.Windows;

internal static class Program
{
    [STAThread]
    private static int Main(string[] args)
    {
        if (args is ["--self-test"]) return SelfTest.Run();
        using var instance = new Mutex(true, @"Local\SmoothScreenshot.Windows", out bool first);
        if (!first) return 0;
        Application.SetHighDpiMode(HighDpiMode.PerMonitorV2);
        Application.EnableVisualStyles();
        Application.SetCompatibleTextRenderingDefault(false);
        Application.ThreadException += (_, error) => Ui.Error(error.Exception);
        using var app = new TrayApplication();
        Application.Run(app);
        return 0;
    }
}

internal static class Ui
{
    public static readonly Color Accent = Color.FromArgb(38, 108, 228);
    public static readonly Color Ink = Color.FromArgb(32, 45, 65);

    public static void Error(Exception error) => MessageBox.Show(error.Message, "最丝滑的开源截屏软件", MessageBoxButtons.OK, MessageBoxIcon.Warning);

    public static void CopyImage(Bitmap image)
    {
        using var png = new MemoryStream();
        image.Save(png, ImageFormat.Png);
        png.Position = 0;
        var payload = new DataObject();
        payload.SetData(DataFormats.Bitmap, true, image);
        payload.SetData("PNG", false, png);
        Clipboard.SetDataObject(payload, true, 5, 60);
    }

    public static void SaveImage(Bitmap image, IWin32Window owner)
    {
        using var dialog = new SaveFileDialog
        {
            Filter = "PNG 图片|*.png|JPEG 图片|*.jpg",
            FileName = $"最丝滑的开源截屏软件-{DateTime.Now:yyyyMMdd-HHmmss}.png",
            AddExtension = true,
        };
        if (dialog.ShowDialog(owner) == DialogResult.OK)
            image.Save(dialog.FileName, dialog.FilterIndex == 2 ? ImageFormat.Jpeg : ImageFormat.Png);
    }

    public static Bitmap Grab(Rectangle area)
    {
        var bitmap = new Bitmap(area.Width, area.Height, PixelFormat.Format32bppRgb);
        try
        {
            using var graphics = Graphics.FromImage(bitmap);
            graphics.CopyFromScreen(area.Location, Point.Empty, area.Size);
            return bitmap;
        }
        catch { bitmap.Dispose(); throw; }
    }
}

internal sealed class TrayApplication : ApplicationContext
{
    private readonly NotifyIcon tray;
    private readonly Hotkeys hotkeys;
    private readonly NoteStore notes = NoteStore.Load();
    private readonly List<Form> pins = [];
    private readonly Dictionary<Guid, NoteWindow> noteWindows = [];
    private CaptureWindow? capture;
    private Rectangle? previous;
    private RecordingWindow? recorder;

    public TrayApplication()
    {
        var menu = new ContextMenuStrip();
        menu.Items.Add("截图  Ctrl+Alt+1", null, (_, _) => Capture());
        menu.Items.Add("新建贴纸  Ctrl+Alt+2", null, (_, _) => ShowNote(notes.Add()));
        menu.Items.Add("粘贴到屏幕  Ctrl+Alt+3", null, (_, _) => PastePin());
        menu.Items.Add("显示或隐藏贴图", null, (_, _) => TogglePins());
        menu.Items.Add("已保存的贴纸…", null, (_, _) => ListNotes());
        menu.Items.Add("录音…", null, (_, _) => ShowRecorder());
        menu.Items.Add(new ToolStripSeparator());
        menu.Items.Add("退出最丝滑的开源截屏软件", null, (_, _) => ExitThread());
        tray = new NotifyIcon { Icon = SystemIcons.Application, ContextMenuStrip = menu, Text = "最丝滑的开源截屏软件 Windows", Visible = true };
        tray.DoubleClick += (_, _) => Capture();
        hotkeys = new Hotkeys();
        hotkeys.Bind(1, Keys.D1, Capture);
        hotkeys.Bind(2, Keys.D2, () => ShowNote(notes.Add()));
        hotkeys.Bind(3, Keys.D3, PastePin);
        hotkeys.Bind(4, Keys.D3, TogglePins, shift: true);
        foreach (var note in notes.All.Where(note => note.Open).ToArray()) ShowNote(note);
    }

    private void Capture()
    {
        if (capture is { IsDisposed: false }) { capture.Activate(); return; }
        var screen = Screen.FromPoint(Cursor.Position).Bounds;
        try
        {
            capture = new CaptureWindow(screen, Ui.Grab(screen), previous, (bitmap, bounds) => Pin(bitmap, bounds),
                bounds => previous = bounds);
            capture.Show();
        }
        catch (Exception error) { Ui.Error(error); }
    }

    private void PastePin()
    {
        try
        {
            var origin = Cursor.Position;
            using var clip = Clipboard.GetImage();
            if (clip is not null)
            {
                Pin(new Bitmap(clip), new Rectangle(origin, clip.Size));
                return;
            }
            if (Clipboard.ContainsFileDropList())
            {
                foreach (string? file in Clipboard.GetFileDropList())
                {
                    if (file is null || !File.Exists(file)) continue;
                    if (Path.GetExtension(file).ToLowerInvariant() is not (".png" or ".jpg" or ".jpeg" or ".bmp" or ".gif")) continue;
                    using var source = Image.FromFile(file);
                    Pin(new Bitmap(source), new Rectangle(origin, source.Size));
                    return;
                }
            }
            if (Clipboard.ContainsText() && !string.IsNullOrWhiteSpace(Clipboard.GetText()))
                ShowNote(notes.Add(Clipboard.GetText()));
        }
        catch (Exception error) { Ui.Error(error); }
    }

    private void Pin(Bitmap bitmap, Rectangle bounds)
    {
        var display = Screen.FromRectangle(bounds).WorkingArea;
        float scale = Math.Min(1, Math.Min((float)display.Width / bitmap.Width, (float)display.Height / bitmap.Height));
        var size = new Size(Math.Max(1, (int)(bitmap.Width * scale)), Math.Max(1, (int)(bitmap.Height * scale)));
        var pin = new PinWindow(bitmap, new Rectangle(
            Math.Clamp(bounds.X, display.Left, display.Right - size.Width),
            Math.Clamp(bounds.Y, display.Top, display.Bottom - size.Height), size.Width, size.Height));
        pin.FormClosed += (_, _) => pins.Remove(pin);
        pins.Add(pin);
        pin.Show();
    }

    private void TogglePins()
    {
        bool show = !pins.Any(pin => pin.Visible);
        foreach (var pin in pins) { if (show) pin.Show(); else pin.Hide(); }
    }

    private void ShowNote(Note note)
    {
        if (noteWindows.TryGetValue(note.Id, out var existing)) { existing.Show(); existing.Activate(); return; }
        var window = new NoteWindow(note, notes.Save, () => notes.Remove(note.Id));
        noteWindows.Add(note.Id, window);
        window.FormClosed += (_, _) => noteWindows.Remove(note.Id);
        window.Show();
    }

    private void ListNotes()
    {
        using var dialog = new Form { Text = "已保存的贴纸", Size = new Size(520, 420),
            StartPosition = FormStartPosition.CenterScreen, MinimizeBox = false, MaximizeBox = false, TopMost = true };
        var search = new TextBox { Dock = DockStyle.Top, PlaceholderText = "搜索贴纸" };
        var list = new ListBox { Dock = DockStyle.Fill, IntegralHeight = false, DisplayMember = nameof(Note.Preview) };
        void UpdateList()
        {
            list.DataSource = notes.All.Where(note => note.Body.Contains(search.Text, StringComparison.CurrentCultureIgnoreCase)).ToList();
            if (list.Items.Count > 0) list.SelectedIndex = 0;
        }
        var open = new Button { Text = "打开", Dock = DockStyle.Bottom, Height = 34 };
        void OpenSelected() { if (list.SelectedItem is Note note) { dialog.Close(); ShowNote(note); } }
        search.TextChanged += (_, _) => UpdateList();
        list.DoubleClick += (_, _) => OpenSelected();
        open.Click += (_, _) => OpenSelected();
        dialog.Controls.Add(list);
        dialog.Controls.Add(search);
        dialog.Controls.Add(open);
        dialog.AcceptButton = open;
        UpdateList();
        dialog.ShowDialog();
    }

    private void ShowRecorder()
    {
        if (recorder is { IsDisposed: false }) { recorder.Activate(); return; }
        recorder = new RecordingWindow();
        recorder.Show();
    }

    protected override void ExitThreadCore()
    {
        if (recorder is { IsDisposed: false })
        {
            recorder.Close();
            if (!recorder.IsDisposed) return;
        }
        capture?.Close();
        foreach (var pin in pins.ToArray()) pin.Close();
        foreach (var note in noteWindows.Values.ToArray()) note.CloseForExit();
        try { notes.Save(); } catch (IOException error) { Ui.Error(error); }
        hotkeys.Dispose();
        tray.Visible = false;
        tray.Dispose();
        base.ExitThreadCore();
    }
}

internal sealed class Hotkeys : NativeWindow, IDisposable
{
    private readonly Dictionary<int, Action> actions = [];
    public Hotkeys() => CreateHandle(new CreateParams { Caption = "SmoothScreenshot global shortcut handler", Parent = new IntPtr(-3) });

    public void Bind(int id, Keys key, Action action, bool shift = false)
    {
        uint modifiers = 0x4000 | 0x0001 | 0x0002 | (shift ? 0x0004u : 0u);
        if (RegisterHotKey(Handle, id, modifiers, (uint)key)) actions.Add(id, action);
    }

    protected override void WndProc(ref Message message)
    {
        if (message.Msg == 0x0312 && actions.TryGetValue((int)message.WParam, out var action))
        {
            action();
            return;
        }
        base.WndProc(ref message);
    }

    public void Dispose()
    {
        foreach (var id in actions.Keys) UnregisterHotKey(Handle, id);
        DestroyHandle();
    }

    [DllImport("user32.dll")] private static extern bool RegisterHotKey(IntPtr hWnd, int id, uint modifiers, uint virtualKey);
    [DllImport("user32.dll")] private static extern bool UnregisterHotKey(IntPtr hWnd, int id);
}
