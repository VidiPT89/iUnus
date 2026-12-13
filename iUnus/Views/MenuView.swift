import SwiftUI

struct MenuView: View {
    @ObservedObject private var localization = LocalizationManager.shared
    @ObservedObject var viewModel: GameViewModel
    @EnvironmentObject private var settings: SettingsViewModel
    @ObservedObject private var statsStore = MatchStatsStore.shared
    @EnvironmentObject private var gameCenterManager: GameCenterManager
    @EnvironmentObject private var onlineMatchCoordinator: OnlineMatchCoordinator
    @AppStorage("app.opponentCount") private var opponentCount = 2
    @State private var showSettings = false
    @State private var showAbout = false
    @State private var showRules = false
    @State private var showSignInAlert = false
    @State private var confirmNewGame = false

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [Color.brandBackground, Color.brandSurface.opacity(0.6)],
                startPoint: .top, endPoint: .bottom
            )
            .ignoresSafeArea()

            ScrollView {
                VStack(spacing: 24) {
                    Spacer()

                    titleBlock

                    Spacer()

                    VStack(spacing: 16) {
                        if viewModel.hasSavedGame {
                            continueButton
                        }
                        startCard
                    }

                    VStack(spacing: 12) {
                        menuButton(L.t("menu.multiplayer"), icon: "network") { openMultiplayer() }
                        menuButton(L.t("menu.rules"), icon: "book.closed.fill") { showRules = true }
                        menuButton(L.t("menu.settings"), icon: "gearshape.fill") { showSettings = true }
                        menuButton(L.t("menu.about"), icon: "info.circle.fill") { showAbout = true }
                    }
                    .padding(.top, 4)

                    Spacer()
                }
                .padding()
                .frame(maxWidth: 540)
                .frame(maxWidth: .infinity)
            }
        }
        .sheet(isPresented: $showSettings) { SettingsView() }
        .sheet(isPresented: $showAbout) { AboutView() }
        .sheet(isPresented: $showRules) { RulesView() }
        .confirmationDialog(L.t("menu.newGame.confirmTitle"), isPresented: $confirmNewGame, titleVisibility: .visible) {
            Button(L.t("menu.newGame.confirm"), role: .destructive) { startGame() }
        }
        .onChange(of: anySheetPresented) { gameCenterManager.menuSheetIsPresented = $0 }
        .onDisappear { gameCenterManager.menuSheetIsPresented = false }
        .alert(L.t("menu.multiplayer.signInTitle"), isPresented: $showSignInAlert) {
            Button(L.t("settings.done"), role: .cancel) {}
        } message: {
            Text(gameCenterManager.authError ?? L.t("menu.multiplayer.signInMessage"))
        }
    }

    private var anySheetPresented: Bool {
        showSettings || showAbout || showRules || showSignInAlert || confirmNewGame
    }

    private func startGame() {
        opponentCount = max(1, min(9, opponentCount))
        viewModel.startNewGame(opponentCount: opponentCount)
    }

    private func openMultiplayer() {
        guard gameCenterManager.isAuthenticated else {
            gameCenterManager.authenticate()
            showSignInAlert = true
            return
        }
        onlineMatchCoordinator.isPresentingMatchmaker = true
    }

    private var titleBlock: some View {
        VStack(spacing: 6) {
            ZStack {
                CardView(card: Card(color: .blue, value: .reverse), width: 64)
                    .rotationEffect(.degrees(-22)).offset(x: -48, y: 10)
                CardView(card: Card(color: .yellow, value: .drawTwo), width: 64)
                    .rotationEffect(.degrees(20)).offset(x: 48, y: 10)
                CardView(card: Card(color: .red, value: .number(7)), width: 68)
            }
            .frame(height: 126)
            .accessibilityHidden(true)
            Text(L.t("menu.title"))
                .font(.system(size: 54, weight: .black, design: .rounded))
                .tracking(1)
                .foregroundStyle(
                    LinearGradient(colors: [.brandPrimary, .brandSecondary], startPoint: .leading, endPoint: .trailing)
                )
                .shadow(color: Color.brandPrimary.opacity(0.25), radius: 12, y: 4)
            Text(L.t("menu.subtitle"))
                .font(.subheadline)
                .foregroundColor(.brandTextSecondary)
                .multilineTextAlignment(.center)

            if statsStore.stats.gamesPlayed > 0 {
                Text("\(String(format: L.t("stats.wins"), statsStore.stats.gamesWon)) · \(String(format: L.t("stats.streak"), statsStore.stats.currentStreak))")
                    .font(.footnote.weight(.semibold))
                    .foregroundColor(.brandTextSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .background(
                        Capsule()
                            .fill(Color.brandSurface)
                            .shadow(color: .black.opacity(0.12), radius: 4, y: 2)
                    )
                    .padding(.top, 10)
            }
        }
    }

    private var continueButton: some View {
        Button {
            viewModel.resumeSavedGame()
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "arrow.clockwise.circle.fill")
                Text(L.t("menu.continueGame"))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .font(.headline.weight(.bold))
            .foregroundColor(.brandPrimary)
            .frame(maxWidth: 260)
            .padding(.vertical, 14)
            .background(
                Capsule()
                    .strokeBorder(
                        LinearGradient(colors: [.brandPrimary, .brandSecondary], startPoint: .leading, endPoint: .trailing),
                        lineWidth: 2
                    )
            )
        }
    }

    private var startCard: some View {
        VStack(spacing: 14) {
            Text(L.t("menu.players"))
                .font(.headline)
                .foregroundColor(.brandTextPrimary)

            Text("\(L.t(settings.ruleSet.titleKey)) · \(L.t(settings.aiDifficulty.titleKey))")
                .font(.caption)
                .foregroundColor(.brandTextSecondary)
                .multilineTextAlignment(.center)

            HStack(spacing: 20) {
                Button {
                    opponentCount = max(1, opponentCount - 1)
                } label: {
                    Image(systemName: "minus.circle.fill")
                        .font(.title2)
                        .foregroundColor(opponentCount > 1 ? .brandPrimary : .brandTextSecondary.opacity(0.4))
                }
                .disabled(opponentCount <= 1)

                Text("\(opponentCount)")
                    .font(.title2.weight(.bold))
                    .foregroundColor(.brandTextPrimary)
                    .frame(minWidth: 32)

                Button {
                    opponentCount = min(9, opponentCount + 1)
                } label: {
                    Image(systemName: "plus.circle.fill")
                        .font(.title2)
                        .foregroundColor(opponentCount < 9 ? .brandPrimary : .brandTextSecondary.opacity(0.4))
                }
                .disabled(opponentCount >= 9)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(L.t("menu.players"))
            .accessibilityValue("\(opponentCount)")
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: opponentCount = min(9, opponentCount + 1)
                case .decrement: opponentCount = max(1, opponentCount - 1)
                @unknown default: break
                }
            }

            Button {
                // Starting over replaces the saved game, so ask first instead of losing it silently.
                if viewModel.hasSavedGame { confirmNewGame = true } else { startGame() }
            } label: {
                Text(L.t("menu.startGame"))
                    .font(.headline.weight(.bold))
                    .foregroundColor(.black)
                    .frame(maxWidth: 260)
                    .padding(.vertical, 16)
                    .background(
                        Capsule().fill(
                            LinearGradient(colors: [.brandPrimary, .brandSecondary], startPoint: .leading, endPoint: .trailing)
                        )
                    )
                    .shadow(color: Color.brandPrimary.opacity(0.4), radius: 14, y: 6)
            }
        }
        .padding(.vertical, 18)
        .padding(.horizontal, 16)
        .frame(maxWidth: 320)
        .background(
            RoundedRectangle(cornerRadius: 22)
                .fill(Color.brandSurface.opacity(0.7))
                .shadow(color: .black.opacity(0.08), radius: 10, y: 4)
        )
    }

    private func menuButton(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                ZStack {
                    Circle()
                        .fill(Color.brandPrimary.opacity(0.14))
                        .frame(width: 32, height: 32)
                    Image(systemName: icon)
                        .foregroundColor(.brandPrimary)
                        .font(.subheadline.weight(.semibold))
                }
                Text(title)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.brandTextSecondary.opacity(0.6))
            }
            .font(.subheadline.weight(.medium))
            .foregroundColor(.brandTextPrimary)
            .padding(.vertical, 12)
            .padding(.horizontal, 14)
            .background(
                RoundedRectangle(cornerRadius: 14)
                    .fill(Color.brandSurface)
                    .shadow(color: .black.opacity(0.06), radius: 6, y: 3)
            )
        }
        .frame(maxWidth: 280)
    }
}
