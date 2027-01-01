// One TinyASR model context (+ optional Tinylid) per worker.
// Stdout carries only length-prefixed UTF-8 replies (same framing as listentype-whisper).
#include "tinyasr.h"
#include "tinylid.h"
#include <cctype>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <fstream>
#include <memory>
#include <string>
#include <vector>
#ifdef _WIN32
#include <fcntl.h>
#include <io.h>
#include <windows.h>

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

static bool read_file_bytes(const std::string &path, std::vector<uint8_t> &out) {
#ifdef _WIN32
    int wlen = MultiByteToWideChar(CP_UTF8, 0, path.c_str(), -1, nullptr, 0);
    if (wlen <= 0) return false;
    std::wstring wpath(wlen, L'\0');
    MultiByteToWideChar(CP_UTF8, 0, path.c_str(), -1, wpath.data(), wlen);
    wpath.pop_back();
    std::ifstream in(wpath, std::ios::binary | std::ios::ate);
#else
    std::ifstream in(path, std::ios::binary | std::ios::ate);
#endif
    if (!in) return false;
    auto size = in.tellg();
    if (size <= 0) return false;
    out.resize(static_cast<size_t>(size));
    in.seekg(0);
    return static_cast<bool>(in.read(reinterpret_cast<char *>(out.data()), size));
}

static void append_utf8_codepoint(std::string &out, uint32_t cp) {
    if (cp <= 0x7F) {
        out.push_back(static_cast<char>(cp));
    } else if (cp <= 0x7FF) {
        out.push_back(static_cast<char>(0xC0 | (cp >> 6)));
        out.push_back(static_cast<char>(0x80 | (cp & 0x3F)));
    } else if (cp <= 0xFFFF) {
        out.push_back(static_cast<char>(0xE0 | (cp >> 12)));
        out.push_back(static_cast<char>(0x80 | ((cp >> 6) & 0x3F)));
        out.push_back(static_cast<char>(0x80 | (cp & 0x3F)));
    } else if (cp <= 0x10FFFF) {
        out.push_back(static_cast<char>(0xF0 | (cp >> 18)));
        out.push_back(static_cast<char>(0x80 | ((cp >> 12) & 0x3F)));
        out.push_back(static_cast<char>(0x80 | ((cp >> 6) & 0x3F)));
        out.push_back(static_cast<char>(0x80 | (cp & 0x3F)));
    }
}

static bool parse_hex4(const char *s, size_t len, size_t pos, uint32_t &out) {
    if (pos + 4 > len) return false;
    uint32_t v = 0;
    for (size_t i = 0; i < 4; ++i) {
        char c = s[pos + i];
        v <<= 4;
        if (c >= '0' && c <= '9') v |= static_cast<uint32_t>(c - '0');
        else if (c >= 'a' && c <= 'f') v |= static_cast<uint32_t>(c - 'a' + 10);
        else if (c >= 'A' && c <= 'F') v |= static_cast<uint32_t>(c - 'A' + 10);
        else return false;
    }
    out = v;
    return true;
}

static void skip_ws(const char *s, size_t len, size_t &pos) {
    while (pos < len && std::isspace(static_cast<unsigned char>(s[pos]))) ++pos;
}

static bool parse_json_string(const char *s, size_t len, size_t &pos, std::string &out) {
    if (pos >= len || s[pos] != '"') return false;
    ++pos;
    out.clear();
    while (pos < len) {
        char c = s[pos++];
        if (c == '"') return true;
        if (c == '\\') {
            if (pos >= len) return false;
            char esc = s[pos++];
            switch (esc) {
                case '"': out.push_back('"'); break;
                case '\\': out.push_back('\\'); break;
                case '/': out.push_back('/'); break;
                case 'b': out.push_back('\b'); break;
                case 'f': out.push_back('\f'); break;
                case 'n': out.push_back('\n'); break;
                case 'r': out.push_back('\r'); break;
                case 't': out.push_back('\t'); break;
                case 'u': {
                    uint32_t cp = 0;
                    if (!parse_hex4(s, len, pos, cp)) return false;
                    pos += 4;
                    if (cp >= 0xD800 && cp <= 0xDBFF && pos + 6 <= len && s[pos] == '\\' && s[pos + 1] == 'u') {
                        uint32_t low = 0;
                        if (parse_hex4(s, len, pos + 2, low) && low >= 0xDC00 && low <= 0xDFFF) {
                            pos += 6;
                            cp = 0x10000 + (((cp - 0xD800) << 10) | (low - 0xDC00));
                        }
                    }
                    append_utf8_codepoint(out, cp);
                    break;
                }
                default: out.push_back(esc); break;
            }
        } else {
            out.push_back(c);
        }
    }
    return false;
}

static void skip_json_value(const char *s, size_t len, size_t &pos) {
    skip_ws(s, len, pos);
    if (pos >= len) return;
    char c = s[pos];
    if (c == '"') {
        std::string dummy;
        parse_json_string(s, len, pos, dummy);
    } else if (c == '{' || c == '[') {
        char close = (c == '{') ? '}' : ']';
        int depth = 1;
        ++pos;
        while (pos < len && depth > 0) {
            if (s[pos] == '"') {
                std::string dummy;
                parse_json_string(s, len, pos, dummy);
            } else if (s[pos] == c) {
                ++depth;
                ++pos;
            } else if (s[pos] == close) {
                --depth;
                ++pos;
            } else {
                ++pos;
            }
        }
    } else {
        while (pos < len && s[pos] != ',' && s[pos] != '}' && s[pos] != ']' && !std::isspace(static_cast<unsigned char>(s[pos]))) {
            ++pos;
        }
    }
}

static void append_words_from_json(const char *json, std::string &acc) {
    if (!json) return;
    size_t len = std::strlen(json);
    size_t pos = 0;
    skip_ws(json, len, pos);
    if (pos >= len || json[pos] != '[') return;
    ++pos;

    while (pos < len) {
        skip_ws(json, len, pos);
        if (pos >= len || json[pos] == ']') break;
        if (json[pos] == ',') { ++pos; continue; }
        if (json[pos] != '{') { skip_json_value(json, len, pos); continue; }
        ++pos;

        std::string text;
        bool join = false;
        while (pos < len) {
            skip_ws(json, len, pos);
            if (pos >= len || json[pos] == '}') { if (pos < len) ++pos; break; }
            if (json[pos] == ',') { ++pos; continue; }

            std::string key;
            if (!parse_json_string(json, len, pos, key)) break;
            skip_ws(json, len, pos);
            if (pos >= len || json[pos] != ':') break;
            ++pos;
            skip_ws(json, len, pos);

            if (key == "text") {
                parse_json_string(json, len, pos, text);
            } else if (key == "join") {
                if (pos + 4 <= len && std::strncmp(json + pos, "true", 4) == 0) {
                    join = true;
                    pos += 4;
                } else {
                    skip_json_value(json, len, pos);
                }
            } else {
                skip_json_value(json, len, pos);
            }
        }

        if (!text.empty()) {
            bool should_join = join || acc.empty() || acc.back() == '\n' || acc.back() == ' ' || text.front() == '\n';
            if (!should_join) acc.push_back(' ');
            acc += text;
        }
    }
}

static int run(const std::string &model_dir, int threads) {
    std::string asr_path = model_dir + "/en-ru-uk.tzf";
    std::string vad_path = model_dir + "/silero_vad.onnx";
    std::string lid_path = model_dir + "/tinylid.bin";

    std::vector<uint8_t> asr_bytes, vad_bytes, lid_bytes;
    if (!read_file_bytes(asr_path, asr_bytes)) {
        fprintf(stderr, "Не найден файл модели: %s\n", asr_path.c_str());
        return 3;
    }
    if (!read_file_bytes(vad_path, vad_bytes)) {
        fprintf(stderr, "Не найден файл Silero VAD: %s\n", vad_path.c_str());
        return 3;
    }

    char err[512] = {};
    std::unique_ptr<tinyasr_models, decltype(&tinyasr_free)> models(
        tinyasr_load(asr_bytes.data(), asr_bytes.size(), vad_bytes.data(), vad_bytes.size(), err, sizeof(err)),
        tinyasr_free);
    asr_bytes.clear();
    asr_bytes.shrink_to_fit();
    if (!models) {
        fprintf(stderr, "tinyasr_load: %s\n", err);
        return 4;
    }
    uint32_t clamped_threads = threads > 0 ? static_cast<uint32_t>(threads) : 2;
    tinyasr_set_threads(models.get(), clamped_threads);

    std::unique_ptr<TinylidModel, decltype(&tinylid_free)> lid(nullptr, tinylid_free);
    if (read_file_bytes(lid_path, lid_bytes)) {
        lid.reset(tinylid_load(lid_bytes.data(), lid_bytes.size()));
        lid_bytes.clear();
        lid_bytes.shrink_to_fit();
        if (lid) {
            tinylid_set_vad(lid.get(), vad_bytes.data(), vad_bytes.size());
            tinylid_set_threads(lid.get(), clamped_threads);
        }
    }
    vad_bytes.clear();
    vad_bytes.shrink_to_fit();

    if (!reply("TinyASR · CPU")) return 5;

    constexpr uint32_t max_samples = 16000 * 300;
    std::vector<float> pcm;

    while (true) {
        uint32_t request[2];
        if (fread(request, sizeof(uint32_t), 2, stdin) != 2) return feof(stdin) ? 0 : 6;
        uint32_t count = request[0];
        uint32_t language = request[1];
        if (count == 0 || count > max_samples || language >= 3) return 6;
        pcm.resize(count);
        if (fread(pcm.data(), sizeof(float), count, stdin) != count) return 6;

        std::string lang = (language == 1) ? "en" : "ru";
        if (language == 2 && lid) {
            char detected[32] = {};
            float prob = 0.0f;
            if (tinylid_detect(lid.get(), pcm.data(), count, "ru,en", detected, sizeof(detected), &prob) == 1 &&
                detected[0] != '\0') {
                lang = detected;
            }
        }

        std::memset(err, 0, sizeof(err));
        std::unique_ptr<tinyasr_file, decltype(&tinyasr_file_free)> file(
            tinyasr_file_new(models.get(), lang.c_str(), 0, err, sizeof(err)),
            tinyasr_file_free);
        if (!file) {
            fprintf(stderr, "tinyasr_file_new: %s\n", err);
            return 7;
        }

        std::string result;
        constexpr size_t chunk = 16000;
        for (size_t offset = 0; offset < pcm.size(); offset += chunk) {
            size_t n = (pcm.size() - offset < chunk) ? (pcm.size() - offset) : chunk;
            tinyasr_file_push(file.get(), pcm.data() + offset, n);
            while (const char *words = tinyasr_file_next(file.get())) {
                append_words_from_json(words, result);
            }
        }
        tinyasr_file_finish(file.get());
        while (const char *words = tinyasr_file_next(file.get())) {
            append_words_from_json(words, result);
        }

        if (!reply(result)) return 5;
    }
}

#ifdef _WIN32
int wmain(int argc, wchar_t **argv) {
    if (argc != 3) return 2;
    SetErrorMode(SEM_FAILCRITICALERRORS | SEM_NOGPFAULTERRORBOX);
    SetDefaultDllDirectories(LOAD_LIBRARY_SEARCH_APPLICATION_DIR | LOAD_LIBRARY_SEARCH_SYSTEM32);
    _setmode(_fileno(stdin), _O_BINARY);
    _setmode(_fileno(stdout), _O_BINARY);
    return run(utf8(argv[1]), _wtoi(argv[2]));
}
#else
int main(int argc, char **argv) {
    if (argc != 3) return 2;
    return run(argv[1], std::atoi(argv[2]));
}
#endif
