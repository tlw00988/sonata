#ifndef RUNNER_TRAY_AND_DOCK_H_
#define RUNNER_TRAY_AND_DOCK_H_

#include <windows.h>

#include <functional>
#include <string>

struct DockState {
  std::wstring title = L"Sonata";
  std::wstring artist;
  std::wstring lyric;
  bool playing = false;
  double progress = 0.0;
  int64_t duration_ms = 0;
  int64_t position_ms = 0;
  COLORREF accent = RGB(0x63, 0x66, 0xF1);
  bool is_dark = true;
};

struct DockCallbacks {
  std::function<void()> on_play_pause;
  std::function<void()> on_next;
  std::function<void()> on_previous;
  std::function<void(double)> on_seek;
};

struct TrayCallbacks {
  std::function<void()> on_toggle_window;
  std::function<void()> on_play_pause;
  std::function<void()> on_next;
  std::function<void()> on_previous;
  std::function<void()> on_toggle_dock;
  std::function<void()> on_quit;
};

// Native Windows system tray icon using Shell_NotifyIconW and IDI_APP_ICON.
class WindowsTrayIcon {
 public:
  static constexpr UINT kTrayCallbackMessage = WM_APP + 101;

  WindowsTrayIcon(HWND owner_hwnd, TrayCallbacks callbacks);
  ~WindowsTrayIcon();

  WindowsTrayIcon(const WindowsTrayIcon&) = delete;
  WindowsTrayIcon& operator=(const WindowsTrayIcon&) = delete;

  bool Create();
  void Destroy();

  void SetTitle(const std::wstring& title);
  void SetPlaying(bool playing);
  void SetIsZh(bool is_zh) { has_ui_locale_ = true; is_zh_ = is_zh; }
  void SetHideOnClose(bool enabled) { hide_on_close_ = enabled; }
  bool hide_on_close() const { return hide_on_close_; }

  bool HandleTrayMessage(LPARAM lparam);
  bool HandleCommand(UINT command_id);

 private:
  void ShowContextMenu();

  HWND owner_hwnd_ = nullptr;
  TrayCallbacks callbacks_;
  bool created_ = false;
  bool hide_on_close_ = false;
  bool playing_ = false;
  bool has_ui_locale_ = false;
  bool is_zh_ = false;
  std::wstring title_ = L"Sonata";
};

// Borderless topmost layered floating dock anchored bottom-center on Windows,
// mirroring the Linux Wayland layer-shell fused control dock.
class WindowsFloatingDock {
 public:
  explicit WindowsFloatingDock(DockCallbacks callbacks);
  ~WindowsFloatingDock();

  WindowsFloatingDock(const WindowsFloatingDock&) = delete;
  WindowsFloatingDock& operator=(const WindowsFloatingDock&) = delete;

  void Show();
  void Hide();
  bool Toggle();
  bool is_visible() const { return visible_; }

  void UpdateState(const DockState& state);

 private:
  enum class HoverTarget {
    kNone,
    kGrip,
    kTrack,
    kPrev,
    kPlayPause,
    kNext,
  };

  bool EnsureWindow();
  void PositionBottomCenter();
  void Render();
  HoverTarget HitTest(int x, int y, double* out_progress) const;
  void UpdateHover(int x, int y);

  static LRESULT CALLBACK WindowProc(HWND hwnd, UINT message, WPARAM wparam,
                                     LPARAM lparam) noexcept;
  LRESULT HandleMessage(UINT message, WPARAM wparam, LPARAM lparam) noexcept;

  HWND hwnd_ = nullptr;
  DockCallbacks callbacks_;
  DockState state_;
  bool visible_ = false;
  ULONG_PTR gdiplus_token_ = 0;

  HoverTarget hover_ = HoverTarget::kNone;
  double hover_progress_ = 0.0;
  bool dragging_ = false;
  bool tracking_mouse_ = false;
  bool moving_ = false;
  bool has_custom_pos_ = false;
  int pos_x_ = 0;
  int pos_y_ = 0;
  POINT move_start_cursor_{};
  POINT move_origin_{};
};

#endif  // RUNNER_TRAY_AND_DOCK_H_
