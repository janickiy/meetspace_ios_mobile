import Foundation
import Testing
import MeetSpaceCore
@testable import MeetSpaceAPI

@Test func offsetPaginationPreservesQueryOrderAndInclusiveBounds() throws {
    for (limit, offset) in [(1, 0), (100, 1_000_000)] {
        let query = try offsetPagination(limit: limit, offset: offset)
        #expect(query == [URLQueryItem(name: "limit", value: String(limit)),
                          URLQueryItem(name: "offset", value: String(offset))])
    }
    for (limit, offset) in [(0, 0), (101, 0), (1, -1), (100, 1_000_001)] {
        #expect(throws: ClientError.invalidInput) {
            try offsetPagination(limit: limit, offset: offset)
        }
    }
}
