// Update & Play WoW — updates your World of Warcraft addons with CurseBreaker in a styled
// progress window, then opens Battle.net.
//
// Game folder: the first of these that exists is used:
//   --wow-dir <path>            e.g. "/Applications/World of Warcraft/_retail_"
//   UPDATE_PLAY_WOW_DIR=<path>  environment variable
//   the folder you last picked (saved in the app's preferences)
//   auto-detect: /Applications/World of Warcraft/_forever_, _retail_, _classic_era_, _anniversary_, _classic_
// CurseBreaker may live in the game folder or in its parent "World of Warcraft" folder.
// Hold Option while opening the app to pick a different game folder.
//
// Flags (for testing):
//   --no-launch           don't open Battle.net at the end
//   --quit-when-done      quit right after the update instead of counting down
//   --snapshot <png>      when finished, save a picture of the window to <png>
//   --demo <png>          don't run anything; render sample states to <png>-updating.png / -done.png
import SwiftUI
import AppKit

let LOG = NSHomeDirectory() + "/Library/Logs/UpdatePlayWoW.log"
let TIMEOUT: TimeInterval = 300
let ARGS = CommandLine.arguments
func argValue(_ flag: String) -> String? {
  guard let i = ARGS.firstIndex(of: flag), i + 1 < ARGS.count else { return nil }
  return ARGS[i + 1]
}

// MARK: - Locations

let FLAVORS: [(folder: String, title: String)] = [
  ("_forever_", "FOREVER"), ("_retail_", "RETAIL"), ("_classic_era_", "CLASSIC ERA"),
  ("_anniversary_", "ANNIVERSARY"), ("_classic_", "CLASSIC"), ("_ptr_", "PTR"), ("_beta_", "BETA"),
]
let PREF_KEY = "gameFolder"
let fm = FileManager.default
func isDir(_ p: String) -> Bool { var d: ObjCBool = false; return fm.fileExists(atPath: p, isDirectory: &d) && d.boolValue }
func looksLikeGameFolder(_ p: String) -> Bool { isDir(p + "/Interface") || isDir(p + "/WTF") }

/// Game folder, e.g. /Applications/World of Warcraft/_forever_
func resolveGameFolder(forcePick: Bool) -> String? {
  if !forcePick {
    let candidates = [argValue("--wow-dir"), ProcessInfo.processInfo.environment["UPDATE_PLAY_WOW_DIR"],
                      UserDefaults.standard.string(forKey: PREF_KEY)].compactMap { $0 }
    if let c = candidates.first(where: looksLikeGameFolder) { return c }
    for root in ["/Applications/World of Warcraft", NSHomeDirectory() + "/Applications/World of Warcraft"] {
      for f in FLAVORS where looksLikeGameFolder(root + "/" + f.folder) { return root + "/" + f.folder }
    }
  }
  let panel = NSOpenPanel()
  panel.message = "Choose your World of Warcraft game folder (for example _retail_ or _forever_)"
  panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.allowsMultipleSelection = false
  panel.directoryURL = URL(fileURLWithPath: "/Applications/World of Warcraft")
  NSApp.activate(ignoringOtherApps: true)
  guard panel.runModal() == .OK, let p = panel.url?.path else { return nil }
  UserDefaults.standard.set(p, forKey: PREF_KEY)
  return p
}

/// Folder that contains the CurseBreaker binary: the game folder itself, or its parent.
func curseBreakerDir(for game: String) -> String? {
  let parent = (game as NSString).deletingLastPathComponent
  return [game, parent].first { fm.isExecutableFile(atPath: $0 + "/CurseBreaker") }
}

func flavorTitle(_ game: String) -> String {
  let name = (game as NSString).lastPathComponent
  return FLAVORS.first { $0.folder == name }?.title
    ?? name.trimmingCharacters(in: CharacterSet(charactersIn: "_")).uppercased()
}

func battleNetURL() -> URL? {
  if let u = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "net.battle.app") { return u }
  let p = "/Applications/Battle.net.app"
  return fm.fileExists(atPath: p) ? URL(fileURLWithPath: p) : nil
}

var GAME = ""        // set at launch
var CB_DIR: String?  // where CurseBreaker lives
let NO_LAUNCH = ARGS.contains("--no-launch")
let QUIT_WHEN_DONE = ARGS.contains("--quit-when-done")
let SNAPSHOT = argValue("--snapshot")
let DEMO = argValue("--demo")
let ICON = argValue("--icon")   // build helper: render the app icon to a 1024px PNG

let gold = Color(red: 0.98, green: 0.80, blue: 0.38)
let goldDeep = Color(red: 0.78, green: 0.55, blue: 0.18)
let ice = Color(red: 0.45, green: 0.78, blue: 1.0)
let good = Color(red: 0.42, green: 0.86, blue: 0.52)
let bad = Color(red: 1.0, green: 0.42, blue: 0.40)

// MARK: - Model

enum RowState: Equatable {
  case waiting, working, upToDate, updated, installed, failed(String), unknown
}

struct AddonRow: Identifiable {
  let id = UUID()
  let name: String
  var repo = ""          // "owner/repo" from the GitHub URL, used to match error lines
  var state: RowState = .waiting
  var version = ""
}

enum Phase { case starting, updating, finished, failed }

@MainActor
final class Updater: ObservableObject {
  @Published var rows: [AddonRow] = []
  @Published var done = 0
  @Published var total = 0
  @Published var phase: Phase = .starting
  @Published var countdown = 5
  @Published var detail = "Waking up CurseBreaker…"
  var flavor = flavorTitle(GAME)

  private var proc: Process?
  private var pending = ""
  private var fullLog = ""
  private var finishedOnce = false
  private var launched = false
  private var lastErrorRow: Int?
  var rateLimited = false

  init(loadConfig: Bool = true) { if loadConfig { loadNames() } }

  func loadNames() {
    let url = URL(fileURLWithPath: GAME + "/WTF/CurseBreaker.json")
    guard let data = try? Data(contentsOf: url),
          let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let addons = json["Addons"] as? [[String: Any]] else { return }
    rows = addons.compactMap { a -> AddonRow? in
        guard let n = a["Name"] as? String else { return nil }
        var r = AddonRow(name: n)
        if let u = a["URL"] as? String {
          r.repo = u.replacingOccurrences(of: "https://github.com/", with: "")
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        }
        return r
      }
      .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    total = rows.count
  }

  var upToDateCount: Int { rows.filter { $0.state == .upToDate }.count }
  var updatedCount: Int { rows.filter { $0.state == .updated || $0.state == .installed }.count }
  var failedCount: Int { rows.filter { if case .failed = $0.state { return true }; return false }.count }

  func start() {
    guard let cbDir = CB_DIR else {
      phase = .failed; detail = "CurseBreaker not found — put it in your game folder (see README)."
      finish(status: -1); return
    }
    if rows.isEmpty {
      phase = .finished; detail = "No addons are managed by CurseBreaker yet."
      finish(status: 0); return
    }
    phase = .updating
    detail = "Checking GitHub for new releases…"
    for i in rows.indices { rows[i].state = .working }

    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/script")   // gives CurseBreaker the terminal it wants
    var cbArgs = ["-q", "/dev/null", "./CurseBreaker"]
    // binary in the parent "World of Warcraft" folder manages several clients: pick ours
    if cbDir != GAME { cbArgs += ["--client", (GAME as NSString).lastPathComponent.trimmingCharacters(in: CharacterSet(charactersIn: "_"))] }
    p.arguments = cbArgs + ["update"]
    p.currentDirectoryURL = URL(fileURLWithPath: cbDir)
    var env = ProcessInfo.processInfo.environment
    env["COLUMNS"] = "220"; env["TERM"] = "xterm-256color"
    p.environment = env
    let out = Pipe()
    p.standardOutput = out; p.standardError = out
    p.standardInput = FileHandle.nullDevice
    out.fileHandleForReading.readabilityHandler = { h in
      let d = h.availableData
      if d.isEmpty { h.readabilityHandler = nil; return }
      let s = String(decoding: d, as: UTF8.self)
      Task { @MainActor in self.consume(s) }
    }
    p.terminationHandler = { pr in
      let code = pr.terminationStatus
      // let the last bytes drain before wrapping up
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { Task { @MainActor in self.finish(status: code) } }
    }
    do { try p.run(); proc = p } catch {
      phase = .failed; detail = "Couldn't start CurseBreaker: \(error.localizedDescription)"
      finish(status: -1); return
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + TIMEOUT) { [weak self] in
      Task { @MainActor in
        guard let self, let p = self.proc, p.isRunning else { return }
        self.fullLog += "\n[timed out after \(Int(TIMEOUT))s]\n"
        p.terminate()
      }
    }
  }

  static let ansi = try! NSRegularExpression(pattern: "\u{1B}\\[[0-9;?]*[A-Za-z]|\u{1B}\\][^\u{07}\u{1B}]*(\u{07}|\u{1B}\\\\)|[\u{04}\u{08}]")
  static let prog = try! NSRegularExpression(pattern: "(\\d+)/(\\d+) \\|")

  func clean(_ s: String) -> String {
    let r = NSRange(s.startIndex..., in: s)
    return Updater.ansi.stringByReplacingMatches(in: s, range: r, withTemplate: "")
  }

  func consume(_ raw: String) {
    let s = clean(raw)
    fullLog += s
    // progress counter "n/N |"
    let r = NSRange(s.startIndex..., in: s)
    if let m = Updater.prog.matches(in: s, range: r).last,
       let a = Range(m.range(at: 1), in: s), let b = Range(m.range(at: 2), in: s),
       let n = Int(s[a]), let t = Int(s[b]), t > 0 {
      withAnimation(.easeOut(duration: 0.35)) { done = n; total = t }
      detail = n < t ? "Checking addon \(min(n + 1, t)) of \(t)…" : "Tallying results…"
    }
    // finished table rows: │ Status │ Name by Author │ Version │
    pending += s.replacingOccurrences(of: "\r", with: "\n")
    var lines = pending.components(separatedBy: "\n")
    pending = lines.removeLast()
    for line in lines {
      if line.contains("│") { parseRow(line) } else { parseError(line) }
    }
  }

  // CurseBreaker prints problems as:
  //   RuntimeError: Failed to parse addon data: owner/repo
  //   GitHub API rate limit exceeded. Try later or provide personal access token.
  func parseError(_ line: String) {
    let l = line.trimmingCharacters(in: .whitespaces)
    if let r = l.range(of: "Failed to parse addon data:") {
      let slug = l[r.upperBound...].trimmingCharacters(in: .whitespaces).lowercased()
      if let i = rows.firstIndex(where: { !$0.repo.isEmpty && $0.repo.lowercased() == slug }) {
        lastErrorRow = i
        withAnimation(.spring(response: 0.4, dampingFraction: 0.7)) { rows[i].state = .failed("Error") }
      }
    } else if l.lowercased().contains("rate limit") {
      rateLimited = true
      if let i = lastErrorRow { rows[i].state = .failed("GitHub limit") }
      detail = "GitHub's hourly limit was reached…"
    } else if l.hasPrefix("RuntimeError:") || l.hasPrefix("Error") {
      lastErrorRow = nil
    }
  }

  func parseRow(_ line: String) {
    let f = line.split(separator: "│").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    guard f.count >= 3, f[0] != "Status" else { return }
    let status = f[0], who = f[1], version = f[2]
    guard let i = rows.firstIndex(where: { who.hasPrefix($0.name) }) else { return }
    let st: RowState
    switch status.lowercased() {
    case "up-to-date": st = .upToDate
    case "updated": st = .updated
    case "installed": st = .installed
    default: st = status.lowercased().contains("fail") || status.lowercased().contains("error") ? .failed(status) : .failed(status)
    }
    withAnimation(.spring(response: 0.4, dampingFraction: 0.7)) {
      rows[i].state = st; rows[i].version = version
    }
  }

  func finish(status: Int32) {
    guard !finishedOnce else { return }
    finishedOnce = true
    if !pending.isEmpty { if pending.contains("│") { parseRow(pending) }; pending = "" }
    for i in rows.indices where rows[i].state == .working || rows[i].state == .waiting { rows[i].state = .unknown }
    if phase != .failed {
      let parsed = rows.contains { $0.state != .unknown }
      if parsed || rows.isEmpty {
        phase = (failedCount == rows.count && !rows.isEmpty) ? .failed : .finished
        withAnimation { done = total }
        if rateLimited { detail = "GitHub's hourly limit hit — addons left as they were. Try again later." }
        else if failedCount == rows.count && !rows.isEmpty { detail = "No addons could be checked — see the log." }
        else if failedCount > 0 { detail = "\(failedCount) addon(s) couldn't update — the rest are ready." }
        else if updatedCount > 0 { detail = "\(updatedCount) updated, \(upToDateCount) already current." }
        else if !rows.isEmpty { detail = "Everything is already up to date." }
      } else {
        phase = .failed
        detail = "CurseBreaker didn't report results (exit \(status)). Check the log."
      }
    }
    writeLog(status: status)
    printSummary()
    if let path = SNAPSHOT { saveSnapshot(of: self, to: path) }
    if QUIT_WHEN_DONE { launch(); return }
    countdown = phase == .failed ? 8 : 4
    tick()
  }

  func tick() {
    guard !launched else { return }
    if countdown <= 0 { launch(); return }
    DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
      Task { @MainActor in
        guard let self, !self.launched else { return }
        self.countdown -= 1; self.tick()
      }
    }
  }

  func skip() {
    if let p = proc, p.isRunning { fullLog += "\n[skipped by user]\n"; p.terminate() }
    launch()
  }

  func launch() {
    guard !launched else { return }
    launched = true
    if !NO_LAUNCH, let bn = battleNetURL() { NSWorkspace.shared.open(bn) }
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { NSApp.terminate(nil) }
  }

  func writeLog(status: Int32) {
    let df = DateFormatter(); df.dateFormat = "yyyy-MM-dd HH:mm:ss"
    var text = "===== \(df.string(from: Date())) (exit \(status)) =====\n"
    text += fullLog.components(separatedBy: "\n").filter { !$0.contains("━") }.joined(separator: "\n") + "\n"
    let url = URL(fileURLWithPath: LOG)
    var existing = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
    existing += text
    let lines = existing.components(separatedBy: "\n")
    if lines.count > 2000 { existing = lines.suffix(2000).joined(separator: "\n") }
    try? existing.write(to: url, atomically: true, encoding: .utf8)
  }

  func printSummary() {
    print("PHASE: \(phase)  progress \(done)/\(total)  — \(detail)")
    for r in rows { print("  \(r.name): \(r.state) \(r.version)") }
  }
}

// MARK: - Views

struct Spinner: View {
  var color: Color = gold
  var size: CGFloat = 14
  @State private var spin = false
  var body: some View {
    Circle().trim(from: 0.08, to: 0.78)
      .stroke(AngularGradient(colors: [color.opacity(0.05), color], center: .center),
              style: StrokeStyle(lineWidth: 2.2, lineCap: .round))
      .frame(width: size, height: size)
      .rotationEffect(.degrees(spin ? 360 : 0))
      .animation(.linear(duration: 0.9).repeatForever(autoreverses: false), value: spin)
      .onAppear { spin = true }
  }
}

struct Crest: View {
  let phase: Phase
  var warn = false
  @State private var spin = false
  @State private var pulse = false
  var body: some View {
    ZStack {
      Circle().fill(RadialGradient(colors: [gold.opacity(0.35), .clear], center: .center, startRadius: 2, endRadius: 70))
        .frame(width: 150, height: 150)
        .scaleEffect(pulse ? 1.08 : 0.92)
        .animation(.easeInOut(duration: 1.6).repeatForever(autoreverses: true), value: pulse)
      Circle().stroke(gold.opacity(0.18), lineWidth: 1).frame(width: 96, height: 96)
      if phase == .updating || phase == .starting {
        Circle().trim(from: 0, to: 0.32)
          .stroke(AngularGradient(colors: [gold.opacity(0), gold, .white], center: .center),
                  style: StrokeStyle(lineWidth: 3, lineCap: .round))
          .frame(width: 96, height: 96)
          .rotationEffect(.degrees(spin ? 360 : 0))
          .animation(.linear(duration: 1.4).repeatForever(autoreverses: false), value: spin)
        Circle().trim(from: 0.5, to: 0.62)
          .stroke(ice.opacity(0.8), style: StrokeStyle(lineWidth: 2, lineCap: .round))
          .frame(width: 108, height: 108)
          .rotationEffect(.degrees(spin ? -360 : 0))
          .animation(.linear(duration: 2.6).repeatForever(autoreverses: false), value: spin)
      } else {
        Circle().stroke(phase == .failed ? bad : (warn ? gold : good), lineWidth: 2.5).frame(width: 96, height: 96)
      }
      Group {
        ZStack {
          Circle().fill(LinearGradient(colors: [Color(red: 0.16, green: 0.12, blue: 0.05), Color(red: 0.05, green: 0.04, blue: 0.02)],
                                       startPoint: .top, endPoint: .bottom))
            .frame(width: 68, height: 68)
            .overlay(Circle().stroke(LinearGradient(colors: [gold, goldDeep], startPoint: .top, endPoint: .bottom), lineWidth: 1.5))
          Image(systemName: "shield.lefthalf.filled")
            .font(.system(size: 30, weight: .semibold))
            .foregroundStyle(LinearGradient(colors: [Color(red: 1, green: 0.92, blue: 0.65), goldDeep], startPoint: .top, endPoint: .bottom))
        }
      }
      .shadow(color: gold.opacity(0.6), radius: 10)
    }
    .frame(height: 150)
    .onAppear { spin = true; pulse = true }
  }
}

struct ProgressBarView: View {
  let fraction: Double
  let active: Bool
  @State private var shimmer = false
  var body: some View {
    GeometryReader { g in
      ZStack(alignment: .leading) {
        Capsule().fill(Color.white.opacity(0.07))
        Capsule().stroke(gold.opacity(0.25), lineWidth: 0.5)
        Capsule()
          .fill(LinearGradient(colors: [goldDeep, gold, Color(red: 1, green: 0.93, blue: 0.7)], startPoint: .leading, endPoint: .trailing))
          .frame(width: max(10, g.size.width * fraction))
          .overlay(
            LinearGradient(colors: [.clear, .white.opacity(active ? 0.55 : 0), .clear], startPoint: .leading, endPoint: .trailing)
              .frame(width: 70)
              .offset(x: shimmer ? g.size.width : -70)
              .animation(.linear(duration: 1.3).repeatForever(autoreverses: false), value: shimmer)
              .mask(Capsule())
            , alignment: .leading)
          .clipShape(Capsule())
          .shadow(color: gold.opacity(0.7), radius: 6)
      }
    }
    .frame(height: 10)
    .onAppear { shimmer = true }
  }
}

struct RowView: View {
  let row: AddonRow
  var body: some View {
    HStack(spacing: 12) {
      ZStack {
        switch row.state {
        case .waiting: Image(systemName: "circle.dotted").foregroundStyle(.white.opacity(0.3))
        case .working: Spinner()
        case .upToDate: Image(systemName: "checkmark.circle.fill").foregroundStyle(good)
        case .updated, .installed: Image(systemName: "arrow.down.circle.fill").foregroundStyle(gold)
        case .failed: Image(systemName: "xmark.octagon.fill").foregroundStyle(bad)
        case .unknown: Image(systemName: "questionmark.circle").foregroundStyle(.white.opacity(0.5))
        }
      }
      .font(.system(size: 15, weight: .semibold))
      .frame(width: 20)
      .transition(.scale.combined(with: .opacity))

      Text(row.name)
        .font(.system(size: 13.5, weight: .medium))
        .foregroundStyle(.white.opacity(0.92))
      Spacer()
      Text(label)
        .font(.system(size: 11.5, weight: .semibold, design: .rounded))
        .foregroundStyle(labelColor)
        .padding(.horizontal, 8).padding(.vertical, 3)
        .background(Capsule().fill(labelColor.opacity(0.12)))
    }
    .padding(.horizontal, 14).padding(.vertical, 9)
    .background(
      RoundedRectangle(cornerRadius: 9)
        .fill(row.state == .updated ? gold.opacity(0.08) : Color.white.opacity(0.035))
    )
  }
  var label: String {
    switch row.state {
    case .waiting: return "Queued"
    case .working: return "Checking…"
    case .upToDate: return "Up to date · \(short(row.version))"
    case .updated: return "Updated → \(short(row.version))"
    case .installed: return "Installed \(short(row.version))"
    case .failed(let s): return s
    case .unknown: return "No result"
    }
  }
  var labelColor: Color {
    switch row.state {
    case .upToDate: return good
    case .updated, .installed: return gold
    case .failed: return bad
    case .working: return ice
    default: return .white.opacity(0.5)
    }
  }
  func short(_ v: String) -> String {
    var s = v
    if s.hasPrefix("bundle/") { s = String(s.dropFirst(7)) }
    if let plus = s.firstIndex(of: "+") { s = String(s[..<plus]) }
    if s.lowercased().hasPrefix("plater-") { s = String(s.dropFirst(7)) }
    return s
  }
}

struct ContentView: View {
  @ObservedObject var u: Updater
  var title: String {
    switch u.phase {
    case .starting: return "Preparing"
    case .updating: return "Updating Addons"
    case .finished: return "Ready for Azeroth"
    case .failed: return "Update Hit a Snag"
    }
  }
  var fraction: Double { u.total == 0 ? 0 : Double(u.done) / Double(u.total) }

  var body: some View {
    ZStack {
      LinearGradient(colors: [Color(red: 0.05, green: 0.07, blue: 0.14), Color(red: 0.015, green: 0.015, blue: 0.035)],
                     startPoint: .top, endPoint: .bottom)
      RadialGradient(colors: [gold.opacity(0.16), .clear], center: UnitPoint(x: 0.5, y: 0.12), startRadius: 0, endRadius: 330)
      RadialGradient(colors: [ice.opacity(0.07), .clear], center: UnitPoint(x: 0.1, y: 1.0), startRadius: 0, endRadius: 300)

      VStack(spacing: 0) {
        Crest(phase: u.phase, warn: u.failedCount > 0).padding(.top, 26)
        Text("WORLD OF WARCRAFT · \(u.flavor)")
          .font(.system(size: 10.5, weight: .heavy)).tracking(3.5)
          .foregroundStyle(gold.opacity(0.85))
          .padding(.top, 4)
        Text(title)
          .font(.system(size: 26, weight: .semibold, design: .serif))
          .foregroundStyle(LinearGradient(colors: [.white, Color(red: 1, green: 0.9, blue: 0.7)], startPoint: .top, endPoint: .bottom))
          .padding(.top, 6)
          .contentTransition(.opacity)

        VStack(spacing: 8) {
          ProgressBarView(fraction: fraction, active: u.phase == .updating)
          HStack {
            Text(u.detail).lineLimit(1)
            Spacer()
            Text("\(u.done) / \(u.total)").monospacedDigit()
          }
          .font(.system(size: 11.5)).foregroundStyle(.white.opacity(0.6))
        }
        .padding(.horizontal, 30).padding(.top, 18)

        // up to 6 rows fit; more scroll
        Group {
          if u.rows.count > 6 {
            ScrollView(.vertical, showsIndicators: true) {
              VStack(spacing: 6) { ForEach(u.rows) { RowView(row: $0) } }
            }
            .frame(height: 6 * 44)
          } else {
            VStack(spacing: 6) { ForEach(u.rows) { RowView(row: $0) } }
          }
        }
        .padding(.horizontal, 24).padding(.top, 16)

        Spacer(minLength: 12)

        HStack {
          if u.phase == .finished || u.phase == .failed {
            HStack(spacing: 6) {
              Spinner(color: gold, size: 12)
              Text("Launching Battle.net in \(max(u.countdown, 0))…")
            }
            .font(.system(size: 12)).foregroundStyle(.white.opacity(0.7))
          } else {
            Text("Takes a few seconds").font(.system(size: 12)).foregroundStyle(.white.opacity(0.45))
          }
          Spacer()
          Button(action: { NSWorkspace.shared.open(URL(fileURLWithPath: LOG)) }) {
            Image(systemName: "doc.text.magnifyingglass")
          }
          .buttonStyle(GhostButton()).help("Open the update log")
          Button(action: { u.skip() }) {
            Text(u.phase == .updating || u.phase == .starting ? "Skip & Play" : "Play Now")
          }
          .buttonStyle(GoldButton())
          .keyboardShortcut(.defaultAction)
        }
        .padding(.horizontal, 24).padding(.bottom, 20)
      }
    }
    .frame(width: 460, height: 590)
    .preferredColorScheme(.dark)
  }
}

struct GoldButton: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .font(.system(size: 13, weight: .bold))
      .foregroundStyle(Color(red: 0.16, green: 0.09, blue: 0.0))
      .padding(.horizontal, 18).padding(.vertical, 8)
      .background(Capsule().fill(LinearGradient(colors: [Color(red: 1, green: 0.88, blue: 0.5), goldDeep], startPoint: .top, endPoint: .bottom)))
      .overlay(Capsule().stroke(Color.white.opacity(0.35), lineWidth: 0.6))
      .shadow(color: gold.opacity(configuration.isPressed ? 0.2 : 0.5), radius: 8)
      .scaleEffect(configuration.isPressed ? 0.96 : 1)
  }
}

struct GhostButton: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .font(.system(size: 13, weight: .semibold))
      .foregroundStyle(.white.opacity(configuration.isPressed ? 0.5 : 0.75))
      .padding(8)
      .background(Circle().fill(Color.white.opacity(0.07)))
  }
}

// MARK: - Snapshot (testing)

@MainActor
func saveSnapshot(of u: Updater, to path: String) {
  let r = ImageRenderer(content: ContentView(u: u))
  r.scale = 2
  guard let img = r.nsImage, let tiff = img.tiffRepresentation,
        let rep = NSBitmapImageRep(data: tiff), let png = rep.representation(using: .png, properties: [:]) else {
    print("snapshot failed"); return
  }
  try? png.write(to: URL(fileURLWithPath: path))
  print("snapshot: \(path)")
}

// MARK: - App icon (build helper)

struct AppIconView: View {
  var body: some View {
    ZStack {
      RoundedRectangle(cornerRadius: 230, style: .continuous)
        .fill(LinearGradient(colors: [Color(red: 0.10, green: 0.12, blue: 0.22), Color(red: 0.02, green: 0.02, blue: 0.05)],
                             startPoint: .top, endPoint: .bottom))
      RadialGradient(colors: [gold.opacity(0.45), .clear], center: .center, startRadius: 10, endRadius: 420)
      Circle().stroke(LinearGradient(colors: [Color(red: 1, green: 0.92, blue: 0.65), goldDeep], startPoint: .top, endPoint: .bottom), lineWidth: 26)
        .frame(width: 640, height: 640)
      Circle().trim(from: 0.0, to: 0.3)
        .stroke(ice, style: StrokeStyle(lineWidth: 16, lineCap: .round))
        .frame(width: 720, height: 720).rotationEffect(.degrees(200))
      Image(systemName: "shield.lefthalf.filled")
        .font(.system(size: 330, weight: .semibold))
        .foregroundStyle(LinearGradient(colors: [Color(red: 1, green: 0.93, blue: 0.68), goldDeep], startPoint: .top, endPoint: .bottom))
        .shadow(color: gold.opacity(0.6), radius: 30)
      Image(systemName: "arrow.down.circle.fill")
        .font(.system(size: 170, weight: .bold))
        .foregroundStyle(.white, good)
        .offset(x: 250, y: 250)
    }
    .frame(width: 1024, height: 1024)
    .padding(0)
  }
}

@MainActor
func renderIcon(_ path: String) {
  let r = ImageRenderer(content: AppIconView().scaleEffect(0.805).frame(width: 1024, height: 1024))
  r.scale = 1
  guard let img = r.nsImage, let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
        let png = rep.representation(using: .png, properties: [:]) else { print("icon failed"); return }
  try? png.write(to: URL(fileURLWithPath: path)); print("icon: \(path)")
}

// MARK: - App

final class AppDelegate: NSObject, NSApplicationDelegate {
  var window: NSWindow!
  var updater: Updater!

  @MainActor func applicationDidFinishLaunching(_ n: Notification) {
    if let out = ICON { renderIcon(out); NSApp.terminate(nil); return }
    if let base = DEMO { GAME = "/demo/_forever_"; renderDemo(base); NSApp.terminate(nil); return }
    let optionHeld = NSEvent.modifierFlags.contains(.option)
    guard let game = resolveGameFolder(forcePick: optionHeld) else {
      // no folder chosen: just open Battle.net
      if !NO_LAUNCH, let bn = battleNetURL() { NSWorkspace.shared.open(bn) }
      NSApp.terminate(nil); return
    }
    GAME = game
    CB_DIR = curseBreakerDir(for: game)
    updater = Updater()
    let host = NSHostingView(rootView: ContentView(u: updater))
    window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 460, height: 590),
                      styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
    window.titlebarAppearsTransparent = true
    window.titleVisibility = .hidden
    window.isMovableByWindowBackground = true
    window.backgroundColor = NSColor(red: 0.03, green: 0.04, blue: 0.08, alpha: 1)
    window.contentView = host
    window.center()
    window.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.updater.start() }
  }
  func applicationShouldTerminateAfterLastWindowClosed(_ s: NSApplication) -> Bool { true }

  @MainActor func renderDemo(_ base: String) {
    let names = ["Console Port", "Plater", "Questie", "RestedXP Guides", "Routes"]
    let a = Updater(loadConfig: false)
    a.rows = names.map { AddonRow(name: $0) }
    a.total = 5; a.done = 2; a.phase = .updating; a.detail = "Checking addon 3 of 5…"
    a.rows[0].state = .upToDate; a.rows[0].version = "3.3.22"
    a.rows[1].state = .updated; a.rows[1].version = "Plater-v665"
    for i in 2..<5 { a.rows[i].state = .working }
    saveSnapshot(of: a, to: base + "-updating.png")
    let b = Updater(loadConfig: false)
    b.rows = a.rows; b.total = 5; b.done = 5; b.phase = .finished; b.countdown = 3
    b.rows[2].state = .upToDate; b.rows[2].version = "bundle/v12.20.0+v1.1.14"
    b.rows[3].state = .updated; b.rows[3].version = "v4.11.44"
    b.rows[4].state = .failed("Failed"); b.rows[4].version = ""
    b.detail = "1 addon(s) couldn't update — the rest are ready."
    a.flavor = "FOREVER"; b.flavor = "FOREVER"
    saveSnapshot(of: b, to: base + "-done.png")
  }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
