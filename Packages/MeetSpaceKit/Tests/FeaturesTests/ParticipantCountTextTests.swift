import Foundation
import Testing
@testable import MeetSpaceFeatures

@Test(arguments: [
    (0, "участников"), (1, "участник"), (2, "участника"), (4, "участника"), (5, "участников"),
    (11, "участников"), (12, "участников"), (14, "участников"), (21, "участник"),
    (24, "участника"), (101, "участник"), (111, "участников"), (114, "участников")
])
func participantCountUsesRussianPluralForms(count: Int, noun: String) {
    let expected = "\(count) \(noun)"
    #expect(participantCountText(count) == expected)
    #expect(chatGroupSubtitle(count) == "Группа · " + expected)
}

@Test func recordingOmitsUnknownParticipantCount() {
    let entry = RecordingLibraryEntry(id: "1", meetingID: "m", kind: .audio, title: "Meeting", date: .distantPast,
                                      duration: nil, participantCount: nil, initials: [], isLive: false,
                                      statusTitle: nil, canDelete: false)
    #expect(entry.peopleText == nil)
    #expect(RecordingLibraryEntry.demoSamples(ownerName: "Owner").first?.peopleText == "5 участников")
}
