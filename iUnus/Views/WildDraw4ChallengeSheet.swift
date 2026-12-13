import SwiftUI

struct WildDraw4ChallengeSheet: View {
    @ObservedObject private var localization = LocalizationManager.shared
    let offenderName: String
    let onChallenge: () -> Void
    let onAccept: () -> Void
    /// Set when the player who played the card is down to one card without calling UNUS:
    /// answering the challenge ends this turn, so it's the last moment to catch them.
    var onCatchUno: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: 20) {
            Text(L.t("wildDraw4.title"))
                .font(.title3.weight(.bold))
                .foregroundColor(.brandTextPrimary)

            Text(String(format: L.t("wildDraw4.body"), offenderName))
                .font(.subheadline)
                .foregroundColor(.brandTextSecondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)

            VStack(spacing: 12) {
                if let onCatchUno {
                    Button(action: onCatchUno) {
                        Text(L.t("game.catchUno"))
                            .font(.headline.weight(.bold))
                            .foregroundColor(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                            .background(Capsule().fill(Color.red))
                    }
                }

                Button(action: onChallenge) {
                    Text(L.t("wildDraw4.challenge"))
                        .font(.headline.weight(.bold))
                        .foregroundColor(.black)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(Capsule().fill(Color.brandPrimary))
                }

                Button(action: onAccept) {
                    Text(L.t("wildDraw4.accept"))
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(.brandTextSecondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                }
            }
            .padding(.horizontal, 32)
        }
        .padding(.vertical, 28)
        .background(Color.brandSurface)
    }
}
