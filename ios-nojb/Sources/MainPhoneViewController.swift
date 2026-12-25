import UIKit

final class MainPhoneViewController: UIViewController {

    private let scrollView = UIScrollView()
    private let stack = UIStackView()
    private let carPlayStatusLabel = UILabel()
    private let searchField = UITextField()
    private let logTextView = UITextView()

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "CarAir NoJB v1.0.0"
        view.backgroundColor = UIColor(red: 0.03, green: 0.05, blue: 0.07, alpha: 1.0)
        setupUI()

        NotificationCenter.default.addObserver(self, selector: #selector(refreshDynamicUI), name: CarAirState.didChangeNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(refreshDynamicUI), name: CarAirLogger.didUpdateNotification, object: nil)
        refreshDynamicUI()
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    private func setupUI() {
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scrollView)
        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        ])

        stack.axis = .vertical
        stack.spacing = 14
        stack.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: scrollView.topAnchor, constant: 14),
            stack.bottomAnchor.constraint(equalTo: scrollView.bottomAnchor, constant: -28),
            stack.leadingAnchor.constraint(equalTo: scrollView.frameLayoutGuide.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: scrollView.frameLayoutGuide.trailingAnchor, constant: -16)
        ])

        // 1. Provisioning Profile & CarPlay Entitlements Inspector Card
        let report = CarAirEntitlementInspector.inspectEmbeddedProvisioningProfile()
        let certCard = makeCard()
        let statusTitle = report.hasCarPlayMaps
            ? "✅ CHỨNG CHỈ HỖ TRỢ CARPLAY (carplay-maps = TRUE)"
            : "❌ CHỨNG CHỈ CHƯA CÓ QUYỀN carplay-maps"
        let statusColor = report.hasCarPlayMaps
            ? UIColor(red: 0.12, green: 0.84, blue: 0.55, alpha: 1.0)
            : UIColor(red: 0.95, green: 0.36, blue: 0.40, alpha: 1.0)

        certCard.addArrangedSubview(makeLabel(statusTitle, size: 15, weight: .heavy, color: statusColor))
        let details = """
        • Profile: \(report.profileName)
        • Team: \(report.teamName)
        • App ID: \(report.appIdentifier)
        • Hết hạn: \(report.expirationText)
        • Quyền CarPlay tìm thấy: \(report.allCarPlayKeys.isEmpty ? "KHÔNG CÓ (chứng chỉ thường)" : report.allCarPlayKeys.joined(separator: ", "))
        \(report.hasCarPlayMaps ? "→ Cắm iPhone lên xe là biểu tượng CarAir sẽ hiện ngay trên màn CarPlay!" : "→ App vẫn mở được trên iPhone để xem thử, nhưng iOS sẽ ẩn khỏi màn hình xe cho tới khi ký bằng chứng chỉ có quyền com.apple.developer.carplay-maps.")
        """
        certCard.addArrangedSubview(makeLabel(details, size: 12.5, weight: .regular, color: UIColor(white: 0.82, alpha: 1.0)))

        carPlayStatusLabel.font = .systemFont(ofSize: 13, weight: .bold)
        certCard.addArrangedSubview(carPlayStatusLabel)
        stack.addArrangedSubview(certCard)

        // 2. Preview on iPhone Screen
        let previewBtn = makeButton("🚗 Xem Trước Giao Diện Chia Đôi Ngay Trên iPhone", bg: UIColor(red: 0.12, green: 0.78, blue: 0.53, alpha: 1.0)) { [weak self] in
            let vc = CarAirSplitViewController(isCarPlayDisplay: false)
            vc.title = "CarAir Preview"
            self?.navigationController?.pushViewController(vc, animated: true)
        }
        stack.addArrangedSubview(previewBtn)

        // 3. Remote Control for CarPlay CPWindow
        let remoteCard = makeCard()
        remoteCard.addArrangedSubview(makeLabel("Điều Khiển Từ Xa Sang Màn Hình CarPlay", size: 15, weight: .bold, color: .white))

        searchField.placeholder = "Tìm YouTube hoặc nhập link Web / IPTV..."
        searchField.textColor = .white
        searchField.backgroundColor = UIColor(red: 0.05, green: 0.08, blue: 0.11, alpha: 1.0)
        searchField.layer.cornerRadius = 10
        searchField.layer.borderWidth = 1
        searchField.layer.borderColor = UIColor(white: 1, alpha: 0.18).cgColor
        searchField.leftView = UIView(frame: CGRect(x: 0, y: 0, width: 10, height: 1))
        searchField.leftViewMode = .always
        searchField.heightAnchor.constraint(equalToConstant: 42).isActive = true
        remoteCard.addArrangedSubview(searchField)

        let searchRow = makeRow([
            makeButton("🔍 Tìm YouTube", bg: UIColor(red: 0.80, green: 0.16, blue: 0.22, alpha: 1.0)) { [weak self] in
                guard let q = self?.searchField.text?.trimmingCharacters(in: .whitespacesAndNewlines), !q.isEmpty else { return }
                self?.searchField.resignFirstResponder()
                if q.hasPrefix("http://") || q.hasPrefix("https://") || (q.contains(".") && !q.contains(" ")) {
                    CarAirState.shared.currentURLString = q
                    CarAirState.shared.sendCommand("load_url", payload: q)
                } else {
                    CarAirState.shared.sendCommand("search_yt", payload: q)
                }
            },
            makeButton("▶ / ⏸", bg: UIColor(red: 0.16, green: 0.28, blue: 0.44, alpha: 1.0)) {
                CarAirState.shared.sendCommand("toggle_play")
            }
        ])
        remoteCard.addArrangedSubview(searchRow)

        let modeRow = makeRow([
            makeButton("◫ 2 Màn", bg: UIColor(red: 0.12, green: 0.62, blue: 0.40, alpha: 1.0)) {
                CarAirState.shared.isSplitMode = true
            },
            makeButton("▢ 1 Màn Full", bg: UIColor(red: 0.18, green: 0.26, blue: 0.34, alpha: 1.0)) {
                CarAirState.shared.isSplitMode = false
            },
            makeButton("⇄ Đảo", bg: UIColor(red: 0.18, green: 0.26, blue: 0.34, alpha: 1.0)) {
                CarAirState.shared.isSwapped.toggle()
            }
        ])
        remoteCard.addArrangedSubview(modeRow)

        let ratioRow = makeRow([
            makeButton("40:60", bg: UIColor(white: 0.18, alpha: 1.0)) { CarAirState.shared.splitRatio = 0.40 },
            makeButton("50:50", bg: UIColor(white: 0.18, alpha: 1.0)) { CarAirState.shared.splitRatio = 0.50 },
            makeButton("60:40", bg: UIColor(white: 0.18, alpha: 1.0)) { CarAirState.shared.splitRatio = 0.60 },
            makeButton("70:30", bg: UIColor(white: 0.18, alpha: 1.0)) { CarAirState.shared.splitRatio = 0.70 }
        ])
        remoteCard.addArrangedSubview(ratioRow)

        let seekRow = makeRow([
            makeButton("↺ 10s", bg: UIColor(white: 0.16, alpha: 1.0)) { CarAirState.shared.sendCommand("seek_back") },
            makeButton("10s ↻", bg: UIColor(white: 0.16, alpha: 1.0)) { CarAirState.shared.sendCommand("seek_fwd") },
            makeButton("Bong bóng tốc độ", bg: UIColor(white: 0.16, alpha: 1.0)) { CarAirState.shared.showSpeedBadge.toggle() }
        ])
        remoteCard.addArrangedSubview(seekRow)
        stack.addArrangedSubview(remoteCard)

        // 4. Diagnostic Log Card
        let logCard = makeCard()
        let logHeader = makeRow([
            makeLabel("Nhật Ký Chẩn Đoán (CarAirNoJB)", size: 14, weight: .bold, color: .white),
            makeButton("Chép log", bg: UIColor(red: 0.16, green: 0.28, blue: 0.44, alpha: 1.0)) {
                UIPasteboard.general.string = CarAirLogger.shared.fullText()
            }
        ])
        logCard.addArrangedSubview(logHeader)

        logTextView.isEditable = false
        logTextView.backgroundColor = UIColor(red: 0.02, green: 0.03, blue: 0.05, alpha: 1.0)
        logTextView.textColor = UIColor(red: 0.54, green: 0.97, blue: 0.79, alpha: 1.0)
        logTextView.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        logTextView.layer.cornerRadius = 10
        logTextView.heightAnchor.constraint(equalToConstant: 170).isActive = true
        logCard.addArrangedSubview(logTextView)
        stack.addArrangedSubview(logCard)
    }

    @objc private func refreshDynamicUI() {
        let conn = CarAirState.shared.isCarPlayConnected
        carPlayStatusLabel.text = conn ? "● ĐANG KẾT NỐI MÀN HÌNH CARPLAY ✓" : "● Chưa kết nối xe (CPWindow đang chờ)"
        carPlayStatusLabel.textColor = conn
            ? UIColor(red: 0.12, green: 0.84, blue: 0.55, alpha: 1.0)
            : UIColor(white: 0.65, alpha: 1.0)
        logTextView.text = CarAirLogger.shared.fullText()
    }

    private func makeCard() -> UIStackView {
        let s = UIStackView()
        s.axis = .vertical
        s.spacing = 10
        s.isLayoutMarginsRelativeArrangement = true
        s.layoutMargins = UIEdgeInsets(top: 14, left: 14, bottom: 14, right: 14)
        s.backgroundColor = UIColor(red: 0.07, green: 0.11, blue: 0.14, alpha: 1.0)
        s.layer.cornerRadius = 16
        s.layer.borderWidth = 1
        s.layer.borderColor = UIColor(white: 1, alpha: 0.12).cgColor
        return s
    }

    private func makeLabel(_ text: String, size: CGFloat, weight: UIFont.Weight, color: UIColor) -> UILabel {
        let l = UILabel()
        l.text = text
        l.font = .systemFont(ofSize: size, weight: weight)
        l.textColor = color
        l.numberOfLines = 0
        return l
    }

    private func makeRow(_ views: [UIView]) -> UIStackView {
        let r = UIStackView(arrangedSubviews: views)
        r.axis = .horizontal
        r.spacing = 8
        r.distribution = .fillEqually
        return r
    }

    private func makeButton(_ title: String, bg: UIColor, action: @escaping () -> Void) -> UIButton {
        let b = UIButton(type: .system)
        b.setTitle(title, for: .normal)
        b.setTitleColor(.white, for: .normal)
        b.titleLabel?.font = .systemFont(ofSize: 13.5, weight: .bold)
        b.backgroundColor = bg
        b.layer.cornerRadius = 11
        b.heightAnchor.constraint(equalToConstant: 42).isActive = true
        b.addAction(UIAction { _ in action() }, for: .touchUpInside)
        return b
    }
}
