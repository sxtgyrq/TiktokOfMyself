using System.Net;
using System.Net.Http.Headers;
using System.Net.Http.Json;
using Myself;

if (args is ["--serve", var root, var state])
{
    await using var server = new LanServer(new Library(root, state), IPAddress.Loopback, 0);
    await server.StartAsync();
    Console.WriteLine(server.PairLink);
    await Console.In.ReadLineAsync();
    return;
}

int passed = 0;
void Check(bool value, string name)
{
    if (!value) throw new InvalidOperationException("FAILED: " + name);
    Console.WriteLine("PASS: " + name);
    passed++;
}

var temp = Directory.CreateTempSubdirectory("myself-test-").FullName;
try
{
    string dir = Path.Combine(temp, "media"), data = Path.Combine(temp, "prefs");
    var album = Directory.CreateDirectory(Path.Combine(dir, "旅行")).FullName;
    var bytes = Enumerable.Range(0, 128).Select(i => (byte)i).ToArray();
    var first = Path.Combine(album, "海边日落.mp4");
    File.WriteAllBytes(first, bytes);
    File.WriteAllBytes(Path.Combine(album, "海边骑行.MOV"), bytes);
    File.WriteAllBytes(Path.Combine(dir, "读书.M4V"), bytes);
    File.WriteAllBytes(Path.Combine(dir, "skip.JPG"), bytes);
    File.WriteAllBytes(Path.Combine(dir, "empty.mp4"), []);
    File.WriteAllBytes(Path.Combine(temp, "outside.mp4"), bytes);
    try { File.CreateSymbolicLink(Path.Combine(dir, "alias.mp4"), Path.Combine(temp, "outside.mp4")); }
    catch (UnauthorizedAccessException) { /* Windows can require Developer Mode. */ }
    catch (IOException) { }
    var library = new Library(dir, data);
    library.Scan();
    Check(library.Count == 3, "Nested library, supported types, empty and linked files");
    var all = library.Feed(new());
    var id = all.Items.Single(v => v.Title == "海边日落").Id;
    Check(library.Feed(new(Query: "旅行")).Total == 2, "Album search");
    Check(library.Feed(new(Exclude: [id])).Items.All(i => i.Id != id), "No duplicates in a pass");
    Check(!library.Record(new("unknown", "like", true)), "Reject unknown video ID");
    Check(!library.Record(new(id, "watch", Duration: 0)), "Reject invalid duration");
    Check(library.Record(new(id, "like", true)), "Save like");
    var second = new Library(dir, data);
    second.Scan();
    Check(second.Feed(new("liked")).Items.Single().Id == id, "Persistence after rescan/restart");
    Check(library.Record(new(id, "hide", true)) && library.Feed(new()).Total == 2
          && library.Feed(new("hidden")).Items.Single().Id == id && library.Feed(new("liked")).Total == 0,
          "Hide removes video from normal and favorites feeds");
    Check(library.Record(new(id, "hide", false)) && library.Feed(new()).Total == 3 && File.Exists(first),
          "Restore without touching original media");
    var solo = Directory.CreateDirectory(Path.Combine(temp, "solo")).FullName;
    var only = Path.Combine(solo, "only.mp4");
    File.WriteAllBytes(only, bytes);
    var single = new Library(solo, data);
    single.Scan();
    var onlyId = single.Feed(new()).Items.Single().Id;
    Check(single.Record(new(onlyId, "hide", true)), "Hide the last visible video");
    var reopened = new Library(solo, data);
    reopened.Scan();
    Check(new[] { "mix", "latest" }.All(mode => reopened.Feed(new(mode)) is
            { Total: 0, Items.Length: 0, LibraryCount: 1, HiddenCount: 1 })
          && reopened.Feed(new("hidden")).Items.Single().Id == onlyId,
          "Distinguish a hidden-only library from an empty folder after restart");
    Check(reopened.Record(new(onlyId, "hide", false))
          && reopened.Feed(new()).Items.Single().Id == onlyId
          && reopened.Feed(new("latest")).Items.Single().Id == onlyId
          && reopened.Feed(new("hidden")).Total == 0 && File.ReadAllBytes(only).SequenceEqual(bytes),
          "Restoring the only video repopulates both feeds without changing the file");
    var now = DateTimeOffset.UtcNow;
    var shortView = Recommender.Watch(new(), 1, 20, now);
    var finished = Recommender.Watch(new(), 19, 20, now);
    var looped = Recommender.Watch(new(), 33, 20, now);
    Check(shortView.Interest < 0 && finished.Interest > 0 && looped.Interest > finished.Interest,
          "Skip, completion and replay produce distinct signals");
    var samples = Enumerable.Range(0, 10).Select(i =>
        new Clip(i.ToString(), "", "", i < 5 ? "a" : "b", "", 0, now.UtcDateTime, [i < 5 ? "a" : "b"])).ToArray();
    var profile = new Dictionary<string, History> { ["0"] = finished with { Liked = true, Updated = now } };
    var picked = Recommender.Pick(samples, profile, new(), now, new Random(123));
    Check(picked.Items[0].Folder == "a" && picked.Items[0].Id != "0", "Related unseen clip outranks immediate replay");
    Check(picked.Items[4].Reason == "换个口味" && picked.Items.Distinct().Count() == 8, "Diversity and exploration");
    Check(LanServer.IsLocal(IPAddress.Parse("172.18.10.4")) && !LanServer.IsLocal(IPAddress.Parse("172.32.1.1"))
          && !LanServer.IsLocal(IPAddress.Any), "LAN binding restrictions");

    await using var host = new LanServer(library, IPAddress.Loopback, 0);
    await host.StartAsync();
    using var client = new HttpClient(new HttpClientHandler { UseProxy = false }) { BaseAddress = new Uri(host.Address) };
    Check((await client.GetStringAsync("/")).Contains("独映"), "Web UI embedded");
    Check((await client.GetAsync("/v/" + id)).StatusCode == HttpStatusCode.Unauthorized, "Video requires pairing");
    Check((await client.PostAsJsonAsync("/api/feed", new { })).StatusCode == HttpStatusCode.Unauthorized,
          "Index requires pairing");
    var url = "/v/" + id + "?key=" + host.Token;
    using var request = new HttpRequestMessage(HttpMethod.Get, url);
    request.Headers.Range = new RangeHeaderValue(5, 15);
    using var partial = await client.SendAsync(request);
    Check(partial.StatusCode == HttpStatusCode.PartialContent
          && partial.Content.Headers.ContentRange?.ToString() == "bytes 5-15/128"
          && (await partial.Content.ReadAsByteArrayAsync()).SequenceEqual(bytes[5..16]), "Byte-range seeking");
    var head = await client.SendAsync(new HttpRequestMessage(HttpMethod.Head, url));
    Check(head.Content.Headers.ContentLength == 128 && head.Content.Headers.ContentType?.MediaType == "video/mp4",
          "HEAD size and media type");
    client.DefaultRequestHeaders.Authorization = new AuthenticationHeaderValue("Bearer", host.Token);
    var feed = await client.PostAsJsonAsync("/api/feed", new { mode = "mix", limit = 2 });
    var json = await feed.Content.ReadAsStringAsync();
    Check(!json.Contains("media") && (await feed.Content.ReadFromJsonAsync<Page>())?.Items.Length == 2,
          "Authenticated feed omits absolute paths");
    var update = await client.PostAsJsonAsync("/api/event", new { id, kind = "watch", watched = 9, duration = 10 });
    Check(update.StatusCode == HttpStatusCode.NoContent, "Watch API");
    client.DefaultRequestHeaders.Add("Origin", "http://example.com");
    Check((await client.GetAsync(url)).StatusCode == HttpStatusCode.Forbidden, "Reject cross-origin requests");
    client.DefaultRequestHeaders.Remove("Origin");
    File.Delete(first);
    Check((await client.GetAsync(url)).StatusCode == HttpStatusCode.NotFound, "Deleted content is unavailable immediately");
    await host.RefreshAsync();
    Check(library.Count == 2, "Refresh picks up folder changes");
    Console.WriteLine($"All {passed} checks passed");
}
finally { Directory.Delete(temp, true); }
