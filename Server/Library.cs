using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace Myself;

public sealed record Clip(string Id, string File, string Title, string Folder, string Mime,
    long Length, DateTime Modified, string[] Topics);
public sealed record Feedback(string Id, string Kind, bool Value = false, double Watched = 0, double Duration = 0);
public sealed record History(bool Liked = false, bool Hidden = false, int Views = 0,
    double Interest = 0, DateTimeOffset? LastView = null, DateTimeOffset? Updated = null);

public sealed class Library
{
    private static readonly Dictionary<string, string> Formats = new(StringComparer.OrdinalIgnoreCase)
    {
        [".mp4"] = "video/mp4", [".m4v"] = "video/mp4", [".mov"] = "video/quicktime"
    };
    private static readonly EnumerationOptions Options = new()
    {
        RecurseSubdirectories = true,
        IgnoreInaccessible = true,
        AttributesToSkip = FileAttributes.ReparsePoint | FileAttributes.Hidden | FileAttributes.System
    };
    private readonly string root;
    private readonly string historyPath;
    private readonly object gate = new();
    private readonly Dictionary<string, History> history;
    private volatile Dictionary<string, Clip> catalog = [];
    public int Count => catalog.Count;
    private long scannedTicks;
    public DateTimeOffset? LastScan => Interlocked.Read(ref scannedTicks) is var ticks && ticks > 0
        ? new DateTimeOffset(ticks, TimeSpan.Zero).ToLocalTime() : null;
    public string? ScanError { get; private set; }

    public Library(string directory, string dataDirectory)
    {
        root = Path.TrimEndingDirectorySeparator(Path.GetFullPath(directory));
        if (!Directory.Exists(root) || IsLink(root))
            throw new IOException("请选择本机的普通文件夹，不能选择链接或联接。");
        Directory.CreateDirectory(dataDirectory);
        historyPath = Path.Combine(dataDirectory, Key(root.ToUpperInvariant()) + ".json");
        history = File.Exists(historyPath)
            ? JsonSerializer.Deserialize<Dictionary<string, History>>(File.ReadAllBytes(historyPath)) ?? []
            : [];
    }

    private static bool IsLink(string path) => File.GetAttributes(path).HasFlag(FileAttributes.ReparsePoint);
    private static string Key(string s) =>
        Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(s)).AsSpan(0, 16));

    // File names such as IMG_0312 and dates are poor indicators of interest.
    private static readonly Regex Words = new(@"[\p{IsCJKUnifiedIdeographs}]+|[\p{L}]{2,}",
        RegexOptions.Compiled | RegexOptions.CultureInvariant);
    private static readonly HashSet<string> Stop = ["img", "vid", "video", "mov", "dsc", "mmexport", "pxl"];
    private static IEnumerable<string> Topics(string title, string folder)
    {
        if (folder.Length > 0) yield return "folder/" + folder;
        foreach (Match m in Words.Matches((folder + " " + title).ToLowerInvariant()))
        {
            string w = m.Value;
            if (w[0] is >= '\u4e00' and <= '\u9fff' && w.Length > 2)
            {
                for (int i = 0; i < w.Length - 1; i++) yield return w.Substring(i, 2);
            }
            else if (!Stop.Contains(w)) yield return w;
        }
    }

    public void Scan(CancellationToken token = default)
    {
        var next = new Dictionary<string, Clip>();
        try
        {
            if (IsLink(root)) throw new IOException("文件夹已变为链接");
            foreach (var path in Directory.EnumerateFiles(root, "*", Options))
            {
                token.ThrowIfCancellationRequested();
                if (!Formats.TryGetValue(Path.GetExtension(path), out var mime)) continue;
                try
                {
                    var f = new FileInfo(path);
                    if (f.Length == 0) continue;
                    var relative = Path.GetRelativePath(root, path);
                    var folder = (Path.GetDirectoryName(relative) ?? "").Replace('\\', '/');
                    var title = Path.GetFileNameWithoutExtension(path);
                    var id = Key($"{relative}\n{f.Length}\n{f.LastWriteTimeUtc.Ticks}");
                    if (!catalog.TryGetValue(id, out var clip))
                        clip = new Clip(id, path, title, folder, mime, f.Length, f.LastWriteTimeUtc,
                            Topics(title, folder).Distinct().Take(32).ToArray());
                    next[id] = clip;
                }
                catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
            }
            catalog = next;
            Interlocked.Exchange(ref scannedTicks, DateTime.UtcNow.Ticks);
            ScanError = null;
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            catalog = [];
            ScanError = "文件夹不可用，请重新选择";
        }
    }

    public (FileStream Stream, Clip Clip)? Open(string id)
    {
        if (!catalog.TryGetValue(id, out var clip)) return null;
        try
        {
            // Recheck every component in case a directory became a junction since scanning.
            for (string? path = clip.File; ; path = Path.GetDirectoryName(path))
            {
                if (path == null || IsLink(path)) return null;
                if (path.Equals(root, StringComparison.OrdinalIgnoreCase)) break;
            }
            var info = new FileInfo(clip.File);
            if (info.Length != clip.Length || info.LastWriteTimeUtc != clip.Modified) return null;
            var stream = new FileStream(clip.File, FileMode.Open, FileAccess.Read,
                FileShare.ReadWrite | FileShare.Delete, 65536, FileOptions.Asynchronous);
            return (stream, clip);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { return null; }
    }

    public Page Feed(FeedRequest request)
    {
        Dictionary<string, History> snapshot;
        lock (gate) snapshot = new(history);
        return Recommender.Pick(catalog.Values, snapshot, request, DateTimeOffset.UtcNow, Random.Shared);
    }

    public bool Record(Feedback e)
    {
        if (string.IsNullOrEmpty(e.Id) || !catalog.ContainsKey(e.Id)) return false;
        lock (gate)
        {
            var now = DateTimeOffset.UtcNow;
            var previous = history.GetValueOrDefault(e.Id);
            var h = previous ?? new History();
            History? next = e.Kind switch
            {
                "like" => h with { Liked = e.Value, Hidden = e.Value ? false : h.Hidden },
                "hide" => h with { Hidden = e.Value, Liked = e.Value ? false : h.Liked },
                "watch" when e.Duration > 0 && e.Watched >= 0 &&
                    double.IsFinite(e.Duration) && double.IsFinite(e.Watched)
                    => Recommender.Watch(h, e.Watched, e.Duration, now),
                _ => null
            };
            if (next == null) return false;
            if (next == h) return true;
            history[e.Id] = next with { Updated = now };
            try
            {
                File.WriteAllBytes(historyPath + ".tmp", JsonSerializer.SerializeToUtf8Bytes(history));
                File.Move(historyPath + ".tmp", historyPath, true);
            }
            catch
            {
                if (previous == null) history.Remove(e.Id);
                else history[e.Id] = previous;
                throw;
            }
            return true;
        }
    }
}
