# Plan: App Registry và Build Manager cho agent

Trạng thái: đã duyệt. Xong B bước 1–2 (hàng đợi và quy tắc cho agent); B bước 3–4 và phần A chưa làm.

Hai phần độc lập: **A. App Registry** (đăng ký `*.app`, mở bằng Raycast) và **B. Build Manager** (nhiều worktree build mà không ăn hết máy).

# A. App Registry

## Vấn đề

Bản build nằm rải rác trong thư mục build (`pulse-craft/build/bin`, `gorex/build/darwin-arm64`, `hyprfm/build-macos/src`, các git worktree), Raycast không thấy hoặc không phân biệt được. Hiện có ba launcher viết tay trong `~/Applications` (`PulseCraft Dev/Pro/Standard.app`): mỗi cái là `Info.plist` + script `run` + icon.

## Mục tiêu

Agent build xong chạy một lệnh, vài giây sau gõ tên trong Raycast là mở đúng bản đó. Bản trong worktree có tên riêng, worktree bị xoá thì launcher cũng được dọn.

## Thiết kế

WUX Pro giữ danh sách và sinh launcher. Không chép bản build, không daemon mới.

- Danh sách: `~/.config/wux-pro/apps.json`.
- Launcher: `~/Applications/WuxPro/<Tên>.app`, cùng cấu trúc ba launcher viết tay. WUX Pro chỉ sửa hoặc xoá bundle có bundle id `dev.phuc.wux.launcher.*`.
- Target là **binary** (kèm `cwd`, `env`, `envFile`, `args`) hoặc **`.app`** (launcher gọi `open -n`).

Mỗi mục:

| Trường | Ý nghĩa |
| :-- | :-- |
| `id` | khoá ổn định `project/variant[/worktree]`; đăng ký lại cùng khoá thì cập nhật |
| `name` | tên hiện trong Raycast, vd `PulseCraft Dev · photo-editor` |
| `target` | đường dẫn tuyệt đối tới binary hoặc `.app` |
| `cwd`, `env`, `envFile`, `args` | tuỳ chọn |
| `icon` | `.icns` hoặc `.png`; target là `.app` thì mặc định lấy icon của nó |
| `source` | thư mục worktree, dùng để dọn |

CLI (thêm vào `Sources/WuxCore/App/CLI.swift`, logic ở `Sources/WuxCore/Modules/AppRegistry.swift`):

```bash
WuxPro --app-add --project pulse-craft --variant dev \
    --target build/bin/pulse_craft --env-file .env \
    --env DYLD_LIBRARY_PATH="$PWD/build/lib" --icon apps/desktop/resources/pulse.icns
WuxPro --app-add --project gorex --variant dev --target build/darwin-arm64/GoRex.app
WuxPro --app-list [--json]
WuxPro --app-remove <id>
WuxPro --app-prune        # gỡ mục có target hoặc source không còn
```

`--app-add` tự đổi đường dẫn tương đối thành tuyệt đối, tự nhận worktree bằng `git rev-parse --git-dir` / `--git-common-dir`, tự đặt `name` nếu không truyền `--name`, và in ra `id` cùng đường dẫn launcher.

## Các bước

1. **Thử Raycast (15 phút):** tạo một launcher trong `~/Applications/WuxPro/`, xác nhận Raycast thấy thư mục con, thấy ngay sau khi tạo và hết thấy sau khi xoá. Không được thì đặt phẳng trong `~/Applications`, hoặc thêm thư mục vào Raycast. Các bước sau phụ thuộc kết quả này.
2. `AppRegistry.swift`: đọc/ghi JSON (ghi atomic), sinh và xoá bundle, prune.
3. CLI bốn lệnh trên và thêm ca vào `SelfTest.swift` (dùng thư mục tạm, không đụng `~/Applications` thật).
4. Đăng ký lại ba launcher PulseCraft hiện có, rồi xoá bản viết tay.
5. **Cho agent biết:** thêm vào `personal/CLAUDE.md` quy tắc "build ra app chạy được thì `WuxPro --app-add`". Project nào cần thì gọi thẳng trong script build (bỏ qua nếu máy không có WUX Pro).
6. README + mục Apps trong Settings (xem, mở, gỡ). Mục này làm sau nếu CLI đã đủ dùng.

## Nghiệm thu

- Build `pulse-craft` ở checkout chính và một worktree: Raycast ra hai mục khác tên, mỗi mục mở đúng binary.
- Build lại: không sinh mục trùng.
- Xoá worktree rồi `--app-prune`: mục biến mất khỏi Raycast.
- `make verify` pass.

## Cần lưu ý

- Launcher chạy binary bằng `exec` nên quyền truy cập thư mục (TCC) và icon trên Dock có thể khác giữa các bản; kiểm tra ở bước 1.
- `env` được ghi thô vào script launcher: secret để trong `envFile`, không truyền qua `--env`.
- Mọi giá trị đưa vào script `run` phải được quote.

# B. Build Manager

## Vấn đề

Nhiều agent ở nhiều worktree build cùng lúc, mỗi bản tự lấy hết nhân CPU. Máy có 10 nhân, 16 GB RAM, còn khoảng 58 GB đĩa; riêng `pulse-craft/build` đã 3 GB, bản ở worktree 1,9 GB.

## Thiết kế: hai lớp

**Lớp 1 — hàng đợi (code, không AI).** Việc giới hạn tài nguyên phải chạy được cả khi không có session AI nào, nên nằm trong CLI:

```bash
WuxPro --build-run -- make dev     # chờ tới lượt, chạy, trả đúng exit code
WuxPro --build-status [--json]     # đang chạy, đang chờ, RAM, đĩa, dung lượng từng thư mục build
WuxPro --build-cancel <id>
```

- Mặc định **1 build nặng cùng lúc**, 8 job, chạy với `nice`. Đổi trong `config.json` (`build.slots`, `build.jobs`, `build.minFreeDiskGB`).
- Giới hạn job qua env `JOBS` (`scripts/build.sh` của pulse-craft) và `CMAKE_BUILD_PARALLEL_LEVEL`. Swift, Go cần cờ riêng, thêm khi dùng tới.
- Khoá bằng `flock(2)` trên file trong `~/.config/wux-pro/build/`: process chết thì khoá tự nhả, không cần daemon.
- Mỗi build ghi log và một dòng lịch sử (worktree, lệnh, thời gian, exit code).
- Đĩa trống dưới ngưỡng (20 GB) thì từ chối và liệt kê thư mục build lớn nhất.

**Lớp 2 — session AI quản lý ("steward").** WUX Pro mở một session Claude Code chạy nền:

```bash
claude --bg --name wux-build-steward "<prompt từ Resources/build-steward.md>"
```

- Mở từ menu bar hoặc `WuxPro --steward`; xem bằng `claude agents`. Chỉ giữ một session.
- Gọi khi cần, không lặp kiểm tra định kỳ để khỏi tốn token.
- Việc của steward: đọc log build lỗi và tóm tắt nguyên nhân, đề xuất thứ tự ưu tiên, đề xuất dọn thư mục build của worktree đã merge hoặc lâu không dùng, đề xuất chỉnh `slots`/`jobs` từ lịch sử.
- Được tự làm: xem trạng thái, đọc log, `--app-prune`. Phải hỏi bạn trước: huỷ build, xoá thư mục build, xoá worktree.

## Các bước

1. `BuildQueue.swift` và ba lệnh CLI; thêm ca vào `SelfTest.swift`.
2. Quy tắc trong `personal/CLAUDE.md`: mọi build nặng đi qua `WuxPro --build-run`. Agent vẫn có thể gọi thẳng `make`; nếu hay xảy ra thì thêm hook `PreToolUse` của Claude Code để chặn.
3. Đo `make dev` với 4, 6, 8, 10 job (thời gian, RAM đỉnh) rồi chốt mặc định.
4. Prompt steward, lệnh `--steward`, mục menu bar.

## Nghiệm thu

- Hai worktree cùng gọi `--build-run`: bản thứ hai chờ, rồi chạy sau khi bản đầu xong.
- Kill bản đang chạy: bản chờ chạy tiếp, không kẹt khoá.
- Tắt steward: hàng đợi vẫn hoạt động.

## Thứ tự làm

B bước 1–2 trước (chặn việc ăn hết máy), rồi A, rồi steward.
