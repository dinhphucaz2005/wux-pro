# Cluster Worker

Wux Pro giữ một `claude remote-control --name mac-mini-worker --spawn worktree` chạy chờ trong `~/StudioProjects/personal/pc-cluster/dispatch` (worktree riêng, không đụng checkout của bạn). Xem và mở phiên từ claude.ai/code hoặc app Claude; máy Linux mở phiên bằng `personal/.agents/cluster/mac-worker` qua SSH.

- Menu **Cluster Worker**: trạng thái, các phiên đang chạy, công tắc *Keep a Claude Session Waiting*, *Restart Now*, *Open Log*.
- Chết thì chạy lại sau 5, 10, 20 … tối đa 600 giây; chạy được hơn 5 phút thì tính lại từ đầu.
- `needs-consent`: cần bạn trả lời một lần trong Terminal: `cd ~/StudioProjects/personal/pc-cluster/dispatch && claude remote-control` rồi gõ `y`, Ctrl+C. Wux Pro thử lại sau tối đa 10 phút (hoặc *Restart Now*).
- Trạng thái: `WuxPro --cluster-status`, file `~/.config/wux-pro/cluster.json`, log `cluster.log`. Chạy không cần app: `WuxPro --cluster-supervise`.
- Cấu hình: khối `cluster` trong `config.json` (`enabled`, `name`, `repository`, `directory`, `capacity`).
- Tắt hoặc thoát Wux Pro sẽ dừng server và các phiên nó đã mở. Mở cùng máy: bật *Launch at Login* trong Settings.
