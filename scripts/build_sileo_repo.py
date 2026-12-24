#!/usr/bin/env python3
import bz2
import datetime
import gzip
import hashlib
import json
import lzma
import os
import shutil
import subprocess
import sys

REPO_URL = os.environ.get("CARAIR_REPO_URL", "https://hongson117.github.io/carair").rstrip("/")


def hashes_and_size(path: str):
    with open(path, "rb") as f:
        data = f.read()
    return (
        len(data),
        hashlib.md5(data).hexdigest(),
        hashlib.sha1(data).hexdigest(),
        hashlib.sha256(data).hexdigest(),
    )


def dpkg_fields(deb_path: str) -> dict:
    dpkg_bin = shutil.which("dpkg-deb")
    if dpkg_bin:
        cmd = [dpkg_bin, "-f", deb_path]
    else:
        cmd = [sys.executable, os.path.join(os.path.dirname(os.path.abspath(__file__)), "dpkg_deb_fast.py"), "-f", deb_path]
    raw = subprocess.check_output(cmd, text=True, encoding="utf-8")
    fields = {}
    last_key = None
    for line in raw.splitlines():
        if not line.strip():
            continue
        if line[0].isspace() and last_key:
            fields[last_key] += "\n" + line
        elif ":" in line:
            k, v = line.split(":", 1)
            last_key = k.strip()
            fields[last_key] = v.strip()
    return fields


def main():
    if len(sys.argv) < 4:
        print("Usage: build_sileo_repo.py <debs_dir> <icons_dir> <out_dir>")
        sys.exit(1)

    debs_dir, icons_dir, out_dir = sys.argv[1], sys.argv[2], sys.argv[3]
    if os.path.exists(out_dir):
        shutil.rmtree(out_dir)
    os.makedirs(os.path.join(out_dir, "debs"), exist_ok=True)
    os.makedirs(os.path.join(out_dir, "depictions"), exist_ok=True)
    os.makedirs(os.path.join(out_dir, "assets"), exist_ok=True)
    with open(os.path.join(out_dir, ".nojekyll"), "wb") as f:
        f.write(b"")

    # Copy 3D CarAir icons for Sileo / Zebra / Cydia
    for src_name, dst_name in [
        ("HeaderIcon.png", "CydiaIcon.png"),
        ("HeaderIcon@2x.png", "CydiaIcon@2x.png"),
        ("HeaderIcon@3x.png", "CydiaIcon@3x.png"),
        ("HeaderIcon@3x.png", "assets/icon.png"),
    ]:
        src_p = os.path.join(icons_dir, src_name)
        if os.path.exists(src_p):
            shutil.copyfile(src_p, os.path.join(out_dir, dst_name))

    deb_files = sorted([f for f in os.listdir(debs_dir) if f.endswith(".deb")])
    if not deb_files:
        raise RuntimeError(f"No .deb files found in {debs_dir}")

    stanzas = []
    deb_cards = []
    latest_version = "1.1.2"
    arch_labels = {
        "iphoneos-arm64e": "Dopamine-RootHide (arm64e • iOS 15 – 16.7.x)",
        "iphoneos-arm64": "Dopamine 2 / palera1n Rootless (arm64 • iOS 15 – 16.7.x)",
        "iphoneos-arm": "palera1n Rootful / checkra1n (arm • iOS 15 – 16)",
    }

    for deb_name in deb_files:
        src_deb = os.path.join(debs_dir, deb_name)
        dst_deb = os.path.join(out_dir, "debs", deb_name)
        shutil.copyfile(src_deb, dst_deb)

        info = dpkg_fields(dst_deb)
        size, md5, sha1, sha256 = hashes_and_size(dst_deb)
        arch = info.get("Architecture", "iphoneos-arm64")
        ver = info.get("Version", latest_version)
        latest_version = ver

        ordered_keys = [
            "Package",
            "Name",
            "Version",
            "Architecture",
            "Installed-Size",
            "Depends",
            "Section",
            "Maintainer",
            "Author",
            "Description",
        ]
        lines = []
        for k in ordered_keys:
            if k in info:
                lines.append(f"{k}: {info[k]}")
        lines.extend(
            [
                f"Filename: debs/{deb_name}",
                f"Size: {size}",
                f"MD5sum: {md5}",
                f"SHA1: {sha1}",
                f"SHA256: {sha256}",
                f"Icon: {REPO_URL}/CydiaIcon@3x.png",
                f"SileoDepiction: {REPO_URL}/depictions/com.carair.tweak.json",
            ]
        )
        stanzas.append("\n".join(lines) + "\n")
        deb_cards.append(
            {
                "filename": deb_name,
                "arch": arch,
                "label": arch_labels.get(arch, arch),
                "version": ver,
                "size_kb": round(size / 1024.0, 1),
                "sha256": sha256,
            }
        )

    packages_text = "\n".join(stanzas)
    packages_bytes = packages_text.encode("utf-8")

    pkg_plain = os.path.join(out_dir, "Packages")
    pkg_gz = os.path.join(out_dir, "Packages.gz")
    pkg_bz2 = os.path.join(out_dir, "Packages.bz2")
    pkg_xz = os.path.join(out_dir, "Packages.xz")

    with open(pkg_plain, "wb") as f:
        f.write(packages_bytes)
    with open(pkg_gz, "wb") as f:
        f.write(gzip.compress(packages_bytes, compresslevel=9, mtime=0))
    with open(pkg_bz2, "wb") as f:
        f.write(bz2.compress(packages_bytes, compresslevel=9))
    with open(pkg_xz, "wb") as f:
        f.write(lzma.compress(packages_bytes, format=lzma.FORMAT_XZ))

    idx_files = ["Packages", "Packages.gz", "Packages.bz2", "Packages.xz"]
    md5_lines, sha1_lines, sha256_lines = [], [], []
    for name in idx_files:
        sz, m5, s1, s256 = hashes_and_size(os.path.join(out_dir, name))
        md5_lines.append(f" {m5} {sz:16d} {name}")
        sha1_lines.append(f" {s1} {sz:16d} {name}")
        sha256_lines.append(f" {s256} {sz:16d} {name}")

    now_utc = datetime.datetime.now(datetime.timezone.utc).strftime("%a, %d %b %Y %H:%M:%S +0000")
    release_content = (
        "Origin: CarAir Official Repo\n"
        "Label: CarAir\n"
        "Suite: stable\n"
        "Version: 1.0\n"
        "Codename: ios\n"
        "Architectures: iphoneos-arm iphoneos-arm64 iphoneos-arm64e\n"
        "Components: main\n"
        f"Date: {now_utc}\n"
        "Description: Kho cài đặt chính thức CarAir — Cầu nối ứng dụng, Chia đôi CarPlay & Bong bóng Waze Mod cho iOS 15-16 (RootHide / Rootless / Rootful)\n"
        "MD5Sum:\n" + "\n".join(md5_lines) + "\n"
        "SHA1:\n" + "\n".join(sha1_lines) + "\n"
        "SHA256:\n" + "\n".join(sha256_lines) + "\n"
    )
    with open(os.path.join(out_dir, "Release"), "w", encoding="utf-8", newline="\n") as f:
        f.write(release_content)

    # Sileo Featured JSON
    featured = {
        "class": "FeaturedBannersView",
        "itemSize": "{296, 148}",
        "itemCornerRadius": 14,
        "banners": [
            {
                "url": f"{REPO_URL}/assets/icon.png",
                "title": f"CarAir v{latest_version} — Split CarPlay & Waze Bubble",
                "package": "com.carair.tweak",
                "hideShadow": False,
            }
        ],
    }
    with open(os.path.join(out_dir, "sileo-featured.json"), "w", encoding="utf-8") as f:
        json.dump(featured, f, ensure_ascii=False, indent=2)

    # Native Sileo Depiction JSON
    depiction = {
        "minVersion": "0.4",
        "class": "DepictionTabView",
        "tintColor": "#1EC988",
        "tabs": [
            {
                "tabname": "Chi tiết",
                "class": "DepictionStackView",
                "views": [
                    {
                        "class": "DepictionSubheaderView",
                        "title": f"CarAir v{latest_version} — Cầu nối CarPlay & Bong bóng Waze Mod",
                        "useBoldText": True,
                    },
                    {
                        "class": "DepictionMarkdownView",
                        "markdown": (
                            "**CarAir** đưa mọi ứng dụng iOS & TrollStore (**YouTube, Waze Mod, Google Maps, Safari, Zalo, IPTV...**) "
                            "lên màn hình CarPlay với giao diện cảm ứng đầy đủ, kèm tính năng **Chia đôi màn hình (Split-Screen)** "
                            "và **Bong bóng nổi tốc độ & cảnh báo Waze Mod**.\n\n"
                            "### Tính năng nổi bật\n"
                            "- **Tương thích hoàn hảo Wired & Wireless CarPlay (AirPlay 2 / Carlinkit / Ottocast):** Chặn tự chuyển màn đen AirPlay khi xem YouTube/video, giữ ứng dụng sống khi khóa màn hình bỏ túi quần, tự khôi phục Chia đôi màn hình khi Wi-Fi rớt tạm thời.\n"
                            "- **Cầu nối CarPlay toàn diện:** Mở giao diện cảm ứng đầy đủ thay vì giao diện CarPlay bị giới hạn.\n"
                            "- **Chia đôi màn hình song song:** Chạy mượt **YouTube + Waze Mod** cùng lúc (`40:60`, `50:50`, `60:40`, `70:30`), đảo chiều `⇄` 1 chạm.\n"
                            "- **Bong bóng nổi Waze Mod:** Hiển thị tốc độ `km/h`, biển giới hạn tốc độ đỏ `(50)/(60)`, mũi tên rẽ và cảnh báo camera nổi trên mọi màn hình (kể cả khi xem toàn màn YouTube). Chạm đúp để đổi **Ngang ↔ Dọc (trên thanh Dock)**.\n"
                            "- **Trộn âm thanh & Giữ chạy ngầm:** Tự động hạ nhỏ nhạc YouTube khi Waze Mod đọc giọng cảnh báo tiếng Việt, giữ sáng/chạy khi khoá màn iPhone.\n"
                            "- **Giả lập CarPlay 16:9 ngay trên iPhone:** Test đầy đủ trước khi ra xe.\n"
                            "- **Hỗ trợ tự động 3 chuẩn Jailbreak:** Dopamine-RootHide (`arm64e`), Dopamine 2 / palera1n Rootless (`arm64`) và Rootful (`arm`)."
                        ),
                    },
                    {"class": "DepictionSeparatorView"},
                    {"class": "DepictionTableTextView", "title": "Phiên bản", "text": latest_version},
                    {"class": "DepictionTableTextView", "title": "Hỗ trợ iOS", "text": "iOS 15.0 – 16.7.x"},
                    {"class": "DepictionTableTextView", "title": "Chuẩn Jailbreak", "text": "RootHide • Rootless • Rootful"},
                ],
            },
            {
                "tabname": "Nhật ký bản mới",
                "class": "DepictionStackView",
                "views": [
                    {
                        "class": "DepictionSubheaderView",
                        "title": f"Phiên bản {latest_version}",
                        "useBoldText": True,
                    },
                    {
                        "class": "DepictionMarkdownView",
                        "markdown": (
                            "- **Sửa triệt để crash vòng lặp `CarPlay.app` trên iOS 15 (`v2.4.7`):** Sửa lỗi `CAReconcileCarPlayApplicationLibrary` truyền proxy rỗng (`bundleURL=nil`) của các app chưa cài vào `FBSApplicationLibrary` gây `EXC_BREAKPOINT (brk 0)` làm `CarPlay.app` văng liên tiếp và kích hoạt Safe Mode của Dopamine; chuyển sang lọc qua `FBSApplicationLibraryConfiguration` + chỉ nạp app thực sự tồn tại từ `LSApplicationWorkspace`, lấy `applicationInfoForScene:` an toàn và bổ sung hook `_CARDashboardHomeViewController` khi bấm icon trên iOS 15.\n"
                            "- **Hỗ trợ trọn vẹn iOS 15 & Dopamine 2 Rootless (`v2.4.6`):** Sửa phụ thuộc `ellekit | mobilesubstrate` để Sileo trên Dopamine 2 Rootless cài trực tiếp 1 chạm, sửa lỗi đường dẫn đôi `/var/jb/var/jb/` của `CarAirPrefs.plist` để hiện đầy đủ mục Cài đặt trên Rootless, và bổ sung ánh xạ động toàn bộ bộ class CarPlay iOS 15 (`CARDashboard`, `_CARDashboardRootViewController`, `CARRootStatusBarViewController`, `CARAppDockViewController`...) song song với iOS 16 (`DB*`).\n"
                            "- **Tiết kiệm pin tối đa & Mặc định tắt Bong bóng (`v2.4.5`):** Mặc định tắt hẳn Bong bóng ở cả 1 màn lẫn 2 màn hình để không tự chạy ngầm Waze gây hao pin khi ngồi trên xe; tắt sạch Waze ngay khi chuyển về 1 màn, thoát về Home CarPlay hoặc đỗ xe đứng yên 0 km/h; chặn triệt để lỗi tự nối lại sau 20 ms khi màn hình CarPlay đang ẩn.\n"
                            "- **Tự động phát lại YouTube sau Camera 360° xe VinFast VF8 (`v2.4.4`):** Khôi phục phát lại YouTube chuẩn xác bằng `MEDIA_CAR_RETURN|FORCE` và `MRMediaRemoteSendCommand(kMRPlay)` có xác thực đúng PID (tuyệt đối không đánh thức Apple Music)."
                        ),
                    },
                ],
            },
        ],
    }
    with open(os.path.join(out_dir, "depictions", "com.carair.tweak.json"), "w", encoding="utf-8") as f:
        json.dump(depiction, f, ensure_ascii=False, indent=2)

    # Generate Web Landing Page for 1-Tap Add to Sileo / Zebra
    deb_rows_html = ""
    for c in deb_cards:
        deb_rows_html += f"""
        <a class="deb-card" href="{REPO_URL}/debs/{c['filename']}">
          <div>
            <div class="deb-title">{c['label']}</div>
            <div class="deb-meta">{c['filename']} • {c['size_kb']} KB</div>
          </div>
          <span class="deb-dl">Tải .deb</span>
        </a>"""

    html = f"""<!DOCTYPE html>
<html lang="vi">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
  <title>CarAir Official Sileo Repo</title>
  <style>
    :root {{
      --bg: #080d11;
      --card: rgba(18, 28, 34, 0.88);
      --border: rgba(46, 224, 152, 0.28);
      --accent: #1ec988;
      --text: #f3f8f6;
      --muted: #9eb3ab;
    }}
    * {{ box-sizing: border-box; }}
    body {{
      margin: 0;
      font-family: -apple-system, BlinkMacSystemFont, "SF Pro Display", "Segoe UI", Roboto, sans-serif;
      background: radial-gradient(circle at 50% 0%, #113228 0%, var(--bg) 62%);
      color: var(--text);
      min-height: 100vh;
      padding: 28px 16px 48px;
    }}
    .wrap {{ max-width: 560px; margin: 0 auto; }}
    .hero {{
      background: var(--card);
      border: 1px solid var(--border);
      border-radius: 24px;
      padding: 24px 20px;
      text-align: center;
      box-shadow: 0 18px 42px rgba(0, 0, 0, 0.45);
    }}
    .logo {{
      width: 92px; height: 92px;
      border-radius: 22px;
      box-shadow: 0 10px 26px rgba(0,0,0,0.45);
      margin-bottom: 12px;
    }}
    h1 {{ margin: 4px 0 6px; font-size: 28px; font-weight: 800; letter-spacing: -0.4px; }}
    .badge {{
      display: inline-block;
      background: rgba(30, 201, 136, 0.18);
      color: #5bf5b8;
      border: 1px solid rgba(30, 201, 136, 0.38);
      font-size: 12.5px;
      font-weight: 700;
      padding: 4px 12px;
      border-radius: 999px;
      margin-bottom: 12px;
    }}
    p.lead {{ color: var(--muted); font-size: 14.5px; line-height: 1.6; margin: 0 0 20px; }}
    .btn-grid {{ display: grid; gap: 11px; }}
    .btn {{
      display: flex; align-items: center; justify-content: center; gap: 10px;
      text-decoration: none;
      font-weight: 700; font-size: 15.5px;
      padding: 14px 18px;
      border-radius: 14px;
      cursor: pointer;
      border: none;
      transition: transform 0.12s ease, opacity 0.15s ease;
    }}
    .btn:active {{ transform: scale(0.98); }}
    .btn-sileo {{ background: linear-gradient(135deg, #22c993, #139b78); color: #fff; }}
    .btn-zebra {{ background: rgba(255,255,255,0.10); color: #fff; border: 1px solid rgba(255,255,255,0.16); }}
    .url-box {{
      margin-top: 14px;
      display: flex; align-items: center; justify-content: space-between;
      background: rgba(0,0,0,0.38);
      border: 1px solid rgba(255,255,255,0.12);
      border-radius: 12px;
      padding: 10px 12px;
      font-family: ui-monospace, SFMono-Regular, Menlo, monospace;
      font-size: 12.5px;
      color: #8af7cb;
      word-break: break-all;
    }}
    .copy-btn {{
      background: rgba(30, 201, 136, 0.22);
      color: #6ff7c0;
      border: 1px solid rgba(30, 201, 136, 0.4);
      border-radius: 8px;
      padding: 6px 10px;
      font-weight: 700;
      font-size: 12px;
      cursor: pointer;
      flex-shrink: 0;
      margin-left: 8px;
    }}
    .section {{
      margin-top: 20px;
      background: var(--card);
      border: 1px solid rgba(255,255,255,0.09);
      border-radius: 20px;
      padding: 18px;
    }}
    .section h2 {{ margin: 0 0 12px; font-size: 16.5px; }}
    .steps {{ margin: 0; padding-left: 18px; color: var(--muted); font-size: 14px; line-height: 1.7; }}
    .steps strong {{ color: var(--text); }}
    .deb-card {{
      display: flex; align-items: center; justify-content: space-between;
      text-decoration: none; color: var(--text);
      background: rgba(255,255,255,0.05);
      border: 1px solid rgba(255,255,255,0.08);
      border-radius: 13px;
      padding: 12px 14px;
      margin-bottom: 9px;
    }}
    .deb-title {{ font-size: 13.5px; font-weight: 700; }}
    .deb-meta {{ font-size: 11.5px; color: var(--muted); margin-top: 3px; }}
    .deb-dl {{
      background: rgba(30, 201, 136, 0.18);
      color: #5bf5b8;
      padding: 6px 11px;
      border-radius: 9px;
      font-size: 12px;
      font-weight: 700;
      flex-shrink: 0;
    }}
  </style>
</head>
<body>
  <div class="wrap">
    <div class="hero">
      <img class="logo" src="{REPO_URL}/CydiaIcon@3x.png" alt="CarAir 3D Icon">
      <div><span class="badge">v{latest_version} • RootHide &amp; Rootless &amp; Rootful</span></div>
      <h1>CarAir Official Repo</h1>
      <p class="lead">Cầu nối mọi ứng dụng lên CarPlay, Chia đôi màn hình (YouTube + Waze Mod), Bong bóng tốc độ/biển báo nổi &amp; Giả lập 16:9 ngay trên iPhone.</p>
      <div class="btn-grid">
        <a class="btn btn-sileo" href="sileo://source/{REPO_URL}/">⚡ Thêm nguồn vào Sileo (1 chạm)</a>
        <a class="btn btn-zebra" href="zbra://sources/add/{REPO_URL}/">🦓 Thêm nguồn vào Zebra</a>
      </div>
      <div class="url-box">
        <span id="repoUrl">{REPO_URL}/</span>
        <button class="copy-btn" onclick="copyRepo(this)">Sao chép</button>
      </div>
    </div>

    <div class="section">
      <h2>Cách cài cho máy iPhone Jailbreak khác</h2>
      <ol class="steps">
        <li>Mở trang <strong>{REPO_URL}</strong> bằng Safari trên iPhone đã jailbreak rồi bấm <strong>Thêm nguồn vào Sileo</strong> (hoặc mở Sileo → tab <strong>Nguồn / Sources</strong> → dấu <strong>+</strong> → dán địa chỉ trên).</li>
        <li>Tìm gói <strong>CarAir</strong> trong Sileo — Sileo sẽ tự chọn đúng bản <strong>RootHide (arm64e)</strong>, <strong>Dopamine/palera1n Rootless (arm64)</strong> hoặc <strong>Rootful (arm)</strong> theo máy.</li>
        <li>Bấm <strong>Nhận (Get)</strong> → <strong>Khởi động lại SpringBoard</strong> là dùng ngay!</li>
      </ol>
    </div>

    <div class="section">
      <h2>Tải trực tiếp gói .deb (Filza / Sileo)</h2>
      {deb_rows_html}
    </div>
  </div>
  <script>
    function copyRepo(btn) {{
      navigator.clipboard.writeText("{REPO_URL}/");
      btn.textContent = "Đã chép!";
      setTimeout(() => btn.textContent = "Sao chép", 1800);
    }}
  </script>
</body>
</html>
"""
    with open(os.path.join(out_dir, "index.html"), "w", encoding="utf-8") as f:
        f.write(html)

    print(f"Generated Sileo APT repository at {out_dir} with {len(deb_files)} packages ({', '.join(deb_files)})")


if __name__ == "__main__":
    main()
