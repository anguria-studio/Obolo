import CloudKit
import Testing

@Test("Validation uses an isolated CloudKit zone with the usual record names")
func validationZoneIdentity() {
    let recordID = CloudKitRecordCodec.recordID(for: .preferences)
    #if OBOLO_VALIDATION_5B
    #expect(recordID.zoneID.zoneName == "OboloValidation5b")
    #else
    #expect(recordID.zoneID.zoneName == "OboloValidation38")
    #endif
    #expect(recordID.recordName == "preferences")
    #expect(CloudKitRecordCodec.syncRecordID(for: recordID) == .preferences)
    #expect(CloudKitRecordCodec.syncRecordID(for: CKRecord.ID(
        recordName: recordID.recordName,
        zoneID: CKRecordZone.ID(zoneName: "OboloData")
    )) == nil)
}
