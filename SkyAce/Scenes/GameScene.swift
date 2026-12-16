import SpriteKit

/// The main gameplay scene. Runs one `Challenge` to completion.
///
/// World layout:
///   - zPosition -100..-50 — parallax backgrounds (sky, distant/foreground clouds).
///   - zPosition    0..10  — gameplay nodes (plane, coins, obstacles).
///   - The HUD lives on `cameraNode` (zPosition 100+) so it doesn't scroll.
final class GameScene: SKScene, SKPhysicsContactDelegate {

    // MARK: - Inputs
    private let challenge: Challenge
    private let state: GameState

    // MARK: - World nodes
    private let worldNode   = SKNode()          // gameplay layer
    private let hudNode     = SKNode()          // camera-attached HUD
    private let cameraRoot  = SKCameraNode()

    // Parallax layers
    private var bgGradient: SKSpriteNode!
    private var distantCloudLayer  = SKNode()
    private var nearCloudLayer     = SKNode()

    // Off-screen physics walls so the plane can't fly past the top/bottom of
    // the scene. Tracked so iPad rotation (SKY-55) can reposition them onto
    // the new screen edges without leaving stale colliders behind.
    private var topBoundary: SKNode?
    private var bottomBoundary: SKNode?

    // Gameplay
    private var plane: PlaneNode!

    // Spawn control. These hold `state.elapsedTime` (run time, which stops
    // while paused) at the last spawn of each kind — not the wall clock. On
    // the wall clock a pause used up the whole interval, so resuming spawned
    // an obstacle right behind the frozen one already on screen (SKY-130).
    // They start at -infinity so the first tick of a run spawns immediately.
    private var lastObstacleSpawn: TimeInterval = -.infinity
    private var lastCoinSpawn: TimeInterval = -.infinity
    private var lastPatternSpawn: TimeInterval = -.infinity
    private var lastUpdateTime: TimeInterval = 0
    private var obstaclePatternIndex = 0
    /// The gap center Y of the most recently spawned obstacle pair. Coin
    /// lines in `obstacleCourse` mode align to this so collecting them
    /// doesn't force the plane into a pillar.
    private var lastObstacleGapY: CGFloat?

    // Big-ring spawn control (SKY-63). Obstacle-bearing modes pace rings by
    // obstacle count; time-trial (no obstacles) paces them on a timer. Once a
    // ring is "due" it's emitted as soon as its entry column is clear of
    // pillars, so a tight-gap level can't silently starve the mechanic.
    private var obstaclesSinceBigRing = 0
    private var nextBigRingObstacleTarget = 0
    private var nextBigRingTimeTrialTime: TimeInterval = 0
    private var bigRingDue = false

    // Finish line — scheduled once per run; tracked so we can stop spawning
    // hazards/coins on its approach and route the cross through didBegin.
    private var finishLineNode: FinishLineNode?
    private var finishLineSpawnTime: TimeInterval = .infinity

    // Input
    private var isTouchingScreen = false

    // Ability (SKY-66). The button + charge/cooldown indicator is only built
    // for planes with an *active* ability; passives apply silently via the
    // plane node / coin-magnet pull. Charges/cooldown are driven by SKAction
    // sequences that flip the button's visual state.
    private var abilityButton: AbilityButtonNode?
    private var abilityChargesRemaining = 0
    /// Scene-owned mirror of the active-ability button's visual state. Survives
    /// HUD rebuilds (the button is recreated on rotation / inset changes) so an
    /// in-flight active window (e.g. Ghost Mode) is restored instead of reading
    /// as `.ready`, and so fire handlers can gate re-fires on the true state.
    private var abilityState: AbilityButtonNode.State = .ready
    /// True while a Coin Magnet pulse (Night Hawk, SKY-119) is pulling coins.
    /// The pull runs each frame in `update()` only while this is set; an
    /// SKAction opens the window on fire and closes it after the ability's
    /// duration. Lives on the scene so a mid-window HUD rebuild keeps pulling.
    private var isMagnetActive = false

    // HUD
    private var coinLabel: CoinAmountNode!
    private var coinPillBG: SKShapeNode!
    private var missionTitleLabel: SKLabelNode!
    private var progressBarFill: SKShapeNode!
    private var progressBarBG:   SKShapeNode!
    private var progressLabel:   SKLabelNode!
    private var pauseButton:     SKNode!
    private var armorBadge: SKLabelNode?

    // Big-ring streak indicator (SKY-63). Optional — rebuilt with the HUD and
    // hidden while the streak is 0, so callers must nil-check.
    private var streakPillBG: SKShapeNode?
    private var streakIcon: SKNode?
    private var streakLabel: SKLabelNode?

    /// Top safe-area inset (Dynamic Island / notch) pushed in by
    /// `GameViewController` once layout settles; keeps the centered pause
    /// button clear of the island. See `pauseButtonY()`.
    private var topSafeInset: CGFloat = 0

    // Pause overlay state
    private var pauseOverlay: SKNode?

    // End-of-run flag so we can ignore contacts after a result.
    private var runHasFinished = false

    /// SKY-134: coins picked up this run that are not yet in the saved
    /// balance. Pickups only add to this counter; `bankCoins()` writes it to
    /// `ProgressManager` once at each point where the run can end or be left.
    private var unbankedCoins = 0

    /// SKY-75: seconds of `timeRemaining` at which the time-trial timer
    /// warning loop kicks in. 10s leaves a clear "last seconds" band on the
    /// 45s timeTrialDuration without feeling premature.
    private static let timerWarningThreshold: TimeInterval = 10
    /// Latched once the timer-warning loop has been started for this run so
    /// it isn't restarted every frame.
    private var timerWarningActive = false

    /// Longest single frame `update()` will credit to the run (SKY-129).
    /// `currentTime` keeps advancing while SpriteKit isn't calling `update()`
    /// (app inactive, a long hitch), so an unclamped delta would add all of
    /// that time to the run in one frame — ending a time trial as an instant
    /// win or jumping straight to the finish line. Loose enough that a real
    /// slow frame still counts in full.
    private static let maxFrameDelta: TimeInterval = 0.1

    // MARK: - Init

    init(size: CGSize, challenge: Challenge) {
        self.challenge = challenge
        self.state = GameState(challenge: challenge)
        super.init(size: size)
    }

    required init?(coder aDecoder: NSCoder) { fatalError() }

    // MARK: - Lifecycle

    override func didMove(to view: SKView) {
        backgroundColor = SkyColors.skPrimaryContainer
        physicsWorld.gravity = CGVector(dx: 0, dy: PlaneNode.gravity)
        physicsWorld.contactDelegate = self
        SkyHaptics.prepare()

        addChild(worldNode)
        setupCamera()
        buildParallaxBackground()
        buildBoundaries()
        buildPlane()
        // Abilities (SKY-66): active-ability charges are primed here so the HUD
        // button builds in the right state. Quick Climb (SKY-117) resets to its
        // full use count on every level start because each level is a fresh scene.
        abilityChargesRemaining = plane.ability.charges
        buildHUD()
        buildStartHint()
        scheduleFinishLine()

        // Big rings (SKY-63): prime the first spawn target for obstacle-paced
        // modes and the lead-in delay for the time-trial timer.
        nextBigRingObstacleTarget = Int.random(
            in: GameScene.bigRingMinObstacleGap...GameScene.bigRingMaxObstacleGap
        )
        nextBigRingTimeTrialTime = GameScene.bigRingTimeTrialFirstDelay

        // SKY-75: engine ambience runs alongside the gameplay music. Played
        // from the AudioManager engine slot so it coexists with the music
        // track instead of replacing it.
        AudioManager.shared.playEngineLoop(
            SkyEngineLoop.filename(forPlaneID: ProgressManager.shared.selectedPlaneID)
        )

        // SKY-129: pause the run whenever the app stops being active (home
        // gesture, incoming call, Control Center, notification shade) so the
        // player comes back to the pause overlay instead of live flight.
        // Registered here and removed in `willMove(from:)`.
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(pauseForAppInactive),
            name: UIApplication.willResignActiveNotification,
            object: nil
        )
    }

    // Stop the engine loop on any scene exit (results, map, restart). The
    // dedicated engine player would otherwise keep looping under the next
    // scene's music until the player's next gameplay run replaced it.
    override func willMove(from view: SKView) {
        super.willMove(from: view)
        // SKY-134: last-chance save for any exit path (results, map, restart).
        bankCoins()
        AudioManager.shared.stopEngineLoop()
        AudioManager.shared.stopLoopingSFX()
        NotificationCenter.default.removeObserver(
            self,
            name: UIApplication.willResignActiveNotification,
            object: nil
        )
    }

    // SKY-55: iPad rotation. Unlike menu scenes we can't rebuild from scratch
    // — the player's mid-flight state (coins collected, timer, armor, plane
    // position relative to the next obstacle) lives in `state` and on the
    // plane node. Relayout in place: re-anchor the camera, resize the
    // background gradient, reposition the boundary colliders onto the new
    // edges, rebuild the camera-attached HUD against the new corners, and
    // clamp the plane back to its target horizontal lane. In-flight obstacles
    // and coins keep their existing scroll actions and slide off naturally.
    override func didChangeSize(_ oldSize: CGSize) {
        super.didChangeSize(oldSize)
        guard view != nil, oldSize != .zero, oldSize != size, worldNode.parent != nil else { return }

        cameraRoot.position = CGPoint(x: size.width / 2, y: size.height / 2)

        if let bg = bgGradient {
            bg.texture = SKGradientBackgroundNode.gradientTexture(
                size: size,
                top: SkyColors.skPrimary,
                bottom: SkyColors.skPrimaryContainer
            )
            bg.size = size
        }

        buildBoundaries()

        // The "Tap & hold to fly" hint is positioned at launch-time width and
        // self-removes after ~3s; drop it here so it doesn't linger off-center.
        children.filter { $0.name == "startHint" }.forEach { $0.removeFromParent() }

        // Rebuild HUD: every coin pill / mission card / pause button position
        // is keyed off scene size. The HUD lives inside cameraRoot so the
        // worldNode-attached gameplay state isn't touched.
        hudNode.removeAllChildren()
        armorBadge = nil
        abilityButton = nil
        clearStreakIndicatorRefs()
        buildHUD()

        // Pause overlay's dim sprite is sized to the old scene; rebuild it.
        if pauseOverlay != nil {
            pauseOverlay?.removeFromParent()
            pauseOverlay = nil
            showPauseOverlay()
        }

        // The plane drifts back to its target lane on its own (see update()),
        // but we also clamp Y immediately so it can't end up outside the new
        // top/bottom boundaries.
        if plane != nil {
            plane.position.x = size.width * 0.25
            plane.position.y = max(40, min(size.height - 40, plane.position.y))
        }
    }

    // MARK: - Setup

    private func setupCamera() {
        cameraRoot.position = CGPoint(x: size.width / 2, y: size.height / 2)
        addChild(cameraRoot)
        camera = cameraRoot

        cameraRoot.addChild(hudNode)
    }

    private func buildParallaxBackground() {
        let texture = SKGradientBackgroundNode.gradientTexture(
            size: size,
            top: SkyColors.skPrimary,
            bottom: SkyColors.skPrimaryContainer
        )
        bgGradient = SKSpriteNode(texture: texture, size: size)
        bgGradient.anchorPoint = .zero
        bgGradient.position = .zero
        bgGradient.zPosition = -100
        worldNode.addChild(bgGradient)

        distantCloudLayer.zPosition = -80
        worldNode.addChild(distantCloudLayer)
        nearCloudLayer.zPosition = -40
        worldNode.addChild(nearCloudLayer)

        for _ in 0..<8 {
            let cloud = MenuCloud()
            cloud.setScale(CGFloat.random(in: 0.6...0.9))
            cloud.alpha = 0.7
            cloud.position = CGPoint(
                x: CGFloat.random(in: 0...size.width),
                y: CGFloat.random(in: size.height * 0.5...size.height * 0.95)
            )
            distantCloudLayer.addChild(cloud)
        }

        for _ in 0..<5 {
            let cloud = MenuCloud()
            cloud.setScale(CGFloat.random(in: 0.9...1.2))
            cloud.alpha = 0.85
            cloud.position = CGPoint(
                x: CGFloat.random(in: 0...size.width),
                y: CGFloat.random(in: size.height * 0.2...size.height * 0.5)
            )
            nearCloudLayer.addChild(cloud)
        }
    }

    /// Invisible top/bottom walls so the plane can't fly off-screen. Replaces
    /// any existing walls so iPad rotation (SKY-55) can reposition them onto
    /// the new screen edges.
    private func buildBoundaries() {
        topBoundary?.removeFromParent()
        bottomBoundary?.removeFromParent()

        let top = SKNode()
        top.position = CGPoint(x: size.width / 2, y: size.height + 10)
        let topBody = SKPhysicsBody(rectangleOf: CGSize(width: size.width, height: 20))
        topBody.isDynamic = false
        topBody.categoryBitMask = PhysicsCategory.boundary
        topBody.contactTestBitMask = PhysicsCategory.plane
        topBody.collisionBitMask = 0
        top.physicsBody = topBody
        worldNode.addChild(top)
        topBoundary = top

        let bottom = SKNode()
        bottom.position = CGPoint(x: size.width / 2, y: -10)
        let bottomBody = SKPhysicsBody(rectangleOf: CGSize(width: size.width, height: 20))
        bottomBody.isDynamic = false
        bottomBody.categoryBitMask = PhysicsCategory.boundary
        bottomBody.contactTestBitMask = PhysicsCategory.plane
        bottomBody.collisionBitMask = 0
        bottom.physicsBody = bottomBody
        worldNode.addChild(bottom)
        bottomBoundary = bottom
    }

    private func buildPlane() {
        // Mission mode uses a 1.4x visual scale — lands the plane's rendered
        // height at ~26% of the easiest obstacle gap (240pt at L1). At the
        // narrowest late-game gap (112pt at L10) the visual fills ~56% of
        // the gap, but the unchanged 54x27 hitbox stays at ~24% of it so
        // collisions remain fair.
        plane = PlaneNode(planeID: ProgressManager.shared.selectedPlaneID, visualScale: 1.4)
        plane.position = CGPoint(x: size.width * 0.25, y: size.height / 2)
        plane.zPosition = 10
        worldNode.addChild(plane)
    }

    // MARK: - HUD

    /// Builds the camera-attached HUD: the top-left coin pill (+ optional armor
    /// badge), the top-right mission / progress card, and the centered pause
    /// button. The whole top row is anchored below the top safe-area inset so it
    /// clears the Dynamic Island / notch. Called on first present and rebuilt by
    /// `didChangeSize` (rotation) and `applyTopSafeInset` (late inset arrival).
    private func buildHUD() {
        // Drop the whole top HUD row below the top safe-area inset so the coin
        // pill, armor badge, and mission card clear the Dynamic Island / notch
        // (SKY-105). Mirrors `pauseButtonY()` and the `size.height - inset - …`
        // convention used by the menu-style scenes (SKY-104). On devices with
        // no inset (status bar is hidden, so iPhone SE / non-notched report 0)
        // `safeTop` is 0 and the row keeps its original position — no regression.
        let safeTop = max(topSafeInset, view?.safeAreaInsets.top ?? 0)

        // Coin pill (top-left)
        let coinPillSize = CGSize(width: 110, height: 34)
        let pill = SKShapeNode(rectOf: coinPillSize, cornerRadius: 17)
        pill.fillColor = SkyColors.skTertiaryContainer
        pill.strokeColor = .clear
        pill.position = CGPoint(x: -size.width / 2 + coinPillSize.width / 2 + 14, y: size.height / 2 - safeTop - 34)
        pill.zPosition = 100
        hudNode.addChild(pill)
        coinPillBG = pill

        coinLabel = CoinAmountNode(
            amount: "0",
            fontName: SkyFonts.headlineName,
            fontSize: 15,
            color: SkyColors.skOnTertiaryContainer
        )
        coinLabel.position = pill.position
        coinLabel.zPosition = 101
        hudNode.addChild(coinLabel)

        // Armor badge — only shown if the player has armor.
        if state.hitsAllowed > 0 {
            let armor = SKLabelNode(text: "🛡 \(state.hitsRemaining)")
            armor.fontName = SkyFonts.headlineName
            armor.fontSize = 14
            armor.fontColor = SkyColors.skOnPrimary
            armor.verticalAlignmentMode = .center
            armor.horizontalAlignmentMode = .center
            armor.position = CGPoint(x: pill.position.x + 90, y: pill.position.y)
            armor.zPosition = 101
            hudNode.addChild(armor)
            armorBadge = armor
        }

        // Big-ring streak indicator (SKY-63), tucked under the coin pill. A gold
        // pill with a small ring glyph and the live streak count. Hidden while
        // the streak is 0 so it only appears once a run of rings is going;
        // `updateStreakIndicator` restores its visibility from `state` after
        // every HUD rebuild (rotation / inset changes).
        let streakPillSize = CGSize(width: 92, height: 30)
        let streakPill = SKShapeNode(rectOf: streakPillSize, cornerRadius: 15)
        streakPill.fillColor = SkyColors.skTertiaryContainer
        streakPill.strokeColor = .clear
        streakPill.position = CGPoint(
            x: -size.width / 2 + streakPillSize.width / 2 + 14,
            y: pill.position.y - 40
        )
        streakPill.zPosition = 100
        hudNode.addChild(streakPill)
        streakPillBG = streakPill

        let ringIconDiameter: CGFloat = 18
        let ringIcon: SKNode
        if let ringSprite = SkySprites.sprite(
            named: SkySprites.ring,
            size: CGSize(width: ringIconDiameter, height: ringIconDiameter)
        ) {
            ringIcon = ringSprite
        } else {
            let fallback = SKShapeNode(circleOfRadius: ringIconDiameter / 2)
            fallback.strokeColor = SkyColors.skOnTertiaryContainer
            fallback.lineWidth = 3
            fallback.fillColor = .clear
            ringIcon = fallback
        }
        ringIcon.position = CGPoint(x: streakPill.position.x - 22, y: streakPill.position.y)
        ringIcon.zPosition = 101
        hudNode.addChild(ringIcon)
        streakIcon = ringIcon

        let streak = SKLabelNode(text: "×0")
        streak.fontName = SkyFonts.headlineName
        streak.fontSize = 15
        streak.fontColor = SkyColors.skOnTertiaryContainer
        streak.verticalAlignmentMode = .center
        streak.horizontalAlignmentMode = .center
        streak.position = CGPoint(x: streakPill.position.x + 10, y: streakPill.position.y)
        streak.zPosition = 101
        hudNode.addChild(streak)
        streakLabel = streak

        updateStreakIndicator(pulse: false)

        // Mission info + progress bar (top-right)
        let missionCardSize = CGSize(width: 160, height: 54)
        let missionCard = SKShapeNode(rectOf: missionCardSize, cornerRadius: 18)
        missionCard.fillColor = SkyColors.skSurfaceContainerLowest.withAlphaComponent(0.92)
        missionCard.strokeColor = .clear
        missionCard.position = CGPoint(x: size.width / 2 - missionCardSize.width / 2 - 14, y: size.height / 2 - safeTop - 44)
        missionCard.zPosition = 100
        hudNode.addChild(missionCard)

        missionTitleLabel = SKLabelNode(text: challenge.name.uppercased())
        missionTitleLabel.fontName = SkyFonts.headlineName
        missionTitleLabel.fontSize = 11
        missionTitleLabel.fontColor = SkyColors.skOnSurface
        missionTitleLabel.horizontalAlignmentMode = .center
        missionTitleLabel.verticalAlignmentMode = .center
        missionTitleLabel.position = CGPoint(x: missionCard.position.x, y: missionCard.position.y + 12)
        missionTitleLabel.zPosition = 101
        hudNode.addChild(missionTitleLabel)

        let barBG = SKShapeNode(rectOf: CGSize(width: 130, height: 8), cornerRadius: 4)
        barBG.fillColor = SkyColors.skSurfaceContainer
        barBG.strokeColor = .clear
        barBG.position = CGPoint(x: missionCard.position.x, y: missionCard.position.y - 4)
        barBG.zPosition = 101
        hudNode.addChild(barBG)
        progressBarBG = barBG

        let fill = SKShapeNode(rectOf: CGSize(width: 2, height: 8), cornerRadius: 4)
        fill.fillColor = SkyColors.skPrimary
        fill.strokeColor = .clear
        fill.position = CGPoint(x: barBG.position.x - 65, y: barBG.position.y)
        fill.zPosition = 102
        hudNode.addChild(fill)
        progressBarFill = fill

        progressLabel = SKLabelNode(text: state.progressLabel)
        progressLabel.fontName = SkyFonts.bodyMediumName
        progressLabel.fontSize = 11
        progressLabel.fontColor = SkyColors.skOnSurfaceVariant
        progressLabel.horizontalAlignmentMode = .center
        progressLabel.verticalAlignmentMode = .center
        progressLabel.position = CGPoint(x: missionCard.position.x, y: missionCard.position.y - 18)
        progressLabel.zPosition = 101
        hudNode.addChild(progressLabel)

        // Pause button (top center). It sits below the top safe-area inset so
        // it clears the Dynamic Island / notch on iPhone; on iPad (no island)
        // the inset is small and it stays near the top edge.
        let pauseCenter = CGPoint(x: 0, y: pauseButtonY())
        let pauseBG = SKShapeNode(rectOf: CGSize(width: 46, height: 34), cornerRadius: 17)
        pauseBG.fillColor = SkyColors.skSurfaceContainerLowest.withAlphaComponent(0.92)
        pauseBG.strokeColor = .clear
        pauseBG.position = pauseCenter
        pauseBG.zPosition = 100
        pauseBG.name = "pauseButton"
        hudNode.addChild(pauseBG)

        let pauseLabel = SKLabelNode(text: "II")
        pauseLabel.fontName = SkyFonts.headlineName
        pauseLabel.fontSize = 14
        pauseLabel.fontColor = SkyColors.skOnSurface
        pauseLabel.verticalAlignmentMode = .center
        pauseLabel.horizontalAlignmentMode = .center
        pauseLabel.position = pauseCenter
        pauseLabel.zPosition = 101
        pauseLabel.name = "pauseButton"
        hudNode.addChild(pauseLabel)
        self.pauseButton = pauseBG

        buildAbilityButton()
    }

    /// Builds the bottom-right ability button for planes with an active ability
    /// (SKY-66). Passive planes get no button — their effect is felt, not
    /// tapped. Rebuilt with the rest of the HUD on rotation / inset changes, so
    /// its visual state is restored from the current charge/cooldown state.
    private func buildAbilityButton() {
        guard plane.ability.isActive else { return }

        let bottomInset = view?.safeAreaInsets.bottom ?? 0
        let button = AbilityButtonNode(emoji: plane.ability.iconEmoji) { [weak self] in
            self?.fireAbility()
        }
        button.position = CGPoint(
            x: size.width / 2 - 46,
            y: -size.height / 2 + bottomInset + 54
        )
        button.zPosition = 100
        hudNode.addChild(button)
        abilityButton = button

        // Charge-limited actives show their remaining-use counter on the button:
        // Quick Climb (SKY-117), Ghost Mode (SKY-118), and Coin Magnet (SKY-119).
        if plane.ability.kind == .quickClimb
            || plane.ability.kind == .ghostMode
            || plane.ability.kind == .coinMagnet {
            button.setUseCount(abilityChargesRemaining)
        }

        // Restore visual state after a mid-run HUD rebuild (rotation). An
        // in-flight burst / boost (`.active`) wins so it isn't masked by the
        // zero-charge `.spent` fallback for a one-shot mid-burst; otherwise a
        // used one-shot stays spent; otherwise mirror the scene-owned state
        // (`.ready` / `.cooldown`). The driving SKAction lives on the scene, so
        // it keeps advancing the state after the rebuild.
        if abilityState == .active {
            button.setState(.active)
        } else if plane.ability.charges > 0 && abilityChargesRemaining == 0 {
            button.setState(.spent)
        } else {
            button.setState(abilityState)
        }
    }

    /// Vertical center for the pause button, dropped below the top safe-area
    /// inset so the Dynamic Island / notch never covers it. The inset comes
    /// from the live view, or from the value `GameViewController` pushes once
    /// layout settles (whichever is larger), since `safeAreaInsets` can still
    /// be zero on the first HUD build.
    private func pauseButtonY() -> CGFloat {
        let safeTop = max(topSafeInset, view?.safeAreaInsets.top ?? 0)
        // The centered pause button must clear two things: the Dynamic Island
        // (the top safe-area inset) and the top HUD card row. The mission /
        // progress card (top-right) is itself dropped below the inset in
        // `buildHUD()`, so its bottom edge sits `safeTop + 71` below the top
        // (card center `safeTop + 44` + half-height 27). A pause button only
        // tucked under the island would still collide with it, so drop it below
        // the card bottom.
        let topRowBottom = safeTop + 71  // lowered mission card center (safeTop + 44) + half-height (27)
        let pauseHalfHeight: CGFloat = 17
        return size.height / 2 - max(safeTop, topRowBottom) - pauseHalfHeight - 8
    }

    /// Called by `GameViewController.viewSafeAreaInsetsDidChange` so the whole
    /// top HUD row settles below the Dynamic Island even when the first HUD
    /// build happened before the safe-area insets were known. The coin pill,
    /// armor badge, and mission card are all anchored off `safeTop` in
    /// `buildHUD()`, so rebuild the HUD against the now-known inset rather than
    /// nudging the pause button alone. Rehydrate the live progress bar / coin
    /// count immediately via `updateHUD()`: the per-frame `update()` is gated on
    /// `!state.isPaused`, so a rebuild while the pause overlay is up would
    /// otherwise leave the HUD showing build-time defaults until resume.
    func applyTopSafeInset(_ inset: CGFloat) {
        guard inset != topSafeInset else { return }
        topSafeInset = inset
        hudNode.removeAllChildren()
        armorBadge = nil
        abilityButton = nil
        clearStreakIndicatorRefs()
        buildHUD()
        updateHUD()
    }

    private func buildStartHint() {
        let hint = SKLabelNode(text: "Tap & hold to fly")
        hint.fontName = SkyFonts.headlineName
        hint.fontSize = 18
        hint.fontColor = SkyColors.skOnPrimary
        hint.position = CGPoint(x: size.width / 2, y: size.height * 0.35)
        hint.zPosition = 50
        hint.name = "startHint"
        addChild(hint)
        hint.run(SKAction.sequence([
            SKAction.wait(forDuration: 2.4),
            SKAction.fadeOut(withDuration: 0.6),
            SKAction.removeFromParent()
        ]))
    }

    // MARK: - Update

    override func update(_ currentTime: TimeInterval) {
        let delta: TimeInterval
        if lastUpdateTime == 0 {
            delta = 0
        } else {
            delta = min(currentTime - lastUpdateTime, GameScene.maxFrameDelta)
        }
        lastUpdateTime = currentTime

        // SpriteKit un-pauses the scene's node tree when the app becomes active
        // again. If the run is paused (the player paused, or SKY-129 auto-paused
        // on the way out), keep the gameplay layer frozen behind the overlay.
        if state.isPaused && !worldNode.isPaused {
            worldNode.isPaused = true
        }

        guard !runHasFinished, !state.isPaused else { return }

        state.advanceTime(delta)

        if isTouchingScreen {
            plane.climb()
        }
        plane.update(delta: delta)

        // Coin Magnet (Night Hawk, SKY-119) pulls nearby coins toward the plane
        // only while an activation window is open — it no longer fires passively.
        if plane.ability.kind == .coinMagnet, isMagnetActive {
            applyCoinMagnet()
        }

        // Keep plane horizontally fixed — world moves past it.
        plane.position.x += (size.width * 0.25 - plane.position.x) * 0.12

        // Parallax drift, paced off the plane's horizontal speed and the
        // challenge multiplier.
        distantCloudLayer.children.forEach { cloud in
            cloud.position.x -= 0.3 * CGFloat(plane.horizontalSpeed * challenge.speedMultiplier) * CGFloat(delta) * 0.4
            if cloud.position.x < -80 { cloud.position.x = size.width + 40 }
        }
        nearCloudLayer.children.forEach { cloud in
            cloud.position.x -= CGFloat(plane.horizontalSpeed * challenge.speedMultiplier) * CGFloat(delta) * 0.7
            if cloud.position.x < -80 { cloud.position.x = size.width + 40 }
        }

        // Spawn logic per challenge type, paced on run time (SKY-130).
        spawnTick(runTime: state.elapsedTime)

        // Finish-line scheduler. Fires once per run, when the precomputed
        // approach moment arrives.
        if finishLineNode == nil && state.elapsedTime >= finishLineSpawnTime {
            spawnFinishLine()
        }

        // Cull off-screen gameplay nodes.
        cullOffscreenChildren()

        // SKY-75: start the timer-warning loop the first time a timeTrial
        // run drops into the warning band. Stop it the moment the run ends
        // is handled in the win/fail sequences so the cue doesn't bleed
        // into the results scene.
        updateTimerWarning()

        // End conditions.
        if state.isGameOver { finishRun() }
        else { updateHUD() }
    }

    /// Starts the timer-warning loop the first frame a time-trial run drops
    /// into the warning band. Idempotent thereafter — the loop is stopped
    /// from the win/fail sequences and on scene exit.
    private func updateTimerWarning() {
        guard challenge.type == .timeTrial, !timerWarningActive else { return }
        if state.timeRemaining <= GameScene.timerWarningThreshold && state.timeRemaining > 0 {
            timerWarningActive = true
            AudioManager.shared.playLoopingSFX(SkySFX.timerWarning, fileExtension: "caf", volume: 0.55)
        }
    }

    // MARK: - Spawning

    /// Multiplier on `Challenge.spawnInterval` for coin-line cadence in
    /// `obstacleCourse` levels. Lowered from 1.5 (post-SKY-60) to 1.15 — a
    /// ~30% density bump so a player who routes around a near-pillar coin
    /// still leaves the run feeling rewarded (SKY-84).
    static let obstacleCourseCoinIntervalMultiplier: Double = 1.15

    /// Seconds between coin-pattern spawns in `timeTrial` levels. Lowered
    /// from 0.8s (post-SKY-60) to 0.62s — a ~28% density bump matching the
    /// obstacleCourse adjustment above (SKY-84).
    static let timeTrialCoinInterval: TimeInterval = 0.62

    /// Seconds between coin-pattern spawns in `coinChain` levels (Coin
    /// Scatter, Coin Tornado). Unchanged at 1.4s — these levels are already
    /// dense by design and were tuned separately per SKY-84 guidance.
    static let coinChainPatternInterval: TimeInterval = 1.4

    // MARK: - Big-ring tuning (SKY-63)

    /// Big rings appear every N obstacles in obstacle-bearing modes. A fresh
    /// random target in this range is picked after each ring so the cadence
    /// reads as organic rather than metronomic. Tunable for playtesting without
    /// touching spawn code.
    static let bigRingMinObstacleGap = 8
    static let bigRingMaxObstacleGap = 12

    /// Time-trial levels spawn no obstacles, so big rings there are paced on a
    /// timer instead: `bigRingTimeTrialFirstDelay` before the first, then every
    /// `bigRingTimeTrialInterval` seconds. Tunable.
    static let bigRingTimeTrialInterval: TimeInterval = 6.0
    static let bigRingTimeTrialFirstDelay: TimeInterval = 4.0

    /// Coin bonus for the first ring in a streak; ring N awards `base * N`
    /// (Ring 1 = +5, Ring 2 = +10, Ring 3 = +15, …). Tunable.
    static let bigRingBaseBonus = 5

    /// Spawns obstacles and coins on each mode's cadence. `runTime` is
    /// `state.elapsedTime`, so the cadence freezes with the world while paused
    /// instead of running on behind the pause overlay (SKY-130).
    private func spawnTick(runTime: TimeInterval) {
        // Stop populating the run once the finish gate is on its way — gives
        // the player a clean approach without a hazard right at the line.
        guard finishLineNode == nil else { return }

        switch challenge.type {
        case .obstacleCourse:
            if runTime - lastObstacleSpawn >= challenge.spawnInterval {
                spawnObstaclePair()
                lastObstacleSpawn = runTime
            }
            // Coin clusters in the gap, paced to the obstacle cadence.
            if runTime - lastCoinSpawn >= challenge.spawnInterval * GameScene.obstacleCourseCoinIntervalMultiplier {
                spawnCoinLine()
                lastCoinSpawn = runTime
            }

        case .timeTrial:
            // Dense coin spawns, no pillars.
            if runTime - lastCoinSpawn >= GameScene.timeTrialCoinInterval {
                let pattern = nextCoinPattern()
                spawnCoinPattern(pattern)
                lastCoinSpawn = runTime
            }

        case .coinChain:
            // Coin patterns frequent, obstacles occasional. Obstacle spawns
            // first so the just-placed pillars are visible to the coin
            // pattern's clearance check (SKY-60).
            if runTime - lastObstacleSpawn >= challenge.spawnInterval * 1.8 {
                spawnObstaclePair()
                lastObstacleSpawn = runTime
            }
            if runTime - lastPatternSpawn >= GameScene.coinChainPatternInterval {
                let pattern = nextCoinPattern()
                spawnCoinPattern(pattern)
                lastPatternSpawn = runTime
            }
        }

        // Big rings (SKY-63) are emitted independently of the per-mode coin /
        // obstacle cadence above.
        updateBigRingSpawning()
    }

    /// Decides when a big ring is *due* (obstacle count in obstacle modes, a
    /// timer in time trial) and emits it as soon as its entry column is clear
    /// of pillars. Splitting "due" from "emitted" means a tight-gap level whose
    /// cadence keeps landing on a fresh obstacle still gets its ring a beat
    /// later instead of silently skipping it (SKY-63).
    private func updateBigRingSpawning() {
        if !bigRingDue {
            switch challenge.type {
            case .obstacleCourse, .coinChain:
                if obstaclesSinceBigRing >= nextBigRingObstacleTarget {
                    bigRingDue = true
                    obstaclesSinceBigRing = 0
                    nextBigRingObstacleTarget = Int.random(
                        in: GameScene.bigRingMinObstacleGap...GameScene.bigRingMaxObstacleGap
                    )
                }
            case .timeTrial:
                if state.elapsedTime >= nextBigRingTimeTrialTime {
                    bigRingDue = true
                    nextBigRingTimeTrialTime += GameScene.bigRingTimeTrialInterval
                }
            }
        }

        if bigRingDue, spawnBigRing() {
            bigRingDue = false
        }
    }

    private func spawnObstaclePair() {
        let obstacle = ObstacleNode(sceneSize: size, gap: challenge.obstacleGap, theme: challenge.theme)
        obstacle.position = CGPoint(x: size.width + 80, y: 0)
        obstacle.zPosition = 1
        worldNode.addChild(obstacle)
        lastObstacleGapY = obstacle.gapCenterY

        // SKY-60: a coin spawned earlier may have scrolled into this new
        // obstacle's X column with a Y outside the new gap — at high levels
        // (short spawnInterval) the cycles can put the next obstacle right
        // on top of the previous coin line. Cull any embedded coin so we
        // never present an uncollectible collectible.
        removeCoinsEmbeddedIn(obstacle)

        // Big rings pace off obstacle count in this mode (SKY-63).
        obstaclesSinceBigRing += 1
        // Rings clear their column at spawn and same-speed scrolling keeps them
        // clear of later obstacles — except a ring and an obstacle can spawn on
        // nearly the same tick sharing a column. Void (not "miss") any big ring
        // this new obstacle overlaps, mirroring the coin embed-cull above.
        voidBigRingsEmbeddedIn(obstacle)

        let speed = plane.horizontalSpeed * challenge.speedMultiplier
        let distance = size.width + 200
        let duration = TimeInterval(distance / speed)
        obstacle.run(SKAction.sequence([
            SKAction.moveBy(x: -distance, y: 0, duration: duration),
            SKAction.removeFromParent()
        ]))
    }

    /// Minimum clearance, in points, between a coin's center and the nearest
    /// obstacle pillar edge. Sized so the plane (54pt-wide hitbox) plus the
    /// coin's 13pt radius plus a small margin all fit between the coin and
    /// the pillar — a player flying straight at a coin should never have to
    /// clip the pillar to collect it. Used by every coin spawn-time and
    /// post-spawn clearance check (SKY-84, supersedes the 20pt buffer from
    /// SKY-60).
    static let coinClearanceBuffer: CGFloat = 55

    /// Removes any `CoinNode` whose current world position falls inside the
    /// pillar (non-gap) area of `obstacle`, with the same buffer the coin
    /// spawn-time clearance check uses. Counterpart to `isInsideObstacle`
    /// that runs from the obstacle side (SKY-60).
    private func removeCoinsEmbeddedIn(_ obstacle: ObstacleNode, buffer: CGFloat = GameScene.coinClearanceBuffer) {
        for case let coin as CoinNode in worldNode.children
            where isInsidePillar(coin.position, of: obstacle, buffer: buffer) {
            coin.removeFromParent()
        }
    }

    private func spawnCoinLine() {
        // Align coin-chain Y to the last pillar's gap when available so
        // collecting coins doesn't steer the plane into a pillar. Start the
        // chain clearly past the pillar's X column (pillar is 60 wide at
        // width+80, so its right edge sits around width+110).
        let gapWander: CGFloat = 24
        let centerY: CGFloat
        if let gap = lastObstacleGapY {
            centerY = gap + CGFloat.random(in: -gapWander...gapWander)
        } else {
            centerY = CGFloat.random(in: size.height * 0.25...size.height * 0.75)
        }
        let startX = size.width + 160  // was +40 — placed coins inside the pillar column

        let speed = plane.horizontalSpeed * challenge.speedMultiplier
        let distance = size.width + 320
        let duration = TimeInterval(distance / speed)

        for i in 0..<4 {
            let position = CGPoint(x: startX + CGFloat(i) * 40, y: centerY)
            // Defense in depth (SKY-60): the gap-aligned Y plus wander can
            // still graze a pillar edge on tight L10 gates. Skip any coin
            // that would land embedded in a wall rather than spawning an
            // uncollectible collectible.
            if isInsideObstacle(position) { continue }
            let coin = CoinNode()
            coin.position = position
            coin.zPosition = 2
            worldNode.addChild(coin)
            state.registerCoinSpawned()
            coin.run(SKAction.sequence([
                SKAction.moveBy(x: -distance, y: 0, duration: duration),
                SKAction.removeFromParent()
            ]), withKey: CoinNode.scrollActionKey)
        }
    }

    // MARK: - Big rings (SKY-63)

    /// Emits one big ring into a pillar-free entry column, returning `false`
    /// (leaving it "due") if no clear vertical slot is currently available so
    /// the caller retries on a later frame. The ring scrolls at the world speed
    /// like every other node and is removed by `cullOffscreenChildren` — which
    /// also registers the streak-breaking miss if it was never collected.
    @discardableResult
    private func spawnBigRing() -> Bool {
        let startX = size.width + BigRingNode.radius + 40
        guard let centerY = pickBigRingCenterY(startX: startX) else { return false }

        let ring = BigRingNode()
        ring.position = CGPoint(x: startX, y: centerY)
        ring.zPosition = 3   // above coins (2) / obstacles (1), below the finish gate (4)
        worldNode.addChild(ring)

        let speed = plane.horizontalSpeed * challenge.speedMultiplier
        let distance = startX + 200   // carry it fully off the left edge
        let duration = TimeInterval(distance / max(speed, 1))
        // No auto-remove: cullOffscreenChildren owns removal so a scroll-off can
        // be scored as a miss.
        ring.run(SKAction.moveBy(x: -distance, y: 0, duration: duration))
        return true
    }

    /// Samples a few Y values in the mid-flight band and returns the first that
    /// keeps the whole ring clear of every active pillar (buffer = ring radius,
    /// so the check accounts for the ring's full size — SKY-60 clearance rules).
    /// Returns `nil` when no clear slot exists this frame (e.g. a fresh obstacle
    /// shares the entry column on a tight-gap level); the caller retries later.
    private func pickBigRingCenterY(startX: CGFloat) -> CGFloat? {
        let band = size.height * 0.25...size.height * 0.75
        for _ in 0..<8 {
            let candidate = CGFloat.random(in: band)
            if !isInsideObstacle(CGPoint(x: startX, y: candidate), buffer: BigRingNode.radius) {
                return candidate
            }
        }
        return nil
    }

    /// Removes any big ring this newly spawned obstacle overlaps. These rings
    /// are voided by geometry, not missed by the player, so they are removed
    /// silently without touching the streak (counterpart to
    /// `removeCoinsEmbeddedIn`).
    private func voidBigRingsEmbeddedIn(_ obstacle: ObstacleNode) {
        for case let ring as BigRingNode in worldNode.children
            where !ring.wasCollected
            && isInsidePillar(ring.position, of: obstacle, buffer: BigRingNode.radius) {
            ring.removeFromParent()
        }
    }

    /// Handles a plane / big-ring fly-through: plays the ring's burst, advances
    /// the streak, credits the escalating coin bonus to the run tally (saved to
    /// the persistent balance by `bankCoins()`), and fires the feedback (sound, haptic, HUD).
    private func collectBigRing(_ ring: BigRingNode) {
        ring.collect()
        let bonus = state.collectBigRing(baseBonus: GameScene.bigRingBaseBonus)
        unbankedCoins += bonus
        ring.run(AudioManager.shared.sfxAction(SkySFX.ringPass))
        SkyHaptics.collect()
        flashCoinPill()
        updateStreakIndicator(pulse: true)
        showBigRingBonus(bonus, at: ring.position)
    }

    /// Resets the streak after a missed ring and updates the indicator.
    private func registerBigRingMiss() {
        guard state.bigRingStreak > 0 else { return }
        state.resetBigRingStreak()
        updateStreakIndicator(pulse: false)
    }

    /// Floating "+N" gold reward that rises from the collected ring and fades.
    /// Added under `worldNode` (which never scrolls) so it stays put on screen
    /// rather than sliding with the gameplay nodes.
    private func showBigRingBonus(_ bonus: Int, at position: CGPoint) {
        let label = SKLabelNode(text: "+\(bonus)")
        label.fontName = SkyFonts.headlineName
        label.fontSize = 30
        label.fontColor = SkyColors.tertiaryContainer
        label.verticalAlignmentMode = .center
        label.horizontalAlignmentMode = .center
        label.position = position
        label.zPosition = 60
        worldNode.addChild(label)
        label.run(SKAction.sequence([
            SKAction.group([
                SKAction.moveBy(x: 0, y: 70, duration: 0.7),
                SKAction.sequence([
                    SKAction.wait(forDuration: 0.4),
                    SKAction.fadeOut(withDuration: 0.3)
                ])
            ]),
            SKAction.removeFromParent()
        ]))
    }

    /// Syncs the top-left streak pill with `state.bigRingStreak`: updates the
    /// count, shows it only while the streak is non-zero, and (when `pulse`)
    /// pops it on a fresh fly-through. Called on collect, on miss, and after
    /// every HUD rebuild so the indicator survives rotation / inset changes.
    private func updateStreakIndicator(pulse: Bool) {
        let streak = state.bigRingStreak
        streakLabel?.text = "×\(streak)"
        let visible = streak > 0
        streakPillBG?.isHidden = !visible
        streakIcon?.isHidden = !visible
        streakLabel?.isHidden = !visible

        guard visible, pulse else { return }
        let pop = SKAction.sequence([
            SKAction.scale(to: 1.18, duration: 0.08),
            SKAction.scale(to: 1.0, duration: 0.12)
        ])
        streakPillBG?.run(pop)
        streakIcon?.run(pop)
    }

    /// Drops the streak-indicator node references ahead of a HUD rebuild (they
    /// are recreated in `buildHUD`), matching the armor-badge / ability-button
    /// handling.
    private func clearStreakIndicatorRefs() {
        streakPillBG = nil
        streakIcon = nil
        streakLabel = nil
    }

    // MARK: - Finish line

    /// Distance offscreen-right where the gate first appears, before scrolling
    /// into view. Acts as the "lead distance" the player effectively gets
    /// while the gate is still off-screen.
    private static let finishLineSpawnOffset: CGFloat = 80

    /// Computes when in the run the finish line should spawn so its center
    /// reaches the plane at exactly `challenge.levelDuration`. Lead distance
    /// scales with the plane's effective horizontal speed: at base speed
    /// (180pt/s) the gate is visible for ~1.6s before the cross; at the
    /// fastest level (×1.6 → ~288pt/s) it's still ~1.0s — enough warning to
    /// hold altitude through a full-height gate.
    private func scheduleFinishLine() {
        let speed = plane.horizontalSpeed * challenge.speedMultiplier
        guard speed > 0 else { return }
        let spawnX = size.width + GameScene.finishLineSpawnOffset
        let crossTravel = spawnX - size.width * 0.25
        let crossTime = TimeInterval(crossTravel / speed)
        finishLineSpawnTime = max(0, challenge.levelDuration - crossTime)
    }

    private func spawnFinishLine() {
        let finish = FinishLineNode(sceneHeight: size.height)
        finish.position = CGPoint(x: size.width + GameScene.finishLineSpawnOffset, y: size.height / 2)
        finish.zPosition = 4
        worldNode.addChild(finish)
        finishLineNode = finish

        // Slide all the way off the left edge then remove. Same speed as
        // obstacles/coins so the world reads as a continuous course.
        let speed = plane.horizontalSpeed * challenge.speedMultiplier
        let totalDistance = size.width + GameScene.finishLineSpawnOffset + 160
        let duration = TimeInterval(totalDistance / max(speed, 1))
        finish.run(SKAction.sequence([
            SKAction.moveBy(x: -totalDistance, y: 0, duration: duration),
            SKAction.removeFromParent()
        ]))
    }

    private func handleFinishLineCross() {
        guard !runHasFinished, !state.isGameOver else { return }

        // Crossing the finish line is the win condition for every non-timed
        // mission type. Coins are scoring only — they affect star rating
        // and currency, never completion.
        finishLineNode?.run(AudioManager.shared.sfxAction(SkySFX.ringPass))
        state.finish(won: true)
        finishRun()
    }

    // MARK: - Coin patterns (time trial + coin chain)

    private enum CoinPattern { case line, arcUp, arcDown, zigzag }

    private func nextCoinPattern() -> CoinPattern {
        let patterns: [CoinPattern] = [.line, .arcUp, .arcDown, .zigzag]
        let pattern = patterns[obstaclePatternIndex % patterns.count]
        obstaclePatternIndex += 1
        return pattern
    }

    private func spawnCoinPattern(_ pattern: CoinPattern) {
        let speed = plane.horizontalSpeed * challenge.speedMultiplier
        let distance = size.width + 260
        let duration = TimeInterval(distance / speed)
        let startX = size.width + 40
        let offsets = patternOffsets(pattern)

        // Pick a centerY that keeps every coin in the pattern clear of any
        // active obstacle pillar (SKY-60). The default random Y has no
        // obstacle awareness, and in `.coinChain` mode an obstacle pair
        // can spawn on the same tick at width+80 — in the middle of the
        // pattern's X span. Try several candidates before falling back to
        // per-coin culling so a tight pattern doesn't disappear entirely.
        let centerY = pickPatternCenterY(startX: startX, offsets: offsets)

        for offset in offsets {
            let position = CGPoint(x: startX + offset.x, y: centerY + offset.y)
            if isInsideObstacle(position) { continue }
            let coin = CoinNode()
            coin.position = position
            coin.zPosition = 2
            worldNode.addChild(coin)
            state.registerCoinSpawned()
            coin.run(SKAction.sequence([
                SKAction.moveBy(x: -distance, y: 0, duration: duration),
                SKAction.removeFromParent()
            ]), withKey: CoinNode.scrollActionKey)
        }
    }

    private func patternOffsets(_ pattern: CoinPattern) -> [CGPoint] {
        switch pattern {
        case .line:
            return (0..<5).map { CGPoint(x: CGFloat($0) * 40, y: 0) }
        case .arcUp:
            return (0..<5).map { i in
                let t = CGFloat(i) / 4.0
                return CGPoint(x: CGFloat(i) * 42, y: sin(t * .pi) * 60)
            }
        case .arcDown:
            return (0..<5).map { i in
                let t = CGFloat(i) / 4.0
                return CGPoint(x: CGFloat(i) * 42, y: -sin(t * .pi) * 60)
            }
        case .zigzag:
            return (0..<6).map { i in
                CGPoint(x: CGFloat(i) * 36, y: (i % 2 == 0) ? -40 : 40)
            }
        }
    }

    /// Samples a few random Y values within the pattern's normal vertical
    /// band and returns the first one for which every coin in the pattern
    /// lands in clear space. Falls back to the last sampled Y so the spawn
    /// loop's per-coin clearance check can drop only the embedded coins.
    private func pickPatternCenterY(startX: CGFloat, offsets: [CGPoint]) -> CGFloat {
        var lastCandidate: CGFloat = size.height / 2
        for _ in 0..<6 {
            let candidate = CGFloat.random(in: size.height * 0.3...size.height * 0.7)
            lastCandidate = candidate
            let allClear = offsets.allSatisfy { offset in
                !isInsideObstacle(CGPoint(x: startX + offset.x, y: candidate + offset.y))
            }
            if allClear { return candidate }
        }
        return lastCandidate
    }

    /// Returns true if `worldPosition` sits inside (or within `buffer`pt of)
    /// the pillar area of any active `ObstacleNode` in the world. The gap
    /// between top/bottom pillars counts as clear space. Used by coin
    /// spawners so a coin never appears embedded inside a wall the player
    /// can't reach without crashing (SKY-60).
    private func isInsideObstacle(_ worldPosition: CGPoint, buffer: CGFloat = GameScene.coinClearanceBuffer) -> Bool {
        for case let obstacle as ObstacleNode in worldNode.children {
            if isInsidePillar(worldPosition, of: obstacle, buffer: buffer) { return true }
        }
        return false
    }

    /// True when `position` falls inside (or within `buffer`pt of) a pillar
    /// of `obstacle` — i.e. outside the navigable gap. Pillar width is fixed
    /// at 60pt in `ObstacleNode`, so we use 30pt as the half-width here.
    private func isInsidePillar(_ position: CGPoint, of obstacle: ObstacleNode, buffer: CGFloat) -> Bool {
        let pillarHalfWidth: CGFloat = 30
        let dx = position.x - obstacle.position.x
        guard abs(dx) <= pillarHalfWidth + buffer else { return false }
        let dy = position.y - obstacle.gapCenterY
        return abs(dy) > obstacle.gap / 2 - buffer
    }

    private func cullOffscreenChildren() {
        worldNode.children.forEach { node in
            if node is ObstacleNode || node is CoinNode {
                if node.position.x < -120 {
                    node.removeFromParent()
                }
            } else if let ring = node as? BigRingNode, node.position.x < -120 {
                // A big ring that scrolls off uncollected is a missed ring — it
                // breaks the streak (SKY-63). Voided (embedded) rings are removed
                // earlier and never reach here, so this only fires on true misses.
                if !ring.wasCollected { registerBigRingMiss() }
                node.removeFromParent()
            }
        }
    }

    // MARK: - HUD updates

    /// Refreshes the live HUD readouts (coin count, progress-bar fill width, and
    /// progress label) from the current `state`. Driven each frame from
    /// `update()` while the run is active, and called directly after a HUD
    /// rebuild so the values are correct even when `update()` is paused.
    private func updateHUD() {
        coinLabel.setAmount("\(state.coinsCollected)")

        let totalWidth: CGFloat = 130
        let fraction = state.progress
        let width = max(2, totalWidth * fraction)
        progressBarFill.xScale = width / 2   // original shape was width 2
        // Keep the fill anchored to the left edge of the bar.
        let leftEdge = progressBarBG.position.x - totalWidth / 2
        progressBarFill.position.x = leftEdge + width / 2

        progressLabel.text = state.progressLabel
        armorBadge?.text = "🛡 \(state.hitsRemaining)"
    }

    // MARK: - Contacts

    func didBegin(_ contact: SKPhysicsContact) {
        guard !runHasFinished else { return }
        let (planeBody, otherBody): (SKPhysicsBody, SKPhysicsBody) = {
            if contact.bodyA.categoryBitMask == PhysicsCategory.plane { return (contact.bodyA, contact.bodyB) }
            return (contact.bodyB, contact.bodyA)
        }()
        guard planeBody.categoryBitMask == PhysicsCategory.plane else { return }

        switch otherBody.categoryBitMask {
        case PhysicsCategory.coin:
            if let coin = otherBody.node as? CoinNode {
                coin.collect()
                state.collectCoin()
                unbankedCoins += 1
                coin.run(AudioManager.shared.sfxAction(SkySFX.coinCollect))
                SkyHaptics.collect()
                flashCoinPill()
            }
        case PhysicsCategory.ring:
            if let ring = otherBody.node as? BigRingNode, !ring.wasCollected {
                collectBigRing(ring)
            }
        case PhysicsCategory.obstacle:
            handleHit(node: otherBody.node)
        case PhysicsCategory.boundary:
            handleBoundaryCrash()
        case PhysicsCategory.finish:
            handleFinishLineCross()
        default:
            break
        }
    }

    private func handleHit(node: SKNode?) {
        // Ghost Mode (SKY-118, Shadow Dart): phase through this obstacle with no
        // damage, and consume the ghost — passing one obstacle ends the ability.
        // The plane's collisionBitMask is already 0 (scene resolves effects), so
        // ending the ghost here still lets it fly cleanly out the far side; the
        // same obstacle won't re-fire didBegin without a fresh contact.
        if plane.isGhosting {
            endGhostMode()
            return
        }

        // Invincibility burst (SKY-66, Red Baron): fly through the obstacle with
        // no damage and no armor cost while the burst is active. The shield
        // shimmer is already showing on the plane.
        if plane.isInvincible { return }

        plane.playHitFlash()
        plane.run(AudioManager.shared.sfxAction(SkySFX.hit))
        SkyHaptics.hit()
        let dead = state.registerHit()
        if dead {
            triggerFailSequence()
        } else {
            // Armor absorbed it — tiny knock-back + brief invuln would be nice,
            // but spec keeps this simple.
            cameraRoot.run(SKAction.sequence([
                SKAction.moveBy(x: 6, y: -4, duration: 0.05),
                SKAction.moveBy(x: -6, y: 4, duration: 0.08)
            ]))
        }
    }

    // Boundary contacts represent flying off the top or falling out of the
    // sky — armor never saves you from that, so this skips registerHit and
    // ends the run directly (SKY-72).
    private func handleBoundaryCrash() {
        plane.playHitFlash()
        plane.run(AudioManager.shared.sfxAction(SkySFX.hit))
        SkyHaptics.hit()
        state.finish(won: false)
        triggerFailSequence()
    }

    private func flashCoinPill() {
        coinPillBG.run(SKAction.sequence([
            SKAction.scale(to: 1.15, duration: 0.08),
            SKAction.scale(to: 1.0, duration: 0.12)
        ]))
    }

    // MARK: - End-of-run

    private func triggerFailSequence() {
        guard !runHasFinished else { return }
        runHasFinished = true
        bankCoins()
        endActiveAbilityEffects()
        SkyHaptics.fail()

        // SKY-75: cut the engine and timer-warning loop the moment the run
        // ends so the fail SFX + plane-crash sequence reads cleanly.
        AudioManager.shared.fadeOutEngineLoop()
        AudioManager.shared.stopLoopingSFX()

        // Red vignette flash.
        let vignette = SKSpriteNode(color: UIColor.systemRed.withAlphaComponent(0.0), size: size)
        vignette.anchorPoint = .zero
        vignette.zPosition = 500
        hudNode.addChild(vignette)
        vignette.position = CGPoint(x: -size.width / 2, y: -size.height / 2)
        vignette.run(SKAction.sequence([
            SKAction.fadeAlpha(to: 0.45, duration: 0.15),
            SKAction.fadeAlpha(to: 0.0, duration: 0.35)
        ]))

        run(AudioManager.shared.sfxAction(SkySFX.fail))
        plane.playCrash { [weak self] in
            guard let self = self else { return }
            self.routeToResults()
        }
    }

    private func finishRun() {
        guard !runHasFinished else { return }
        runHasFinished = true
        bankCoins()

        if state.didWin {
            triggerWinSequence()
        } else {
            triggerFailSequence()
        }
    }

    private func triggerWinSequence() {
        endActiveAbilityEffects()
        SkyHaptics.win()

        // SKY-75: cut the engine and timer-warning loop before the win
        // fanfare so the celebratory SFX isn't competing with ambience.
        AudioManager.shared.fadeOutEngineLoop()
        AudioManager.shared.stopLoopingSFX()

        // Coin burst.
        for _ in 0..<16 {
            let coin = CoinNode()
            coin.position = plane.position
            coin.zPosition = 20
            worldNode.addChild(coin)
            let dx = CGFloat.random(in: -180...180)
            let dy = CGFloat.random(in: 100...260)
            coin.run(SKAction.sequence([
                SKAction.group([
                    SKAction.moveBy(x: dx, y: dy, duration: 0.5),
                    SKAction.fadeOut(withDuration: 0.5)
                ]),
                SKAction.removeFromParent()
            ]))
        }

        // White flash.
        let flash = SKSpriteNode(color: .white, size: size)
        flash.anchorPoint = .zero
        flash.position = CGPoint(x: -size.width / 2, y: -size.height / 2)
        flash.alpha = 0
        flash.zPosition = 600
        hudNode.addChild(flash)
        flash.run(SKAction.sequence([
            SKAction.fadeAlpha(to: 0.8, duration: 0.12),
            SKAction.fadeAlpha(to: 0.0, duration: 0.25)
        ]))
        run(AudioManager.shared.sfxAction(SkySFX.win))

        let wait = SKAction.wait(forDuration: 0.6)
        run(wait) { [weak self] in self?.routeToResults() }
    }

    private func routeToResults() {
        // SKY-134: the next scene reads the saved balance as it is built, which
        // happens before this scene's `willMove(from:)`. Save first.
        bankCoins()
        // Capture the run outcome up front. When the L10 celebration is shown
        // first (below), presenting it replaces this GameScene as the SKView's
        // current scene, so `self` is torn down before the celebration's
        // dismiss continuation fires. The continuation therefore must not depend
        // on `self` still being alive — it closes over the already-final
        // `challenge`/`state` values instead (SKY-123).
        let challenge = self.challenge
        let state = self.state
        let showResults = {
            SkyNavigator.shared.showResults(
                challenge: challenge,
                coinsCollected: state.coinsCollected,
                coinsAvailable: state.totalCoinsSpawned,
                didWin: state.didWin
            )
        }

        // SKY-123: clearing the final level (L10) earns the Certified Sky Ace
        // badge — show its celebration screen first, then continue to the
        // standard results. Every other outcome (a loss, or any level 1–9) goes
        // straight to results.
        if state.didWin, challenge.id == ChallengeCatalog.finalLevelID {
            SkyNavigator.shared.showLevel10Celebration(then: showResults)
        } else {
            showResults()
        }
    }

    // MARK: - Ability (SKY-66)

    /// Fires the selected plane's active ability. Routed from the ability
    /// button's tap (which already gates on the button being `.ready`), so this
    /// only adds the per-kind resource check. No-op mid-pause / after the run
    /// ends.
    private func fireAbility() {
        guard !state.isPaused, !runHasFinished else { return }
        switch plane.ability.kind {
        case .invincibilityBurst:
            fireInvincibilityBurst()
        case .ghostMode:
            fireGhostMode()
        case .quickClimb:
            fireQuickClimb()
        case .coinMagnet:
            fireCoinMagnet()
        }
    }

    /// Quick Climb (SKY-117, Blue Sky Chaser): a charge-limited upward burst.
    /// No active window or cooldown — the button stays armed between uses and
    /// only greys out (`.spent`) once the last use is spent. The use counter on
    /// the button tracks the remaining count.
    private func fireQuickClimb() {
        guard abilityChargesRemaining > 0 else { return }
        abilityChargesRemaining -= 1

        plane.quickClimb(multiplier: plane.ability.climbMultiplier)
        run(AudioManager.shared.sfxAction(SkySFX.ringPass))
        SkyHaptics.collect()

        abilityButton?.setUseCount(abilityChargesRemaining)
        if abilityChargesRemaining == 0 {
            setAbilityState(.spent)
        }
    }

    /// Coin Magnet (SKY-119, Night Hawk): spends one charge and opens the
    /// timed pull window during which `update()` homes nearby coins toward the
    /// plane (same radius/behavior as the former passive). The button shows the
    /// active window, then re-arms if uses remain or greys out (`.spent`) once
    /// spent. Tracks the window via the scene-owned `isMagnetActive` + keyed
    /// action so a HUD rebuild mid-pulse keeps both the pull and the visual.
    private func fireCoinMagnet() {
        guard abilityChargesRemaining > 0 else { return }
        abilityChargesRemaining -= 1

        isMagnetActive = true
        plane.emitMagnetPulse()
        run(AudioManager.shared.sfxAction(SkySFX.ringPass))
        SkyHaptics.collect()

        abilityButton?.setUseCount(abilityChargesRemaining)
        setAbilityState(.active)
        // Timed on `worldNode` (not the scene) so the pull window freezes with
        // gameplay while paused instead of running out behind the overlay —
        // same ownership as the Ghost Mode timer.
        worldNode.run(SKAction.sequence([
            SKAction.wait(forDuration: plane.ability.duration),
            SKAction.run { [weak self] in
                guard let self = self else { return }
                self.isMagnetActive = false
                self.setAbilityState(self.abilityChargesRemaining == 0 ? .spent : .ready)
            }
        ]), withKey: "abilityCoinMagnet")
    }

    /// Red Baron's invincibility burst: spends the single charge, runs the
    /// timed shield window, then greys the button out for the rest of the run.
    private func fireInvincibilityBurst() {
        guard abilityChargesRemaining > 0 else { return }
        abilityChargesRemaining -= 1

        let duration = plane.ability.duration
        plane.activateInvincibility(duration: duration)
        run(AudioManager.shared.sfxAction(SkySFX.ringPass))
        SkyHaptics.collect()

        // Button shows the active window, then greys out (one charge per run).
        // Track via the scene-owned state so a HUD rebuild during the burst
        // restores `.active` rather than the zero-charge `.spent` fallback.
        setAbilityState(.active)
        // On `worldNode` so the button's countdown pauses with the plane's own
        // shield timer (the plane is a child of `worldNode`) and the two stay
        // in step across a pause.
        worldNode.run(SKAction.sequence([
            SKAction.wait(forDuration: duration),
            SKAction.run { [weak self] in self?.setAbilityState(.spent) }
        ]), withKey: "abilityInvincibility")
    }

    /// Ghost Mode (SKY-118, Shadow Dart): spends the single charge, drops the
    /// plane to a phased-out state, and arms the pass-through window. Collision
    /// with an obstacle does no damage while ghosting (handled in `handleHit`)
    /// and consumes the ghost — so the ability ends on the first obstacle passed
    /// or after `duration` (3s), whichever comes first.
    private func fireGhostMode() {
        // The button's tap already gates on `.ready`; also guard the scene-owned
        // state so a mid-run HUD rebuild can't re-fire and replace the in-flight
        // keyed action.
        guard abilityState == .ready, abilityChargesRemaining > 0, !plane.isGhosting else { return }
        abilityChargesRemaining -= 1

        plane.beginGhostMode()
        run(AudioManager.shared.sfxAction(SkySFX.ringPass))
        SkyHaptics.collect()

        abilityButton?.setUseCount(abilityChargesRemaining)
        setAbilityState(.active)
        // Fallback timer: end Ghost Mode after `duration` if no obstacle
        // pass-through ended it first. Runs on `worldNode` (not the scene) so it
        // freezes with the rest of gameplay when paused (`pauseGame()` sets
        // `worldNode.isPaused`) — otherwise the window would keep counting down
        // and expire behind the pause overlay. `endGhostMode()` is a no-op if
        // the pass-through already ended it.
        worldNode.run(SKAction.sequence([
            SKAction.wait(forDuration: plane.ability.duration),
            SKAction.run { [weak self] in self?.endGhostMode() }
        ]), withKey: "abilityGhost")
    }

    /// Ends the active Ghost Mode window: restores the plane and greys the
    /// button out (one use per level, now spent). Idempotent — safe to call
    /// from the pass-through hit, the duration timer, or run end.
    private func endGhostMode() {
        guard plane.isGhosting else { return }
        worldNode.removeAction(forKey: "abilityGhost")
        plane.endGhostMode()
        setAbilityState(.spent)
    }

    /// Sets both the scene-owned ability state and the live button, keeping the
    /// two in sync so a HUD rebuild can restore the correct visual.
    private func setAbilityState(_ newState: AbilityButtonNode.State) {
        abilityState = newState
        abilityButton?.setState(newState)
    }

    /// Clears any in-flight active-ability effect when the run ends, so a
    /// mid-flight ability can't bleed into the crash / win animation. Currently
    /// just Ghost Mode: restores the plane's opacity and removes the shimmer.
    private func endActiveAbilityEffects() {
        worldNode.removeAction(forKey: "abilityGhost")
        plane.endGhostMode()
    }

    /// Coin Magnet pull (Night Hawk, SKY-119): pulls coins within `magnetRadius`
    /// toward the plane. Runs each frame only while the ability's activation
    /// window is open (`isMagnetActive`). On entering range a coin's scroll
    /// action is removed and it homes toward the (moving) plane each frame —
    /// collection still happens via the normal coin contact in `didBegin`.
    private func applyCoinMagnet() {
        let radius = plane.ability.magnetRadius
        guard radius > 0 else { return }
        let planePos = plane.position
        let radiusSquared = radius * radius
        // Scene selects candidates; the coin owns the switch to homing and the
        // per-frame pull (per the node-behavior encapsulation guideline).
        for case let coin as CoinNode in worldNode.children {
            if coin.isMagnetized {
                coin.home(toward: planePos)
            } else {
                let dx = planePos.x - coin.position.x
                let dy = planePos.y - coin.position.y
                if (dx * dx + dy * dy) <= radiusSquared {
                    coin.beginMagnetHoming()
                }
            }
        }
    }

    // MARK: - Touch / pause

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = touches.first else { return }
        let location = touch.location(in: self)

        // HUD pause button (HUD is in camera coords).
        let hudLocation = touch.location(in: hudNode)
        if let tapped = nodes(at: location).first(where: { $0.name == "pauseButton" }) ?? hudNode.nodes(at: hudLocation).first(where: { $0.name == "pauseButton" }) {
            _ = tapped
            togglePause()
            return
        }

        // HUD ability button (SKY-66). Checked before `isTouchingScreen` so a
        // press here never also triggers a climb — same pattern as the pause
        // button. Only reachable while unpaused (the overlay swallows touches
        // when paused).
        if !state.isPaused, let button = abilityButton,
           hudNode.nodes(at: hudLocation).contains(where: { $0.name == "abilityButton" }) {
            button.handleTap()
            return
        }

        // Pause overlay buttons
        if let overlay = pauseOverlay {
            let p = touch.location(in: overlay)
            for node in overlay.nodes(at: p) {
                if let button = (node as? SkyPillButton) ?? (node.parent as? SkyPillButton) {
                    button.handleTap()
                    return
                }
                if node.name == "pauseQuit" {
                    AudioManager.shared.playSFX(SkySFX.uiTap, on: self)
                    SkyNavigator.shared.showMap()
                    return
                }
            }
            return
        }

        isTouchingScreen = true
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        isTouchingScreen = false
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        isTouchingScreen = false
    }

    // MARK: - Pause

    private func togglePause() {
        AudioManager.shared.playSFX(SkySFX.uiTap, on: self)
        if state.isPaused { resumeGame() } else { pauseGame() }
    }

    private func pauseGame() {
        state.setPaused(true)
        // Suspend the physics simulation itself. `worldNode.isPaused` only
        // freezes SKActions in that subtree — the scene's physicsWorld keeps
        // integrating gravity/momentum, so without this the plane keeps
        // falling and crashes while "paused". Setting speed to 0 halts
        // simulation while preserving each body's velocity, so the plane
        // holds its exact position and resumes with no velocity spike.
        physicsWorld.speed = 0
        worldNode.isPaused = true
        // SKY-134: Restart and Quit to Map both start from the pause overlay,
        // and the scene they build reads the saved balance before this scene's
        // `willMove(from:)` runs. Save here so they see this run's coins.
        bankCoins()
        showPauseOverlay()
    }

    /// SKY-134: adds this run's unsaved coins to the persistent balance and
    /// clears the counter. Safe to call repeatedly; it writes only when there
    /// is something to save. Coins are kept on every exit path, including a
    /// crash, a restart, and quitting to the map.
    private func bankCoins() {
        guard unbankedCoins > 0 else { return }
        ProgressManager.shared.addCoins(unbankedCoins)
        unbankedCoins = 0
    }

    /// Auto-pause for the app leaving the foreground (SKY-129). Same as the
    /// player tapping pause, minus the tap sound; a no-op if the run is already
    /// paused or over.
    @objc private func pauseForAppInactive() {
        // SKY-134: save before the guard. The app can be closed from the app
        // switcher without another callback, including after the run has ended
        // or while it is already paused.
        bankCoins()
        guard !runHasFinished, !state.isPaused else { return }
        isTouchingScreen = false
        pauseGame()
    }

    private func resumeGame() {
        state.setPaused(false)
        physicsWorld.speed = 1
        worldNode.isPaused = false
        pauseOverlay?.removeFromParent()
        pauseOverlay = nil
        lastUpdateTime = 0
    }

    private func showPauseOverlay() {
        let overlay = SKNode()
        overlay.zPosition = 1000
        overlay.position = .zero

        let dim = SKSpriteNode(color: UIColor.black.withAlphaComponent(0.55), size: size)
        dim.anchorPoint = .zero
        dim.position = CGPoint(x: -size.width / 2, y: -size.height / 2)
        overlay.addChild(dim)

        let title = SKLabelNode(text: "PAUSED")
        title.fontName = SkyFonts.headlineItalicName
        title.fontSize = 44
        title.fontColor = SkyColors.skOnPrimary
        title.position = CGPoint(x: 0, y: 60)
        overlay.addChild(title)

        let resume = SkyPillButton(title: "RESUME", style: .primary, size: CGSize(width: 220, height: 52)) { [weak self] in
            self?.resumeGame()
        }
        resume.position = CGPoint(x: 0, y: -10)
        overlay.addChild(resume)

        let restart = SkyPillButton(title: "RESTART", style: .surface, size: CGSize(width: 220, height: 52)) { [weak self] in
            guard let self = self else { return }
            SkyNavigator.shared.showGame(challenge: self.challenge)
        }
        restart.position = CGPoint(x: 0, y: -72)
        overlay.addChild(restart)

        let quit = SKLabelNode(text: "QUIT TO MAP")
        quit.fontName = SkyFonts.bodyMediumName
        quit.fontSize = 13
        quit.fontColor = SkyColors.skOnPrimary.withAlphaComponent(0.85)
        quit.position = CGPoint(x: 0, y: -130)
        quit.name = "pauseQuit"
        overlay.addChild(quit)

        cameraRoot.addChild(overlay)
        pauseOverlay = overlay
    }
}
