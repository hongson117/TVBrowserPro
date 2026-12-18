import Combine
import SwiftUI
import TVBrowserCore

struct HomeScreenView: View {
    @ObservedObject var store: BrowserStore

    private let columns = [
        GridItem(.adaptive(minimum: 260, maximum: 310), spacing: 28)
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                headerSection
                searchHeroSection
                bookmarksSection
                if !store.history.isEmpty {
                    recentHistorySection
                }
                HomePromoBannerCarousel {
                    store.openInput("https://liensonoptic.vn", inNewTab: false)
                }
            }
            .padding(.horizontal, 72)
            .padding(.top, 26)
            .padding(.bottom, 28)
        }
        .background(
            LinearGradient(
                colors: [
                    Color(red: 0.04, green: 0.07, blue: 0.14),
                    Color(red: 0.03, green: 0.04, blue: 0.08)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()
        )
    }

    private var headerSection: some View {
        HStack(alignment: .center, spacing: 20) {
            HStack(spacing: 18) {
                Image("BrandLogo3D")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 78, height: 78)
                    .shadow(color: Color.cyan.opacity(0.45), radius: 12, x: 0, y: 4)

                VStack(alignment: .leading, spacing: 4) {
                    Text("TV Browser Pro")
                        .font(.system(size: 40, weight: .bold))
                        .foregroundColor(.white)
                    Text("Smart TV Browser · Local WebKit · Apple TV")
                        .font(.system(size: 20, weight: .medium))
                        .foregroundColor(.white.opacity(0.65))
                }
            }

            Spacer()

            HStack(spacing: 14) {
                Button {
                    store.activeOverlay = .remoteQR
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "iphone.radiowaves.left.and.right")
                            .foregroundColor(.cyan)
                        Text(iPhoneRemoteServer.shared.serverURLString)
                            .font(.system(size: 19, weight: .semibold, design: .monospaced))
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 12)
                }

                Button {
                    store.activeOverlay = .diagnostics
                } label: {
                    HStack(spacing: 10) {
                        Circle()
                            .fill(TVBPWebKitView.runtimeInfo().available ? Color.green : Color.red)
                            .frame(width: 12, height: 12)
                        Text("Log :\(DiagnosticLogServer.shared.activePort > 0 ? DiagnosticLogServer.shared.activePort : 8090)")
                            .font(.system(size: 19, weight: .semibold, design: .monospaced))
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 12)
                }

                Button {
                    store.activeOverlay = .tabOverview
                } label: {
                    Label("\(store.tabs.count) Tab", systemImage: "square.on.square")
                        .font(.system(size: 20, weight: .semibold))
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                }

                Button {
                    store.activeOverlay = .appUpdate
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: store.updateAvailableTag != nil ? "arrow.down.circle.fill" : "arrow.triangle.2.circlepath")
                            .foregroundColor(store.updateAvailableTag != nil ? .orange : .cyan)
                        Text(store.updateAvailableTag.map { "Bản mới \($0)" } ?? "Update")
                            .font(.system(size: 19, weight: .semibold))
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                }

                Button {
                    store.activeOverlay = .settings
                } label: {
                    Image(systemName: "gearshape.fill")
                        .font(.system(size: 22))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 12)
                }
            }
        }
    }

    private var searchHeroSection: some View {
        VStack(alignment: .leading, spacing: 18) {
            Button {
                store.presentNativeOmniboxKeyboard(inNewTab: false)
            } label: {
                HStack(spacing: 18) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 28, weight: .bold))
                        .foregroundColor(.cyan)
                    Text("Tìm kiếm với \(store.settings.searchEngine.displayName) hoặc nhập địa chỉ web...")
                        .font(.system(size: 26, weight: .medium))
                        .foregroundColor(.white.opacity(0.85))
                    Spacer()
                    Text("Bàn phím Apple TV / iPhone")
                        .font(.system(size: 19, weight: .semibold))
                        .foregroundColor(.cyan)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                        .background(Color.cyan.opacity(0.16))
                        .cornerRadius(10)
                }
                .padding(.horizontal, 28)
                .padding(.vertical, 24)
                .frame(maxWidth: .infinity)
            }

            HStack(spacing: 16) {
                Button {
                    store.activeOverlay = .omnibox
                } label: {
                    Label("Mở nhanh & Gợi ý", systemImage: "sparkles")
                        .font(.system(size: 20, weight: .medium))
                        .padding(.horizontal, 20)
                        .padding(.vertical, 12)
                }

                Button {
                    store.activeOverlay = .bookmarksHistory
                } label: {
                    Label("Bookmarks & Lịch sử", systemImage: "clock.arrow.circlepath")
                        .font(.system(size: 20, weight: .medium))
                        .padding(.horizontal, 20)
                        .padding(.vertical, 12)
                }

                Button {
                    store.activeOverlay = .remoteQR
                } label: {
                    Label("Kết nối Bàn phím iPhone", systemImage: "qrcode")
                        .font(.system(size: 20, weight: .medium))
                        .padding(.horizontal, 20)
                        .padding(.vertical, 12)
                }

                Button {
                    store.activeOverlay = .diagnostics
                } label: {
                    Label("Xem Cổng Log & Sức khỏe App", systemImage: "terminal.fill")
                        .font(.system(size: 20, weight: .medium))
                        .padding(.horizontal, 20)
                        .padding(.vertical, 12)
                }
            }
        }
    }

    private var bookmarksSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Website yêu thích")
                .font(.system(size: 26, weight: .bold))
                .foregroundColor(.white)

            LazyVGrid(columns: columns, spacing: 18) {
                ForEach(store.bookmarks) { item in
                    Button {
                        store.openInput(item.urlString, inNewTab: false)
                    } label: {
                        HStack(spacing: 16) {
                            RoundedRectangle(cornerRadius: 12)
                                .fill(Color(hex: item.accentHex))
                                .frame(width: 52, height: 52)
                                .overlay(
                                    Text(item.badgeGlyph)
                                        .font(.system(size: 25, weight: .heavy))
                                        .foregroundColor(.white)
                                )

                            VStack(alignment: .leading, spacing: 3) {
                                Text(item.title)
                                    .font(.system(size: 22, weight: .bold))
                                    .foregroundColor(.white)
                                    .lineLimit(1)
                                Text(item.hostDisplay)
                                    .font(.system(size: 16))
                                    .foregroundColor(.white.opacity(0.65))
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 14)
                        .frame(maxWidth: .infinity, minHeight: 86, alignment: .leading)
                    }
                }
            }
        }
    }

    private var recentHistorySection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Truy cập gần đây")
                .font(.system(size: 24, weight: .bold))
                .foregroundColor(.white)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 18) {
                    ForEach(store.history.prefix(10)) { entry in
                        Button {
                            store.openInput(entry.urlString, inNewTab: false)
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(entry.title)
                                    .font(.system(size: 19, weight: .semibold))
                                    .foregroundColor(.white)
                                    .lineLimit(1)
                                Text(entry.hostDisplay)
                                    .font(.system(size: 15))
                                    .foregroundColor(.white.opacity(0.6))
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 18)
                            .padding(.vertical, 12)
                            .frame(width: 290, alignment: .leading)
                        }
                    }
                }
                .padding(.vertical, 4)
            }
        }
    }
}

/// Auto-rotating 5-slide Liên Sơn Optical showcase banner placed cleanly below Bookmarks & History
/// so it never overlaps any bookmark tile or control button on Apple TV.
private struct HomePromoBannerCarousel: View {
    let onOpenWebsite: () -> Void

    private let banners: [String] = [
        "PromoBanner1",
        "PromoBanner2",
        "PromoBanner3",
        "PromoBanner4",
        "PromoBanner5"
    ]

    @State private var currentIndex: Int = 0
    private let timer = Timer.publish(every: 6.0, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(spacing: 12) {
            Button(action: onOpenWebsite) {
                ZStack {
                    Image(banners[currentIndex])
                        .resizable()
                        .aspectRatio(1920.0 / 420.0, contentMode: .fit)
                        .frame(maxWidth: .infinity)
                        .id(currentIndex)
                        .transition(.opacity)
                }
                .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .stroke(Color.white.opacity(0.14), lineWidth: 1.5)
                )
            }
            .buttonStyle(.card)

            HStack(spacing: 10) {
                ForEach(0..<banners.count, id: \.self) { idx in
                    Capsule()
                        .fill(idx == currentIndex ? Color.cyan : Color.white.opacity(0.28))
                        .frame(width: idx == currentIndex ? 28 : 10, height: 8)
                        .animation(.easeInOut(duration: 0.25), value: currentIndex)
                }
            }
        }
        .padding(.top, 6)
        .onReceive(timer) { _ in
            withAnimation(.easeInOut(duration: 0.65)) {
                currentIndex = (currentIndex + 1) % banners.count
            }
        }
    }
}
