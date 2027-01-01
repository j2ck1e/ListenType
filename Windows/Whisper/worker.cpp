// One whisper context per worker. Stdout carries only framed replies.
#include "whisper.h"
#include "ggml-backend.h"
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <string>
#include <utility>
#include <vector>
#include <memory>
#ifdef _WIN32
#include <windows.h>
#include <fcntl.h>
#include <io.h>

static std::string utf8(const wchar_t *text) {
    int size = WideCharToMultiByte(CP_UTF8, 0, text, -1, nullptr, 0, nullptr, nullptr);
    if (size <= 0) return {};
    std::string result(size, '\0');
    WideCharToMultiByte(CP_UTF8, 0, text, -1, result.data(), size, nullptr, nullptr);
    result.pop_back();
    return result;
}
#endif

static bool reply(const std::string &text) {
    auto size = static_cast<uint32_t>(text.size());
    return fwrite(&size, sizeof(size), 1, stdout) == 1 &&
           fwrite(text.data(), 1, size, stdout) == size && fflush(stdout) == 0;
}

struct model_file {
    std::ifstream stream;
    uint64_t size;
    bool report_progress;
    uint64_t bytes_read = 0;
    unsigned percent = 0;

    static size_t read(void *context, void *output, size_t size) {
        auto &file = *static_cast<model_file *>(context);
        file.stream.read(static_cast<char *>(output), size);
        const auto count = static_cast<size_t>(file.stream.gcount());
        file.bytes_read += count;
        if (file.report_progress) {
            // Leave 100% for the completion of weight loading, including the final device upload.
            const auto percent = static_cast<unsigned>(100 * file.bytes_read / file.size);
            if (percent < 100 && percent > file.percent) {
                file.percent = percent;
                file.report_progress = reply("@model:" + std::to_string(percent));
            }
        }
        return count;
    }

    static bool eof(void *context) {
        return static_cast<model_file *>(context)->stream.eof();
    }

    static void close(void *context) {
        static_cast<model_file *>(context)->stream.close();
    }
};

static whisper_context * load_model(const std::string &path, whisper_context_params params, bool progress) {
    if (progress && !reply("@model:0")) return nullptr;
    std::ifstream stream(std::filesystem::u8path(path), std::ios::binary | std::ios::ate);
    const auto size = stream.tellg();
    if (size <= 0 || !stream.seekg(0)) {
        fprintf(stderr, "Could not read model: %s\n", path.c_str());
        return nullptr;
    }
    model_file file{std::move(stream), static_cast<uint64_t>(size), progress};
    whisper_model_loader loader{&file, model_file::read, model_file::eof, model_file::close};
    return whisper_init_with_params_no_state(&loader, params);
}

static whisper_full_params transcription_params(const char *language, int threads) {
    auto params = whisper_full_default_params(WHISPER_SAMPLING_GREEDY);
    params.language = language;
    params.n_threads = threads;
    params.no_context = true;
    params.no_timestamps = true;
    params.print_progress = false;
    params.print_realtime = false;
    params.print_timestamps = false;
    return params;
}

static int run(const std::string &model, const std::string &backend_dir, bool cuda, int threads) {
    const bool progress = std::getenv("LISTENTYPE_STARTUP_PROGRESS") != nullptr;
    ggml_backend_load_all_from_path(backend_dir.c_str());
#ifdef _WIN32
    if (cuda && !ggml_backend_load((backend_dir + "/cuda/ggml-cuda.dll").c_str())) return 3;
#endif
    auto gpu = cuda ? ggml_backend_dev_by_type(GGML_BACKEND_DEVICE_TYPE_GPU) : nullptr;
    if (cuda && !gpu) return 3;

    auto context_params = whisper_context_default_params();
    context_params.use_gpu = gpu != nullptr;
    context_params.flash_attn = gpu != nullptr;
    std::unique_ptr<whisper_context, decltype(&whisper_free)> context(
        load_model(model, context_params, progress), whisper_free);
    if (!context) return 4;

    if (progress && !reply("@initialize")) return 5;
    std::unique_ptr<whisper_state, decltype(&whisper_free_state)> state(whisper_init_state(context.get()), whisper_free_state);
    if (!state) return 4;

    if (gpu) {
        if (progress && !reply("@warmup")) return 5;
        // The driver can compile CUDA kernels lazily, so run inference before announcing readiness.
        const std::vector<float> silence(WHISPER_SAMPLE_RATE, 0.0f);
        auto params = transcription_params("en", threads);
        params.max_tokens = 1;
        params.temperature_inc = 0.0f;
        if (whisper_full_with_state(context.get(), state.get(), params, silence.data(), static_cast<int>(silence.size())) != 0)
            return 7;
    }

    if (!reply(gpu ? std::string("CUDA · ") + ggml_backend_dev_description(gpu) : "CPU")) return 5;
    constexpr uint32_t max_samples = 16000 * 300;
    const char *languages[] = {"ru", "en", "auto"};
    std::vector<float> pcm;

    while (true) {
        uint32_t request[2];
        if (fread(request, sizeof(uint32_t), 2, stdin) != 2) return feof(stdin) ? 0 : 6;
        uint32_t count = request[0];
        uint32_t language = request[1];
        if (count == 0 || count > max_samples || language >= 3) return 6;
        pcm.resize(count);
        if (fread(pcm.data(), sizeof(float), count, stdin) != count) return 6;

        auto params = transcription_params(languages[language], threads);
        if (whisper_full_with_state(context.get(), state.get(), params, pcm.data(), static_cast<int>(count)) != 0) return 7;
        std::string result;
        for (int i = 0; i < whisper_full_n_segments_from_state(state.get()); ++i)
            result += whisper_full_get_segment_text_from_state(state.get(), i);
        if (!reply(result)) return 5;
    }
}

#ifdef _WIN32
int wmain(int argc, wchar_t **argv) {
    if (argc != 5) return 2;
    SetErrorMode(SEM_FAILCRITICALERRORS | SEM_NOGPFAULTERRORBOX);
    SetDefaultDllDirectories(LOAD_LIBRARY_SEARCH_APPLICATION_DIR | LOAD_LIBRARY_SEARCH_SYSTEM32);
    _setmode(_fileno(stdin), _O_BINARY);
    _setmode(_fileno(stdout), _O_BINARY);
    return run(utf8(argv[1]), utf8(argv[2]), wcscmp(argv[3], L"cuda") == 0, _wtoi(argv[4]));
}
#else
int main(int argc, char **argv) {
    if (argc != 5) return 2;
    return run(argv[1], argv[2], strcmp(argv[3], "cuda") == 0, std::atoi(argv[4]));
}
#endif
