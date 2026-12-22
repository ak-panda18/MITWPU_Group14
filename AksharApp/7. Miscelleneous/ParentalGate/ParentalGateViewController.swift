import UIKit

/// Adult-directed modal presentation for the mandatory Kids Category parental gate.
///
/// Styled to match Aksharr's warm cream/gold/brown palette while clearly separating
/// itself from child learning activities. Never exposes the challenge answer in UI
/// or accessibility metadata, and safely cancels if backgrounded or dismissed.
final class ParentalGateViewController: UIViewController {

    enum Result: Equatable {
        case authorized(challengeID: UUID)
        case cancelled
    }

    // MARK: - Palette (matches Aksharr visual identity)
    private enum Palette {
        static let backdrop     = UIColor.black.withAlphaComponent(0.50)
        static let cardBG       = UIColor(red: 254/255, green: 249/255, blue: 226/255, alpha: 1.0) // #FEF9E2
        static let badgeBG      = UIColor(red: 252/255, green: 239/255, blue: 184/255, alpha: 1.0) // #FCEFB8
        static let goldBorder   = UIColor(red: 231/255, green: 199/255, blue: 110/255, alpha: 1.0) // #E7C76E
        static let brownDark    = UIColor(red: 74/255,  green: 55/255,  blue: 40/255,  alpha: 1.0) // #4A3728
        static let brownMedium  = UIColor(red: 122/255, green: 89/255,  blue: 57/255,  alpha: 1.0) // #7A5939
        static let brownCTA     = UIColor(red: 133/255, green: 88/255,  blue: 57/255,  alpha: 1.0) // #855839
        static let answerBG     = UIColor(red: 253/255, green: 247/255, blue: 215/255, alpha: 1.0) // #FDF7D7
        static let keyHighlight = UIColor(red: 252/255, green: 239/255, blue: 184/255, alpha: 1.0)
    }

    // MARK: - State
    private let action: ParentalGateAction
    private let challengeProvider: (ParentalGateChallenge?) -> ParentalGateChallenge
    private var challenge: ParentalGateChallenge
    private var onComplete: ((Result) -> Void)?
    private var hasCompleted = false

    private var enteredDigits: String = ""
    private var failedAttemptsOnCurrentChallenge: Int = 0
    private let maxFailedAttemptsPerChallenge: Int = 3
    private let maxInputDigits: Int = 4

    // MARK: - UI Elements
    private let scrollView = UIScrollView()
    private let cardView = UIView()
    private let contextPill = UIView()
    private let actionTitleLabel = UILabel()
    private let actionDetailLabel = UILabel()
    private let promptLabel = UILabel()
    private let answerBox = UIView()
    private let answerLabel = UILabel()
    private let errorLabel = UILabel()
    private let continueButton = UIButton(type: .system)
    private let cancelButton = UIButton(type: .system)

    // MARK: - Init
    init(
        action: ParentalGateAction,
        challengeProvider: ((ParentalGateChallenge?) -> ParentalGateChallenge)? = nil,
        onComplete: @escaping (Result) -> Void
    ) {
        let provider = challengeProvider ?? { ParentalGateChallenge.generate(excluding: $0) }
        self.action = action
        self.challengeProvider = provider
        self.challenge = provider(nil)
        self.onComplete = onComplete
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .overFullScreen
        modalTransitionStyle = .crossDissolve
        isModalInPresentation = true
    }

    required init?(coder: NSCoder) {
        fatalError("ParentalGateViewController must be initialized programmatically")
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    // MARK: - Lifecycle
    override func viewDidLoad() {
        super.viewDidLoad()
        setupViewHierarchy()
        refreshChallengeUI()
        refreshAnswerUI()
        observeLifecycleNotifications()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let pillTextWidth = max(0, contextPill.bounds.width - 28)
        if pillTextWidth > 0 {
            var didChange = false
            if abs(actionTitleLabel.preferredMaxLayoutWidth - pillTextWidth) > 0.5 {
                actionTitleLabel.preferredMaxLayoutWidth = pillTextWidth
                actionTitleLabel.invalidateIntrinsicContentSize()
                didChange = true
            }
            if abs(actionDetailLabel.preferredMaxLayoutWidth - pillTextWidth) > 0.5 {
                actionDetailLabel.preferredMaxLayoutWidth = pillTextWidth
                actionDetailLabel.invalidateIntrinsicContentSize()
                didChange = true
            }
            if didChange {
                view.setNeedsLayout()
            }
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        // Safety net: if dismissed by the system or parent hierarchy removal without
        // passing verification, ensure the pending action is cancelled and never fires.
        if isBeingDismissed || isMovingFromParent || view.window == nil {
            completeIfNeeded(.cancelled)
        }
    }

    // MARK: - Lifecycle Safety
    private func observeLifecycleNotifications() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleAppDidEnterBackground),
            name: UIApplication.didEnterBackgroundNotification,
            object: nil
        )
    }

    @objc private func handleAppDidEnterBackground() {
        // Never allow stale or interrupted gate state to accidentally trigger
        // a protected action when returning to the foreground.
        challenge.invalidate()
        enteredDigits = ""
        refreshAnswerUI()
        dismissWithResult(.cancelled, animated: false)
    }

    // MARK: - UI Construction
    private func setupViewHierarchy() {
        view.backgroundColor = Palette.backdrop

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.alwaysBounceVertical = false
        scrollView.showsVerticalScrollIndicator = false
        view.addSubview(scrollView)

        let centerWrapper = UIView()
        centerWrapper.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(centerWrapper)

        cardView.translatesAutoresizingMaskIntoConstraints = false
        cardView.backgroundColor = Palette.cardBG
        cardView.layer.cornerRadius = 28
        cardView.layer.borderWidth = 2
        cardView.layer.borderColor = Palette.brownMedium.cgColor
        cardView.layer.shadowColor = UIColor.black.cgColor
        cardView.layer.shadowOpacity = 0.22
        cardView.layer.shadowOffset = CGSize(width: 0, height: 8)
        cardView.layer.shadowRadius = 20
        cardView.accessibilityIdentifier = "parentalGateCard"
        centerWrapper.addSubview(cardView)

        // Shield badge
        let badgeContainer = UIView()
        badgeContainer.translatesAutoresizingMaskIntoConstraints = false
        badgeContainer.backgroundColor = Palette.badgeBG
        badgeContainer.layer.cornerRadius = 28
        badgeContainer.layer.borderWidth = 1.5
        badgeContainer.layer.borderColor = Palette.goldBorder.cgColor

        let shieldImage = UIImageView(image: UIImage(systemName: "lock.shield.fill"))
        shieldImage.translatesAutoresizingMaskIntoConstraints = false
        shieldImage.tintColor = Palette.brownDark
        shieldImage.contentMode = .scaleAspectFit
        shieldImage.isAccessibilityElement = false
        badgeContainer.addSubview(shieldImage)

        NSLayoutConstraint.activate([
            badgeContainer.widthAnchor.constraint(equalToConstant: 56),
            badgeContainer.heightAnchor.constraint(equalToConstant: 56),
            shieldImage.centerXAnchor.constraint(equalTo: badgeContainer.centerXAnchor),
            shieldImage.centerYAnchor.constraint(equalTo: badgeContainer.centerYAnchor),
            shieldImage.widthAnchor.constraint(equalToConstant: 28),
            shieldImage.heightAnchor.constraint(equalToConstant: 28)
        ])

        // Title & Subtitle
        let titleLabel = UILabel()
        titleLabel.text = "Parents Only"
        titleLabel.font = .systemFont(ofSize: 24, weight: .bold)
        titleLabel.textColor = Palette.brownDark
        titleLabel.textAlignment = .center
        titleLabel.accessibilityTraits = .header
        titleLabel.accessibilityIdentifier = "parentalGateTitle"

        let subtitleLabel = UILabel()
        subtitleLabel.text = "Ask a parent or guardian to continue."
        subtitleLabel.font = .systemFont(ofSize: 16, weight: .medium)
        subtitleLabel.textColor = Palette.brownMedium
        subtitleLabel.textAlignment = .center
        subtitleLabel.numberOfLines = 0
        subtitleLabel.accessibilityIdentifier = "parentalGateSubtitle"

        // Action context pill
        contextPill.backgroundColor = Palette.badgeBG.withAlphaComponent(0.65)
        contextPill.layer.cornerRadius = 14
        contextPill.layer.borderWidth = 1
        contextPill.layer.borderColor = Palette.goldBorder.cgColor
        contextPill.setContentCompressionResistancePriority(.required, for: .vertical)

        actionTitleLabel.text = action.displayTitle
        actionTitleLabel.font = .systemFont(ofSize: 14, weight: .semibold)
        actionTitleLabel.textColor = Palette.brownDark
        actionTitleLabel.textAlignment = .center
        actionTitleLabel.numberOfLines = 0
        actionTitleLabel.lineBreakMode = .byWordWrapping
        actionTitleLabel.preferredMaxLayoutWidth = 328
        actionTitleLabel.setContentCompressionResistancePriority(.required, for: .vertical)
        actionTitleLabel.setContentHuggingPriority(.required, for: .vertical)

        actionDetailLabel.text = action.detailMessage
        actionDetailLabel.font = .systemFont(ofSize: 13, weight: .regular)
        actionDetailLabel.textColor = Palette.brownMedium
        actionDetailLabel.textAlignment = .center
        actionDetailLabel.numberOfLines = 0
        actionDetailLabel.lineBreakMode = .byWordWrapping
        actionDetailLabel.preferredMaxLayoutWidth = 328
        actionDetailLabel.setContentCompressionResistancePriority(.required, for: .vertical)
        actionDetailLabel.setContentHuggingPriority(.required, for: .vertical)

        let contextStack = UIStackView(arrangedSubviews: [actionTitleLabel, actionDetailLabel])
        contextStack.axis = .vertical
        contextStack.spacing = 3
        contextStack.alignment = .fill
        contextStack.translatesAutoresizingMaskIntoConstraints = false
        contextPill.addSubview(contextStack)

        NSLayoutConstraint.activate([
            contextStack.topAnchor.constraint(equalTo: contextPill.topAnchor, constant: 10),
            contextStack.bottomAnchor.constraint(equalTo: contextPill.bottomAnchor, constant: -10),
            contextStack.leadingAnchor.constraint(equalTo: contextPill.leadingAnchor, constant: 14),
            contextStack.trailingAnchor.constraint(equalTo: contextPill.trailingAnchor, constant: -14)
        ])

        // Challenge Box
        let challengeCard = UIView()
        challengeCard.backgroundColor = .white
        challengeCard.layer.cornerRadius = 18
        challengeCard.layer.borderWidth = 1.5
        challengeCard.layer.borderColor = Palette.goldBorder.cgColor

        let instructionLabel = UILabel()
        instructionLabel.text = "Solve this problem to continue:"
        instructionLabel.font = .systemFont(ofSize: 14, weight: .medium)
        instructionLabel.textColor = Palette.brownMedium
        instructionLabel.textAlignment = .center

        promptLabel.font = .monospacedDigitSystemFont(ofSize: 30, weight: .bold)
        promptLabel.textColor = Palette.brownDark
        promptLabel.textAlignment = .center
        promptLabel.accessibilityIdentifier = "parentalGatePrompt"

        answerBox.backgroundColor = Palette.answerBG
        answerBox.layer.cornerRadius = 12
        answerBox.layer.borderWidth = 1.5
        answerBox.layer.borderColor = Palette.brownMedium.withAlphaComponent(0.45).cgColor
        answerBox.translatesAutoresizingMaskIntoConstraints = false

        answerLabel.translatesAutoresizingMaskIntoConstraints = false
        answerLabel.font = .monospacedDigitSystemFont(ofSize: 26, weight: .semibold)
        answerLabel.textAlignment = .center
        answerLabel.accessibilityIdentifier = "parentalGateAnswerDisplay"
        answerBox.addSubview(answerLabel)

        NSLayoutConstraint.activate([
            answerBox.heightAnchor.constraint(equalToConstant: 48),
            answerLabel.centerYAnchor.constraint(equalTo: answerBox.centerYAnchor),
            answerLabel.leadingAnchor.constraint(equalTo: answerBox.leadingAnchor, constant: 12),
            answerLabel.trailingAnchor.constraint(equalTo: answerBox.trailingAnchor, constant: -12)
        ])

        let challengeStack = UIStackView(arrangedSubviews: [instructionLabel, promptLabel, answerBox])
        challengeStack.axis = .vertical
        challengeStack.spacing = 10
        challengeStack.translatesAutoresizingMaskIntoConstraints = false
        challengeCard.addSubview(challengeStack)

        NSLayoutConstraint.activate([
            challengeStack.topAnchor.constraint(equalTo: challengeCard.topAnchor, constant: 14),
            challengeStack.bottomAnchor.constraint(equalTo: challengeCard.bottomAnchor, constant: -14),
            challengeStack.leadingAnchor.constraint(equalTo: challengeCard.leadingAnchor, constant: 16),
            challengeStack.trailingAnchor.constraint(equalTo: challengeCard.trailingAnchor, constant: -16)
        ])

        // Error label
        errorLabel.font = .systemFont(ofSize: 14, weight: .medium)
        errorLabel.textColor = .systemRed
        errorLabel.textAlignment = .center
        errorLabel.numberOfLines = 0
        errorLabel.isHidden = true
        errorLabel.accessibilityIdentifier = "parentalGateError"

        // Numeric Keypad (3 x 4)
        let keypadStack = buildNumericKeypad()

        // Action Buttons (Cancel & Continue)
        cancelButton.setTitle("Cancel", for: .normal)
        cancelButton.titleLabel?.font = .systemFont(ofSize: 17, weight: .semibold)
        cancelButton.setTitleColor(Palette.brownDark, for: .normal)
        cancelButton.backgroundColor = .white
        cancelButton.layer.cornerRadius = 24
        cancelButton.layer.borderWidth = 1.5
        cancelButton.layer.borderColor = Palette.brownMedium.cgColor
        cancelButton.heightAnchor.constraint(equalToConstant: 48).isActive = true
        cancelButton.accessibilityIdentifier = "parentalGateCancelButton"
        cancelButton.addTarget(self, action: #selector(cancelTapped), for: .touchUpInside)

        continueButton.setTitle("Continue", for: .normal)
        continueButton.titleLabel?.font = .systemFont(ofSize: 17, weight: .semibold)
        continueButton.setTitleColor(.white, for: .normal)
        continueButton.backgroundColor = Palette.brownCTA
        continueButton.layer.cornerRadius = 24
        continueButton.heightAnchor.constraint(equalToConstant: 48).isActive = true
        continueButton.accessibilityIdentifier = "parentalGateContinueButton"
        continueButton.addTarget(self, action: #selector(continueTapped), for: .touchUpInside)

        let buttonsStack = UIStackView(arrangedSubviews: [cancelButton, continueButton])
        buttonsStack.axis = .horizontal
        buttonsStack.distribution = .fillEqually
        buttonsStack.spacing = 12

        // Assemble card content
        let badgeWrapper = UIStackView(arrangedSubviews: [badgeContainer])
        badgeWrapper.axis = .vertical
        badgeWrapper.alignment = .center

        let mainStack = UIStackView(arrangedSubviews: [
            badgeWrapper,
            titleLabel,
            subtitleLabel,
            contextPill,
            challengeCard,
            errorLabel,
            keypadStack,
            buttonsStack
        ])
        mainStack.axis = .vertical
        mainStack.spacing = 12
        mainStack.setCustomSpacing(6, after: titleLabel)
        mainStack.setCustomSpacing(14, after: keypadStack)
        mainStack.translatesAutoresizingMaskIntoConstraints = false
        cardView.addSubview(mainStack)

        let preferredWidth = cardView.widthAnchor.constraint(equalToConstant: 400)
        preferredWidth.priority = .defaultHigh

        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),

            centerWrapper.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
            centerWrapper.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),
            centerWrapper.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor),
            centerWrapper.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor),
            centerWrapper.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor),
            centerWrapper.heightAnchor.constraint(greaterThanOrEqualTo: scrollView.frameLayoutGuide.heightAnchor),

            cardView.centerXAnchor.constraint(equalTo: centerWrapper.centerXAnchor),
            cardView.centerYAnchor.constraint(equalTo: centerWrapper.centerYAnchor),
            cardView.topAnchor.constraint(greaterThanOrEqualTo: centerWrapper.topAnchor, constant: 16),
            cardView.bottomAnchor.constraint(lessThanOrEqualTo: centerWrapper.bottomAnchor, constant: -16),
            cardView.leadingAnchor.constraint(greaterThanOrEqualTo: centerWrapper.leadingAnchor, constant: 20),
            cardView.trailingAnchor.constraint(lessThanOrEqualTo: centerWrapper.trailingAnchor, constant: -20),
            preferredWidth,

            mainStack.topAnchor.constraint(equalTo: cardView.topAnchor, constant: 22),
            mainStack.bottomAnchor.constraint(equalTo: cardView.bottomAnchor, constant: -22),
            mainStack.leadingAnchor.constraint(equalTo: cardView.leadingAnchor, constant: 22),
            mainStack.trailingAnchor.constraint(equalTo: cardView.trailingAnchor, constant: -22)
        ])
    }

    private func buildNumericKeypad() -> UIStackView {
        let rows: [[String]] = [
            ["1", "2", "3"],
            ["4", "5", "6"],
            ["7", "8", "9"],
            ["Clear", "0", "⌫"]
        ]

        let verticalStack = UIStackView()
        verticalStack.axis = .vertical
        verticalStack.spacing = 8

        for row in rows {
            let rowStack = UIStackView()
            rowStack.axis = .horizontal
            rowStack.distribution = .fillEqually
            rowStack.spacing = 8

            for key in row {
                let button = makeKeypadButton(title: key)
                rowStack.addArrangedSubview(button)
            }
            verticalStack.addArrangedSubview(rowStack)
        }
        return verticalStack
    }

    private func makeKeypadButton(title: String) -> UIButton {
        let button = UIButton(type: .system)
        button.setTitle(title, for: .normal)
        button.setTitleColor(Palette.brownDark, for: .normal)
        button.backgroundColor = .white
        button.layer.cornerRadius = 18
        button.layer.borderWidth = 1
        button.layer.borderColor = Palette.goldBorder.cgColor
        button.heightAnchor.constraint(equalToConstant: 46).isActive = true

        if title == "Clear" {
            button.titleLabel?.font = .systemFont(ofSize: 15, weight: .semibold)
            button.setTitleColor(Palette.brownMedium, for: .normal)
            button.accessibilityLabel = "Clear answer"
            button.accessibilityIdentifier = "parentalGateKeyClear"
            button.addTarget(self, action: #selector(clearTapped), for: .touchUpInside)
        } else if title == "⌫" {
            button.titleLabel?.font = .systemFont(ofSize: 20, weight: .medium)
            button.accessibilityLabel = "Delete digit"
            button.accessibilityIdentifier = "parentalGateKeyDelete"
            button.addTarget(self, action: #selector(deleteTapped), for: .touchUpInside)
        } else {
            button.titleLabel?.font = .monospacedDigitSystemFont(ofSize: 20, weight: .semibold)
            button.accessibilityLabel = title
            button.accessibilityIdentifier = "parentalGateKey_\(title)"
            button.addTarget(self, action: #selector(digitTapped(_:)), for: .touchUpInside)
        }
        return button
    }

    // MARK: - Hardware Keyboard Support (iPad Magic Keyboard / Simulator)
    override var canBecomeFirstResponder: Bool { true }

    override var keyCommands: [UIKeyCommand]? {
        var commands: [UIKeyCommand] = (0...9).map { digit in
            UIKeyCommand(input: "\(digit)", modifierFlags: [], action: #selector(handleKeyDigit(_:)))
        }
        commands.append(UIKeyCommand(input: "\u{8}", modifierFlags: [], action: #selector(deleteTapped)))
        commands.append(UIKeyCommand(input: "\r", modifierFlags: [], action: #selector(continueTapped)))
        commands.append(UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(cancelTapped)))
        return commands
    }

    @objc private func handleKeyDigit(_ command: UIKeyCommand) {
        guard let digit = command.input else { return }
        appendDigit(digit)
    }

    // MARK: - Input Handling
    @objc private func digitTapped(_ sender: UIButton) {
        guard let digit = sender.title(for: .normal) else { return }
        appendDigit(digit)
    }

    private func appendDigit(_ digit: String) {
        guard !hasCompleted, enteredDigits.count < maxInputDigits else { return }
        enteredDigits.append(digit)
        hideError()
        refreshAnswerUI()
    }

    @objc private func deleteTapped() {
        guard !hasCompleted, !enteredDigits.isEmpty else { return }
        enteredDigits.removeLast()
        hideError()
        refreshAnswerUI()
    }

    @objc private func clearTapped() {
        guard !hasCompleted else { return }
        enteredDigits = ""
        hideError()
        refreshAnswerUI()
    }

    @objc private func cancelTapped() {
        challenge.invalidate()
        dismissWithResult(.cancelled, animated: true)
    }

    @objc private func continueTapped() {
        guard !hasCompleted, !enteredDigits.isEmpty else { return }

        let result = challenge.validate(answer: enteredDigits)
        switch result {
        case .valid:
            let verifiedID = challenge.id
            dismissWithResult(.authorized(challengeID: verifiedID), animated: true)

        case .invalid:
            failedAttemptsOnCurrentChallenge += 1
            enteredDigits = ""
            refreshAnswerUI()
            shakeAnswerBox()

            if failedAttemptsOnCurrentChallenge >= maxFailedAttemptsPerChallenge {
                let previous = challenge
                challenge.invalidate()
                challenge = challengeProvider(previous)
                failedAttemptsOnCurrentChallenge = 0
                refreshChallengeUI()
                showError("Incorrect answer. Please solve the new problem.")
            } else {
                showError("Incorrect answer. Please ask a parent to try again.")
            }

        case .alreadyConsumed:
            dismissWithResult(.cancelled, animated: true)
        }
    }

    // MARK: - UI Updates
    private func refreshChallengeUI() {
        promptLabel.text = challenge.promptText
        promptLabel.accessibilityLabel = challenge.accessibilityPrompt
    }

    private func refreshAnswerUI() {
        if enteredDigits.isEmpty {
            answerLabel.text = "Enter answer"
            answerLabel.textColor = Palette.brownMedium.withAlphaComponent(0.55)
            answerLabel.accessibilityValue = "Empty"
            continueButton.isEnabled = false
            continueButton.alpha = 0.45
        } else {
            answerLabel.text = enteredDigits
            answerLabel.textColor = Palette.brownDark
            answerLabel.accessibilityValue = enteredDigits
            continueButton.isEnabled = true
            continueButton.alpha = 1.0
        }
    }

    private func showError(_ message: String) {
        errorLabel.text = message
        errorLabel.isHidden = false
        answerBox.layer.borderColor = UIColor.systemRed.cgColor
        UIAccessibility.post(notification: .announcement, argument: message)
    }

    private func hideError() {
        errorLabel.isHidden = true
        answerBox.layer.borderColor = Palette.brownMedium.withAlphaComponent(0.45).cgColor
    }

    private func shakeAnswerBox() {
        let anim = CAKeyframeAnimation(keyPath: "transform.translation.x")
        anim.timingFunction = CAMediaTimingFunction(name: .linear)
        anim.duration = 0.4
        anim.values = [-10, 10, -7, 7, -4, 4, 0]
        answerBox.layer.add(anim, forKey: "shake")
    }

    // MARK: - Completion
    private func dismissWithResult(_ result: Result, animated: Bool) {
        guard !hasCompleted else { return }
        hasCompleted = true

        let callback = onComplete
        onComplete = nil

        if presentingViewController != nil {
            dismiss(animated: animated) {
                callback?(result)
            }
        } else {
            callback?(result)
        }
    }

    private func completeIfNeeded(_ result: Result) {
        guard !hasCompleted else { return }
        hasCompleted = true
        let callback = onComplete
        onComplete = nil
        callback?(result)
    }
}
