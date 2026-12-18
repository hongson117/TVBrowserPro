import SwiftUI
import TVBrowserCore

struct HomeScreenView: View {
    @ObservedObject var store: BrowserStore

    private let columns = [
        GridItem(.adaptive(minimum: 260, maximum: 310), spacing: 28)
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 36) {
                headerSection
                searchHeroSection
                bookmarksSection
                if !store.history.isEmpty {
                    recentHistorySection
                }
            }
            .padding(.horizontal, 72)
            .padding(.vertical, 44)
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
        VStack(alignment: .leading, spacing: 20) {
            Text("Website yêu thích")
                .font(.system(size: 28, weight: .bold))
                .foregroundColor(.white)

            LazyVGrid(columns: columns, spacing: 26) {
                ForEach(store.bookmarks) { item in
                    Button {
                        store.openInput(item.urlString, inNewTab: false)
                    } label: {
                        HStack(spacing: 18) {
                            RoundedRectangle(cornerRadius: 14)
                                .fill(Color(hex: item.accentHex))
                                .frame(width: 58, height: 58)
                                .overlay(
                                    Text(item.badgeGlyph)
                                        .font(.system(size: 28, weight: .heavy))
                                        .foregroundColor(.white)
                                )

                            VStack(alignment: .leading, spacing: 4) {
                                Text(item.title)
                                    .font(.system(size: 23, weight: .bold))
                                    .foregroundColor(.white)
                                    .lineLimit(1)
                                Text(item.hostDisplay)
                                    .font(.system(size: 17))
                                    .foregroundColor(.white.opacity(0.65))
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(18)
                        .frame(maxWidth: .infinity, minHeight: 102, alignment: .leading)
                    }
                }
            }
        }
    }

    private var recentHistorySection: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Truy cập gần đây")
                .font(.system(size: 26, weight: .bold))
                .foregroundColor(.white)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 20) {
                    ForEach(store.history.prefix(10)) { entry in
                        Button {
                            store.openInput(entry.urlString, inNewTab: false)
                        } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(entry.title)
                                    .font(.system(size: 20, weight: .semibold))
                                    .foregroundColor(.white)
                                    .lineLimit(1)
                                Text(entry.hostDisplay)
                                    .font(.system(size: 16))
                                    .foregroundColor(.white.opacity(0.6))
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 20)
                            .padding(.vertical, 16)
                            .frame(width: 300, alignment: .leading)
                        }
                    }
                }
                .padding(.vertical, 6)
            }
        }
    }
}
