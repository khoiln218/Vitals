# SysBar

Xem CPU và RAM ngay trên thanh menu của macOS:

```
[icon chip] 23%   [icon thanh RAM] 76%
```

Icon đầu là CPU, icon sau là RAM.

Viết bằng Swift + AppKit, không dùng thư viện ngoài. App chỉ nằm trên thanh menu, không có icon ở Dock.

## Yêu cầu

- macOS 13 trở lên.
- Xcode hoặc Command Line Tools (`xcode-select --install`).

Nên build ngay trên máy sẽ dùng: `build.sh` build theo chip và phiên bản macOS của máy đang chạy lệnh.

## Cài đặt

```bash
./build.sh install   # build, chép vào ~/Applications và mở app
./build.sh           # chỉ build ra build/SysBar.app
```

Ở lần chạy đầu sau khi cài, app tự bật **Mở cùng máy**, nên từ lần đăng nhập sau nó tự chạy. Muốn tắt thì bỏ chọn mục này trong menu.

Sau khi sửa mã, chạy lại `./build.sh install`. Bản đang chạy sẽ được thay bằng bản mới.

## Menu

Bấm vào số trên thanh menu:

| Mục | Nội dung |
| --- | --- |
| CPU | Tổng, tách user / system |
| RAM | Đã dùng / tổng, gồm App, Wired, Nén |
| Swap | Dung lượng swap đang dùng |
| Tốn CPU nhất | 5 tiến trình |
| Tốn RAM nhất | 5 tiến trình |
| Chu kỳ cập nhật | 1, 2 (mặc định) hoặc 5 giây |
| Mở cùng máy | Bật / tắt tự chạy khi đăng nhập |
| Mở Activity Monitor | |
| Thoát SysBar | `⌘Q` khi menu đang mở |

Danh sách tiến trình được lấy tại thời điểm mở menu. Đóng rồi mở lại để làm mới.

## Cách tính số liệu

- **CPU %**: trung bình trên mọi nhân trong khoảng giữa hai lần cập nhật, từ 0 đến 100%.
- **CPU % của từng tiến trình**: lấy từ `ps`, tính theo một nhân, nên có thể vượt 100%.
- **RAM đã dùng**: App + Wired + Nén, theo cách tính "Memory Used" của Activity Monitor. Số này không gồm file cache, nên thấp hơn số `used` của lệnh `top`.
- **RAM của từng tiến trình**: là RSS lấy từ `ps`, có thể lệch với cột Memory của Activity Monitor.

## Kiểm tra bằng terminal

In số liệu rồi thoát, không mở giao diện:

```bash
./build/SysBar.app/Contents/MacOS/SysBar --print
```

## Gỡ cài đặt

1. Tắt **Mở cùng máy** trong menu (nếu đã bật).
2. Chọn **Thoát SysBar**.
3. Xoá app và cài đặt đã lưu:

```bash
rm -rf ~/Applications/SysBar.app
defaults delete local.sysbar
```

## Lỗi thường gặp

- **Không thấy số trên thanh menu**: thanh menu hết chỗ (nhất là máy có tai thỏ). Thoát bớt app trên thanh menu rồi mở lại SysBar.

## Cấu trúc

| File | Nội dung |
| --- | --- |
| `main.swift` | Toàn bộ app: đọc số liệu, thanh menu, chế độ `--print` |
| `build.sh` | Build, tạo `Info.plist`, ký ad-hoc, cài đặt |
