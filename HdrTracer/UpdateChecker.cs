using System.Net.Http;
using System.Text.Json;

namespace HdrTracer.App;

internal static class UpdateChecker
{
    private const string LatestApi = "https://api.github.com/repos/jhlee3629/HdrTracer/releases/latest";
    private const string ReleasePrefix = "https://github.com/jhlee3629/HdrTracer/releases/";

    internal sealed record Release(string Tag, string Url);

    internal static Version Current
    {
        get
        {
            var v = System.Reflection.Assembly.GetExecutingAssembly().GetName().Version ?? new Version(0, 0, 0);
            return new Version(v.Major, v.Minor, Math.Max(v.Build, 0));
        }
    }

    internal static async Task<Release?> CheckAsync()
    {
        try
        {
            var current = Current;
            using var http = new HttpClient { Timeout = TimeSpan.FromSeconds(8) };
            http.DefaultRequestHeaders.UserAgent.ParseAdd("HdrTracer/" + current.ToString(3));
            http.DefaultRequestHeaders.Accept.ParseAdd("application/vnd.github+json");
            using var stream = await http.GetStreamAsync(LatestApi).ConfigureAwait(false);
            using var doc = await JsonDocument.ParseAsync(stream).ConfigureAwait(false);
            var root = doc.RootElement;
            if (root.TryGetProperty("draft", out var draft) && draft.ValueKind == JsonValueKind.True) return null;
            if (root.TryGetProperty("prerelease", out var pre) && pre.ValueKind == JsonValueKind.True) return null;
            if (!root.TryGetProperty("tag_name", out var t) || t.GetString() is not { } tag) return null;
            if (!root.TryGetProperty("html_url", out var u) || u.GetString() is not { } url) return null;
            if (!url.StartsWith(ReleasePrefix, StringComparison.OrdinalIgnoreCase)) return null;
            if (!Version.TryParse(tag.TrimStart('v', 'V'), out var latest)) return null;
            var latest3 = new Version(latest.Major, latest.Minor, Math.Max(latest.Build, 0));
            return latest3 > current ? new Release(tag, url) : null;
        }
        catch
        {
            return null;
        }
    }
}
