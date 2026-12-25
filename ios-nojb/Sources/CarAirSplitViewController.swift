import UIKit
import WebKit
import MapKit

final class CarAirSplitViewController: UIViewController, WKNavigationDelegate {

    private let isCarPlayDisplay: Bool
    private let stackView = UIStackView()
    private let webContainer = UIView()
    private let mapContainer = UIView()
    private var webView: WKWebView!
    private let mapView = MKMapView()
    private let speedPill = UILabel()
    private var leftWidthConstraint: NSLayoutConstraint?

    init(isCarPlayDisplay: Bool) {
        self.isCarPlayDisplay = isCarPlayDisplay
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor(red: 0.03, green: 0.05, blue: 0.07, alpha: 1.0)
        setupWebView()
        setupMapView()
        setupLayout()
        setupSpeedPill()

        NotificationCenter.default.addObserver(self, selector: #selector(handleStateChanged), name: CarAirState.didChangeNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(handleCommand(_:)), name: CarAirState.commandNotification, object: nil)

        loadURLString(CarAirState.shared.currentURLString)
        applyLayoutState()
        CarAirLogger.shared.log(isCarPlayDisplay ? "CARPLAY" : "PREVIEW", "CarAirSplitViewController viewDidLoad (bounds=\(view.bounds))")
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    private func setupWebView() {
        let cfg = WKWebViewConfiguration()
        cfg.allowsInlineMediaPlayback = true
        cfg.allowsPictureInPictureMediaPlayback = true
        cfg.mediaTypesRequiringUserActionForPlayback = []
        cfg.websiteDataStore = .default()

        let bgPatch = WKUserScript(
            source: """
            (function() {
              try {
                Object.defineProperty(document, 'hidden', { get: function(){ return false; }, configurable: true });
                Object.defineProperty(document, 'visibilityState', { get: function(){ return 'visible'; }, configurable: true });
                window.addEventListener('visibilitychange', function(e){ e.stopImmediatePropagation(); }, true);
              } catch(e) {}
              setInterval(function() {
                var skip = document.querySelector('.ytp-ad-skip-button, .ytp-skip-ad-button, .ytp-ad-skip-button-modern');
                if (skip) skip.click();
                var confirmBtn = document.querySelector('yt-confirm-dialog-renderer #confirm-button button');
                if (confirmBtn) confirmBtn.click();
              }, 900);
            })();
            """,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: false
        )
        cfg.userContentController.addUserScript(bgPatch)

        webView = WKWebView(frame: .zero, configuration: cfg)
        webView.navigationDelegate = self
        webView.isOpaque = false
        webView.backgroundColor = UIColor(red: 0.04, green: 0.06, blue: 0.08, alpha: 1.0)
        webView.scrollView.backgroundColor = webView.backgroundColor
        webView.customUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"
        webView.translatesAutoresizingMaskIntoConstraints = false

        webContainer.backgroundColor = webView.backgroundColor
        webContainer.layer.cornerRadius = 10
        webContainer.clipsToBounds = true
        webContainer.addSubview(webView)
        NSLayoutConstraint.activate([
            webView.topAnchor.constraint(equalTo: webContainer.topAnchor),
            webView.bottomAnchor.constraint(equalTo: webContainer.bottomAnchor),
            webView.leadingAnchor.constraint(equalTo: webContainer.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: webContainer.trailingAnchor)
        ])
    }

    private func setupMapView() {
        mapView.showsUserLocation = true
        mapView.showsTraffic = true
        mapView.showsCompass = true
        mapView.userTrackingMode = .followWithHeading
        mapView.translatesAutoresizingMaskIntoConstraints = false

        mapContainer.backgroundColor = UIColor(red: 0.06, green: 0.09, blue: 0.12, alpha: 1.0)
        mapContainer.layer.cornerRadius = 10
        mapContainer.clipsToBounds = true
        mapContainer.addSubview(mapView)
        NSLayoutConstraint.activate([
            mapView.topAnchor.constraint(equalTo: mapContainer.topAnchor),
            mapView.bottomAnchor.constraint(equalTo: mapContainer.bottomAnchor),
            mapView.leadingAnchor.constraint(equalTo: mapContainer.leadingAnchor),
            mapView.trailingAnchor.constraint(equalTo: mapContainer.trailingAnchor)
        ])
    }

    private func setupLayout() {
        stackView.axis = .horizontal
        stackView.spacing = 6
        stackView.distribution = .fill
        stackView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stackView)

        NSLayoutConstraint.activate([
            stackView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 4),
            stackView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -4),
            stackView.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 4),
            stackView.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -4)
        ])
    }

    private func setupSpeedPill() {
        speedPill.text = "0 km/h"
        speedPill.textColor = .white
        speedPill.font = .systemFont(ofSize: 13, weight: .heavy)
        speedPill.textAlignment = .center
        speedPill.backgroundColor = UIColor(red: 0.05, green: 0.09, blue: 0.13, alpha: 0.90)
        speedPill.layer.cornerRadius = 14
        speedPill.layer.borderWidth = 1.5
        speedPill.layer.borderColor = UIColor(red: 0.12, green: 0.79, blue: 0.53, alpha: 1.0).cgColor
        speedPill.clipsToBounds = true
        speedPill.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(speedPill)
        NSLayoutConstraint.activate([
            speedPill.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -12),
            speedPill.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -12),
            speedPill.widthAnchor.constraint(greaterThanOrEqualToConstant: 78),
            speedPill.heightAnchor.constraint(equalToConstant: 30)
        ])
    }

    @objc private func handleStateChanged() {
        applyLayoutState()
    }

    @objc private func handleCommand(_ note: Notification) {
        guard let cmd = note.userInfo?["cmd"] as? String else { return }
        let payload = note.userInfo?["payload"] as? String
        switch cmd {
        case "load_url":
            if let u = payload { loadURLString(u) }
        case "search_yt":
            if let q = payload?.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) {
                loadURLString("https://m.youtube.com/results?search_query=\(q)")
            }
        case "toggle_play":
            webView.evaluateJavaScript("var v=document.querySelector('video'); if(v){ v.paused ? v.play() : v.pause(); }", completionHandler: nil)
        case "seek_back":
            webView.evaluateJavaScript("var v=document.querySelector('video'); if(v){ v.currentTime=Math.max(0,v.currentTime-10); }", completionHandler: nil)
        case "seek_fwd":
            webView.evaluateJavaScript("var v=document.querySelector('video'); if(v){ v.currentTime=v.currentTime+10; }", completionHandler: nil)
        case "map_center":
            mapView.setUserTrackingMode(.followWithHeading, animated: true)
        case "map_zoom_in":
            zoomMap(factor: 0.5)
        case "map_zoom_out":
            zoomMap(factor: 2.0)
        default:
            break
        }
    }

    private func loadURLString(_ str: String) {
        let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let normalized = (trimmed.hasPrefix("http://") || trimmed.hasPrefix("https://")) ? trimmed : "https://\(trimmed)"
        guard let url = URL(string: normalized) else { return }
        webView.load(URLRequest(url: url))
        CarAirLogger.shared.log(isCarPlayDisplay ? "CARPLAY" : "PREVIEW", "Loading URL: \(normalized)")
    }

    private func zoomMap(factor: Double) {
        var region = mapView.region
        region.span.latitudeDelta = max(0.001, min(60.0, region.span.latitudeDelta * factor))
        region.span.longitudeDelta = max(0.001, min(60.0, region.span.longitudeDelta * factor))
        mapView.setRegion(region, animated: true)
    }

    private func applyLayoutState() {
        let st = CarAirState.shared
        speedPill.text = "\(st.currentSpeedKmh) km/h"
        speedPill.isHidden = !st.showSpeedBadge

        stackView.arrangedSubviews.forEach {
            stackView.removeArrangedSubview($0)
            $0.removeFromSuperview()
        }
        leftWidthConstraint?.isActive = false
        leftWidthConstraint = nil

        if st.isSplitMode {
            let first = st.isSwapped ? mapContainer : webContainer
            let second = st.isSwapped ? webContainer : mapContainer
            stackView.addArrangedSubview(first)
            stackView.addArrangedSubview(second)
            leftWidthConstraint = first.widthAnchor.constraint(equalTo: stackView.widthAnchor, multiplier: st.splitRatio, constant: -3)
            leftWidthConstraint?.isActive = true
            mapView.isHidden = false
            st.startGPS()
        } else {
            stackView.addArrangedSubview(webContainer)
            mapView.isHidden = true
            if !st.showSpeedBadge {
                st.stopGPS()
            }
        }
    }
}
