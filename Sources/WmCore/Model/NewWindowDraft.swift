import Foundation

public struct NewWindowDraft {
    public let windowID: WindowId
    public let pid: pid_t
    public let ownerName: String
    public let title: String?
    public let classification: WindowClass
    public let frame: Box
    package init(windowID: WindowId, pid: pid_t, ownerName: String, title: String?, classification: WindowClass, frame: Box) {
        self.windowID = windowID
        self.pid = pid
        self.ownerName = ownerName
        self.title = title
        self.classification = classification
        self.frame = frame
    }
}
