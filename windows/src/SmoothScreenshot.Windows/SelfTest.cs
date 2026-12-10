using System.Drawing.Imaging;

namespace SmoothScreenshot.Windows;

internal static class SelfTest
{
    public static int Run()
    {
        try
        {
            Require(Render.Between(new Point(12, 9), new Point(2, 3)) == new Rectangle(2, 3, 10, 6), "Selection geometry");
            Require(TextTools.JoinLines(["world-", "models"]) == "world-models", "OCR joined a wrapped compound");
            Require(TextTools.IsLiteral("arXiv:0000.00000v1") && TextTools.IsLiteral("https://example.test?q=1"), "Preserve literals");
            using var surface = new Bitmap(400, 360, PixelFormat.Format32bppArgb);
            var rng = new Random(42);
            using (var graphics = Graphics.FromImage(surface))
            {
                graphics.Clear(Color.White);
                for (int y = 0; y < surface.Height; y += 4)
                {
                    using var brush = new SolidBrush(Color.FromArgb(rng.Next(255), rng.Next(255), rng.Next(255)));
                    graphics.FillRectangle(brush, rng.Next(70), y, rng.Next(220, 330), 4);
                }
            }
            using var before = surface.Clone(new Rectangle(0, 0, 400, 225), surface.PixelFormat);
            using var after = surface.Clone(new Rectangle(0, 60, 400, 225), surface.PixelFormat);
            Require(ScrollFrames.FindShift(before, after) == 60, "Scrolling overlap");
            using var text = new Bitmap(610, 130);
            using (var graphics = Graphics.FromImage(text))
            using (var font = new Font("Arial", 37))
            {
                graphics.Clear(Color.White);
                graphics.DrawString("QUICK CAPTURE 123", font, Brushes.Black, 20, 25);
            }
            var result = TextTools.Read(text, CancellationToken.None).GetAwaiter().GetResult();
            Require(result.Any(block => block.Text.Contains("CAPTURE", StringComparison.OrdinalIgnoreCase)), "Packaged native OCR");
            return 0;
        }
        catch (Exception error)
        {
            Console.Error.WriteLine(error);
            return 1;
        }
    }

    private static void Require(bool condition, string message)
    {
        if (!condition) throw new InvalidOperationException(message);
    }
}
