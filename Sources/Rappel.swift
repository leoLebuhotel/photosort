// Le rappel quotidien (facultatif) : une notification du Mac, chaque jour à l'heure choisie,
// pour trier un peu de temps en temps plutôt que tout d'un coup. Rien ne part sur Internet.
import UserNotifications

enum Rappel {
    private static let identifiant = "photosort.rappel"

    /// Programme le rappel ; demande d'abord la permission au Mac. Renvoie false si elle est refusée.
    static func programmer(heure: Int) async -> Bool {
        let centre = UNUserNotificationCenter.current()
        guard (try? await centre.requestAuthorization(options: [.alert, .sound])) == true else { return false }
        centre.removePendingNotificationRequests(withIdentifiers: [identifiant])
        let contenu = UNMutableNotificationContent()
        contenu.title = "Photo Sort"
        contenu.body = String(localized: "A few minutes to sort your photos?")
        let quand = UNCalendarNotificationTrigger(dateMatching: DateComponents(hour: heure, minute: 0), repeats: true)
        do {
            try await centre.add(UNNotificationRequest(identifier: identifiant, content: contenu, trigger: quand))
            return true
        } catch {
            return false
        }
    }

    static func annuler() {
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [identifiant])
    }
}
