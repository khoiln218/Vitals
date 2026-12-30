# Vitals

<img src="logo.png" width="128" alt="Logo Vitals">

Xem CPU và RAM ngay trên thanh menu của macOS:

Hai icon, số phần trăm nằm bên trong: con chip (CPU) bên trái, thanh RAM bên phải.

Viết bằng Swift + AppKit, không dùng thư viện ngoài. App chỉ nằm trên thanh menu, không có icon ở Dock.

## Yêu cầu

- macOS 13 trở lên.
- Xcode hoặc Command Line Tools (`xcode-select --install`).

Nên build ngay trên máy sẽ dùng: `build.sh` build theo chip và phiên bản macOS của máy đang chạy lệnh.

## Cài đặt

```bash
./build.sh install   # build, chép vào ~/Applications và mở app
./build.sh           # chỉ build ra build/Vitals.app
```

Ở lần chạy đầu sau khi cài, app tự bật **Mở cùng máy**, nên từ lần đăng nhập sau nó tự chạy. Muốn tắt thì bỏ chọn mục này trong **Tuỳ chọn**.

Sau khi sửa mã, chạy lại `./build.sh install`. Bản đang chạy sẽ được thay bằng bản mới.

## Menu

Bấm vào số trên thanh menu:

| Mục | Nội dung |
| --- | --- |
| Phần CPU | Tổng, số nhân, tải trung bình 1 phút, biểu đồ 60 lần cập nhật gần nhất, user / system, 5 ứng dụng tốn CPU nhất |
| Phần RAM | Đã dùng / tổng, thanh chia App / Wired / Nén, áp lực bộ nhớ, swap, 5 ứng dụng tốn RAM nhất |
| Tắt ứng dụng | Chuột phải vào app rồi chọn **Tắt** (app được hỏi lưu file) hoặc **Buộc tắt** (bấm hai lần). Bảng vẫn mở. Mờ đi với tiến trình hệ thống, loginwindow và Vitals |
| Mở Activity Monitor | |
| Giữ màn hình luôn sáng | Bật / tắt chặn màn hình tự tắt và máy tự ngủ khi để yên, cả khi dùng pin. Khi bật có thêm icon cái cốc trên thanh menu. Tự tắt khi khoá máy, gập máy hoặc thoát Vitals |
| Tuỳ chọn → Chu kỳ cập nhật | 1, 2 (mặc định) hoặc 5 giây |
| Tuỳ chọn → Mở cùng máy | Bật / tắt tự chạy khi đăng nhập |
| Thoát Vitals | `⌘Q` khi menu đang mở |

Số phần trăm chuyển cam từ 75% và đỏ từ 90%. Ứng dụng chạy nhiều tiến trình có số lượng ghi cạnh tên; bấm vào thì danh sách được thay bằng mọi tiến trình của app đó kèm pid, tốn nhất ở trên (cuộn để xem hết); bấm lại vào tên app để quay về. App một tiến trình cũng bấm vào được. Danh sách ứng dụng được lấy tại thời điểm mở menu. Đóng rồi mở lại để làm mới.

## Cách tính số liệu

- **CPU %**: trung bình trên mọi nhân trong khoảng giữa hai lần cập nhật, từ 0 đến 100%.
- **CPU % của từng ứng dụng**: tổng số `ps` báo cho mọi tiến trình của app, tính theo một nhân, nên có thể vượt 100%.
- **RAM đã dùng**: App + Wired + Nén, theo cách tính "Memory Used" của Activity Monitor. Số này không gồm file cache, nên thấp hơn số `used` của lệnh `top`.
- **RAM của từng ứng dụng**: tổng của mọi tiến trình thuộc app. Cả CPU và RAM đều gộp cả tiến trình phụ (helper, tab trình duyệt). Chương trình chạy từ terminal (máy ảo, `node`…) không tính vào app chứa terminal mà đứng riêng theo tên. Mỗi tiến trình tính theo "memory footprint" như cột Memory của Activity Monitor; riêng tiến trình của user khác (hệ thống) không đọc được số này nên dùng RSS.

## Kiểm tra bằng terminal

In số liệu rồi thoát, không mở giao diện:

```bash
./build/Vitals.app/Contents/MacOS/Vitals --print
```

## Gỡ cài đặt

1. Tắt **Mở cùng máy** trong menu (nếu đã bật).
2. Chọn **Thoát Vitals**.
3. Xoá app và cài đặt đã lưu:

```bash
rm -rf ~/Applications/Vitals.app
defaults delete local.vitals
```

## Lỗi thường gặp

- **Không thấy số trên thanh menu**: thanh menu hết chỗ (nhất là máy có tai thỏ). Thoát bớt app trên thanh menu rồi mở lại Vitals.

## Cấu trúc

| File | Nội dung |
| --- | --- |
| `main.swift` | Đọc số liệu, thanh menu, chế độ `--print` |
| `Dashboard.swift` | Giao diện bảng số liệu trong menu (SwiftUI) |
| `icon.swift` | Vẽ icon app; chạy `swift icon.swift` để tạo lại `AppIcon.icns` và `logo.png` |
| `build.sh` | Build, tạo `Info.plist`, ký ad-hoc, cài đặt |
