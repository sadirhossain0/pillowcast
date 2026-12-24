using System.Net;
using System.Net.Sockets;
using System.Text;

namespace Pillowcast.Tests;

public record Request(string Method, string Path, string RawQuery, Dictionary<string, string> Query, Dictionary<string, string> Headers)
{
    public string? Q(string name) => Query.GetValueOrDefault(name);
}

public record Response(int Status, byte[] Body, string Type = "application/json", string? Range = null)
{
    public Response(string body) : this(200, Encoding.UTF8.GetBytes(body)) { }
    public static Response Empty(int status = 200) => new(status, []);
}

/// <summary>Just enough of a web server for tests, on a free port of this computer.</summary>
public sealed class MiniServer : IDisposable
{
    private readonly TcpListener listener = new(IPAddress.Loopback, 0);
    private readonly Func<Request, Response> answer;
    private readonly Lock one = new();

    public MiniServer(Func<Request, Response> answer)
    {
        this.answer = answer;
        listener.Start();
        _ = Accept();
    }

    public string Base => $"http://127.0.0.1:{((IPEndPoint)listener.LocalEndpoint).Port}";

    private async Task Accept()
    {
        while (true)
        {
            TcpClient client;
            try { client = await listener.AcceptTcpClientAsync().ConfigureAwait(false); }
            catch (Exception e) when (e is SocketException or ObjectDisposedException or InvalidOperationException) { return; }
            _ = Task.Run(() => Serve(client));
        }
    }

    private async Task Serve(TcpClient client)
    {
        using (client)
        {
            try
            {
                var stream = client.GetStream();
                var head = new List<byte>();
                var one = new byte[1];
                while (head.Count < 64_000 && !(head.Count > 3 && head[^1] == '\n' && head[^3] == '\n'))
                {
                    if (await stream.ReadAsync(one) == 0) return;
                    head.Add(one[0]);
                }
                var lines = Encoding.UTF8.GetString([.. head]).Split("\r\n", StringSplitOptions.RemoveEmptyEntries);
                var first = lines[0].Split(' ');
                var target = first[1].Split('?', 2);
                var raw = target.Length > 1 ? target[1] : "";
                var query = new Dictionary<string, string>();
                foreach (var pair in raw.Split('&', StringSplitOptions.RemoveEmptyEntries).Select(p => p.Split('=', 2)))
                    query[WebUtility.UrlDecode(pair[0])] = pair.Length > 1 ? WebUtility.UrlDecode(pair[1]) : "";
                var headers = lines.Skip(1).Select(l => l.Split(": ", 2)).Where(h => h.Length == 2).DistinctBy(h => h[0].ToLowerInvariant()).ToDictionary(h => h[0], h => h[1], StringComparer.OrdinalIgnoreCase);
                Response response;
                lock (this.one) response = answer(new Request(first[0], target[0], raw, query, headers));
                await stream.WriteAsync(Encoding.UTF8.GetBytes(
                    $"HTTP/1.1 {response.Status} X\r\nContent-Type: {response.Type}\r\nContent-Length: {response.Body.Length}\r\nAccept-Ranges: bytes\r\n" +
                    $"{(response.Range == null ? "" : $"Content-Range: {response.Range}\r\n")}Connection: close\r\n\r\n"));
                await stream.WriteAsync(response.Body);
            }
            catch (Exception e) when (e is IOException or SocketException) { }
        }
    }

    public void Dispose() => listener.Stop();
}
