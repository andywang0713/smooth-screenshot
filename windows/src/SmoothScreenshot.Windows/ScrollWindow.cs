using System.Drawing.Imaging;
using System.Runtime.InteropServices;

namespace SmoothScreenshot.Windows;

internal sealed class ScrollWindow : Form
{
    private readonly Rectangle region;
    private readonly Action<Bitmap, Rectangle> pin;
    private readonly ScrollFrames frames;
    private readonly Label status = new() { Dock = DockStyle.Top, Height = 44, Padding = new Padding(8) };
    private readonly Button more = new() { Text = "采集下一屏", AutoSize = true };
    private bool capturing;

    public ScrollWindow(Rectangle region, Bitmap first, Action<Bitmap, Rectangle> pin)
    {
        this.region = region;
        this.pin = pin;
        frames = new ScrollFrames(first);
        Text = "最丝滑的开源截屏软件 · 手动截长图";
        FormBorderStyle = FormBorderStyle.FixedToolWindow;
        ShowInTaskbar = false;
        TopMost = true;
        StartPosition = FormStartPosition.Manual;
        ClientSize = new Size(345, 98);
        var area = Screen.FromRectangle(region).WorkingArea;
        Location = new Point(Math.Clamp(region.Right + 8, area.Left, Math.Max(area.Left, area.Right - Width)),
            Math.Clamp(region.Top, area.Top, Math.Max(area.Top, area.Bottom - Height)));
        var bar = new FlowLayoutPanel { Dock = DockStyle.Fill, Padding = new Padding(4) };
        var copy = new Button { Text = "复制", AutoSize = true };
        var save = new Button { Text = "保存", AutoSize = true };
        var floatImage = new Button { Text = "贴图", AutoSize = true };
        bar.Controls.AddRange([more, copy, save, floatImage]);
        Controls.Add(bar);
        Controls.Add(status);
        status.Text = "已采集首屏。向下滚动一小段，保留与上一屏的重叠。";
        more.Click += async (_, _) => await CaptureNext();
        copy.Click += (_, _) => { using var image = frames.Composite(); Ui.CopyImage(image); Close(); };
        save.Click += (_, _) => { using var image = frames.Composite(); Ui.SaveImage(image, this); };
        floatImage.Click += (_, _) => { pin(frames.Composite(), region); Close(); };
        FormClosing += (_, e) => { if (capturing) e.Cancel = true; };
    }

    private async Task CaptureNext()
    {
        capturing = true;
        more.Enabled = false;
        Hide();
        try
        {
            await Task.Delay(320);
            var next = Ui.Grab(region);
            string outcome = await Task.Run(() => frames.Append(next));
            status.Text = outcome;
        }
        catch (Exception error) { status.Text = error.Message; }
        finally { capturing = false; more.Enabled = true; Show(); }
    }

    protected override void Dispose(bool disposing)
    {
        if (disposing) frames.Dispose();
        base.Dispose(disposing);
    }
}

internal sealed class ScrollFrames : IDisposable
{
    private readonly List<(Bitmap Bitmap, int Top)> frames = [];

    public ScrollFrames(Bitmap first) => frames.Add((first, 0));

    public string Append(Bitmap next)
    {
        try
        {
            var last = frames[^1];
            int shift = FindShift(last.Bitmap, next);
            if (shift == 0) return "页面还没有滚动。";
            if (shift < 0) return "无法可靠对齐。请少滚一点，保留更多重叠。";
            int top = last.Top + shift;
            if ((long)next.Width * (top + next.Height) > 65_000_000)
                return "已达到 6500 万像素，请先保存当前长图。";
            frames.Add((next, top));
            return $"已拼接 {frames.Count} 屏，高度 {top + next.Height:N0} 像素。";
        }
        finally { if (!ReferenceEquals(frames[^1].Bitmap, next)) next.Dispose(); }
    }

    internal static int FindShift(Bitmap before, Bitmap after)
    {
        if (before.Size != after.Size || before.Height < 40 || before.Width < 20) return -1;
        int height = before.Height, columns = Math.Min(52, before.Width);
        var a = Sample(before, columns);
        var b = Sample(after, columns);
        var positions = Samples(height, columns);
        if (Score(0, height, a, b, columns, positions) < 1.5) return 0;
        int maximum = (int)(height * 0.73), best = -1;
        double error = double.PositiveInfinity;
        for (int shift = 2; shift <= maximum; shift++)
        {
            var candidate = Score(shift, height, a, b, columns, positions);
            if (candidate < error) { best = shift; error = candidate; }
        }
        if (error > 12 || best < 0) return -1;
        if (best > 9 && Math.Abs(Score(best - 8, height, a, b, columns, positions) - error) < 0.6) return -1;
        if (best + 8 <= maximum && Math.Abs(Score(best + 8, height, a, b, columns, positions) - error) < 0.6) return -1;
        return best;
    }

    private static int[] Samples(int height, int columns)
    {
        int stride = Math.Max(1, height / 120);
        return Enumerable.Range(0, (height - 1) / stride + 1).Select(index => index * stride * columns).ToArray();
    }

    private static double Score(int shift, int height, byte[] a, byte[] b, int width, int[] rows)
    {
        int total = 0, count = 0;
        int limit = (height - shift) * width;
        int offset = shift * width;
        foreach (int row in rows)
        {
            if (row >= limit) break;
            if (row < width * 4 || row + width * 4 >= limit) continue;
            for (int x = 0; x < width; x++)
                total += Math.Abs(a[row + offset + x] - b[row + x]);
            count += width;
        }
        return count == 0 ? double.PositiveInfinity : (double)total / count;
    }

    private static byte[] Sample(Bitmap bitmap, int columns)
    {
        var result = new byte[bitmap.Height * columns];
        var pixels = bitmap.LockBits(new Rectangle(Point.Empty, bitmap.Size), ImageLockMode.ReadOnly, bitmap.PixelFormat);
        try
        {
            var row = new byte[bitmap.Width * 4];
            for (int y = 0; y < bitmap.Height; y++)
            {
                Marshal.Copy(IntPtr.Add(pixels.Scan0, y * pixels.Stride), row, 0, row.Length);
                for (int col = 0; col < columns; col++)
                {
                    int x = (int)(((long)col * bitmap.Width + bitmap.Width / 2) / columns) * 4;
                    result[y * columns + col] = (byte)((row[x] + row[x + 1] * 2 + row[x + 2]) / 4);
                }
            }
            return result;
        }
        finally { bitmap.UnlockBits(pixels); }
    }

    public Bitmap Composite()
    {
        var last = frames[^1];
        var image = new Bitmap(last.Bitmap.Width, last.Top + last.Bitmap.Height);
        using var graphics = Graphics.FromImage(image);
        graphics.DrawImageUnscaled(frames[0].Bitmap, 0, 0);
        for (int index = 1; index < frames.Count; index++)
        {
            var frame = frames[index];
            int rows = frame.Top - frames[index - 1].Top;
            int bottom = frame.Bitmap.Height - rows;
            graphics.DrawImage(frame.Bitmap,
                new Rectangle(0, frame.Top + bottom, frame.Bitmap.Width, rows),
                new Rectangle(0, bottom, frame.Bitmap.Width, rows), GraphicsUnit.Pixel);
        }
        return image;
    }

    public void Dispose() { foreach (var frame in frames) frame.Bitmap.Dispose(); }
}
