using System.Drawing.Drawing2D;

namespace SmoothScreenshot.Windows;

internal enum CaptureTool { Select, Rectangle, Arrow, Pen, Text, Pixelate }
internal sealed record Mark(CaptureTool Tool, Point[] Points, Color Ink, float Stroke, string? Text = null, float Size = 20);

internal sealed class CaptureWindow : Form
{
    private readonly Bitmap screen;
    private readonly Rectangle desktop;
    private readonly Rectangle? previous;
    private readonly Action<Bitmap, Rectangle> pin;
    private readonly Action<Rectangle> remember;
    private readonly FlowLayoutPanel tools = new()
    {
        AutoSize = true, AutoSizeMode = AutoSizeMode.GrowAndShrink, WrapContents = true,
        BackColor = Color.White, Padding = new Padding(4), Visible = false,
    };
    private readonly Label status = new() { AutoSize = true, Padding = new Padding(4, 7, 4, 0) };
    private readonly List<Mark> marks = [];
    private readonly Stack<Mark> redo = [];
    private readonly Dictionary<CaptureTool, Button> toolButtons = [];
    private Rectangle selection;
    private Rectangle selectionAtDrag;
    private Point start;
    private List<Point>? stroke;
    private bool selecting;
    private bool moving;
    private bool snappingToSquare;
    private bool busy;
    private int edges;
    private CaptureTool tool;
    private Color ink = Color.FromArgb(226, 58, 56);
    private readonly NumericUpDown fontSize = new() { Minimum = 10, Maximum = 96, Value = 22, Width = 52 };
    private readonly NumericUpDown width = new() { Minimum = 1, Maximum = 32, Value = 3, Width = 44 };
    private TextBox? editor;
    private CancellationTokenSource? translation;
    private Bitmap? replacement;
    private IReadOnlyList<TextBlock> loading = [];

    public CaptureWindow(Rectangle desktop, Bitmap screen, Rectangle? previous, Action<Bitmap, Rectangle> pin, Action<Rectangle> remember)
    {
        this.desktop = desktop;
        this.screen = screen;
        this.previous = previous;
        this.pin = pin;
        this.remember = remember;
        FormBorderStyle = FormBorderStyle.None;
        StartPosition = FormStartPosition.Manual;
        Bounds = desktop;
        AutoScaleMode = AutoScaleMode.None;
        ShowInTaskbar = false;
        TopMost = true;
        KeyPreview = true;
        DoubleBuffered = true;
        Cursor = Cursors.Cross;
        Font = new Font("Segoe UI", 9.5f);
        foreach (var item in new[] { (CaptureTool.Select, "选区"), (CaptureTool.Rectangle, "红框"),
                     (CaptureTool.Arrow, "箭头"), (CaptureTool.Pen, "画笔"), (CaptureTool.Text, "文字"), (CaptureTool.Pixelate, "马赛克") })
        {
            var name = item.Item1;
            toolButtons[name] = Button(item.Item2, () => SetTool(name));
        }
        var color = Button("颜色", () =>
        {
            using var dialog = new ColorDialog { Color = ink, FullOpen = true };
            if (dialog.ShowDialog(this) != DialogResult.OK) return;
            ink = dialog.Color;
            if (editor is not null) editor.ForeColor = ink;
        });
        tools.Controls.Add(width);
        tools.Controls.Add(fontSize);
        fontSize.ValueChanged += (_, _) =>
        {
            if (editor is not null) editor.Font = new Font("Segoe UI", (float)fontSize.Value, GraphicsUnit.Pixel);
        };
        Button("撤销", Undo);
        Button("提取文字", async () => await Recognize(false));
        Button("翻译", async () => await Recognize(true));
        Button("截长图", LongCapture);
        Button("尺寸", EditSize);
        Button("保存", Save);
        Button("贴图", FinishPin);
        Button("复制", Copy);
        Button("取消", Close);
        tools.Controls.Add(status);
        Controls.Add(tools);
        SetTool(CaptureTool.Select);
        Shown += (_, _) => { Bounds = desktop; Activate(); };
    }

    private Button Button(string text, Action action)
    {
        var button = new Button { Text = text, AutoSize = true, Height = 30, Margin = new Padding(1),
            FlatStyle = FlatStyle.Flat, ForeColor = Ui.Ink, Padding = new Padding(3, 0, 3, 0), TabStop = false };
        button.FlatAppearance.BorderSize = 0;
        button.Click += (_, _) => action();
        tools.Controls.Add(button);
        return button;
    }

    private void SetTool(CaptureTool selected)
    {
        if (editor is not null) FinishText(true);
        tool = selected;
        foreach (var (kind, button) in toolButtons)
            button.BackColor = kind == selected ? Color.FromArgb(219, 235, 255) : Color.White;
        Cursor = selected == CaptureTool.Text ? Cursors.IBeam : Cursors.Cross;
    }

    protected override void OnPaint(PaintEventArgs e)
    {
        var graphics = e.Graphics;
        graphics.DrawImageUnscaled(screen, 0, 0);
        using (var mask = new SolidBrush(Color.FromArgb(128, 12, 25, 44)))
        using (var outside = new Region(ClientRectangle))
        {
            outside.Exclude(selection);
            graphics.FillRegion(mask, outside);
        }
        if (selection.IsEmpty) return;
        var state = graphics.Save();
        graphics.SetClip(selection);
        if (replacement is not null) graphics.DrawImageUnscaled(replacement, selection.Location);
        graphics.TranslateTransform(selection.X, selection.Y);
        var canvas = new Rectangle(Point.Empty, selection.Size);
        DrawMarks(graphics, canvas);
        if (stroke is { Count: > 0 }) Render.DrawMark(graphics, screen, selection.Location,
            new Mark(tool, stroke.ToArray(), ink, (float)width.Value));
        foreach (var block in loading)
        {
            using var cover = new SolidBrush(Color.FromArgb(240, 232, 239, 249));
            graphics.FillRectangle(cover, block.Bounds);
            using var bar = new SolidBrush(Color.FromArgb(155, 174, 196));
            var body = Rectangle.Inflate(block.Bounds, -3, -5);
            if (body.Width > 0 && body.Height > 0) graphics.FillRectangle(bar, body);
        }
        graphics.Restore(state);
        using var border = new Pen(Ui.Accent, 2);
        graphics.DrawRectangle(border, selection.X, selection.Y, Math.Max(1, selection.Width - 1), Math.Max(1, selection.Height - 1));
    }

    private void DrawMarks(Graphics graphics, Rectangle canvas)
    {
        graphics.SetClip(canvas, CombineMode.Intersect);
        graphics.SmoothingMode = SmoothingMode.AntiAlias;
        foreach (var mark in marks)
            Render.DrawMark(graphics, replacement ?? screen, replacement is null ? selection.Location : Point.Empty, mark);
    }

    protected override void OnMouseDown(MouseEventArgs e)
    {
        if (e.Button == MouseButtons.Right) { if (!busy) { if (!selection.IsEmpty) Reset(); else Close(); } return; }
        if (busy || e.Button != MouseButtons.Left) return;
        if (editor is not null) { FinishText(true); return; }
        start = e.Location;
        var inside = selection.Contains(e.Location);
        edges = tool == CaptureTool.Select ? ResizeEdges(e.Location) : 0;
        moving = (inside && tool == CaptureTool.Select) || edges != 0;
        if (moving)
        {
            selectionAtDrag = selection;
            tools.Visible = false;
        }
        else if (inside && tool == CaptureTool.Text)
        {
            StartText(e.Location);
            return;
        }
        else if (inside && tool != CaptureTool.Select)
        {
            stroke = [Local(e.Location)];
        }
        else
        {
            Reset();
            selecting = true;
            snappingToSquare = (ModifierKeys & Keys.Shift) != 0;
        }
        Capture = true;
    }

    protected override void OnMouseMove(MouseEventArgs e)
    {
        if (selecting)
        {
            var end = e.Location;
            if (snappingToSquare)
            {
                int distance = Math.Min(Math.Abs(end.X - start.X), Math.Abs(end.Y - start.Y));
                end = new Point(start.X + Math.Sign(end.X - start.X) * distance, start.Y + Math.Sign(end.Y - start.Y) * distance);
            }
            selection = Rectangle.Intersect(ClientRectangle, Render.Between(start, end));
            Invalidate();
        }
        else if (moving)
        {
            if (edges == 0)
            {
                selection.X = Math.Clamp(selectionAtDrag.X + e.X - start.X, 0, Width - selection.Width);
                selection.Y = Math.Clamp(selectionAtDrag.Y + e.Y - start.Y, 0, Height - selection.Height);
            }
            else
            {
                var r = selectionAtDrag;
                int left = (edges & 1) != 0 ? Math.Clamp(e.X, 0, r.Right - 8) : r.Left;
                int right = (edges & 2) != 0 ? Math.Clamp(e.X, r.Left + 8, Width) : r.Right;
                int top = (edges & 4) != 0 ? Math.Clamp(e.Y, 0, r.Bottom - 8) : r.Top;
                int bottom = (edges & 8) != 0 ? Math.Clamp(e.Y, r.Top + 8, Height) : r.Bottom;
                selection = Rectangle.FromLTRB(left, top, right, bottom);
            }
            Invalidate();
        }
        else if (stroke is not null)
        {
            var point = Local(e.Location);
            if (tool == CaptureTool.Pen || stroke.Count == 1) stroke.Add(point);
            else stroke[1] = point;
            Invalidate();
        }
    }

    protected override void OnMouseUp(MouseEventArgs e)
    {
        if (e.Button != MouseButtons.Left) return;
        Capture = false;
        if (selecting || moving)
        {
            selecting = moving = false;
            if (selection.Width < 8 || selection.Height < 8) selection = Rectangle.Empty;
            PositionTools();
        }
        if (stroke is { Count: > 1 })
        {
            marks.Add(new Mark(tool, stroke.ToArray(), ink, (float)width.Value));
            redo.Clear();
        }
        stroke = null;
        Invalidate();
    }

    protected override void OnMouseDoubleClick(MouseEventArgs e)
    {
        if (tool == CaptureTool.Select && selection.Contains(e.Location) && !busy) Copy();
    }

    private int ResizeEdges(Point point)
    {
        if (selection.IsEmpty || !Rectangle.Inflate(selection, 5, 5).Contains(point) || marks.Count != 0 || replacement is not null) return 0;
        bool left = Math.Abs(point.X - selection.Left) <= 5, right = Math.Abs(point.X - selection.Right) <= 5;
        bool top = Math.Abs(point.Y - selection.Top) <= 5, bottom = Math.Abs(point.Y - selection.Bottom) <= 5;
        return (left ? 1 : 0) | (right ? 2 : 0) | (top ? 4 : 0) | (bottom ? 8 : 0);
    }

    private Point Local(Point point) => new(Math.Clamp(point.X - selection.X, 0, Math.Max(0, selection.Width - 1)),
        Math.Clamp(point.Y - selection.Y, 0, Math.Max(0, selection.Height - 1)));

    private void PositionTools()
    {
        if (selection.IsEmpty) { tools.Visible = false; return; }
        tools.MaximumSize = new Size(Math.Max(240, Width - 16), 0);
        tools.PerformLayout();
        var size = tools.GetPreferredSize(tools.MaximumSize);
        int x = Math.Clamp(selection.Left, 0, Math.Max(0, Width - size.Width));
        int y = selection.Bottom + size.Height + 6 <= Height ? selection.Bottom + 6 : Math.Max(0, selection.Top - size.Height - 6);
        tools.Location = new Point(x, y);
        status.Text = busy ? "正在翻译… Esc 取消" : $"{selection.Width} × {selection.Height}";
        tools.Visible = true;
    }

    private void EditSize()
    {
        if (selection.IsEmpty || busy || replacement is not null || marks.Count != 0) return;
        using var dialog = new Form { Text = "选区尺寸（像素）", StartPosition = FormStartPosition.CenterParent,
            ClientSize = new Size(300, 105), FormBorderStyle = FormBorderStyle.FixedDialog, MaximizeBox = false,
            MinimizeBox = false, ShowInTaskbar = false };
        var fields = new FlowLayoutPanel { Dock = DockStyle.Fill, Padding = new Padding(12), WrapContents = true };
        var w = new NumericUpDown { Minimum = 8, Maximum = Width - selection.Left, Value = selection.Width, Width = 85 };
        var h = new NumericUpDown { Minimum = 8, Maximum = Height - selection.Top, Value = selection.Height, Width = 85 };
        var accept = new Button { Text = "确定", DialogResult = DialogResult.OK };
        var cancel = new Button { Text = "取消", DialogResult = DialogResult.Cancel };
        fields.Controls.AddRange([new Label { Text = "宽", Width = 20 }, w, new Label { Text = "高", Width = 20 }, h, accept, cancel]);
        dialog.Controls.Add(fields);
        dialog.CancelButton = cancel;
        dialog.AcceptButton = accept;
        if (dialog.ShowDialog(this) != DialogResult.OK) return;
        selection.Size = new Size((int)w.Value, (int)h.Value);
        PositionTools();
        Invalidate();
    }

    private void StartText(Point point)
    {
        editor = new TextBox { Location = point, Multiline = true, AcceptsReturn = true,
            Size = new Size(Math.Min(380, Math.Max(90, selection.Right - point.X)), Math.Min(115, Math.Max(36, selection.Bottom - point.Y))),
            Font = new Font("Segoe UI", (float)fontSize.Value, GraphicsUnit.Pixel), ForeColor = ink,
            BackColor = Color.White, BorderStyle = BorderStyle.FixedSingle, ScrollBars = ScrollBars.Vertical };
        Controls.Add(editor);
        editor.BringToFront();
        editor.Focus();
    }

    private void FinishText(bool keep)
    {
        if (editor is null) return;
        if (keep && !string.IsNullOrWhiteSpace(editor.Text))
        {
            var rect = Render.Between(Local(editor.Location), Local(new Point(editor.Right - 1, editor.Bottom - 1)));
            marks.Add(new Mark(CaptureTool.Text, [rect.Location, new Point(rect.Right, rect.Bottom)],
                ink, 0, editor.Text, (float)fontSize.Value));
            redo.Clear();
        }
        editor.Dispose();
        editor = null;
        Invalidate();
    }

    private void Undo()
    {
        if (busy) return;
        if (marks.Count > 0)
        {
            redo.Push(marks[^1]);
            marks.RemoveAt(marks.Count - 1);
        }
        else
        {
            replacement?.Dispose();
            replacement = null;
        }
        Invalidate();
    }

    private void Reset()
    {
        selection = Rectangle.Empty;
        marks.Clear();
        redo.Clear();
        replacement?.Dispose();
        replacement = null;
        tools.Visible = false;
        Invalidate();
    }

    private Bitmap Composite()
    {
        FinishText(true);
        var bitmap = replacement is null ? screen.Clone(selection, screen.PixelFormat) : new Bitmap(replacement);
        using var graphics = Graphics.FromImage(bitmap);
        DrawMarks(graphics, new Rectangle(Point.Empty, bitmap.Size));
        return bitmap;
    }

    private Rectangle ScreenSelection() => new(desktop.X + selection.X, desktop.Y + selection.Y, selection.Width, selection.Height);
    private void Copy() { if (selection.IsEmpty || busy) return; using var image = Composite(); Ui.CopyImage(image); remember(ScreenSelection()); Close(); }
    private void Save() { if (selection.IsEmpty || busy) return; using var image = Composite(); Ui.SaveImage(image, this); }
    private void FinishPin() { if (selection.IsEmpty || busy) return; var bounds = ScreenSelection(); pin(Composite(), bounds); remember(bounds); Close(); }

    private void LongCapture()
    {
        if (selection.IsEmpty || busy) return;
        var area = ScreenSelection();
        var desktopCopy = screen.Clone(selection, screen.PixelFormat);
        Hide();
        using var dialog = new ScrollWindow(area, desktopCopy, pin);
        dialog.ShowDialog();
        Close();
    }

    private async Task Recognize(bool translate)
    {
        if (selection.IsEmpty || busy) return;
        FinishText(true);
        using var source = replacement is null ? screen.Clone(selection, screen.PixelFormat) : new Bitmap(replacement);
        using var operation = new CancellationTokenSource();
        translation = operation;
        busy = true;
        PositionTools();
        try
        {
            var blocks = await TextTools.Read(source, operation.Token);
            if (blocks.Count == 0) throw new InvalidOperationException("选区里没有识别到文字。");
            operation.Token.ThrowIfCancellationRequested();
            if (translate)
            {
                loading = blocks.Where(block => !TextTools.IsLiteral(block.Text)).ToArray();
                Invalidate();
                var result = await TextTools.Translate(blocks, operation.Token);
                operation.Token.ThrowIfCancellationRequested();
                var next = TextTools.Paint(source, result);
                replacement?.Dispose();
                replacement = next;
            }
            else
            {
                Clipboard.SetText(string.Join(Environment.NewLine, blocks.Select(block => block.Text)));
                status.Text = "识别文字已复制";
            }
        }
        catch (OperationCanceledException) { }
        catch (Exception error) { if (!IsDisposed) Ui.Error(error); }
        finally
        {
            loading = [];
            translation = null;
            busy = false;
            if (!IsDisposed) { PositionTools(); Invalidate(); }
        }
    }

    protected override bool ProcessCmdKey(ref Message message, Keys key)
    {
        if (key == Keys.Escape)
        {
            if (busy) translation?.Cancel();
            else if (editor is not null) FinishText(false);
            else if (!selection.IsEmpty) Reset();
            else Close();
            return true;
        }
        if (editor is not null)
        {
            if (key == (Keys.Control | Keys.Enter)) { FinishText(true); return true; }
            return base.ProcessCmdKey(ref message, key);
        }
        if (busy) return base.ProcessCmdKey(ref message, key);
        switch (key)
        {
            case Keys.R when previous is { } prior:
                prior.Offset(-desktop.X, -desktop.Y);
                var restored = Rectangle.Intersect(prior, ClientRectangle);
                if (restored.Width < 8 || restored.Height < 8) return true;
                Reset(); selection = restored; PositionTools(); Invalidate(); return true;
            case Keys.T: SetTool(CaptureTool.Text); return true;
            case Keys.I: EditSize(); return true;
            case Keys.Enter: Copy(); return true;
            case Keys.Control | Keys.T: FinishPin(); return true;
            case Keys.Control | Keys.S: Save(); return true;
            case Keys.Control | Keys.Z: Undo(); return true;
            case Keys.Control | Keys.Y:
                if (redo.TryPop(out var mark)) { marks.Add(mark); Invalidate(); }
                return true;
            case Keys.Control | Keys.A:
                Reset(); selection = ClientRectangle; PositionTools(); Invalidate(); return true;
            default: return base.ProcessCmdKey(ref message, key);
        }
    }

    protected override void Dispose(bool disposing)
    {
        if (disposing)
        {
            translation?.Cancel();
            replacement?.Dispose();
            screen.Dispose();
        }
        base.Dispose(disposing);
    }
}

internal static class Render
{
    public static Rectangle Between(Point a, Point b) =>
        Rectangle.FromLTRB(Math.Min(a.X, b.X), Math.Min(a.Y, b.Y), Math.Max(a.X, b.X), Math.Max(a.Y, b.Y));

    public static void DrawMark(Graphics graphics, Bitmap source, Point offset, Mark mark)
    {
        using var pen = new Pen(mark.Ink, Math.Max(1, mark.Stroke)) { StartCap = LineCap.Round, EndCap = LineCap.Round };
        var first = mark.Points[0];
        var last = mark.Points[^1];
        var bounds = Between(first, last);
        switch (mark.Tool)
        {
            case CaptureTool.Rectangle:
                graphics.DrawRectangle(pen, bounds);
                break;
            case CaptureTool.Arrow:
                using (var cap = new AdjustableArrowCap(4, 5, true))
                {
                    pen.CustomEndCap = cap;
                    graphics.DrawLine(pen, first, last);
                }
                break;
            case CaptureTool.Pen when mark.Points.Length >= 2:
                graphics.DrawLines(pen, mark.Points);
                break;
            case CaptureTool.Text:
                using (var font = new Font("Segoe UI", mark.Size, GraphicsUnit.Pixel))
                using (var brush = new SolidBrush(mark.Ink))
                    graphics.DrawString(mark.Text, font, brush, bounds);
                break;
            case CaptureTool.Pixelate when bounds.Width > 1 && bounds.Height > 1:
                var input = bounds;
                input.Offset(offset);
                using (var tiny = new Bitmap(Math.Max(1, bounds.Width / 11), Math.Max(1, bounds.Height / 11)))
                {
                    using (var sample = Graphics.FromImage(tiny))
                    {
                        sample.InterpolationMode = InterpolationMode.HighQualityBilinear;
                        sample.DrawImage(source, new Rectangle(Point.Empty, tiny.Size), input, GraphicsUnit.Pixel);
                    }
                    var state = graphics.Save();
                    graphics.InterpolationMode = InterpolationMode.NearestNeighbor;
                    graphics.PixelOffsetMode = PixelOffsetMode.Half;
                    graphics.DrawImage(tiny, bounds);
                    graphics.Restore(state);
                }
                break;
        }
    }
}
