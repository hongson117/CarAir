# CarAir (`com.carair.tweak`) — v2.4.7

Tweak **CarPlay đa nhiệm miễn phí & mã nguồn mở** thay thế trọn vẹn CarBridge cho **iOS 15 – iOS 16 Jailbreak** (`Dopamine 2 / palera1n Rootless arm64`, `Dopamine-RootHide arm64e`, và `Rootful arm`), hỗ trợ cả **CarPlay có dây (Wired)** lẫn **CarPlay không dây (Wireless / AirPlay 2)**.

- **Nguồn Sileo / Zebra (GitHub Pages):** `https://hongson117.github.io/carair/`
- **Tải trực tiếp file `.deb` (GitHub Releases):** `https://github.com/hongson117/carair/releases/latest`
- **Hỗ trợ nền tảng:** iOS 15.x & iOS 16.x Jailbreak (`ElleKit`, `Substitute`, `Cydia Substrate`, `libhooker`)

---

## Tính năng nổi bật (v2.4.7)

- **Cầu nối ứng dụng CarPlay toàn diện (hỗ trợ cả iOS 15 `CAR*` & iOS 16 `DB*`):**
  - Mở mọi ứng dụng iPhone hoặc TrollStore trực tiếp trên màn hình xe với giao diện cảm ứng đầy đủ (YouTube, Waze / Waze Mod, Google Maps, Safari, IPTV, TorrPlayer, SenPlayer, Aces...) qua `CarKit` và `CarPlay.app` (`DashBoard` trên iOS 16 / `CARDashboard` trên iOS 15).
  - Bỏ hoàn toàn giới hạn `CPTemplate` cứng nhắc của Apple, hỗ trợ tự sắp xếp biểu tượng ngay trong *Cài đặt → Cài đặt chung → CarPlay*.
- **Chia đôi màn hình mượt mà (Split-Screen):**
  - Chạy song song 2 ứng dụng trực tiếp cạnh nhau (ví dụ **YouTube + Waze** hoặc **YouTube + Google Maps**) với vạch chia tỉ lệ linh hoạt (`40:60`, `50:50`, `60:40`, `70:30`), đổi nhanh Trái ↔ Phải và chọn app trực tiếp ngay trên màn hình xe.
  - Gọn gàng 1 thanh công cụ bên trái duy nhất (`App`, chuyển nhanh `1 / 2` màn, nút `Full` khi ở chế độ 1 màn và nút về Home).
- **Chế độ 1 màn hình Full-Screen Cinema:**
  - Xem YouTube, phim (TorrPlayer, SenPlayer, IPTV...) hoặc thể thao tràn toàn màn hình (che thanh dock) kèm nút **Trở về** và thanh điều khiển tua/phát dạng rạp chiếu phim tự thu gọn.
- **Tự phát lại YouTube sau Camera 360° / Camera lùi:**
  - Khi màn hình xe tạm chuyển sang Camera 360° hoặc Camera lùi rồi quay lại CarPlay, CarAir tự làm mới khung hình và tự động phát tiếp YouTube (hỗ trợ cả `HAMPlayer` và `AVPlayer`), đồng thời chặn tình trạng Apple Music tự nhảy nhạc ngoài ý muốn.
- **Tối ưu pin & nhiệt độ (`Zero Idle Drain`):**
  - **Bong bóng tốc độ (Speed Bubble)** mặc định **TẮT** ở cả chế độ 1 màn và 2 màn (có thể bật lại theo nhu cầu trong *Cài đặt → CarAir* và tự đồng bộ theo app bản đồ đang dùng: Waze hoặc Google Maps).
  - Tự động tắt hẳn ứng dụng bản đồ chạy ngầm (Waze / Google Maps) khi chuyển từ 2 màn về 1 màn, khi về Home hoặc khi ngắt kết nối CarPlay để không hao pin, không nóng máy.
- **Tối ưu CarPlay không dây (Wireless / AirPlay 2):**
  - Chặn tình trạng `AVPlayer` bị ép ra màn hình `"Đang kết nối AirPlay"` và gỡ khóa `UIScreen.isCaptured` để video & bản đồ hiển thị trơn tru qua kết nối không dây.
  - Giữ ứng dụng hoạt động ổn định ngay cả khi iPhone khóa màn hình bỏ trong hộc xe.
- **Bàn phím cảm ứng trực tiếp trên màn hình xe & Nhật ký chẩn đoán (`CarAir.log`):**
  - Gõ tìm kiếm YouTube / địa chỉ bản đồ trực tiếp trên màn hình xe không cần cầm điện thoại.
  - Tự ghi nhật ký đa tiến trình tại `/var/mobile/Library/Logs/CarAir.log` xem trực tiếp trong *Cài đặt → CarAir*.

---

## Cài đặt nhanh qua Sileo

1. Gỡ hoặc tắt **CarBridge** (nếu máy đang cài) để tránh xung đột hook trong `CarPlay.app`.
2. Mở **Sileo** → mục **Nguồn (Sources)** → thêm repo:
   ```
   https://hongson117.github.io/carair/
   ```
3. Tìm và cài đặt **CarAir**, sau đó **Respring** lại máy.
4. Vào **Cài đặt → CarAir** trên iPhone để chọn danh sách ứng dụng muốn hiển thị trên màn hình xe và bản đồ ưa thích (**Waze** hoặc **Google Maps**).

---

## Kiến trúc gói phát hành

| Kiến trúc | Môi trường Jailbreak |
|---|---|
| `iphoneos-arm64` | Rootless (Dopamine 2, palera1n Rootless, Serotonin — iOS 15 & iOS 16) |
| `iphoneos-arm64e` | RootHide (Dopamine-RootHide — iOS 15 & iOS 16) |
| `iphoneos-arm` | Rootful (palera1n Rootful — iOS 15 & iOS 16) |
