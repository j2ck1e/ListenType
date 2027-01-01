using System.IO.Compression;
using System.Runtime.InteropServices;
using System.Text.RegularExpressions;
using NAudio.CoreAudioApi;
using NAudio.Wave;

namespace ListenType;

internal sealed class Recording : IDisposable
{
    private static readonly WaveFormat Format = new(16000, 16, 1);
    private const int MaxBytes = 16000 * 2 * 300;
    private readonly MemoryStream audio = new();
    private readonly WasapiCapture capture;
    private readonly TaskCompletionSource stopped = new(TaskCreationOptions.RunContinuationsAsynchronously);
    private int peak;

    public Recording(MMDevice device)
    {
        capture = new WasapiCapture(device, true, 50) { WaveFormat = Format };
        capture.DataAvailable += OnAudio;
        capture.RecordingStopped += (_, args) =>
        {
            if (args.Exception is { } error) stopped.TrySetException(error);
            else stopped.TrySetResult();
        };
    }

    public Task Completion => stopped.Task;
    public int Level => Interlocked.Exchange(ref peak, 0) * 100 / 32768;
    public void Start() => capture.StartRecording();
    public void Stop() => capture.StopRecording();

    private void OnAudio(object? sender, WaveInEventArgs args)
    {
        int count = Math.Min(args.BytesRecorded, MaxBytes - (int)audio.Length) & ~1;
        if (count > 0)
        {
            audio.Write(args.Buffer, 0, count);
            int level = 0;
            for (int i = 0; i < count; i += 2)
                level = Math.Max(level, Math.Abs((int)System.Buffers.Binary.BinaryPrimitives.ReadInt16LittleEndian(args.Buffer.AsSpan(i, 2))));
            Interlocked.Exchange(ref peak, level);
        }
        if (audio.Length >= MaxBytes) capture.StopRecording();
    }

    public float[] ToSamples()
    {
        if (audio.Length < Format.AverageBytesPerSecond / 4) return [];
        var pcm = MemoryMarshal.Cast<byte, short>(audio.GetBuffer().AsSpan(0, (int)audio.Length));
        var samples = new float[pcm.Length];
        for (int i = 0; i < pcm.Length; i++) samples[i] = pcm[i] / 32768f;
        return samples;
    }

    public void Dispose()
    {
        capture.Dispose();
        audio.Dispose();
    }
}

internal static class Whisper
{
    private static readonly HttpClient Http = new();
    public const string TinyAsrId = "tinyasr";
    public static readonly string[] Models = [TinyAsrId, "tiny", "base", "small", "medium", "large-v3-turbo-q5_0"];
    public static readonly string Data = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "ListenType");
    public static string TinyAsrDirectory => Path.Combine(Data, "tinyasr");
    public static string TinyAsrModelFile => Path.Combine(TinyAsrDirectory, "en-ru-uk.tzf");
    public static string TinyAsrVadFile => Path.Combine(TinyAsrDirectory, "silero_vad.onnx");
    public static string TinyAsrLidFile => Path.Combine(TinyAsrDirectory, "tinylid.bin");
    public static string ModelFile(string model) => model == TinyAsrId ? TinyAsrDirectory : Path.Combine(Data, $"ggml-{model}.bin");

    public static bool IsTinyAsr(string model) => model == TinyAsrId;

    public static string DisplayName(string model) => model switch
    {
        TinyAsrId => "TinyASR Telegram (~39 МБ · ru/en · быстрая)",
        "tiny" => "Whisper Tiny (~75 МБ · максимальная скорость)",
        "base" => "Whisper Base (~142 МБ · быстрая)",
        "small" => "Whisper Small (~466 МБ · баланс)",
        "medium" => "Whisper Medium (~1.5 ГБ · высокое качество)",
        "large-v3-turbo-q5_0" => "Whisper Large v3 Turbo Q5 (~574 МБ · лучшее качество)",
        _ => model
    };

    public static string ShortName(string model) => model switch
    {
        TinyAsrId => "TinyASR (Telegram)",
        "tiny" => "Whisper Tiny",
        "base" => "Whisper Base",
        "small" => "Whisper Small",
        "medium" => "Whisper Medium",
        "large-v3-turbo-q5_0" => "Whisper Large v3 Turbo Q5",
        _ => model
    };

    public static bool IsModelDownloaded(string model) => model == TinyAsrId
        ? File.Exists(TinyAsrModelFile) && File.Exists(TinyAsrVadFile)
        : File.Exists(ModelFile(model));

    public static long ModelSizeBytes(string model)
    {
        if (model == TinyAsrId)
        {
            long total = 0;
            foreach (string file in new[] { TinyAsrModelFile, TinyAsrVadFile, TinyAsrLidFile })
            {
                if (File.Exists(file)) total += new FileInfo(file).Length;
            }
            return total;
        }
        string path = ModelFile(model);
        return File.Exists(path) ? new FileInfo(path).Length : 0;
    }

    public static string FormatSize(long bytes)
    {
        if (bytes >= 1024L * 1024 * 1024) return $"{bytes / (1024.0 * 1024 * 1024):0.0} ГБ";
        return $"{Math.Max(1, bytes / (1024.0 * 1024)):0} МБ";
    }

    public static void DeleteModel(string model)
    {
        if (model == TinyAsrId)
        {
            if (Directory.Exists(TinyAsrDirectory))
                Directory.Delete(TinyAsrDirectory, recursive: true);
            return;
        }
        string file = ModelFile(model);
        if (File.Exists(file)) File.Delete(file);
    }

    public static async Task DownloadAsync(string model, IProgress<int> progress, CancellationToken token)
    {
        Directory.CreateDirectory(Data);
        if (model == TinyAsrId)
        {
            await DownloadTinyAsrAsync(progress, token);
            return;
        }
        string file = ModelFile(model);
        await DownloadSingleFileAsync(
            $"https://huggingface.co/ggerganov/whisper.cpp/resolve/main/{Path.GetFileName(file)}",
            file,
            gzipped: false,
            progress,
            token);
    }

    private static async Task DownloadTinyAsrAsync(IProgress<int> progress, CancellationToken token)
    {
        Directory.CreateDirectory(TinyAsrDirectory);
        const string baseUrl = "https://huggingface.co/TelegramMessenger/TinyASR/resolve/main/models";
        var files = new (string Url, string Target, long ExpectedBytes)[]
        {
            ($"{baseUrl}/en-ru-uk.tzf.gz", TinyAsrModelFile, 33_400_935),
            ($"{baseUrl}/silero_vad.onnx.gz", TinyAsrVadFile, 1_936_861),
            ($"{baseUrl}/tinylid.bin.gz", TinyAsrLidFile, 3_877_996)
        };

        long totalExpected = files.Sum(f => f.ExpectedBytes);
        long doneBefore = 0;
        int lastPercent = -1;

        foreach (var item in files)
        {
            var subProgress = new Progress<int>(p =>
            {
                long current = doneBefore + (item.ExpectedBytes * p / 100);
                int overall = (int)Math.Clamp(100 * current / Math.Max(1, totalExpected), 0, 99);
                if (overall != lastPercent) progress.Report(lastPercent = overall);
            });
            await DownloadSingleFileAsync(item.Url, item.Target, gzipped: true, subProgress, token);
            doneBefore += item.ExpectedBytes;
        }
        progress.Report(100);
    }

    private static async Task DownloadSingleFileAsync(
        string url, string targetFile, bool gzipped, IProgress<int> progress, CancellationToken token)
    {
        string gzPart = targetFile + ".gz.part";
        string partial = targetFile + ".part";
        try
        {
            using var response = await Http.GetAsync(url, HttpCompletionOption.ResponseHeadersRead, token);
            response.EnsureSuccessStatusCode();
            long? total = response.Content.Headers.ContentLength;
            string downloadDest = gzipped ? gzPart : partial;
            await using (var source = await response.Content.ReadAsStreamAsync(token))
            await using (var output = File.Create(downloadDest))
            {
                byte[] buffer = new byte[128 * 1024];
                int lastPercent = -1;
                int count;
                while ((count = await source.ReadAsync(buffer, token)) != 0)
                {
                    await output.WriteAsync(buffer.AsMemory(0, count), token);
                    if (total > 0)
                    {
                        int percent = (int)(100 * output.Length / total.Value);
                        if (percent != lastPercent) progress.Report(lastPercent = percent);
                    }
                }
                if (output.Length < 4 || (total.HasValue && output.Length != total.Value))
                    throw new IOException("Модель скачалась не полностью.");
            }
            token.ThrowIfCancellationRequested();

            if (gzipped)
            {
                await using (var gzInput = File.OpenRead(gzPart))
                await using (var gzip = new GZipStream(gzInput, CompressionMode.Decompress))
                await using (var unpacked = File.Create(partial))
                {
                    await gzip.CopyToAsync(unpacked, 128 * 1024, token);
                }
                token.ThrowIfCancellationRequested();
            }

            File.Move(partial, targetFile, true);
        }
        finally
        {
            if (File.Exists(gzPart)) File.Delete(gzPart);
            if (File.Exists(partial)) File.Delete(partial);
        }
    }

    public static string Clean(string text)
    {
        text = Regex.Replace(text, @"(?:\[[^\]]{1,40}\]|\((?:музыка|аплодисменты|смех|тишина|вздох|вздохи|кашель|шум|music|applause|laughter|silence|sighs?)\)|♪[^♪\n]{0,80}♪)", " ", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant);
        text = Regex.Replace(text, @"[ \t]+([,.;:!?])", "$1");
        text = Regex.Replace(text, @"[ \t]{2,}", " ").Trim();
        text = Regex.Replace(text, @"^[,.;:!?]+\s*", "").Trim();
        return text.Length > 0 ? char.ToUpperInvariant(text[0]) + text[1..] : text;
    }
}
