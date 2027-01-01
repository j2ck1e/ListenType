using System.Buffers.Binary;
using System.Diagnostics;
using System.Text;

namespace ListenType;

internal sealed class WhisperSession : IDisposable
{
    private readonly SemaphoreSlim gate = new(1);
    private Process? worker;
    private string? loadedModel;
    private bool preferCuda;
    private bool workerUsesCuda;
    private string backend = "";
    private string diagnostic = "";

    public async Task<string> PrepareAsync(string model, bool useCuda, CancellationToken token)
    {
        await gate.WaitAsync(token);
        try
        {
            await EnsureWorkerAsync(model, useCuda, token);
            return backend;
        }
        finally { gate.Release(); }
    }

    public async Task UnloadAsync()
    {
        await gate.WaitAsync();
        try
        {
            StopWorker();
            loadedModel = null;
            backend = "";
        }
        finally { gate.Release(); }
    }

    public async Task<(string Text, string Backend)> TranscribeAsync(
        float[] samples, string model, string language, bool clean, bool useCuda, CancellationToken token)
    {
        await gate.WaitAsync(token);
        try
        {
            await EnsureWorkerAsync(model, useCuda, token);
            string result;
            try { result = await SendAudioAsync(samples, language, token); }
            catch (IOException error) when (workerUsesCuda && !Whisper.IsTinyAsr(model) && !token.IsCancellationRequested)
            {
                Trace.TraceWarning(error.ToString());
                await StartWhisperAsync(model, useCuda, cuda: false, token);
                backend = "CPU · CUDA недоступна";
                result = await SendAudioAsync(samples, language, token);
            }
            return (clean ? Whisper.Clean(result) : result.Trim(), backend);
        }
        catch
        {
            StopWorker();
            throw;
        }
        finally { gate.Release(); }
    }

    private async Task EnsureWorkerAsync(string model, bool useCuda, CancellationToken token)
    {
        if (Whisper.IsTinyAsr(model))
        {
            if (worker is { HasExited: false } && loadedModel == model) return;
            await StartTinyAsrAsync(model, token);
            return;
        }

        if (worker is { HasExited: false } && loadedModel == model && preferCuda == useCuda) return;
        bool cudaAvailable = useCuda && File.Exists(Path.Combine(EngineDirectory, "cuda", "ggml-cuda.dll"));
        if (cudaAvailable)
        {
            try
            {
                await StartWhisperAsync(model, useCuda, cuda: true, token);
                return;
            }
            catch (IOException error) when (!token.IsCancellationRequested)
            {
                Trace.TraceWarning(error.ToString());
            }
        }

        await StartWhisperAsync(model, useCuda, cuda: false, token);
        if (cudaAvailable) backend = "CPU · CUDA недоступна";
    }

    private static string EngineDirectory => Path.Combine(AppContext.BaseDirectory, "whisper");

    private async Task StartTinyAsrAsync(string model, CancellationToken token)
    {
        StopWorker();
        var start = new ProcessStartInfo(Path.Combine(EngineDirectory, "listentype-tinyasr.exe"))
        {
            WorkingDirectory = EngineDirectory,
            CreateNoWindow = true,
            UseShellExecute = false,
            RedirectStandardInput = true,
            StandardInputEncoding = new UTF8Encoding(false),
            RedirectStandardOutput = true,
            RedirectStandardError = true,
            StandardErrorEncoding = Encoding.UTF8
        };
        start.ArgumentList.Add(Whisper.TinyAsrDirectory);
        start.ArgumentList.Add(Math.Clamp(Environment.ProcessorCount / 2, 2, 8).ToString(System.Globalization.CultureInfo.InvariantCulture));
        worker = Process.Start(start) ?? throw new IOException("Не удалось запустить TinyASR.");
        worker.ErrorDataReceived += (_, args) =>
        {
            if (args.Data is { Length: > 0 } line) Volatile.Write(ref diagnostic, line);
        };
        worker.BeginErrorReadLine();
        try
        {
            backend = await ReadReplyAsync(worker.StandardOutput.BaseStream, token);
            loadedModel = model;
            preferCuda = false;
            workerUsesCuda = false;
        }
        catch (IOException error)
        {
            var failure = EngineError("TinyASR", error);
            StopWorker();
            throw failure;
        }
        catch
        {
            StopWorker();
            throw;
        }
    }

    private async Task StartWhisperAsync(string model, bool useCuda, bool cuda, CancellationToken token)
    {
        StopWorker();
        var start = new ProcessStartInfo(Path.Combine(EngineDirectory, "listentype-whisper.exe"))
        {
            WorkingDirectory = EngineDirectory,
            CreateNoWindow = true,
            UseShellExecute = false,
            RedirectStandardInput = true,
            StandardInputEncoding = new UTF8Encoding(false),
            RedirectStandardOutput = true,
            RedirectStandardError = true,
            StandardErrorEncoding = Encoding.UTF8
        };
        start.Environment.Remove("GGML_BACKEND_PATH");
        start.ArgumentList.Add(Whisper.ModelFile(model));
        start.ArgumentList.Add(EngineDirectory);
        start.ArgumentList.Add(cuda ? "cuda" : "cpu");
        start.ArgumentList.Add(Math.Clamp(Environment.ProcessorCount / 2, 2, 8).ToString(System.Globalization.CultureInfo.InvariantCulture));
        worker = Process.Start(start) ?? throw new IOException("Не удалось запустить whisper.cpp.");
        worker.ErrorDataReceived += (_, args) =>
        {
            if (args.Data is { Length: > 0 } line) Volatile.Write(ref diagnostic, line);
        };
        worker.BeginErrorReadLine();
        try
        {
            backend = await ReadReplyAsync(worker.StandardOutput.BaseStream, token);
            loadedModel = model;
            preferCuda = useCuda;
            workerUsesCuda = cuda;
        }
        catch (IOException error)
        {
            var failure = EngineError("Whisper", error);
            StopWorker();
            throw failure;
        }
        catch
        {
            StopWorker();
            throw;
        }
    }

    private async Task<string> SendAudioAsync(float[] samples, string language, CancellationToken token)
    {
        var header = new byte[8];
        BinaryPrimitives.WriteInt32LittleEndian(header, samples.Length);
        BinaryPrimitives.WriteInt32LittleEndian(header.AsSpan(4), language switch { "en" => 1, "auto" => 2, _ => 0 });
        var audio = new byte[samples.Length * sizeof(float)];
        Buffer.BlockCopy(samples, 0, audio, 0, audio.Length);
        try
        {
            var input = worker!.StandardInput.BaseStream;
            await input.WriteAsync(header, token);
            await input.WriteAsync(audio, token);
            await input.FlushAsync(token);
            return await ReadReplyAsync(worker.StandardOutput.BaseStream, token);
        }
        catch (IOException error)
        {
            string engineName = loadedModel == Whisper.TinyAsrId ? "TinyASR" : "Whisper";
            throw EngineError(engineName, error);
        }
    }

    private IOException EngineError(string engineName, IOException error)
    {
        string detail = Volatile.Read(ref diagnostic);
        return new IOException($"{engineName} завершил работу. {detail}".TrimEnd(), error);
    }

    private static async Task<string> ReadReplyAsync(Stream output, CancellationToken token)
    {
        var header = new byte[4];
        await output.ReadExactlyAsync(header, token);
        int length = BinaryPrimitives.ReadInt32LittleEndian(header);
        if (length < 0 || length > 4 * 1024 * 1024)
            throw new IOException("Некорректный ответ движка распознавания.");
        var data = new byte[length];
        await output.ReadExactlyAsync(data, token);
        return Encoding.UTF8.GetString(data);
    }

    private void StopWorker()
    {
        if (worker is not { } process) return;
        worker = null;
        try
        {
            if (!process.HasExited) process.Kill();
            process.WaitForExit();
        }
        catch (InvalidOperationException) when (process.HasExited) { }
        finally
        {
            process.Dispose();
            Volatile.Write(ref diagnostic, "");
        }
    }

    public void Dispose()
    {
        StopWorker();
        gate.Dispose();
    }
}
