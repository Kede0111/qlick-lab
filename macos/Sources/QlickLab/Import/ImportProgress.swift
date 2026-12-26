// Qlick Lab — GPL-3.0-only.
import AppKit
import SwiftUI

/// An import as it runs, and its account once it's done. Two ways to watch it: the Film Lab, where the roll passes
/// through the gate and its contact sheet builds up underneath, and a compact list for large imports. Either way
/// the figures stay in sight: how many, how much, how fast, how long, how many errors.
///
/// The Film Lab goes at its own pace (`FilmPass`): an import over before it says so at once, with the way out, and the
/// film goes on for whoever stays.
struct ImportProgressView: View {
    let model: EditorModel
    let run: ImportRun
    private var session: ImportSession { model.lab.importer }

    /// The compact list above a few hundred frames, with Reduce Motion or on low power; else the Film Lab.
    private var compact: Bool {
        switch session.progressStyle {
        case .compact: return true
        case .filmLab: return false
        case .automatic:
            return run.total > ImportProgressStyle.compactAbove || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion || ProcessInfo.processInfo.isLowPowerModeEnabled
        }
    }

    /// The import is over and the film still passes: the way out is in the bar.
    private var developing: Bool { run.finished && !compact && !run.pass.over }

    var body: some View {
        @Bindable var session = session
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                if developing { Image(systemName: "checkmark.circle.fill").font(.system(size: 22)).foregroundStyle(Theme.paper).transition(.opacity) }
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(Theme.title(15)).foregroundStyle(Theme.paper)
                    if let waiting = run.waitingFor {
                        Text("Waiting for “\(waiting)”. Put it back and the import goes on where it stopped.").font(.system(size: 11.5)).foregroundStyle(Theme.warn)
                    } else if let name = run.currentName, !run.finished {
                        Text(run.paused ? "Paused" : "\(run.adding ? "Adding" : "Copying") \(name)").font(Theme.value(11.5)).foregroundStyle(Theme.dim)
                    } else if developing {
                        Text(run.account(checked: session.options.verify)).font(.system(size: 11.5)).foregroundStyle(Theme.dim)
                    }
                }
                Spacer(minLength: 8)
                if !run.finished {
                    Picker("", selection: $session.progressStyle) { ForEach(ImportProgressStyle.allCases, id: \.self) { Text($0.title).tag($0) } }
                        .labelsHidden().controlSize(.small).fixedSize().help("How the import is shown")
                    if !run.adding {
                        Button(run.paused ? "Resume" : "Pause") { session.togglePause() }.buttonStyle(QPillButtonStyle())
                            .help("Waits after the file being copied")
                    }
                    Button("Stop") { session.stop() }.buttonStyle(QPillButtonStyle())
                        .help(run.adding ? "Stops after the current photograph. Those added stay."
                                         : "Stops after the current file. What’s copied stays.")
                } else if developing {
                    Button("Summary") { run.pass.end() }.buttonStyle(QPillButtonStyle()).help("The import’s account, without waiting for the film")
                    Button("Done") { session.dismissRun() }.buttonStyle(QPillButtonStyle()).help("Back to the source")
                    if !run.folders.isEmpty { OpenImportedButton(session: session) }
                }
            }
            .padding(.horizontal, 18).frame(height: 54)
            .background(Color(white: 0.04))
            .animation(.easeOut(duration: 0.3), value: developing)

            // The safelight: the one red line.
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Rectangle().fill(Color.white.opacity(0.08))
                    Rectangle().fill(Theme.accent).frame(width: geometry.size.width * run.fraction)
                }
            }
            .frame(height: 2)
            .animation(.linear(duration: 0.15), value: run.fraction)

            ZStack(alignment: .top) {
                if run.finished, !developing { ImportAccount(model: model, run: run).transition(.opacity) }
                else if compact { ImportList(run: run) }
                else { FilmLabView(run: run, developed: session.developed).transition(.opacity) }
                // Always in sight.
                Text(run.figures).font(Theme.value(12.5)).foregroundStyle(Theme.paper)
                    .padding(.horizontal, 16).frame(height: 32)
                    .glass(Capsule())
                    .padding(.top, 14)
                    .accessibilityLabel("Import progress: \(run.figures)")
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .animation(.easeInOut(duration: 0.5), value: run.pass.over)
        }
    }

    private var title: String {
        if run.adding {
            if run.finished { return run.stopped ? "Adding stopped" : run.failed > 0 ? "Added, with errors" : "Added" }
            return "Adding from “\(run.sourceName)”"
        }
        if run.finished { return run.stopped ? "Import stopped" : run.failed > 0 ? "Imported, with errors" : "Imported" }
        return "Importing from “\(run.sourceName)”"
    }
}

// MARK: Compact

/// Every file and its state, plainly: for imports of thousands, and for whoever wants no animation.
private struct ImportList: View {
    let run: ImportRun

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                LazyVStack(spacing: 0) {
                    ForEach(Array(run.order.enumerated()), id: \.element) { index, id in
                        let state = run.state(of: id)
                        HStack(spacing: 10) {
                            Text("\(index + 1)").font(Theme.value(10.5)).foregroundStyle(Theme.faint).frame(width: 44, alignment: .trailing)
                            Image(systemName: symbol(state)).font(.system(size: 11)).foregroundStyle(state == .failed ? Theme.warn : state == .verified ? Theme.paper : Theme.dim).frame(width: 16)
                            Text(id.lastPathComponent).font(Theme.value(11.5)).foregroundStyle(state == .waiting ? Theme.dim : Theme.paper).frame(width: 190, alignment: .leading).lineLimit(1)
                            Text(run.adding ? "" : run.written[id].map { $0.deletingLastPathComponent().lastPathComponent + " / " + $0.lastPathComponent } ?? "").font(Theme.value(11)).foregroundStyle(Theme.dim)
                                .lineLimit(1).truncationMode(.middle)
                            Spacer(minLength: 4)
                            Text(word(state, adding: run.adding)).font(.system(size: 11)).foregroundStyle(state == .failed ? Theme.warn : Theme.dim)
                        }
                        .padding(.horizontal, 16).frame(height: 24)
                        .background(state == .copying ? Color.white.opacity(0.06) : .clear)
                        .id(id)
                    }
                }
                .padding(.top, 60).padding(.bottom, 16)
            }
            .onChange(of: run.done) {
                if let current = run.order.first(where: { run.state(of: $0) == .copying }) { proxy.scrollTo(current, anchor: .center) }
            }
        }
    }

    private func symbol(_ state: ImportFrameState) -> String {
        switch state {
        case .waiting: "circle"
        case .copying: "arrow.down.circle"
        case .verified: "checkmark.circle.fill"
        case .failed: "exclamationmark.triangle.fill"
        }
    }
    private func word(_ state: ImportFrameState, adding: Bool) -> String {
        switch state {
        case .waiting: "Waiting"
        case .copying: adding ? "Adding" : "Copying"
        case .verified: adding ? "Added" : "Copied and checked"
        case .failed: adding ? "Added, marks not saved" : "Failed"
        }
    }
}

// MARK: The account

private struct OpenImportedButton: View {
    let session: ImportSession
    var body: some View {
        Button { session.openImported() } label: { Label("Open the Contact Sheet", systemImage: "film") }.buttonStyle(QPrimaryButtonStyle())
            .help("The photographs just imported")
    }
}

/// What the import did, in plain words, and what can be done next.
private struct ImportAccount: View {
    let model: EditorModel
    let run: ImportRun
    private var session: ImportSession { model.lab.importer }

    var body: some View {
        let session = session
        let good = run.done - run.failed
        let left = run.total - run.done
        let checked = session.options.verify
        let archive = session.chosenArchive?.name ?? session.options.archive.trimmingCharacters(in: .whitespaces)
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 12) {
                    Image(systemName: run.failed > 0 || run.stopped ? "exclamationmark.circle" : "checkmark.circle")
                        .font(.system(size: 30, weight: .light)).foregroundStyle(run.failed > 0 ? Theme.warn : Theme.paper)
                    VStack(alignment: .leading, spacing: 3) {
                        if run.adding {
                            Text("\(run.done) \(run.done == 1 ? "photograph" : "photographs") added").font(Theme.title(18)).foregroundStyle(Theme.paper)
                            Text("in \(ImportRun.duration(run.elapsed)), from \(run.folders.count) \(run.folders.count == 1 ? "folder" : "folders")\(archive.isEmpty ? "" : ", in “\(archive)”")").font(.system(size: 12.5)).foregroundStyle(Theme.dim)
                        } else {
                            Text("\(good) \(good == 1 ? "photograph" : "photographs") copied\(checked ? " and checked" : "")").font(Theme.title(18)).foregroundStyle(Theme.paper)
                            Text("in \(ImportRun.duration(run.elapsed)), to \(run.folders.count) \(run.folders.count == 1 ? "folder" : "folders")").font(.system(size: 12.5)).foregroundStyle(Theme.dim)
                        }
                    }
                }
                if run.stopped, left > 0 {
                    line(run.adding ? "\(left) not added. Add them again whenever you like: those already in the Archive are left as they are."
                                    : "\(left) still to copy. Nothing is lost: take the import up again whenever you like.")
                }
                if !run.adding, !run.stopped, run.failed == 0, session.source?.kind == .card {
                    let skipped = session.frames.count - run.total
                    line(checked
                         ? "Every photograph you chose has a copy that was read back and matches the card." + (skipped > 0 ? " \(skipped) on the card were left out." : " The card can be formatted in the camera.")
                         : "The copies weren’t checked against the card (Check every copy is off).")
                    if run.ejected { line("“\(run.sourceName)” was ejected.") }
                }
                if !run.failures.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        CapsLabel(run.adding ? "Marks not saved" : "Not copied", color: Theme.warn)
                        ForEach(Array(run.failures.prefix(50).enumerated()), id: \.offset) { _, failure in
                            Text("\(failure.name): \(failure.reason)").font(.system(size: 11.5)).foregroundStyle(Theme.paper).fixedSize(horizontal: false, vertical: true)
                        }
                        if run.failures.count > 50 { Text("and \(run.failures.count - 50) more, listed in the import report").font(.system(size: 11)).foregroundStyle(Theme.dim) }
                    }
                }
                if !run.notes.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        CapsLabel("Notes")
                        ForEach(Array(run.notes.enumerated()), id: \.offset) { _, note in
                            Text(note).font(.system(size: 11.5)).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                if !run.adding { line("An import report with every file’s SHA-256 is in each folder.") }
                HStack(spacing: 8) {
                    if !run.folders.isEmpty {
                        OpenImportedButton(session: session)
                        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting(run.folders) }.buttonStyle(QPillButtonStyle())
                    }
                    if session.unfinished != nil { Button("Resume") { session.run = nil; session.resume() }.buttonStyle(QPillButtonStyle()) }
                    if session.source?.volume != nil, !run.ejected { Button("Eject") { session.eject(); session.dismissRun() }.buttonStyle(QPillButtonStyle()) }
                    Button("Done") { session.dismissRun() }.buttonStyle(QPillButtonStyle())
                }
                .padding(.top, 4)
            }
            .frame(maxWidth: 620, alignment: .leading)
            .padding(.top, 78).padding(.horizontal, 28).padding(.bottom, 28)
            .frame(maxWidth: .infinity)
        }
    }

    private func line(_ text: String) -> some View {
        Text(text).font(.system(size: 12.5)).foregroundStyle(Color(white: 0.82)).fixedSize(horizontal: false, vertical: true)
    }
}

/// The import under way, wherever you are in the lab: in the sidebar, with a way back to it.
struct ImportSidebarProgress: View {
    let model: EditorModel
    var body: some View {
        let session = model.lab.importer
        if let run = session.run, !run.finished {
            Button { model.lab.show(.importer) } label: {
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text(run.waitingFor != nil ? "Import waiting" : run.paused ? "Import paused" : run.adding ? "Adding" : "Importing").font(.system(size: 10.5)).foregroundStyle(run.waitingFor != nil ? Theme.warn : Theme.dim)
                        Spacer()
                        Text("\(run.done) / \(run.total)").font(Theme.value(10.5)).foregroundStyle(Theme.dim)
                    }
                    ProgressView(value: run.fraction).progressViewStyle(.linear).tint(Theme.accent).controlSize(.mini)
                }
                .padding(.horizontal, 20).padding(.bottom, 8)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(run.figures)
        }
    }
}
