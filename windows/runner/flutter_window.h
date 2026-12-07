#ifndef RUNNER_FLUTTER_WINDOW_H_
#define RUNNER_FLUTTER_WINDOW_H_

#include <flutter/dart_project.h>
#include <flutter/encodable_value.h>
#include <flutter/flutter_view_controller.h>
#include <flutter/method_channel.h>

#include <memory>

#include "heic_image_channel.h"
#include "win32_window.h"

// A window that does nothing but host a Flutter view.
class FlutterWindow : public Win32Window {
 public:
  // Creates a new FlutterWindow hosting a Flutter view running |project|.
  explicit FlutterWindow(const flutter::DartProject& project);
  virtual ~FlutterWindow();

 protected:
  // Win32Window:
  bool OnCreate() override;
  void OnDestroy() override;
  LRESULT MessageHandler(HWND window, UINT const message, WPARAM const wparam,
                         LPARAM const lparam) noexcept override;

 private:
  void RegisterBossKeyChannel();
  void RegisterAwakeChannel();
  void RegisterHeicImageChannel();
  struct HotkeyRegistration {
    bool registered = false;
    int id;
    UINT modifiers = 0;
    UINT vk = 0;
  };
  void UnregisterHotkey(HotkeyRegistration& hotkey);

  // The project to run.
  flutter::DartProject project_;

  // The Flutter instance hosted by this window.
  std::unique_ptr<flutter::FlutterViewController> flutter_controller_;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      boss_key_channel_;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> awake_channel_;
  DWORD awake_thread_id_ = 0;
  bool awake_ = false;
  // Decodes HEIC illustration bytes Flutter cannot decode. Owned here so it
  // can be shut down while the window handle is still valid.
  std::unique_ptr<heic_image::Channel> heic_image_channel_;
  HotkeyRegistration boss_hotkey_{false, 0x4651};
  HotkeyRegistration playback_hotkey_{false, 0x4653};
  // Destroying the Flutter child sends synchronous messages to the parent.
  // Its view has already gone away by then, so do not forward those messages.
  bool destroying_controller_ = false;
};

#endif  // RUNNER_FLUTTER_WINDOW_H_
