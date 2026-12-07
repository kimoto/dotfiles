// Prints the calendar events starting soon as one JSON array, for the Notices spoon.
// Usage: cal_events SECONDS_BACK SECONDS_AHEAD
// Reads through EventKit, so recurring events appear as the single occurrences they are (AppleScript
// shows only the first of a series). Read-only: it never writes to a calendar.
import EventKit
import Foundation

let args = CommandLine.arguments
let back = args.count > 1 ? Double(args[1]) ?? 300 : 300
let ahead = args.count > 2 ? Double(args[2]) ?? 3600 : 3600

let store = EKEventStore()
let sem = DispatchSemaphore(value: 0)
var granted = false
if #available(macOS 14.0, *) {
   store.requestFullAccessToEvents { ok, _ in granted = ok; sem.signal() }
} else {
   store.requestAccess(to: .event) { ok, _ in granted = ok; sem.signal() }
}
// A permission prompt waits on the owner; give up rather than hang the poll.
if sem.wait(timeout: .now() + 20) == .timedOut || !granted {
   FileHandle.standardError.write("calendar access not granted\n".data(using: .utf8)!)
   exit(2)
}

let now = Date()
let predicate = store.predicateForEvents(withStart: now.addingTimeInterval(-back),
                                         end: now.addingTimeInterval(ahead), calendars: nil)
var out: [[String: Any]] = []
for e in store.events(matching: predicate) {
   let me = e.attendees?.first(where: { $0.isCurrentUser })
   // The owner's own: no attendees (made here), or the organizer is the owner. Anyone else's invite is not.
   let mine = (e.attendees ?? []).isEmpty || (e.organizer?.isCurrentUser ?? false)
   out.append([
      "id": e.eventIdentifier ?? e.calendarItemIdentifier,
      "title": e.title ?? "",
      "start": Int(e.startDate.timeIntervalSince1970),
      "end": Int(e.endDate.timeIntervalSince1970),
      "allDay": e.isAllDay,
      "declined": me?.participantStatus == .declined,
      "mine": mine,
      "calendar": e.calendar.title,
   ])
}
let data = try JSONSerialization.data(withJSONObject: out)
FileHandle.standardOutput.write(data)
