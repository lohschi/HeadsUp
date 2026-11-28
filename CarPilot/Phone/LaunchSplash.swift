import SwiftUI
import UIKit

/// The HeadsUp start screen: the mark, the name and one line, shown for a moment when the app opens, then fading into
/// the map. Used by the iPhone, CarPlay and the CarPlay preview. No animation with Reduce Motion.
struct LaunchSplashContent: View {
    var compact = false
    @State private var appear = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: compact ? 10 : 16) {
            ZStack {
                Circle().fill(Color(Palette.accent).opacity(0.14)).frame(width: compact ? 86 : 120, height: compact ? 86 : 120)
                Image(systemName: "dot.radiowaves.up.forward")
                    .font(.system(size: compact ? 40 : 56, weight: .semibold))
                    .foregroundStyle(Color(Palette.accent))
                    .symbolEffect(.variableColor.iterative, isActive: !reduceMotion)
            }
            .scaleEffect(appear || reduceMotion ? 1 : 0.85)
            (Text("Heads") + Text("Up").foregroundColor(Color(Palette.accent)))
                .font(.system(size: compact ? 30 : 40, weight: .bold)).fontWidth(.condensed)
                .textCase(.uppercase)
                .kerning(2)
                .foregroundStyle(Color(Palette.fg))
            Text("See the sounds around you")
                .font(.system(size: compact ? 14 : 17, weight: .medium))
                .foregroundStyle(Color(Palette.muted))
        }
        .opacity(appear || reduceMotion ? 1 : 0)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(Palette.bg).ignoresSafeArea())
        .onAppear { withAnimation(.easeOut(duration: 0.45)) { appear = true } }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("HeadsUp. See the sounds around you.")
    }
}

/// Shows the start screen over the content once, for `seconds`, then fades it out.
struct LaunchSplash: ViewModifier {
    var compact = false
    var seconds: Double = 1.6
    @State private var visible = true

    func body(content: Content) -> some View {
        content.overlay {
            if visible {
                LaunchSplashContent(compact: compact)
                    .transition(.opacity)
                    .task {
                        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                        withAnimation(.easeInOut(duration: 0.5)) { visible = false }
                    }
            }
        }
    }
}

extension View {
    func launchSplash(compact: Bool = false, seconds: Double = 1.6) -> some View {
        modifier(LaunchSplash(compact: compact, seconds: seconds))
    }
}

/// The start screen on top of a UIKit view (CarPlay's map window), fading out after `seconds`.
enum UIKitLaunchSplash {
    static func show(over parent: UIViewController, seconds: Double = 1.4) {
        let host = UIHostingController(rootView: LaunchSplashContent(compact: true))
        host.view.backgroundColor = .clear
        parent.addChild(host)
        host.view.frame = parent.view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        parent.view.addSubview(host.view)
        host.didMove(toParent: parent)
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
            UIView.animate(withDuration: UIAccessibility.isReduceMotionEnabled ? 0 : 0.5, animations: { host.view.alpha = 0 }) { _ in
                host.willMove(toParent: nil)
                host.view.removeFromSuperview()
                host.removeFromParent()
            }
        }
    }
}
