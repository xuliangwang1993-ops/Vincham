#ifndef RUNNER_PORT_NATIVE_PLUGIN_H_
#define RUNNER_PORT_NATIVE_PLUGIN_H_

#include <flutter/flutter_engine.h>
#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>
#include <windows.h>
#include <mmsystem.h>

#include <atomic>
#include <cstdint>
#include <memory>
#include <mutex>
#include <string>
#include <vector>

class PortNativePlugin {
 public:
  static constexpr ULONG_PTR kDeepLinkCopyDataId = 0x5643484D;  // 'VCHM'
  static constexpr const wchar_t* kWindowTitle = L"Vincham Port";

  PortNativePlugin(flutter::FlutterEngine* engine, HWND window_handle,
                   std::string initial_deep_link);
  ~PortNativePlugin();

  PortNativePlugin(const PortNativePlugin&) = delete;
  PortNativePlugin& operator=(const PortNativePlugin&) = delete;

  // Registers HKCU\Software\Classes\vincham so vincham:// links launch this exe.
  static void RegisterProtocolScheme();

  // Extracts the first vincham:// URI from command line arguments.
  static std::string ExtractDeepLinkFromArgs(
      const std::vector<std::string>& args);

  // If another instance is already running, focuses it and forwards |uri| via WM_COPYDATA.
  static bool ForwardToExistingInstance(const std::string& uri);

  // Handles an incoming deep link forwarded via WM_COPYDATA.
  void HandleDeepLink(const std::string& uri);

  // True while Windows kiosk lock (fullscreen, always-on-top, non-minimisable) is active.
  bool IsKioskLocked() const { return kiosk_locked_.load(); }
  bool SetKioskLocked(bool locked);

 private:
  void HandleDeepLinkMethodCall(
      const flutter::MethodCall<flutter::EncodableValue>& call,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result);

  void HandleMediaMethodCall(
      const flutter::MethodCall<flutter::EncodableValue>& call,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result);

  void HandleCredentialSyncMethodCall(
      const flutter::MethodCall<flutter::EncodableValue>& call,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result);

  void HandleWindowMethodCall(
      const flutter::MethodCall<flutter::EncodableValue>& call,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result);

  bool StartWavRecording(std::string* error_message);
  bool StopWavRecording(std::vector<uint8_t>* wav_bytes,
                        std::string* error_message);
  void CleanupWaveIn();

  static void CALLBACK WaveInProc(HWAVEIN hwi, UINT uMsg, DWORD_PTR dwInstance,
                                  DWORD_PTR dwParam1, DWORD_PTR dwParam2);
  void OnWaveData(WAVEHDR* header);

  static std::vector<uint8_t> BuildWavFile(const std::vector<uint8_t>& pcm);
  static std::wstring Utf8ToWide(const std::string& input);

  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      deep_link_channel_;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      media_channel_;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      credential_sync_channel_;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      window_channel_;

  HWND window_handle_{nullptr};
  std::atomic<bool> kiosk_locked_{false};
  LONG_PTR saved_style_{0};
  LONG_PTR saved_ex_style_{0};
  RECT saved_rect_{};
  bool has_saved_window_state_{false};

  std::mutex link_mutex_;
  std::string initial_deep_link_;

  // 16kHz mono 16-bit PCM WAV recording state (winmm).
  static constexpr size_t kNumBuffers = 4;
  static constexpr size_t kBufferBytes = 3200;       // 100ms @ 16kHz 16-bit mono
  static constexpr size_t kMaxPcmBytes = 32000 * 60; // 60 seconds cap

  std::atomic<bool> recording_{false};
  std::mutex audio_mutex_;
  HWAVEIN wave_in_{nullptr};
  WAVEHDR headers_[kNumBuffers]{};
  std::vector<uint8_t> buffers_[kNumBuffers];
  std::vector<uint8_t> pcm_data_;
};

#endif  // RUNNER_PORT_NATIVE_PLUGIN_H_
