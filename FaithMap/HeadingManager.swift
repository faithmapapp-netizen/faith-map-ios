import CoreLocation
import WebKit

/// Faith Map native Qibla compass bridge (Build 18).
///
/// Owner-verified defect (2026-10-14, iPhone, in-app): the Qibla live
/// needle works in mobile Safari but never inside this shell —
/// WKWebView grants DeviceOrientationEvent permission yet delivers no
/// usable heading (the embedded-webview null-heading mode). No
/// web-side handling can fix a sensor feed that never arrives, so the
/// heading comes from CLLocationManager here and is bridged to the
/// page. Spec: audit-2026-10-14/specs/BUILD11_COMPASS_BRIDGE.md.
///
/// Web contract (app/salah.tsx QiblaCompass, shipped 2026-10-14 in
/// faith-map-web 5808371a — matched exactly, do not drift):
///   - The page feature-detects window.FaithMapNative and calls
///     FaithMapNative.startHeading() when the compass opens and
///     FaithMapNative.stopHeading() when it closes. Those functions
///     are defined by the user script WebViewController injects; they
///     forward here as
///       window.webkit.messageHandlers.heading.postMessage({action: ...})
///   - Each heading is delivered back as
///       window CustomEvent 'faith-map-heading', detail {heading}
///     where heading is degrees clockwise from TRUE north (the page
///     falls back gracefully: any valid event flips it to `live`).
///
/// Lifecycle discipline: heading updates run ONLY between the page's
/// start and stop calls — the compass opening is the only thing that
/// ever starts the sensor, and there is no background or continuous
/// location tracking (heading-only updates, never startUpdatingLocation).
/// Failures and authorization denial stay silent: the page's exact
/// static bearing + state machine remain the user-facing fallback,
/// so no native alerts are ever surfaced from here.
class HeadingManager: NSObject, CLLocationManagerDelegate {
    static let shared = HeadingManager()

    private weak var webView: WKWebView?
    private let locationManager = CLLocationManager()
    private var running = false
    private var lastSentAt: TimeInterval = 0

    /// ~10 dispatches/s, matching the web needle smoother's cadence.
    private let minDispatchInterval: TimeInterval = 0.1

    override init() {
        super.init()
        locationManager.delegate = self
        // One-degree filter: the sensor itself coalesces micro-jitter
        // before the throttle below even sees a value.
        locationManager.headingFilter = 1
    }

    func attach(webView: WKWebView) {
        self.webView = webView
    }

    // MARK: - JS message handling

    func handleJSMessage(_ body: [String: Any]) {
        guard let action = body["action"] as? String else { return }
        switch action {
        case "startHeading":
            start()
        case "stopHeading":
            stop()
        default:
            break
        }
    }

    // MARK: - Sensor lifecycle

    private func start() {
        // No magnetometer (rare): never dispatch — the page's no-data
        // state covers the user, exactly as the spec prescribes.
        guard CLLocationManager.headingAvailable() else { return }
        if locationManager.authorizationStatus == .notDetermined {
            locationManager.requestWhenInUseAuthorization()
        }
        guard !running else { return }
        running = true
        locationManager.startUpdatingHeading()
    }

    private func stop() {
        guard running else { return }
        running = false
        locationManager.stopUpdatingHeading()
    }

    // MARK: - CLLocationManagerDelegate

    func locationManager(_ manager: CLLocationManager, didUpdateHeading newHeading: CLHeading) {
        // True north is what the page's bearing math expects; fall
        // back to magnetic when true heading is unavailable (< 0).
        let value = newHeading.trueHeading >= 0 ? newHeading.trueHeading : newHeading.magneticHeading
        guard value >= 0 else { return }
        let now = Date().timeIntervalSince1970
        guard now - lastSentAt >= minDispatchInterval else { return }
        lastSentAt = now
        let js = "window.dispatchEvent(new CustomEvent('faith-map-heading',{detail:{heading:\(value)}}))"
        DispatchQueue.main.async { [weak self] in
            self?.webView?.evaluateJavaScript(js, completionHandler: nil)
        }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        // Silent by spec — the web layer's static bearing is the fallback.
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        // If the user revokes (or never granted) while the compass is
        // open, stop the sensor rather than idling it against a denial.
        let status = manager.authorizationStatus
        if status == .denied || status == .restricted {
            stop()
        }
    }
}
