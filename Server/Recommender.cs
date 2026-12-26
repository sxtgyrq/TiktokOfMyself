namespace Myself;

public sealed record FeedRequest(string Mode = "mix", string Query = "", string[]? Exclude = null, int Limit = 8);
public sealed record Card(string Id, string Title, string Folder, bool Liked, bool Hidden, string Reason);
public sealed record Page(Card[] Items, int Total, int LibraryCount, int HiddenCount, int LikedCount);

public static class Recommender
{
    private sealed record Candidate(Clip Clip, History History, double Score, double Affinity, double Discovery);

    public static History Watch(History h, double seconds, double duration, DateTimeOffset now)
    {
        double ratio = Math.Min(seconds / duration, 2);
        double observation = (seconds, ratio) switch
        {
            (< 2, < .22) => -.95,
            (_, >= 1.4) => 1.35,
            (_, >= .85) => 1,
            (> 40, _) => .70,
            (_, >= .55) => .45,
            (_, < .30) => -.35,
            _ => .05
        };
        return h with
        {
            Views = h.Views + 1, LastView = now,
            Interest = h.Views == 0 ? observation : .45 * h.Interest + .55 * observation
        };
    }

    public static Page Pick(IEnumerable<Clip> source, IReadOnlyDictionary<string, History> history,
        FeedRequest request, DateTimeOffset now, Random random)
    {
        var all = source.Select(c => (c, h: history.GetValueOrDefault(c.Id) ?? new History())).ToArray();
        var query = request.Query?.Trim() ?? "";
        var excluded = new HashSet<string>(request.Exclude ?? []);
        var eligible = all.Where(x => request.Mode switch
        {
            "hidden" => x.h.Hidden,
            "liked" => x.h.Liked && !x.h.Hidden,
            _ => !x.h.Hidden
        }).Where(x => query.Length == 0 || x.c.Title.Contains(query, StringComparison.OrdinalIgnoreCase)
            || x.c.Folder.Contains(query, StringComparison.OrdinalIgnoreCase)).ToArray();

        int limit = Math.Clamp(request.Limit, 1, 20);
        var remaining = eligible.Where(x => !excluded.Contains(x.c.Id));
        List<Card> picked = [];
        if (request.Mode != "mix")
        {
            var ordered = request.Mode == "latest"
                ? remaining.OrderByDescending(x => x.c.Modified)
                : remaining.OrderByDescending(x => x.h.Updated);
            foreach (var (c, h) in ordered.ThenBy(x => x.c.Id).Take(limit))
                picked.Add(ToCard(c, h, request.Mode switch
                {
                    "liked" => "我的收藏", "hidden" => "已隐藏", _ => c.Modified.ToLocalTime().ToString("yyyy.MM.dd")
                }));
        }
        else
        {
            // Shrink sparse feature votes toward zero. Leave out the candidate's own vote.
            Dictionary<string, (double Sum, int N)> profile = [];
            double Vote(History h) => h.Hidden ? -2.5 : (h.Liked ? 2.0 : 0)
                + h.Interest * Math.Pow(.5, Math.Max(0, (now - (h.LastView ?? now)).TotalDays) / 21);
            foreach (var (c, h) in all)
            {
                if (h.Updated == null) continue;
                foreach (var t in c.Topics)
                {
                    var stat = profile.GetValueOrDefault(t);
                    profile[t] = (stat.Sum + Vote(h), stat.N + 1);
                }
            }

            var pool = new List<Candidate>();
            foreach (var (c, h) in remaining)
            {
                double affinity = 0, weight = 0;
                foreach (var t in c.Topics)
                {
                    double w = t.StartsWith("folder/", StringComparison.Ordinal) ? 3 : 1;
                    var (sum, n) = profile.GetValueOrDefault(t);
                    if (h.Updated != null) { sum -= Vote(h); n--; }
                    affinity += w * sum / (2 + n);
                    weight += w;
                }
                affinity /= Math.Max(weight, 1);
                double fresh = Math.Exp(-Math.Max(0, (now - c.Modified).TotalDays) / 30);
                double rest = h.LastView is { } last ? Math.Exp(-Math.Max(0, (now - last).TotalHours) / 12) : 0;
                double score = 1.6 * affinity + .5 * fresh + .35 * Vote(h) + (h.Views == 0 ? 1.15 : 0)
                             - 2.8 * rest - .18 * Math.Log(1 + h.Views) + .45 * random.NextDouble();
                pool.Add(new(c, h, score, affinity, random.NextDouble() + (h.Views == 0 ? 2 : 0) - rest));
            }

            // Every fifth position explores. Penalize the same album back-to-back.
            while (pool.Count > 0 && picked.Count < limit)
            {
                bool explore = (excluded.Count + picked.Count + 1) % 5 == 0;
                var previous = picked.LastOrDefault()?.Folder;
                var best = pool.MaxBy(x => (explore ? x.Discovery : x.Score)
                    - (previous == x.Clip.Folder ? .85 : 0))!;
                pool.Remove(best);
                string reason = explore ? "换个口味" : best.Affinity > .12 ? "相似偏好"
                    : best.History.Views == 0 ? "还没看过" : best.History.Liked ? "曾经收藏" : "回顾片段";
                picked.Add(ToCard(best.Clip, best.History, reason));
            }
        }
        return new(picked.ToArray(), eligible.Length, all.Length, all.Count(x => x.h.Hidden), all.Count(x => x.h.Liked));
    }

    private static Card ToCard(Clip c, History h, string reason) =>
        new(c.Id, c.Title, c.Folder, h.Liked, h.Hidden, reason);
}
