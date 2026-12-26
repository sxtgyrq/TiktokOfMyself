using System.Net;
using System.Security.Cryptography;
using System.Text;
using Microsoft.AspNetCore.Builder;
using Microsoft.AspNetCore.Hosting;
using Microsoft.AspNetCore.Http;
using Microsoft.Extensions.Logging;

namespace Myself;

public sealed class LanServer : IAsyncDisposable
{
    private readonly WebApplication app;
    private readonly CancellationTokenSource stopped = new();
    private readonly SemaphoreSlim scanning = new(1);
    private Task? loop;
    public Library Library { get; }
    public string Token { get; } = Convert.ToHexString(RandomNumberGenerator.GetBytes(24));
    public string Address => app.Urls.Single();
    public string PairLink => Address + "/#" + Token;

    public static bool IsLocal(IPAddress ip)
    {
        if (ip.IsIPv4MappedToIPv6) ip = ip.MapToIPv4();
        return IPAddress.IsLoopback(ip) || ip.GetAddressBytes() is
            [10, _, _, _] or [192, 168, _, _] or [172, >= 16 and <= 31, _, _];
    }

    public LanServer(Library library, IPAddress address, int port = 57831)
    {
        if (!IsLocal(address)) throw new ArgumentException("请选择局域网地址。");
        Library = library;
        var builder = WebApplication.CreateSlimBuilder(new WebApplicationOptions
        {
            Args = [], ContentRootPath = AppContext.BaseDirectory
        });
        builder.Logging.ClearProviders();
        builder.WebHost.ConfigureKestrel(k =>
        {
            k.AddServerHeader = false;
            k.Limits.MaxRequestBodySize = 2_000_000;
            k.Listen(address, port);
        });
        app = builder.Build();
        app.Use(async (ctx, next) =>
        {
            var req = ctx.Request;
            var headers = ctx.Response.Headers;
            headers.CacheControl = "no-store";
            headers["Referrer-Policy"] = "no-referrer";
            headers["X-Content-Type-Options"] = "nosniff";
            headers["Content-Security-Policy"] = "default-src 'self'; style-src 'self' 'unsafe-inline'; frame-ancestors 'none'; base-uri 'none'; form-action 'none'";
            if (ctx.Connection.RemoteIpAddress is not { } ip || !IsLocal(ip)
                || req.Host.Host != address.ToString()
                || (req.Headers.Origin.Count > 0 && req.Headers.Origin.ToString() != $"http://{req.Host}"))
            {
                ctx.Response.StatusCode = 403;
                return;
            }
            if (req.Path.StartsWithSegments("/api") || req.Path.StartsWithSegments("/v"))
            {
                var auth = req.Headers.Authorization.ToString();
                var key = auth.StartsWith("Bearer ", StringComparison.Ordinal) ? auth[7..] :
                    req.Path.StartsWithSegments("/v") ? req.Query["key"].ToString() : "";
                if (!CryptographicOperations.FixedTimeEquals(Encoding.UTF8.GetBytes(Token), Encoding.UTF8.GetBytes(key)))
                {
                    ctx.Response.StatusCode = 401;
                    return;
                }
            }
            await next();
        });
        foreach (var (file, type) in new[] { ("index.html", "text/html; charset=utf-8"),
            ("app.js", "text/javascript; charset=utf-8"), ("app.css", "text/css; charset=utf-8"),
            ("mark.svg", "image/svg+xml"), ("icon.png", "image/png") })
        {
            app.MapGet(file == "index.html" ? "/" : "/" + file, () =>
                typeof(LanServer).Assembly.GetManifestResourceStream("web/" + file) is { } s
                    ? Results.Stream(s, type) : Results.NotFound());
        }
        app.MapPost("/api/feed", (FeedRequest request) =>
            request.Mode is "mix" or "latest" or "liked" or "hidden"
                ? Results.Ok(Library.Feed(request)) : Results.BadRequest());
        app.MapPost("/api/event", (Feedback e) =>
            Library.Record(e) ? Results.NoContent() : Results.BadRequest());
        app.MapMethods("/v/{id}", ["GET", "HEAD"], (string id) =>
            Library.Open(id) is { } v
                ? Results.Stream(v.Stream, v.Clip.Mime, lastModified: v.Clip.Modified, enableRangeProcessing: true)
                : Results.NotFound());
    }

    public async Task StartAsync()
    {
        await RefreshAsync();
        await app.StartAsync();
        loop = RescanAsync();
    }

    public async Task RefreshAsync()
    {
        await scanning.WaitAsync(stopped.Token);
        try { await Task.Run(() => Library.Scan(stopped.Token)); }
        finally { scanning.Release(); }
    }

    private async Task RescanAsync()
    {
        using var timer = new PeriodicTimer(TimeSpan.FromSeconds(30));
        try
        {
            while (await timer.WaitForNextTickAsync(stopped.Token)) await RefreshAsync();
        }
        catch (OperationCanceledException) when (stopped.IsCancellationRequested) { }
    }

    public async ValueTask DisposeAsync()
    {
        await stopped.CancelAsync();
        if (loop != null) await loop;
        using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(1));
        await app.StopAsync(timeout.Token);
        await app.DisposeAsync();
        stopped.Dispose();
        scanning.Dispose();
    }
}
