import Foundation

/// A single-use adult-level arithmetic challenge for the mandatory parental gate.
///
/// The expected answer is kept private and is never exposed in UI strings or
/// accessibility metadata. Once validated successfully or invalidated, the
/// challenge cannot be reused.
nonisolated struct ParentalGateChallenge: Sendable {

    enum ValidationResult: Equatable, Sendable {
        case valid
        case invalid
        case alreadyConsumed
    }

    /// Operands chosen to require multi-digit mental multiplication appropriate
    /// for adults while avoiding trivial single-digit or round-ten problems
    /// easily solved or guessed by children aged 6–12.
    private static let firstOperands: [Int]  = [13, 14, 15, 16, 17, 18, 19, 21, 22, 23, 24]
    private static let secondOperands: [Int] = [6, 7, 8, 9]

    let id: UUID
    let firstOperand: Int
    let secondOperand: Int
    private let expectedAnswer: Int
    private(set) var isConsumed: Bool = false

    /// Human-readable math equation without revealing the answer.
    var promptText: String {
        "\(firstOperand) × \(secondOperand) = ?"
    }

    /// VoiceOver-friendly prompt that never exposes the answer.
    var accessibilityPrompt: String {
        "What is \(firstOperand) multiplied by \(secondOperand)?"
    }

    init(firstOperand: Int, secondOperand: Int, id: UUID = UUID()) {
        self.id = id
        self.firstOperand = firstOperand
        self.secondOperand = secondOperand
        self.expectedAnswer = firstOperand * secondOperand
    }

    /// Generates a fresh random challenge, optionally avoiding the immediately
    /// preceding operand pair.
    static func generate(excluding previous: ParentalGateChallenge? = nil) -> ParentalGateChallenge {
        for _ in 0..<12 {
            let a = firstOperands.randomElement() ?? 17
            let b = secondOperands.randomElement() ?? 7
            if let previous, previous.firstOperand == a && previous.secondOperand == b {
                continue
            }
            return ParentalGateChallenge(firstOperand: a, secondOperand: b)
        }
        return ParentalGateChallenge(firstOperand: 17, secondOperand: 8)
    }

    /// Validates a user-entered string against this single-use challenge.
    /// Consumes the challenge immediately upon a valid answer so it cannot be reused.
    mutating func validate(answer rawInput: String) -> ValidationResult {
        guard !isConsumed else { return .alreadyConsumed }

        let trimmed = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              trimmed.allSatisfy({ $0.isASCII && $0.isNumber }),
              let parsed = Int(trimmed) else {
            return .invalid
        }

        if parsed == expectedAnswer {
            isConsumed = true
            return .valid
        }
        return .invalid
    }

    /// Permanently invalidates this challenge (for cancellation, dismissal, or
    /// rotation after repeated failed attempts).
    mutating func invalidate() {
        isConsumed = true
    }
}
