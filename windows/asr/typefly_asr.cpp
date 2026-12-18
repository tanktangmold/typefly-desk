// 0.9.0 按住说话的本机识别：whisper.cpp（MIT）外面包一层简单的 C 接口，后台程序 Typefly.exe 用 P/Invoke 调。
// 模型路径用宽字符打开（用户名是中文时 C:\Users\张三\AppData 也行）；只在 CPU 上算；whisper 自己的日志全关掉（不写识别出的字）
#include <cstdio>
#include <cstring>
#include <string>
#include <windows.h>
#include "whisper.h"

#define TF_API extern "C" __declspec(dllexport)

static size_t readFile(void* ctx, void* out, size_t n) { return fread(out, 1, n, static_cast<FILE*>(ctx)); }
static bool eofFile(void* ctx) { return feof(static_cast<FILE*>(ctx)) != 0; }
static void closeFile(void* ctx) { fclose(static_cast<FILE*>(ctx)); }
static void quiet(enum ggml_log_level, const char*, void*) {}

struct Asr {
    whisper_context* ctx = nullptr;
    int threads = 4;
};

// flags：1 = 用 flash attention（CPU 上快一些）
TF_API void* tfasr_load(const wchar_t* path, int threads, int flags) {
    whisper_log_set(quiet, nullptr);
    FILE* f = _wfopen(path, L"rb");
    if (!f) return nullptr;
    setvbuf(f, nullptr, _IOFBF, 1 << 20);
    whisper_model_loader loader = {};
    loader.context = f;
    loader.read = readFile;
    loader.eof = eofFile;
    loader.close = closeFile;
    whisper_context_params cp = whisper_context_default_params();
    cp.use_gpu = false;
    cp.flash_attn = (flags & 1) != 0;
    whisper_context* ctx = whisper_init_with_params(&loader, cp);   // 读完会自己调 close
    if (!ctx) return nullptr;
    auto* a = new Asr();
    a->ctx = ctx;
    a->threads = threads > 0 ? threads : 4;
    return a;
}

// pcm：16 kHz 单声道 -1～1。audioCtx：编码器看多长（0 = 整 30 秒；短句给小的值快很多）。
// 回写进 out 的 UTF-8 字节数（不含结尾 0）；出错回 -1
TF_API int tfasr_run(void* handle, const float* pcm, int samples, const char* lang, const char* prompt, int audioCtx, char* out, int cap) {
    auto* a = static_cast<Asr*>(handle);
    if (!a || !a->ctx || !pcm || samples <= 0 || !out || cap <= 1) return -1;
    whisper_full_params p = whisper_full_default_params(WHISPER_SAMPLING_GREEDY);
    p.n_threads = a->threads;
    p.language = lang && *lang ? lang : "auto";
    p.translate = false;
    p.no_context = true;
    p.no_timestamps = true;
    p.single_segment = false;
    p.print_special = false;
    p.print_progress = false;
    p.print_realtime = false;
    p.print_timestamps = false;
    p.suppress_blank = true;
    p.suppress_nst = true;
    p.initial_prompt = prompt && *prompt ? prompt : nullptr;
    p.audio_ctx = audioCtx > 0 ? audioCtx : 0;
    if (whisper_full(a->ctx, p, pcm, samples) != 0) return -1;
    std::string text;
    int n = whisper_full_n_segments(a->ctx);
    for (int i = 0; i < n; i++) {
        const char* t = whisper_full_get_segment_text(a->ctx, i);
        if (t) text += t;
    }
    int len = int(text.size());
    if (len >= cap) len = cap - 1;
    while (len > 0 && (static_cast<unsigned char>(text[len]) & 0xC0) == 0x80) len--;   // 截断时不留半个字
    memcpy(out, text.data(), size_t(len));
    out[len] = 0;
    return len;
}

TF_API void tfasr_free(void* handle) {
    auto* a = static_cast<Asr*>(handle);
    if (!a) return;
    if (a->ctx) whisper_free(a->ctx);
    delete a;
}
