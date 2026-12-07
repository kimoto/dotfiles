// Writes the calendar events starting soon as one JSON array to a file, for the Notices spoon.
// Usage: cal_events OUT_FILE SECONDS_BACK SECONDS_AHEAD
// It runs as a small app (see init.lua build), launched with `open`, so macOS shows the calendar
// permission prompt for it; as a child of Hammerspoon the request is refused without a prompt.
// OUT_FILE holds {"events": [...], "calendars": N, "auth": N}, or {"error": "denied"} when access is refused, or {"error": "timeout"}
// when the permission prompt was not answered in time.
// Reads through EventKit, so recurring events appear as the single occurrences they are (AppleScript
// shows only the first of a series). Read-only: it never writes to a calendar.
import EventKit
import Foundation

let args = CommandLine.arguments
let outPath = args.count > 1 ? args[1] : "/dev/stdout"
let back = args.count > 2 ? Double(args[2]) ?? 300 : 300
let ahead = args.count > 3 ? Double(args[3]) ?? 3600 : 3600

// Written whole then renamed, so the spoon never reads half a file.
func write(_ data: Data) {
   let tmp = outPath + ".tmp"
   let fm = FileManager.default
   // Event titles are in it: readable by the owner only.
   fm.createFile(atPath: tmp, contents: data, attributes: [.posixPermissions: 0o600])
   do {
      // replaceItemAt needs the destination to exist; the first run has none.
      if fm.fileExists(atPath: outPath) {
         _ = try fm.replaceItemAt(URL(fileURLWithPath: outPath), withItemAt: URL(fileURLWithPath: tmp))
      } else {
         try fm.moveItem(atPath: tmp, toPath: outPath)
      }
   } catch {
      FileHandle.standardError.write("write failed: \(error)\n".data(using: .utf8)!)
      exit(3)
   }
}

let store = EKEventStore()
let sem = DispatchSemaphore(value: 0)
var granted = false
if #available(macOS 14.0, *) {
   store.requestFullAccessToEvents { ok, _ in granted = ok; sem.signal() }
} else {
   store.requestAccess(to: .event) { ok, _ in granted = ok; sem.signal() }
}
// A permission prompt waits on the owner; give up rather than hang the poll.
if sem.wait(timeout: .now() + 20) == .timedOut {
   // Still waiting on the owner: not a refusal, so the spoon must not treat it as one.
   write("{\"error\":\"timeout\"}".data(using: .utf8)!)
   exit(4)
}
if !granted {
   write("{\"error\":\"denied\"}".data(using: .utf8)!)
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
// The calendars seen and the authorization are in the file too: an empty list otherwise looks the same
// whether nothing is coming up or this Mac has no calendar account at all.
let result: [String: Any] = [
   "events": out,
   "calendars": store.calendars(for: .event).count,
   "calendarNames": store.calendars(for: .event).map { $0.title },
   "auth": EKEventStore.authorizationStatus(for: .event).rawValue,
]
let data = try JSONSerialization.data(withJSONObject: result)
write(data)
