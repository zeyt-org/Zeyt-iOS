import LocalAuthentication

/// Face ID, Touch ID or the device's passcode before what protects the account changes (package В2 of the keys review,
/// as Apple's Stolen Device Protection asks). Shared by the iPhone and the Mac.
enum OwnerCheck {
    @MainActor static func confirm(_ reason: String) async -> Bool {
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            // A device without a passcode has nothing to ask with, as the system itself lets it through.
            return (error as? LAError)?.code == .passcodeNotSet
        }
        do { return try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) } catch { return false }
    }
}
