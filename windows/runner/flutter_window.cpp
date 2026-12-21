#include "flutter_window.h"

#include <cstdio>
#include <optional>
#include <string>

#include "flutter/generated_plugin_registrant.h"

namespace {

std::wstring Utf8ToWide(const std::string& utf8) {
  if (utf8.empty()) return {};
  const int needed =
      MultiByteToWideChar(CP_UTF8, 0, utf8.c_str(), -1, nullptr, 0);
  if (needed <= 1) return {};
  std::wstring wide(static_cast<size_t>(needed - 1), L'\0');
  MultiByteToWideChar(CP_UTF8, 0, utf8.c_str(), -1, wide.data(), needed);
  return wide;
}

COLORREF ParseHexColor(const std::string& hex, COLORREF fallback) {
  if (hex.size() != 7 || hex[0] != '#') return fallback;
  unsigned int r = 0;
  unsigned int g = 0;
  unsigned int b = 0;
  if (sscanf_s(hex.c_str() + 1, "%02x%02x%02x", &r, &g, &b) != 3) {
    return fallback;
  }
  return RGB(r, g, b);
}

std::string GetStringArg(const flutter::EncodableMap& map, const char* key) {
  auto it = map.find(flutter::EncodableValue(key));
  if (it == map.end()) return {};
  if (const auto* s = std::get_if<std::string>(&it->second)) return *s;
  return {};
}

bool GetBoolArg(const flutter::EncodableMap& map, const char* key,
                bool fallback = false) {
  auto it = map.find(flutter::EncodableValue(key));
  if (it == map.end()) return fallback;
  if (const auto* b = std::get_if<bool>(&it->second)) return *b;
  return fallback;
}

double GetDoubleArg(const flutter::EncodableMap& map, const char* key,
                    double fallback = 0.0) {
  auto it = map.find(flutter::EncodableValue(key));
  if (it == map.end()) return fallback;
  if (const auto* d = std::get_if<double>(&it->second)) return *d;
  if (const auto* i = std::get_if<int32_t>(&it->second)) {
    return static_cast<double>(*i);
  }
  if (const auto* i = std::get_if<int64_t>(&it->second)) {
    return static_cast<double>(*i);
  }
  return fallback;
}

int64_t GetInt64Arg(const flutter::EncodableMap& map, const char* key,
                    int64_t fallback = 0) {
  auto it = map.find(flutter::EncodableValue(key));
  if (it == map.end()) return fallback;
  if (const auto* i = std::get_if<int64_t>(&it->second)) return *i;
  if (const auto* i = std::get_if<int32_t>(&it->second)) {
    return static_cast<int64_t>(*i);
  }
  return fallback;
}

}  // namespace

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  RECT frame = GetClientArea();

  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      frame.right - frame.left, frame.bottom - frame.top, project_);
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    return false;
  }
  RegisterPlugins(flutter_controller_->engine());
  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  SetupChannels();

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    this->Show();
  });
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::SetupChannels() {
  auto* messenger = flutter_controller_->engine()->messenger();

  dock_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          messenger, "io.github.tlw00988.sonata/layer_dock",
          &flutter::StandardMethodCodec::GetInstance());

  DockCallbacks dock_cb;
  dock_cb.on_play_pause = [this]() {
    if (dock_channel_) {
      dock_channel_->InvokeMethod("playPause", nullptr);
    }
  };
  dock_cb.on_next = [this]() {
    if (dock_channel_) {
      dock_channel_->InvokeMethod("next", nullptr);
    }
  };
  dock_cb.on_previous = [this]() {
    if (dock_channel_) {
      dock_channel_->InvokeMethod("previous", nullptr);
    }
  };
  dock_cb.on_seek = [this](double progress) {
    if (dock_channel_) {
      dock_channel_->InvokeMethod(
          "seek", std::make_unique<flutter::EncodableValue>(progress));
    }
  };
  floating_dock_ = std::make_unique<WindowsFloatingDock>(std::move(dock_cb));

  dock_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) {
        const auto& method = call.method_name();
        if (method == "toggle") {
          const bool visible = floating_dock_->Toggle();
          result->Success(flutter::EncodableValue(visible));
        } else if (method == "show") {
          floating_dock_->Show();
          result->Success();
        } else if (method == "hide") {
          floating_dock_->Hide();
          result->Success();
        } else if (method == "updateState") {
          if (const auto* map =
                  std::get_if<flutter::EncodableMap>(call.arguments())) {
            DockState st;
            st.title = Utf8ToWide(GetStringArg(*map, "title"));
            st.artist = Utf8ToWide(GetStringArg(*map, "artist"));
            st.lyric = Utf8ToWide(GetStringArg(*map, "lyric"));
            st.playing = GetBoolArg(*map, "playing", false);
            st.progress = GetDoubleArg(*map, "progress", 0.0);
            st.duration_ms = GetInt64Arg(*map, "durationMs", 0);
            st.position_ms = GetInt64Arg(*map, "positionMs", 0);
            const std::string accent_hex = GetStringArg(*map, "accentColor");
            st.accent = ParseHexColor(accent_hex, RGB(0x63, 0x66, 0xF1));
            st.is_dark = GetBoolArg(*map, "isDark", true);
            floating_dock_->UpdateState(st);
          }
          result->Success();
        } else {
          result->NotImplemented();
        }
      });

  tray_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          messenger, "io.github.tlw00988.sonata/windows_tray",
          &flutter::StandardMethodCodec::GetInstance());

  TrayCallbacks tray_cb;
  tray_cb.on_toggle_window = [this]() { ToggleWindowVisibility(); };
  tray_cb.on_play_pause = [this]() {
    if (tray_channel_) {
      tray_channel_->InvokeMethod("playPause", nullptr);
    }
  };
  tray_cb.on_next = [this]() {
    if (tray_channel_) {
      tray_channel_->InvokeMethod("next", nullptr);
    }
  };
  tray_cb.on_previous = [this]() {
    if (tray_channel_) {
      tray_channel_->InvokeMethod("previous", nullptr);
    }
  };
  tray_cb.on_toggle_dock = [this]() {
    if (tray_channel_) {
      tray_channel_->InvokeMethod("toggleDock", nullptr);
    }
  };
  tray_cb.on_quit = [this]() {
    allow_close_ = true;
    PostMessageW(GetHandle(), WM_CLOSE, 0, 0);
  };
  tray_icon_ = std::make_unique<WindowsTrayIcon>(GetHandle(), std::move(tray_cb));
  if (tray_icon_->Create()) {
    tray_icon_->SetHideOnClose(true);
  }

  tray_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) {
        const auto& method = call.method_name();
        if (method == "setPlaying") {
          if (const auto* b = std::get_if<bool>(call.arguments())) {
            tray_icon_->SetPlaying(*b);
          }
          result->Success();
        } else if (method == "setIsZh") {
          if (const auto* b = std::get_if<bool>(call.arguments())) {
            tray_icon_->SetIsZh(*b);
          }
          result->Success();
        } else if (method == "setTitle") {
          if (const auto* s = std::get_if<std::string>(call.arguments())) {
            tray_icon_->SetTitle(Utf8ToWide(*s));
          }
          result->Success();
        } else if (method == "setHideOnClose") {
          if (const auto* b = std::get_if<bool>(call.arguments())) {
            tray_icon_->SetHideOnClose(*b);
          }
          result->Success();
        } else if (method == "toggleWindow") {
          ToggleWindowVisibility();
          result->Success();
        } else if (method == "quitApp") {
          allow_close_ = true;
          PostMessageW(GetHandle(), WM_CLOSE, 0, 0);
          result->Success();
        } else {
          result->NotImplemented();
        }
      });
}

void FlutterWindow::ToggleWindowVisibility() {
  HWND hwnd = GetHandle();
  if (!hwnd) return;
  if (IsWindowVisible(hwnd)) {
    ShowWindow(hwnd, SW_HIDE);
  } else {
    ShowWindow(hwnd, SW_SHOW);
    SetForegroundWindow(hwnd);
  }
}

void FlutterWindow::OnDestroy() {
  tray_icon_.reset();
  floating_dock_.reset();
  dock_channel_.reset();
  tray_channel_.reset();

  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    if (result) {
      return *result;
    }
  }

  switch (message) {
    case WindowsTrayIcon::kTrayCallbackMessage:
      if (tray_icon_ && tray_icon_->HandleTrayMessage(lparam)) {
        return 0;
      }
      break;
    case WM_COMMAND:
      if (tray_icon_ &&
          tray_icon_->HandleCommand(static_cast<UINT>(LOWORD(wparam)))) {
        return 0;
      }
      break;
    case WM_CLOSE:
      if (!allow_close_ && tray_icon_ && tray_icon_->hide_on_close()) {
        ShowWindow(hwnd, SW_HIDE);
        return 0;
      }
      break;
    case WM_FONTCHANGE:
      flutter_controller_->engine()->ReloadSystemFonts();
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
