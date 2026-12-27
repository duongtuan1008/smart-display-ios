import EventKit
import Foundation

/// Một việc cần làm hôm nay, gửi sang đồng hồ.
struct WatchTask: Identifiable, Codable, Equatable {
    enum Source: String, Codable { case app, notion, reminder, calendar }
    /// Mã ngắn 8 ký tự gửi qua Bluetooth (CRC32 của mã gốc).
    var id: String
    var sourceID: String
    var source: Source
    var title: String
    /// "HH:mm" hoặc rỗng nếu cả ngày.
    var due: String
    var done: Bool

    static func shortID(_ s: String) -> String { String(format: "%08x", CRC32.checksum(Data(s.utf8))) }

    /// Tên nguồn theo giao thức đồng hồ: notion, gcal, phone.
    var wireName: String {
        switch source {
        case .notion: return "notion"
        case .calendar: return "gcal"
        case .app, .reminder: return "phone"
        }
    }

    var sourceName: String {
        switch source {
        case .app: return "App"
        case .notion: return "Notion"
        case .reminder: return "Lời nhắc"
        case .calendar: return "Lịch"
        }
    }
}

/// Gom việc hôm nay từ app, Notion, Lời nhắc và Lịch của iPhone (gồm lịch Google đã thêm vào iPhone).
@MainActor final class TaskStore: ObservableObject {
    @Published private(set) var tasks: [WatchTask] = []
    @Published private(set) var syncing = false
    @Published var message: String?
    @Published private(set) var lastSync: Date?

    static let notionTokenAccount = "notion.token"
    static let notionDBKey = "notion.database"
    private static let localKey = "tasks.local"
    private static let doneKey = "tasks.doneToday"

    @Published var useNotion = UserDefaults.standard.object(forKey: "tasks.useNotion") as? Bool ?? true {
        didSet { UserDefaults.standard.set(useNotion, forKey: "tasks.useNotion") }
    }
    @Published var useReminders = UserDefaults.standard.object(forKey: "tasks.useReminders") as? Bool ?? true {
        didSet { UserDefaults.standard.set(useReminders, forKey: "tasks.useReminders") }
    }
    @Published var useCalendar = UserDefaults.standard.object(forKey: "tasks.useCalendar") as? Bool ?? true {
        didSet { UserDefaults.standard.set(useCalendar, forKey: "tasks.useCalendar") }
    }

    private let events = EKEventStore()
    private var local: [WatchTask] = []
    weak var ble: WatchBLE?

    init() {
        if let d = UserDefaults.standard.data(forKey: Self.localKey),
           let l = try? JSONDecoder().decode([WatchTask].self, from: d) {
            local = l
        }
        tasks = local
    }

    // MARK: việc tự thêm trong app

    func add(title: String, due: Date?) {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        let src = "app-\(UUID().uuidString)"
        local.append(WatchTask(id: WatchTask.shortID(src), sourceID: src, source: .app,
                               title: t, due: due.map(Self.hhmm) ?? "", done: false))
        saveLocal()
        merge(remote: tasks.filter { $0.source != .app })
    }

    func remove(_ task: WatchTask) {
        guard task.source == .app else { return }
        local.removeAll { $0.id == task.id }
        saveLocal()
        merge(remote: tasks.filter { $0.source != .app })
    }

    private func saveLocal() {
        if let d = try? JSONEncoder().encode(local) { UserDefaults.standard.set(d, forKey: Self.localKey) }
    }

    // MARK: đồng bộ

    /// Lấy lại việc từ mọi nguồn rồi gửi cả danh sách sang đồng hồ.
    func refresh(send: Bool = true) async {
        guard !syncing else { return }
        syncing = true
        defer { syncing = false }
        var remote: [WatchTask] = []
        var errors: [String] = []
        if useNotion, let token = Keychain.get(Self.notionTokenAccount), !token.isEmpty,
           let db = UserDefaults.standard.string(forKey: Self.notionDBKey), !db.isEmpty {
            do { remote += try await Notion.todayTasks(token: token, database: db) } catch { errors.append(error.localizedDescription) }
        }
        if useReminders { remote += await reminders() }
        if useCalendar { remote += await calendarEvents() }
        merge(remote: remote)
        lastSync = Date()
        message = errors.isEmpty ? nil : errors.joined(separator: "\n")
        if send { await sendToWatch() }
    }

    private func merge(remote: [WatchTask]) {
        // Việc đã đánh dấu xong trên đồng hồ hôm nay (với lịch, không có trạng thái xong ở nguồn).
        let doneIDs = Set(todayDone())
        var all = local + remote
        for i in all.indices where doneIDs.contains(all[i].id) { all[i].done = true }
        all.sort { a, b in
            if a.done != b.done { return !a.done }
            let x = a.due.isEmpty ? "99:99" : a.due, y = b.due.isEmpty ? "99:99" : b.due
            return x == y ? a.title < b.title : x < y
        }
        tasks = Array(all.prefix(30))
    }

    /// Gửi danh sách: {"t":"tasks","n":N} rồi N lệnh task. Đồng hồ thay danh sách khi nhận đủ, lưu lại sau khởi động.
    func sendToWatch() async {
        guard let ble, ble.state == .connected else { return }
        guard await ble.sendJSON(["t": "tasks", "n": tasks.count]) else { return }
        let midnight = Calendar.current.startOfDay(for: Date())
        for (i, t) in tasks.enumerated() {
            var due = Int(midnight.timeIntervalSince1970)
            let parts = t.due.split(separator: ":").compactMap { Int($0) }
            if parts.count == 2 { due += parts[0] * 3600 + parts[1] * 60 }
            let obj: [String: Any] = ["t": "task", "i": i, "id": t.id, "title": String(t.title.utf8Prefix(150)),
                                      "src": t.source.wireName, "due": due, "all_day": t.due.isEmpty, "done": t.done]
            guard await ble.sendJSON(obj) else { return }
        }
    }

    /// Đồng hồ báo đã xong một việc: cập nhật ở nguồn nếu được.
    func markDone(id: String, done: Bool) async {
        guard let i = tasks.firstIndex(where: { $0.id == id }) else { return }
        tasks[i].done = done
        var ids = Set(todayDone())
        if done { ids.insert(id) } else { ids.remove(id) }
        UserDefaults.standard.set([Self.dayString(Date())] + Array(ids), forKey: Self.doneKey)
        let t = tasks[i]
        switch t.source {
        case .app:
            if let j = local.firstIndex(where: { $0.id == id }) { local[j].done = done; saveLocal() }
        case .reminder:
            if let r = events.calendarItem(withIdentifier: t.sourceID) as? EKReminder {
                r.isCompleted = done
                try? events.save(r, commit: true)
            }
        case .notion:
            if let token = Keychain.get(Self.notionTokenAccount) {
                do { try await Notion.setDone(token: token, pageID: t.sourceID, done: done) }
                catch { message = error.localizedDescription }
            }
        case .calendar: break
        }
    }

    func toggle(_ task: WatchTask) async {
        await markDone(id: task.id, done: !task.done)
        await sendToWatch()
    }

    private func todayDone() -> [String] {
        let arr = UserDefaults.standard.stringArray(forKey: Self.doneKey) ?? []
        guard arr.first == Self.dayString(Date()) else { return [] }
        return Array(arr.dropFirst())
    }

    // MARK: Lời nhắc và Lịch của iPhone

    private func access(_ type: EKEntityType) async -> Bool {
        let status = EKEventStore.authorizationStatus(for: type)
        // Giá trị 3 là "authorized" (iOS 15–16) và "fullAccess" (iOS 17 trở lên).
        if status.rawValue == 3 { return true }
        guard status == .notDetermined else { return false }
        if #available(iOS 17.0, *) {
            do {
                return type == .event ? try await events.requestFullAccessToEvents()
                                      : try await events.requestFullAccessToReminders()
            } catch { return false }
        }
        return await withCheckedContinuation { c in
            events.requestAccess(to: type) { ok, _ in c.resume(returning: ok) }
        }
    }

    private func reminders() async -> [WatchTask] {
        guard await access(.reminder) else { return [] }
        let end = Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: Date()))!
        let pred = events.predicateForIncompleteReminders(withDueDateStarting: nil, ending: end, calendars: nil)
        let items: [EKReminder] = await withCheckedContinuation { c in
            events.fetchReminders(matching: pred) { c.resume(returning: $0 ?? []) }
        }
        return items.prefix(20).map { r in
            let due = r.dueDateComponents.flatMap { Calendar.current.date(from: $0) }
            let hasTime = r.dueDateComponents?.hour != nil
            return WatchTask(id: WatchTask.shortID(r.calendarItemIdentifier), sourceID: r.calendarItemIdentifier,
                             source: .reminder, title: r.title ?? "Lời nhắc",
                             due: hasTime ? (due.map(Self.hhmm) ?? "") : "", done: r.isCompleted)
        }
    }

    private func calendarEvents() async -> [WatchTask] {
        guard await access(.event) else { return [] }
        let start = Calendar.current.startOfDay(for: Date())
        let end = Calendar.current.date(byAdding: .day, value: 1, to: start)!
        let pred = events.predicateForEvents(withStart: start, end: end, calendars: nil)
        return events.events(matching: pred).prefix(20).map { e in
            let key = "\(e.eventIdentifier ?? e.title ?? "")@\(Self.dayString(start))"
            return WatchTask(id: WatchTask.shortID(key), sourceID: e.eventIdentifier ?? "", source: .calendar,
                             title: e.title ?? "Sự kiện", due: e.isAllDay ? "" : Self.hhmm(e.startDate), done: false)
        }
    }

    // MARK: tiện ích

    nonisolated static func hhmm(_ d: Date) -> String {
        let f = DateFormatter(); f.dateFormat = "HH:mm"; return f.string(from: d)
    }

    nonisolated static func dayString(_ d: Date) -> String {
        let f = DateFormatter(); f.calendar = Calendar(identifier: .gregorian); f.dateFormat = "yyyy-MM-dd"; return f.string(from: d)
    }
}

/// Notion API: đọc việc trong một database (cần internal integration token và chia sẻ database cho integration).
enum Notion {
    struct Failure: LocalizedError {
        let text: String
        var errorDescription: String? { text }
    }

    private static func request(_ path: String, token: String, method: String = "GET", body: [String: Any]? = nil) async throws -> [String: Any] {
        var req = URLRequest(url: URL(string: "https://api.notion.com/v1/" + path)!)
        req.httpMethod = method
        req.timeoutInterval = 20
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("2022-06-28", forHTTPHeaderField: "Notion-Version")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let body { req.httpBody = try JSONSerialization.data(withJSONObject: body) }
        let (data, resp) = try await URLSession.shared.data(for: req)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        let obj = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        guard status == 200 else {
            let msg = obj["message"] as? String ?? "HTTP \(status)"
            switch status {
            case 401: throw Failure(text: "Notion: token sai hoặc đã bị thu hồi.")
            case 404: throw Failure(text: "Notion: không thấy database. Mở database trong Notion, bấm ••• > Connections và thêm integration của bạn.")
            default: throw Failure(text: "Notion: \(msg)")
            }
        }
        return obj
    }

    /// Lấy mã database từ link Notion hoặc chuỗi 32 ký tự.
    static func databaseID(from text: String) -> String {
        let hex = text.lowercased().replacingOccurrences(of: "-", with: "")
        if let r = hex.range(of: "[0-9a-f]{32}", options: .regularExpression) { return String(hex[r]) }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static let doneWords: Set<String> = ["done", "xong", "hoàn thành", "complete", "completed", "đã xong"]

    /// Việc chưa xong có ngày hôm nay hoặc quá hạn; database không có cột ngày thì lấy mọi việc chưa xong.
    static func todayTasks(token: String, database: String) async throws -> [WatchTask] {
        let db = databaseID(from: database)
        let schema = try await request("databases/\(db)", token: token)
        let props = schema["properties"] as? [String: [String: Any]] ?? [:]
        let dateProp = props.first { ($0.value["type"] as? String) == "date" }?.key
        var body: [String: Any] = ["page_size": 50]
        if let dateProp {
            body["filter"] = ["property": dateProp, "date": ["on_or_before": TaskStore.dayString(Date())]]
            body["sorts"] = [["property": dateProp, "direction": "ascending"]]
        }
        let res = try await request("databases/\(db)/query", token: token, method: "POST", body: body)
        let pages = res["results"] as? [[String: Any]] ?? []
        var out: [WatchTask] = []
        for page in pages {
            guard let id = page["id"] as? String, let p = page["properties"] as? [String: [String: Any]] else { continue }
            var title = "", due = "", done = false
            for (_, v) in p {
                switch v["type"] as? String {
                case "title":
                    title = (v["title"] as? [[String: Any]])?.compactMap { $0["plain_text"] as? String }.joined() ?? ""
                case "checkbox":
                    if v["checkbox"] as? Bool == true { done = true }
                case "status":
                    let name = ((v["status"] as? [String: Any])?["name"] as? String ?? "").lowercased()
                    if doneWords.contains(name) { done = true }
                case "date":
                    let start = (v["date"] as? [String: Any])?["start"] as? String ?? ""
                    // "2026-12-27T09:00:00.000+07:00" -> "09:00"; chỉ ngày thì để trống.
                    if start.count >= 16, let t = start.firstIndex(of: "T") {
                        due = String(start[start.index(after: t)...].prefix(5))
                    }
                default: break
                }
            }
            guard !done, !title.isEmpty else { continue }
            out.append(WatchTask(id: WatchTask.shortID(id), sourceID: id, source: .notion, title: title, due: due, done: false))
        }
        return out
    }

    /// Đánh dấu xong: dùng cột checkbox, hoặc cột status (đặt "Done"/"Xong" nếu database có lựa chọn đó).
    static func setDone(token: String, pageID: String, done: Bool) async throws {
        let page = try await request("pages/\(pageID)", token: token)
        let props = page["properties"] as? [String: [String: Any]] ?? [:]
        if let cb = props.first(where: { ($0.value["type"] as? String) == "checkbox" })?.key {
            _ = try await request("pages/\(pageID)", token: token, method: "PATCH",
                                  body: ["properties": [cb: ["checkbox": done]]])
            return
        }
        guard done, let st = props.first(where: { ($0.value["type"] as? String) == "status" })?.key,
              let dbID = (page["parent"] as? [String: Any])?["database_id"] as? String else { return }
        let schema = try await request("databases/\(dbID)", token: token)
        let options = (((schema["properties"] as? [String: [String: Any]])?[st]?["status"]) as? [String: Any])?["options"] as? [[String: Any]] ?? []
        guard let name = options.compactMap({ $0["name"] as? String }).first(where: { doneWords.contains($0.lowercased()) }) else { return }
        _ = try await request("pages/\(pageID)", token: token, method: "PATCH",
                              body: ["properties": [st: ["status": ["name": name]]]])
    }
}
