#include "port_native_plugin.h"

#include <shellapi.h>
#include <wincrypt.h>

#include <algorithm>
#include <cctype>
#include <cstring>

namespace {

bool StartsWithCaseInsensitive(const std::string& text,
                               const std::string& prefix) {
  if (text.size() < prefix.size()) return false;
  for (size_t i = 0; i < prefix.size(); ++i) {
    if (std::tolower(static_cast<unsigned char>(text[i])) !=
        std::tolower(static_cast<unsigned char>(prefix[i]))) {
      return false;
    }
  }
  return true;
}

void WriteLe16(std::vector<uint8_t>& out, uint16_t v) {
  out.push_back(static_cast<uint8_t>(v & 0xFF));
  out.push_back(static_cast<uint8_t>((v >> 8) & 0xFF));
}

void WriteLe32(std::vector<uint8_t>& out, uint32_t v) {
  out.push_back(static_cast<uint8_t>(v & 0xFF));
  out.push_back(static_cast<uint8_t>((v >> 8) & 0xFF));
  out.push_back(static_cast<uint8_t>((v >> 16) & 0xFF));
  out.push_back(static_cast<uint8_t>((v >> 24) & 0xFF));
}

void SetRegistryString(HKEY root, const wchar_t* subkey,
                       const wchar_t* value_name, const std::wstring& data) {
  HKEY key = nullptr;
  if (::RegCreateKeyExW(root, subkey, 0, nullptr, REG_OPTION_NON_VOLATILE,
                        KEY_SET_VALUE, nullptr, &key, nullptr) ==
      ERROR_SUCCESS) {
    const DWORD bytes = static_cast<DWORD>((data.size() + 1) * sizeof(wchar_t));
    ::RegSetValueExW(key, value_name, 0, REG_SZ,
                     reinterpret_cast<const BYTE*>(data.c_str()), bytes);
    ::RegCloseKey(key);
  }
}

}  // namespace

PortNativePlugin::PortNativePlugin(flutter::FlutterEngine* engine,
                                   HWND window_handle,
                                   std::string initial_deep_link)
    : window_handle_(window_handle),
      initial_deep_link_(std::move(initial_deep_link)) {
  auto* messenger = engine->messenger();
  const auto& codec = flutter::StandardMethodCodec::GetInstance();

  deep_link_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          messenger, "vincham.port/deep_link", &codec);
  deep_link_channel_->SetMethodCallHandler(
      [this](const auto& call, auto result) {
        HandleDeepLinkMethodCall(call, std::move(result));
      });

  media_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          messenger, "vincham.port/media", &codec);
  media_channel_->SetMethodCallHandler(
      [this](const auto& call, auto result) {
        HandleMediaMethodCall(call, std::move(result));
      });

  credential_sync_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          messenger, "vincham.port/credential_sync", &codec);
  credential_sync_channel_->SetMethodCallHandler(
      [this](const auto& call, auto result) {
        HandleCredentialSyncMethodCall(call, std::move(result));
      });

  window_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          messenger, "vincham.port/window", &codec);
  window_channel_->SetMethodCallHandler(
      [this](const auto& call, auto result) {
        HandleWindowMethodCall(call, std::move(result));
      });
}

PortNativePlugin::~PortNativePlugin() {
  if (kiosk_locked_.load()) {
    SetKioskLocked(false);
  }
  CleanupWaveIn();
}

void PortNativePlugin::RegisterProtocolScheme() {
  wchar_t exe_path[MAX_PATH] = {};
  DWORD len = ::GetModuleFileNameW(nullptr, exe_path, MAX_PATH);
  if (len == 0 || len >= MAX_PATH) return;

  std::wstring exe(exe_path, len);
  std::wstring icon = L"\"" + exe + L"\",0";
  std::wstring cmd = L"\"" + exe + L"\" \"%1\"";

  SetRegistryString(HKEY_CURRENT_USER, L"Software\\Classes\\vincham", nullptr,
                    L"URL:Vincham Port Protocol");
  SetRegistryString(HKEY_CURRENT_USER, L"Software\\Classes\\vincham",
                    L"URL Protocol", L"");
  SetRegistryString(HKEY_CURRENT_USER,
                    L"Software\\Classes\\vincham\\DefaultIcon", nullptr,
                    icon);
  SetRegistryString(HKEY_CURRENT_USER,
                    L"Software\\Classes\\vincham\\shell\\open\\command",
                    nullptr, cmd);
}

std::string PortNativePlugin::ExtractDeepLinkFromArgs(
    const std::vector<std::string>& args) {
  for (const auto& arg : args) {
    if (StartsWithCaseInsensitive(arg, "vincham://")) {
      return arg;
    }
  }
  return {};
}

bool PortNativePlugin::ForwardToExistingInstance(const std::string& uri) {
  HWND existing = ::FindWindowW(L"FLUTTER_RUNNER_WIN32_WINDOW", kWindowTitle);
  if (!existing) return false;

  if (::IsIconic(existing)) {
    ::ShowWindow(existing, SW_RESTORE);
  }
  ::SetForegroundWindow(existing);

  if (!uri.empty()) {
    COPYDATASTRUCT cds{};
    cds.dwData = kDeepLinkCopyDataId;
    cds.cbData = static_cast<DWORD>(uri.size());
    cds.lpData = const_cast<char*>(uri.data());
    ::SendMessageW(existing, WM_COPYDATA, 0, reinterpret_cast<LPARAM>(&cds));
  }
  return true;
}

void PortNativePlugin::HandleDeepLink(const std::string& uri) {
  if (uri.empty()) return;
  {
    std::lock_guard<std::mutex> lock(link_mutex_);
    initial_deep_link_ = uri;
  }
  if (deep_link_channel_) {
    deep_link_channel_->InvokeMethod(
        "onDeepLink", std::make_unique<flutter::EncodableValue>(uri));
  }
}

void PortNativePlugin::HandleDeepLinkMethodCall(
    const flutter::MethodCall<flutter::EncodableValue>& call,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  if (call.method_name() == "getInitialLink") {
    std::string link;
    {
      std::lock_guard<std::mutex> lock(link_mutex_);
      link = std::move(initial_deep_link_);
      initial_deep_link_.clear();
    }
    if (link.empty()) {
      result->Success(flutter::EncodableValue());
    } else {
      result->Success(flutter::EncodableValue(link));
    }
    return;
  }

  if (call.method_name() == "openUrl") {
    const auto* args =
        std::get_if<flutter::EncodableMap>(call.arguments());
    std::string url;
    if (args) {
      auto it = args->find(flutter::EncodableValue("url"));
      if (it != args->end()) {
        if (const auto* s = std::get_if<std::string>(&it->second)) {
          url = *s;
        }
      }
    }
    if (url.empty()) {
      result->Success(flutter::EncodableValue(false));
      return;
    }
    std::wstring wurl = Utf8ToWide(url);
    HINSTANCE res = ::ShellExecuteW(nullptr, L"open", wurl.c_str(), nullptr,
                                    nullptr, SW_SHOWNORMAL);
    bool ok = reinterpret_cast<INT_PTR>(res) > 32;
    result->Success(flutter::EncodableValue(ok));
    return;
  }

  result->NotImplemented();
}

void PortNativePlugin::HandleMediaMethodCall(
    const flutter::MethodCall<flutter::EncodableValue>& call,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  if (call.method_name() == "startRecording") {
    std::string err;
    bool ok = StartWavRecording(&err);
    flutter::EncodableMap map;
    map[flutter::EncodableValue("ok")] = flutter::EncodableValue(ok);
    map[flutter::EncodableValue("message")] = flutter::EncodableValue(
        ok ? "正在录音 (16kHz PCM16 WAV)" : err);
    result->Success(flutter::EncodableValue(map));
    return;
  }

  if (call.method_name() == "stopRecording") {
    std::vector<uint8_t> wav;
    std::string err;
    bool ok = StopWavRecording(&wav, &err);
    flutter::EncodableMap map;
    map[flutter::EncodableValue("ok")] = flutter::EncodableValue(ok);
    map[flutter::EncodableValue("bytes")] = flutter::EncodableValue(wav);
    map[flutter::EncodableValue("message")] =
        flutter::EncodableValue(ok ? "录音完成" : err);
    result->Success(flutter::EncodableValue(map));
    return;
  }

  if (call.method_name() == "scanImage") {
    flutter::EncodableMap map;
    map[flutter::EncodableValue("ok")] = flutter::EncodableValue(false);
    map[flutter::EncodableValue("qrPayloads")] =
        flutter::EncodableValue(flutter::EncodableList{});
    map[flutter::EncodableValue("ocrText")] = flutter::EncodableValue("");
    map[flutter::EncodableValue("message")] = flutter::EncodableValue(
        "Windows 桌面版暂不支持相机/相册扫码，请使用手动输入密钥或粘贴 otpauth:// 链接");
    result->Success(flutter::EncodableValue(map));
    return;
  }

  if (call.method_name() == "getCoarseLocation") {
    result->Success(flutter::EncodableValue(""));
    return;
  }

  result->NotImplemented();
}

bool PortNativePlugin::SetKioskLocked(bool locked) {
  if (!window_handle_ || !::IsWindow(window_handle_)) return false;
  if (locked == kiosk_locked_.load()) return true;

  if (locked) {
    saved_style_ = ::GetWindowLongPtrW(window_handle_, GWL_STYLE);
    saved_ex_style_ = ::GetWindowLongPtrW(window_handle_, GWL_EXSTYLE);
    ::GetWindowRect(window_handle_, &saved_rect_);
    has_saved_window_state_ = true;

    MONITORINFO mi{};
    mi.cbSize = sizeof(mi);
    HMONITOR mon =
        ::MonitorFromWindow(window_handle_, MONITOR_DEFAULTTONEAREST);
    ::GetMonitorInfoW(mon, &mi);

    LONG_PTR kiosk_style =
        (saved_style_ & ~(WS_CAPTION | WS_THICKFRAME | WS_MINIMIZEBOX |
                          WS_MAXIMIZEBOX | WS_SYSMENU)) |
        WS_POPUP;
    ::SetWindowLongPtrW(window_handle_, GWL_STYLE, kiosk_style);
    ::SetWindowLongPtrW(window_handle_, GWL_EXSTYLE,
                        saved_ex_style_ | WS_EX_TOPMOST);
    ::SetWindowPos(window_handle_, HWND_TOPMOST, mi.rcMonitor.left,
                   mi.rcMonitor.top, mi.rcMonitor.right - mi.rcMonitor.left,
                   mi.rcMonitor.bottom - mi.rcMonitor.top,
                   SWP_FRAMECHANGED | SWP_SHOWWINDOW);
    ::SetForegroundWindow(window_handle_);
    kiosk_locked_.store(true);
    return true;
  }

  kiosk_locked_.store(false);
  if (has_saved_window_state_) {
    ::SetWindowLongPtrW(window_handle_, GWL_STYLE, saved_style_);
    ::SetWindowLongPtrW(window_handle_, GWL_EXSTYLE,
                        saved_ex_style_ & ~WS_EX_TOPMOST);
    ::SetWindowPos(window_handle_, HWND_NOTOPMOST, saved_rect_.left,
                   saved_rect_.top, saved_rect_.right - saved_rect_.left,
                   saved_rect_.bottom - saved_rect_.top,
                   SWP_FRAMECHANGED | SWP_SHOWWINDOW);
  } else {
    ::SetWindowPos(window_handle_, HWND_NOTOPMOST, 0, 0, 0, 0,
                   SWP_NOMOVE | SWP_NOSIZE | SWP_FRAMECHANGED);
  }
  return true;
}


namespace {

constexpr char kB64[] =
    "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";

std::string Base64Encode(const BYTE* data, size_t len) {
  std::string out;
  out.reserve(((len + 2) / 3) * 4);
  for (size_t i = 0; i < len; i += 3) {
    uint32_t n = static_cast<uint32_t>(data[i]) << 16;
    if (i + 1 < len) n |= static_cast<uint32_t>(data[i + 1]) << 8;
    if (i + 2 < len) n |= static_cast<uint32_t>(data[i + 2]);
    out.push_back(kB64[(n >> 18) & 63]);
    out.push_back(kB64[(n >> 12) & 63]);
    out.push_back(i + 1 < len ? kB64[(n >> 6) & 63] : '=');
    out.push_back(i + 2 < len ? kB64[n & 63] : '=');
  }
  return out;
}

bool Base64Decode(const std::string& in, std::vector<uint8_t>* out) {
  out->clear();
  int val = 0;
  int bits = -8;
  for (unsigned char c : in) {
    if (c == '=') break;
    const char* p = strchr(kB64, c);
    if (!p || c == 0) return false;
    val = (val << 6) + static_cast<int>(p - kB64);
    bits += 6;
    if (bits >= 0) {
      out->push_back(static_cast<uint8_t>((val >> bits) & 0xFF));
      bits -= 8;
    }
  }
  return true;
}

// Extra entropy binds DPAPI blobs to this app's session storage.
const BYTE kSessionEntropy[] = "vincham.port.session.v1";

}  // namespace

void PortNativePlugin::HandleWindowMethodCall(
    const flutter::MethodCall<flutter::EncodableValue>& call,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  if (call.method_name() == "setKioskLock") {
    bool locked = false;
    if (const auto* args =
            std::get_if<flutter::EncodableMap>(call.arguments())) {
      auto it = args->find(flutter::EncodableValue("locked"));
      if (it != args->end()) {
        if (const auto* b = std::get_if<bool>(&it->second)) {
          locked = *b;
        }
      }
    }
    bool ok = SetKioskLocked(locked);
    result->Success(flutter::EncodableValue(ok));
    return;
  }
  if (call.method_name() == "dpapiProtect" ||
      call.method_name() == "dpapiUnprotect") {
    std::string value;
    if (const auto* args =
            std::get_if<flutter::EncodableMap>(call.arguments())) {
      auto it = args->find(flutter::EncodableValue("value"));
      if (it != args->end()) {
        if (const auto* v = std::get_if<std::string>(&it->second)) {
          value = *v;
        }
      }
    }
    DATA_BLOB entropy;
    entropy.pbData = const_cast<BYTE*>(kSessionEntropy);
    entropy.cbData = static_cast<DWORD>(sizeof(kSessionEntropy) - 1);
    DATA_BLOB in;
    DATA_BLOB out;
    out.pbData = nullptr;
    out.cbData = 0;
    std::vector<uint8_t> decoded;
    BOOL ok = FALSE;
    if (call.method_name() == "dpapiProtect") {
      in.pbData = reinterpret_cast<BYTE*>(const_cast<char*>(value.data()));
      in.cbData = static_cast<DWORD>(value.size());
      ok = ::CryptProtectData(&in, L"Vincham Port session", &entropy, nullptr,
                              nullptr, CRYPTPROTECT_UI_FORBIDDEN, &out);
      if (ok) {
        result->Success(
            flutter::EncodableValue(Base64Encode(out.pbData, out.cbData)));
      }
    } else {
      if (!Base64Decode(value, &decoded)) {
        result->Success(flutter::EncodableValue());
        return;
      }
      in.pbData = decoded.data();
      in.cbData = static_cast<DWORD>(decoded.size());
      ok = ::CryptUnprotectData(&in, nullptr, &entropy, nullptr, nullptr,
                                CRYPTPROTECT_UI_FORBIDDEN, &out);
      if (ok) {
        result->Success(flutter::EncodableValue(
            std::string(reinterpret_cast<char*>(out.pbData), out.cbData)));
      }
    }
    if (out.pbData) ::LocalFree(out.pbData);
    if (!ok) result->Success(flutter::EncodableValue());
    return;
  }
  result->NotImplemented();
}

void PortNativePlugin::HandleCredentialSyncMethodCall(
    const flutter::MethodCall<flutter::EncodableValue>& call,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  if (call.method_name() == "syncAccounts") {
    // iOS 18+ ASCredentialProviderExtension only.
    result->Success(flutter::EncodableValue(false));
    return;
  }
  result->NotImplemented();
}

bool PortNativePlugin::StartWavRecording(std::string* error_message) {
  CleanupWaveIn();

  WAVEFORMATEX fmt{};
  fmt.wFormatTag = WAVE_FORMAT_PCM;
  fmt.nChannels = 1;
  fmt.nSamplesPerSec = 16000;
  fmt.wBitsPerSample = 16;
  fmt.nBlockAlign = fmt.nChannels * (fmt.wBitsPerSample / 8);
  fmt.nAvgBytesPerSec = fmt.nSamplesPerSec * fmt.nBlockAlign;
  fmt.cbSize = 0;

  HWAVEIN hwi = nullptr;
  MMRESULT mr = ::waveInOpen(
      &hwi, WAVE_MAPPER, &fmt,
      reinterpret_cast<DWORD_PTR>(&PortNativePlugin::WaveInProc),
      reinterpret_cast<DWORD_PTR>(this), CALLBACK_FUNCTION);
  if (mr != MMSYSERR_NOERROR) {
    if (error_message) {
      if (mr == MMSYSERR_BADDEVICEID || mr == MMSYSERR_NODRIVER) {
        *error_message = "未检测到可用麦克风，请检查 Windows 音频输入设备";
      } else if (mr == MMSYSERR_ALLOCATED) {
        *error_message = "麦克风正被其他程序独占，请释放后重试";
      } else {
        *error_message =
            "无法打开麦克风，请在 Windows 设置 -> 隐私 -> 麦克风 中允许桌面应用访问";
      }
    }
    return false;
  }

  {
    std::lock_guard<std::mutex> lock(audio_mutex_);
    wave_in_ = hwi;
    pcm_data_.clear();
    pcm_data_.reserve(32000 * 6);
    for (size_t i = 0; i < kNumBuffers; ++i) {
      buffers_[i].assign(kBufferBytes, 0);
      std::memset(&headers_[i], 0, sizeof(WAVEHDR));
      headers_[i].lpData = reinterpret_cast<LPSTR>(buffers_[i].data());
      headers_[i].dwBufferLength = static_cast<DWORD>(buffers_[i].size());
      ::waveInPrepareHeader(wave_in_, &headers_[i], sizeof(WAVEHDR));
      ::waveInAddBuffer(wave_in_, &headers_[i], sizeof(WAVEHDR));
    }
  }

  recording_.store(true);
  mr = ::waveInStart(hwi);
  if (mr != MMSYSERR_NOERROR) {
    CleanupWaveIn();
    if (error_message) {
      *error_message = "启动 Windows 录音失败";
    }
    return false;
  }
  return true;
}

bool PortNativePlugin::StopWavRecording(std::vector<uint8_t>* wav_bytes,
                                        std::string* error_message) {
  if (!wave_in_) {
    if (error_message) *error_message = "当前未在录音";
    return false;
  }

  recording_.store(false);
  HWAVEIN hwi = wave_in_;
  ::waveInStop(hwi);
  ::waveInReset(hwi);

  std::vector<uint8_t> captured;
  {
    std::lock_guard<std::mutex> lock(audio_mutex_);
    for (size_t i = 0; i < kNumBuffers; ++i) {
      if (headers_[i].dwFlags & WHDR_PREPARED) {
        ::waveInUnprepareHeader(hwi, &headers_[i], sizeof(WAVEHDR));
      }
    }
    ::waveInClose(hwi);
    wave_in_ = nullptr;
    captured = std::move(pcm_data_);
    pcm_data_.clear();
  }

  if (captured.empty()) {
    if (error_message) {
      *error_message =
          "未录到音频数据，请检查 Windows 麦克风权限与默认输入设备";
    }
    return false;
  }

  if (wav_bytes) {
    *wav_bytes = BuildWavFile(captured);
  }
  return true;
}

void PortNativePlugin::CleanupWaveIn() {
  recording_.store(false);
  HWAVEIN hwi = nullptr;
  {
    std::lock_guard<std::mutex> lock(audio_mutex_);
    hwi = wave_in_;
    wave_in_ = nullptr;
  }
  if (!hwi) return;
  ::waveInStop(hwi);
  ::waveInReset(hwi);
  {
    std::lock_guard<std::mutex> lock(audio_mutex_);
    for (size_t i = 0; i < kNumBuffers; ++i) {
      if (headers_[i].dwFlags & WHDR_PREPARED) {
        ::waveInUnprepareHeader(hwi, &headers_[i], sizeof(WAVEHDR));
      }
    }
    pcm_data_.clear();
  }
  ::waveInClose(hwi);
}

void CALLBACK PortNativePlugin::WaveInProc(HWAVEIN /*hwi*/, UINT uMsg,
                                           DWORD_PTR dwInstance,
                                           DWORD_PTR dwParam1,
                                           DWORD_PTR /*dwParam2*/) {
  if (uMsg != WIM_DATA || dwInstance == 0 || dwParam1 == 0) return;
  auto* self = reinterpret_cast<PortNativePlugin*>(dwInstance);
  auto* hdr = reinterpret_cast<WAVEHDR*>(dwParam1);
  self->OnWaveData(hdr);
}

void PortNativePlugin::OnWaveData(WAVEHDR* header) {
  std::lock_guard<std::mutex> lock(audio_mutex_);
  if (header->dwBytesRecorded > 0 && pcm_data_.size() < kMaxPcmBytes) {
    const size_t remaining = kMaxPcmBytes - pcm_data_.size();
    const size_t to_copy =
        std::min<size_t>(header->dwBytesRecorded, remaining);
    const auto* src = reinterpret_cast<const uint8_t*>(header->lpData);
    pcm_data_.insert(pcm_data_.end(), src, src + to_copy);
  }
  if (recording_.load() && wave_in_ != nullptr) {
    header->dwBytesRecorded = 0;
    ::waveInAddBuffer(wave_in_, header, sizeof(WAVEHDR));
  }
}

std::vector<uint8_t> PortNativePlugin::BuildWavFile(
    const std::vector<uint8_t>& pcm) {
  const uint32_t data_size = static_cast<uint32_t>(pcm.size());
  const uint32_t riff_size = 36 + data_size;

  std::vector<uint8_t> wav;
  wav.reserve(44 + data_size);

  // RIFF header
  wav.insert(wav.end(), {'R', 'I', 'F', 'F'});
  WriteLe32(wav, riff_size);
  wav.insert(wav.end(), {'W', 'A', 'V', 'E'});

  // fmt chunk (PCM16, 1 channel, 16000 Hz)
  wav.insert(wav.end(), {'f', 'm', 't', ' '});
  WriteLe32(wav, 16);     // Subchunk1Size
  WriteLe16(wav, 1);      // AudioFormat = PCM
  WriteLe16(wav, 1);      // NumChannels = 1 (mono)
  WriteLe32(wav, 16000);  // SampleRate = 16000 Hz
  WriteLe32(wav, 32000);  // ByteRate = 16000 * 1 * 2
  WriteLe16(wav, 2);      // BlockAlign = 1 * 2
  WriteLe16(wav, 16);     // BitsPerSample = 16

  // data chunk
  wav.insert(wav.end(), {'d', 'a', 't', 'a'});
  WriteLe32(wav, data_size);
  wav.insert(wav.end(), pcm.begin(), pcm.end());
  return wav;
}

std::wstring PortNativePlugin::Utf8ToWide(const std::string& input) {
  if (input.empty()) return {};
  int needed = ::MultiByteToWideChar(CP_UTF8, 0, input.data(),
                                     static_cast<int>(input.size()), nullptr, 0);
  if (needed <= 0) return {};
  std::wstring out(static_cast<size_t>(needed), L'\0');
  ::MultiByteToWideChar(CP_UTF8, 0, input.data(),
                        static_cast<int>(input.size()), out.data(), needed);
  return out;
}
