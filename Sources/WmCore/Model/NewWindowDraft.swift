import ApplicationServices
import Foundation

public struct NewWindowDraft {
    public let windowID: WindowId
    public let pid: pid_t
    public let element: AXUIElement
    public let appElement: AXUIElement
    public let ownerName: String
    public let title: String?
    public let classification: WindowClass
    public let frame: Box
}
