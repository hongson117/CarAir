import UIKit
import CarPlay

final class CarPlaySceneDelegate: UIResponder, CPTemplateApplicationSceneDelegate {

    private var interfaceController: CPInterfaceController?
    private var carWindow: CPWindow?
    private var splitVC: CarAirSplitViewController?
    private var mapTemplate: CPMapTemplate?

    func templateApplicationScene(
        _ templateApplicationScene: CPTemplateApplicationScene,
        didConnect interfaceController: CPInterfaceController,
        to window: CPWindow
    ) {
        self.interfaceController = interfaceController
        self.carWindow = window
        CarAirState.shared.isCarPlayConnected = true
        CarAirLogger.shared.log("CARPLAY", "CONNECTED to CarPlay CPWindow (\(window.bounds))! Cert has valid com.apple.developer.carplay-maps!")

        let vc = CarAirSplitViewController(isCarPlayDisplay: true)
        self.splitVC = vc
        window.rootViewController = vc
        window.isHidden = false

        let mapTmpl = buildMapTemplate()
        self.mapTemplate = mapTmpl
        interfaceController.setRootTemplate(mapTmpl, animated: true, completion: nil)
    }

    func templateApplicationScene(
        _ templateApplicationScene: CPTemplateApplicationScene,
        didDisconnect interfaceController: CPInterfaceController,
        from window: CPWindow
    ) {
        CarAirState.shared.isCarPlayConnected = false
        CarAirState.shared.stopGPS()
        window.rootViewController = nil
        self.splitVC = nil
        self.mapTemplate = nil
        self.carWindow = nil
        self.interfaceController = nil
        CarAirLogger.shared.log("CARPLAY", "Disconnected from CarPlay CPWindow.")
    }

    private func buildMapTemplate() -> CPMapTemplate {
        let tmpl = CPMapTemplate()
        tmpl.automaticallyHidesNavigationBar = true
        tmpl.hidesButtonsWithNavigationBar = false

        let splitBtn = CPBarButton(title: CarAirState.shared.isSplitMode ? "1 Màn" : "2 Màn") { [weak self] btn in
            CarAirState.shared.isSplitMode.toggle()
            btn.title = CarAirState.shared.isSplitMode ? "1 Màn" : "2 Màn"
            CarAirLogger.shared.log("CARPLAY", "Tapped Split toggle -> isSplit=\(CarAirState.shared.isSplitMode)")
            _ = self
        }

        let playBtn = CPBarButton(title: "▶/⏸") { _ in
            CarAirState.shared.sendCommand("toggle_play")
        }

        let swapBtn = CPBarButton(title: "⇄ Đảo") { _ in
            CarAirState.shared.isSwapped.toggle()
        }

        let channelsBtn = CPBarButton(title: "Kênh") { [weak self] _ in
            self?.presentQuickList()
        }

        tmpl.leadingNavigationBarButtons = [splitBtn, playBtn]
        tmpl.trailingNavigationBarButtons = [channelsBtn, swapBtn]

        let zoomIn = CPMapButton { _ in CarAirState.shared.sendCommand("map_zoom_in") }
        zoomIn.image = UIImage(systemName: "plus.magnifyingglass")

        let zoomOut = CPMapButton { _ in CarAirState.shared.sendCommand("map_zoom_out") }
        zoomOut.image = UIImage(systemName: "minus.magnifyingglass")

        let recenter = CPMapButton { _ in CarAirState.shared.sendCommand("map_center") }
        recenter.image = UIImage(systemName: "location.fill")

        tmpl.mapButtons = [recenter, zoomIn, zoomOut]
        return tmpl
    }

    private func presentQuickList() {
        let presets: [(String, String, String)] = [
            ("YouTube Trang chủ", "load_url", "https://m.youtube.com"),
            ("YouTube Music", "load_url", "https://music.youtube.com"),
            ("Nhạc Bolero hay nhất", "search_yt", "Nhạc Bolero hay nhất"),
            ("Lệ Quyên Live", "search_yt", "Lệ Quyên Live"),
            ("Tin tức VTV mới nhất", "search_yt", "Tin tức VTV mới nhất"),
            ("Nhạc Remix Lái Xe", "search_yt", "Nhạc Remix lái xe"),
            ("Tỷ lệ 50 : 50", "ratio", "0.50"),
            ("Tỷ lệ 60 : 40", "ratio", "0.60"),
            ("Tỷ lệ 70 : 30", "ratio", "0.70")
        ]

        let items = presets.map { (title, cmd, val) -> CPListItem in
            let item = CPListItem(text: title, detailText: nil)
            item.handler = { [weak self] _, completion in
                if cmd == "ratio", let d = Double(val) {
                    CarAirState.shared.splitRatio = CGFloat(d)
                    CarAirState.shared.isSplitMode = true
                } else {
                    CarAirState.shared.sendCommand(cmd, payload: val)
                }
                self?.interfaceController?.popTemplate(animated: true, completion: nil)
                completion()
            }
            return item
        }

        let section = CPListSection(items: items)
        let list = CPListTemplate(title: "CarAir — Chọn Kênh & Tỷ Lệ", sections: [section])
        interfaceController?.pushTemplate(list, animated: true, completion: nil)
    }
}
