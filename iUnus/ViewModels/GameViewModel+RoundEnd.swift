import Foundation

// MARK: - Round / game end

extension GameViewModel {
    func endRound(winnerIndex: Int) {
        guard phase == .playing, players.indices.contains(winnerIndex) else { return }
        turnWorkItem?.cancel()
        isAIThinking = false
        pendingUnoCatch = nil
        pendingWildDraw4Challenge = nil
        roundWinnerID = players[winnerIndex].id

        // Online matches use official rules only and are decided by the first round, rather
        // than local mode's running score race to `targetScore` across multiple rounds.
        if mode == .online {
            gameWinnerID = players[winnerIndex].id
            phase = .gameEnd
            if winnerIndex == localViewPlayerIndex { hapticSuccess() }
            onlineDelegate?.gameViewModelDidEndGame(self, winnerIndex: winnerIndex)
            return
        }

        var points = 0
        for (i, p) in players.enumerated() where i != winnerIndex {
            points += p.hand.reduce(0) { $0 + $1.value.scoreValue }
        }
        lastRoundPoints = points
        players[winnerIndex].totalScore += points
        phase = .roundEnd
        if winnerIndex == localViewPlayerIndex { hapticSuccess() }

        if players[winnerIndex].totalScore >= Self.targetScore {
            gameWinnerID = players[winnerIndex].id
            playWinSound()
            recordMatchStats(winnerIndex: winnerIndex)
        }
        saveProgressIfActive()
    }

    private func recordMatchStats(winnerIndex: Int) {
        guard let human = humanPlayer else { return }
        let humanWon = players[winnerIndex].id == human.id
        MatchStatsStore.shared.recordGameEnd(humanWon: humanWon, humanScore: human.totalScore)
    }

    func continueAfterRound() {
        guard phase == .roundEnd else { return }
        if gameWinnerID != nil {
            phase = .gameEnd
            clearSavedGame()
        } else {
            startNewRound()
        }
    }

    func returnToMenu() {
        turnWorkItem?.cancel()
        isAIThinking = false
        drawnCardToPlayID = nil
        justDrawnCard = nil
        pendingUnoCatch = nil
        pendingWildDraw4Challenge = nil
        toastWorkItem?.cancel()
        toastMessage = nil
        isOnlineUpdatePending = false
        isSuspended = false
        activeRuleSet = nil
        roundFinishOrder = []
        phase = .menu
        players = []
        gameWinnerID = nil
        mode = .local
        onlineLocalPlayerID = nil
        onlineParticipantMapping = [:]
        onlineDelegate = nil
    }
}
