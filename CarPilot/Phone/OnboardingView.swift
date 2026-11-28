import SwiftUI

/// A short first-run intro in plain language: what HeadsUp does, why it needs the microphone, where to put the phone.
/// Three screens, big buttons, no time pressure. Shown once; "Show intro again" in the menu brings it back.
struct OnboardingView: View {
    var onDone: () -> Void

    @State private var page = 0
    @ScaledMetric(relativeTo: .body) private var typeScale: CGFloat = 1
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct Page {
        let symbol: String
        let title: String
        let text: String
        let note: String?
        var showsLogo = false  // the app logo in place of the symbol
    }

    private let pages = [
        Page(symbol: "car.fill",
             title: "See the sounds around your car",
             text: "HeadsUp listens for sirens, train horns, car horns and other important sounds. It shows you what the sound is, where it is, and what to do.",
             note: "Made for deaf and hard-of-hearing drivers, and for anyone who finds it harder to hear in the car.",
             showsLogo: true),
        Page(symbol: "mic.fill",
             title: "Why it needs the microphone",
             text: "HeadsUp uses your iPhone's microphone to hear the road. The sound is checked on your phone. Nothing is recorded, and nothing is sent anywhere.",
             note: "Your iPhone will ask for permission. Tap \u{201C}Allow\u{201D}."),
        Page(symbol: "iphone.gen3",
             title: "Where to put your phone",
             text: "Put your iPhone in a holder on the dashboard or air vent, with the screen facing you. Set everything up before you drive. Never hold the phone while driving.",
             note: "A family member or friend can set this up for you. It only takes a minute."),
    ]

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Spacer()
                if page < pages.count - 1 {
                    Button("Skip", action: onDone)
                        .font(.system(size: 17 * min(typeScale, 1.8), weight: .semibold))
                        .frame(minWidth: 60, minHeight: 48)
                        .accessibilityHint("Closes the introduction")
                }
            }
            .padding(.horizontal, 20)
            .frame(minHeight: 48)

            TabView(selection: $page) {
                ForEach(pages.indices, id: \.self) { i in
                    ScrollView {
                        pageView(pages[i])
                            .padding(.horizontal, 28)
                            .padding(.vertical, 12)
                    }
                    .tag(i)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))

            // Own page dots, below the text so they never cover it at large text sizes.
            HStack(spacing: 10) {
                ForEach(pages.indices, id: \.self) { i in
                    Circle()
                        .fill(Color(i == page ? Palette.accent : Palette.line))
                        .frame(width: 10, height: 10)
                }
            }
            .padding(.top, 10)
            .accessibilityElement()
            .accessibilityLabel("Page \(page + 1) of \(pages.count)")

            Button {
                if page < pages.count - 1 {
                    if reduceMotion { page += 1 } else { withAnimation(.easeOut(duration: 0.3)) { page += 1 } }
                } else {
                    onDone()
                }
            } label: {
                Text(page < pages.count - 1 ? "Next" : "Start")
                    .font(.system(size: 22 * min(typeScale, 1.8), weight: .bold))
                    .frame(maxWidth: .infinity, minHeight: 64)
            }
            .buttonStyle(.borderedProminent)
            .tint(Color(Palette.accent))
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .padding(.horizontal, 24)
            .padding(.bottom, 20)
            .padding(.top, 8)
        }
        .background(Color(Palette.bg).ignoresSafeArea())
    }

    private func pageView(_ p: Page) -> some View {
        VStack(alignment: .leading, spacing: 22) {
            Group {
                if p.showsLogo {
                    Image("Logo")
                        .resizable()
                        .scaledToFit()
                        .clipShape(RoundedRectangle(cornerRadius: 24 * min(typeScale, 1.4), style: .continuous))
                } else {
                    Image(systemName: p.symbol)
                        .font(.system(size: 56 * min(typeScale, 1.4), weight: .semibold))
                        .foregroundStyle(Color(Palette.accent))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Color(Palette.panel2), in: RoundedRectangle(cornerRadius: 26, style: .continuous))
                }
            }
            .frame(width: 104 * min(typeScale, 1.4), height: 104 * min(typeScale, 1.4))
            .accessibilityHidden(true)
            Text(p.title)
                .font(.system(size: 32 * min(typeScale, 1.6), weight: .bold))
                .foregroundStyle(Color(Palette.fg))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            Text(p.text)
                .font(.system(size: 21 * min(typeScale, 2.2)))
                .foregroundStyle(Color(Palette.fg))
                .lineSpacing(4)
                .fixedSize(horizontal: false, vertical: true)
            if let note = p.note {
                Text(note)
                    .font(.system(size: 18 * min(typeScale, 2.2), weight: .medium))
                    .foregroundStyle(Color(Palette.muted))
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(Palette.panel), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: 560, alignment: .leading)
        .frame(maxWidth: .infinity)
    }
}
