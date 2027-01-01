import Foundation
import Combine

@MainActor
class MessagesManager: ObservableObject {
    static let shared = MessagesManager()

    let messagesSubject = PassthroughSubject<[String: Any], Never>()
    let callsSubject = PassthroughSubject<[String: Any], Never>()

    private init() {

    }

    func sendMessage(text: String, chatGuid: String) {
        print("[MessagesManager] sendMessage is disabled.")
    }

    func sendReaction(reaction: String, messageGuid: String, chatGuid: String) {
        print("[MessagesManager] sendReaction is disabled.")
    }

    func answerCall(uuid: String) {
        print("[MessagesManager] answerCall is disabled.")
    }

    func hangupCall(uuid: String) {
        print("[MessagesManager] hangupCall is disabled.")
    }
}