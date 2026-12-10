using System.Media;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.Json;

namespace SmoothScreenshot.Windows;

internal sealed class PinWindow : Form
{
    private readonly Bitmap image;
    private bool down;
    private Point cursorAtDown;
    private Point locationAtDown;

    public PinWindow(Bitmap bitmap, Rectangle bounds)
    {
        image = bitmap;
        Bounds = bounds;
        StartPosition = FormStartPosition.Manual;
        FormBorderStyle = FormBorderStyle.None;
        TopMost = true;
        ShowInTaskbar = false;
        DoubleBuffered = true;
        KeyPreview = true;
        Cursor = Cursors.SizeAll;
        var menu = new ContextMenuStrip();
        menu.Items.Add("复制", null, (_, _) => Ui.CopyImage(image));
        menu.Items.Add("另存为…", null, (_, _) => Ui.SaveImage(image, this));
        menu.Items.Add("恢复原始大小", null, (_, _) => ResizeImage((double)image.Width / Width));
        menu.Items.Add("切换半透明", null, (_, _) => Opacity = Opacity > 0.9 ? 0.55 : 1);
        menu.Items.Add("关闭贴图", null, (_, _) => Close());
        ContextMenuStrip = menu;
        Shown += (_, _) => Activate();
    }

    protected override void OnPaint(PaintEventArgs e)
    {
        e.Graphics.InterpolationMode = System.Drawing.Drawing2D.InterpolationMode.HighQualityBicubic;
        e.Graphics.DrawImage(image, ClientRectangle);
    }

    protected override void OnMouseDown(MouseEventArgs e)
    {
        if (e.Button != MouseButtons.Left) return;
        down = true;
        cursorAtDown = Cursor.Position;
        locationAtDown = Location;
        Capture = true;
    }

    protected override void OnMouseMove(MouseEventArgs e)
    {
        if (down) Location = new Point(locationAtDown.X + Cursor.Position.X - cursorAtDown.X,
            locationAtDown.Y + Cursor.Position.Y - cursorAtDown.Y);
    }

    protected override void OnMouseUp(MouseEventArgs e) { if (e.Button == MouseButtons.Left) { down = false; Capture = false; } }
    protected override void OnMouseDoubleClick(MouseEventArgs e) { if (e.Button == MouseButtons.Left) Close(); }

    protected override void OnMouseWheel(MouseEventArgs e)
    {
        if ((ModifierKeys & Keys.Control) != 0) Opacity = Math.Clamp(Opacity + Math.Sign(e.Delta) * 0.08, 0.15, 1);
        else ResizeImage(e.Delta > 0 ? 1.12 : 1 / 1.12);
    }

    protected override bool ProcessCmdKey(ref Message msg, Keys key)
    {
        switch (key)
        {
            case Keys.Escape: Close(); return true;
            case Keys.D0: ResizeImage((double)image.Width / Width); Opacity = 1; return true;
            case Keys.Add or Keys.Oemplus: ResizeImage(1.12); return true;
            case Keys.Subtract or Keys.OemMinus: ResizeImage(1 / 1.12); return true;
            default: return base.ProcessCmdKey(ref msg, key);
        }
    }

    private void ResizeImage(double factor)
    {
        var area = Screen.FromPoint(Cursor.Position).WorkingArea;
        double aspect = (double)image.Width / image.Height;
        int maximum = Math.Max(1, (int)Math.Min(area.Width, area.Height * aspect));
        int nextWidth = Math.Clamp((int)Math.Round(Width * factor), Math.Min(48, maximum), maximum);
        int nextHeight = Math.Max(1, (int)Math.Round(nextWidth / aspect));
        var pivot = PointToClient(Cursor.Position);
        double ratioX = Math.Clamp((double)pivot.X / Width, 0, 1), ratioY = Math.Clamp((double)pivot.Y / Height, 0, 1);
        SetBounds(Left + (int)(ratioX * (Width - nextWidth)), Top + (int)(ratioY * (Height - nextHeight)), nextWidth, nextHeight);
        Invalidate();
    }

    protected override void Dispose(bool disposing)
    {
        if (disposing) { ContextMenuStrip?.Dispose(); image.Dispose(); }
        base.Dispose(disposing);
    }
}

internal sealed class Note
{
    public Guid Id { get; set; } = Guid.NewGuid();
    public string Body { get; set; } = "";
    public string Family { get; set; } = "Segoe UI";
    public float Size { get; set; } = 15;
    public int Ink { get; set; } = Color.FromArgb(50, 43, 30).ToArgb();
    public int X { get; set; }
    public int Y { get; set; }
    public int Width { get; set; } = 360;
    public int Height { get; set; } = 270;
    public bool Open { get; set; }
    public string Preview => string.IsNullOrWhiteSpace(Body) ? "空白贴纸" : Body.Split('\n')[0].Trim();
}

internal sealed class NoteStore
{
    private readonly string path;
    public List<Note> All { get; }

    internal NoteStore(string path, List<Note> notes) { this.path = path; All = notes; }

    public static NoteStore Load()
    {
        string file = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "SmoothScreenshot", "notes.json");
        if (!File.Exists(file)) return new NoteStore(file, []);
        try { return new NoteStore(file, JsonSerializer.Deserialize<List<Note>>(File.ReadAllText(file)) ?? []); }
        catch (Exception error) when (error is IOException or JsonException)
        {
            string recovery = file + $".recovery-{DateTime.UtcNow:yyyyMMddHHmmssfff}";
            File.Move(file, recovery);
            return new NoteStore(file, []);
        }
    }

    public Note Add(string text = "")
    {
        var note = new Note { Body = text, X = Cursor.Position.X, Y = Cursor.Position.Y, Open = true };
        All.Add(note);
        Save();
        return note;
    }

    public void Remove(Guid id) { All.RemoveAll(note => note.Id == id); Save(); }

    public void Save()
    {
        Directory.CreateDirectory(Path.GetDirectoryName(path)!);
        var temporary = path + ".tmp";
        File.WriteAllText(temporary, JsonSerializer.Serialize(All));
        File.Move(temporary, path, true);
    }
}

internal sealed class NoteWindow : Form
{
    private readonly Note note;
    private readonly Action persist;
    private readonly TextBox editor;
    private readonly System.Windows.Forms.Timer saver = new() { Interval = 350 };
    private bool exiting;
    private Font? textFont;

    public NoteWindow(Note note, Action persist, Action remove)
    {
        this.note = note;
        this.persist = persist;
        Text = "贴纸";
        TopMost = true;
        ShowInTaskbar = false;
        FormBorderStyle = FormBorderStyle.SizableToolWindow;
        StartPosition = FormStartPosition.Manual;
        MinimumSize = new Size(290, 165);
        var area = Screen.FromPoint(new Point(note.X, note.Y)).WorkingArea;
        var w = Math.Clamp(note.Width, Math.Min(290, area.Width), area.Width);
        var h = Math.Clamp(note.Height, Math.Min(165, area.Height), area.Height);
        Bounds = new Rectangle(Math.Clamp(note.X, area.Left, area.Right - w), Math.Clamp(note.Y, area.Top, area.Bottom - h), w, h);
        var bar = new ToolStrip { GripStyle = ToolStripGripStyle.Hidden, Dock = DockStyle.Top, BackColor = Color.FromArgb(246, 228, 155) };
        var fontList = new ToolStripComboBox { AutoSize = false, Width = 112, DropDownStyle = ComboBoxStyle.DropDownList, ToolTipText = "字体" };
        fontList.Items.AddRange(FontFamily.Families.Select(family => family.Name).ToArray());
        fontList.SelectedItem = fontList.Items.Contains(note.Family) ? note.Family : "Segoe UI";
        var sizes = new ToolStripComboBox { AutoSize = false, Width = 46, Text = note.Size.ToString(), ToolTipText = "字号" };
        sizes.Items.AddRange(["11", "13", "15", "18", "22", "28", "36", "48"]);
        var color = new ToolStripButton("颜色");
        var delete = new ToolStripButton("删除");
        bar.Items.AddRange([fontList, sizes, color, delete]);
        editor = new TextBox { Text = note.Body, Dock = DockStyle.Fill, Multiline = true, BorderStyle = BorderStyle.None,
            BackColor = Color.FromArgb(255, 248, 207), ScrollBars = ScrollBars.Vertical, AcceptsReturn = true, AcceptsTab = true };
        ApplyStyle();
        Controls.Add(editor);
        Controls.Add(bar);
        fontList.SelectedIndexChanged += (_, _) =>
        {
            if (fontList.SelectedItem is string family) { note.Family = family; ApplyStyle(); ScheduleSave(); }
        };
        void ApplySize()
        {
            if (!float.TryParse(sizes.Text, out float size) || !float.IsFinite(size)) return;
            note.Size = Math.Clamp(size, 8, 100);
            ApplyStyle();
            ScheduleSave();
        }
        sizes.SelectedIndexChanged += (_, _) => ApplySize();
        sizes.Leave += (_, _) => ApplySize();
        sizes.KeyDown += (_, e) => { if (e.KeyCode == Keys.Enter) { ApplySize(); editor.Focus(); e.SuppressKeyPress = true; } };
        color.Click += (_, _) =>
        {
            using var dialog = new ColorDialog { FullOpen = true, Color = Color.FromArgb(note.Ink) };
            if (dialog.ShowDialog(this) == DialogResult.OK) { note.Ink = dialog.Color.ToArgb(); ApplyStyle(); ScheduleSave(); }
        };
        delete.Click += (_, _) =>
        {
            if (MessageBox.Show(this, "删除这张贴纸？", "最丝滑的开源截屏软件", MessageBoxButtons.OKCancel, MessageBoxIcon.Question) != DialogResult.OK) return;
            remove();
            Close();
        };
        editor.TextChanged += (_, _) => ScheduleSave();
        ResizeEnd += (_, _) => ScheduleSave();
        saver.Tick += (_, _) => { saver.Stop(); Save(); };
        Shown += (_, _) => { note.Open = true; editor.Focus(); ScheduleSave(); };
        FormClosing += (_, _) => { saver.Stop(); note.Open = exiting; Save(); };
    }

    private void ApplyStyle()
    {
        var old = textFont;
        textFont = new Font(note.Family, float.IsFinite(note.Size) ? Math.Clamp(note.Size, 8, 100) : 15);
        editor.Font = textFont;
        editor.ForeColor = Color.FromArgb(note.Ink);
        old?.Dispose();
    }

    private void ScheduleSave() { saver.Stop(); saver.Start(); }

    private void Save()
    {
        note.Body = editor.Text;
        var bounds = WindowState == FormWindowState.Normal ? Bounds : RestoreBounds;
        (note.X, note.Y, note.Width, note.Height) = (bounds.X, bounds.Y, bounds.Width, bounds.Height);
        try { persist(); } catch (IOException error) { Ui.Error(error); }
    }

    public void CloseForExit() { exiting = true; Close(); }

    protected override void Dispose(bool disposing)
    {
        if (disposing) { saver.Dispose(); textFont?.Dispose(); }
        base.Dispose(disposing);
    }
}

internal sealed class RecordingWindow : Form
{
    private const string Alias = "smooth-screenshot_microphone";
    private readonly string directory = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "SmoothScreenshot", "recordings");
    private readonly ListBox recordings = new() { Dock = DockStyle.Fill, IntegralHeight = false };
    private readonly Button start = new() { Text = "录制", AutoSize = true };
    private readonly Button pause = new() { Text = "暂停", AutoSize = true, Enabled = false };
    private readonly Button stop = new() { Text = "停止并保存", AutoSize = true, Enabled = false };
    private bool recording;
    private bool paused;
    private SoundPlayer? player;

    public RecordingWindow()
    {
        Text = "最丝滑的开源截屏软件 · 麦克风录音";
        Size = new Size(530, 410);
        StartPosition = FormStartPosition.CenterScreen;
        var bar = new FlowLayoutPanel { Dock = DockStyle.Top, Height = 43, Padding = new Padding(6) };
        var play = new Button { Text = "回放", AutoSize = true };
        var export = new Button { Text = "导出…", AutoSize = true };
        bar.Controls.AddRange([start, pause, stop, play, export]);
        Controls.Add(recordings);
        Controls.Add(bar);
        Directory.CreateDirectory(directory);
        Reload();
        start.Click += (_, _) => Execute(Start);
        pause.Click += (_, _) => Execute(Pause);
        stop.Click += (_, _) => Execute(Stop);
        play.Click += (_, _) => Execute(() =>
        {
            if (recordings.SelectedItem is not string name) return;
            player?.Dispose();
            player = new SoundPlayer(Path.Combine(directory, name));
            player.Play();
        });
        export.Click += (_, _) => Execute(() =>
        {
            if (recordings.SelectedItem is not string name) return;
            using var dialog = new SaveFileDialog { Filter = "WAV 音频|*.wav", FileName = name, AddExtension = true };
            if (dialog.ShowDialog(this) == DialogResult.OK) File.Copy(Path.Combine(directory, name), dialog.FileName, true);
        });
        FormClosing += (_, e) =>
        {
            if (recording)
            {
                try { Stop(); }
                catch (Exception error) { e.Cancel = true; Ui.Error(error); }
            }
            if (!e.Cancel) { player?.Stop(); player?.Dispose(); }
        };
    }

    private static void Execute(Action action) { try { action(); } catch (Exception error) { Ui.Error(error); } }

    private void Reload()
    {
        recordings.Items.Clear();
        recordings.Items.AddRange(Directory.GetFiles(directory, "*.wav").OrderByDescending(File.GetLastWriteTime)
            .Select(path => Path.GetFileName(path)!).ToArray());
        if (recordings.Items.Count > 0) recordings.SelectedIndex = 0;
    }

    private void Start()
    {
        player?.Stop();
        Command($"open new type waveaudio alias {Alias}");
        try { Command($"record {Alias}"); }
        catch { Command($"close {Alias}"); throw; }
        recording = true;
        start.Enabled = false;
        pause.Enabled = stop.Enabled = true;
    }

    private void Pause()
    {
        Command($"{(paused ? "resume" : "pause")} {Alias}");
        paused = !paused;
        pause.Text = paused ? "继续" : "暂停";
    }

    private void Stop()
    {
        Command($"stop {Alias}");
        var path = Path.Combine(directory, $"最丝滑的开源截屏软件-{DateTime.Now:yyyyMMdd-HHmmss-fff}.wav");
        Command($"save {Alias} \"{path}\"");
        Command($"close {Alias}");
        recording = paused = false;
        start.Enabled = true;
        pause.Enabled = stop.Enabled = false;
        pause.Text = "暂停";
        Reload();
    }

    private static void Command(string command)
    {
        int error = mciSendString(command, null, 0, IntPtr.Zero);
        if (error == 0) return;
        var message = new StringBuilder(512);
        mciGetErrorString(error, message, message.Capacity);
        throw new InvalidOperationException($"Windows 录音失败（{error}）{message}");
    }

    [DllImport("winmm.dll", CharSet = CharSet.Unicode)] private static extern int mciSendString(string command, StringBuilder? result, int resultLength, IntPtr callback);
    [DllImport("winmm.dll", CharSet = CharSet.Unicode)] private static extern bool mciGetErrorString(int code, StringBuilder result, int resultLength);
}
