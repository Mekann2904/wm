import Foundation
import WmCore

extension SelfTest {
    mutating func robustness() {
        auditVocabulary()
        auditTransients()
        auditCoverage()
        modelProperty()
        engineProperty()
        fixtureScanHandsTheKnownSetToItsList()
        fixtureScansReadASnapshot()
        #if DEBUG
        teardownRetiresTheLaneAFocusInFlightCreates()
        #endif
        catalogFaults()
        faultsEngine()
    }
}
