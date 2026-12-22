import UIKit
import FirebaseCore
import FirebaseAuth
import FirebaseFirestore
import GoogleSignIn
import AuthenticationServices
import CryptoKit
import Security
import UserNotifications
import CoreData
import os.log

private let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "AksharApp", category: "ProfileViewController")

class Profile_ViewController: UIViewController,
                              EditPersonalInfoDelegate, SetPINDelegate,
                              UIImagePickerControllerDelegate, UINavigationControllerDelegate {

    // MARK: - Injected
    var analyticsStore: AnalyticsStore!
    var checkpointHistoryManager: CheckpointHistoryManager!
    var childManager: ChildManager!
    var profileStore: ProfileStore!

    // MARK: - Outlets: Cards
    @IBOutlet weak var streakCard: UIView!
    @IBOutlet weak var privacyCard: UIView!
    @IBOutlet weak var personalInfoBackground: UIView!
    @IBOutlet weak var remindersCard: UIView!
    @IBOutlet weak var ParentalControlCard: UIView!

    // MARK: - Outlets: Streak
    @IBOutlet weak var mondayStreak: UIView!
    @IBOutlet weak var tuesdayStreak: UIView!
    @IBOutlet weak var wednesdayStreak: UIView!
    @IBOutlet weak var thursdayStreak: UIView!
    @IBOutlet weak var fridayStreak: UIView!
    @IBOutlet weak var saturdayStreak: UIView!
    @IBOutlet weak var sundayStreak: UIView!
    @IBOutlet weak var streakNumber: UILabel!

    // MARK: - Outlets: Header
    @IBOutlet weak var profileImage: UIImageView!
    @IBOutlet weak var profileName: UILabel!

    // MARK: - Outlets: Personal Info
    @IBOutlet weak var firstName: UILabel!
    @IBOutlet weak var lastName: UILabel!
    @IBOutlet weak var gender: UILabel!
    @IBOutlet weak var age: UILabel!
    @IBOutlet weak var editProfileButton: UIButton!

    // MARK: - Outlets: Reminders
    @IBOutlet weak var mondayReminder: UIButton!
    @IBOutlet weak var tuesdayReminder: UIButton!
    @IBOutlet weak var wednesdayReminder: UIButton!
    @IBOutlet weak var thursdayReminder: UIButton!
    @IBOutlet weak var fridayReminder: UIButton!
    @IBOutlet weak var saturdayReminder: UIButton!
    @IBOutlet weak var sundayReminder: UIButton!
    @IBOutlet weak var reminderSwitch: UISwitch!

    // MARK: - Outlets: Parental
    @IBOutlet weak var setPinButton: UIButton!
    @IBOutlet weak var forgotPINButton: UIButton!

    // MARK: - Outlets: Account
    @IBOutlet weak var deleteAccountButton: UIButton!
    @IBOutlet weak var logOutButton: UIButton!

    // MARK: - Constants
    private let yellowOn = UIColor(red: 255/255, green: 231/255, blue: 131/255, alpha: 1.0)
    private let whiteOff = UIColor.white

    /// Short-lived synchronous flag set only after passing the mandatory parental gate
    /// to permit the storyboard `editProfile` segue.
    private var isAuthorizedEditProfileTransition = false

    /// Fresh raw nonce used exclusively during Sign in with Apple re-authentication for PIN recovery.
    private var currentAppleReauthNonce: String?

    private var dayButtons: [UIButton] {
        [mondayReminder, tuesdayReminder, wednesdayReminder,
         thursdayReminder, fridayReminder, saturdayReminder, sundayReminder]
            .compactMap { $0 }
    }

    // FIX 1: childUID is now guaranteed to be the Firebase UID.
    // The old fallback to CoreData UUID or the literal "default" caused all profiles
    // to share the same UserDefaults keys whenever uid or id was nil.
    private var childUID: String {
        guard let uid = Auth.auth().currentUser?.uid else {
            assertionFailure("childUID accessed before Firebase auth — this should never happen")
            // Safe fallback: prefix ensures it never collides with a real Firebase UID
            return "local_\(childManager.currentChild.id?.uuidString ?? "unknown")"
        }
        return uid
    }

    // MARK: - Lifecycle
    private func verifyDependencies() {
        assert(analyticsStore != nil, "analyticsStore was not injected into \(type(of: self))")
        assert(checkpointHistoryManager != nil, "checkpointHistoryManager was not injected into \(type(of: self))")
        assert(childManager != nil, "childManager was not injected into \(type(of: self))")
        assert(profileStore != nil, "profileStore was not injected into \(type(of: self))")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        verifyDependencies()
        applyCardStyles()
        setupStreakViews()
        setupProfileImageTap()
        setupProgressStatisticsRow()
        loadProfileData()
        updateStreakCard()
        fetchProfileInfoFromFirestore()  // syncs name/gender/age/PIN from Firestore
        loadReminderState()
        checkPINStatus()

        // Pull latest reminder prefs from Firestore and refresh UI once they arrive.
        profileStore.fetchSettings(uid: childUID) { [weak self] enabled, days, _, _ in
            guard let self else { return }
            self.reminderSwitch.isOn = enabled
            self.setDayButtonsInteractive(enabled)
            for (i, btn) in self.dayButtons.enumerated() {
                btn.backgroundColor = days[i] ? self.yellowOn : self.whiteOff
            }
        }

        // Recalculate the streak when the app returns from the background
        let nc = NotificationCenter.default
        nc.addObserver(self, selector: #selector(appDidBecomeActive),
                       name: UIApplication.didBecomeActiveNotification, object: nil)
        nc.addObserver(self, selector: #selector(streakStoreDidUpdate),
                       name: .streakDidUpdate, object: nil)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        updateStreakCard()
    }

    @objc private func appDidBecomeActive() {
        updateStreakCard()
    }

    // .streakDidUpdate can be posted from a Firestore/iCloud callback, so hop to main before touching UI.
    @objc private func streakStoreDidUpdate() {
        DispatchQueue.main.async { [weak self] in self?.updateStreakCard() }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
    }

    // MARK: - Profile Data

    // Firestore path: users/{uid}/profile/info
    // Fields: firstName, lastName, gender, age, pin
    private func infoRef(uid: String) -> DocumentReference {
        Firestore.firestore()
            .collection("users").document(uid)
            .collection("profile").document("info")
    }

    /// Renders whatever is currently in CoreData. Called immediately so the
    /// screen is never blank while the Firestore fetch is in flight.
    private func loadProfileData() {
        let child        = childManager.currentChild
        let firebaseName = Auth.auth().currentUser?.displayName

        let resolvedFirstName: String
        let resolvedLastName: String

        if let saved = child.firstName?.nilIfEmpty {
            resolvedFirstName = saved
            resolvedLastName  = child.lastName ?? ""
        } else {
            let fullName  = child.name?.nilIfEmpty ?? firebaseName ?? ""
            let parts     = fullName.split(separator: " ", maxSplits: 1).map(String.init)
            resolvedFirstName = parts.first ?? fullName
            resolvedLastName  = parts.count > 1 ? parts[1] : (child.lastName ?? "")

            if !resolvedFirstName.isEmpty {
                child.firstName = resolvedFirstName
                child.lastName  = resolvedLastName
                childManager.saveProfileData()
            }
        }

        let displayName = resolvedFirstName.nilIfEmpty ?? firebaseName ?? "Profile"
        logger.debug("ProfileVC: loading profile for child id=\(child.id?.uuidString ?? "nil") name=\(child.name ?? "nil")")

        applyProfileUI(
            firstName:   resolvedFirstName,
            lastName:    resolvedLastName,
            gender:      child.gender ?? "",
            age:         child.age == 0 ? "" : String(child.age),
            displayName: displayName
        )
    }

    /// Pulls the authoritative profile info from Firestore and overwrites
    /// CoreData + UI. This is what makes edits show up cross-device.
    private func fetchProfileInfoFromFirestore() {
        infoRef(uid: childUID).getDocument { [weak self] snapshot, error in
            guard let self, let data = snapshot?.data(), error == nil else {
                if let error { logger.error("ProfileVC: fetchProfileInfo failed – \(error)") }
                return
            }
            
            let child = self.childManager.currentChild
            if let fn = data["firstName"] as? String { child.firstName = fn; if !fn.isEmpty { child.name = fn } }
            if let ln = data["lastName"]  as? String { child.lastName  = ln }
            if let gn = data["gender"]    as? String { child.gender    = gn }
            if let ag = data["age"]       as? Int    { child.age       = Int16(ag) }
            self.childManager.saveProfileData()

            if let pin = data["pin"] as? String {
                UserDefaults.standard.set(pin, forKey: self.pinKey)
            } else {
                UserDefaults.standard.removeObject(forKey: self.pinKey)
            }

            DispatchQueue.main.async {
                let first = child.firstName ?? ""
                self.applyProfileUI(
                    firstName:   first,
                    lastName:    child.lastName ?? "",
                    gender:      child.gender ?? "",
                    age:         child.age == 0 ? "" : String(child.age),
                    displayName: first.nilIfEmpty ?? Auth.auth().currentUser?.displayName ?? "Profile"
                )
                self.checkPINStatus()
            }
        }
    }

    /// Writes profile info to Firestore. Call this whenever info changes.
    func saveProfileInfoToFirestore(firstName fn: String, lastName ln: String,
                                    age: Int16, gender gn: String) {
        var payload: [String: Any] = [
            "firstName": fn,
            "lastName":  ln,
            "gender":    gn,
            "age":       Int(age)
        ]
        // Carry the PIN along so it isn't wiped on a partial update
        if let pin = UserDefaults.standard.string(forKey: pinKey) {
            payload["pin"] = pin
        }
        infoRef(uid: childUID).setData(payload, merge: true) { error in
            if let error { logger.error("ProfileVC: saveProfileInfo failed – \(error)") }
        }
    }

    private func applyProfileUI(firstName fn: String, lastName ln: String,
                                 gender gn: String, age ag: String, displayName: String) {
        profileName.text = displayName
        firstName.text   = fn
        lastName.text    = ln
        gender.text      = gn
        age.text         = ag

        profileImage.layer.cornerRadius  = profileImage.frame.width / 2
        profileImage.layer.masksToBounds = true
        profileImage.contentMode         = .scaleAspectFill

        let child = childManager.currentChild
        if let data = child.profileImageData, let img = UIImage(data: data) {
            profileImage.image = img
            removeCameraOverlay()
            showPencilButton(true)
        } else {
            profileImage.image           = nil
            profileImage.backgroundColor = UIColor.systemGray5
            addCameraOverlay()
            showPencilButton(false)
        }
    }

    // MARK: - Streak Card
    // Single source of truth: StreakStore (the same data Home uses). It is UID-scoped,
    // persisted locally, and synced through Firestore (users/{uid}/streak/record).
    private func updateStreakCard() {
        let store = StreakStore.shared
        streakNumber.text = "\(store.currentStreakLength)"

        let dayViews = [mondayStreak, tuesdayStreak, wednesdayStreak,
                        thursdayStreak, fridayStreak, saturdayStreak, sundayStreak]

        for (view, day) in zip(dayViews, store.currentWeekGrid()) {
            guard let view else { continue }
            let label = view.subviews.first(where: { $0 is UILabel }) as? UILabel

            switch day.status {
            case .today:
                // Today: solid blue fill regardless of visited state
                view.backgroundColor   = UIColor.systemBlue
                view.layer.borderColor = UIColor.systemBlue.cgColor
                label?.textColor       = .white
            case .visited:
                // Past day visited: solid green fill
                view.backgroundColor   = UIColor(red: 0.25, green: 0.80, blue: 0.35, alpha: 1.0)
                view.layer.borderColor = UIColor.clear.cgColor
                label?.textColor       = .white
            case .missed:
                // Past day missed: red outline, no fill
                view.backgroundColor   = .white
                view.layer.borderColor = UIColor.systemRed.cgColor
                label?.textColor       = .systemRed
            case .future:
                // Future day: neutral grey outline
                view.backgroundColor   = .white
                view.layer.borderColor = UIColor.systemGray4.cgColor
                label?.textColor       = .systemGray
            }
        }
    }

    // MARK: - Reminders
    private func loadReminderState() {
        let uid     = childUID
        let enabled = profileStore.isReminderEnabled(uid: uid)
        let days    = profileStore.reminderDays(uid: uid)

        reminderSwitch.isOn = enabled
        setDayButtonsInteractive(enabled)

        for (i, btn) in dayButtons.enumerated() {
            btn.tintColor           = .clear
            btn.layer.cornerRadius  = btn.bounds.height / 2
            btn.layer.masksToBounds = true
            btn.setTitleColor(.black, for: .normal)
            btn.backgroundColor = days[i] ? yellowOn : whiteOff
        }
    }

    @IBAction func toggleReminderDay(_ sender: UIButton) {
        guard let i = dayButtons.firstIndex(of: sender) else { return }
        var days = profileStore.reminderDays(uid: childUID)
        days[i]  = !days[i]
        profileStore.setReminderDays(days, uid: childUID)
        sender.backgroundColor = days[i] ? yellowOn : whiteOff
        profileStore.scheduleNotifications(uid: childUID)
    }

    @IBAction func reminderSwitchToggled(_ sender: UISwitch) {
        profileStore.setReminderEnabled(sender.isOn, uid: childUID)
        setDayButtonsInteractive(sender.isOn)
        if sender.isOn {
            profileStore.scheduleNotifications(uid: childUID)
        } else {
            profileStore.cancelAllNotifications()
        }
    }

    @IBAction func setReminderTimeTapped(_ sender: UIButton) {
        let alert  = UIAlertController(title: "Reminder Time", message: "\n\n\n\n\n\n", preferredStyle: .alert)
        let picker = UIDatePicker()
        picker.datePickerMode           = .time
        picker.preferredDatePickerStyle = .wheels
        picker.translatesAutoresizingMaskIntoConstraints = false

        var comps    = DateComponents()
        comps.hour   = profileStore.reminderHour(uid: childUID)
        comps.minute = profileStore.reminderMinute(uid: childUID)
        if let date  = Calendar.current.date(from: comps) { picker.date = date }

        alert.view.addSubview(picker)
        NSLayoutConstraint.activate([
            picker.centerXAnchor.constraint(equalTo: alert.view.centerXAnchor),
            picker.topAnchor.constraint(equalTo: alert.view.topAnchor, constant: 50),
        ])
        alert.addAction(UIAlertAction(title: "Save", style: .default) { [weak self] _ in
            guard let self else { return }
            let c = Calendar.current.dateComponents([.hour, .minute], from: picker.date)
            self.profileStore.setReminderTime(hour: c.hour ?? 17, minute: c.minute ?? 0, uid: self.childUID)
            self.profileStore.scheduleNotifications(uid: self.childUID)
        })
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        present(alert, animated: true)
    }

    private func setDayButtonsInteractive(_ on: Bool) {
        dayButtons.forEach {
            $0.isEnabled = on
            $0.alpha     = on ? 1.0 : 0.5
        }
    }

    // MARK: - Profile Image
    private func setupProfileImageTap() {
        let tap = UITapGestureRecognizer(target: self, action: #selector(profileImageTapped))
        profileImage.isUserInteractionEnabled = true
        profileImage.addGestureRecognizer(tap)
        setupPencilButton()
    }

    private func setupPencilButton() {
        guard let parent = profileImage.superview else { return }
        guard parent.viewWithTag(9002) == nil else { return }

        let size: CGFloat = 28
        let pencilButton  = UIButton(type: .system)
        pencilButton.tag  = 9002
        pencilButton.translatesAutoresizingMaskIntoConstraints = false

        let config = UIImage.SymbolConfiguration(pointSize: 12, weight: .bold)
        pencilButton.setImage(UIImage(systemName: "pencil", withConfiguration: config), for: .normal)
        pencilButton.tintColor        = UIColor(red: 0.38, green: 0.22, blue: 0.09, alpha: 1.0)
        pencilButton.backgroundColor  = UIColor(red: 1.0, green: 0.87, blue: 0.51, alpha: 1.0)
        pencilButton.layer.cornerRadius  = size / 2
        pencilButton.layer.masksToBounds = false
        pencilButton.layer.shadowColor   = UIColor.black.cgColor
        pencilButton.layer.shadowOpacity = 0.18
        pencilButton.layer.shadowOffset  = CGSize(width: 0, height: 1)
        pencilButton.layer.shadowRadius  = 3
        pencilButton.isHidden = true

        pencilButton.addTarget(self, action: #selector(profileImageTapped), for: .touchUpInside)
        parent.addSubview(pencilButton)

        NSLayoutConstraint.activate([
            pencilButton.widthAnchor.constraint(equalToConstant: size),
            pencilButton.heightAnchor.constraint(equalToConstant: size),
            pencilButton.trailingAnchor.constraint(equalTo: profileImage.trailingAnchor, constant: 2),
            pencilButton.bottomAnchor.constraint(equalTo: profileImage.bottomAnchor, constant: 2)
        ])
    }

    private func showPencilButton(_ visible: Bool) {
        profileImage.superview?.viewWithTag(9002)?.isHidden = !visible
    }

//    @objc private func profileImageTapped() {
//        let alert = UIAlertController(title: "Profile Photo", message: nil, preferredStyle: .actionSheet)
//        alert.addAction(UIAlertAction(title: "Take Photo",          style: .default) { [weak self] _ in self?.openPicker(.camera) })
//        alert.addAction(UIAlertAction(title: "Choose from Library", style: .default) { [weak self] _ in self?.openPicker(.photoLibrary) })
//        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
//        if let pop = alert.popoverPresentationController {
//            pop.sourceView = profileImage
//            pop.sourceRect = profileImage.bounds
//        }
//        present(alert, animated: true)
//    }
    @objc private func profileImageTapped() {

        let alert = UIAlertController(
            title: "Profile Photo",
            message: nil,
            preferredStyle: .actionSheet
        )

        alert.addAction(UIAlertAction(
            title: "Take Photo",
            style: .default
        ) { [weak self] _ in
            self?.openPicker(.camera)
        })

        alert.addAction(UIAlertAction(
            title: "Choose from Library",
            style: .default
        ) { [weak self] _ in
            self?.openPicker(.photoLibrary)
        })

        // Show remove option only if photo exists
        if profileImage.image != nil {

            alert.addAction(UIAlertAction(
                title: "Remove Photo",
                style: .destructive
            ) { [weak self] _ in

                guard let self else { return }

                let child = childManager.currentChild
                child.profileImageData = nil

                childManager.saveProfileData()

                // Restore default grey profile state immediately
                profileImage.image = nil
                profileImage.backgroundColor = UIColor.systemGray5

                addCameraOverlay()
                showPencilButton(false)

                // Update other screens immediately
                NotificationCenter.default.post(
                    name: .profileImageDidChange,
                    object: nil
                )
            })
        }

        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))

        if let pop = alert.popoverPresentationController {
            pop.sourceView = profileImage
            pop.sourceRect = profileImage.bounds
        }

        present(alert, animated: true)
    }

    private func openPicker(_ source: UIImagePickerController.SourceType) {
        guard UIImagePickerController.isSourceTypeAvailable(source) else { return }
        let p = UIImagePickerController()
        p.sourceType = source; p.allowsEditing = true; p.delegate = self
        present(p, animated: true)
    }

    func imagePickerController(_ picker: UIImagePickerController,
                               didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
        picker.dismiss(animated: true)
        guard let img = (info[.editedImage] ?? info[.originalImage]) as? UIImage else { return }
        profileImage.image = img
        removeCameraOverlay()
        showPencilButton(true)
        NotificationCenter.default.post(name: .profileImageDidChange, object: img)
        let child = childManager.currentChild
        child.profileImageData = img.jpegData(compressionQuality: 0.7)
        childManager.saveProfileData()
    }

    func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
        picker.dismiss(animated: true)
    }

    private func addCameraOverlay() {
        guard profileImage.viewWithTag(9001) == nil else { return }
        let overlay = UIView(frame: profileImage.bounds)
        overlay.tag = 9001; overlay.isUserInteractionEnabled = false

        let cam = UIImageView(image: UIImage(systemName: "camera.fill"))
        cam.tintColor = .white; cam.contentMode = .scaleAspectFit
        cam.translatesAutoresizingMaskIntoConstraints = false

        let lbl = UILabel()
        lbl.text = "Add Photo"; lbl.textColor = .white
        lbl.font = .systemFont(ofSize: 12, weight: .medium)
        lbl.textAlignment = .center
        lbl.translatesAutoresizingMaskIntoConstraints = false

        let stack = UIStackView(arrangedSubviews: [cam, lbl])
        stack.axis = .vertical; stack.spacing = 4; stack.alignment = .center
        stack.translatesAutoresizingMaskIntoConstraints = false
        overlay.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: overlay.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: overlay.centerYAnchor),
            cam.widthAnchor.constraint(equalToConstant: 32),
            cam.heightAnchor.constraint(equalToConstant: 32),
        ])
        profileImage.addSubview(overlay)
    }

    private func removeCameraOverlay() {
        profileImage.viewWithTag(9001)?.removeFromSuperview()
        profileImage.backgroundColor = .clear
    }

    // MARK: - Progress Statistics Row
    /// Builds the "Progress Statistics" card matching the layout of the
    /// Parental Controls / Reminders cards: title row on top, content card below.
    private func setupProgressStatisticsRow() {
        // Walk up: logOutButton → button-stack → LogOut-and-Delete view → Right View
        guard let logOutDeleteView = logOutButton.superview?.superview,
              let rightView = logOutDeleteView.superview else { return }

        // ════════════════════════════════════════════════════════════
        // 1. TITLE LABEL  — matches "Parental Controls" / "Reminders"
        //    (system 22, same dark-grey as other section titles)
        // ════════════════════════════════════════════════════════════
        let titleLabel = UILabel()
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.text      = "Progress Statistics"
        titleLabel.font      = .systemFont(ofSize: 22)
        titleLabel.textColor = UIColor(white: 0.333, alpha: 1.0)

        // ════════════════════════════════════════════════════════════
        // 2. CONTENT CARD — rounded sub-card like the Analytics Lock row
        // ════════════════════════════════════════════════════════════
        let contentCard = UIView()
        contentCard.translatesAutoresizingMaskIntoConstraints = false
        contentCard.backgroundColor    = .clear
        contentCard.layer.cornerRadius = 27
        contentCard.layer.masksToBounds = true
        contentCard.layer.borderColor   = UIColor.black.withAlphaComponent(0.1).cgColor
        contentCard.layer.borderWidth   = 1.0
        contentCard.isUserInteractionEnabled = true

        // ── Content text — matches "Analytics Lock" style (system 22) ──
        let contentLabel = UILabel()
        contentLabel.translatesAutoresizingMaskIntoConstraints = false
        contentLabel.text      = "View Analytics"
        contentLabel.font      = .systemFont(ofSize: 22)
        contentLabel.textColor = .label

        // ── Chevron ──
        let chevron = UIImageView()
        chevron.translatesAutoresizingMaskIntoConstraints = false
        chevron.image       = UIImage(systemName: "chevron.right")
        chevron.tintColor   = .tertiaryLabel
        chevron.contentMode = .scaleAspectFit

        // ── Row: label + chevron ──
        let rowStack = UIStackView(arrangedSubviews: [contentLabel, chevron])
        rowStack.axis      = .horizontal
        rowStack.alignment = .center
        rowStack.spacing   = 10
        rowStack.translatesAutoresizingMaskIntoConstraints = false
        contentCard.addSubview(rowStack)

        // ════════════════════════════════════════════════════════════
        // 3. OUTER WRAPPER — title + content stacked vertically
        // ════════════════════════════════════════════════════════════
        let outerStack = UIStackView(arrangedSubviews: [titleLabel, contentCard])
        outerStack.axis    = .vertical
        outerStack.spacing = 8
        outerStack.translatesAutoresizingMaskIntoConstraints = false
        rightView.addSubview(outerStack)

        // ── Constraints ──
        NSLayoutConstraint.activate([
            // Chevron size
            chevron.widthAnchor.constraint(equalToConstant: 10),
            chevron.heightAnchor.constraint(equalToConstant: 16),
            // Row insets inside the content card (matches Analytics Lock padding)
            rowStack.leadingAnchor.constraint(equalTo: contentCard.leadingAnchor, constant: 15),
            rowStack.trailingAnchor.constraint(equalTo: contentCard.trailingAnchor, constant: -15),
            rowStack.topAnchor.constraint(equalTo: contentCard.topAnchor, constant: 15),
            rowStack.bottomAnchor.constraint(equalTo: contentCard.bottomAnchor, constant: -15),
            // Content card minimum height
            contentCard.heightAnchor.constraint(greaterThanOrEqualToConstant: 70),
            // Outer stack matches the column width
            outerStack.leadingAnchor.constraint(equalTo: logOutDeleteView.leadingAnchor),
            outerStack.trailingAnchor.constraint(equalTo: logOutDeleteView.trailingAnchor),
        ])

        // Reposition: outer stack sits below the Parental/Reminders stack,
        // LogOut view sits below the outer stack.
        for constraint in rightView.constraints {
            if constraint.firstItem === logOutDeleteView,
               constraint.firstAttribute == .top {
                constraint.isActive = false
                break
            }
        }

        if let parentalStack = rightView.subviews.first(where: { $0 is UIStackView && $0 !== outerStack }) {
            NSLayoutConstraint.activate([
                outerStack.topAnchor.constraint(equalTo: parentalStack.bottomAnchor, constant: 12),
                logOutDeleteView.topAnchor.constraint(equalTo: outerStack.bottomAnchor, constant: 12),
            ])
        }

        // ── Tap gesture — reuses the same Analytics flow (PIN-gated) ──
        let tap = UITapGestureRecognizer(target: self, action: #selector(progressStatisticsTapped))
        contentCard.addGestureRecognizer(tap)

        // ── Make Log Out / Delete Account buttons bigger ──
        for btn in [logOutButton, deleteAccountButton] {
            guard let btn else { continue }
            // Remove any existing storyboard height constraints
            for c in btn.constraints where c.firstAttribute == .height {
                c.isActive = false
            }
            btn.heightAnchor.constraint(equalToConstant: 50).isActive = true
            btn.titleLabel?.font = .systemFont(ofSize: 20, weight: .semibold)
        }
    }

    @objc private func progressStatisticsTapped() {
        if UserDefaults.standard.string(forKey: pinKey) != nil {
            pendingAnalyticsAccess = true
            performSegue(withIdentifier: "showVerifyPIN", sender: self)
        } else {
            pushAnalyticsVC()
        }
    }

    // MARK: - Navigation
    @IBAction func goToAnalyticsTapped(_ sender: UIButton) {
        if UserDefaults.standard.string(forKey: pinKey) != nil {
            pendingAnalyticsAccess = true
            performSegue(withIdentifier: "showVerifyPIN", sender: self)
        } else {
            pushAnalyticsVC()
        }
    }

    var pendingAnalyticsAccess = false

    func analyticsUnlocked() {
        pendingAnalyticsAccess = false
        pushAnalyticsVC()
    }

    private func pushAnalyticsVC() {
        let sb = UIStoryboard(name: "Main", bundle: nil)
        guard let vc = sb.instantiateViewController(withIdentifier: "AnalyticsViewController")
                as? AnalyticsViewController else { return }
        vc.analyticsStore           = analyticsStore
        vc.checkpointHistoryManager = checkpointHistoryManager
        navigationController?.pushViewController(vc, animated: true)
    }

    @IBAction func logOutTapped(_ sender: UIButton) {
        ParentalGateManager.shared.authorize(action: .logOut, from: self) { [weak self] authorized in
            guard let self, authorized else { return }
            let alert = UIAlertController(
                title: "Log Out",
                message: "Are you sure you want to log out?",
                preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
            alert.addAction(UIAlertAction(title: "Log Out", style: .destructive) { [weak self] _ in
                guard let self else { return }
                do {
                    try Auth.auth().signOut()
                    guard let sd = self.view.window?.windowScene?.delegate as? SceneDelegate else { return }
                    sd.showAuthAfterSignOut()
                } catch {
                    logger.error("ProfileVC: sign out failed – \(error)")
                }
            })
            self.present(alert, animated: true)
        }
    }

    @IBAction func deleteAccountTapped(_ sender: UIButton) {
        ParentalGateManager.shared.authorize(action: .deleteAccount, from: self) { [weak self] authorized in
            guard let self, authorized else { return }
            let alert = UIAlertController(
                title: "Delete Account",
                message: "This will permanently delete your account and all progress data. This cannot be undone.",
                preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
            alert.addAction(UIAlertAction(title: "Delete", style: .destructive) { [weak self] _ in
                self?.performAccountDeletion()
            })
            self.present(alert, animated: true)
        }
    }

    private func performAccountDeletion() {
        guard let user = Auth.auth().currentUser else { return }

        // Delete the Firebase account FIRST. If this fails (most commonly 17014, "recent login
        // required") nothing local has been touched, so the user keeps their data and can retry.
        // The old order deleted the local child before Firebase confirmed, so a failure left an
        // account that still existed but had lost its local data.
        user.delete { [weak self] error in
            guard let self else { return }
            DispatchQueue.main.async {
                if let error {
                    let nsError = error as NSError
                    if nsError.code == 17014 {
                        self.showAlert("For security, please log out, sign back in, then try deleting your account again.")
                    } else {
                        self.showAlert("Failed to delete account. Please try again.")
                    }
                    return
                }

                // The account is gone: now remove the local copy and return to the sign-in screen.
                self.childManager.deleteCurrentChild()
                guard let sd = self.view.window?.windowScene?.delegate as? SceneDelegate else { return }
                sd.showAuthAfterSignOut()
            }
        }
    }

    private func showAlert(_ message: String) {
        let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        present(alert, animated: true)
    }

    @IBAction func homeTapped(_ sender: Any) {
        navigationController?.popViewController(animated: true)
    }

    // MARK: - Parental Controls
    @IBAction func setPinButtonTapped(_ sender: UIButton) {
        if UserDefaults.standard.string(forKey: pinKey) != nil {
            ParentalGateManager.shared.authorize(action: .changeAnalyticsPIN, from: self) { [weak self] authorized in
                guard let self, authorized else { return }
                self.pendingAnalyticsAccess = false
                self.performSegue(withIdentifier: "showVerifyPIN", sender: self)
            }
        } else {
            ParentalGateManager.shared.authorize(action: .manageAnalyticsPIN, from: self) { [weak self] authorized in
                guard let self, authorized else { return }
                self.performSegue(withIdentifier: "showSetPIN", sender: self)
            }
        }
    }

    @IBAction func forgotPINButtonTapped(_ sender: UIButton) {
        guard UserDefaults.standard.string(forKey: pinKey) != nil else {
            checkPINStatus()
            return
        }

        // Step 1: Mandatory, non-disableable parental gate must pass BEFORE revealing
        // any recovery options or initiating account verification.
        ParentalGateManager.shared.authorize(action: .recoverAnalyticsPIN, from: self) { [weak self] authorized in
            guard let self, authorized else { return }
            self.beginVerifiedAnalyticsPINRecovery()
        }
    }

    /// Step 2 of Analytics PIN recovery: requires proof of account ownership via
    /// Firebase re-authentication before clearing the optional Analytics Lock PIN.
    /// The PIN is NEVER cleared prior to successful verification.
    private func beginVerifiedAnalyticsPINRecovery() {
        guard let user = Auth.auth().currentUser else {
            showAlert("Please sign in to verify your account before resetting the Analytics PIN.")
            return
        }

        let providerIDs = Set(user.providerData.map(\.providerID))

        if providerIDs.contains("password"), let email = user.email, !email.isEmpty {
            presentPasswordReauthForPINReset(user: user, email: email)
        } else if providerIDs.contains("apple.com") {
            presentAppleReauthForPINReset()
        } else if providerIDs.contains("google.com") {
            presentGoogleReauthForPINReset(user: user)
        } else {
            showAlert("Please verify your account by signing out and signing back in before resetting the Analytics PIN.")
        }
    }

    private func presentPasswordReauthForPINReset(user: User, email: String) {
        let alert = UIAlertController(
            title: "Verify Account",
            message: "Enter your account password to clear the optional Analytics Lock PIN.",
            preferredStyle: .alert
        )
        alert.addTextField { textField in
            textField.placeholder = "Account Password"
            textField.isSecureTextEntry = true
            textField.autocorrectionType = .no
        }

        alert.addAction(UIAlertAction(title: "Verify & Clear PIN", style: .default) { [weak self] _ in
            guard let self else { return }
            let password = alert.textFields?.first?.text ?? ""
            guard !password.isEmpty else {
                self.showAlert("Please enter your account password to verify ownership.")
                return
            }

            let credential = EmailAuthProvider.credential(withEmail: email, password: password)
            user.reauthenticate(with: credential) { [weak self] _, error in
                guard let self else { return }
                DispatchQueue.main.async {
                    if let error {
                        logger.warning("ProfileVC: PIN reset password reauth failed – \(error.localizedDescription)")
                        let code = AuthErrorCode(rawValue: (error as NSError).code)
                        if code == .networkError {
                            self.showAlert("No internet connection. Your Analytics PIN was not changed.")
                        } else {
                            self.showAlert("Incorrect password. Your Analytics PIN was not changed.")
                        }
                        return
                    }
                    self.clearAnalyticsPINAfterVerifiedOwnership()
                }
            }
        })

        alert.addAction(UIAlertAction(title: "Send Password Reset Email", style: .default) { [weak self] _ in
            guard let self else { return }
            // Sending a password reset email does NOT clear the PIN immediately.
            // The parent must reset their password and then verify ownership above.
            Auth.auth().sendPasswordReset(withEmail: email) { [weak self] error in
                guard let self else { return }
                DispatchQueue.main.async {
                    if let error {
                        logger.error("ProfileVC: password reset email failed – \(error)")
                        self.showAlert("Unable to send password reset email. Please check your connection and try again.")
                    } else {
                        self.showAlert("A password reset link has been sent to your account email. After updating your password, return here and verify your password to clear the Analytics PIN.")
                    }
                }
            }
        })

        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        present(alert, animated: true)
    }

    private func presentAppleReauthForPINReset() {
        let alert = UIAlertController(
            title: "Verify Account",
            message: "Sign in with Apple to verify your account and clear the optional Analytics Lock PIN.",
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Continue", style: .default) { [weak self] _ in
            self?.startAppleReauthentication()
        })
        present(alert, animated: true)
    }

    private func startAppleReauthentication() {
        guard let nonce = randomReauthNonceString() else {
            currentAppleReauthNonce = nil
            showAlert("Unable to start Apple verification. Please try again.")
            return
        }
        currentAppleReauthNonce = nonce

        let request = ASAuthorizationAppleIDProvider().createRequest()
        request.requestedScopes = []
        request.nonce = sha256Reauth(nonce)

        let controller = ASAuthorizationController(authorizationRequests: [request])
        controller.delegate = self
        controller.presentationContextProvider = self
        controller.performRequests()
    }

    private func presentGoogleReauthForPINReset(user: User) {
        let alert = UIAlertController(
            title: "Verify Account",
            message: "Sign in with Google to verify your account and clear the optional Analytics Lock PIN.",
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Continue", style: .default) { [weak self] _ in
            guard let self,
                  let clientID = FirebaseApp.app()?.options.clientID else { return }
            GIDSignIn.sharedInstance.configuration = GIDConfiguration(clientID: clientID)
            GIDSignIn.sharedInstance.signIn(withPresenting: self) { [weak self] result, error in
                guard let self else { return }
                DispatchQueue.main.async {
                    if let error {
                        let nsError = error as NSError
                        if nsError.code == GIDSignInError.canceled.rawValue { return }
                        self.showAlert("Google verification failed. Your Analytics PIN was not changed.")
                        return
                    }
                    guard let googleUser = result?.user,
                          let idToken = googleUser.idToken?.tokenString else {
                        self.showAlert("Google verification failed. Your Analytics PIN was not changed.")
                        return
                    }
                    let credential = GoogleAuthProvider.credential(
                        withIDToken: idToken,
                        accessToken: googleUser.accessToken.tokenString
                    )
                    user.reauthenticate(with: credential) { [weak self] _, reauthError in
                        guard let self else { return }
                        DispatchQueue.main.async {
                            if let reauthError {
                                logger.warning("ProfileVC: Google PIN reset reauth failed – \(reauthError.localizedDescription)")
                                self.showAlert("Account verification failed. Please sign in with the same Google account.")
                                return
                            }
                            self.clearAnalyticsPINAfterVerifiedOwnership()
                        }
                    }
                }
            }
        })
        present(alert, animated: true)
    }

    private func clearAnalyticsPINAfterVerifiedOwnership() {
        UserDefaults.standard.removeObject(forKey: pinKey)
        infoRef(uid: childUID).setData(
            ["pin": FieldValue.delete()], merge: true
        ) { error in
            if let error { logger.error("ProfileVC: verified PIN clear Firestore failed – \(error)") }
        }
        checkPINStatus()
        let confirm = UIAlertController(
            title: "Analytics PIN Cleared",
            message: "Your optional Analytics Lock PIN has been cleared. Tap Set PIN anytime to create a new one.",
            preferredStyle: .alert
        )
        confirm.addAction(UIAlertAction(title: "OK", style: .default))
        present(confirm, animated: true)
    }

    private func randomReauthNonceString(length: Int = 32) -> String? {
        var randomBytes = [UInt8](repeating: 0, count: length)
        let status = SecRandomCopyBytes(kSecRandomDefault, randomBytes.count, &randomBytes)
        guard status == errSecSuccess else { return nil }
        let charset = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVXYZabcdefghijklmnopqrstuvwxyz-._")
        return String(randomBytes.map { charset[Int($0) % charset.count] })
    }

    private func sha256Reauth(_ input: String) -> String {
        let hashed = SHA256.hash(data: Data(input.utf8))
        return hashed.compactMap { String(format: "%02x", $0) }.joined()
    }

    // pinKey is still used for UserDefaults as a local cache.
    // Firestore (users/{uid}/profile/info → "pin") is the cross-device source of truth.
    // fetchProfileInfoFromFirestore() populates UserDefaults on every load.
    private var pinKey: String { "userPIN_\(childUID)" }

    private func checkPINStatus() {
        setPinButton.isEnabled = true
        setPinButton.alpha     = 1.0
        let hasPIN = UserDefaults.standard.string(forKey: pinKey) != nil
        setPinButton.setTitle(hasPIN ? "Change PIN" : "Set PIN", for: .normal)
        forgotPINButton?.isHidden = !hasPIN
    }

    // MARK: - Card UI Setup
    private func applyCardStyles() {
        [streakCard, privacyCard, personalInfoBackground, remindersCard, ParentalControlCard]
            .compactMap { $0 }.forEach { v in
                v.layer.shadowColor        = UIColor.black.cgColor
                v.layer.shadowOpacity      = 0.1
                v.layer.shadowOffset       = CGSize(width: 0, height: 1)
                v.layer.shadowRadius       = 4
                v.layer.masksToBounds      = false
                v.layer.borderColor        = UIColor.black.withAlphaComponent(0.1).cgColor
                v.layer.borderWidth        = 1.0
                v.layer.shouldRasterize    = true
                v.layer.rasterizationScale = traitCollection.displayScale
            }
    }

    private func setupStreakViews() {
        [mondayStreak, tuesdayStreak, wednesdayStreak, thursdayStreak,
         fridayStreak, saturdayStreak, sundayStreak].compactMap { $0 }.forEach {
            $0.layer.cornerRadius  = $0.frame.height / 2
            $0.layer.masksToBounds = true
            $0.layer.borderWidth   = 1.5
        }
    }

    // MARK: - Segue
    override func shouldPerformSegue(withIdentifier identifier: String, sender: Any?) -> Bool {
        if identifier == "editProfile" && !isAuthorizedEditProfileTransition {
            ParentalGateManager.shared.authorize(action: .editPersonalInfo, from: self) { [weak self] authorized in
                guard let self, authorized else { return }
                self.isAuthorizedEditProfileTransition = true
                defer { self.isAuthorizedEditProfileTransition = false }
                self.performSegue(withIdentifier: "editProfile", sender: self)
            }
            return false
        }
        return true
    }

    override func prepare(for segue: UIStoryboardSegue, sender: Any?) {
        if segue.identifier == "editProfile" {
            let dest   = segue.destination
            let editVC = (dest as? UINavigationController)?.topViewController as? EditPersonalInfo_ViewController
                      ?? dest as? EditPersonalInfo_ViewController

            guard let editVC else { return }
            editVC.delegate         = self
            editVC.childManager     = childManager
            let child               = childManager.currentChild
            editVC.currentFirstName = child.firstName?.nilIfEmpty ?? child.name?.nilIfEmpty ?? ""
            editVC.currentLastName  = child.lastName  ?? ""
            editVC.currentAge       = child.age == 0 ? nil : child.age
            editVC.currentGender    = child.gender    ?? ""

        } else if segue.identifier == "showSetPIN",
                  let vc = segue.destination as? SetPIN_ViewController {
            vc.delegate      = self
            vc.isChangingPIN = UserDefaults.standard.string(forKey: pinKey) != nil
            vc.pinStorageKey = pinKey

        } else if segue.identifier == "showVerifyPIN",
                  let vc = segue.destination as? VerifyPIN_ViewController {
            vc.pinStorageKey   = pinKey
            vc.profileVC       = self
            vc.isAnalyticsGate = pendingAnalyticsAccess
        }
    }

    // MARK: - Delegates
    func didUpdatePersonalInfo(firstName: String, lastName: String, age: Int16, gender: String) {
        self.firstName.text   = firstName
        self.lastName.text    = lastName
        self.age.text         = age == 0 ? "" : String(age)
        self.gender.text      = gender
        self.profileName.text = firstName.nilIfEmpty ?? self.profileName.text
        // Persist cross-device
        saveProfileInfoToFirestore(firstName: firstName, lastName: lastName, age: age, gender: gender)
    }

    func didSetPIN(_ pin: String) {
        checkPINStatus()
        // Persist PIN to Firestore so it syncs to all devices
        let child = childManager.currentChild
        let fn    = child.firstName ?? ""
        let ln    = child.lastName  ?? ""
        let gn    = child.gender    ?? ""
        let ag    = Int(child.age)
        infoRef(uid: childUID).setData(
            ["firstName": fn, "lastName": ln, "gender": gn, "age": ag, "pin": pin],
            merge: true
        ) { error in
            if let error { logger.error("ProfileVC: didSetPIN Firestore write failed – \(error)") }
        }
    }
}

// MARK: - Apple Re-Authentication for Verified PIN Recovery
extension Profile_ViewController: ASAuthorizationControllerDelegate, ASAuthorizationControllerPresentationContextProviding {

    func presentationAnchor(for controller: ASAuthorizationController) -> ASPresentationAnchor {
        if let window = view.window { return window }
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        if let window = scenes.compactMap({ $0.windows.first }).first { return window }
        if let scene = scenes.first { return UIWindow(windowScene: scene) }
        preconditionFailure("Profile_ViewController requires an active UIWindowScene for Apple verification")
    }

    func authorizationController(
        controller: ASAuthorizationController,
        didCompleteWithAuthorization authorization: ASAuthorization
    ) {
        guard let appleIDCredential = authorization.credential as? ASAuthorizationAppleIDCredential,
              let rawNonce = currentAppleReauthNonce,
              let tokenData = appleIDCredential.identityToken,
              let idTokenString = String(data: tokenData, encoding: .utf8),
              let user = Auth.auth().currentUser else {
            currentAppleReauthNonce = nil
            showAlert("Apple verification failed. Your Analytics PIN was not changed.")
            return
        }
        currentAppleReauthNonce = nil

        let credential = OAuthProvider.appleCredential(
            withIDToken: idTokenString,
            rawNonce: rawNonce,
            fullName: appleIDCredential.fullName
        )

        user.reauthenticate(with: credential) { [weak self] _, error in
            guard let self else { return }
            DispatchQueue.main.async {
                if let error {
                    logger.warning("ProfileVC: Apple PIN reset reauth failed – \(error.localizedDescription)")
                    self.showAlert("Apple verification failed. Your Analytics PIN was not changed.")
                    return
                }
                self.clearAnalyticsPINAfterVerifiedOwnership()
            }
        }
    }

    func authorizationController(
        controller: ASAuthorizationController,
        didCompleteWithError error: Error
    ) {
        currentAppleReauthNonce = nil
        if let authError = error as? ASAuthorizationError, authError.code == .canceled {
            return
        }
        showAlert("Apple verification failed. Your Analytics PIN was not changed.")
    }
}

// MARK: - Helpers
private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}

extension Notification.Name {
    static let profileImageDidChange = Notification.Name("profileImageDidChange")
}
