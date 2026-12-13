import Foundation
import Combine

/// Core game state and the local play/draw flow. Online-match wiring lives in
/// `GameViewModel+Online.swift`, the AI turn loop in `GameViewModel+AI.swift`, round/game
/// conclusion in `GameViewModel+RoundEnd.swift`, haptics/sound/toast feedback in
/// `GameViewModel+Feedback.swift`, the UNO call/catch window in `GameViewModel+UnoCall.swift`,
/// and Wild Draw Four challenge resolution in `GameViewModel+WildDrawFourChallenge.swift`.
/// Members those extensions touch are `internal` rather than `private` — Swift has no cross-file "type-private" level, so this is the usual
/// cost of splitting one type's implementation across files while keeping it out of other modules.
@MainActor
final class GameViewModel: ObservableObject {
    @Published var players: [Player] = []
    @Published var deck = Deck()
    @Published var currentPlayerIndex: Int = 0
    @Published var direction: TurnDirection = .clockwise
    @Published var phase: GamePhase = .menu
    @Published var pendingUnoCatch: PendingUnoCatch?
    @Published var toastMessage: String?
    @Published var roundWinnerID: UUID?
    @Published var gameWinnerID: UUID?
    @Published var lastRoundPoints: Int = 0
    @Published var isAIThinking: Bool = false
    @Published var justDrawnCard: Card?
    @Published var pendingDrawStack: Int = 0
    @Published var pendingWildDraw4Challenge: PendingWildDraw4Challenge?
    @Published private(set) var hasSavedGame: Bool = GameSaveStore.hasSave
    @Published var mode: GameMode = .local
    @Published var roundFinishOrder: [UUID] = []

    @Published var drawnCardToPlayID: UUID?
    var turnWorkItem: DispatchWorkItem?
    @Published var isOnlineUpdatePending = false
    var activeRuleSet: RuleSet?
    var isSuspended = false

    static let targetScore = 500
    var toastWorkItem: DispatchWorkItem?

    var onlineLocalPlayerID: UUID?
    var onlineParticipantMapping: [String: UUID] = [:]
    weak var onlineDelegate: OnlineMatchDelegate?

    var topCard: Card? { deck.topCard }
    var currentPlayer: Player? { players.indices.contains(currentPlayerIndex) ? players[currentPlayerIndex] : nil }
    var humanPlayer: Player? { players.first(where: { !$0.isAI }) }
    /// Seat of this device's player: haptics only fire for its own actions, not for every bot move.
    var localViewPlayerIndex: Int? { players.firstIndex(where: { $0.id == localViewPlayer?.id }) }

    /// In local games this is simply the one human seat; in an online match it's whichever
    /// seat belongs to this device, since every participant is a real, non-AI player there.
    var localViewPlayer: Player? {
        mode == .online ? players.first(where: { $0.id == onlineLocalPlayerID }) : humanPlayer
    }

    var opponentPlayers: [Player] {
        mode == .online ? players.filter { $0.id != onlineLocalPlayerID } : players.filter { $0.isAI }
    }

    var isLocalTurn: Bool {
        mode == .online ? currentPlayer?.id == onlineLocalPlayerID : currentPlayer?.isAI == false
    }

    weak var settings: SettingsViewModel?
    var aiDifficulty: AIDifficulty { settings?.aiDifficulty ?? .normal }
    var aiSpeed: AISpeed { settings?.aiSpeed ?? .normal }
    /// Online matches are always Official Rules, regardless of what this device's local Settings
    /// say — legality is checked independently on each participant's own device from this same
    /// flag, so leaving it keyed to local `UserDefaults` would let two devices disagree on
    /// whether a move (stacking, Wild Draw Four, draw-until-playable) is legal.
    private var houseRulesActive: Bool { mode != .online && (activeRuleSet ?? settings?.ruleSet) == .houseRules }
    /// Official rules only: a Wild Draw Four may not be played while the player holds a card
    /// matching the active color. Only House Rules waive it.
    var enforceWildDrawFourRestriction: Bool { !houseRulesActive }
    /// What the local human's own hand should visually gate on: online keeps the hard block
    /// (challenges aren't synced across devices), but local Official Rules let them tap an
    /// "illegal" Wild Draw Four and leave it to `PendingWildDraw4Challenge` to sort out.
    var enforceWildDrawFourRestrictionForLocalHuman: Bool { mode == .online && enforceWildDrawFourRestriction }

    /// Under House Rules a round continues, skipping finished players, until only one player
    /// still holds cards; Official Rules (and online, which is always Official) end the round
    /// the instant the first player empties their hand — unchanged from before this feature.
    private var playUntilOnePlayerRemains: Bool { houseRulesActive }

    private func activePlayerIndices() -> [Int] {
        players.indices.filter { !roundFinishOrder.contains(players[$0].id) }
    }

    func canLocalPlayerPlay(_ card: Card) -> Bool {
        guard isLocalTurn, phase == .playing, !isOnlineUpdatePending, !isSuspended, pendingWildDraw4Challenge == nil,
              let hand = localViewPlayer?.hand, hand.contains(where: { $0.id == card.id }),
              let top = topCard else { return false }
        if let drawnCardToPlayID, card.id != drawnCardToPlayID { return false }
        if pendingDrawStack > 0 { return card.value.drawPenaltyAmount != nil }
        return card.canPlay(on: top, hand: hand, enforceWildDrawFourRestriction: enforceWildDrawFourRestrictionForLocalHuman)
    }

    func humanPassAfterDraw() {
        guard isLocalTurn, phase == .playing, !isOnlineUpdatePending, !isSuspended, drawnCardToPlayID != nil else { return }
        drawnCardToPlayID = nil
        advanceTurn(steps: 1, from: currentPlayerIndex)
        afterTurnMutation()
    }

    func configure(settings: SettingsViewModel) {
        self.settings = settings
    }

    func startNewGame(opponentCount: Int) {
        if mode == .online { onlineDelegate?.gameViewModelDidRequestQuit(self) }
        returnToMenu()
        activeRuleSet = settings?.ruleSet ?? .official
        clearSavedGame()
        let clamped = max(1, min(9, opponentCount))
        var newPlayers = [Player(name: L.t("player.you"), kind: .human)]
        for i in 1...clamped {
            newPlayers.append(Player(name: String(format: L.t("player.opponent"), i), kind: .ai))
        }
        players = newPlayers
        gameWinnerID = nil
        startNewRound()
    }

    func resumeSavedGame() {
        guard let saved = GameSaveStore.load() else {
            hasSavedGame = false
            return
        }
        returnToMenu()
        activeRuleSet = saved.ruleSet ?? settings?.ruleSet ?? .official
        drawnCardToPlayID = saved.drawnCardToPlayID
        players = Self.relocalizedNames(saved.players)
        deck = saved.deck
        currentPlayerIndex = saved.currentPlayerIndex
        direction = saved.direction
        pendingDrawStack = saved.pendingDrawStack
        pendingUnoCatch = saved.pendingUnoCatch
        pendingWildDraw4Challenge = saved.pendingWildDraw4Challenge
        pendingWildDrawFourHadMatchingColor = saved.pendingWildHadMatchingColor
        roundWinnerID = saved.roundWinnerID
        roundFinishOrder = saved.roundFinishOrder
        gameWinnerID = saved.gameWinnerID
        lastRoundPoints = saved.lastRoundPoints ?? 0
        justDrawnCard = nil
        phase = saved.phase == .dealing ? .playing : (saved.phase ?? .playing)
        if case .choosingColor = phase { pendingWildPlayerIndex = currentPlayerIndex }
        resumeTurnWork()
    }

    /// Local seat names are generated in the language active when the game began; Settings can
    /// only change the language from the menu, so renaming on resume keeps every label current.
    private static func relocalizedNames(_ players: [Player]) -> [Player] {
        var aiNumber = 0
        return players.map { player in
            var renamed = player
            if player.isAI {
                aiNumber += 1
                renamed.name = String(format: L.t("player.opponent"), aiNumber)
            } else {
                renamed.name = L.t("player.you")
            }
            return renamed
        }
    }

    func quitToMenu() {
        guard !isOnlineUpdatePending else { return }
        if mode == .online {
            onlineDelegate?.gameViewModelDidRequestQuit(self)
        } else {
            saveProgressIfActive()
        }
        returnToMenu()
    }

    func saveProgressIfActive() {
        guard mode == .local, phase != .menu, !players.isEmpty else { return }
        // A finished game has nothing left to resume: keeping it would offer "Continue" on the
        // menu only to land back on the final screen.
        guard phase != .gameEnd else {
            clearSavedGame()
            return
        }
        let save = SavedGame(
            players: players,
            deck: deck,
            currentPlayerIndex: currentPlayerIndex,
            direction: direction,
            pendingDrawStack: pendingDrawStack,
            roundFinishOrder: roundFinishOrder,
            drawnCardToPlayID: drawnCardToPlayID,
            phase: phase,
            ruleSet: activeRuleSet ?? settings?.ruleSet ?? .official,
            pendingUnoCatch: pendingUnoCatch,
            pendingWildDraw4Challenge: pendingWildDraw4Challenge,
            pendingWildHadMatchingColor: pendingWildDrawFourHadMatchingColor,
            roundWinnerID: roundWinnerID,
            gameWinnerID: gameWinnerID,
            lastRoundPoints: lastRoundPoints
        )
        GameSaveStore.save(save)
        hasSavedGame = true
    }

    func clearSavedGame() {
        GameSaveStore.clear()
        hasSavedGame = false
    }

    /// Routes post-mutation bookkeeping by mode: local games persist to disk and, if it's now
    /// an AI seat's turn, advance it; online games instead hand the new state to GameKit via
    /// the delegate. Consolidating this in one place keeps local-mode behavior byte-for-byte
    /// identical to before online support was added.
    func afterTurnMutation() {
        switch mode {
        case .local:
            saveProgressIfActive()
            if pendingWildDraw4Challenge != nil {
                resolveWildDraw4ChallengeIfAIVictim()
            } else {
                advanceIfAITurn()
            }
        case .online:
            onlineDelegate?.gameViewModelDidUpdateOnlineState(self)
        }
    }

    func syncProgress() {
        switch mode {
        case .local:
            saveProgressIfActive()
        case .online:
            onlineDelegate?.gameViewModelDidUpdateOnlineState(self)
        }
    }

    func setSuspended(_ suspended: Bool) {
        guard isSuspended != suspended else { return }
        isSuspended = suspended
        if suspended {
            turnWorkItem?.cancel()
            isAIThinking = false
            saveProgressIfActive()
        } else {
            if phase == .dealing {
                phase = .playing
                afterTurnMutation()
            } else {
                resumeTurnWork()
            }
        }
    }

    private func resumeTurnWork() {
        guard !isSuspended, phase == .playing else { return }
        if pendingWildDraw4Challenge != nil { resolveWildDraw4ChallengeIfAIVictim() }
        else { advanceIfAITurn() }
    }

    func startNewRound() {
        turnWorkItem?.cancel()
        drawnCardToPlayID = nil
        justDrawnCard = nil
        isAIThinking = false
        pendingWildPlayerIndex = nil
        pendingWildDrawFourHadMatchingColor = nil
        deck = Deck()
        direction = .clockwise
        pendingUnoCatch = nil
        pendingWildDraw4Challenge = nil
        pendingDrawStack = 0
        roundWinnerID = nil
        roundFinishOrder = []
        for i in players.indices {
            players[i].hand = []
            players[i].hasCalledUno = false
        }
        phase = .dealing

        var mutableDeck = deck
        for _ in 0..<7 {
            for i in players.indices {
                if let card = mutableDeck.draw() {
                    players[i].hand.append(card)
                }
            }
        }
        var rejectedStarters: [Card] = []
        var starter = mutableDeck.draw()
        while let s = starter, s.value.isWild {
            rejectedStarters.append(s)
            starter = mutableDeck.draw()
        }
        if !rejectedStarters.isEmpty { mutableDeck.returnToDrawPile(rejectedStarters) }
        if let starter { mutableDeck.startDiscard(with: starter) }
        deck = mutableDeck
        for i in players.indices { players[i].hand.sortForDisplay() }
        currentPlayerIndex = 0

        if let starter {
            switch starter.value {
            case .skip:
                currentPlayerIndex = nextIndex(from: 0)
            case .reverse:
                direction.toggle()
                // House rule: same as a Reverse played mid-round — with only 2 players
                // this acts as a Skip, and with 3+ the dealer (player 0) is skipped so
                // the next player in the new (counter-clockwise) direction goes first.
                currentPlayerIndex = nextIndex(from: 0)
            case .drawTwo:
                forceDraw(count: 2, onPlayerIndex: 0)
                currentPlayerIndex = nextIndex(from: 0)
            default:
                break
            }
        }

        let work = DispatchWorkItem { [weak self] in
            guard let self, self.phase == .dealing else { return }
            self.phase = .playing
            self.afterTurnMutation()
        }
        turnWorkItem = work
        saveProgressIfActive()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.3, execute: work)
    }

    // MARK: - Playing cards

    func humanPlay(_ card: Card) {
        guard canLocalPlayerPlay(card) else { return }
        attemptPlay(card, playerIndex: currentPlayerIndex)
    }

    func attemptPlay(_ card: Card, playerIndex: Int) {
        guard phase == .playing, !isSuspended, !isOnlineUpdatePending,
              pendingWildDraw4Challenge == nil, playerIndex == currentPlayerIndex,
              players.indices.contains(playerIndex) else { return }
        if let drawnCardToPlayID, drawnCardToPlayID != card.id { return }
        guard let top = topCard else { return }
        guard let handIndex = players[playerIndex].hand.firstIndex(where: { $0.id == card.id }) else { return }

        // Online seats stay restricted to legal Wild Draw Fours (challenges are not synced). In a
        // local Official game any seat may play an "illegal" one, the human by choice and the AI
        // as an occasional bluff, and the victim may challenge it; see `PendingWildDraw4Challenge`.
        let restrictWildDrawFour = mode == .online && enforceWildDrawFourRestriction

        // Facing an active house-rule stack, only another +2/+4 may answer — its color
        // doesn't need to match, it just needs to be a Draw Two or Wild Draw Four.
        let isLegal = pendingDrawStack > 0
            ? card.value.drawPenaltyAmount != nil
            : card.canPlay(on: top, hand: players[playerIndex].hand, enforceWildDrawFourRestriction: restrictWildDrawFour)
        guard isLegal else {
            if !players[playerIndex].isAI { hapticError(); showToast(L.t("game.invalidMove")) }
            return
        }

        closeUnoCatchWindowIfBlocking(playerIndex)

        // Captured before the card leaves the hand and before its own color choice overwrites
        // `topCard.effectiveColor` — this is the ground truth a later challenge checks against.
        // Stashed on the instance (rather than threaded through finalizePlay/applyEffectAndAdvance)
        // because a human Wild's color choice happens asynchronously via `chooseWildColor`.
        pendingWildDrawFourHadMatchingColor = (card.value == .wildDrawFour && !houseRulesActive && mode != .online)
            ? !Card.wildDrawFourWasLegal(hand: players[playerIndex].hand, activeColor: top.effectiveColor)
            : nil

        drawnCardToPlayID = nil
        var playedCard = players[playerIndex].hand.remove(at: handIndex)
        if playerIndex == localViewPlayerIndex { hapticPlay() }
        playCardSound()

        if playedCard.value.isWild {
            if players[playerIndex].isAI {
                let color = AIStrategy.chooseColor(hand: players[playerIndex].hand, excluding: playedCard, difficulty: aiDifficulty)
                playedCard.chosenColor = color
                finalizePlay(playedCard, playerIndex: playerIndex)
            } else {
                phase = .choosingColor(pendingCard: playedCard)
                pendingWildPlayerIndex = playerIndex
                saveProgressIfActive()
                return
            }
        } else {
            finalizePlay(playedCard, playerIndex: playerIndex)
        }
    }

    private var pendingWildPlayerIndex: Int?
    private var pendingWildDrawFourHadMatchingColor: Bool?

    func chooseWildColor(_ color: CardColor) {
        guard color != .wild, case .choosingColor(var card) = phase, let idx = pendingWildPlayerIndex else { return }
        card.chosenColor = color
        pendingWildPlayerIndex = nil
        phase = .playing
        finalizePlay(card, playerIndex: idx)
    }

    private func finalizePlay(_ card: Card, playerIndex: Int) {
        guard players.indices.contains(playerIndex) else { return }
        deck.discard(card)

        if players[playerIndex].hand.count == 1 {
            if players[playerIndex].isAI {
                players[playerIndex].hasCalledUno = AIStrategy.shouldCallUnoImmediately(difficulty: aiDifficulty)
                if !players[playerIndex].hasCalledUno {
                    // `blockingPlayerIndex` is provisional here — `applyEffectAndAdvance` overwrites
                    // it with the real next seat once the card's effect has moved the turn.
                    pendingUnoCatch = PendingUnoCatch(playerID: players[playerIndex].id, blockingPlayerIndex: playerIndex)
                }
            } else if mode == .online {
                // A turn-based handoff cannot accept an out-of-turn UNO button update.
                players[playerIndex].hasCalledUno = true
            } else {
                pendingUnoCatch = PendingUnoCatch(playerID: players[playerIndex].id, blockingPlayerIndex: playerIndex)
            }
        }

        if players[playerIndex].hand.isEmpty {
            handlePlayerFinished(playerIndex: playerIndex, playedCard: card)
            return
        }

        applyEffectAndAdvance(of: card, from: playerIndex)
    }

    /// Official/online: the round ends the instant a hand empties. House Rules: the finisher
    /// takes their placement and leaves the rotation, but the round keeps going — still applying
    /// the card's effect (Skip/Reverse/+2/+4) among the remaining active players — until only
    /// one player still holds cards.
    private func handlePlayerFinished(playerIndex: Int, playedCard: Card) {
        guard players.indices.contains(playerIndex) else { return }
        guard playUntilOnePlayerRemains else {
            // The final penalty is drawn before scoring the opponents' hands.
            if let amount = playedCard.value.drawPenaltyAmount {
                forceDraw(count: amount, onPlayerIndex: nextIndex(from: playerIndex))
            }
            endRound(winnerIndex: playerIndex)
            return
        }
        let finishedID = players[playerIndex].id
        if !roundFinishOrder.contains(finishedID) {
            roundFinishOrder.append(finishedID)
        }
        if activePlayerIndices().count <= 1 {
            let amount = pendingDrawStack + (playedCard.value.drawPenaltyAmount ?? 0)
            if amount > 0, let last = activePlayerIndices().first { forceDraw(count: amount, onPlayerIndex: last) }
            pendingDrawStack = 0
            finishHouseRulesRound()
            return
        }
        applyEffectAndAdvance(of: playedCard, from: playerIndex)
    }

    /// Concludes a House Rules round once only one player still holds cards: the round winner
    /// is whoever finished first, scored the same as always against everyone else's final hands
    /// (which is equivalent to just the last remaining player's hand, since everyone else is empty).
    private func finishHouseRulesRound() {
        guard let winnerID = roundFinishOrder.first, let winnerIndex = players.firstIndex(where: { $0.id == winnerID }) else { return }
        endRound(winnerIndex: winnerIndex)
    }

    private func applyEffectAndAdvance(of card: Card, from playerIndex: Int) {
        guard players.indices.contains(playerIndex) else { return }
        switch card.value {
        case .skip:
            advanceTurn(steps: 2, from: playerIndex)
        case .reverse:
            direction.toggle()
            advanceTurn(steps: activePlayerIndices().count == 2 ? 2 : 1, from: playerIndex)
        case .drawTwo, .wildDrawFour:
            let amount = card.value.drawPenaltyAmount ?? 0
            if houseRulesActive {
                // Accumulate onto any pending stack rather than resolving it immediately,
                // so the next player gets the chance to answer with another +2/+4.
                pendingDrawStack += amount
                advanceTurn(steps: 1, from: playerIndex)
                showToast(String(format: L.t("game.stackPending"), pendingDrawStack))
            } else {
                advanceTurn(steps: 1, from: playerIndex)
                if card.value == .wildDrawFour, let hadMatchingColor = pendingWildDrawFourHadMatchingColor {
                    // Open the challenge instead of resolving immediately — the victim (current
                    // player, just advanced to) decides via `resolveWildDraw4Challenge`, routed
                    // from `afterTurnMutation` below rather than a normal AI/local turn.
                    pendingWildDraw4Challenge = PendingWildDraw4Challenge(
                        playerIndex: playerIndex, victimIndex: currentPlayerIndex, hadMatchingColor: hadMatchingColor
                    )
                    pendingWildDrawFourHadMatchingColor = nil
                } else {
                    forceDraw(count: amount, onPlayerIndex: currentPlayerIndex)
                    advanceTurn(steps: 1, from: currentPlayerIndex)
                }
            }
        default:
            advanceTurn(steps: 1, from: playerIndex)
        }
        // The UNO catch window (if this play just opened one) closes the moment the seat that's
        // now current takes its own action — never a fixed clock, per official rules ("before the
        // next turn begins").
        if pendingUnoCatch != nil { pendingUnoCatch?.blockingPlayerIndex = currentPlayerIndex }
        afterTurnMutation()
    }

    func forceDraw(count: Int, onPlayerIndex: Int) {
        guard players.indices.contains(onPlayerIndex) else { return }
        for _ in 0..<count {
            guard deck.canDraw, let c = deck.draw() else {
                showToast(L.t("game.deckExhausted"))
                break
            }
            players[onPlayerIndex].hand.append(c)
        }
        players[onPlayerIndex].hand.sortForDisplay()
        if players[onPlayerIndex].hand.count > 1 { players[onPlayerIndex].hasCalledUno = false }
    }

    func advanceTurn(steps: Int, from index: Int) {
        guard !players.isEmpty else { return }
        var newIndex = index
        for _ in 0..<steps {
            newIndex = nextIndex(from: newIndex)
        }
        currentPlayerIndex = newIndex
    }

    /// Steps to the next seat in turn order; under the House Rules "last player standing"
    /// variant this skips seats already recorded in `roundFinishOrder`. The `attempts` guard
    /// bounds the loop to one lap so a corrupt/edge state can never spin forever.
    private func nextIndex(from index: Int) -> Int {
        let count = players.count
        guard count > 0 else { return 0 }
        var newIndex = index
        var attempts = 0
        repeat {
            newIndex = (newIndex + direction.rawValue + count) % count
            attempts += 1
        } while playUntilOnePlayerRemains && roundFinishOrder.contains(players[newIndex].id) && attempts <= count
        return newIndex
    }

    // MARK: - Drawing

    func humanDraw() {
        guard isLocalTurn, phase == .playing, !isOnlineUpdatePending, !isSuspended, currentPlayer != nil, pendingWildDraw4Challenge == nil else { return }
        guard drawnCardToPlayID == nil else { return }
        drawForCurrentPlayer()
    }

    func drawForCurrentPlayer() {
        guard phase == .playing, !isSuspended, !isOnlineUpdatePending,
              pendingWildDraw4Challenge == nil, drawnCardToPlayID == nil,
              players.indices.contains(currentPlayerIndex) else { return }
        closeUnoCatchWindowIfBlocking(currentPlayerIndex)
        if pendingDrawStack > 0 {
            drawPendingStack()
            return
        }
        // House rules: keep drawing until a legally-playable card turns up (a Wild always
        // counts). Official rules always draw exactly one card, unchanged.
        let keepDrawingUntilPlayable = houseRulesActive
        var lastDrawn: Card?
        repeat {
            guard deck.canDraw, let card = deck.draw() else { break }
            players[currentPlayerIndex].hand.append(card)
            lastDrawn = card
        } while keepDrawingUntilPlayable && !(topCard.map { lastDrawn!.canPlay(on: $0) } ?? false)

        guard let card = lastDrawn else {
            showToast(L.t("game.deckExhausted"))
            advanceTurn(steps: 1, from: currentPlayerIndex)
            afterTurnMutation()
            return
        }
        players[currentPlayerIndex].hand.sortForDisplay()
        players[currentPlayerIndex].hasCalledUno = false
        if currentPlayerIndex == localViewPlayerIndex { hapticPlay() }
        playDrawSound()
        justDrawnCard = card
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            guard let self, self.justDrawnCard?.id == card.id else { return }
            self.justDrawnCard = nil
        }
        if let top = topCard,
           card.canPlay(on: top, hand: players[currentPlayerIndex].hand, enforceWildDrawFourRestriction: enforceWildDrawFourRestriction) {
            if players[currentPlayerIndex].isAI {
                attemptPlay(card, playerIndex: currentPlayerIndex)
            } else {
                drawnCardToPlayID = card.id
                syncProgress()
            }
        } else {
            advanceTurn(steps: 1, from: currentPlayerIndex)
            afterTurnMutation()
        }
    }

    /// Resolves an active house-rule stack for the current player: they had no +2/+4 to
    /// answer with, so they take the whole accumulated pile in one safe (reshuffle-aware) draw.
    private func drawPendingStack() {
        guard players.indices.contains(currentPlayerIndex) else { return }
        let amount = pendingDrawStack
        pendingDrawStack = 0
        forceDraw(count: amount, onPlayerIndex: currentPlayerIndex)
        if currentPlayerIndex == localViewPlayerIndex { hapticError() }
        showToast(String(format: L.t("game.stackDrawn"), amount))
        advanceTurn(steps: 1, from: currentPlayerIndex)
        afterTurnMutation()
    }
}
