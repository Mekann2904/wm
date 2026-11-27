@testable import OverflowKit
import Foundation

extension SelfTest {
    mutating func robustness() {
        auditVocabulary()
        auditTransients()
        auditCoverage()
        modelProperty()
        engineProperty()
        #if DEBUG
        teardownRetiresTheLaneAFocusInFlightCreates()
        #endif
        catalogFaults()
        faultsEngine()
    }
}
