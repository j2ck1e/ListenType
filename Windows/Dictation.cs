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
    public static readonly string[] Models = ["tiny", "base", "small", "medium", "large-v3-turbo-q5_0"];
    public static readonly string Data = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "ListenType");
    public static string ModelFile(string model) => Path.Combine(Data, $"ggml-{model}.bin");

    public static async Task DownloadAsync(string model, IProgress<int> progress, CancellationToken token)
    {
        Directory.CreateDirectory(Data);
        string file = ModelFile(model);
        string partial = file + ".part";
        try
        {
            using var response = await Http.GetAsync(
                $"https://huggingface.co/ggerganov/whisper.cpp/resolve/main/{Path.GetFileName(file)}",
                HttpCompletionOption.ResponseHeadersRead, token);
            response.EnsureSuccessStatusCode();
            long? total = response.Content.Headers.ContentLength;
            await using (var source = await response.Content.ReadAsStreamAsync(token))
            await using (var output = File.Create(partial))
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
            File.Move(partial, file, true);
        }
        finally { File.Delete(partial); }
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
