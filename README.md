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
scripts/setup-signing.sh   # một lần: tạo chứng chỉ ký cố định, rồi chạy lệnh security add-trusted-cert nó in ra
make verify                # build + self-test
make install               # build + cài /Applications/WuxPro.app và mở lại
make core                  # chỉ build lại libWuxCore.dylib, thay vào app, ký lại, mở lại
```

`WuxPro` là vỏ nhỏ nạp `Contents/Frameworks/libWuxCore.dylib` (toàn bộ logic nằm ở `Sources/WuxCore`). App được ký bằng chứng chỉ cố định `WuxPro Local Signing` nên quyền Accessibility/Screen Recording không mất khi build lại; chưa có chứng chỉ thì ký ad-hoc và quyền reset mỗi lần build. Chạy `WuxPro --status` từ terminal sẽ báo quyền của terminal, muốn kiểm tra thật hãy chạy qua `open -n -W --stdout out.txt /Applications/WuxPro.app --args --status`.

Chuột: mỗi nấc cuộn đi một khoảng cố định (70 px × `mouse.scrollSpeed`), không dùng gia tốc của macOS; app terminal (`keymap.terminalBundleIDs`) nhận nấc cuộn nguyên bản. Tạo file `~/.config/wux-pro/scroll-trace.flag` để ghi `scroll-trace.log` khi cần chẩn đoán cuộn.

Cấu hình: `~/.config/wux-pro/config.json` hoặc cửa sổ Settings trên menu bar.

## Bubble monitor

Bong bóng nổi trên mọi Space: vòng CPU, số build đang chạy/chờ, cảnh báo đĩa. Kéo để đổi chỗ (nhớ vị trí), bấm để mở bảng CPU/RAM/đĩa, hàng đợi build (huỷ được), tiến trình tốn CPU và ô hỏi trợ lý. Tắt trong menu bar (*Floating Monitor Bubble*).

Trợ lý gọi `claude -p` (model `sonnet`, không có tool nào), mỗi câu hỏi gửi kèm số liệu máy, đường dẫn build và đuôi log của build lỗi gần nhất. Dùng từ terminal: `WuxPro --ask "..."`; `WuxPro --bubble-panel` mở/đóng bảng.

## Agent Workspace

Màn hình ảo 1920×1080 để agent chạy và điều khiển app mà không chiếm chuột, bàn phím hay focus của bạn.

```bash
WuxPro --agent run --log app.log -- ./build/bin/pulse_craft   # hoặc: --agent open App.app
WuxPro --agent view                                            # cửa sổ chỉ xem, mirror workspace lên màn hình của bạn
WuxPro --agent view --screen LF22T35                          # dành hẳn một màn hình để xem (được nhớ); --screen off để bỏ
WuxPro --agent windows
WuxPro --agent shot out.png --window <id>
WuxPro --agent click 231 141 --window <id>                    # drag, scroll, type, key cmd+s
WuxPro --agent stop                                           # tắt workspace và app trong đó
```

API là Unix socket `~/.config/wux-pro/agent.sock` (chỉ user hiện tại): mỗi kết nối gửi một dòng JSON như `{"cmd":"click","window":123,"x":231,"y":141}` và nhận một dòng trả lời. Server là tiến trình `--agent-serve` riêng, tự bật khi cần và tự đóng sau 15 phút không còn app. Dùng API riêng của macOS (`CGVirtualDisplay`, SkyLight) nên bản macOS mới có thể làm hỏng.

## Hàng đợi build

Nhiều agent ở nhiều worktree build qua đây để không tranh hết CPU và đĩa:

```bash
WuxPro --build-run -- make dev     # chờ tới lượt, chạy, trả đúng exit code
WuxPro --build-status [--json]     # đang chạy/chờ, RAM, đĩa, log, thư mục build
WuxPro --build-cancel <id>         # id (hoặc 4 ký tự cuối) lấy từ --build-status
```

Cấu hình trong `config.json`, khối `build`: `slots` (1 build cùng lúc), `jobs` (8, đặt qua `JOBS` và `CMAKE_BUILD_PARALLEL_LEVEL`), `minFreeDiskGB` (20, ít hơn thì từ chối với exit 75), `niceness` (10). Lệnh chạy không có stdin, stderr gộp vào stdout. Trạng thái và log ở `~/.config/wux-pro/build/`.

CLI chẩn đoán: `WuxPro --status`, `--space-goto N`, `--dropdown-toggle`, `--all-desktops <bundle-id>`, `--self-test`.
