<p align="center">
  <img src="docs/icon.png" width="128" alt="WUX Pro">
</p>

# WUX Pro

Windows + Hyprland UX cho macOS, trong 1 app (`Swift`, ~20 MB RAM, không cần driver).

| Dropdown | Spaces & Snap |
|---|---|
| ![Dropdown](docs/preview-dropdown.png) | ![Spaces](docs/preview-spaces.png) |

## Tính năng

- **Keymap** *(thay Karabiner)*: `Ctrl+phím` → `Cmd+phím`, Home/End, `Alt+F4`, `Win+E/D/L`, `Win+Shift+S` chụp vùng vào clipboard. Terminal giữ `Ctrl+C`.
- **Alt+Tab** *(thay AltTab)*: overlay kính mờ, có thumbnail.
- **Spaces**: `Win+1…9` nhảy tới Space, `Win+Tab` xoay vòng, `Win+←/→` chuyển, `Win+↑` Mission Control.
- **Snap** *(thay Easy Move+Resize)*: `Win+kéo` di chuyển / resize, `Win+Alt+←/→/Return/C`.
- **Chuột** *(thay LinearMouse)*: tắt gia tốc, chỉnh tốc độ cuộn, cuộn mượt, lọc tick ngược, nút hông Back/Forward.
- **Clipboard** `Win+V`: lịch sử văn bản và ảnh, ghim, bỏ qua mật khẩu.
- **Dropdown Terminal** `Win+Shift+Enter`: app tuỳ chọn thả từ đỉnh màn hình, nhớ kích thước, không nhảy Space (bật *All Desktops* trong Settings → Dropdown).

## Cài đặt

Cần macOS 14+ và Swift toolchain.

```bash
make verify     # build + self-test
make install    # cài vào /Applications
open -a /Applications/WuxPro.app
```

Cấu hình: `~/.config/wux-pro/config.json` hoặc cửa sổ Settings trên menu bar.

CLI chẩn đoán: `WuxPro --status`, `--space-goto N`, `--dropdown-toggle`, `--all-desktops <bundle-id>`, `--self-test`.
