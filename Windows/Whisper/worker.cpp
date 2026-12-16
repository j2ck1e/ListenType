// One whisper context per worker. Stdout carries only framed replies.
#include "whisper.h"
#include "ggml-backend.h"
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>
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

static int run(const std::string &model, const std::string &backend_dir, bool cuda, int threads) {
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
        whisper_init_from_file_with_params(model.c_str(), context_params), whisper_free);
    if (!context) return 4;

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

        auto params = whisper_full_default_params(WHISPER_SAMPLING_GREEDY);
        params.language = languages[language];
        params.n_threads = threads;
        params.no_context = true;
        params.no_timestamps = true;
        params.print_progress = false;
        params.print_realtime = false;
        params.print_timestamps = false;
        if (whisper_full(context.get(), params, pcm.data(), static_cast<int>(count)) != 0) return 7;
        std::string result;
        for (int i = 0; i < whisper_full_n_segments(context.get()); ++i)
            result += whisper_full_get_segment_text(context.get(), i);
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
