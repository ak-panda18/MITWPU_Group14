import Foundation

/// Protected actions that require completing the mandatory, non-disableable
/// Kids Category parental gate before execution.
nonisolated enum ParentalGateAction: Sendable {
    case externalLink(title: String?, url: URL)
    case googleSignIn
    case appleSignIn
    case createAccount
    case forgotPassword
    case editPersonalInfo
    case manageAnalyticsPIN
    case changeAnalyticsPIN
    case recoverAnalyticsPIN
    case logOut
    case deleteAccount
    case choosePhonicsExercise
    case custom(title: String, detail: String)

    /// Concise adult-facing title shown in the parental gate prompt.
    var displayTitle: String {
        switch self {
        case .externalLink(let title, let url):
            if let title, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return title
            }
            return url.host ?? "External Website"
        case .googleSignIn:
            return "Sign in with Google"
        case .appleSignIn:
            return "Sign in with Apple"
        case .createAccount:
            return "Create Account"
        case .forgotPassword:
            return "Reset Password"
        case .editPersonalInfo:
            return "Edit Personal Info"
        case .manageAnalyticsPIN:
            return "Set Analytics PIN"
        case .changeAnalyticsPIN:
            return "Change Analytics PIN"
        case .recoverAnalyticsPIN:
            return "Reset Analytics PIN"
        case .logOut:
            return "Log Out"
        case .deleteAccount:
            return "Delete Account"
        case .choosePhonicsExercise:
            return "Choose Your Own Game"
        case .custom(let title, _):
            return title
        }
    }

    /// Direct, concise adult-facing instruction explaining what happens next.
    var detailMessage: String {
        switch self {
        case .externalLink:
            return "Opens a website outside Aksharr."
        case .googleSignIn:
            return "Continue to Google Sign-In."
        case .appleSignIn:
            return "Continue to Sign in with Apple."
        case .createAccount:
            return "Approve creating a new Aksharr account."
        case .forgotPassword:
            return "Send a password reset link to your email."
        case .editPersonalInfo:
            return "Update your child's profile details."
        case .manageAnalyticsPIN:
            return "Create a PIN to lock Progress Analytics."
        case .changeAnalyticsPIN:
            return "Update the Analytics Lock PIN."
        case .recoverAnalyticsPIN:
            return "Verify your account to clear the Analytics PIN."
        case .logOut:
            return "Sign out of the current account."
        case .deleteAccount:
            return "Permanently delete this account and its data."
        case .choosePhonicsExercise:
            return "Unlock manual phonics exercise selection."
        case .custom(_, let detail):
            return detail
        }
    }
}
