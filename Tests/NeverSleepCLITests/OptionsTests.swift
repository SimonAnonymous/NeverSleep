import Foundation
import Testing
@testable import NeverSleepCLI

@Test func defaultsAreConservative() throws {
    let options = try Options(["start"])
    #expect(options.protections == [.system])
    #expect(options.threshold == 20)
    #expect(!options.lid && !options.foreground && options.deadline == nil)
    #expect(try Options(["status", "--json"]).json)
    #expect(try Options([]).action == .help)
}
@Test func flagsAndTimeLimits() throws {
    let now = Date(timeIntervalSince1970: 0)
    let options = try Options(["start", "--disk", "2h", "--display", "--min-battery", "35", "--lid", "--foreground"], now: now)
    #expect(options.protections == [.system, .display, .disk])
    #expect(options.threshold == 35 && options.lid && options.foreground)
    #expect(options.deadline == now.addingTimeInterval(7200))
    #expect(try Options(["start", "10080m"], now: now).deadline == now.addingTimeInterval(604800))
    #expect(try Options(["start", "1s"], now: now).deadline == now.addingTimeInterval(1))
}
@Test func localTimeRollsForward() throws {
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = TimeZone(secondsFromGMT: 0)!
    let now = Date(timeIntervalSince1970: 23 * 3600)
    let opts = try Options(["start", "--until", "00:15"], now: now, calendar: cal)
    #expect(opts.deadline == now.addingTimeInterval(4500))
}
@Test func rejectAmbiguousAndUnsafeInputs() {
    for args in [["start","0m"],["start","1"],["start","-1h"],["start","168h","--until","12:01"],
                 ["start","169h"],["start","--until","23:60"],["start","--until","+1:20"],
                 ["start","--min-battery","4"],["start","--lid","--lid"],["stop","--lid"],
                 ["start","99999999999999999999999999h"],["status","--disk"],["--unknown"]] {
        #expect(throws: CLIError.self) { try Options(args) }
    }
}
