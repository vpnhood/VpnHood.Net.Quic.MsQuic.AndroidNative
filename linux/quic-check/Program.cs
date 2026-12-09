// Proves a libmsquic.so.2 build through .NET's own System.Net.Quic, on the system it ships for: a listener and a client
// in this process, over loopback, with a certificate made here, one stream that echoes 4 MB, and the library .NET loaded
// read from /proc/self/maps, which must be the one in this program's folder. Exit code 0 only if all of it holds.
// CI runs it in each runtime's container on a runner of that architecture (linux/README.md).
using System.Diagnostics;
using System.Net;
using System.Net.Quic;
using System.Net.Security;
using System.Security.Cryptography;
using System.Security.Cryptography.X509Certificates;
using System.Text.RegularExpressions;

#pragma warning disable CA1416 // the platform check is the first thing this program does

const string alpn = "vh-quic-check";
const int payloadSize = 4 * 1024 * 1024;

Console.WriteLine($"QuicConnection.IsSupported={QuicConnection.IsSupported} QuicListener.IsSupported={QuicListener.IsSupported}");
if (!QuicConnection.IsSupported || !QuicListener.IsSupported) {
    Console.Error.WriteLine("quic-check: .NET found no usable MsQuic");
    return 1;
}

using var cts = new CancellationTokenSource(TimeSpan.FromSeconds(60));
using var key = ECDsa.Create(ECCurve.NamedCurves.nistP256);
var request = new CertificateRequest("CN=localhost", key, HashAlgorithmName.SHA256);
using var made = request.CreateSelfSigned(DateTimeOffset.UtcNow.AddDays(-1), DateTimeOffset.UtcNow.AddDays(1));
// a certificate with its key in exportable form, which MsQuic takes on Linux
using var certificate = X509CertificateLoader.LoadPkcs12(made.Export(X509ContentType.Pkcs12), null);

await using var listener = await QuicListener.ListenAsync(new QuicListenerOptions {
    ListenEndPoint = new IPEndPoint(IPAddress.Loopback, 0),
    ApplicationProtocols = [new SslApplicationProtocol(alpn)],
    ConnectionOptionsCallback = (_, _, _) => ValueTask.FromResult(new QuicServerConnectionOptions {
        DefaultStreamErrorCode = 1,
        DefaultCloseErrorCode = 2,
        ServerAuthenticationOptions = new SslServerAuthenticationOptions {
            ApplicationProtocols = [new SslApplicationProtocol(alpn)],
            ServerCertificate = certificate
        }
    })
}, cts.Token);

// the server's side, kept open until the client has read everything and closed: disposing a connection aborts what
// its peer has not read yet
var accepted = listener.AcceptConnectionAsync(cts.Token).AsTask();

await using var client = await QuicConnection.ConnectAsync(new QuicClientConnectionOptions {
    RemoteEndPoint = listener.LocalEndPoint,
    DefaultStreamErrorCode = 1,
    DefaultCloseErrorCode = 2,
    ClientAuthenticationOptions = new SslClientAuthenticationOptions {
        ApplicationProtocols = [new SslApplicationProtocol(alpn)],
        TargetHost = "localhost",
        RemoteCertificateValidationCallback = (_, cert, _, _) =>
            cert is not null && cert.GetCertHashString() == certificate.GetCertHashString()
    }
}, cts.Token);
Console.WriteLine($"connected: {client.NegotiatedApplicationProtocol} over {client.LocalEndPoint} -> {client.RemoteEndPoint}");
await using var serverConnection = await accepted;
// the server echoes the first stream back
var echo = Task.Run(async () => {
    await using var stream = await serverConnection.AcceptInboundStreamAsync(cts.Token);
    await stream.CopyToAsync(stream, cts.Token);
    stream.CompleteWrites();
    await stream.WritesClosed.WaitAsync(cts.Token);
}, cts.Token);

var payload = RandomNumberGenerator.GetBytes(payloadSize);
var watch = Stopwatch.StartNew();
await using (var stream = await client.OpenOutboundStreamAsync(QuicStreamType.Bidirectional, cts.Token)) {
    var send = Task.Run(async () => {
        await stream.WriteAsync(payload, cts.Token);
        stream.CompleteWrites();
    }, cts.Token);
    var echoed = new byte[payloadSize];
    var read = 0;
    while (read < payloadSize) {
        var n = await stream.ReadAsync(echoed.AsMemory(read), cts.Token);
        if (n == 0) break;
        read += n;
    }
    // the server's end of the stream after the echo, read before this side lets the stream go: a stream disposed
    // before its FIN arrives aborts the server's side
    var past = read == payloadSize ? await stream.ReadAsync(new byte[1], cts.Token) : 0;
    await send;
    if (read != payloadSize || past != 0 || !echoed.AsSpan().SequenceEqual(payload)) {
        Console.Error.WriteLine($"quic-check: the echo differs ({read} of {payloadSize} bytes, {past} past them)");
        return 1;
    }
}
await echo;
await client.CloseAsync(0, cts.Token);
Console.WriteLine($"echoed {payloadSize} bytes in {watch.ElapsedMilliseconds} ms");

// the MsQuic .NET loaded: the libmsquic.so.2 beside this program, not a system copy. A line of /proc/self/maps holds
// five fields, then the path, which may hold spaces.
var expected = Path.Combine(AppContext.BaseDirectory, "libmsquic.so.2");
var loaded = File.ReadLines("/proc/self/maps")
    .Select(line => Regex.Match(line, @"^\S+\s+\S+\s+\S+\s+\S+\s+\S+\s+(.+)$"))
    .Where(match => match.Success)
    .Select(match => match.Groups[1].Value)
    .Where(path => Path.GetFileName(path).StartsWith("libmsquic", StringComparison.Ordinal))
    .Distinct()
    .ToArray();
Console.WriteLine($"loaded: {string.Join(", ", loaded)}");
if (loaded.Length != 1 || loaded[0] != expected) {
    Console.Error.WriteLine($"quic-check: expected {expected} alone");
    return 1;
}

Console.WriteLine("quic-check: ok");
return 0;
