// dmc_style: a small REFramework plugin that gives Lua what it lacks for the DMC-style rank HUD:
//   * image drawing (PNG sprites, rotated/tinted/cropped) through our own Dear ImGui context on the game's D3D12
//     swapchain, drawn in REFramework's on_present;
//   * sound playback (16-bit PCM WAV) through XAudio2.
// Lua builds a draw list each frame (begin_frame .. end_frame); the newest finished list is drawn at present.
// Asset paths are relative to <game>\reframework\data\dmc_style\.
//
// Lua is compiled into this DLL from REFramework's own sources (as C, like REFramework does). The functions below
// never raise Lua errors (no luaL_check*/lua_error): bad input returns nil/false instead.

#include <windows.h>
#include <d3d12.h>
#include <dxgi1_4.h>
#include <xaudio2.h>
#include <wrl/client.h>

#include <algorithm>
#include <atomic>
#include <chrono>
#include <cmath>
#include <cstdio>
#include <fstream>
#include <mutex>
#include <string>
#include <vector>

#include <reframework/API.h>

extern "C" {
#include "lua.h"
#include "lauxlib.h"
}

#include "imgui.h"
#include "backends/imgui_impl_dx12.h"

#define STB_IMAGE_IMPLEMENTATION
#define STBI_ONLY_PNG
#include "stb_image.h"

using Microsoft::WRL::ComPtr;
using Clock = std::chrono::steady_clock;

static const REFrameworkPluginInitializeParam* g_param{};
static std::wstring g_base; // <game>\reframework\data\dmc_style\

static void log_info(const char* fmt, const char* a = "", const char* b = "") {
    if (g_param) g_param->functions->log_info(fmt, a, b);
}

static std::wstring widen(const char* s) {
    int n = MultiByteToWideChar(CP_UTF8, 0, s, -1, nullptr, 0);
    std::wstring w(n > 0 ? n - 1 : 0, L'\0');
    if (n > 0) MultiByteToWideChar(CP_UTF8, 0, s, -1, w.data(), n);
    return w;
}

static std::wstring resolve(const char* path) {
    std::wstring w = widen(path);
    if (w.size() > 1 && (w[1] == L':' || w[0] == L'\\' || w[0] == L'/')) return w;
    return g_base + w;
}

static bool read_file(const std::wstring& path, std::vector<uint8_t>& out) {
    std::ifstream f(path, std::ios::binary);
    if (!f) return false;
    f.seekg(0, std::ios::end);
    out.resize((size_t)f.tellg());
    f.seekg(0);
    f.read((char*)out.data(), out.size());
    return (bool)f;
}

// ---------------------------------------------------------------------------------------------------------------
// Shared state (Lua threads write, the present thread reads)

struct Image {
    int w{}, h{};
    std::vector<uint8_t> rgba;
    ComPtr<ID3D12Resource> tex;
    D3D12_CPU_DESCRIPTOR_HANDLE cpu{};
    D3D12_GPU_DESCRIPTOR_HANDLE gpu{};
};

enum class CmdType { Image, Rect, Text, Blend };

struct Cmd {
    CmdType type{};
    int img{};
    float x{}, y{}, w{}, h{}, angle{}, u0{0}, v0{0}, u1{1}, v1{1}, size{};
    ImU32 col{IM_COL32_WHITE};
    int align{};
    std::string text;
};

static std::mutex g_mtx;
static std::vector<Image> g_images;         // id = index + 1
static std::vector<Cmd> g_build, g_ready;    // Lua builds g_build; end_frame moves it to g_ready
static Clock::time_point g_ready_time{};
static std::vector<std::wstring> g_font_queue;
static bool g_font_loaded{};
static ImFont* g_font{};

// ---------------------------------------------------------------------------------------------------------------
// D3D12 + ImGui

struct Frame {
    ComPtr<ID3D12CommandAllocator> alloc;
    UINT64 fence_value{};
};

static struct {
    bool ready{};
    ID3D12Device* device{};
    ID3D12CommandQueue* queue{};
    IDXGISwapChain3* swapchain{};
    ComPtr<ID3D12DescriptorHeap> rtv_heap, srv_heap;
    std::vector<ComPtr<ID3D12Resource>> backbuffers;
    std::vector<Frame> frames;
    ComPtr<ID3D12GraphicsCommandList> list;
    ComPtr<ID3D12Fence> fence;
    UINT64 fence_next{1};
    HANDLE fence_event{};
    UINT rtv_size{}, srv_size{};
    std::vector<int> srv_free;
    UINT width{}, height{};
} g_dx;

static ImGuiContext* g_ctx{};
static constexpr int SRV_COUNT = 128;

static void srv_alloc(ImGui_ImplDX12_InitInfo*, D3D12_CPU_DESCRIPTOR_HANDLE* cpu, D3D12_GPU_DESCRIPTOR_HANDLE* gpu) {
    int i = g_dx.srv_free.back();
    g_dx.srv_free.pop_back();
    cpu->ptr = g_dx.srv_heap->GetCPUDescriptorHandleForHeapStart().ptr + (SIZE_T)i * g_dx.srv_size;
    gpu->ptr = g_dx.srv_heap->GetGPUDescriptorHandleForHeapStart().ptr + (UINT64)i * g_dx.srv_size;
}

static void srv_free(ImGui_ImplDX12_InitInfo*, D3D12_CPU_DESCRIPTOR_HANDLE cpu, D3D12_GPU_DESCRIPTOR_HANDLE) {
    g_dx.srv_free.push_back((int)((cpu.ptr - g_dx.srv_heap->GetCPUDescriptorHandleForHeapStart().ptr) / g_dx.srv_size));
}

static void wait_gpu() {
    if (!g_dx.fence || !g_dx.queue) return;
    UINT64 v = g_dx.fence_next++;
    g_dx.queue->Signal(g_dx.fence.Get(), v);
    if (g_dx.fence->GetCompletedValue() < v) {
        g_dx.fence->SetEventOnCompletion(v, g_dx.fence_event);
        WaitForSingleObject(g_dx.fence_event, 2000);
    }
}

static void shutdown_dx() {
    if (!g_dx.ready) return;
    wait_gpu();
    ImGui::SetCurrentContext(g_ctx);
    ImGui_ImplDX12_Shutdown();
    {
        std::scoped_lock lk{g_mtx};
        for (auto& img : g_images) { img.tex.Reset(); img.gpu = {}; }
    }
    g_dx.backbuffers.clear();
    g_dx.frames.clear();
    g_dx.list.Reset();
    g_dx.rtv_heap.Reset();
    g_dx.srv_heap.Reset();
    g_dx.ready = false;
}

static bool init_dx() {
    auto rd = g_param->renderer_data;
    if (rd->renderer_type != REFRAMEWORK_RENDERER_D3D12 || !rd->device || !rd->swapchain || !rd->command_queue) return false;
    g_dx.device = (ID3D12Device*)rd->device;
    g_dx.queue = (ID3D12CommandQueue*)rd->command_queue;
    g_dx.swapchain = (IDXGISwapChain3*)rd->swapchain;

    DXGI_SWAP_CHAIN_DESC sd{};
    if (FAILED(g_dx.swapchain->GetDesc(&sd))) return false;
    UINT count = sd.BufferCount;
    g_dx.width = sd.BufferDesc.Width;
    g_dx.height = sd.BufferDesc.Height;

    D3D12_DESCRIPTOR_HEAP_DESC hd{D3D12_DESCRIPTOR_HEAP_TYPE_RTV, count, D3D12_DESCRIPTOR_HEAP_FLAG_NONE, 0};
    if (FAILED(g_dx.device->CreateDescriptorHeap(&hd, IID_PPV_ARGS(&g_dx.rtv_heap)))) return false;
    hd = {D3D12_DESCRIPTOR_HEAP_TYPE_CBV_SRV_UAV, SRV_COUNT, D3D12_DESCRIPTOR_HEAP_FLAG_SHADER_VISIBLE, 0};
    if (FAILED(g_dx.device->CreateDescriptorHeap(&hd, IID_PPV_ARGS(&g_dx.srv_heap)))) return false;
    g_dx.rtv_size = g_dx.device->GetDescriptorHandleIncrementSize(D3D12_DESCRIPTOR_HEAP_TYPE_RTV);
    g_dx.srv_size = g_dx.device->GetDescriptorHandleIncrementSize(D3D12_DESCRIPTOR_HEAP_TYPE_CBV_SRV_UAV);
    g_dx.srv_free.clear();
    for (int i = SRV_COUNT - 1; i >= 0; --i) g_dx.srv_free.push_back(i);

    DXGI_FORMAT fmt = DXGI_FORMAT_R8G8B8A8_UNORM;
    g_dx.backbuffers.resize(count);
    g_dx.frames.resize(count);
    for (UINT i = 0; i < count; ++i) {
        if (FAILED(g_dx.swapchain->GetBuffer(i, IID_PPV_ARGS(&g_dx.backbuffers[i])))) return false;
        fmt = g_dx.backbuffers[i]->GetDesc().Format;
        D3D12_CPU_DESCRIPTOR_HANDLE h{g_dx.rtv_heap->GetCPUDescriptorHandleForHeapStart().ptr + (SIZE_T)i * g_dx.rtv_size};
        g_dx.device->CreateRenderTargetView(g_dx.backbuffers[i].Get(), nullptr, h);
        if (FAILED(g_dx.device->CreateCommandAllocator(D3D12_COMMAND_LIST_TYPE_DIRECT, IID_PPV_ARGS(&g_dx.frames[i].alloc)))) return false;
    }
    if (FAILED(g_dx.device->CreateCommandList(0, D3D12_COMMAND_LIST_TYPE_DIRECT, g_dx.frames[0].alloc.Get(), nullptr, IID_PPV_ARGS(&g_dx.list)))) return false;
    g_dx.list->Close();
    if (!g_dx.fence) {
        if (FAILED(g_dx.device->CreateFence(0, D3D12_FENCE_FLAG_NONE, IID_PPV_ARGS(&g_dx.fence)))) return false;
        g_dx.fence_event = CreateEventW(nullptr, FALSE, FALSE, nullptr);
    }

    ImGui::SetCurrentContext(g_ctx);
    ImGui_ImplDX12_InitInfo info{};
    info.Device = g_dx.device;
    info.CommandQueue = g_dx.queue;
    info.NumFramesInFlight = (int)count;
    info.RTVFormat = fmt;
    info.DSVFormat = DXGI_FORMAT_UNKNOWN;
    info.SrvDescriptorHeap = g_dx.srv_heap.Get();
    info.SrvDescriptorAllocFn = srv_alloc;
    info.SrvDescriptorFreeFn = srv_free;
    if (!ImGui_ImplDX12_Init(&info)) return false;

    char msg[128];
    snprintf(msg, sizeof msg, "%ux%u, %u buffers, format %d", g_dx.width, g_dx.height, count, (int)fmt);
    log_info("[dmc_style] D3D12 ready: %s%s", msg, "");
    g_dx.ready = true;
    return true;
}

// Upload one image to the GPU (blocking; only happens once per image)
static bool upload_image(Image& img) {
    auto dev = g_dx.device;
    D3D12_HEAP_PROPERTIES hp{D3D12_HEAP_TYPE_DEFAULT};
    D3D12_RESOURCE_DESC rd{};
    rd.Dimension = D3D12_RESOURCE_DIMENSION_TEXTURE2D;
    rd.Width = img.w;
    rd.Height = img.h;
    rd.DepthOrArraySize = 1;
    rd.MipLevels = 1;
    rd.Format = DXGI_FORMAT_R8G8B8A8_UNORM;
    rd.SampleDesc.Count = 1;
    if (FAILED(dev->CreateCommittedResource(&hp, D3D12_HEAP_FLAG_NONE, &rd, D3D12_RESOURCE_STATE_COPY_DEST, nullptr, IID_PPV_ARGS(&img.tex)))) return false;

    UINT pitch = (img.w * 4 + D3D12_TEXTURE_DATA_PITCH_ALIGNMENT - 1) & ~(D3D12_TEXTURE_DATA_PITCH_ALIGNMENT - 1);
    D3D12_HEAP_PROPERTIES up{D3D12_HEAP_TYPE_UPLOAD};
    D3D12_RESOURCE_DESC bd{};
    bd.Dimension = D3D12_RESOURCE_DIMENSION_BUFFER;
    bd.Width = (UINT64)pitch * img.h;
    bd.Height = 1;
    bd.DepthOrArraySize = 1;
    bd.MipLevels = 1;
    bd.SampleDesc.Count = 1;
    bd.Layout = D3D12_TEXTURE_LAYOUT_ROW_MAJOR;
    ComPtr<ID3D12Resource> upload;
    if (FAILED(dev->CreateCommittedResource(&up, D3D12_HEAP_FLAG_NONE, &bd, D3D12_RESOURCE_STATE_GENERIC_READ, nullptr, IID_PPV_ARGS(&upload)))) return false;
    uint8_t* mapped{};
    D3D12_RANGE none{0, 0};
    if (FAILED(upload->Map(0, &none, (void**)&mapped))) return false;
    for (int y = 0; y < img.h; ++y) memcpy(mapped + (size_t)y * pitch, img.rgba.data() + (size_t)y * img.w * 4, (size_t)img.w * 4);
    upload->Unmap(0, nullptr);

    ComPtr<ID3D12CommandAllocator> alloc;
    ComPtr<ID3D12GraphicsCommandList> list;
    if (FAILED(dev->CreateCommandAllocator(D3D12_COMMAND_LIST_TYPE_DIRECT, IID_PPV_ARGS(&alloc)))) return false;
    if (FAILED(dev->CreateCommandList(0, D3D12_COMMAND_LIST_TYPE_DIRECT, alloc.Get(), nullptr, IID_PPV_ARGS(&list)))) return false;
    D3D12_TEXTURE_COPY_LOCATION src{}, dst{};
    src.pResource = upload.Get();
    src.Type = D3D12_TEXTURE_COPY_TYPE_PLACED_FOOTPRINT;
    src.PlacedFootprint.Footprint = {DXGI_FORMAT_R8G8B8A8_UNORM, (UINT)img.w, (UINT)img.h, 1, pitch};
    dst.pResource = img.tex.Get();
    dst.Type = D3D12_TEXTURE_COPY_TYPE_SUBRESOURCE_INDEX;
    list->CopyTextureRegion(&dst, 0, 0, 0, &src, nullptr);
    D3D12_RESOURCE_BARRIER b{};
    b.Type = D3D12_RESOURCE_BARRIER_TYPE_TRANSITION;
    b.Transition.pResource = img.tex.Get();
    b.Transition.Subresource = D3D12_RESOURCE_BARRIER_ALL_SUBRESOURCES;
    b.Transition.StateBefore = D3D12_RESOURCE_STATE_COPY_DEST;
    b.Transition.StateAfter = D3D12_RESOURCE_STATE_PIXEL_SHADER_RESOURCE;
    list->ResourceBarrier(1, &b);
    list->Close();
    g_dx.queue->ExecuteCommandLists(1, (ID3D12CommandList* const*)list.GetAddressOf());
    wait_gpu();

    D3D12_SHADER_RESOURCE_VIEW_DESC sv{};
    sv.Format = DXGI_FORMAT_R8G8B8A8_UNORM;
    sv.ViewDimension = D3D12_SRV_DIMENSION_TEXTURE2D;
    sv.Shader4ComponentMapping = D3D12_DEFAULT_SHADER_4_COMPONENT_MAPPING;
    sv.Texture2D.MipLevels = 1;
    srv_alloc(nullptr, &img.cpu, &img.gpu);
    dev->CreateShaderResourceView(img.tex.Get(), &sv, img.cpu);
    return true;
}

static void draw_cmds(ImDrawList* dl, const std::vector<Cmd>& cmds) {
    bool additive = false;
    for (auto& c : cmds) {
        if (c.type == CmdType::Blend) {
            bool want = c.size > 0.5f;
            if (want != additive) {
                dl->AddCallback(want ? ImGui_ImplDX12_UseAdditiveBlend : ImDrawCallback_ResetRenderState, nullptr);
                additive = want;
            }
        } else if (c.type == CmdType::Rect) {
            dl->AddRectFilled({c.x, c.y}, {c.x + c.w, c.y + c.h}, c.col);
        } else if (c.type == CmdType::Text) {
            ImFont* f = g_font ? g_font : ImGui::GetFont();
            ImVec2 sz = f->CalcTextSizeA(c.size, FLT_MAX, 0.0f, c.text.c_str());
            float x = c.x - (c.align == 1 ? sz.x * 0.5f : c.align == 2 ? sz.x : 0.0f);
            dl->AddText(f, c.size, {x, c.y}, c.col, c.text.c_str());
        } else {
            if (c.img < 1 || c.img > (int)g_images.size()) continue;
            auto& img = g_images[c.img - 1];
            if (!img.gpu.ptr) continue;
            float cx = c.x + c.w * 0.5f, cy = c.y + c.h * 0.5f, hw = c.w * 0.5f, hh = c.h * 0.5f;
            float s = sinf(c.angle), k = cosf(c.angle);
            auto rot = [&](float dx, float dy) { return ImVec2{cx + dx * k - dy * s, cy + dx * s + dy * k}; };
            dl->AddImageQuad((ImTextureID)img.gpu.ptr, rot(-hw, -hh), rot(hw, -hh), rot(hw, hh), rot(-hw, hh),
                             {c.u0, c.v0}, {c.u1, c.v0}, {c.u1, c.v1}, {c.u0, c.v1}, c.col);
        }
    }
    if (additive) dl->AddCallback(ImDrawCallback_ResetRenderState, nullptr);
}

static void on_present() {
    if (!g_dx.ready && !init_dx()) return;

    std::vector<Cmd> cmds;
    std::vector<std::wstring> fonts;
    {
        std::scoped_lock lk{g_mtx};
        for (auto& img : g_images)
            if (!img.gpu.ptr && !img.rgba.empty()) upload_image(img);
        fonts.swap(g_font_queue);
        if (Clock::now() - g_ready_time < std::chrono::milliseconds(300)) cmds = g_ready;
    }
    ImGui::SetCurrentContext(g_ctx);
    for (auto& f : fonts) {
        char path[MAX_PATH * 3]{};
        WideCharToMultiByte(CP_UTF8, 0, f.c_str(), -1, path, sizeof path, nullptr, nullptr);
        if (ImFont* font = ImGui::GetIO().Fonts->AddFontFromFileTTF(path, 32.0f)) g_font = font;
        log_info("[dmc_style] font %s: %s", path, g_font ? "ok" : "FAILED");
    }
    if (cmds.empty()) return;

    static Clock::time_point last = Clock::now();
    auto now = Clock::now();
    ImGuiIO& io = ImGui::GetIO();
    io.DisplaySize = {(float)g_dx.width, (float)g_dx.height};
    io.DeltaTime = std::max(1e-4f, std::chrono::duration<float>(now - last).count());
    last = now;
    ImGui_ImplDX12_NewFrame();
    ImGui::NewFrame();
    {
        std::scoped_lock lk{g_mtx};
        draw_cmds(ImGui::GetBackgroundDrawList(), cmds);
    }
    ImGui::Render();

    UINT bb = g_dx.swapchain->GetCurrentBackBufferIndex();
    if (bb >= g_dx.frames.size()) return;
    Frame& fr = g_dx.frames[bb];
    if (g_dx.fence->GetCompletedValue() < fr.fence_value) {
        g_dx.fence->SetEventOnCompletion(fr.fence_value, g_dx.fence_event);
        WaitForSingleObject(g_dx.fence_event, 2000);
    }
    fr.alloc->Reset();
    g_dx.list->Reset(fr.alloc.Get(), nullptr);
    D3D12_RESOURCE_BARRIER b{};
    b.Type = D3D12_RESOURCE_BARRIER_TYPE_TRANSITION;
    b.Transition.pResource = g_dx.backbuffers[bb].Get();
    b.Transition.Subresource = D3D12_RESOURCE_BARRIER_ALL_SUBRESOURCES;
    b.Transition.StateBefore = D3D12_RESOURCE_STATE_PRESENT;
    b.Transition.StateAfter = D3D12_RESOURCE_STATE_RENDER_TARGET;
    g_dx.list->ResourceBarrier(1, &b);
    D3D12_CPU_DESCRIPTOR_HANDLE rtv{g_dx.rtv_heap->GetCPUDescriptorHandleForHeapStart().ptr + (SIZE_T)bb * g_dx.rtv_size};
    g_dx.list->OMSetRenderTargets(1, &rtv, FALSE, nullptr);
    ID3D12DescriptorHeap* heaps[]{g_dx.srv_heap.Get()};
    g_dx.list->SetDescriptorHeaps(1, heaps);
    ImGui_ImplDX12_RenderDrawData(ImGui::GetDrawData(), g_dx.list.Get());
    b.Transition.StateBefore = D3D12_RESOURCE_STATE_RENDER_TARGET;
    b.Transition.StateAfter = D3D12_RESOURCE_STATE_PRESENT;
    g_dx.list->ResourceBarrier(1, &b);
    g_dx.list->Close();
    g_dx.queue->ExecuteCommandLists(1, (ID3D12CommandList* const*)g_dx.list.GetAddressOf());
    fr.fence_value = g_dx.fence_next++;
    g_dx.queue->Signal(g_dx.fence.Get(), fr.fence_value);
}

static void on_device_reset() {
    shutdown_dx();
}

// ---------------------------------------------------------------------------------------------------------------
// Audio (XAudio2)

struct Sound {
    WAVEFORMATEX fmt{};
    std::vector<uint8_t> data;
};

static std::mutex g_audio_mtx;
static ComPtr<IXAudio2> g_xa;
static IXAudio2MasteringVoice* g_master{};
static std::vector<Sound> g_sounds;
static std::vector<IXAudio2SourceVoice*> g_voices;

// XAudio2 stops for good after a critical error (e.g. the audio device changing, which can happen while the game
// loads): the engine callback flags it and the next init_audio() rebuilds the engine. Sounds are plain buffers and
// survive; voices die with the old engine (releasing it destroys them).
static std::atomic<bool> g_audio_dead{false};
struct EngineCallback : IXAudio2EngineCallback {
    void STDMETHODCALLTYPE OnProcessingPassStart() override {}
    void STDMETHODCALLTYPE OnProcessingPassEnd() override {}
    void STDMETHODCALLTYPE OnCriticalError(HRESULT) override { g_audio_dead = true; }
};
static EngineCallback g_engine_cb;

// Music: a few looping voices. A 4-channel sound is two stereo pairs (ch 0-1, ch 2-3; DMC5 music = front + rear) whose
// volumes are set separately through the output matrix, so the pairs can never drift apart.
static constexpr int MUSIC_SLOTS = 4;
static IXAudio2SourceVoice* g_music[MUSIC_SLOTS]{};
static int g_music_ch[MUSIC_SLOTS]{};

static bool init_audio() {
    if (g_audio_dead) {
        for (auto& m : g_music) m = nullptr;
        g_voices.clear();
        g_master = nullptr;
        if (g_xa) { g_xa->UnregisterForCallbacks(&g_engine_cb); g_xa.Reset(); }
        g_audio_dead = false;
    }
    if (g_xa) return true;
    CoInitializeEx(nullptr, COINIT_MULTITHREADED); // may already be initialised in another mode; that's fine
    if (FAILED(XAudio2Create(&g_xa, 0, XAUDIO2_DEFAULT_PROCESSOR))) return false;
    if (FAILED(g_xa->CreateMasteringVoice(&g_master))) { g_xa.Reset(); return false; }
    g_xa->RegisterForCallbacks(&g_engine_cb);
    return true;
}

static void reap_voices() {
    for (size_t i = 0; i < g_voices.size();) {
        XAUDIO2_VOICE_STATE st{};
        g_voices[i]->GetState(&st, XAUDIO2_VOICE_NOSAMPLESPLAYED);
        if (st.BuffersQueued == 0) {
            g_voices[i]->DestroyVoice();
            g_voices[i] = g_voices.back();
            g_voices.pop_back();
        } else {
            ++i;
        }
    }
}

static bool parse_wav(const std::vector<uint8_t>& f, Sound& s) {
    if (f.size() < 12 || memcmp(f.data(), "RIFF", 4) || memcmp(f.data() + 8, "WAVE", 4)) return false;
    bool have_fmt = false;
    for (size_t p = 12; p + 8 <= f.size();) {
        uint32_t size;
        memcpy(&size, f.data() + p + 4, 4);
        const uint8_t* body = f.data() + p + 8;
        if (p + 8 + size > f.size()) size = (uint32_t)(f.size() - p - 8);
        if (!memcmp(f.data() + p, "fmt ", 4) && size >= 16) {
            memcpy(&s.fmt, body, 16);
            s.fmt.cbSize = 0;
            have_fmt = true;
        } else if (!memcmp(f.data() + p, "data", 4)) {
            s.data.assign(body, body + size);
        }
        p += 8 + size + (size & 1);
    }
    return have_fmt && s.fmt.wFormatTag == WAVE_FORMAT_PCM && !s.data.empty();
}

// ---------------------------------------------------------------------------------------------------------------
// Lua API (global table dmc_style)

static float num(lua_State* L, int i, float def) {
    int ok = 0;
    lua_Number v = lua_tonumberx(L, i, &ok);
    return ok ? (float)v : def;
}

static ImU32 col(float r, float g, float b, float a) {
    auto c = [](float v) { return (int)(std::min(1.0f, std::max(0.0f, v)) * 255.0f + 0.5f); };
    return IM_COL32(c(r), c(g), c(b), c(a));
}

static int l_load_image(lua_State* L) {
    const char* p = lua_tostring(L, 1);
    if (!p) { lua_pushnil(L); lua_pushstring(L, "path expected"); return 2; }
    std::vector<uint8_t> file;
    if (!read_file(resolve(p), file)) { lua_pushnil(L); lua_pushstring(L, "file not found"); return 2; }
    int w, h, n;
    stbi_uc* px = stbi_load_from_memory(file.data(), (int)file.size(), &w, &h, &n, 4);
    if (!px) { lua_pushnil(L); lua_pushstring(L, "not a PNG"); return 2; }
    Image img;
    img.w = w;
    img.h = h;
    img.rgba.assign(px, px + (size_t)w * h * 4);
    stbi_image_free(px);
    int id;
    {
        std::scoped_lock lk{g_mtx};
        g_images.push_back(std::move(img));
        id = (int)g_images.size();
    }
    lua_pushinteger(L, id);
    lua_pushinteger(L, w);
    lua_pushinteger(L, h);
    return 3;
}

static int l_load_sound(lua_State* L) {
    const char* p = lua_tostring(L, 1);
    if (!p) { lua_pushnil(L); lua_pushstring(L, "path expected"); return 2; }
    std::vector<uint8_t> file;
    Sound s;
    if (!read_file(resolve(p), file)) { lua_pushnil(L); lua_pushstring(L, "file not found"); return 2; }
    if (!parse_wav(file, s)) { lua_pushnil(L); lua_pushstring(L, "not a 16-bit PCM WAV"); return 2; }
    double secs = (double)s.data.size() / std::max<DWORD>(1, s.fmt.nAvgBytesPerSec);
    std::scoped_lock lk{g_audio_mtx};
    if (!init_audio()) { lua_pushnil(L); lua_pushstring(L, "XAudio2 init failed"); return 2; }
    g_sounds.push_back(std::move(s));
    lua_pushinteger(L, (lua_Integer)g_sounds.size());
    lua_pushnumber(L, secs);
    return 2;
}

static int l_play(lua_State* L) {
    int id = (int)num(L, 1, 0);
    float vol = num(L, 2, 1.0f);
    std::scoped_lock lk{g_audio_mtx};
    if (!init_audio()) { lua_pushboolean(L, 0); return 1; }
    reap_voices();
    if (!g_xa || id < 1 || id > (int)g_sounds.size()) { lua_pushboolean(L, 0); return 1; }
    auto& s = g_sounds[id - 1];
    IXAudio2SourceVoice* v{};
    if (FAILED(g_xa->CreateSourceVoice(&v, &s.fmt))) { lua_pushboolean(L, 0); return 1; }
    XAUDIO2_BUFFER buf{};
    buf.Flags = XAUDIO2_END_OF_STREAM;
    buf.AudioBytes = (UINT32)s.data.size();
    buf.pAudioData = s.data.data();
    v->SubmitSourceBuffer(&buf);
    v->SetVolume(vol);
    v->Start();
    g_voices.push_back(v);
    lua_pushboolean(L, 1);
    return 1;
}

static int l_stop_all(lua_State*) {
    std::scoped_lock lk{g_audio_mtx};
    for (auto v : g_voices) v->DestroyVoice();
    g_voices.clear();
    return 0;
}

static int music_slot(lua_State* L) {
    int s = (int)num(L, 1, 0);
    return (s >= 1 && s <= MUSIC_SLOTS) ? s - 1 : -1;
}

static void music_destroy(int s) {
    if (g_music[s]) { g_music[s]->DestroyVoice(); g_music[s] = nullptr; }
}

static void music_mix(int s, float a, float b) {
    if (!g_music[s] || !g_master) return;
    XAUDIO2_VOICE_DETAILS md{};
    g_master->GetVoiceDetails(&md);
    UINT32 src = (UINT32)g_music_ch[s], dst = md.InputChannels;
    std::vector<float> m((size_t)src * dst, 0.0f); // m[d * src + c]
    for (UINT32 c = 0; c < src; ++c) {
        UINT32 d = c % 2; // left/right
        if (d >= dst) d = 0;
        m[(size_t)d * src + c] = c < 2 ? a : b;
    }
    g_music[s]->SetOutputMatrix(nullptr, src, dst, m.data());
}

// music_play(slot, sound_id, loop_begin_sample, loop_length_sample): starts silent; set levels with music_mix
static int l_music_play(lua_State* L) {
    int s = music_slot(L);
    int id = (int)num(L, 2, 0);
    std::scoped_lock lk{g_audio_mtx};
    if (!init_audio()) { lua_pushboolean(L, 0); return 1; }
    if (s < 0 || !g_xa || id < 1 || id > (int)g_sounds.size()) { lua_pushboolean(L, 0); return 1; }
    music_destroy(s);
    auto& snd = g_sounds[id - 1];
    IXAudio2SourceVoice* v{};
    if (FAILED(g_xa->CreateSourceVoice(&v, &snd.fmt))) { lua_pushboolean(L, 0); return 1; }
    UINT32 frames = (UINT32)(snd.data.size() / std::max<WORD>(1, snd.fmt.nBlockAlign));
    UINT32 lb = (UINT32)std::max(0.0f, num(L, 3, 0)), ll = (UINT32)std::max(0.0f, num(L, 4, 0));
    if (lb >= frames) lb = 0;
    if (ll == 0 || lb + ll > frames) ll = frames - lb;
    XAUDIO2_BUFFER buf{};
    buf.Flags = XAUDIO2_END_OF_STREAM;
    buf.AudioBytes = (UINT32)snd.data.size();
    buf.pAudioData = snd.data.data();
    buf.LoopBegin = lb;
    buf.LoopLength = ll;
    buf.LoopCount = XAUDIO2_LOOP_INFINITE;
    if (FAILED(v->SubmitSourceBuffer(&buf))) { v->DestroyVoice(); lua_pushboolean(L, 0); return 1; }
    g_music[s] = v;
    g_music_ch[s] = snd.fmt.nChannels;
    music_mix(s, 0.0f, 0.0f);
    v->Start();
    lua_pushboolean(L, 1);
    return 1;
}

// music_mix(slot, volume_ch01, volume_ch23)
static int l_music_mix(lua_State* L) {
    int s = music_slot(L);
    std::scoped_lock lk{g_audio_mtx};
    if (s >= 0) music_mix(s, num(L, 2, 0), num(L, 3, 0));
    return 0;
}

// music_pause(slot, paused)
static int l_music_pause(lua_State* L) {
    int s = music_slot(L);
    bool p = lua_toboolean(L, 2) != 0;
    std::scoped_lock lk{g_audio_mtx};
    if (s >= 0 && g_music[s]) { if (p) g_music[s]->Stop(); else g_music[s]->Start(); }
    return 0;
}

// music_pos(slot) -> samples played since music_play (keeps counting through loops; Lua maps it into the loop)
static int l_music_pos(lua_State* L) {
    int s = music_slot(L);
    std::scoped_lock lk{g_audio_mtx};
    if (s < 0 || !g_music[s] || g_audio_dead) { lua_pushnil(L); return 1; } // nil = this voice is gone
    XAUDIO2_VOICE_STATE st{};
    g_music[s]->GetState(&st);
    lua_pushinteger(L, (lua_Integer)st.SamplesPlayed);
    return 1;
}

static int l_music_stop(lua_State* L) {
    int s = music_slot(L);
    std::scoped_lock lk{g_audio_mtx};
    if (s >= 0) music_destroy(s);
    return 0;
}

static int l_load_font(lua_State* L) {
    const char* p = lua_tostring(L, 1);
    if (!p) { lua_pushboolean(L, 0); return 1; }
    std::wstring path = resolve(p);
    if (GetFileAttributesW(path.c_str()) == INVALID_FILE_ATTRIBUTES) { lua_pushboolean(L, 0); return 1; }
    std::scoped_lock lk{g_mtx};
    g_font_queue.push_back(path);
    lua_pushboolean(L, 1);
    return 1;
}

static int l_screen(lua_State* L) {
    UINT w = g_dx.width, h = g_dx.height;
    if (g_param && g_param->renderer_data->swapchain) {
        DXGI_SWAP_CHAIN_DESC sd{};
        if (SUCCEEDED(((IDXGISwapChain*)g_param->renderer_data->swapchain)->GetDesc(&sd))) {
            w = sd.BufferDesc.Width;
            h = sd.BufferDesc.Height;
        }
    }
    lua_pushinteger(L, w);
    lua_pushinteger(L, h);
    return 2;
}

static int l_begin_frame(lua_State*) {
    std::scoped_lock lk{g_mtx};
    g_build.clear();
    return 0;
}

static int l_end_frame(lua_State*) {
    std::scoped_lock lk{g_mtx};
    g_ready.swap(g_build);
    g_build.clear();
    g_ready_time = Clock::now();
    return 0;
}

// image(id, x, y, w, h [, alpha, angle, r, g, b, u0, v0, u1, v1])
static int l_image(lua_State* L) {
    Cmd c;
    c.type = CmdType::Image;
    c.img = (int)num(L, 1, 0);
    c.x = num(L, 2, 0); c.y = num(L, 3, 0); c.w = num(L, 4, 0); c.h = num(L, 5, 0);
    c.col = col(num(L, 8, 1), num(L, 9, 1), num(L, 10, 1), num(L, 6, 1));
    c.angle = num(L, 7, 0);
    c.u0 = num(L, 11, 0); c.v0 = num(L, 12, 0); c.u1 = num(L, 13, 1); c.v1 = num(L, 14, 1);
    std::scoped_lock lk{g_mtx};
    g_build.push_back(std::move(c));
    return 0;
}

// blend(additive): following images/rects/text are added onto the scene (glows) or alpha-blended (default)
static int l_blend(lua_State* L) {
    Cmd c;
    c.type = CmdType::Blend;
    c.size = lua_toboolean(L, 1) ? 1.0f : 0.0f;
    std::scoped_lock lk{g_mtx};
    g_build.push_back(std::move(c));
    return 0;
}

// rect(x, y, w, h, r, g, b, a)
static int l_rect(lua_State* L) {
    Cmd c;
    c.type = CmdType::Rect;
    c.x = num(L, 1, 0); c.y = num(L, 2, 0); c.w = num(L, 3, 0); c.h = num(L, 4, 0);
    c.col = col(num(L, 5, 1), num(L, 6, 1), num(L, 7, 1), num(L, 8, 1));
    std::scoped_lock lk{g_mtx};
    g_build.push_back(std::move(c));
    return 0;
}

// text(str, x, y, size, r, g, b, a [, align 0 left / 1 centre / 2 right])
static int l_text(lua_State* L) {
    const char* s = lua_tostring(L, 1);
    if (!s) return 0;
    Cmd c;
    c.type = CmdType::Text;
    c.text = s;
    c.x = num(L, 2, 0); c.y = num(L, 3, 0); c.size = num(L, 4, 24);
    c.col = col(num(L, 5, 1), num(L, 6, 1), num(L, 7, 1), num(L, 8, 1));
    c.align = (int)num(L, 9, 0);
    std::scoped_lock lk{g_mtx};
    g_build.push_back(std::move(c));
    return 0;
}

static void on_lua_state_created(lua_State* L) {
    static const luaL_Reg fns[] = {
        {"load_image", l_load_image}, {"load_sound", l_load_sound}, {"play", l_play}, {"stop_all", l_stop_all},
        {"load_font", l_load_font}, {"screen", l_screen}, {"begin_frame", l_begin_frame}, {"end_frame", l_end_frame},
        {"image", l_image}, {"rect", l_rect}, {"text", l_text}, {"music_play", l_music_play},
        {"music_mix", l_music_mix}, {"music_pause", l_music_pause}, {"music_stop", l_music_stop}, {"music_pos", l_music_pos}, {"blend", l_blend},
        {nullptr, nullptr}};
    lua_newtable(L);
    for (auto r = fns; r->name; ++r) {
        lua_pushcfunction(L, r->func);
        lua_setfield(L, -2, r->name);
    }
    lua_pushstring(L, "0.5");
    lua_setfield(L, -2, "version");
    lua_setglobal(L, "dmc_style");
}

static void on_lua_state_destroyed(lua_State*) {
    std::scoped_lock lk{g_mtx};
    g_build.clear();
    g_ready.clear();
}

// ---------------------------------------------------------------------------------------------------------------

extern "C" __declspec(dllexport) void reframework_plugin_required_version(REFrameworkPluginVersion* v) {
    v->major = REFRAMEWORK_PLUGIN_VERSION_MAJOR;
    v->minor = REFRAMEWORK_PLUGIN_VERSION_MINOR;
    v->patch = REFRAMEWORK_PLUGIN_VERSION_PATCH;
}

extern "C" __declspec(dllexport) bool reframework_plugin_initialize(const REFrameworkPluginInitializeParam* param) {
    g_param = param;
    wchar_t exe[MAX_PATH]{};
    GetModuleFileNameW(nullptr, exe, MAX_PATH);
    g_base = exe;
    g_base = g_base.substr(0, g_base.find_last_of(L"\\/") + 1) + L"reframework\\data\\dmc_style\\";

    IMGUI_CHECKVERSION();
    g_ctx = ImGui::CreateContext();
    ImGui::GetIO().IniFilename = nullptr;
    ImGui::GetIO().LogFilename = nullptr;

    param->functions->on_lua_state_created(on_lua_state_created);
    param->functions->on_lua_state_destroyed(on_lua_state_destroyed);
    param->functions->on_present(on_present);
    param->functions->on_device_reset(on_device_reset);
    log_info("[dmc_style] plugin loaded%s%s");
    return true;
}
