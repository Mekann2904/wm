import Foundation
import WmCore

extension SelfTest {
    mutating func robustness() {
        auditVocabulary()
        auditTransients()
        auditCoverage()
        modelProperty()
        engineProperty()
        fixtureScansReadASnapshot()
        #if DEBUG
        teardownRetiresTheLaneAFocusInFlightCreates()
        #endif
        catalogFaults()
        faultsEngine()
    }
}
