import PerformanceCore
import SwiftUI
import SaaSMakerUI

struct DashboardView: View {
    @Environment(\.openSettings) private var openSettings
    @ObservedObject var model: DiagnosisViewModel
    @ObservedObject var live: LiveViewModel
    @State private var destination = "Processes"
    @State private var showingLeaders = false
    @State private var showingDeleteRecentRuns = false
    @State private var showingDeleteBaseline = false
    @State private var showingReplaceBaseline = false
    private var onDestinationChanged: ((String) -> Void)?
    private let startsServices: Bool
    private let embedded: Bool
    private let entryAction: PerformanceRoute?

    init(model: DiagnosisViewModel, live: LiveViewModel, initialDestination: String = "Processes",
         startsServices: Bool = true, embedded: Bool = false, entryAction: PerformanceRoute? = nil, onDestinationChanged: ((String) -> Void)? = nil) {
        self.model = model; self.live = live
        self.startsServices = startsServices
        self.embedded = embedded
        self.entryAction = entryAction
        self.onDestinationChanged = onDestinationChanged
        _destination = State(initialValue: initialDestination)
    }

    private var diagnosisTitle: String {
        switch entryAction {
        case .traces: "Traces and recent runs"
        case .followUp: "Compare a follow-up"
        default: embedded ? "Diagnose a slow moment" : "Root-cause analysis"
        }
    }

    private var diagnosisSubtitle: String {
        switch entryAction {
        case .traces: "Import a stack profile or select a saved recording to export its trace."
        case .followUp: model.recentReports.isEmpty && model.report == nil ? "Record a first slowdown to enable a before-and-after comparison." : "Compare the same task before and after a change."
        default: "Record while your Mac feels slow to see what changed around that moment."
        }
    }

    var body: some View {
        HStack(spacing: 0) {
            if !embedded {
                sidebar
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("workspace-sidebar")
            }
            VStack(spacing: 0) {
                if !embedded {
                    SMWorkspaceScopeBar(LivePage(rawValue: destination) == nil ? "Investigation" : "Live diagnostics",
                                        systemImage: "waveform.path.ecg", detail: "Local to this Mac") {
                        Button("Find CPU & RAM culprits") { showingLeaders = true }
                            .buttonStyle(SMMacButtonStyle(.primary))
                            .accessibilityIdentifier("find-resource-culprits")
                    }
                }
            ZStack {
                if let page = LivePage(rawValue: destination) {
                    LiveWorkloadsView(model: live, page: page, switchProcessView: embedded ? { next in
                        destination = next.rawValue
                    } : nil, recordSlowdown: {
                        destination = "Diagnose"
                        if !model.isRecording { model.markSlowMoment() }
                    })
                } else if destination == "Configuration" {
                    ConfigurationView()
                } else if destination == "App access" {
                    AppAccessAuditView(live: live)
                } else if destination == "Fans & heat" {
                    FanInvestigationView(model: model, hardware: live.latestEvidence?.incident?.hardware, snapshot: live.snapshot) { workload in
                        live.selection = [workload.owner.id]
                        destination = "Processes"
                    }
                } else {
                    VStack(spacing: 0) {
                        SMWorkspaceHeader(diagnosisTitle, subtitle: diagnosisSubtitle) {
                          HStack(spacing: 8) {
                            if entryAction == .followUp {
                                Button("Prepare follow-up", action: model.performRecommendedAction)
                                    .disabled(model.isRecording || model.report == nil)
                            }
                            Button("Import stacks", action: model.importProfile).disabled(model.importingProfile)
                            if model.report != nil { Button("Export trace", action: model.exportTrace) }
                            Menu("Recent runs (\(model.recentReports.count))") {
                                ForEach(Array(model.recentReports.enumerated()), id: \.offset) { _, report in
                                    Button {
                                        model.review(report)
                                    } label: {
                                        Label("\(report.capture.startedAt.formatted(date: .abbreviated, time: .standard)) · \(report.rootCauseAnalysis.headline)",
                                              systemImage: model.report?.capture.startedAt == report.capture.startedAt ? "checkmark" : "clock")
                                    }
                                }
                                if !model.recentReports.isEmpty {
                                    Divider()
                                    Button("delete all recent runs…", role: .destructive) {
                                        showingDeleteRecentRuns = true
                                    }.accessibilityLabel("Delete all recent runs…")
                                }
                            }.disabled(model.recentReports.isEmpty || model.isRecording)
                                .help("Last ten completed recordings, stored locally on this Mac.")
                            if let baseline = model.savedBaselineReport {
                                Menu("Known-good baseline") {
                                    Button("review saved baseline") { model.review(baseline) }.accessibilityLabel("Review saved baseline")
                                    Divider()
                                    Button("delete saved baseline…", role: .destructive) {
                                        showingDeleteBaseline = true
                                    }.accessibilityLabel("Delete saved baseline…")
                                }.disabled(model.isRecording)
                            }
                            if model.historyStorageError != nil {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .foregroundStyle(PerformanceTheme.amber)
                                    .help(model.historyStorageError ?? "Recent-run storage unavailable")
                                    .accessibilityLabel(model.historyStorageError ?? "Recent-run storage unavailable")
                            }
                            if model.baselineStorageError != nil {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .foregroundStyle(PerformanceTheme.amber)
                                    .help(model.baselineStorageError ?? "Known-good baseline storage unavailable")
                                    .accessibilityLabel(model.baselineStorageError ?? "Known-good baseline storage unavailable")
                            }
                          }
                        }.padding(.horizontal, 32).padding(.top, 32)
                        if let error = model.errorMessage, model.report != nil {
                            Text(error).font(.callout).foregroundStyle(PerformanceTheme.coral).padding(.horizontal, 32)
                        }
                        ScrollView {
                            VStack(alignment: .leading, spacing: 0) {
                                diagnosisContent.frame(maxWidth: .infinity)
                                AppResponseSettingsView(live: live).padding(.horizontal, 32).padding(.vertical, 10)
                            }
                        }
                    }
                }
            }
            .background(PerformanceTheme.fog)
            .buttonStyle(SMMacButtonStyle())
            .clipped()
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("workspace-content")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("performance-workspace")
        .sheet(isPresented: $showingLeaders) { ResourceLeadersView(model: live) }
        .sheet(item: $model.importedProfile) {
            ImportedProfileView(profile: $0).buttonStyle(SMMacButtonStyle())
        }
        .sheet(isPresented: $model.preparingFollowUp) {
            if let report = model.report {
                FollowUpPreparationView(report: report, onCancel: { model.preparingFollowUp = false }, onRecord: model.recordFollowUp)
            }
        }
        .alert("Profile needs attention", isPresented: Binding(get: { model.profileImportError != nil }, set: { if !$0 { model.profileImportError = nil } })) {
            Button("OK") { model.profileImportError = nil }
        } message: { Text(model.profileImportError ?? "") }
        .onChange(of: destination, initial: true) { _, next in
            live.inspectPorts = next == "Ports"
            onDestinationChanged?(next)
        }
        .onChange(of: live.requestedDestination, initial: true) { _, requested in
            if let requested { destination = requested; live.requestedDestination = nil }
        }
        .performanceWindowChrome(embedded: embedded)
        .performanceTheme(PerformanceTheme.palette)
        .task {
            guard startsServices, !PerformanceStartupCheck.enabled else { return }
            await model.loadHistory()
            guard !Task.isCancelled else { return }
            live.start()
        }
        .onChange(of: model.recentReports.count, initial: true) { _, _ in
            if entryAction == .followUp, !model.isRecording, model.report == nil,
               let recent = model.recentReports.first { model.review(recent) }
        }
        .confirmationDialog("Delete all recent runs?", isPresented: $showingDeleteRecentRuns) {
            Button("Delete \(model.recentReports.count) saved runs", role: .destructive) {
                Task { await model.deleteRecentRuns() }
            }
        } message: {
            Text("This removes the local recordings and clears the open report. A separately saved known-good baseline stays available.")
        }
        .confirmationDialog("Delete known-good baseline?", isPresented: $showingDeleteBaseline) {
            Button("delete saved baseline", role: .destructive) {
                Task { await model.deleteKnownGoodBaseline() }
            }.accessibilityLabel("Delete saved baseline")
        } message: {
            Text("Future checks will no longer compare against this local capture. Recent runs stay available.")
        }
        .alert("Replace known-good baseline?", isPresented: $showingReplaceBaseline) {
            Button("replace baseline", role: .destructive) {
                if let report = model.report {
                    Task { await model.saveKnownGoodBaseline(report) }
                }
            }.accessibilityLabel("Replace baseline")
            Button("cancel", role: .cancel) {}.accessibilityLabel("Cancel")
        } message: {
            Text("The previous saved baseline will be replaced by this capture. Recent runs stay available.")
        }
    }

    private var sidebar: some View {
        SMWorkspaceSidebar {
            HStack(spacing: 8) {
                DaddyArtwork(brand: true).frame(width: 28, height: 32)
                Text("performancedaddy")
                    .font(.custom(PerformanceTheme.palette.displayFont, size: 16).weight(.semibold))
                    .tracking(-0.5).lineLimit(1).minimumScaleFactor(0.85)
            }
        } navigation: {
            ForEach(LivePage.allCases) { page in
                navigationItem(page.rawValue, icon: page.icon)
            }
            navigationHeading("Investigate").padding(.top, 18)
            navigationItem("Diagnose", icon: "waveform.path.ecg")
            navigationItem("Fans & heat", icon: "fan")
            navigationItem("App access", icon: "lock.shield")
            navigationItem("Configuration", icon: "doc.text.magnifyingglass")
        } footer: {
            VStack(alignment: .leading, spacing: 18) {
                Button { destination = "Diagnose"; model.markSlowMoment() } label: {
                    Label("Feels slow now", systemImage: "waveform.path.ecg")
                        .frame(maxWidth: .infinity)
                }.buttonStyle(SMMacButtonStyle(.primary))
                    .help("Mark this moment, keep up to two minutes of preceding observations, and record another 30 seconds. Read-only.")
                VStack(alignment: .leading, spacing: 7) {
                    Text("Symptom").font(.custom(PerformanceTheme.palette.sansFont, size: 11)).foregroundStyle(PerformanceTheme.secondaryInk)
                    Picker("Symptom", selection: $model.selectedSymptom) {
                        ForEach(ReportedSymptom.allCases, id: \.self) { Text(symptomLabel($0)).tag($0) }
                    }.labelsHidden().frame(maxWidth: .infinity).font(.caption).disabled(model.isRecording)
                        .accessibilityValue(model.selectedSymptom.rawValue).help(model.selectedSymptom.rawValue)
                }
                Text("\(live.recentEvidenceCount) observations in memory")
                    .font(.custom(PerformanceTheme.palette.sansFont, size: 11)).foregroundStyle(PerformanceTheme.secondaryInk)
                HStack {
                    Label("Read-only sampling", systemImage: "lock.shield")
                    Spacer(minLength: 4)
                    Button { openSettings() } label: { Image(systemName: "gearshape") }
                        .buttonStyle(.plain).accessibilityLabel("Settings").help("Settings · ⌘,")
                }.font(.custom(PerformanceTheme.palette.sansFont, size: 11)).foregroundStyle(PerformanceTheme.secondaryInk)
            }.padding(.horizontal, 8)
        }
    }

    private func navigationHeading(_ title: String) -> some View {
        Text(title.uppercased()).font(.custom(PerformanceTheme.palette.sansFont, size: 10).weight(.medium)).tracking(1.2)
            .foregroundStyle(PerformanceTheme.secondaryInk).padding(.horizontal, 10).padding(.vertical, 4)
    }

    private func navigationItem(_ title: String, icon: String) -> some View {
        SMWorkspaceNavigationItem(title, systemImage: icon, isSelected: destination == title) { destination = title }
    }

    private func symptomLabel(_ symptom: ReportedSymptom) -> String {
        switch symptom {
        case .wholeMac: "Whole Mac"
        case .typing: "Typing lag"
        case .switching: "App switching"
        case .scrolling: "Scrolling stalls"
        case .beachball: "Beachballs"
        case .fans: "Loud fans"
        }
    }

    @ViewBuilder
    private var diagnosisContent: some View {
        if model.isRecording {
            RecordingView(progress: model.progress, onCancel: model.cancelRecording)
        } else if let report = model.report {
            ReportView(
                report: report,
                baseline: model.baselineReport,
                comparison: model.comparison,
                comparisonFromSavedBaseline: model.comparisonFromSavedBaseline,
                savedBaseline: model.savedBaselineReport,
                onSaveBaseline: {
                    if model.savedBaselineReport == nil {
                        Task { await model.saveKnownGoodBaseline(report) }
                    } else {
                        showingReplaceBaseline = true
                    }
                },
                onVerify: model.performRecommendedAction,
                onInspect: {
                    live.search = IncidentExplanation.analyze(report.capture).reviewSearch ?? ""
                    destination = "Processes"
                },
                onReportedOutcome: model.reportSymptomOutcome,
                onNewCheck: model.clearReport
            )
        } else if embedded {
            VStack(alignment: .leading, spacing: 18) {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .bottom, spacing: 18) { recordingControls }
                    VStack(alignment: .leading, spacing: 12) { recordingControls }
                }
                if model.savedBaselineReport != nil {
                    Button("Compare with saved baseline", action: model.startRecording)
                }
                if let error = model.errorMessage {
                    Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(PerformanceTheme.coral)
                }
                Divider()
                ShellDiagnosisButton()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(20)
            .background(PerformanceTheme.surface, in: RoundedRectangle(cornerRadius: 13))
            .overlay(RoundedRectangle(cornerRadius: 13).strokeBorder(PerformanceTheme.divider))
            .padding(.horizontal, 32).padding(.vertical, 20)
        } else {
            StartDiagnosisView(
                selectedLength: $model.selectedLength,
                savedBaseline: model.savedBaselineReport,
                errorMessage: model.errorMessage,
                onStart: model.startRecording
            )
        }
    }
    @ViewBuilder
    private var recordingControls: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Symptom").font(.caption).foregroundStyle(PerformanceTheme.secondaryInk)
            Picker("Symptom", selection: $model.selectedSymptom) {
                ForEach(ReportedSymptom.allCases, id: \.self) { Text(symptomLabel($0)).tag($0) }
            }.labelsHidden().fixedSize()
        }
        VStack(alignment: .leading, spacing: 6) {
            Text("Recording length").font(.caption).foregroundStyle(PerformanceTheme.secondaryInk)
            Picker("Recording length", selection: $model.selectedLength) {
                ForEach(DiagnosisViewModel.CaptureLength.allCases) { Text($0.rawValue).tag($0) }
            }.labelsHidden().pickerStyle(.segmented).frame(width: 150)
        }
        Button("Record slowdown") { model.markSlowMoment(duration: model.selectedLength.seconds) }
            .buttonStyle(SMMacButtonStyle(.primary))
    }

}

private struct ShellDiagnosisButton: View {
    @State private var showingShellDiagnosis = false

    var body: some View {
        Button { showingShellDiagnosis = true } label: {
            Label("Diagnose terminal startup…", systemImage: "terminal").accessibilityLabel("Diagnose terminal startup…")
        }
        .help("Review a separate zsh experiment. Your startup scripts run only with explicit consent.")
        .sheet(isPresented: $showingShellDiagnosis) { ShellDiagnosisView() }
    }
}

private struct StartDiagnosisView: View {
    @Binding var selectedLength: DiagnosisViewModel.CaptureLength
    let savedBaseline: DiagnosticReport?
    let errorMessage: String?
    let onStart: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            HStack(alignment: .center, spacing: 28) {
                VStack(alignment: .leading, spacing: 13) {
                    Text("A CLEARER PICTURE").font(.custom(PerformanceTheme.palette.sansFont, size: 10).weight(.medium))
                        .tracking(1.4).foregroundStyle(PerformanceTheme.mintInk)
                    Text("What is slowing\nyour Mac?")
                        .font(.custom(PerformanceTheme.palette.displayFont, size: 32).weight(.semibold))
                        .tracking(-0.7).fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                    Text("Record while it happens. We’ll connect process, memory and system evidence in one review.")
                        .font(.custom(PerformanceTheme.palette.sansFont, size: 13))
                        .foregroundStyle(PerformanceTheme.secondaryInk).lineSpacing(4)
                        .fixedSize(horizontal: false, vertical: true)
                }.frame(maxWidth: .infinity, alignment: .leading)
                DaddyArtwork(topic: 0).frame(width: 160, height: 160)
            }
            Rectangle().fill(PerformanceTheme.divider).frame(height: 1)
            VStack(alignment: .leading, spacing: 18) {
                SMSettingsRow("Recording length", subtitle: "Choose a short check or a longer window for sustained problems.") {
                    Picker("Recording length", selection: $selectedLength) {
                        ForEach(DiagnosisViewModel.CaptureLength.allCases) { length in
                            Text(length.rawValue).tag(length)
                        }
                    }.pickerStyle(.segmented).frame(width: 220)
                }
                Button("Start \(selectedLength.rawValue) check", action: onStart)
                    .accessibilityLabel("Start \(selectedLength.rawValue) check")
                    .buttonStyle(SMMacButtonStyle(.primary))
                Label("Local and read-only. Nothing changes during a recording.", systemImage: "lock.shield")
                    .font(.custom(PerformanceTheme.palette.sansFont, size: 12))
                    .foregroundStyle(PerformanceTheme.secondaryInk)
            }

            if let savedBaseline {
                Text("This check will compare with your saved baseline from \(savedBaseline.capture.startedAt.formatted(date: .abbreviated, time: .shortened)). Use a similar workload for a meaningful comparison.")
                    .font(.callout).foregroundStyle(PerformanceTheme.secondaryInk)
                    .frame(maxWidth: 590, alignment: .leading)
            }

            ShellDiagnosisButton()

            if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout.weight(.medium))
                    .foregroundStyle(.orange)
                    .padding(.top, 4)
            }

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 24) { capabilities }
                VStack(alignment: .leading, spacing: 10) { capabilities }
            }
            .padding(.top, 8)
        }
        .padding(30).frame(maxWidth: 850, alignment: .leading).frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var capabilities: some View {
        CapabilityLabel(icon: "cpu", text: "CPU and processes")
        CapabilityLabel(icon: "memorychip", text: "Memory and swap")
        CapabilityLabel(icon: "thermometer.medium", text: "Thermal state")
        CapabilityLabel(icon: "internaldrive", text: "Disk headroom")
    }
}

private struct CapabilityLabel: View {
    let icon: String
    let text: String

    var body: some View {
        VStack(spacing: 7) {
            Image(systemName: icon)
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(PerformanceTheme.action)
            Text(text)
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
        }
    }
}

private struct RecordingView: View {
    let progress: Double
    let onCancel: () -> Void

    var body: some View {
        VStack(spacing: 24) {
            Spacer()
            ZStack {
                Circle()
                    .stroke(PerformanceTheme.coral.opacity(0.15), lineWidth: 12)
                Circle()
                    .trim(from: 0, to: max(0.02, progress))
                    .stroke(PerformanceTheme.coral, style: StrokeStyle(lineWidth: 12, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Text(progress.formatted(.percent.precision(.fractionLength(0))))
                    .font(.title.bold())
                    .foregroundStyle(PerformanceTheme.ink)
            }
            .frame(width: 150, height: 150)
            .accessibilityLabel("Recording progress")
            .accessibilityValue(progress.formatted(.percent.precision(.fractionLength(0))))

            SMSectionHeader("Watching what happens", alignment: .center, size: 28).accessibilityLabel("Watching what happens")
                .foregroundStyle(PerformanceTheme.ink)
            Text("Sampling CPU, processes, memory, swap, disk headroom and thermal state. No changes are being made.")
                .font(.body)
                .foregroundStyle(PerformanceTheme.secondaryInk)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 560)

            Button("cancel recording", action: onCancel).accessibilityLabel("Cancel recording")
                .buttonStyle(.bordered)
            Spacer()
        }
        .padding(48)
    }
}

private struct ReportView: View {
    let report: DiagnosticReport
    let baseline: DiagnosticReport?
    let comparison: DiagnosticComparison?
    let comparisonFromSavedBaseline: Bool
    let savedBaseline: DiagnosticReport?
    let onSaveBaseline: () -> Void
    let onVerify: () -> Void
    var onInspect: () -> Void = {}
    var onReportedOutcome: (ReportedOutcome) -> Void = { _ in }
    let onNewCheck: () -> Void

    private var finding: DiagnosticFinding { report.finding }
    private var explanation: IncidentExplanation { .analyze(report.capture) }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                if report.capture.isFixture {
                    Label("Preview evidence — no live machine data", systemImage: "sparkles")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(PerformanceTheme.action)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                verdict
                if let marker = report.capture.marker {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Slow moment marked at \(marker.date.formatted(date: .omitted, time: .standard))").font(.headline)
                        Text("You reported: \(marker.symptom). \(report.capture.samples.filter { $0.timestamp <= marker.date }.count) preceding observations retained; earlier gaps cannot be reconstructed.").font(.callout)
                        if let app = marker.foreground {
                            Text("Last external app observed: \(app.name), at \(app.observedAt.formatted(date: .omitted, time: .standard)). This is context, not proof of the cause.").font(.caption)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }

                Text("Recorded \(report.capture.startedAt.formatted(date: .abbreviated, time: .standard)) – \(report.capture.endedAt.formatted(date: .omitted, time: .standard)) · \(durationLabel) · saved capture")
                    .font(.callout).foregroundStyle(PerformanceTheme.secondaryInk)
                    .frame(maxWidth: .infinity, alignment: .leading)

                if let baseline, let comparison {
                    comparisonBand(baseline: baseline, comparison: comparison)
                }

                if report.capture.samples.contains(where: { $0.responsiveness != nil }) {
                    ResponsivenessReportView(capture: report.capture)
                }

                TriageBand(label: "WHY", subtitle: "Root-cause analysis") {
                    VStack(alignment: .leading, spacing: 16) {
                        Text(explanation.window).font(.caption).foregroundStyle(PerformanceTheme.secondaryInk)
                        Text(explanation.candidate).font(.body)
                        Text(explanation.unknown).font(.callout).foregroundStyle(PerformanceTheme.secondaryInk)
                        DisclosureGroup("All measured domains and workload contributors") {
                        Text("Assessment across \(report.rootCauseAnalysis.assessments.count) evidence domains")
                            .font(.title2.bold())
                            .foregroundStyle(PerformanceTheme.ink)
                        Text(report.rootCauseAnalysis.coverage)
                            .font(.callout)
                            .foregroundStyle(PerformanceTheme.secondaryInk)
                        ForEach(report.rootCauseAnalysis.assessments) { assessment in
                            VStack(alignment: .leading, spacing: 6) {
                                ViewThatFits(in: .horizontal) {
                                    HStack { Text(assessment.title).font(.headline).accessibilityAddTraits(.isHeader); Spacer(); assessmentStatus(assessment) }
                                    VStack(alignment: .leading, spacing: 4) { Text(assessment.title).font(.headline).accessibilityAddTraits(.isHeader); assessmentStatus(assessment) }
                                }
                                Text(assessment.evidence).font(.callout).foregroundStyle(PerformanceTheme.secondaryInk)
                                DisclosureGroup("\(assessment.title) · evidence limits") {
                                    Text(assessment.limitation).font(.callout).padding(.top, 4)
                                }.font(.caption).foregroundStyle(PerformanceTheme.secondaryInk)
                            }.frame(maxWidth: .infinity, alignment: .leading)
                            Divider()
                        }
                        SMDisplay("Measured workload contributors", size: 17).accessibilityLabel("Measured workload contributors").accessibilityAddTraits(.isHeader)
                        if report.rootCauseAnalysis.contributors.isEmpty {
                            Text("No positive readable process CPU rows were captured. This does not prove that every process was idle.")
                                .font(.callout).foregroundStyle(PerformanceTheme.secondaryInk)
                        } else {
                            ForEach(report.rootCauseAnalysis.contributors, id: \.self) { contributor in
                                Text(contributor).font(.callout).foregroundStyle(PerformanceTheme.secondaryInk)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                        Text(report.rootCauseAnalysis.limitations).font(.caption).foregroundStyle(PerformanceTheme.secondaryInk)
                        }
                    }
                }

                TriageBand(label: "NEXT", subtitle: "What you can safely do") {
                    VStack(alignment: .leading, spacing: 14) {
                        Text("Next check to narrow the cause")
                            .font(.title2.bold())
                            .foregroundStyle(PerformanceTheme.ink)
                        Text(explanation.nextCheck)
                            .font(.body)
                            .foregroundStyle(PerformanceTheme.secondaryInk)
                        HStack(spacing: 12) {
                            Button("record follow-up", action: onVerify)
                                .accessibilityLabel("Record follow-up")
                                .buttonStyle(SMMacButtonStyle(.primary))
                            if explanation.reviewSearch != nil {
                                Button("review workload", action: onInspect)
                            }
                            Button("new check", action: onNewCheck).accessibilityLabel("New check")
                                .buttonStyle(.bordered)
                                .controlSize(.large)
                        }
                        Button(baselineButtonTitle.lowercased(), action: onSaveBaseline)
                            .accessibilityLabel(baselineButtonTitle)
                            .disabled(report.capture.isFixture || isSavedBaseline)
                        Text("Save only a run you consider representative of good performance. New checks can compare with it; the capture stays on this Mac until you delete it.")
                            .font(.caption).foregroundStyle(PerformanceTheme.secondaryInk)
                        DisclosureGroup("Evidence limits and method") {
                            Text(methodNote)
                                .font(.callout)
                                .foregroundStyle(PerformanceTheme.secondaryInk)
                                .padding(.top, 6)
                        }
                        .font(.caption.weight(.medium))
                    }
                }
                TriageBand(label: "NOW", subtitle: "During this recording") {
                    VStack(alignment: .leading, spacing: 13) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(finding.nowTitle)
                                .font(.title2.bold())
                                .foregroundStyle(PerformanceTheme.ink)
                            Spacer()
                            Text(durationLabel)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.secondary)
                        }
                        Sparkline(values: report.cpuSeries)
                            .frame(height: 82)
                        Text(finding.nowDetail)
                            .font(.callout)
                            .foregroundStyle(PerformanceTheme.secondaryInk)
                    }
                }

            }
            .padding(30)
            .frame(maxWidth: 1_080)
            .frame(maxWidth: .infinity)
        }
    }

    private var verdict: some View {
        HStack(alignment: .top, spacing: 18) {
            Circle()
                .fill(PerformanceTheme.coral)
                .frame(width: 28, height: 28)
                .padding(.top, 8)
            VStack(alignment: .leading, spacing: 7) {
                Text(explanation.observed)
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(PerformanceTheme.ink)
                    .accessibilityAddTraits(.isHeader)
                Text("\(explanation.window). This report connects observed activity to the incident; it does not establish causation.")
                    .font(.body)
                    .foregroundStyle(PerformanceTheme.secondaryInk)
                Label("Measured signals · root cause not confirmed", systemImage: "info.circle")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(PerformanceTheme.secondaryInk)
            }
            Spacer()
        }
        .padding(24)
        .background(PerformanceTheme.coralWash)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .accessibilityElement(children: .contain)
    }

    private func assessmentStatus(_ assessment: CauseAssessment) -> some View {
        SMStatusPill(assessment.status.rawValue, tone: assessment.status == .observed ? .warning : .neutral)
    }

    private func comparisonBand(baseline: DiagnosticReport, comparison: DiagnosticComparison) -> some View {
        TriageBand(label: "RESULT", subtitle: comparisonFromSavedBaseline ? "Against your saved baseline" : "Resources, app response and your reported symptom") {
            VStack(alignment: .leading, spacing: 12) {
                Label(comparison.title, systemImage: comparisonIcon)
                    .font(.title2.bold())
                    .foregroundStyle(comparisonColor)
                    .accessibilityAddTraits(.isHeader)
                Text(comparison.detail)
                    .font(.body)
                    .foregroundStyle(PerformanceTheme.secondaryInk)
                if let followUp = report.capture.followUp {
                    Divider()
                    Text("Task: \(followUp.task)").font(.headline)
                    Text("Declared change: \(followUp.change.rawValue)\(followUp.changeDetail.isEmpty ? "" : " · " + followUp.changeDetail). PerformanceDaddy did not perform or verify this change.")
                        .font(.callout).foregroundStyle(PerformanceTheme.secondaryInk)
                    Picker("How did the same action feel?", selection: Binding(get: { followUp.outcome }, set: { onReportedOutcome($0) })) {
                        ForEach(ReportedOutcome.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    Text("Your reported symptom: \(followUp.outcome.rawValue). This is separate from the measured resource and app-service results.")
                        .font(.caption).foregroundStyle(PerformanceTheme.secondaryInk)
                    let response = followUp.compareResponsiveness(report.capture)
                    Text(response.title).font(.headline)
                    Text(response.detail).font(.callout).foregroundStyle(PerformanceTheme.secondaryInk)
                }
                Text(comparisonFromSavedBaseline
                     ? "Compared with your saved \(durationLabel(for: baseline)) capture from \(baseline.capture.startedAt.formatted(date: .abbreviated, time: .shortened)). Different workloads can make this inconclusive."
                     : "Compared with the \(durationLabel(for: baseline)) baseline. Correlation does not prove that the action alone caused the change.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var isSavedBaseline: Bool {
        savedBaseline?.capture.startedAt == report.capture.startedAt &&
            savedBaseline?.capture.endedAt == report.capture.endedAt
    }

    private var baselineButtonTitle: String {
        if isSavedBaseline { return "Saved as known-good baseline" }
        return savedBaseline == nil ? "Save as known-good baseline" : "Replace known-good baseline"
    }

    private var comparisonIcon: String {
        switch comparison?.outcome {
        case .improved: "arrow.down.right.circle.fill"
        case .worsened: "arrow.up.right.circle.fill"
        case .unchanged: "equal.circle.fill"
        default: "questionmark.circle.fill"
        }
    }

    private var comparisonColor: Color {
        switch comparison?.outcome {
        case .improved: PerformanceTheme.mintInk
        case .worsened: PerformanceTheme.coral
        default: PerformanceTheme.action
        }
    }

    private var methodNote: String {
        let unavailable = finding.evidence.filter { !$0.isAvailable }.map(\.label)
        let sampler = report.capture.samples.compactMap(\.samplerCPUCores).max()
        var notes = [
            "\(report.capture.samples.count) local samples over \(durationLabel.lowercased()).",
            "PerformanceDaddy reads system counters and does not change processes, files or settings."
        ]
        if let sampler {
            notes.append("Peak observed sampler load was \(sampler.formatted(.number.precision(.fractionLength(2)))) CPU cores.")
        }
        if !unavailable.isEmpty {
            notes.append("Unavailable in this check: \(unavailable.joined(separator: ", ")).")
        }
        notes.append("A repeated pattern raises confidence; a single comparison shows correlation, not proof of causation.")
        return notes.joined(separator: " ")
    }

    private var durationLabel: String {
        let seconds = Int(report.capture.duration.rounded())
        return seconds >= 60 ? "\(seconds / 60) min capture" : "\(seconds) sec capture"
    }

    private func durationLabel(for report: DiagnosticReport) -> String {
        let seconds = Int(report.capture.duration.rounded())
        return seconds >= 60 ? "\(seconds / 60)-minute" : "\(seconds)-second"
    }
}

private struct TriageBand<Content: View>: View {
    let label: String
    let subtitle: String
    @ViewBuilder let content: Content

    var body: some View {
        SMCard(padding: 20) {
            VStack(alignment: .leading, spacing: 18) {
                bandHeading
                Divider().overlay(PerformanceTheme.divider)
                content.frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var bandHeading: some View {
            VStack(alignment: .leading, spacing: 7) {
                SMDisplay(label, size: 17).accessibilityLabel(label)
                    .foregroundStyle(PerformanceTheme.secondaryInk)
                    .accessibilityAddTraits(.isHeader)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
    }
}

private struct Sparkline: View {
    let values: [Double]

    var body: some View {
        GeometryReader { geometry in
            let maximum = max(values.max() ?? 1, 1)
            let points = values.enumerated().map { index, value in
                CGPoint(
                    x: values.count <= 1 ? 0 : geometry.size.width * CGFloat(index) / CGFloat(values.count - 1),
                    y: geometry.size.height * (1 - CGFloat(value / maximum) * 0.88)
                )
            }
            ZStack {
                Path { path in
                    guard let first = points.first else { return }
                    path.move(to: CGPoint(x: first.x, y: geometry.size.height))
                    path.addLine(to: first)
                    for point in points.dropFirst() { path.addLine(to: point) }
                    if let last = points.last {
                        path.addLine(to: CGPoint(x: last.x, y: geometry.size.height))
                    }
                    path.closeSubpath()
                }
                .fill(PerformanceTheme.coral.opacity(0.12))

                Path { path in
                    guard let first = points.first else { return }
                    path.move(to: first)
                    for point in points.dropFirst() { path.addLine(to: point) }
                }
                .stroke(PerformanceTheme.coral, style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("CPU use over the recording")
        .accessibilityValue("Peak \((values.max() ?? 0).formatted(.number.precision(.fractionLength(1)))) cores")
    }
}

private struct EvidenceStrip: View {
    let items: [EvidenceItem]

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) { chips }
            VStack(alignment: .leading, spacing: 8) { chips }
        }
    }

    @ViewBuilder
    private var chips: some View {
        ForEach(items) { item in
            HStack(spacing: 7) {
                Image(systemName: item.isAvailable ? (item.isHealthy ? "checkmark.circle.fill" : "exclamationmark.circle.fill") : "questionmark.circle")
                    .foregroundStyle(item.isAvailable ? (item.isHealthy ? PerformanceTheme.mintInk : PerformanceTheme.coral) : .secondary)
                    .accessibilityHidden(true)
                Text("\(item.label) \(item.value)")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(PerformanceTheme.ink)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 8)
            .background(item.isAvailable ? (item.isHealthy ? PerformanceTheme.mint : PerformanceTheme.coralWash) : Color.secondary.opacity(0.1))
            .clipShape(Capsule())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(item.label), \(item.value), \(evidenceStatus(item))")
        }
    }

    private func evidenceStatus(_ item: EvidenceItem) -> String {
        guard item.isAvailable else { return "unavailable" }
        return item.isHealthy ? "healthy" : "needs attention"
    }
}
