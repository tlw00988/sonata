#include "tray_and_dock.h"

#include <algorithm>
using std::max;
using std::min;

#include <gdiplus.h>
#include <shellapi.h>
#include <cmath>
#include <cstdio>

#include "resource.h"

namespace {

constexpr UINT kTrayIconId = 1;
constexpr UINT kCmdToggleWindow = 41001;
constexpr UINT kCmdPlayPause = 41002;
constexpr UINT kCmdPrevious = 41003;
constexpr UINT kCmdNext = 41004;
constexpr UINT kCmdToggleDock = 41005;
constexpr UINT kCmdQuit = 41006;

constexpr wchar_t kDockWindowClass[] = L"SONATA_FLOATING_DOCK";

constexpr int kPadX = 12;
constexpr int kPadY = 10;
constexpr int kPillWidth = 420;
constexpr int kPillHeight = 52;
constexpr int kWinWidth = kPillWidth + kPadX * 2;
constexpr int kWinHeight = kPillHeight + kPadY * 2;
constexpr float kPillRadius = 26.0f;
constexpr int kBottomMargin = 18;

constexpr float kControlsRightPad = 14.0f;
constexpr float kBtnSize = 30.0f;
constexpr float kBtnGap = 4.0f;
constexpr int kGripWidth = 26;

std::wstring FormatMs(int64_t ms) {
  if (ms < 0) ms = 0;
  int64_t total_sec = ms / 1000;
  int64_t min = total_sec / 60;
  int64_t sec = total_sec % 60;
  wchar_t buf[32];
  swprintf_s(buf, L"%lld:%02lld", min, sec);
  return std::wstring(buf);
}

void AddRoundedRect(Gdiplus::GraphicsPath* path, float x, float y, float w,
                    float h, float r) {
  const float d = r * 2.0f;
  path->Reset();
  path->AddArc(x, y, d, d, 180.0f, 90.0f);
  path->AddArc(x + w - d, y, d, d, 270.0f, 90.0f);
  path->AddArc(x + w - d, y + h - d, d, d, 0.0f, 90.0f);
  path->AddArc(x, y + h - d, d, d, 90.0f, 90.0f);
  path->CloseFigure();
}

void CopyTipText(wchar_t* dest, size_t dest_count, const std::wstring& src) {
  if (dest_count == 0) return;
  wcsncpy_s(dest, dest_count, src.c_str(), _TRUNCATE);
}

void DrawButtonIcon(Gdiplus::Graphics& g, float cx, float cy, int kind,
                    const Gdiplus::Color& color) {
  Gdiplus::SolidBrush brush(color);
  Gdiplus::Pen pen(color, 1.8f);
  pen.SetStartCap(Gdiplus::LineCapRound);
  pen.SetEndCap(Gdiplus::LineCapRound);

  if (kind == 0) {
    // Previous
    g.DrawLine(&pen, cx - 5.0f, cy - 5.0f, cx - 5.0f, cy + 5.0f);
    Gdiplus::PointF pts[3] = {
        {cx - 2.5f, cy},
        {cx + 5.0f, cy - 5.0f},
        {cx + 5.0f, cy + 5.0f},
    };
    g.FillPolygon(&brush, pts, 3);
  } else if (kind == 1) {
    // Play
    Gdiplus::PointF pts[3] = {
        {cx - 4.0f, cy - 5.5f},
        {cx + 5.5f, cy},
        {cx - 4.0f, cy + 5.5f},
    };
    g.FillPolygon(&brush, pts, 3);
  } else if (kind == 2) {
    // Pause
    g.FillRectangle(&brush, cx - 4.5f, cy - 5.5f, 3.0f, 11.0f);
    g.FillRectangle(&brush, cx + 1.5f, cy - 5.5f, 3.0f, 11.0f);
  } else {
    // Next
    Gdiplus::PointF pts[3] = {
        {cx + 2.5f, cy},
        {cx - 5.0f, cy - 5.0f},
        {cx - 5.0f, cy + 5.0f},
    };
    g.FillPolygon(&brush, pts, 3);
    g.DrawLine(&pen, cx + 5.0f, cy - 5.0f, cx + 5.0f, cy + 5.0f);
  }
}

}  // namespace

// --- WindowsTrayIcon ---

WindowsTrayIcon::WindowsTrayIcon(HWND owner_hwnd, TrayCallbacks callbacks)
    : owner_hwnd_(owner_hwnd), callbacks_(std::move(callbacks)) {}

WindowsTrayIcon::~WindowsTrayIcon() { Destroy(); }

bool WindowsTrayIcon::Create() {
  if (created_ || owner_hwnd_ == nullptr) return created_;

  NOTIFYICONDATAW nid{};
  nid.cbSize = sizeof(nid);
  nid.hWnd = owner_hwnd_;
  nid.uID = kTrayIconId;
  nid.uFlags = NIF_MESSAGE | NIF_ICON | NIF_TIP;
  nid.uCallbackMessage = kTrayCallbackMessage;
  nid.hIcon = LoadIconW(GetModuleHandleW(nullptr), MAKEINTRESOURCEW(IDI_APP_ICON));
  CopyTipText(nid.szTip, sizeof(nid.szTip) / sizeof(wchar_t), title_);

  created_ = Shell_NotifyIconW(NIM_ADD, &nid) == TRUE;
  return created_;
}

void WindowsTrayIcon::Destroy() {
  if (!created_) return;
  NOTIFYICONDATAW nid{};
  nid.cbSize = sizeof(nid);
  nid.hWnd = owner_hwnd_;
  nid.uID = kTrayIconId;
  Shell_NotifyIconW(NIM_DELETE, &nid);
  created_ = false;
  hide_on_close_ = false;
}

void WindowsTrayIcon::SetTitle(const std::wstring& title) {
  title_ = title.empty() ? L"Sonata" : title;
  if (!created_) return;

  NOTIFYICONDATAW nid{};
  nid.cbSize = sizeof(nid);
  nid.hWnd = owner_hwnd_;
  nid.uID = kTrayIconId;
  nid.uFlags = NIF_TIP;
  CopyTipText(nid.szTip, sizeof(nid.szTip) / sizeof(wchar_t), title_);
  Shell_NotifyIconW(NIM_MODIFY, &nid);
}

void WindowsTrayIcon::SetPlaying(bool playing) { playing_ = playing; }

bool WindowsTrayIcon::HandleTrayMessage(LPARAM lparam) {
  const UINT evt = LOWORD(lparam);
  if (evt == WM_LBUTTONUP) {
    if (callbacks_.on_toggle_window) callbacks_.on_toggle_window();
    return true;
  }
  if (evt == WM_RBUTTONUP || evt == WM_CONTEXTMENU) {
    ShowContextMenu();
    return true;
  }
  return false;
}

bool WindowsTrayIcon::HandleCommand(UINT command_id) {
  switch (command_id) {
    case kCmdToggleWindow:
      if (callbacks_.on_toggle_window) callbacks_.on_toggle_window();
      return true;
    case kCmdPlayPause:
      if (callbacks_.on_play_pause) callbacks_.on_play_pause();
      return true;
    case kCmdPrevious:
      if (callbacks_.on_previous) callbacks_.on_previous();
      return true;
    case kCmdNext:
      if (callbacks_.on_next) callbacks_.on_next();
      return true;
    case kCmdToggleDock:
      if (callbacks_.on_toggle_dock) callbacks_.on_toggle_dock();
      return true;
    case kCmdQuit:
      if (callbacks_.on_quit) callbacks_.on_quit();
      return true;
    default:
      return false;
  }
}

void WindowsTrayIcon::ShowContextMenu() {
  HMENU menu = CreatePopupMenu();
  if (!menu) return;

  const bool zh = has_ui_locale_ ? is_zh_ : (PRIMARYLANGID(GetUserDefaultUILanguage()) == LANG_CHINESE);
  AppendMenuW(menu, MF_STRING, kCmdToggleWindow,
              zh ? L"显示 / 隐藏 Sonata" : L"Show / Hide Sonata");
  AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
  AppendMenuW(menu, MF_STRING, kCmdPlayPause,
              zh ? (playing_ ? L"暂停" : L"播放")
                 : (playing_ ? L"Pause" : L"Play"));
  AppendMenuW(menu, MF_STRING, kCmdPrevious, zh ? L"上一首" : L"Previous");
  AppendMenuW(menu, MF_STRING, kCmdNext, zh ? L"下一首" : L"Next");
  AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
  AppendMenuW(menu, MF_STRING, kCmdToggleDock,
              zh ? L"切换悬浮栏" : L"Toggle Floating Dock");
  AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
  AppendMenuW(menu, MF_STRING, kCmdQuit, zh ? L"退出" : L"Quit");

  POINT pt{};
  GetCursorPos(&pt);
  SetForegroundWindow(owner_hwnd_);
  TrackPopupMenu(menu, TPM_RIGHTBUTTON | TPM_BOTTOMALIGN | TPM_LEFTALIGN, pt.x,
                 pt.y, 0, owner_hwnd_, nullptr);
  PostMessageW(owner_hwnd_, WM_NULL, 0, 0);
  DestroyMenu(menu);
}

// --- WindowsFloatingDock ---

WindowsFloatingDock::WindowsFloatingDock(DockCallbacks callbacks)
    : callbacks_(std::move(callbacks)) {
  Gdiplus::GdiplusStartupInput input;
  Gdiplus::GdiplusStartup(&gdiplus_token_, &input, nullptr);
}

WindowsFloatingDock::~WindowsFloatingDock() {
  if (hwnd_) {
    DestroyWindow(hwnd_);
    hwnd_ = nullptr;
  }
  if (gdiplus_token_ != 0) {
    Gdiplus::GdiplusShutdown(gdiplus_token_);
    gdiplus_token_ = 0;
  }
}

bool WindowsFloatingDock::EnsureWindow() {
  if (hwnd_) return true;

  HINSTANCE hinst = GetModuleHandleW(nullptr);
  WNDCLASSEXW wc{};
  wc.cbSize = sizeof(wc);
  wc.lpfnWndProc = &WindowsFloatingDock::WindowProc;
  wc.hInstance = hinst;
  wc.hCursor = LoadCursorW(nullptr, IDC_ARROW);
  wc.lpszClassName = kDockWindowClass;
  RegisterClassExW(&wc);

  hwnd_ = CreateWindowExW(
      WS_EX_LAYERED | WS_EX_TOPMOST | WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE,
      kDockWindowClass, L"Sonata Mini Dock", WS_POPUP, 0, 0, kWinWidth,
      kWinHeight, nullptr, nullptr, hinst, this);
  if (!hwnd_) return false;

  PositionBottomCenter();
  return true;
}

void WindowsFloatingDock::PositionBottomCenter() {
  if (!hwnd_) return;
  if (has_custom_pos_) {
    SetWindowPos(hwnd_, HWND_TOPMOST, pos_x_, pos_y_, kWinWidth, kWinHeight,
                 SWP_NOACTIVATE);
    return;
  }
  RECT work{};
  SystemParametersInfoW(SPI_GETWORKAREA, 0, &work, 0);
  const int x = work.left + ((work.right - work.left) - kWinWidth) / 2;
  const int y = work.bottom - kWinHeight - kBottomMargin;
  SetWindowPos(hwnd_, HWND_TOPMOST, x, y, kWinWidth, kWinHeight,
               SWP_NOACTIVATE);
}

void WindowsFloatingDock::Show() {
  if (!EnsureWindow()) return;
  visible_ = true;
  PositionBottomCenter();
  Render();
  ShowWindow(hwnd_, SW_SHOWNOACTIVATE);
}

void WindowsFloatingDock::Hide() {
  visible_ = false;
  dragging_ = false;
  if (hwnd_) {
    ShowWindow(hwnd_, SW_HIDE);
  }
}

bool WindowsFloatingDock::Toggle() {
  if (visible_) {
    Hide();
  } else {
    Show();
  }
  return visible_;
}

void WindowsFloatingDock::UpdateState(const DockState& state) {
  state_ = state;
  if (visible_) {
    Render();
  }
}

WindowsFloatingDock::HoverTarget WindowsFloatingDock::HitTest(
    int x, int y, double* out_progress) const {
  if (x < kPadX || x > kPadX + kPillWidth || y < kPadY ||
      y > kPadY + kPillHeight) {
    return HoverTarget::kNone;
  }

  const float controls_right = kPadX + kPillWidth - kControlsRightPad;
  const float btn_cy = kPadY + kPillHeight / 2.0f;
  const float btn_top = btn_cy - kBtnSize / 2.0f;
  const float btn_bot = btn_cy + kBtnSize / 2.0f;

  const float next_left = controls_right - kBtnSize;
  const float play_left = next_left - kBtnGap - kBtnSize;
  const float prev_left = play_left - kBtnGap - kBtnSize;

  if (y >= btn_top && y <= btn_bot) {
    if (x >= next_left && x <= next_left + kBtnSize) return HoverTarget::kNext;
    if (x >= play_left && x <= play_left + kBtnSize) {
      return HoverTarget::kPlayPause;
    }
    if (x >= prev_left && x <= prev_left + kBtnSize) return HoverTarget::kPrev;
  }

  if (x >= kPadX && x <= kPadX + kGripWidth) {
    return HoverTarget::kGrip;
  }

  if (out_progress) {
    *out_progress =
        std::clamp(static_cast<double>(x - kPadX) / kPillWidth, 0.0, 1.0);
  }
  return HoverTarget::kTrack;
}

void WindowsFloatingDock::UpdateHover(int x, int y) {
  double p = 0.0;
  HoverTarget next = HitTest(x, y, &p);
  if (dragging_) {
    hover_progress_ =
        std::clamp(static_cast<double>(x - kPadX) / kPillWidth, 0.0, 1.0);
    hover_ = HoverTarget::kTrack;
    Render();
    return;
  }
  if (next != hover_ ||
      (next == HoverTarget::kTrack && std::fabs(p - hover_progress_) > 0.002)) {
    hover_ = next;
    hover_progress_ = p;
    Render();
  }
}

void WindowsFloatingDock::Render() {
  if (!hwnd_) return;

  HDC screen_dc = GetDC(nullptr);
  HDC mem_dc = CreateCompatibleDC(screen_dc);

  BITMAPINFO bmi{};
  bmi.bmiHeader.biSize = sizeof(BITMAPINFOHEADER);
  bmi.bmiHeader.biWidth = kWinWidth;
  bmi.bmiHeader.biHeight = -kWinHeight;  // top-down
  bmi.bmiHeader.biPlanes = 1;
  bmi.bmiHeader.biBitCount = 32;
  bmi.bmiHeader.biCompression = BI_RGB;

  void* bits = nullptr;
  HBITMAP dib = CreateDIBSection(mem_dc, &bmi, DIB_RGB_COLORS, &bits, nullptr,
                                 0);
  HGDIOBJ old_bmp = SelectObject(mem_dc, dib);

  {
    Gdiplus::Graphics g(mem_dc);
    g.SetSmoothingMode(Gdiplus::SmoothingModeAntiAlias);
    g.SetTextRenderingHint(Gdiplus::TextRenderingHintAntiAliasGridFit);
    g.Clear(Gdiplus::Color(0, 0, 0, 0));

    const BYTE ar = GetRValue(state_.accent);
    const BYTE ag = GetGValue(state_.accent);
    const BYTE ab = GetBValue(state_.accent);

    // Outer shadow.
    Gdiplus::GraphicsPath shadow_path;
    AddRoundedRect(&shadow_path, static_cast<float>(kPadX),
                   static_cast<float>(kPadY + 2), static_cast<float>(kPillWidth),
                   static_cast<float>(kPillHeight), kPillRadius);
    Gdiplus::SolidBrush shadow_brush(Gdiplus::Color(86, 0, 0, 0));
    g.FillPath(&shadow_brush, &shadow_path);

    // Base translucent pill tinted by accent color in dark or light mode.
    Gdiplus::GraphicsPath pill_path;
    AddRoundedRect(&pill_path, static_cast<float>(kPadX),
                   static_cast<float>(kPadY), static_cast<float>(kPillWidth),
                   static_cast<float>(kPillHeight), kPillRadius);
    const BYTE base_r = static_cast<BYTE>(std::min(
        255, static_cast<int>(state_.is_dark ? (20 + ar * 0.06)
                                             : (240 + ar * 0.04))));
    const BYTE base_g = static_cast<BYTE>(std::min(
        255, static_cast<int>(state_.is_dark ? (20 + ag * 0.06)
                                             : (240 + ag * 0.04))));
    const BYTE base_b = static_cast<BYTE>(std::min(
        255, static_cast<int>(state_.is_dark ? (26 + ab * 0.08)
                                             : (243 + ab * 0.04))));
    Gdiplus::SolidBrush base_brush(
        Gdiplus::Color(state_.is_dark ? 230 : 240, base_r, base_g, base_b));
    g.FillPath(&base_brush, &pill_path);

    // Fused progress fill clipped to pill shape.
    const double active_progress =
        dragging_ ? hover_progress_ : state_.progress;
    const double clamped = std::clamp(active_progress, 0.0, 1.0);
    if (clamped > 0.001) {
      g.SetClip(&pill_path);
      const float fill_w = static_cast<float>(kPillWidth * clamped);
      Gdiplus::SolidBrush fill_brush(Gdiplus::Color(88, ar, ag, ab));
      g.FillRectangle(&fill_brush, static_cast<float>(kPadX),
                      static_cast<float>(kPadY), fill_w,
                      static_cast<float>(kPillHeight));

      Gdiplus::SolidBrush edge_brush(Gdiplus::Color(192, ar, ag, ab));
      g.FillRectangle(&edge_brush, static_cast<float>(kPadX) + fill_w - 1.5f,
                      static_cast<float>(kPadY), 2.0f,
                      static_cast<float>(kPillHeight));
      g.ResetClip();
    }

    // Subtle border.
    Gdiplus::Pen border_pen(state_.is_dark ? Gdiplus::Color(50, 255, 255, 255) : Gdiplus::Color(32, 0, 0, 0), 1.0f);
    g.DrawPath(&border_pen, &pill_path);

    // Control buttons on the right.
    const float controls_right = kPadX + kPillWidth - kControlsRightPad;
    const float btn_cy = kPadY + kPillHeight / 2.0f;
    const float next_cx = controls_right - kBtnSize / 2.0f;
    const float play_cx = next_cx - kBtnGap - kBtnSize;
    const float prev_cx = play_cx - kBtnGap - kBtnSize;

    auto draw_btn_bg = [&](float cx, HoverTarget target) {
      if (hover_ != target) return;
      Gdiplus::SolidBrush hb(state_.is_dark ? Gdiplus::Color(38, 255, 255, 255) : Gdiplus::Color(22, 0, 0, 0));
      g.FillEllipse(&hb, cx - kBtnSize / 2.0f, btn_cy - kBtnSize / 2.0f,
                    kBtnSize, kBtnSize);
    };

    draw_btn_bg(prev_cx, HoverTarget::kPrev);
    draw_btn_bg(play_cx, HoverTarget::kPlayPause);
    draw_btn_bg(next_cx, HoverTarget::kNext);

    const Gdiplus::Color icon_color = state_.is_dark ? Gdiplus::Color(240, 255, 255, 255) : Gdiplus::Color(228, 28, 30, 42);
    DrawButtonIcon(g, prev_cx, btn_cy, 0, icon_color);
    DrawButtonIcon(g, play_cx, btn_cy, state_.playing ? 2 : 1, icon_color);
    DrawButtonIcon(g, next_cx, btn_cy, 3, icon_color);

    // Left-side 6-dot drag grip handle.
    {
      const float gcx = static_cast<float>(kPadX + 12);
      const float gcy = static_cast<float>(kPadY) + kPillHeight / 2.0f;
      const BYTE alpha =
          (hover_ == HoverTarget::kGrip || moving_) ? 210 : 92;
      Gdiplus::SolidBrush grip_brush(
          state_.is_dark ? Gdiplus::Color(alpha, 255, 255, 255)
                         : Gdiplus::Color(alpha, 28, 30, 42));
      for (int col = 0; col < 2; ++col) {
        for (int row = -1; row <= 1; ++row) {
          g.FillEllipse(&grip_brush, gcx + col * 5.0f - 1.3f,
                        gcy + row * 5.0f - 1.3f, 2.6f, 2.6f);
        }
      }
    }

    // Track title / active lyric line (or seek timestamp while scrubbing).
    const float text_left = static_cast<float>(kPadX + kGripWidth + 8);
    const float text_right = prev_cx - kBtnSize / 2.0f - 8.0f;
    Gdiplus::RectF text_rect(text_left, static_cast<float>(kPadY),
                             std::max(10.0f, text_right - text_left),
                             static_cast<float>(kPillHeight));

    std::wstring display_text;
    if ((dragging_ || hover_ == HoverTarget::kTrack) &&
        state_.duration_ms > 0) {
      const int64_t preview_ms =
          static_cast<int64_t>(state_.duration_ms * hover_progress_);
      display_text = FormatMs(preview_ms) + L" / " + FormatMs(state_.duration_ms);
    } else if (!state_.lyric.empty()) {
      display_text = state_.lyric;
    } else if (!state_.artist.empty()) {
      display_text = state_.title + L" · " + state_.artist;
    } else {
      display_text = state_.title.empty() ? L"Sonata" : state_.title;
    }

    Gdiplus::FontFamily font_family(L"Segoe UI");
    Gdiplus::Font font(&font_family, 13.0f, Gdiplus::FontStyleRegular,
                       Gdiplus::UnitPixel);
    Gdiplus::StringFormat fmt;
    fmt.SetAlignment(Gdiplus::StringAlignmentNear);
    fmt.SetLineAlignment(Gdiplus::StringAlignmentCenter);
    fmt.SetTrimming(Gdiplus::StringTrimmingEllipsisCharacter);
    fmt.SetFormatFlags(Gdiplus::StringFormatFlagsNoWrap);

    Gdiplus::SolidBrush text_brush(state_.is_dark ? Gdiplus::Color(242, 255, 255, 255) : Gdiplus::Color(240, 24, 26, 36));
    g.DrawString(display_text.c_str(), -1, &font, text_rect, &fmt, &text_brush);
  }

  POINT src_pt{0, 0};
  SIZE win_size{kWinWidth, kWinHeight};
  BLENDFUNCTION blend{};
  blend.BlendOp = AC_SRC_OVER;
  blend.SourceConstantAlpha = 255;
  blend.AlphaFormat = AC_SRC_ALPHA;
  UpdateLayeredWindow(hwnd_, screen_dc, nullptr, &win_size, mem_dc, &src_pt, 0,
                      &blend, ULW_ALPHA);

  SelectObject(mem_dc, old_bmp);
  DeleteObject(dib);
  DeleteDC(mem_dc);
  ReleaseDC(nullptr, screen_dc);
}

LRESULT CALLBACK WindowsFloatingDock::WindowProc(HWND hwnd, UINT message,
                                                 WPARAM wparam,
                                                 LPARAM lparam) noexcept {
  WindowsFloatingDock* self = nullptr;
  if (message == WM_NCCREATE) {
    auto* cs = reinterpret_cast<CREATESTRUCTW*>(lparam);
    self = reinterpret_cast<WindowsFloatingDock*>(cs->lpCreateParams);
    SetWindowLongPtrW(hwnd, GWLP_USERDATA, reinterpret_cast<LONG_PTR>(self));
    self->hwnd_ = hwnd;
  } else {
    self = reinterpret_cast<WindowsFloatingDock*>(
        GetWindowLongPtrW(hwnd, GWLP_USERDATA));
  }
  if (self) {
    return self->HandleMessage(message, wparam, lparam);
  }
  return DefWindowProcW(hwnd, message, wparam, lparam);
}

LRESULT WindowsFloatingDock::HandleMessage(UINT message, WPARAM wparam,
                                           LPARAM lparam) noexcept {
  switch (message) {
    case WM_MOUSEMOVE: {
      if (moving_) {
        POINT cur{};
        GetCursorPos(&cur);
        pos_x_ = move_origin_.x + (cur.x - move_start_cursor_.x);
        pos_y_ = move_origin_.y + (cur.y - move_start_cursor_.y);
        has_custom_pos_ = true;
        SetWindowPos(hwnd_, HWND_TOPMOST, pos_x_, pos_y_, 0, 0,
                     SWP_NOSIZE | SWP_NOACTIVATE);
        return 0;
      }
      if (!tracking_mouse_) {
        TRACKMOUSEEVENT tme{};
        tme.cbSize = sizeof(tme);
        tme.dwFlags = TME_LEAVE;
        tme.hwndTrack = hwnd_;
        TrackMouseEvent(&tme);
        tracking_mouse_ = true;
      }
      UpdateHover(static_cast<short>(LOWORD(lparam)),
                  static_cast<short>(HIWORD(lparam)));
      return 0;
    }
    case WM_MOUSELEAVE: {
      tracking_mouse_ = false;
      if (!dragging_ && !moving_) {
        hover_ = HoverTarget::kNone;
        Render();
      }
      return 0;
    }
    case WM_LBUTTONDOWN: {
      const int x = static_cast<short>(LOWORD(lparam));
      const int y = static_cast<short>(HIWORD(lparam));
      double p = 0.0;
      const HoverTarget target = HitTest(x, y, &p);
      if (target == HoverTarget::kGrip) {
        moving_ = true;
        GetCursorPos(&move_start_cursor_);
        RECT rc{};
        GetWindowRect(hwnd_, &rc);
        move_origin_.x = rc.left;
        move_origin_.y = rc.top;
        SetCapture(hwnd_);
        Render();
      } else if (target == HoverTarget::kPrev) {
        if (callbacks_.on_previous) callbacks_.on_previous();
      } else if (target == HoverTarget::kPlayPause) {
        if (callbacks_.on_play_pause) callbacks_.on_play_pause();
      } else if (target == HoverTarget::kNext) {
        if (callbacks_.on_next) callbacks_.on_next();
      } else if (target == HoverTarget::kTrack) {
        dragging_ = true;
        hover_progress_ = p;
        SetCapture(hwnd_);
        Render();
      }
      return 0;
    }
    case WM_LBUTTONUP: {
      if (moving_) {
        moving_ = false;
        ReleaseCapture();
        Render();
        return 0;
      }
      if (dragging_) {
        dragging_ = false;
        ReleaseCapture();
        if (callbacks_.on_seek) callbacks_.on_seek(hover_progress_);
        Render();
      }
      return 0;
    }
    default:
      return DefWindowProcW(hwnd_, message, wparam, lparam);
  }
}
