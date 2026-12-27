# agent-ws trên macOS

Cùng bộ lệnh với `agent-ws` trên máy Linux: agent mở app GUI và điều khiển nó trên một màn hình ảo 1920×1080, không lấy chuột, bàn phím hay focus của bạn. `agent-ws …` và `WuxPro --agent …` là một.

## Cài

```bash
make install     # cài WuxPro.app (tắt WuxPro đang chạy, kể cả app trong workspace)
make agent-ws    # đặt lệnh agent-ws vào /opt/homebrew/bin
```

Cần quyền **Accessibility** và **Screen & System Audio Recording** cho WUX Pro (System Settings → Privacy & Security).

## Lệnh

```bash
agent-ws task "đang làm gì"            # hiện trên tab của phiên này
agent-ws run --log app.log -- ./build/bin/pulse_craft   # in {"log":…,"pid":…}
agent-ws open /System/Applications/Calculator.app
agent-ws windows                       # [{"id","pid","app","title","w","h"}]; status cũng vậy
agent-ws shot out.png --window <id>    # toạ độ click = pixel của ảnh; --display chụp cả workspace
agent-ws click X Y [--double] [--right] --window <id>
agent-ws drag X Y X2 Y2 --window <id>
agent-ws scroll X Y DY --window <id>   # DY dương = cuộn xuống, tính theo nấc con lăn
agent-ws type "xin chào" --window <id>
agent-ws key cmd+s --window <id>       # cmd (hoặc super), ctrl, alt, shift
agent-ws notify "Cần bạn" "nội dung"   # thông báo macOS khi người dùng phải quyết định
agent-ws stop                          # tắt app của phiên này
```

`--window` chỉ được bỏ khi phiên có đúng một cửa sổ.

## Mỗi phiên một không gian riêng

Mỗi phiên Claude hoặc agy chỉ thấy, điều khiển, chụp và `stop` được app của mình; các phiên làm việc song song trên cùng màn ảo. Cửa sổ xem hiện **một phiên mỗi lúc**: bấm tab dưới đáy (hoặc `agent-ws show <key>`, dành cho người dùng) để đổi, phiên bị ẩn vẫn chạy. Nút khoá nằm cạnh các tab.

Cửa sổ của các phiên vẫn chồng nhau trên màn ảo: app tự ngừng vẽ khi bị che (một số app Chromium) có thể cho ảnh cũ.

Khác Linux: phím tắt của app Mac dùng `cmd`, không phải `ctrl`.

## Xem và giành quyền điều khiển

- **Xem**: menu bar → *View Agent Workspace*, hoặc `agent-ws view` (`--screen <tên màn hình>` để dành hẳn một màn hình).
- **Khoá**: nút *KHOÁ* trên bảng nhỏ góc dưới phải (hiện khi agent vừa thao tác) hoặc menu *Lock Agent Workspace*. Khi khoá, `run`, `open`, `stop` và lệnh điều khiển thoát mã **3**; chuỗi gõ/kéo đang chạy dừng giữa chừng.
- **Điều khiển**: khi đang khoá, bấm, kéo, cuộn, gõ ngay trong cửa sổ xem; thao tác được chuyển vào workspace.
- Qua SSH: `agent-ws _lock` / `_unlock` (dành cho người dùng, agent không được gọi).

## Giới hạn: macOS không bảo đảm được

- **Không phải sandbox.** App chạy bằng tài khoản của bạn, đọc ghi được mọi thứ bạn làm được. Agent có shell vẫn mở khoá hay gửi JSON vào socket được; khoá là quy ước, không phải rào bảo mật.
- **Focus có thể nháy.** macOS không cho cấm một app tự activate. WUX Pro trả focus về app của bạn ngay sau đó, nên phím bạn gõ trong khoảnh khắc ấy có thể rơi vào app của agent.
- **Cửa sổ có thể hiện thoáng trên màn hình thật** trước khi được dời sang màn hình ảo (quét mỗi 0,2 giây). Hộp thoại hệ thống (xin quyền, mật khẩu, Keychain) luôn hiện trên màn hình của bạn và không điều khiển được.
- **Con trỏ và clipboard là chung.** Lệnh chuột không di con trỏ của bạn, nhưng app tự warp con trỏ hoặc đọc vị trí con trỏ thật sẽ sai. `cmd+c` / `cmd+v` trong workspace dùng chung clipboard với bạn. Kéo-thả giữa hai app có thể không chạy.
- **Sự kiện gửi thẳng vào tiến trình** (`SkyLight`), không qua phần cứng: app đọc HID, game, hay menu bar hệ thống có thể bỏ qua. Cú bấm đầu tiên sau khi app mới mở có thể chỉ làm cửa sổ active: `shot` để kiểm tra.
- **Màn hình Mac đang khoá**: gõ và bấm vẫn tới app, nhưng không chụp được cửa sổ (ảnh toàn workspace ra đen) và cửa sổ mới chỉ được dời sang màn hình ảo sau khi mở khoá.
- **App chỉ chạy một bản** (đã mở sẵn ở màn hình của bạn) bị `open` từ chối. Trình duyệt Chromium được mở bằng profile riêng.
- Tiến trình tự tách session (daemon hoá) thoát khỏi workspace.
- **Màn hình ảo** dùng API riêng `CGVirtualDisplay`, bản macOS mới có thể làm hỏng. Nó nằm chéo góc với màn hình thật nên chuột không lạc sang. `stop` giữ nó lại, nó tự đóng sau 15 phút không có app. Nếu màn hình vật lý đang ngủ khi workspace đóng, macOS giữ màn hình ảo cũ online và có thể xê dịch thứ tự màn hình cho tới khi màn hình được đánh thức.
- Chưa có: bố cục bàn phím khác US cho `key` (mã phím theo vị trí US), bộ gõ tiếng Việt khi bạn tự gõ trong cửa sổ xem.

## Thử bản build mới mà không đụng bản đang dùng

`WUX_AGENT_DIR=/tmp/x` cho socket, khoá và trạng thái riêng; `WUX_AGENT_APP=$PWD/dist/WuxPro.app` để `scripts/agent-ws` dùng bản vừa build.
