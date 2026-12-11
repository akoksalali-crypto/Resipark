#include "flutter_window.h"

#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>

#include <optional>
#include <string>

#include "flutter/generated_plugin_registrant.h"

FlutterWindow::FlutterWindow(const flutter::DartProject& project,
                             bool start_fullscreen)
    : project_(project), start_fullscreen_(start_fullscreen) {}

FlutterWindow::~FlutterWindow() {}

void FlutterWindow::SetFullscreen(bool fullscreen) {
  HWND hwnd = GetHandle();
  if (!hwnd || is_fullscreen_ == fullscreen) {
    return;
  }
  if (fullscreen) {
    saved_style_ = static_cast<DWORD>(::GetWindowLongW(hwnd, GWL_STYLE));
    saved_placement_.length = sizeof(WINDOWPLACEMENT);
    ::GetWindowPlacement(hwnd, &saved_placement_);

    MONITORINFO mi{sizeof(MONITORINFO)};
    if (::GetMonitorInfoW(
            ::MonitorFromWindow(hwnd, MONITOR_DEFAULTTOPRIMARY), &mi)) {
      ::SetWindowLongW(hwnd, GWL_STYLE, saved_style_ & ~WS_OVERLAPPEDWINDOW);
      ::SetWindowPos(hwnd, HWND_TOP, mi.rcMonitor.left, mi.rcMonitor.top,
                     mi.rcMonitor.right - mi.rcMonitor.left,
                     mi.rcMonitor.bottom - mi.rcMonitor.top,
                     SWP_NOOWNERZORDER | SWP_FRAMECHANGED | SWP_SHOWWINDOW);
      is_fullscreen_ = true;
    }
  } else {
    ::SetWindowLongW(
        hwnd, GWL_STYLE,
        saved_style_ ? saved_style_ : WS_OVERLAPPEDWINDOW);
    ::SetWindowPlacement(hwnd, &saved_placement_);
    ::SetWindowPos(hwnd, nullptr, 0, 0, 0, 0,
                   SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER |
                       SWP_NOOWNERZORDER | SWP_FRAMECHANGED | SWP_SHOWWINDOW);
    is_fullscreen_ = false;
  }
}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  RECT frame = GetClientArea();

  // The size here must match the window dimensions to avoid unnecessary surface
  // creation / destruction in the startup path.
  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      frame.right - frame.left, frame.bottom - frame.top, project_);
  // Ensure that basic setup of the controller was successful.
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    return false;
  }
  RegisterPlugins(flutter_controller_->engine());

  window_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(), "smartpark/window",
          &flutter::StandardMethodCodec::GetInstance());
  window_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) {
        const std::string& method = call.method_name();
        if (method == "setFullscreen") {
          bool fs = false;
          if (const auto* val = std::get_if<bool>(call.arguments())) {
            fs = *val;
          }
          SetFullscreen(fs);
          result->Success(flutter::EncodableValue(is_fullscreen_));
        } else if (method == "toggleFullscreen") {
          SetFullscreen(!is_fullscreen_);
          result->Success(flutter::EncodableValue(is_fullscreen_));
        } else if (method == "isFullscreen") {
          result->Success(flutter::EncodableValue(is_fullscreen_));
        } else if (method == "minimizeWindow") {
          if (HWND hwnd = GetHandle()) {
            was_fullscreen_before_minimize_ = is_fullscreen_;
            if (is_fullscreen_) {
              SetFullscreen(false);
            }
            ::ShowWindow(hwnd, SW_MINIMIZE);
          }
          result->Success(flutter::EncodableValue(true));
        } else if (method == "restoreWindow") {
          if (HWND hwnd = GetHandle()) {
            ::ShowWindow(hwnd, SW_RESTORE);
            ::SetForegroundWindow(hwnd);
            if (was_fullscreen_before_minimize_) {
              was_fullscreen_before_minimize_ = false;
              SetFullscreen(true);
            }
          }
          result->Success(flutter::EncodableValue(true));
        } else if (method == "closeWindow") {
          if (HWND hwnd = GetHandle()) {
            ::PostMessageW(hwnd, WM_CLOSE, 0, 0);
          }
          result->Success(flutter::EncodableValue(true));
        } else {
          result->NotImplemented();
        }
      });

  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  if (start_fullscreen_) {
    SetFullscreen(true);
  }

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    this->Show();
    if (!start_fullscreen_) {
      if (HWND hwnd = GetHandle()) {
        ::ShowWindow(hwnd, SW_SHOWMAXIMIZED);
      }
    }
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::OnDestroy() {
  window_channel_.reset();
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  if ((message == WM_KEYDOWN || message == WM_SYSKEYDOWN) &&
      wparam == VK_F11 && (lparam & (1LL << 30)) == 0) {
    SetFullscreen(!is_fullscreen_);
    return 0;
  }

  // Give Flutter, including plugins, an opportunity to handle window messages.
  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    if (result) {
      return *result;
    }
  }

  switch (message) {
    case WM_FONTCHANGE:
      flutter_controller_->engine()->ReloadSystemFonts();
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
