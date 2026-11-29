import CloudKit
import Testing

@Test("Validation uses an isolated CloudKit zone with the usual record names")
func validationZoneIdentity() {
    let recordID = CloudKitRecordCodec.recordID(for: .preferences)
    #expect(recordID.zoneID.zoneName == "OboloValidation38")
    #expect(recordID.recordName == "preferences")
    #expect(CloudKitRecordCodec.syncRecordID(for: recordID) == .preferences)
    #expect(CloudKitRecordCodec.syncRecordID(for: CKRecord.ID(
        recordName: recordID.recordName,
        zoneID: CKRecordZone.ID(zoneName: "OboloData")
    )) == nil)
}
