using System.Net.Http.Json;
using System.Text.Json;
using System.Text.RegularExpressions;
using Tesseract;

namespace SmoothScreenshot.Windows;

internal sealed record TextBlock(int Id, Rectangle Bounds, Rectangle[] Lines, string Text);
internal sealed record TextTranslation(TextBlock Block, string Text);

internal static partial class TextTools
{
    private static readonly HttpClient Http = new() { Timeout = TimeSpan.FromSeconds(28) };
    private static readonly JsonSerializerOptions Json = new(JsonSerializerDefaults.Web);

    public static Task<IReadOnlyList<TextBlock>> Read(Bitmap image, CancellationToken token) =>
        Task.Run<IReadOnlyList<TextBlock>>(() =>
        {
            var data = Path.Combine(AppContext.BaseDirectory, "tessdata");
            if (!File.Exists(Path.Combine(data, "eng.traineddata")))
                throw new InvalidOperationException("缺少 OCR 语言文件。请完整解压发行包后重新打开最丝滑的开源截屏软件。");
            string languages = File.Exists(Path.Combine(data, "chi_sim.traineddata")) ? "eng+chi_sim" : "eng";
            using var bytes = new MemoryStream();
            image.Save(bytes, System.Drawing.Imaging.ImageFormat.Png);
            token.ThrowIfCancellationRequested();
            using var engine = new TesseractEngine(data, languages, EngineMode.LstmOnly);
            using var pixels = Pix.LoadFromMemory(bytes.ToArray());
            using var page = engine.Process(pixels, PageSegMode.Auto);
            using var iterator = page.GetIterator();
            iterator.Begin();
            var blocks = new List<TextBlock>();
            var lines = new List<Rectangle>();
            var words = new List<string>();

            void Flush()
            {
                if (lines.Count == 0) return;
                var bounds = lines.Aggregate(Rectangle.Union);
                blocks.Add(new TextBlock(blocks.Count, bounds, lines.ToArray(), JoinLines(words)));
                lines.Clear();
                words.Clear();
            }

            do
            {
                token.ThrowIfCancellationRequested();
                var line = iterator.GetText(PageIteratorLevel.TextLine)?.Trim();
                if (string.IsNullOrEmpty(line) || !iterator.TryGetBoundingBox(PageIteratorLevel.TextLine, out var box)) continue;
                var bounds = Rectangle.Intersect(Rectangle.FromLTRB(box.X1, box.Y1, box.X2, box.Y2), new Rectangle(Point.Empty, image.Size));
                if (bounds.Width < 2 || bounds.Height < 2) continue;
                if (iterator.IsAtBeginningOf(PageIteratorLevel.Para) || IsLiteral(line) ||
                    (lines.Count > 0 && bounds.Top - lines[^1].Bottom > Math.Max(lines[^1].Height, bounds.Height)))
                    Flush();
                words.Add(line);
                lines.Add(bounds);
                if (IsLiteral(line)) Flush();
            }
            while (iterator.Next(PageIteratorLevel.TextLine));
            Flush();
            return blocks;
        }, token);

    internal static string JoinLines(IEnumerable<string> lines)
    {
        var result = new System.Text.StringBuilder();
        foreach (var line in lines)
        {
            if (line.Length == 0) continue;
            if (result.Length > 0 && result[^1] != '-' && !(IsHan(result[^1]) && IsHan(line[0]))) result.Append(' ');
            result.Append(line);
        }
        return result.ToString();
    }

    private static bool IsHan(char c) => c is >= '\u3400' and <= '\u9fff';
    public static bool IsLiteral(string text) => LiteralPattern().IsMatch(text.Trim());

    [GeneratedRegex(@"(?i)https?://|www\.|^(?:arxiv|doi)\s*:\s*\S+|^\s*\d+(?:\s*/\s*\d+)?\s*$|^\{[^{}]+\}|^[\w-]+\.[a-z]{2,12}(?:/\S*)?$")]
    private static partial Regex LiteralPattern();

    public static async Task<IReadOnlyList<TextTranslation>> Translate(IReadOnlyList<TextBlock> blocks, CancellationToken token)
    {
        var source = blocks.Where(block => !IsLiteral(block.Text)).ToArray();
        if (source.Length == 0) return [];
        string text = string.Join(' ', source.Select(block => block.Text));
        int letters = text.Count(char.IsLetter);
        string target = letters > 0 && text.Count(IsHan) * 2 > letters ? "en" : "zh-CN";
        var context = await TryContext(source, target, token);
        if (context is not null) return context;

        var translations = new System.Collections.Concurrent.ConcurrentDictionary<int, TextTranslation>();
        await Parallel.ForEachAsync(source, new ParallelOptions { MaxDegreeOfParallelism = 4, CancellationToken = token },
            async (block, cancellation) =>
            {
                try
                {
                    var result = await Google(block.Text, target, cancellation);
                    if (!string.IsNullOrWhiteSpace(result)) translations[block.Id] = new TextTranslation(block, result);
                }
                catch (HttpRequestException) { }
                catch (JsonException) { }
                catch (OperationCanceledException) when (!cancellation.IsCancellationRequested) { }
            });
        if (translations.Count == 0) throw new InvalidOperationException("翻译接口暂时不可用。可以先提取文字，或稍后重试。");
        return source.Where(block => translations.ContainsKey(block.Id)).Select(block => translations[block.Id]).ToArray();
    }

    private sealed record SectionBlock(int Id, int Column, string Text, bool Translate);
    private sealed record SectionRequest(string TargetLanguage, SectionBlock[] Blocks);
    private sealed record Row(int Id, string Text);
    private sealed record SectionResponse(Row[] Translations);

    private static async Task<IReadOnlyList<TextTranslation>?> TryContext(TextBlock[] blocks, string target, CancellationToken token)
    {
        string? endpoint = Environment.GetEnvironmentVariable("SMOOTH_SCREENSHOT_TRANSLATION_ENDPOINT");
        string? key = Environment.GetEnvironmentVariable("SMOOTH_SCREENSHOT_TRANSLATION_TOKEN");
        if (string.IsNullOrWhiteSpace(key) || !Uri.TryCreate(endpoint?.TrimEnd('/') + "/v1/translate-section", UriKind.Absolute, out var uri) ||
            uri.Scheme != Uri.UriSchemeHttps || blocks.Length is < 2 or > 64 ||
            blocks.Sum(block => System.Text.Encoding.UTF8.GetByteCount(block.Text)) > 16_000)
            return null;
        var left = blocks.OrderBy(block => block.Bounds.Left).FirstOrDefault(block => block.Lines.Length >= 3);
        var right = left is null ? null : blocks.FirstOrDefault(block => block.Lines.Length >= 3 &&
            block.Bounds.Left > left.Bounds.Right && block.Bounds.Top < left.Bounds.Bottom &&
            block.Bounds.Bottom > left.Bounds.Top);
        int? gutter = left is not null && right is not null ? (left.Bounds.Right + right.Bounds.Left) / 2 : null;
        var payload = blocks.Select(block => new SectionBlock(block.Id, gutter is null ? 1 :
            block.Bounds.Right <= gutter ? 1 : block.Bounds.Left >= gutter ? 2 : 0, block.Text, true)).ToArray();
        using var request = new HttpRequestMessage(HttpMethod.Post, uri)
        {
            Content = JsonContent.Create(new SectionRequest(target, payload), options: Json),
        };
        request.Headers.Authorization = new System.Net.Http.Headers.AuthenticationHeaderValue("Bearer", key.Trim());
        try
        {
            using var response = await Http.SendAsync(request, token);
            if (!response.IsSuccessStatusCode) return null;
            var data = await response.Content.ReadFromJsonAsync<SectionResponse>(Json, token);
            if (data?.Translations is not { } rows || rows.Length != blocks.Length || rows.Any(row => row is null || string.IsNullOrWhiteSpace(row.Text)))
                return null;
            var mapping = new Dictionary<int, string>();
            foreach (var row in rows) if (!mapping.TryAdd(row.Id, row.Text)) return null;
            if (blocks.Any(block => !mapping.ContainsKey(block.Id))) return null;
            return blocks.Select(block => new TextTranslation(block, mapping[block.Id])).ToArray();
        }
        catch (HttpRequestException) { return null; }
        catch (JsonException) { return null; }
        catch (OperationCanceledException) when (!token.IsCancellationRequested) { return null; }
    }

    private static async Task<string> Google(string text, string target, CancellationToken token)
    {
        var builder = new System.Text.StringBuilder();
        while (!string.IsNullOrWhiteSpace(text))
        {
            int length = text.Length;
            if (length > 800)
            {
                length = text.LastIndexOfAny(['.', '。', '!', '？', ' '], 800, 380) + 1;
                if (length < 1) length = 800;
                if (char.IsHighSurrogate(text[length - 1])) length--;
            }
            string url = "https://translate.googleapis.com/translate_a/t?client=dict-chrome-ex&sl=auto&tl=" + target +
                "&q=" + Uri.EscapeDataString(text[..length]);
            using var request = new HttpRequestMessage(HttpMethod.Get, url);
            request.Headers.UserAgent.ParseAdd("Mozilla/5.0");
            using var budget = CancellationTokenSource.CreateLinkedTokenSource(token);
            budget.CancelAfter(TimeSpan.FromSeconds(7));
            using var response = await Http.SendAsync(request, budget.Token);
            response.EnsureSuccessStatusCode();
            using var json = JsonDocument.Parse(await response.Content.ReadAsStringAsync(budget.Token));
            var root = json.RootElement;
            if (root.ValueKind != JsonValueKind.Array || root.GetArrayLength() == 0) return "";
            var row = root[0];
            if (row.ValueKind == JsonValueKind.Array && row.GetArrayLength() > 0) row = row[0];
            if (row.ValueKind != JsonValueKind.String) return "";
            if (builder.Length > 0 && target == "en") builder.Append(' ');
            builder.Append(row.GetString());
            text = text[length..];
        }
        return builder.ToString();
    }

    public static Bitmap Paint(Bitmap source, IReadOnlyList<TextTranslation> rows)
    {
        var output = new Bitmap(source);
        using var graphics = Graphics.FromImage(output);
        graphics.TextRenderingHint = System.Drawing.Text.TextRenderingHint.AntiAliasGridFit;
        using var format = new StringFormat { Trimming = StringTrimming.None };
        var bounds = new Rectangle(Point.Empty, source.Size);
        foreach (var row in rows)
        {
            var block = row.Block;
            int lineHeight = block.Lines.Max(line => line.Height);
            var area = Rectangle.Intersect(Rectangle.Inflate(block.Bounds, 1, 2), bounds);
            if (area.Width < 5 || area.Height < 5) continue;
            var background = source.GetPixel(Math.Max(0, area.Left - 3), Math.Max(0, area.Top - 2));
            var foreground = background.GetBrightness() > 0.56 ? Ui.Ink : Color.White;
            float size = Math.Clamp(lineHeight * 0.89f, 8, 48);
            while (size >= 7)
            {
                using var font = new Font("Segoe UI", size, GraphicsUnit.Pixel);
                _ = graphics.MeasureString(row.Text, font, area.Size, format, out int count, out _);
                if (count >= row.Text.Length)
                {
                    var previous = graphics.Save();
                    graphics.SetClip(area);
                    using var fill = new SolidBrush(background);
                    foreach (var line in block.Lines) graphics.FillRectangle(fill, Rectangle.Inflate(line, 2, 2));
                    using var ink = new SolidBrush(foreground);
                    graphics.DrawString(row.Text, font, ink, area, format);
                    graphics.Restore(previous);
                    break;
                }
                size -= 0.75f;
            }
        }
        return output;
    }
}
