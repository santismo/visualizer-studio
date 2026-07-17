import AppKit
import Darwin
import SwiftUI
import TelemetryBridge

@main
struct VisualizerStudioApp: App {
    @StateObject private var session = StudioSession()

    init() {
        if let iconURL = Bundle.main.url(forResource: "VisualizerStudio", withExtension: "icns"),
           let icon = NSImage(contentsOf: iconURL) {
            NSApplication.shared.applicationIconImage = icon
        }
    }

    var body: some Scene {
        WindowGroup {
            StudioRootView()
                .environmentObject(session)
                .frame(minWidth: 1060, minHeight: 690)
        }
        .defaultSize(width: 1380, height: 860)
        .windowResizability(.contentMinSize)
    }
}

enum SourceType: String, CaseIterable, Identifiable {
    case audio = "Audio"
    case midi = "MIDI"

    var id: String { rawValue }
    var icon: String { self == .audio ? "waveform" : "pianokeys" }
}

enum VisualKind: String, CaseIterable, Identifiable {
    case waveform = "Waveform"
    case spectrum = "Spectrum"
    case vectorscope = "Vectorscope"
    case radialSpectrum = "Radial Spectrum"
    case signalRibbon = "Signal Ribbon"
    case pulseRings = "Pulse Rings"
    case contourField = "Contour Field"
    case spectralWaterfall = "Spectral Waterfall"
    case phasePetals = "Phase Petals"
    case loudnessMountains = "Loudness Mountains"
    case beatRadar = "Beat Radar"
    case pianoRoll = "Piano Roll"
    case noteGarden = "Note Garden"
    case chordOrbit = "Chord Orbit"
    case stepGrid = "Step Grid"
    case midiTrails = "MIDI Trails"
    case velocityTowers = "Velocity Towers"
    case arpeggioLattice = "Arpeggio Lattice"
    case keyboardHeatmap = "Keyboard Heatmap"
    case controlCurves = "Control Curves"
    case mesh = "Mesh"
    case tunnel = "Audio Tunnel"
    case particles = "Particles"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .waveform: "waveform.path"
        case .spectrum: "chart.bar.xaxis"
        case .vectorscope: "circle.hexagongrid"
        case .radialSpectrum: "rays"
        case .signalRibbon: "water.waves"
        case .pulseRings: "dot.radiowaves.left.and.right"
        case .contourField: "lines.measurement.horizontal"
        case .spectralWaterfall: "water.waves.and.arrow.up"
        case .phasePetals: "camera.macro"
        case .loudnessMountains: "mountain.2"
        case .beatRadar: "dot.radiowaves.forward"
        case .pianoRoll: "music.note.list"
        case .noteGarden: "leaf"
        case .chordOrbit: "circle.dotted"
        case .stepGrid: "square.grid.3x3"
        case .midiTrails: "scribble.variable"
        case .velocityTowers: "chart.bar.doc.horizontal"
        case .arpeggioLattice: "number.square"
        case .keyboardHeatmap: "pianokeys"
        case .controlCurves: "chart.xyaxis.line"
        case .mesh: "triangle"
        case .tunnel: "circle.grid.cross"
        case .particles: "sparkles"
        }
    }

    var family: VisualFamily {
        switch self {
        case .waveform, .spectrum, .vectorscope, .radialSpectrum, .signalRibbon, .pulseRings, .contourField, .spectralWaterfall, .phasePetals, .loudnessMountains, .beatRadar:
            .audio
        case .pianoRoll, .noteGarden, .chordOrbit, .stepGrid, .midiTrails, .velocityTowers, .arpeggioLattice, .keyboardHeatmap, .controlCurves:
            .midi
        case .mesh, .tunnel, .particles:
            .hybrid
        }
    }

    static func appropriate(for sourceType: SourceType) -> [VisualKind] {
        allCases.filter { $0.family == .hybrid || ($0.family == .audio && sourceType == .audio) || ($0.family == .midi && sourceType == .midi) }
    }
}

enum VisualFamily: String {
    case audio = "Audio"
    case midi = "MIDI"
    case hybrid = "Hybrid"
}

struct SignalSource: Identifiable, Equatable {
    let id: UUID
    var name: String
    var type: SourceType
    var hue: Double
    var activity: Double
    var isLiveTap: Bool = false
    var hostName: String?
    var usesHostName: Bool = true
}

struct VisualTile: Identifiable, Equatable {
    let id: UUID
    var title: String
    var sourceID: UUID
    var kind: VisualKind
    var hue: Double
    var x: Double
    var y: Double
    var width: Double
    var height: Double
    var style: VisualStyle = .default
    var isLocked: Bool = false
}

enum StageLayoutMode: String, CaseIterable, Identifiable {
    case dashboard = "Tiles"
    case composition = "Layers"

    var id: String { rawValue }
    var icon: String { self == .dashboard ? "square.grid.2x2" : "square.3.layers.3d" }
}

enum CanvasPreset: String, CaseIterable, Identifiable {
    case desktop = "Desktop"
    case widescreen = "Widescreen"
    case square = "Square"
    case phonePortrait = "Phone Portrait"
    case phoneLandscape = "Phone Landscape"
    case tabletPortrait = "Tablet Portrait"

    var id: String { rawValue }

    var aspectRatio: CGFloat {
        switch self {
        case .desktop: 16.0 / 10.0
        case .widescreen: 16.0 / 9.0
        case .square: 1.0
        case .phonePortrait: 9.0 / 19.5
        case .phoneLandscape: 19.5 / 9.0
        case .tabletPortrait: 3.0 / 4.0
        }
    }
}

enum StageBackgroundMode: String, CaseIterable, Identifiable {
    case black = "Black"
    case gradient = "Gradient"
    case image = "Picture"

    var id: String { rawValue }
}

struct VisualStyle: Equatable {
    var intensity: Double
    var speed: Double
    var detail: Double
    var glow: Double
    var opacity: Double
    var isMirrored: Bool

    static let `default` = VisualStyle(
        intensity: 0.72, speed: 0.52, detail: 0.64,
        glow: 0.56, opacity: 1.0, isMirrored: false
    )
}

struct Stage: Identifiable, Equatable {
    let id: UUID
    var name: String
    var backgroundHue: Double
    var backgroundMode: StageBackgroundMode = .black
    var backgroundImagePath: String?
    var canvas: CanvasPreset = .desktop
    var layout: StageLayoutMode = .dashboard
    var showsLabels: Bool = true
    var followsLiveSources: Bool = false
    var tiles: [VisualTile]
}

private struct TileGeometry {
    let x: Double
    let y: Double
    let width: Double
    let height: Double
}

private struct TileDragSession {
    let geometry: TileGeometry
    let pointerOffsetX: CGFloat
    let pointerOffsetY: CGFloat
}

private struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed == 0 ? 0x9E3779B97F4A7C15 : seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58476D1CE4E5B9
        value = (value ^ (value >> 27)) &* 0x94D049BB133111EB
        return value ^ (value >> 31)
    }
}

private struct LogicTapSnapshot {
    let instanceID: UInt64
    let peak: Float
    let rms: Float
    let channels: UInt32
    let signalType: UInt32
    let label: String
}

private final class LogicTapTelemetryReader {
    private static let legacyPageLength = 16 + 64 * 40
    private static let currentPageLength = 16 + 64 * 136
    private static let magic: UInt32 = 0x565A5450
    private static let version: UInt32 = 2
    private static let legacyVersion: UInt32 = 1
    private static let labelCapacity = 96

    private var descriptor: Int32 = -1
    private var memory: UnsafeMutableRawPointer?
    private var mappedLength = 0
    private(set) var statusMessage = "Looking for Visualizer taps in Logic…"

    deinit {
        if let memory { munmap(memory, mappedLength) }
        if descriptor >= 0 { close(descriptor) }
    }

    func snapshots() -> [LogicTapSnapshot] {
        guard connect(), let memory else { return [] }
        let bridgeVersion = memory.load(fromByteOffset: 4, as: UInt32.self)
        guard memory.load(fromByteOffset: 0, as: UInt32.self) == Self.magic,
              bridgeVersion == Self.version || bridgeVersion == Self.legacyVersion else {
            statusMessage = "Tap bridge needs a Logic reload"
            disconnect()
            return []
        }
        let slotLength = bridgeVersion == Self.version ? 136 : 40
        guard mappedLength >= 16 + 64 * slotLength else {
            statusMessage = "Tap bridge is incomplete — reload Logic"
            disconnect()
            return []
        }

        var results: [LogicTapSnapshot] = []
        for slot in 0..<64 {
            let offset = 16 + slot * slotLength
            let sequenceBefore = memory.load(fromByteOffset: offset, as: UInt32.self)
            guard sequenceBefore.isMultiple(of: 2), sequenceBefore != 0 else { continue }
            let active = memory.load(fromByteOffset: offset + 4, as: UInt32.self)
            let instanceID = memory.load(fromByteOffset: offset + 8, as: UInt64.self)
            let peak = memory.load(fromByteOffset: offset + 16, as: Float.self)
            let rms = memory.load(fromByteOffset: offset + 20, as: Float.self)
            let channels = memory.load(fromByteOffset: offset + 24, as: UInt32.self)
            let signalType = memory.load(fromByteOffset: offset + 28, as: UInt32.self)
            let label: String
            if bridgeVersion == Self.version {
                let labelAddress = memory.advanced(by: offset + 40).assumingMemoryBound(to: UInt8.self)
                let labelBytes = UnsafeBufferPointer(start: labelAddress, count: Self.labelCapacity)
                label = String(decoding: labelBytes.prefix { $0 != 0 }, as: UTF8.self)
            } else {
                label = signalType == 2 ? "MIDI Tap" : "Audio Tap"
            }
            let sequenceAfter = memory.load(fromByteOffset: offset, as: UInt32.self)
            guard sequenceBefore == sequenceAfter, active == 1, instanceID != 0 else { continue }
            results.append(LogicTapSnapshot(instanceID: instanceID, peak: peak, rms: rms, channels: channels, signalType: signalType, label: label))
        }
        if bridgeVersion == Self.legacyVersion {
            statusMessage = results.isEmpty
                ? "Old Logic tap session — save, quit, then reopen Logic"
                : "Legacy bridge — \(results.count) live tap\(results.count == 1 ? "" : "s")"
        } else {
            statusMessage = results.isEmpty
                ? "Connected — waiting for open taps"
                : "Connected — \(results.count) live tap\(results.count == 1 ? "" : "s")"
        }
        return results
    }

    func reconnect() {
        disconnect()
        statusMessage = "Reconnecting to Logic…"
    }

    private func connect() -> Bool {
        if memory != nil { return true }
        let fd = visualizer_shm_open_readonly()
        guard fd >= 0 else {
            statusMessage = "Waiting for a Visualizer tap in Logic"
            return false
        }
        var fileStatus = stat()
        guard fstat(fd, &fileStatus) == 0, fileStatus.st_size >= off_t(Self.legacyPageLength) else {
            close(fd)
            statusMessage = "Tap bridge is outdated — reload Logic"
            return false
        }
        let length = Int(fileStatus.st_size)
        let mapped = mmap(nil, length, PROT_READ, MAP_SHARED, fd, 0)
        guard mapped != MAP_FAILED else {
            close(fd)
            statusMessage = "Couldn’t open the Logic tap bridge"
            return false
        }
        descriptor = fd
        memory = mapped
        mappedLength = length
        return true
    }

    private func disconnect() {
        if let memory {
            munmap(memory, mappedLength)
            self.memory = nil
            mappedLength = 0
        }
        if descriptor >= 0 {
            close(descriptor)
            descriptor = -1
        }
    }
}

private enum SignalRole {
    case rhythm
    case lowEnd
    case voice
    case melody
    case texture
}

private enum SmartMood: CaseIterable {
    case nocturne
    case kinetic
    case lucid
    case organic
    case minimal
}

private enum SmartComposition: CaseIterable {
    case immersive
    case constellation
    case cinematicSplit
    case diagonalFlow
    case horizon
    case portal
    case leftFocus
    case verticalStory
    case kineticGrid

    var placements: [(Double, Double, Double, Double)] {
        switch self {
        case .immersive:
            [
                (0.50, 0.50, 0.94, 0.88), (0.72, 0.47, 0.48, 0.54),
                (0.29, 0.64, 0.48, 0.42), (0.54, 0.30, 0.62, 0.36),
                (0.74, 0.74, 0.38, 0.30), (0.25, 0.24, 0.42, 0.30)
            ]
        case .constellation:
            [
                (0.50, 0.50, 0.62, 0.66), (0.20, 0.28, 0.28, 0.28),
                (0.80, 0.30, 0.30, 0.30), (0.23, 0.74, 0.32, 0.28),
                (0.77, 0.74, 0.32, 0.28), (0.50, 0.15, 0.28, 0.20)
            ]
        case .cinematicSplit:
            [
                (0.50, 0.50, 0.96, 0.92), (0.28, 0.48, 0.50, 0.76),
                (0.73, 0.32, 0.42, 0.38), (0.73, 0.72, 0.42, 0.32),
                (0.53, 0.16, 0.34, 0.20), (0.52, 0.86, 0.44, 0.16)
            ]
        case .diagonalFlow:
            [
                (0.50, 0.50, 0.96, 0.90), (0.21, 0.76, 0.38, 0.34),
                (0.39, 0.57, 0.42, 0.36), (0.61, 0.39, 0.42, 0.34),
                (0.81, 0.21, 0.36, 0.30), (0.82, 0.74, 0.26, 0.26)
            ]
        case .horizon:
            [
                (0.50, 0.50, 0.96, 0.90), (0.50, 0.27, 0.86, 0.38),
                (0.18, 0.72, 0.30, 0.34), (0.50, 0.72, 0.30, 0.34),
                (0.82, 0.72, 0.30, 0.34), (0.50, 0.88, 0.84, 0.12)
            ]
        case .portal:
            [
                (0.50, 0.50, 0.96, 0.90), (0.50, 0.50, 0.48, 0.70),
                (0.20, 0.50, 0.28, 0.50), (0.80, 0.50, 0.28, 0.50),
                (0.50, 0.17, 0.46, 0.20), (0.50, 0.83, 0.46, 0.20)
            ]
        case .leftFocus:
            [
                (0.50, 0.50, 0.96, 0.90), (0.31, 0.50, 0.54, 0.74),
                (0.74, 0.23, 0.36, 0.30), (0.74, 0.51, 0.36, 0.24),
                (0.74, 0.78, 0.36, 0.26), (0.30, 0.16, 0.46, 0.16)
            ]
        case .verticalStory:
            [
                (0.50, 0.50, 0.94, 0.92), (0.50, 0.50, 0.46, 0.78),
                (0.20, 0.22, 0.28, 0.30), (0.80, 0.22, 0.28, 0.30),
                (0.20, 0.78, 0.28, 0.30), (0.80, 0.78, 0.28, 0.30)
            ]
        case .kineticGrid:
            [
                (0.50, 0.50, 0.96, 0.90), (0.27, 0.31, 0.44, 0.40),
                (0.73, 0.31, 0.44, 0.40), (0.27, 0.72, 0.44, 0.34),
                (0.73, 0.72, 0.44, 0.34), (0.50, 0.50, 0.28, 0.24)
            ]
        }
    }

    var backgroundOpacity: Double {
        switch self {
        case .constellation, .portal, .verticalStory: 0.36
        case .cinematicSplit, .horizon: 0.48
        default: 0.54
        }
    }
}

@MainActor
final class StudioSession: ObservableObject {
    @Published var sources: [SignalSource]
    @Published var stages: [Stage]
    @Published var selectedStageID: UUID
    @Published var selectedTileID: UUID?
    @Published var selectedSourceID: UUID?
    @Published var isTapPickerPresented = false
    @Published private(set) var liveConnectionStatus = "Looking for Visualizer taps in Logic…"
    @Published private(set) var seed: UInt64 = 302_624
    private let logicTapReader = LogicTapTelemetryReader()
    private var logicTapSourceIDs: [UInt64: UUID] = [:]
    private var logicTapTimer: Timer?

    init() {
        sources = []
        let stage = Stage(
            id: UUID(),
            name: "Logic Project",
            backgroundHue: 0.62,
            backgroundMode: .black,
            canvas: .desktop,
            layout: .dashboard,
            showsLabels: true,
            followsLiveSources: true,
            tiles: []
        )
        stages = [stage]
        selectedStageID = stage.id
        selectedSourceID = nil
        logicTapTimer = Timer.scheduledTimer(withTimeInterval: 0.10, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshLogicTapSources()
            }
        }
    }

    private static let demoSources = [
            SignalSource(id: UUID(), name: "Kick", type: .audio, hue: 0.02, activity: 0.96),
            SignalSource(id: UUID(), name: "Bass", type: .audio, hue: 0.55, activity: 0.70),
            SignalSource(id: UUID(), name: "Vocal", type: .audio, hue: 0.91, activity: 0.62),
            SignalSource(id: UUID(), name: "Keys", type: .midi, hue: 0.33, activity: 0.76),
            SignalSource(id: UUID(), name: "Drums MIDI", type: .midi, hue: 0.12, activity: 0.90)
    ]

    var selectedStageIndex: Int {
        stages.firstIndex(where: { $0.id == selectedStageID }) ?? 0
    }

    var selectedStage: Stage { stages[selectedStageIndex] }

    var selectedTile: VisualTile? {
        guard let selectedTileID else { return nil }
        return selectedStage.tiles.first(where: { $0.id == selectedTileID })
    }

    var selectedSource: SignalSource? {
        guard let selectedSourceID else { return nil }
        return sources.first(where: { $0.id == selectedSourceID })
    }

    var stageBinding: Binding<Stage> {
        Binding(
            get: { self.stages[self.selectedStageIndex] },
            set: { self.stages[self.selectedStageIndex] = $0 }
        )
    }

    func source(for id: UUID) -> SignalSource? {
        sources.first(where: { $0.id == id })
    }

    private func refreshLogicTapSources() {
        let snapshots = logicTapReader.snapshots()
        liveConnectionStatus = logicTapReader.statusMessage
        for snapshot in snapshots {
            let sourceID: UUID
            let sourceType: SourceType = snapshot.signalType == 2 ? .midi : .audio
            let fallbackName = sourceType == .midi ? "MIDI Tap" : "Audio Tap"
            let hostName = snapshot.label.trimmingCharacters(in: .whitespacesAndNewlines)
            let displayName = hostName.isEmpty ? fallbackName : hostName
            if let existing = logicTapSourceIDs[snapshot.instanceID], sources.contains(where: { $0.id == existing }) {
                sourceID = existing
            } else {
                sourceID = UUID()
                logicTapSourceIDs[snapshot.instanceID] = sourceID
                let hue = Double(snapshot.instanceID % 360) / 360.0
                sources.append(SignalSource(
                    id: sourceID,
                    name: displayName,
                    type: sourceType,
                    hue: hue,
                    activity: 0,
                    isLiveTap: true,
                    hostName: displayName
                ))
                selectedSourceID = sourceID
                refreshAutoLiveStages()
            }
            if let index = sources.firstIndex(where: { $0.id == sourceID }) {
                let previousName = sources[index].name
                sources[index].hostName = displayName
                sources[index].type = sourceType
                if sources[index].usesHostName {
                    sources[index].name = displayName
                    syncVisualTitles(for: sourceID, from: previousName, to: displayName)
                }
                sources[index].activity = min(1, max(Double(snapshot.peak) * 0.78, Double(snapshot.rms) * 4.6))
            }
        }
    }

    func reconnectToLogic() {
        logicTapReader.reconnect()
        refreshLogicTapSources()
    }

    var liveTapSources: [SignalSource] {
        sources.filter(\.isLiveTap)
    }

    func showTapPicker() {
        reconnectToLogic()
        isTapPickerPresented = true
    }

    func addVisualizer(forLiveTap source: SignalSource) {
        selectedSourceID = source.id
        addTile(for: source)
        isTapPickerPresented = false
    }

    func renameSource(_ sourceID: UUID, to name: String) {
        guard let index = sources.firstIndex(where: { $0.id == sourceID }) else { return }
        let cleaned = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }
        let previousName = sources[index].name
        sources[index].name = cleaned
        sources[index].usesHostName = false
        syncVisualTitles(for: sourceID, from: previousName, to: cleaned)
    }

    func setSourceUsesHostName(_ sourceID: UUID, _ usesHostName: Bool) {
        guard let index = sources.firstIndex(where: { $0.id == sourceID }) else { return }
        sources[index].usesHostName = usesHostName
        guard usesHostName, let hostName = sources[index].hostName, !hostName.isEmpty else { return }
        let previousName = sources[index].name
        sources[index].name = hostName
        syncVisualTitles(for: sourceID, from: previousName, to: hostName)
    }

    func loadDemoProject() {
        let demoSources = Self.demoSources
        sources = demoSources
        let stage = Stage(id: UUID(), name: "Demo Project", backgroundHue: 0.62, showsLabels: true, tiles: Self.gridTiles(for: demoSources))
        stages = [stage]
        selectedStageID = stage.id
        selectedSourceID = demoSources.first?.id
        selectedTileID = nil
    }

    private func refreshAutoLiveStages() {
        let liveSources = sources.filter(\.isLiveTap)
        for index in stages.indices where stages[index].followsLiveSources {
            stages[index].tiles = Self.gridTiles(for: liveSources)
        }
    }

    private func syncVisualTitles(for sourceID: UUID, from previousName: String, to newName: String) {
        for stageIndex in stages.indices {
            for tileIndex in stages[stageIndex].tiles.indices where stages[stageIndex].tiles[tileIndex].sourceID == sourceID {
                if stages[stageIndex].tiles[tileIndex].title == previousName {
                    stages[stageIndex].tiles[tileIndex].title = newName
                }
            }
        }
    }

    func addStage() {
        let stage = Stage(id: UUID(), name: "Stage \(stages.count + 1)", backgroundHue: 0.60, showsLabels: true, tiles: [])
        stages.append(stage)
        selectedStageID = stage.id
        selectedTileID = nil
    }

    func addSource() {
        let name = "Demo source \(sources.count + 1)"
        let source = SignalSource(
            id: UUID(), name: name, type: .audio,
            hue: Double((sources.count * 71) % 360) / 360.0,
            activity: 0.45
        )
        sources.append(source)
        selectedSourceID = source.id
    }

    func addTile(for source: SignalSource? = nil) {
        guard let source = source ?? sources.first(where: { $0.id == selectedSourceID }) ?? sources.first else { return }
        let tile = VisualTile(
            id: UUID(), title: source.name, sourceID: source.id,
            kind: source.type == .midi ? .pianoRoll : .waveform,
            hue: source.hue, x: 0.50, y: 0.50, width: 0.38, height: 0.32
        )
        stages[selectedStageIndex].tiles.append(tile)
        selectedTileID = tile.id
    }

    func removeSelectedTile() {
        guard let selectedTileID else { return }
        stages[selectedStageIndex].tiles.removeAll { $0.id == selectedTileID }
        self.selectedTileID = nil
    }

    func updateTile(_ tileID: UUID, _ change: (inout VisualTile) -> Void) {
        let stageIndex = selectedStageIndex
        guard let tileIndex = stages[stageIndex].tiles.firstIndex(where: { $0.id == tileID }) else { return }
        change(&stages[stageIndex].tiles[tileIndex])
    }

    func updateSelectedTile(_ change: (inout VisualTile) -> Void) {
        guard let selectedTileID else { return }
        updateTile(selectedTileID, change)
    }

    func bringTileToFront(_ tileID: UUID) {
        let stageIndex = selectedStageIndex
        guard let index = stages[stageIndex].tiles.firstIndex(where: { $0.id == tileID }) else { return }
        let tile = stages[stageIndex].tiles.remove(at: index)
        stages[stageIndex].tiles.append(tile)
    }

    func updateSelectedStage(_ change: (inout Stage) -> Void) {
        change(&stages[selectedStageIndex])
    }

    func combineSources() {
        generateSmartScene()
    }

    func generateSmartScene() {
        guard !sources.isEmpty else { return }
        seed &+= 1
        var generator = SeededGenerator(seed: seed)
        let mood = SmartMood.allCases.randomElement(using: &generator) ?? .nocturne
        let composition = SmartComposition.allCases.randomElement(using: &generator) ?? .immersive
        let stageIndex = selectedStageIndex
        let baseHue = Double.random(in: 0...1, using: &generator)
        let sortedSources = sources.sorted { sourcePriority($0) < sourcePriority($1) }
        let placements = composition.placements

        stages[stageIndex].tiles = sortedSources.enumerated().map { index, source in
            let role = signalRole(for: source)
            let placement = placements[index % placements.count]
            let isBackgroundLayer = index == 0
            let hueOffset = Double(index) * 0.085 + Double.random(in: -0.025...0.025, using: &generator)
            return VisualTile(
                id: UUID(),
                title: source.name,
                sourceID: source.id,
                kind: visualKind(for: role, mood: mood, index: index),
                hue: (baseHue + hueOffset).truncatingRemainder(dividingBy: 1),
                x: placement.0,
                y: placement.1,
                width: placement.2,
                height: placement.3,
                style: VisualStyle(
                    intensity: isBackgroundLayer ? 0.46 : Double.random(in: 0.60...0.94, using: &generator),
                    speed: Double.random(in: 0.34...0.76, using: &generator),
                    detail: Double.random(in: 0.48...0.90, using: &generator),
                    glow: isBackgroundLayer ? 0.34 : Double.random(in: 0.46...0.92, using: &generator),
                    opacity: isBackgroundLayer ? composition.backgroundOpacity : Double.random(in: 0.76...1.0, using: &generator),
                    isMirrored: mood == .lucid && index % 2 == 1
                )
            )
        }
        stages[stageIndex].layout = .composition
        stages[stageIndex].backgroundMode = .black
        stages[stageIndex].backgroundHue = baseHue
        stages[stageIndex].showsLabels = false
        stages[stageIndex].followsLiveSources = false
        selectedTileID = nil
    }

    private func signalRole(for source: SignalSource) -> SignalRole {
        let name = source.name.lowercased()
        if name.contains("kick") || name.contains("drum") || name.contains("perc") || name.contains("snare") {
            return .rhythm
        }
        if name.contains("bass") || name.contains("sub") || name.contains("low") {
            return .lowEnd
        }
        if name.contains("vocal") || name.contains("voice") || name.contains("vox") {
            return .voice
        }
        return source.type == .midi ? .melody : .texture
    }

    private func sourcePriority(_ source: SignalSource) -> Int {
        switch signalRole(for: source) {
        case .texture: 0
        case .lowEnd: 1
        case .rhythm: 2
        case .voice: 3
        case .melody: 4
        }
    }

    private func visualKind(for role: SignalRole, mood: SmartMood, index: Int) -> VisualKind {
        let variants: [VisualKind]
        switch role {
        case .rhythm:
            variants = [.beatRadar, .radialSpectrum, .pulseRings, .spectralWaterfall]
        case .lowEnd:
            variants = [.loudnessMountains, .waveform, .tunnel, .contourField]
        case .voice:
            variants = [.signalRibbon, .phasePetals, .spectralWaterfall, .vectorscope]
        case .melody:
            variants = [.chordOrbit, .arpeggioLattice, .noteGarden, .midiTrails, .keyboardHeatmap]
        case .texture:
            variants = [.signalRibbon, .contourField, .mesh, .particles, .spectralWaterfall]
        }
        let moodOffset: Int
        switch mood {
        case .nocturne: moodOffset = 0
        case .kinetic: moodOffset = 1
        case .lucid: moodOffset = 2
        case .organic: moodOffset = 3
        case .minimal: moodOffset = 4
        }
        return variants[(index + moodOffset) % variants.count]
    }

    func setLayout(_ layout: StageLayoutMode) {
        let stageIndex = selectedStageIndex
        stages[stageIndex].layout = layout
        if layout == .dashboard {
            stages[stageIndex].tiles = Self.gridTiles(for: sources)
            stages[stageIndex].showsLabels = true
            selectedTileID = stages[stageIndex].tiles.first?.id
        }
    }

    func splitSourcesIntoStages() {
        stages = sources.map { source in
            let tile = VisualTile(
                id: UUID(), title: source.name, sourceID: source.id,
                kind: source.type == .midi ? .pianoRoll : .waveform,
                hue: source.hue, x: 0.50, y: 0.50, width: 0.90, height: 0.82
            )
            return Stage(id: UUID(), name: source.name, backgroundHue: source.hue, backgroundMode: .black, canvas: .desktop, layout: .dashboard, showsLabels: true, tiles: [tile])
        }
        if let first = stages.first { selectedStageID = first.id }
        selectedTileID = nil
    }

    func randomizeViews() {
        seed &+= 1
        var generator = SeededGenerator(seed: seed)
        let stageIndex = selectedStageIndex
        for tileIndex in stages[stageIndex].tiles.indices where !stages[stageIndex].tiles[tileIndex].isLocked {
            let tile = stages[stageIndex].tiles[tileIndex]
            let sourceType = source(for: tile.sourceID)?.type ?? .audio
            stages[stageIndex].tiles[tileIndex].kind = VisualKind.appropriate(for: sourceType).randomElement(using: &generator) ?? .waveform
            stages[stageIndex].tiles[tileIndex].hue = Double.random(in: 0...1, using: &generator)
        }
    }

    func randomizeStyle() {
        seed &+= 1
        var generator = SeededGenerator(seed: seed)
        let stageIndex = selectedStageIndex
        for tileIndex in stages[stageIndex].tiles.indices where !stages[stageIndex].tiles[tileIndex].isLocked {
            stages[stageIndex].tiles[tileIndex].style = VisualStyle(
                intensity: Double.random(in: 0.38...1.0, using: &generator),
                speed: Double.random(in: 0.20...0.92, using: &generator),
                detail: Double.random(in: 0.28...1.0, using: &generator),
                glow: Double.random(in: 0.12...1.0, using: &generator),
                opacity: Double.random(in: 0.55...1.0, using: &generator),
                isMirrored: Bool.random(using: &generator)
            )
        }
    }

    func randomizeLayout() {
        seed &+= 1
        var generator = SeededGenerator(seed: seed)
        let stageIndex = selectedStageIndex
        for tileIndex in stages[stageIndex].tiles.indices where !stages[stageIndex].tiles[tileIndex].isLocked {
            let width = Double.random(in: 0.22...0.48, using: &generator)
            let height = Double.random(in: 0.22...0.46, using: &generator)
            stages[stageIndex].tiles[tileIndex].width = width
            stages[stageIndex].tiles[tileIndex].height = height
            stages[stageIndex].tiles[tileIndex].x = Double.random(in: width / 2...(1 - width / 2), using: &generator)
            stages[stageIndex].tiles[tileIndex].y = Double.random(in: height / 2...(1 - height / 2), using: &generator)
        }
    }

    func randomizePalette() {
        seed &+= 1
        var generator = SeededGenerator(seed: seed)
        let base = Double.random(in: 0...1, using: &generator)
        let stageIndex = selectedStageIndex
        stages[stageIndex].backgroundHue = (base + 0.56).truncatingRemainder(dividingBy: 1)
        for tileIndex in stages[stageIndex].tiles.indices where !stages[stageIndex].tiles[tileIndex].isLocked {
            let offset = Double(tileIndex) * 0.105 + Double.random(in: -0.035...0.035, using: &generator)
            stages[stageIndex].tiles[tileIndex].hue = (base + offset).truncatingRemainder(dividingBy: 1)
        }
    }

    func randomizeEverything() {
        generateSmartScene()
    }

    private static func gridTiles(for sources: [SignalSource]) -> [VisualTile] {
        let layout: [(Double, Double, Double, Double)] = [
            (0.25, 0.28, 0.43, 0.43), (0.75, 0.28, 0.43, 0.43),
            (0.25, 0.74, 0.43, 0.38), (0.75, 0.74, 0.43, 0.38),
            (0.50, 0.50, 0.34, 0.28), (0.50, 0.18, 0.28, 0.22)
        ]
        return sources.enumerated().map { index, source in
            let frame = layout[index % layout.count]
            return VisualTile(
                id: UUID(), title: source.name, sourceID: source.id,
                kind: source.type == .midi ? .pianoRoll : VisualKind.allCases[index % 3],
                hue: source.hue, x: frame.0, y: frame.1, width: frame.2, height: frame.3
            )
        }
    }
}

struct StudioRootView: View {
    @EnvironmentObject private var session: StudioSession

    var body: some View {
        HStack(spacing: 0) {
            SourceSidebar()
                .frame(width: 220)
            Divider()
            VStack(spacing: 0) {
                StudioToolbar()
                Divider()
                StageCanvas(stage: session.stageBinding)
                    .padding(14)
                StatusBar()
            }
            Divider()
            InspectorView()
                .frame(width: 250)
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .sheet(isPresented: $session.isTapPickerPresented) {
            TapPickerSheet()
                .environmentObject(session)
        }
    }
}

struct SourceSidebar: View {
    @EnvironmentObject private var session: StudioSession

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Text("VISUALIZER")
                    .font(.system(size: 12, weight: .bold, design: .rounded))
                    .tracking(1.6)
                Text("PROJECT SIGNALS")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 16)
            .padding(.top, 16)

            List(selection: $session.selectedSourceID) {
                Section("Logic project") {
                    ForEach(session.sources) { source in
                        SourceRow(source: source)
                            .tag(source.id)
                            .contextMenu {
                                Button("Add to current stage") { session.addTile(for: source) }
                            }
                    }
                }
            }
            .listStyle(.sidebar)

            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(connectionColor)
                        .frame(width: 7, height: 7)
                    Text(session.liveConnectionStatus)
                        .font(.caption2)
                        .lineLimit(2)
                }
                Button("Reconnect to Logic", systemImage: "arrow.triangle.2.circlepath") {
                    session.reconnectToLogic()
                }
                .controlSize(.small)
            }
            .foregroundStyle(.secondary)
            .padding(10)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
            .padding(.horizontal, 14)

            Button {
                session.showTapPicker()
            } label: {
                Label("Add visualizer", systemImage: "plus.viewfinder")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .padding(.horizontal, 14)

            Button {
                session.loadDemoProject()
            } label: {
                Label("Load demo project", systemImage: "sparkles")
            }
            .buttonStyle(.bordered)
            .padding(.horizontal, 14)

            Text(session.sources.isEmpty
                ? "Open Logic with your taps active. They will appear here as the live project."
                : "Select a live tap to edit its source name. Studio preserves a manual name instead of overwriting it.")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(14)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
                .padding([.horizontal, .bottom], 14)
        }
    }

    private var connectionColor: Color {
        if session.liveConnectionStatus.hasPrefix("Connected") || session.liveConnectionStatus.hasPrefix("Legacy bridge") { return .green }
        if session.liveConnectionStatus.contains("reload") || session.liveConnectionStatus.contains("Couldn’t") { return .orange }
        return .secondary
    }
}

struct TapPickerSheet: View {
    @EnvironmentObject private var session: StudioSession
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if session.liveTapSources.isEmpty {
                    ContentUnavailableView {
                        Label("No Logic taps detected", systemImage: "dot.radiowaves.left.and.right")
                    } description: {
                        Text("Open a current VIZR Audio Tap or VIZR MIDI Tap instance in Logic. Studio adds only listeners it can actually detect.")
                    } actions: {
                        Button("Scan for Logic taps", systemImage: "arrow.clockwise") {
                            session.reconnectToLogic()
                        }
                        .buttonStyle(.borderedProminent)
                        Text(session.liveConnectionStatus)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    List(session.liveTapSources) { source in
                        Button {
                            session.addVisualizer(forLiveTap: source)
                        } label: {
                            HStack(spacing: 11) {
                                Image(systemName: source.type.icon)
                                    .foregroundStyle(Color(hue: source.hue, saturation: 0.78, brightness: 0.98))
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(source.name)
                                        .foregroundStyle(.primary)
                                    Text("LIVE \(source.type.rawValue.uppercased()) TAP")
                                        .font(.caption2.weight(.bold))
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Image(systemName: "plus.circle.fill")
                                    .foregroundStyle(.tint)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    .listStyle(.inset)
                }
            }
            .navigationTitle("Add Visualizer")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button("Scan", systemImage: "arrow.clockwise") {
                        session.reconnectToLogic()
                    }
                }
            }
        }
        .frame(minWidth: 430, minHeight: 330)
        .onAppear { session.reconnectToLogic() }
    }
}

struct SourceRow: View {
    let source: SignalSource

    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: source.type.icon)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(accent)
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 2) {
                Text(source.name).lineLimit(1)
                Text(source.isLiveTap ? "LIVE \(source.type.rawValue.uppercased())" : source.type.rawValue.uppercased())
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Circle()
                .fill(accent)
                .frame(width: max(5, source.activity * 10), height: max(5, source.activity * 10))
        }
    }

    private var accent: Color { Color(hue: source.hue, saturation: 0.78, brightness: 0.98) }
}

struct StudioToolbar: View {
    @EnvironmentObject private var session: StudioSession

    var body: some View {
        HStack(spacing: 9) {
            Picker("Stage", selection: $session.selectedStageID) {
                ForEach(session.stages) { stage in
                    Text(stage.name).tag(stage.id)
                }
            }
            .labelsHidden()
            .frame(width: 150)

            Button(action: session.addStage) {
                Image(systemName: "plus")
            }
            .help("Add stage")

            Divider().frame(height: 22)

            Button("Add visual", systemImage: "rectangle.badge.plus") { session.addTile() }
            Button("Compose", systemImage: "square.3.layers.3d") { session.generateSmartScene() }
            Button("Tiles", systemImage: "square.grid.2x2") { session.setLayout(.dashboard) }
            Button("Split", systemImage: "rectangle.split.3x1") { session.splitSourcesIntoStages() }
            Toggle(isOn: Binding(
                get: { session.selectedStage.showsLabels },
                set: { showsLabels in session.updateSelectedStage { $0.showsLabels = showsLabels } }
            )) {
                Label("Labels", systemImage: "tag")
            }
            .toggleStyle(.button)

            Spacer()

            Menu {
                Button("Create smart composition") { session.generateSmartScene() }
                Divider()
                Button("Randomize views") { session.randomizeViews() }
                Button("Randomize visual style") { session.randomizeStyle() }
                Button("Randomize layout") { session.randomizeLayout() }
                Button("Randomize palette") { session.randomizePalette() }
                Divider()
                Button("Randomize everything") { session.randomizeEverything() }
            } label: {
                Label("Randomize", systemImage: "dice")
            }
            .menuStyle(.borderlessButton)

            Text("Seed \(session.seed)")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .buttonStyle(.bordered)
        .padding(.horizontal, 14)
        .frame(height: 52)
    }
}

struct StageCanvas: View {
    @EnvironmentObject private var session: StudioSession
    @Binding var stage: Stage
    @State private var moveSessions: [UUID: TileDragSession] = [:]
    @State private var resizeOrigins: [UUID: TileGeometry] = [:]

    var body: some View {
        GeometryReader { available in
            let canvasSize = fittedCanvas(in: available.size)
            ZStack {
                ZStack {
                    stageBackground

                    ForEach(stage.tiles) { tile in
                        if let source = session.source(for: tile.sourceID) {
                            TileView(
                                tile: tile,
                                source: source,
                                showLabel: stage.showsLabels,
                                isBorderless: stage.layout == .composition,
                                isSelected: session.selectedTileID == tile.id
                            )
                            .frame(
                                width: max(110, canvasSize.width * tile.width),
                                height: max(88, canvasSize.height * tile.height)
                            )
                            .position(x: canvasSize.width * tile.x, y: canvasSize.height * tile.y)
                            .onTapGesture { session.selectedTileID = tile.id }
                            .gesture(moveGesture(for: tile, canvasSize: canvasSize))
                            .overlay(alignment: .bottomTrailing) {
                                if session.selectedTileID == tile.id && !tile.isLocked {
                                    resizeHandle(for: tile, canvasSize: canvasSize)
                                }
                            }
                        }
                    }

                    if stage.tiles.isEmpty {
                        ContentUnavailableView(
                            "Empty stage",
                            systemImage: "rectangle.dashed",
                            description: Text("Add a source visual or create a smart composition.")
                        )
                        .foregroundStyle(.white.opacity(0.75))
                    }
                }
                .frame(width: canvasSize.width, height: canvasSize.height)
                .clipShape(RoundedRectangle(cornerRadius: 16))
                .overlay {
                    RoundedRectangle(cornerRadius: 16)
                        .stroke(.white.opacity(0.14), lineWidth: 1)
                }
                .shadow(color: .black.opacity(0.22), radius: 14, y: 8)
                .position(x: available.size.width / 2, y: available.size.height / 2)
            }
        }
    }

    private func fittedCanvas(in available: CGSize) -> CGSize {
        guard available.width > 0, available.height > 0 else { return .zero }
        let aspect = stage.canvas.aspectRatio
        if available.width / available.height > aspect {
            return CGSize(width: available.height * aspect, height: available.height)
        }
        return CGSize(width: available.width, height: available.width / aspect)
    }

    @ViewBuilder
    private var stageBackground: some View {
        switch stage.backgroundMode {
        case .black:
            Color.black
        case .gradient:
            LinearGradient(
                colors: [
                    Color(hue: stage.backgroundHue, saturation: 0.48, brightness: 0.16),
                    Color(hue: (stage.backgroundHue + 0.11).truncatingRemainder(dividingBy: 1), saturation: 0.48, brightness: 0.055)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        case .image:
            if let path = stage.backgroundImagePath, let image = NSImage(contentsOfFile: path) {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFill()
                    .overlay(.black.opacity(0.32))
            } else {
                Color.black.overlay {
                    Text("Choose a background picture in the Inspector")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.46))
                }
            }
        }
        if stage.layout == .dashboard {
            Canvas { context, size in
                let grid = 44.0
                var path = Path()
                for x in stride(from: 0, through: size.width, by: grid) {
                    path.move(to: CGPoint(x: x, y: 0))
                    path.addLine(to: CGPoint(x: x, y: size.height))
                }
                for y in stride(from: 0, through: size.height, by: grid) {
                    path.move(to: CGPoint(x: 0, y: y))
                    path.addLine(to: CGPoint(x: size.width, y: y))
                }
                context.stroke(path, with: .color(.white.opacity(0.035)), lineWidth: 1)
            }
        }
    }

    private func moveGesture(for tile: VisualTile, canvasSize: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 1)
            .onChanged { value in
                guard !tile.isLocked else { return }
                session.selectedTileID = tile.id
                let dragSession: TileDragSession
                if let existing = moveSessions[tile.id] {
                    dragSession = existing
                } else {
                    session.bringTileToFront(tile.id)
                    let geometry = TileGeometry(x: tile.x, y: tile.y, width: tile.width, height: tile.height)
                    let pointerOffsetX = CGFloat(geometry.x) * canvasSize.width - value.startLocation.x
                    let pointerOffsetY = CGFloat(geometry.y) * canvasSize.height - value.startLocation.y
                    let newSession = TileDragSession(geometry: geometry, pointerOffsetX: pointerOffsetX, pointerOffsetY: pointerOffsetY)
                    moveSessions[tile.id] = newSession
                    dragSession = newSession
                }
                let x = min(max((value.location.x + dragSession.pointerOffsetX) / canvasSize.width, CGFloat(dragSession.geometry.width / 2)), 1 - CGFloat(dragSession.geometry.width / 2))
                let y = min(max((value.location.y + dragSession.pointerOffsetY) / canvasSize.height, CGFloat(dragSession.geometry.height / 2)), 1 - CGFloat(dragSession.geometry.height / 2))
                session.updateTile(tile.id) { changed in
                    changed.x = Double(x)
                    changed.y = Double(y)
                }
            }
            .onEnded { _ in moveSessions.removeValue(forKey: tile.id) }
    }

    private func resizeHandle(for tile: VisualTile, canvasSize: CGSize) -> some View {
        Circle()
            .fill(.white)
            .frame(width: 13, height: 13)
            .shadow(radius: 2)
            .padding(5)
            .highPriorityGesture(
                DragGesture()
                    .onChanged { value in
                        let origin = resizeOrigins[tile.id] ?? TileGeometry(x: tile.x, y: tile.y, width: tile.width, height: tile.height)
                        resizeOrigins[tile.id] = origin
                        let width = min(max(origin.width + value.translation.width / canvasSize.width, 0.15), 0.92)
                        let height = min(max(origin.height + value.translation.height / canvasSize.height, 0.14), 0.88)
                        session.updateTile(tile.id) { changed in
                            changed.width = min(width, 2 * min(changed.x, 1 - changed.x))
                            changed.height = min(height, 2 * min(changed.y, 1 - changed.y))
                        }
                    }
                    .onEnded { _ in resizeOrigins.removeValue(forKey: tile.id) }
            )
    }
}

struct TileView: View {
    let tile: VisualTile
    let source: SignalSource
    let showLabel: Bool
    let isBorderless: Bool
    let isSelected: Bool

    var body: some View {
        ZStack(alignment: .topLeading) {
            VisualPreview(kind: tile.kind, tint: tint, activity: source.activity, style: tile.style, label: source.name)
                .clipShape(RoundedRectangle(cornerRadius: 13))

            if showLabel {
                HStack(spacing: 7) {
                    Image(systemName: tile.kind.icon)
                        .font(.system(size: 11, weight: .bold))
                    Text(tile.title)
                        .font(.system(size: 11, weight: .bold, design: .rounded))
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    if tile.isLocked { Image(systemName: "lock.fill").font(.caption2) }
                }
                .foregroundStyle(.white.opacity(0.92))
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity)
                .background {
                    if !isBorderless {
                        UnevenRoundedRectangle(topLeadingRadius: 13, bottomLeadingRadius: 7, bottomTrailingRadius: 7, topTrailingRadius: 13)
                            .fill(.black.opacity(0.18))
                    }
                }
            }
        }
        .background {
            if !isBorderless {
                RoundedRectangle(cornerRadius: 13).fill(.black.opacity(0.25))
            }
        }
        .overlay {
            if isSelected || !isBorderless {
                RoundedRectangle(cornerRadius: 13)
                    .stroke(isSelected ? tint : .white.opacity(0.14), lineWidth: isSelected ? 2 : 1)
            }
        }
        .shadow(color: tint.opacity(isSelected ? 0.40 : (isBorderless ? 0.04 : 0.12)), radius: isSelected ? 15 : 6)
    }

    private var tint: Color { Color(hue: tile.hue, saturation: 0.78, brightness: 1.0) }
}

struct VisualPreview: View {
    let kind: VisualKind
    let tint: Color
    let activity: Double
    let style: VisualStyle
    let label: String

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { timeline in
            Canvas { context, size in
                let time = timeline.date.timeIntervalSinceReferenceDate * (0.30 + style.speed * 2.7)
                context.opacity = style.opacity
                if style.isMirrored {
                    context.translateBy(x: size.width, y: 0)
                    context.scaleBy(x: -1, y: 1)
                }
                context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.black.opacity(0.17 + (1 - style.intensity) * 0.24)))
                switch kind {
                case .waveform: drawWaveform(context: &context, size: size, time: time)
                case .spectrum: drawSpectrum(context: &context, size: size, time: time)
                case .vectorscope: drawVectorscope(context: &context, size: size, time: time)
                case .radialSpectrum: drawRadialSpectrum(context: &context, size: size, time: time)
                case .signalRibbon: drawSignalRibbon(context: &context, size: size, time: time)
                case .pulseRings: drawPulseRings(context: &context, size: size, time: time)
                case .contourField: drawContourField(context: &context, size: size, time: time)
                case .spectralWaterfall: drawSpectralWaterfall(context: &context, size: size, time: time)
                case .phasePetals: drawPhasePetals(context: &context, size: size, time: time)
                case .loudnessMountains: drawLoudnessMountains(context: &context, size: size, time: time)
                case .beatRadar: drawBeatRadar(context: &context, size: size, time: time)
                case .pianoRoll: drawPianoRoll(context: &context, size: size, time: time)
                case .noteGarden: drawNoteGarden(context: &context, size: size, time: time)
                case .chordOrbit: drawChordOrbit(context: &context, size: size, time: time)
                case .stepGrid: drawStepGrid(context: &context, size: size, time: time)
                case .midiTrails: drawMidiTrails(context: &context, size: size, time: time)
                case .velocityTowers: drawVelocityTowers(context: &context, size: size, time: time)
                case .arpeggioLattice: drawArpeggioLattice(context: &context, size: size, time: time)
                case .keyboardHeatmap: drawKeyboardHeatmap(context: &context, size: size, time: time)
                case .controlCurves: drawControlCurves(context: &context, size: size, time: time)
                case .mesh: drawMesh(context: &context, size: size, time: time)
                case .tunnel: drawTunnel(context: &context, size: size, time: time)
                case .particles: drawParticles(context: &context, size: size, time: time)
                }
            }
        }
    }

    private func drawWaveform(context: inout GraphicsContext, size: CGSize, time: TimeInterval) {
        var glow = Path()
        var sharp = Path()
        let amplitude = size.height * (0.10 + activity * 0.26 * style.intensity)
        let points = Int(50 + style.detail * 110)
        for index in 0...points {
            let progress = Double(index) / Double(points)
            let x = progress * size.width
            let wave = sin(progress * 23 + time * (4 + activity * 4)) * 0.62 + sin(progress * 55 - time * 6) * 0.22
            let y = size.height * 0.56 + wave * amplitude
            if index == 0 { glow.move(to: CGPoint(x: x, y: y)); sharp.move(to: CGPoint(x: x, y: y)) }
            else { glow.addLine(to: CGPoint(x: x, y: y)); sharp.addLine(to: CGPoint(x: x, y: y)) }
        }
        context.stroke(glow, with: .color(tint.opacity(0.08 + style.glow * 0.27)), lineWidth: 3 + style.glow * 17)
        context.stroke(sharp, with: .color(tint), lineWidth: 1.2 + style.intensity * 2.1)
    }

    private func drawSpectrum(context: inout GraphicsContext, size: CGSize, time: TimeInterval) {
        let columns = max(10, Int(size.width / (13 - style.detail * 8)))
        let barWidth = size.width / CGFloat(columns) * 0.62
        for index in 0..<columns {
            let phase = Double(index) * 0.71 + time * 5
            let level = 0.08 + pow((sin(phase) + 1) / 2, 2) * activity * (0.25 + style.intensity * 0.68)
            let height = max(4, size.height * level)
            let x = CGFloat(index) * size.width / CGFloat(columns) + 2
            let rect = CGRect(x: x, y: size.height - height - 7, width: barWidth, height: height)
            context.fill(Path(roundedRect: rect, cornerRadius: barWidth / 2), with: .color(tint.opacity(0.2 + level * (0.35 + style.glow * 0.5))))
        }
    }

    private func drawVectorscope(context: inout GraphicsContext, size: CGSize, time: TimeInterval) {
        let center = CGPoint(x: size.width / 2, y: size.height / 2 + 7)
        let radius = min(size.width, size.height) * (0.24 + style.intensity * 0.16)
        for fraction in [0.33, 0.66, 1.0] {
            let rect = CGRect(x: center.x - radius * fraction, y: center.y - radius * fraction, width: radius * 2 * fraction, height: radius * 2 * fraction)
            context.stroke(Path(ellipseIn: rect), with: .color(tint.opacity(0.12)), lineWidth: 1)
        }
        var path = Path()
        for index in 0...120 {
            let p = Double(index) / 120
            let angle = p * Double.pi * 2 * (2.0 + activity) + time * 1.2
            let r = radius * (0.22 + 0.58 * abs(sin(p * 13 + time * 2)))
            let point = CGPoint(x: center.x + cos(angle) * r * 0.78, y: center.y + sin(angle) * r)
            if index == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
        context.stroke(path, with: .color(tint.opacity(0.45 + style.glow * 0.5)), lineWidth: 0.8 + style.intensity * 1.8)
    }

    private func drawRadialSpectrum(context: inout GraphicsContext, size: CGSize, time: TimeInterval) {
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        let baseRadius = min(size.width, size.height) * (0.14 + style.intensity * 0.08)
        let count = Int(20 + style.detail * 68)
        context.fill(Path(ellipseIn: CGRect(x: center.x - baseRadius, y: center.y - baseRadius, width: baseRadius * 2, height: baseRadius * 2)), with: .color(tint.opacity(0.10 + style.glow * 0.16)))
        for index in 0..<count {
            let progress = Double(index) / Double(count)
            let angle = progress * .pi * 2 - .pi / 2
            let motion = (sin(progress * 37 + time * 4.2) + 1) / 2
            let length = min(size.width, size.height) * (0.05 + motion * activity * (0.06 + style.intensity * 0.20))
            let start = CGPoint(x: center.x + cos(angle) * baseRadius, y: center.y + sin(angle) * baseRadius)
            let end = CGPoint(x: center.x + cos(angle) * (baseRadius + length), y: center.y + sin(angle) * (baseRadius + length))
            var bar = Path()
            bar.move(to: start)
            bar.addLine(to: end)
            context.stroke(bar, with: .color(tint.opacity(0.25 + motion * (0.25 + style.glow * 0.5))), lineWidth: 1.1 + style.intensity * 2.7)
        }
    }

    private func drawSignalRibbon(context: inout GraphicsContext, size: CGSize, time: TimeInterval) {
        let ribbons = Int(2 + style.detail * 7)
        for ribbon in 0..<ribbons {
            var path = Path()
            let center = size.height * (0.22 + CGFloat(ribbon) / CGFloat(max(ribbons - 1, 1)) * 0.58)
            let points = Int(35 + style.detail * 80)
            for index in 0...points {
                let progress = Double(index) / Double(points)
                let x = progress * size.width
                let oscillation = sin(progress * (9 + Double(ribbon) * 5) + time * (1.4 + Double(ribbon) * 0.22))
                let second = sin(progress * 33 - time * 2.1 + Double(ribbon)) * 0.28
                let y = center + (oscillation + second) * size.height * (0.025 + style.intensity * 0.075)
                if index == 0 { path.move(to: CGPoint(x: x, y: y)) } else { path.addLine(to: CGPoint(x: x, y: y)) }
            }
            let alpha = 0.13 + Double(ribbon + 1) / Double(ribbons) * (0.18 + style.glow * 0.5)
            context.stroke(path, with: .color(tint.opacity(alpha)), lineWidth: 1 + style.intensity * 3.5)
        }
    }

    private func drawPulseRings(context: inout GraphicsContext, size: CGSize, time: TimeInterval) {
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        let maxRadius = min(size.width, size.height) * 0.70
        let rings = Int(3 + style.detail * 9)
        for index in 0..<rings {
            let phase = (time * (0.28 + activity * 0.42) + Double(index) / Double(rings)).truncatingRemainder(dividingBy: 1)
            let radius = maxRadius * (0.08 + phase * 0.92)
            let rect = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
            context.stroke(
                Path(ellipseIn: rect),
                with: .color(tint.opacity((1 - phase) * (0.14 + style.glow * 0.50))),
                lineWidth: 0.8 + style.intensity * 2.8
            )
        }
        let core = maxRadius * (0.05 + activity * style.intensity * 0.08)
        context.fill(Path(ellipseIn: CGRect(x: center.x - core, y: center.y - core, width: core * 2, height: core * 2)), with: .color(tint.opacity(0.34 + style.glow * 0.5)))
    }

    private func drawContourField(context: inout GraphicsContext, size: CGSize, time: TimeInterval) {
        let lines = Int(7 + style.detail * 24)
        let points = Int(35 + style.detail * 85)
        for line in 0..<lines {
            var path = Path()
            let base = CGFloat(line + 1) / CGFloat(lines + 1) * size.height
            for index in 0...points {
                let progress = Double(index) / Double(points)
                let x = progress * size.width
                let phase = progress * (8 + Double(line % 5) * 3) + time * 1.6 + Double(line) * 0.48
                let y = base + sin(phase) * size.height * (0.018 + style.intensity * 0.052)
                if index == 0 { path.move(to: CGPoint(x: x, y: y)) } else { path.addLine(to: CGPoint(x: x, y: y)) }
            }
            context.stroke(path, with: .color(tint.opacity(0.06 + Double(line % 4) * 0.05 + style.glow * 0.16)), lineWidth: 0.6 + style.intensity * 1.5)
        }
    }

    private func drawSpectralWaterfall(context: inout GraphicsContext, size: CGSize, time: TimeInterval) {
        let rows = Int(8 + style.detail * 30)
        let columns = Int(16 + style.detail * 52)
        for row in 0..<rows {
            let depth = (Double(row) / Double(rows) + time * 0.11).truncatingRemainder(dividingBy: 1)
            let y = size.height * depth
            var path = Path()
            for column in 0...columns {
                let progress = Double(column) / Double(columns)
                let x = progress * size.width
                let wave = (sin(progress * 31 + Double(row) * 0.71 + time * 4) + 1) / 2
                let height = wave * size.height * 0.065 * style.intensity
                let point = CGPoint(x: x, y: y - height)
                if column == 0 { path.move(to: point) } else { path.addLine(to: point) }
            }
            context.stroke(path, with: .color(tint.opacity((1 - depth) * (0.07 + style.glow * 0.34))), lineWidth: 0.7 + style.intensity * 1.5)
        }
    }

    private func drawPhasePetals(context: inout GraphicsContext, size: CGSize, time: TimeInterval) {
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        let petals = Int(4 + style.detail * 16)
        let length = min(size.width, size.height) * (0.18 + style.intensity * 0.26)
        for petal in 0..<petals {
            let angle = Double(petal) / Double(petals) * .pi * 2 + time * 0.22
            let tip = CGPoint(x: center.x + cos(angle) * length, y: center.y + sin(angle) * length)
            let controlAngle = angle + .pi / 2
            let controlDistance = length * (0.34 + style.intensity * 0.34)
            var path = Path()
            path.move(to: center)
            path.addCurve(
                to: tip,
                control1: CGPoint(x: center.x + cos(controlAngle) * controlDistance, y: center.y + sin(controlAngle) * controlDistance),
                control2: CGPoint(x: tip.x + cos(controlAngle) * controlDistance * 0.42, y: tip.y + sin(controlAngle) * controlDistance * 0.42)
            )
            path.addCurve(
                to: center,
                control1: CGPoint(x: tip.x - cos(controlAngle) * controlDistance * 0.42, y: tip.y - sin(controlAngle) * controlDistance * 0.42),
                control2: CGPoint(x: center.x - cos(controlAngle) * controlDistance, y: center.y - sin(controlAngle) * controlDistance)
            )
            context.stroke(path, with: .color(tint.opacity(0.08 + style.glow * 0.36)), lineWidth: 0.6 + style.intensity * 1.6)
        }
    }

    private func drawLoudnessMountains(context: inout GraphicsContext, size: CGSize, time: TimeInterval) {
        let layers = Int(2 + style.detail * 6)
        let points = Int(16 + style.detail * 54)
        for layer in 0..<layers {
            var mountain = Path()
            mountain.move(to: CGPoint(x: 0, y: size.height))
            for index in 0...points {
                let progress = Double(index) / Double(points)
                let x = progress * size.width
                let profile = abs(sin(progress * (3.1 + Double(layer) * 1.33) + time * (0.8 + activity)))
                let secondary = abs(sin(progress * 17 - time * 1.5 + Double(layer))) * 0.24
                let height = size.height * (0.07 + (profile + secondary) * (0.10 + style.intensity * 0.17))
                let baseline = size.height * (0.90 - Double(layer) * 0.10)
                mountain.addLine(to: CGPoint(x: x, y: baseline - height))
            }
            mountain.addLine(to: CGPoint(x: size.width, y: size.height))
            mountain.closeSubpath()
            context.fill(mountain, with: .color(tint.opacity(0.05 + Double(layer + 1) / Double(layers) * (0.10 + style.glow * 0.25))))
        }
    }

    private func drawBeatRadar(context: inout GraphicsContext, size: CGSize, time: TimeInterval) {
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        let maxRadius = min(size.width, size.height) * 0.43
        let spokes = Int(8 + style.detail * 24)
        for division in 1...4 {
            let radius = maxRadius * CGFloat(division) / 4
            context.stroke(Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)), with: .color(tint.opacity(0.07 + style.glow * 0.12)), lineWidth: 0.8)
        }
        for index in 0..<spokes {
            let angle = Double(index) / Double(spokes) * .pi * 2
            let energy = (sin(time * 4.2 + Double(index) * 1.31) + 1) / 2
            let radius = maxRadius * (0.22 + energy * (0.34 + style.intensity * 0.44))
            var spoke = Path()
            spoke.move(to: center)
            spoke.addLine(to: CGPoint(x: center.x + cos(angle) * radius, y: center.y + sin(angle) * radius))
            context.stroke(spoke, with: .color(tint.opacity(0.08 + energy * (0.24 + style.glow * 0.44))), lineWidth: 0.7 + style.intensity * 1.9)
        }
    }

    private func drawPianoRoll(context: inout GraphicsContext, size: CGSize, time: TimeInterval) {
        let rows = Int(7 + style.detail * 9)
        for row in 0..<rows {
            let y = CGFloat(row) / CGFloat(rows) * size.height
            let line = Path(CGRect(x: 0, y: y, width: size.width, height: 1))
            context.fill(line, with: .color(.white.opacity(0.06)))
        }
        for index in 0..<Int(9 + style.detail * 20) {
            let loop = (Double(index) * 0.31 + time * (0.09 + activity * 0.12)).truncatingRemainder(dividingBy: 1)
            let width = size.width * (0.06 + Double(index % 4) * 0.045 + style.intensity * 0.06)
            let x = size.width * (1 - loop) - width * 0.25
            let note = (index * 7 + Int(time * 1.7)) % rows
            let height = max(7, size.height / CGFloat(rows) - 3)
            let y = CGFloat(note) / CGFloat(rows) * size.height + 2
            let rect = CGRect(x: x, y: y, width: width, height: height)
            context.fill(Path(roundedRect: rect, cornerRadius: 4), with: .color(tint.opacity(0.42 + Double(index % 3) * 0.18)))
        }
    }

    private func drawNoteGarden(context: inout GraphicsContext, size: CGSize, time: TimeInterval) {
        let notes = Int(8 + style.detail * 25)
        for index in 0..<notes {
            let column = Double(index % 8) / 7.0
            let x = size.width * (0.08 + column * 0.84)
            let beat = (time * (0.31 + style.intensity * 0.47) + Double(index) * 0.17).truncatingRemainder(dividingBy: 1)
            let ground = size.height * (0.72 - Double(index % 4) * 0.10)
            let stemHeight = size.height * (0.08 + beat * 0.26 * style.intensity)
            var stem = Path()
            stem.move(to: CGPoint(x: x, y: ground))
            stem.addLine(to: CGPoint(x: x, y: ground - stemHeight))
            context.stroke(stem, with: .color(tint.opacity(0.23 + style.glow * 0.42)), lineWidth: 1.1 + style.intensity * 1.8)
            let bloom = CGFloat(3 + beat * (5 + style.intensity * 10))
            let rect = CGRect(x: x - bloom, y: ground - stemHeight - bloom, width: bloom * 2, height: bloom * 2)
            context.fill(Path(ellipseIn: rect), with: .color(tint.opacity(0.25 + beat * (0.25 + style.glow * 0.48))))
        }
    }

    private func drawChordOrbit(context: inout GraphicsContext, size: CGSize, time: TimeInterval) {
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        let radius = min(size.width, size.height) * (0.22 + style.intensity * 0.16)
        var constellation = Path()
        for index in 0..<12 {
            let angle = Double(index) / 12 * .pi * 2 + time * 0.15
            let point = CGPoint(x: center.x + cos(angle) * radius, y: center.y + sin(angle) * radius)
            if index == 0 { constellation.move(to: point) } else { constellation.addLine(to: point) }
        }
        constellation.closeSubpath()
        context.stroke(constellation, with: .color(tint.opacity(0.10 + style.glow * 0.33)), lineWidth: 0.8)
        for index in 0..<12 {
            let angle = Double(index) / 12 * .pi * 2 + time * 0.15
            let energy = (sin(time * 3.2 + Double(index) * 1.71) + 1) / 2
            let point = CGPoint(x: center.x + cos(angle) * radius, y: center.y + sin(angle) * radius)
            let node = CGFloat(2 + energy * (2 + style.intensity * 7))
            let rect = CGRect(x: point.x - node, y: point.y - node, width: node * 2, height: node * 2)
            context.fill(Path(ellipseIn: rect), with: .color(tint.opacity(0.20 + energy * (0.28 + style.glow * 0.5))))
        }
        let core = radius * 0.22
        context.fill(Path(ellipseIn: CGRect(x: center.x - core, y: center.y - core, width: core * 2, height: core * 2)), with: .color(tint.opacity(0.10 + style.glow * 0.25)))
    }

    private func drawStepGrid(context: inout GraphicsContext, size: CGSize, time: TimeInterval) {
        let columns = Int(8 + style.detail * 16)
        let rows = Int(4 + style.detail * 8)
        let gutter: CGFloat = 3
        let cellWidth = (size.width - gutter * CGFloat(columns + 1)) / CGFloat(columns)
        let cellHeight = (size.height - gutter * CGFloat(rows + 1)) / CGFloat(rows)
        let playhead = Int(time * (3 + style.intensity * 6)) % columns
        for row in 0..<rows {
            for column in 0..<columns {
                let phase = sin(Double(row * 9 + column * 5) + time * 3)
                let active = phase > (0.18 - style.intensity * 0.35) || column == playhead
                let rect = CGRect(x: gutter + CGFloat(column) * (cellWidth + gutter), y: gutter + CGFloat(row) * (cellHeight + gutter), width: cellWidth, height: cellHeight)
                context.fill(Path(roundedRect: rect, cornerRadius: min(4, cellWidth / 3)), with: .color(tint.opacity(active ? 0.23 + style.glow * 0.65 : 0.035)))
            }
        }
    }

    private func drawMidiTrails(context: inout GraphicsContext, size: CGSize, time: TimeInterval) {
        let trails = Int(5 + style.detail * 17)
        for index in 0..<trails {
            let startY = size.height * (0.08 + Double(index) / Double(max(trails - 1, 1)) * 0.84)
            let orbit = sin(time * 0.7 + Double(index) * 1.4)
            var trail = Path()
            trail.move(to: CGPoint(x: -10, y: startY))
            trail.addCurve(
                to: CGPoint(x: size.width + 10, y: startY + orbit * size.height * 0.11),
                control1: CGPoint(x: size.width * 0.28, y: startY - size.height * (0.06 + style.intensity * 0.12)),
                control2: CGPoint(x: size.width * 0.72, y: startY + size.height * (0.08 + style.intensity * 0.15))
            )
            context.stroke(trail, with: .color(tint.opacity(0.07 + Double(index % 3) * 0.07 + style.glow * 0.20)), lineWidth: 0.8 + style.intensity * 2.5)
        }
    }

    private func drawVelocityTowers(context: inout GraphicsContext, size: CGSize, time: TimeInterval) {
        let columns = Int(7 + style.detail * 22)
        let width = size.width / CGFloat(columns)
        for index in 0..<columns {
            let motion = (sin(Double(index) * 1.63 + time * 3.8) + 1) / 2
            let height = size.height * (0.10 + motion * (0.25 + style.intensity * 0.59))
            let x = CGFloat(index) * width + width * 0.16
            let rect = CGRect(x: x, y: size.height - height - 5, width: width * 0.68, height: height)
            context.fill(Path(roundedRect: rect, cornerRadius: min(5, width * 0.2)), with: .color(tint.opacity(0.18 + motion * (0.25 + style.glow * 0.50))))
            let cap = CGRect(x: x, y: size.height - height - 7, width: width * 0.68, height: 2)
            context.fill(Path(cap), with: .color(tint.opacity(0.4 + style.glow * 0.55)))
        }
    }

    private func drawArpeggioLattice(context: inout GraphicsContext, size: CGSize, time: TimeInterval) {
        let columns = Int(6 + style.detail * 18)
        let rows = Int(4 + style.detail * 9)
        for column in 0..<columns {
            let x = CGFloat(column + 1) / CGFloat(columns + 1) * size.width
            let row = Int((Double(column) * 1.7 + time * (1.2 + style.intensity * 2.8)).truncatingRemainder(dividingBy: Double(rows)))
            let y = CGFloat(row + 1) / CGFloat(rows + 1) * size.height
            let nextX = CGFloat(column + 2) / CGFloat(columns + 1) * size.width
            let nextRow = (row * 3 + column + 2) % rows
            let nextY = CGFloat(nextRow + 1) / CGFloat(rows + 1) * size.height
            var line = Path()
            line.move(to: CGPoint(x: x, y: y))
            line.addLine(to: CGPoint(x: nextX, y: nextY))
            context.stroke(line, with: .color(tint.opacity(0.08 + style.glow * 0.28)), lineWidth: 0.7 + style.intensity * 1.4)
            let node = CGFloat(2 + style.intensity * 4)
            context.fill(Path(ellipseIn: CGRect(x: x - node, y: y - node, width: node * 2, height: node * 2)), with: .color(tint.opacity(0.35 + style.glow * 0.5)))
        }
    }

    private func drawKeyboardHeatmap(context: inout GraphicsContext, size: CGSize, time: TimeInterval) {
        let keys = Int(14 + style.detail * 38)
        let keyWidth = size.width / CGFloat(keys)
        for key in 0..<keys {
            let energy = (sin(Double(key) * 0.83 + time * 2.8) + 1) / 2
            let x = CGFloat(key) * keyWidth
            let isBlackKey = key % 7 == 1 || key % 7 == 4 || key % 7 == 6
            let height = size.height * (isBlackKey ? 0.50 : 0.95)
            let rect = CGRect(x: x + 1, y: size.height - height - 3, width: max(2, keyWidth - 2), height: height)
            context.fill(Path(roundedRect: rect, cornerRadius: min(3, keyWidth / 3)), with: .color(tint.opacity(0.05 + energy * (0.25 + style.glow * 0.62))))
        }
    }

    private func drawControlCurves(context: inout GraphicsContext, size: CGSize, time: TimeInterval) {
        let curves = Int(2 + style.detail * 7)
        for curve in 0..<curves {
            var path = Path()
            let points = Int(24 + style.detail * 80)
            for index in 0...points {
                let progress = Double(index) / Double(points)
                let x = progress * size.width
                let raw = sin(progress * (4 + Double(curve) * 2.7) + time * (0.9 + Double(curve) * 0.14))
                let y = size.height * (0.5 + raw * (0.07 + style.intensity * 0.13) + (Double(curve) - Double(curves - 1) / 2) * 0.08)
                if index == 0 { path.move(to: CGPoint(x: x, y: y)) } else { path.addLine(to: CGPoint(x: x, y: y)) }
            }
            context.stroke(path, with: .color(tint.opacity(0.10 + Double(curve + 1) / Double(curves) * (0.10 + style.glow * 0.35))), lineWidth: 0.7 + style.intensity * 1.5)
        }
    }

    private func drawMesh(context: inout GraphicsContext, size: CGSize, time: TimeInterval) {
        let columns = Int(8 + style.detail * 18)
        let rows = Int(5 + style.detail * 11)
        for row in 0..<rows {
            var horizontal = Path()
            for column in 0..<columns {
                let x = CGFloat(column) / CGFloat(columns - 1) * size.width
                let baseY = CGFloat(row) / CGFloat(rows - 1) * size.height
                let y = baseY + sin(Double(column) * 0.8 + Double(row) * 0.42 + time * 2.2) * 22 * activity * style.intensity
                if column == 0 { horizontal.move(to: CGPoint(x: x, y: y)) } else { horizontal.addLine(to: CGPoint(x: x, y: y)) }
            }
            context.stroke(horizontal, with: .color(tint.opacity(0.20 + Double(row % 2) * 0.18)), lineWidth: 1.15)
        }
        for column in 0..<columns {
            var vertical = Path()
            for row in 0..<rows {
                let y = CGFloat(row) / CGFloat(rows - 1) * size.height
                let baseX = CGFloat(column) / CGFloat(columns - 1) * size.width
                let x = baseX + cos(Double(row) * 0.75 + Double(column) * 0.35 + time * 2) * 19 * activity * style.intensity
                if row == 0 { vertical.move(to: CGPoint(x: x, y: y)) } else { vertical.addLine(to: CGPoint(x: x, y: y)) }
            }
            context.stroke(vertical, with: .color(tint.opacity(0.13)), lineWidth: 0.8)
        }
    }

    private func drawTunnel(context: inout GraphicsContext, size: CGSize, time: TimeInterval) {
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        let rings = Int(5 + style.detail * 18)
        let sides = Int(4 + style.detail * 8)
        let maximum = min(size.width, size.height) * 0.78
        for ring in 0..<rings {
            let depth = (Double(ring) / Double(rings) + time * (0.14 + activity * 0.22)).truncatingRemainder(dividingBy: 1)
            let radius = maximum * (0.04 + depth * 0.96)
            var path = Path()
            for side in 0...sides {
                let angle = Double(side % sides) / Double(sides) * .pi * 2 + time * 0.08 + Double(ring) * 0.18
                let ripple = 1 + sin(Double(side) * 1.8 + time * 1.7 + Double(ring)) * 0.09 * style.intensity
                let point = CGPoint(x: center.x + cos(angle) * radius * ripple, y: center.y + sin(angle) * radius * ripple)
                if side == 0 { path.move(to: point) } else { path.addLine(to: point) }
            }
            context.stroke(path, with: .color(tint.opacity((1 - depth) * (0.10 + style.glow * 0.45))), lineWidth: 0.7 + style.intensity * 1.8)
        }
    }

    private func drawParticles(context: inout GraphicsContext, size: CGSize, time: TimeInterval) {
        for index in 0..<Int(16 + style.detail * 58) {
            let p = Double(index) * 0.617
            let x = (sin(p * 7 + time * (0.7 + activity)) * 0.42 + 0.5) * size.width
            let y = (cos(p * 11 + time * (1.1 + activity)) * 0.36 + 0.5) * size.height
            let radius = CGFloat(1.5 + abs(sin(p + time * 2)) * (2 + activity * 5 * style.intensity))
            let rect = CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2)
            context.fill(Path(ellipseIn: rect), with: .color(tint.opacity(0.13 + abs(sin(p + time)) * (0.30 + style.glow * 0.62))))
        }
    }
}

struct InspectorView: View {
    @EnvironmentObject private var session: StudioSession

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("INSPECTOR")
                    .font(.system(size: 12, weight: .bold, design: .rounded))
                    .tracking(1.4)
                    .padding(.top, 18)

                if let tile = session.selectedTile {
                    TileInspector(tile: tile)
                } else {
                    StageInspector()
                    if let source = session.selectedSource {
                        SourceInspector(source: source)
                    }
                }
            }
            .padding(.horizontal, 15)
        }
        .background(.bar)
    }
}

struct StageInspector: View {
    @EnvironmentObject private var session: StudioSession

    var body: some View {
        GroupBox("Stage") {
            VStack(alignment: .leading, spacing: 12) {
                TextField("Name", text: Binding(
                    get: { session.selectedStage.name },
                    set: { name in session.updateSelectedStage { $0.name = name } }
                ))
                Picker("Canvas", selection: Binding(
                    get: { session.selectedStage.canvas },
                    set: { canvas in session.updateSelectedStage { $0.canvas = canvas } }
                )) {
                    ForEach(CanvasPreset.allCases) { preset in Text(preset.rawValue).tag(preset) }
                }
                Picker("Background", selection: Binding(
                    get: { session.selectedStage.backgroundMode },
                    set: { mode in session.updateSelectedStage { $0.backgroundMode = mode } }
                )) {
                    ForEach(StageBackgroundMode.allCases) { mode in Text(mode.rawValue).tag(mode) }
                }
                if session.selectedStage.backgroundMode == .gradient {
                    ColorPicker("Gradient colour", selection: Binding(
                        get: { Color(hue: session.selectedStage.backgroundHue, saturation: 0.48, brightness: 0.20) },
                        set: { color in session.updateSelectedStage { $0.backgroundHue = color.hueValue ?? $0.backgroundHue } }
                    ))
                }
                if session.selectedStage.backgroundMode == .image {
                    Button("Choose picture", systemImage: "photo") { chooseBackgroundImage() }
                    if let path = session.selectedStage.backgroundImagePath {
                        Text(URL(fileURLWithPath: path).lastPathComponent)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Toggle("Show visual labels", isOn: Binding(
                    get: { session.selectedStage.showsLabels },
                    set: { showsLabels in session.updateSelectedStage { $0.showsLabels = showsLabels } }
                ))
                Toggle("Auto-arrange live taps", isOn: Binding(
                    get: { session.selectedStage.followsLiveSources },
                    set: { followsLiveSources in session.updateSelectedStage { $0.followsLiveSources = followsLiveSources } }
                ))
                Button("Add selected source", systemImage: "plus.rectangle.on.rectangle") { session.addTile() }
                    .frame(maxWidth: .infinity)
                Text("Select a visual on the stage to edit its source, view, colour, position, and size.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.top, 4)
        }
    }

    private func chooseBackgroundImage() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        session.updateSelectedStage {
            $0.backgroundMode = .image
            $0.backgroundImagePath = url.path
        }
    }
}

struct SourceInspector: View {
    @EnvironmentObject private var session: StudioSession
    let source: SignalSource

    var body: some View {
        GroupBox(source.isLiveTap ? "Live tap" : "Source") {
            VStack(alignment: .leading, spacing: 12) {
                TextField(source.isLiveTap ? "Track name" : "Source name", text: Binding(
                    get: { session.source(for: source.id)?.name ?? source.name },
                    set: { session.renameSource(source.id, to: $0) }
                ))
                if source.isLiveTap {
                    Toggle("Use Logic track name", isOn: Binding(
                        get: { session.source(for: source.id)?.usesHostName ?? source.usesHostName },
                        set: { session.setSourceUsesHostName(source.id, $0) }
                    ))
                    Text("Logic context names are used automatically when available. Turn this off to keep your Studio-only name.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text("Demo sources are separate from your live Logic taps.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.top, 4)
        }
    }
}

struct TileInspector: View {
    @EnvironmentObject private var session: StudioSession
    let tile: VisualTile

    var body: some View {
        GroupBox("Visual") {
            VStack(alignment: .leading, spacing: 12) {
                TextField("Title", text: Binding(
                    get: { session.selectedTile?.title ?? tile.title },
                    set: { value in session.updateSelectedTile { $0.title = value } }
                ))

                Picker("Source", selection: Binding(
                    get: { session.selectedTile?.sourceID ?? tile.sourceID },
                    set: { id in
                        guard let source = session.source(for: id) else { return }
                        session.updateSelectedTile { changed in
                            changed.sourceID = id
                            changed.title = source.name
                            changed.hue = source.hue
                        }
                    }
                )) {
                    ForEach(session.sources) { source in
                        Label(source.name, systemImage: source.type.icon).tag(source.id)
                    }
                }

                Picker("View", selection: Binding(
                    get: { session.selectedTile?.kind ?? tile.kind },
                    set: { kind in session.updateSelectedTile { $0.kind = kind } }
                )) {
                    Section(VisualFamily.audio.rawValue) {
                        ForEach(VisualKind.allCases.filter { $0.family == .audio }) { kind in
                            Label(kind.rawValue, systemImage: kind.icon).tag(kind)
                        }
                    }
                    Section(VisualFamily.midi.rawValue) {
                        ForEach(VisualKind.allCases.filter { $0.family == .midi }) { kind in
                            Label(kind.rawValue, systemImage: kind.icon).tag(kind)
                        }
                    }
                    Section(VisualFamily.hybrid.rawValue) {
                        ForEach(VisualKind.allCases.filter { $0.family == .hybrid }) { kind in
                            Label(kind.rawValue, systemImage: kind.icon).tag(kind)
                        }
                    }
                }

                ColorPicker("Colour", selection: Binding(
                    get: { Color(hue: session.selectedTile?.hue ?? tile.hue, saturation: 0.78, brightness: 1) },
                    set: { color in session.updateSelectedTile { $0.hue = color.hueValue ?? $0.hue } }
                ))

                Toggle("Lock from randomizer", isOn: Binding(
                    get: { session.selectedTile?.isLocked ?? tile.isLocked },
                    set: { isLocked in session.updateSelectedTile { $0.isLocked = isLocked } }
                ))

                Divider()

                Text("Visual response")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                TileSlider(label: "Intensity", value: tile.style.intensity, range: 0...1) { value in
                    session.updateSelectedTile { $0.style.intensity = value }
                }
                TileSlider(label: "Speed", value: tile.style.speed, range: 0...1) { value in
                    session.updateSelectedTile { $0.style.speed = value }
                }
                TileSlider(label: "Detail", value: tile.style.detail, range: 0...1) { value in
                    session.updateSelectedTile { $0.style.detail = value }
                }
                TileSlider(label: "Glow", value: tile.style.glow, range: 0...1) { value in
                    session.updateSelectedTile { $0.style.glow = value }
                }
                TileSlider(label: "Opacity", value: tile.style.opacity, range: 0.1...1) { value in
                    session.updateSelectedTile { $0.style.opacity = value }
                }
                Toggle("Mirror visual", isOn: Binding(
                    get: { session.selectedTile?.style.isMirrored ?? tile.style.isMirrored },
                    set: { mirrored in session.updateSelectedTile { $0.style.isMirrored = mirrored } }
                ))

                Divider()

                TileSlider(label: "Width", value: tile.width, range: 0.15...0.92) { value in
                    session.updateSelectedTile { $0.width = value }
                }
                TileSlider(label: "Height", value: tile.height, range: 0.14...0.88) { value in
                    session.updateSelectedTile { $0.height = value }
                }

                Button("Remove visual", systemImage: "trash", role: .destructive) { session.removeSelectedTile() }
                    .frame(maxWidth: .infinity)
            }
            .padding(.top, 4)
        }
    }
}

struct TileSlider: View {
    let label: String
    let value: Double
    let range: ClosedRange<Double>
    let update: (Double) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(label)
                Spacer()
                Text("\(Int(value * 100))%")
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            .font(.caption)
            Slider(value: Binding(get: { value }, set: update), in: range)
        }
    }
}

struct StatusBar: View {
    @EnvironmentObject private var session: StudioSession

    var body: some View {
        HStack(spacing: 8) {
            Circle().fill(.green).frame(width: 7, height: 7)
            Text("STUDIO PREVIEW")
                .font(.caption2.weight(.semibold))
            Spacer()
            Text("\(session.selectedStage.tiles.count) VISUALS  ·  \(session.sources.count) SOURCES")
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 16)
        .frame(height: 30)
        .background(.bar)
    }
}

private extension Color {
    var hueValue: Double? {
        guard let color = NSColor(self).usingColorSpace(.deviceRGB) else { return nil }
        var hue: CGFloat = 0
        var saturation: CGFloat = 0
        var brightness: CGFloat = 0
        var alpha: CGFloat = 0
        color.getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha)
        return Double(hue)
    }
}
