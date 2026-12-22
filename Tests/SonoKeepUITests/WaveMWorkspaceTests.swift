import AppKit
import ImageIO
import PDFKit
import SwiftUI
import UniformTypeIdentifiers
import XCTest
@testable import SonoKeepAudio
@testable import SonoKeepCore
@testable import SonoKeepUI

@MainActor
final class WaveMWorkspaceTests: XCTestCase {
    private func id(_ n: Int) -> UUID {
        UUID(uuidString: String(format: "65D26EA0-032B-4DD9-85BA-%012d",n))!
    }

    private func library() async throws -> AppState {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("SonoKeep-M-\(UUID())")
        try FileManager.default.createDirectory(at: dir,withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let state = AppState(appDataDirectory: dir,inMemory: true,launchOverrides: .init(suppressOnboarding: true))
        await state.ensureBootstrapped()
        state.musicLibraryID = id(0)
        state.playbackEngine.setLibraryID(id(0))
        return state
    }

    private func tracks() -> [Track] {
        let names = ["Nila","Ren","Vale","Vale"]
        let titles = ["First Light","Low Water","The Crossing","Last Ferry"]
        return names.indices.map { i in
            let record = i == 0 ? "Harbor" : i == 3 ? "Return" : "Both Shores"
            let year: Int? = i == 3 ? nil : i == 0 ? 1982 : 1974
            let performers = i == 0 ? ["Ren"] : i == 3 ? ["Sol"] : []
            return Track(id: id(i+1),filePath: "/fixture/\(i).wav",format: .wav,durationSeconds: 6,
                         title: titles[i],artists: [names[i]],album: record,albumArtists: ["North Quartet"],
                         trackNumber: i == 2 ? 2 : 1,discNumber: 1,year: year,catalogNumber: "NS 0\(i == 2 ? 1 : i)",
                         recordLabel: "North",performers: performers,musicBrainzReleaseID: record)
        }
    }

    private func thread(_ db: LibraryDatabase) async throws -> ThreadResult {
        try await db.upsertTracks(tracks())
        _ = try await db.refreshCreditIndex(limit: 256)
        let query = ThreadQuery(start: .init(kind: .contributor,displayName: "Nila"),
                                target: .init(kind: .contributor,displayName: "Sol"),allowedRelations: .standard)
        return try await SessionLineSearch(database: db).trace(query)
    }

    func testDrawPinAppendSaveFailureRetainsDraft() async throws {
        let state = try await library()
        let items = tracks()
        try await state.database.upsertTracks(items)
        let workspace = state.musicWorkspace
        state.openMusic(.map,track: items[0])
        let page = try XCTUnwrap(workspace.page)
        let drawing = page.drawing
        var rows: [MapRow] = []
        for (i,track) in items.enumerated() {
            var raw = [Float](repeating: 0.1,count: 24)
            raw[12] = Float(i+1)/5
            rows.append(MapRow(trackID: track.id,vector: SonicFeatureVector(rawValues: raw),
                               brightnessProxy: Double(i),energyProxy: 0.5))
        }
        let map = try SoundMapBuilder.buildLiteralBrightnessEnergy(rows)
        drawing.map = map
        drawing.stroke = map.positions
        drawing.resize(4)
        drawing.solve(on: page)
        for _ in 0..<200 where drawing.solving { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(drawing.canCommit)
        drawing.toggle(0)
        drawing.toggle(3)
        drawing.solve(on: page)
        for _ in 0..<200 where drawing.solving { try await Task.sleep(for: .milliseconds(5)) }
        let draft = drawing.draft
        XCTAssertEqual(draft.pinnedIndices,[0,3])
        XCTAssertEqual(draft.orderedIDs,items.map(\.id))
        XCTAssertTrue(state.queueTrackIDs.isEmpty)
        try await workspace.commit(draft,action: .append)
        XCTAssertEqual(state.queueTrackIDs,draft.orderedIDs)
        try await workspace.commit(draft,action: .savePlaylist(name: "First set"))
        XCTAssertEqual(state.manualPlaylists.first?.trackIDs,draft.orderedIDs)
        try await state.database.execute("CREATE TEMP TRIGGER deny_save BEFORE INSERT ON manual_playlists BEGIN SELECT RAISE(ABORT,'read only'); END;")
        state.toast = nil
        do {
            try await workspace.commit(draft,action: .savePlaylist(name: "Rejected"))
            XCTFail("Expected the write to fail")
        } catch {
            XCTAssertEqual(drawing.draft,draft)
            XCTAssertNil(state.toast)
            XCTAssertEqual(state.manualPlaylists.count,1)
        }
    }

    func testHoldToRehearsalAndBack() async throws {
        let state = try await library()
        let workspace = state.musicWorkspace
        state.openMusic(.bench,track: tracks()[0])
        let page = try XCTUnwrap(workspace.page)
        let instrument = page.bench
        try capture(instrument,track: id(1),impulse: false)
        let selection = try XCTUnwrap(instrument.passage(library: workspace.libraryID))
        XCTAssertTrue(selection.hasValidMediaRange)
        XCTAssertEqual(selection.trackID,id(1))
        page.selection = selection
        workspace.navigate(.rehearsal)
        let next = try XCTUnwrap(workspace.page)
        next.deck.load(tracks()[0],selection: next.selection)
        XCTAssertEqual(next.deck.a,selection.mediaRange?.lowerBound)
        XCTAssertEqual(next.deck.b,selection.mediaRange?.upperBound)
        workspace.returnToOrigin()
        XCTAssertTrue(workspace.page === page)
        XCTAssertEqual(page.selection,selection)
        instrument.held = BenchSlice(epoch: 1,startOutputFrame: 0,frameCount: 48000,sampleRate: 48000,isContinuityReliable: false)
        XCTAssertNil(instrument.passage(library: workspace.libraryID))
    }

    func testFollowThreadKeyboardAndSendWitnesses() async throws {
        let state = try await library()
        let response = try await thread(state.database)
        let workspace = state.musicWorkspace
        state.openMusic(.lines,track: tracks()[0])
        let journey = try XCTUnwrap(workspace.page?.lines)
        journey.install(response)
        XCTAssertEqual(journey.stops.map(\.marker),[.doubleRing,.splitSemicircles,.doubleRing])
        journey.move(1)
        XCTAssertEqual(journey.evidence(journey.stops[journey.index]).map(\.trackID),[id(2),id(3)])
        journey.move(-4)
        XCTAssertEqual(journey.index,0)
        XCTAssertEqual(journey.witnesses.orderedIDs,tracks().map(\.id))
        XCTAssertTrue(state.queueTrackIDs.isEmpty)
        try await workspace.commit(journey.witnesses,action: .append)
        XCTAssertEqual(state.queueTrackIDs,tracks().map(\.id))
        workspace.show(.init(surface: .map,selection: workspace.page?.selection,draft: journey.witnesses))
        XCTAssertEqual(workspace.page?.drawing.pins.count,4)
        workspace.returnToOrigin()
        XCTAssertTrue(workspace.page?.lines === journey)
    }

    func testGatefoldDriveAndConsumedRamp() async throws {
        let state = try await library()
        let track = tracks()[0]
        state.openMusic(.rehearsal,track: track,gatefold: true)
        let deck = try XCTUnwrap(state.musicWorkspace.page?.deck)
        XCTAssertTrue(deck.showSleeve)
        deck.fraction = GatefoldLayout.openFraction(dragDistance: 256,leafWidth: 512)
        let edge = GatefoldLayout.project(openFraction: deck.fraction,leafWidth: 512)
        XCTAssertTrue(edge.insideFaceVisible)
        XCTAssertEqual(edge.contactShadowOpacity,1,accuracy: 1e-9)
        deck.load(track,selection: nil)
        deck.adjust(1.2,end: false,duration: 6)
        deck.adjust(4.9,end: true,duration: 6)
        let controller = PracticeRampController()
        let tape = try controller.apply(.init(mode: .tape,rate: 1.12))
        XCTAssertEqual(tape.appliedPitchCents,1200*log2(1.12),accuracy: 1e-6)
        deck.drive = .init(mode: .lock,rate: 0.75,targetReferenceHz: 432)
        let ratios = try controller.apply(deck.drive)
        XCTAssertEqual(ratios.appliedPitchCents,-31.76665,accuracy: 0.001)
        try controller.arm(loop: deck.loop(track),plan: deck.training,track: track)
        XCTAssertTrue(controller.isArmed)
        XCTAssertEqual((0..<6).map { RehearsalMath.rate(pass: $0,plan: deck.training) },[0.75,0.8,0.85,0.9,0.95,1])
        controller.resetAll()
        XCTAssertEqual(controller.drive,.unity)
        XCTAssertFalse(controller.isArmed)
    }

    func testFlightPreviewCancelKeepAndLibrarySwitch() async throws {
        let state = try await library()
        let model = state.listeningFlight
        await model.prepare()
        let flight = try XCTUnwrap(model.flight)
        let pcm = try FlightPCM.decode(flight,index: 0,album: false)
        var weight: Float = 0
        let source = pcm.mix(start: 1024,count: 512,weight: &weight,target: 0,repeating: true)
        let switchBuffer = pcm.mix(start: 1536,count: 512,weight: &weight,target: 1,repeating: true)
        XCTAssertTrue(source.contains { abs($0) > 0.0001 })
        XCTAssertEqual(weight,1,accuracy: 1e-6)
        XCTAssertEqual(switchBuffer.last,pcm.b[4095])
        model.seconds = 2.1
        model.select(4)
        XCTAssertEqual(model.seconds,2.1)
        model.cancel()
        XCTAssertNil(model.flight)
        XCTAssertTrue(state.queueTrackIDs.isEmpty)
        let empty = try await state.database.fetchLibraryStats()
        let receipts = try await state.database.fetchAllFlightReceipts()
        XCTAssertEqual(empty.totalTracks,0)
        XCTAssertTrue(receipts.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: state.appDataDirectory.appendingPathComponent("DemoLibrary/Flight-v1").path))
        await model.prepare()
        let first = await model.keep()
        XCTAssertTrue(first,model.message ?? "")
        let firstReceipt = try XCTUnwrap(model.receipt)
        XCTAssertEqual(firstReceipt.trackIDs.count,7)
        let second = await model.keep()
        XCTAssertTrue(second)
        XCTAssertEqual(model.receipt?.entries,firstReceipt.entries)
        let kept = try await state.database.fetchTracks(ids: firstReceipt.trackIDs)
        XCTAssertEqual(Set(kept.map(\.album)).count,3)
        XCTAssertTrue(kept.allSatisfy { $0.playCount == 0 })
        let oldID = state.musicLibraryID
        state.openMusic(.map,track: kept.first)
        state.showsListeningFlight = true
        state.activeLibraryGeneration += 1
        XCTAssertNotEqual(state.musicLibraryID,oldID)
        XCTAssertTrue(state.musicWorkspace.stack.isEmpty)
        XCTAssertNil(model.flight)
        XCTAssertFalse(state.showsListeningFlight)
        XCTAssertFalse(state.privateListen.active)
    }

    func testMacFlightKeepRepairsDeletedOwnedSampleFileAndBoundedWorkspaceStack() async throws {
        let state = try await library()
        let model = state.listeningFlight
        await model.prepare()
        let keptFirst = await model.keep()
        XCTAssertTrue(keptFirst, model.message ?? "")
        let receipt = try XCTUnwrap(model.receipt)
        let firstEntry = try XCTUnwrap(receipt.entries.first)
        XCTAssertTrue(firstEntry.isOwnedCopy)
        XCTAssertTrue(FileManager.default.fileExists(atPath: firstEntry.filePath))

        // Delete the owned sample file on disk and re-run Keep -> must repair in place without error.
        try FileManager.default.removeItem(atPath: firstEntry.filePath)
        XCTAssertFalse(FileManager.default.fileExists(atPath: firstEntry.filePath))
        let repaired = await model.keep()
        XCTAssertTrue(repaired, model.message ?? "")
        XCTAssertTrue(FileManager.default.fileExists(atPath: firstEntry.filePath))
        XCTAssertEqual(model.receipt?.entries, receipt.entries)

        // Repeated workspace tab switching must deduplicate existing pages and stay bounded.
        let workspace = state.musicWorkspace
        let keptTracks = try await state.database.fetchTracks(ids: receipt.trackIDs)
        state.openMusic(.map, track: keptTracks.first)
        for _ in 0..<10 {
            workspace.navigate(.bench)
            workspace.navigate(.lines)
            workspace.navigate(.rehearsal)
            workspace.navigate(.map)
        }
        XCTAssertLessThanOrEqual(workspace.stack.count, 4)

        // Closing the workspace must restore non-unity practice drive back to unity.
        _ = try await state.playbackEngine.applyDrive(.init(mode: .lock, rate: 0.75, targetReferenceHz: 432))
        XCTAssertFalse(state.playbackEngine.effectivePracticeRatios.isUnity)
        workspace.close()
        for _ in 0..<50 where state.playbackEngine.practiceDrive != .unity {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(state.playbackEngine.practiceDrive, .unity)
        XCTAssertTrue(state.playbackEngine.effectivePracticeRatios.isUnity)
    }

    func testLeaseRejectsConcurrentOwnerAndStaleRelease() async throws {
        let state = try await library()
        let token = try await state.privateListen.acquire(state,owner: id(1))
        do {
            _ = try await state.privateListen.acquire(state,owner: id(2))
            XCTFail("Unexpected concurrent preview")
        } catch MusicWorkspaceError.busy {}
        state.privateListen.stop(owner: id(2))
        XCTAssertTrue(state.privateListen.active)
        state.privateListen.finish(token)
        XCTAssertFalse(state.privateListen.active)
    }

    private func capture(_ bench: HoldInstrument,track: UUID,impulse: Bool) throws {
        let fft = RidgeFFT(sampleRate: 48000)
        let length = fft.size+47*fft.hop
        let center = 28*fft.hop+fft.size/2
        var samples = [Float](repeating: 0,count: length)
        if impulse { samples[center] = 1 }
        else {
            for i in samples.indices {
                let t = Double(i-center)/48000
                let phase = 2*Double.pi*375*t
                let tone = 0.46*sin(phase)+0.16*sin(phase*2)+0.085*sin(phase*4)
                let burst = t >= 0 ? 0.29*exp(-t*21)*sin(phase*13) : 0
                samples[i] = Float(tone+burst)
            }
        }
        var rows = [[Float]](), times = [Double]()
        for i in (0..<48).reversed() {
            let start = i*fft.hop
            rows.append(fft.magnitudesDB(Array(samples[start..<start+fft.size])))
            times.append(Double(start+fft.size/2)/48000)
        }
        let scope = Array(samples[(center-240)..<(center+240)])
        let trigger = scope.withUnsafeBufferPointer { TriggerDetector.crossing($0) }
        let slice = BenchSlice(epoch: 1,startOutputFrame: 0,frameCount: length,sampleRate: 48000,trackID: track,
                               mediaStartSeconds: 1,mediaEndSeconds: 1+Double(length)/48000)
        bench.held = slice
        bench.frame = BenchFrame(frameID: 1,epoch: 1,outputFrameIndex: UInt64(center),sampleRate: 48000,source: .left,
            triggerLocked: trigger != nil,triggerCrossingOffset: trigger,scopeSamples: scope,fftMagnitudesDB: rows[19],
            fftSize: fft.size,fftBinSpacingHz: fft.binSpacingHz,waterfallRidges: rows,ridgeTimestamps: times,slice: slice)
        bench.settings.source = .left
        bench.difference = impulse
        bench.lever = impulse ? .dry : nil
        bench.row = 41
        bench.cursor = 0.92*log(1500.0/20)/log(1000.0)+0.08*41/47
        bench.a = bench.reading
        bench.row = 19
        bench.cursor = 0.92*log(4875.0/20)/log(1000.0)+0.08*19/47
        bench.b = bench.reading
        if impulse { bench.a = nil; bench.b = nil }
    }

    /// Inject 10,000 measured PCM windows. Keep the missing station out of
    /// automation while including its measurements in the contour density.
    private func relief(_ drawing: MapDrawing) throws -> UUID {
        let analyzer = SonicAnalysisEngine()
        var rows = [MapRow]()
        let stroke: [SIMD2<Float>] = [[0.18,0.82],[0.18,0.18],[0.82,0.18],[0.82,0.82]]
        for i in 0..<10000 {
            let j = i%12
            let s = 1.92*Double(j)/11
            let x0 = min(0.82,max(0.18,0.18+s-0.64))
            let y0 = max(0.18,abs(0.96-s)-0.14)
            let angle = Double(i)*2.399963229728653
            let r = 0.126*pow(Double((i*37)%997)/997,1.8)
            let x = i < 2 ? 0.1+Double(i)*0.8 : 0.5+(x0-0.5+r*cos(angle))*0.8/0.92
            let y = i < 2 ? x : 0.5+(y0-0.5+r*sin(angle))*0.8/0.92
            let omega = 2*Double.pi*Double(Int((x*512).rounded()))/2048
            let pcm = (0..<2048).map { Float(y*sin(omega*Double($0))) }
            let result = analyzer.analyzePCM(interleavedSamples: pcm,channels: 1,sampleRate: 48000)
            let rms = sqrt(pcm.reduce(0.0) { $0+Double($1)*Double($1) }/Double(pcm.count))
            rows.append(.init(trackID: id(i+100),vector: result.vector,isSkippedInAutomation: j == 5,
                centroidHz: result.spectralCentroidHz,brightnessProxy: result.spectralCentroidHz/12000,
                energyProxy: rms*sqrt(2),artistKey: "Studio \(j+1)"))
        }
        let map = try SoundMapBuilder.buildLiteralBrightnessEnergy(rows)
        drawing.map = map
        drawing.literal = true
        drawing.stroke = stroke
        drawing.count = 12
        let first = try XCTUnwrap(drawing.nearest(stroke[0],tolerance: 0.05))
        let last = try XCTUnwrap(drawing.nearest(stroke[3],tolerance: 0.05))
        drawing.pins = [0:first,11:last]
        let solution = try PencilRoute.solve(stroke: stroke,stops: 12,pins: drawing.pins,in: map,corridorRadius: 0.036)
        drawing.solution = solution
        drawing.draft = solution.draft
        drawing.zoom = 1.18
        for stop in solution.stops {
            if let id = stop.trackID { drawing.titles[id] = "Étude \(stop.stationIndex+1)" }
        }
        XCTAssertEqual(solution.holeIndices,[5])
        XCTAssertEqual(map.coverage.measuredCount,10000)
        XCTAssertEqual(map.cellCounts.reduce(0,+),10000)
        XCTAssertEqual(map.gridDimension,128)
        XCTAssertFalse(map.contours.isEmpty)
        return try XCTUnwrap(solution.stops[8].trackID)
    }

    private func booklet(_ pack: ListeningFlight,at directory: URL) throws -> NSImage {
        let pdf = PDFDocument()
        for i in 0..<2 {
            let track = pack.tracks[i]
            let sleeve = try XCTUnwrap(pack.artwork[pack.catalogue[i].artworkHash].flatMap { NSImage(data: $0) })
            let content = VStack(alignment: .leading,spacing: 18) {
                Text(track.catalogNumber ?? "").font(.system(size: 16,design: .monospaced))
                Text(track.displayTitle).font(.system(size: 38,weight: .semibold,design: .serif))
                Divider()
                HStack {
                    Image(nsImage: sleeve).resizable().frame(width: 136,height: 136)
                    Text(track.artistDisplay).font(.title3)
                }
                Text(track.comment ?? "").font(.body)
                if let envelope = pack.envelopes[track.id] {
                    MusicSpectrum(envelope: envelope,dark: false).frame(height: 64)
                }
                Spacer()
                Text("\(i+1)   /   2")
            }.padding(32).frame(width: 460,height: 550).foregroundStyle(Color.black).background(Color.white)
            let renderer = ImageRenderer(content: content)
            renderer.scale = 2
            let image = try XCTUnwrap(renderer.nsImage)
            pdf.insert(try XCTUnwrap(PDFPage(image: image)),at: i)
        }
        let url = directory.appendingPathComponent("Booklet.pdf")
        XCTAssertTrue(pdf.write(to: url))
        let saved = try XCTUnwrap(PDFDocument(url: url))
        XCTAssertEqual(saved.pageCount,2)
        return try XCTUnwrap(saved.page(at: 0)).thumbnail(of: CGSize(width: 1100,height: 1300),for: .mediaBox)
    }

    func testWaveMRetinaRenders() async throws {
        let env = ProcessInfo.processInfo.environment
        guard env["SONOKEEP_WRITE_RENDERS"] == "1" else { throw XCTSkip("Set SONOKEEP_WRITE_RENDERS=1") }
        _ = NSApplication.shared
        let output = URL(fileURLWithPath: env["SONOKEEP_M_RENDERS_DIR"] ?? "/tmp/sonokeep-m-renders/")
        try FileManager.default.createDirectory(at: output,withIntermediateDirectories: true)
        let state = try await library()
        let workspace = state.musicWorkspace
        var images = [[String:Any]]()
        let pack = try await ListeningFlightPack.load()
        let original = pack.tracks[0]
        let art = try XCTUnwrap(pack.artwork[pack.catalogue[0].artworkHash].flatMap { NSImage(data: $0) })

        func open(_ surface: MusicSurface,_ item: Track) throws -> MusicPage {
            workspace.close()
            state.openMusic(surface,track: item)
            let page = try XCTUnwrap(workspace.page)
            page.track = item
            page.art = art
            return page
        }

        func render(_ name: String,_ width: CGFloat,_ height: CGFloat,_ dark: Bool,metrics: [String:Any]) throws {
            let view = MusicWorkspaceView(workspace: workspace)
                .environmentObject(state).environment(\.colorScheme,dark ? .dark : .light)
                .environment(\.displayScale,2).environment(\.locale,Locale(identifier: "en_US"))
                .environment(\.timeZone,TimeZone(secondsFromGMT: 0)!)
                .frame(width: width,height: height)
                .background(WaveKReferencePalette.resolved(isDark: dark).instrumentPaper.color)
            let hosting = NSHostingView(rootView: view)
            hosting.frame = NSRect(x: 0,y: 0,width: width,height: height)
            hosting.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            let window = NSWindow(
                contentRect: NSRect(x: 0,y: 0,width: width,height: height),
                styleMask: [.borderless],
                backing: .buffered,
                defer: false
            )
            window.appearance = hosting.appearance
            window.contentView = hosting
            hosting.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            hosting.layoutSubtreeIfNeeded()
            let pxW = Int(width * 2)
            let pxH = Int(height * 2)
            let rep = try XCTUnwrap(NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: pxW,
                pixelsHigh: pxH,
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .calibratedRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            ))
            rep.size = NSSize(width: width,height: height)
            hosting.cacheDisplay(in: hosting.bounds,to: rep)
            let image = try XCTUnwrap(rep.cgImage)
            XCTAssertEqual(image.width,pxW)
            XCTAssertEqual(image.height,pxH)
            let encoded = NSMutableData()
            let color = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
            let context = try XCTUnwrap(CGContext(data: nil,width: image.width,height: image.height,bitsPerComponent: 8,
                bytesPerRow: 0,space: color,bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
            context.draw(image,in: CGRect(x: 0,y: 0,width: width*2,height: height*2))
            let destination = try XCTUnwrap(CGImageDestinationCreateWithData(encoded,UTType.png.identifier as CFString,1,nil))
            CGImageDestinationAddImage(destination,try XCTUnwrap(context.makeImage()),nil)
            XCTAssertTrue(CGImageDestinationFinalize(destination))
            XCTAssertGreaterThan(encoded.length,4000)
            try (encoded as Data).write(to: output.appendingPathComponent(name),options: .atomic)
            let selected = try XCTUnwrap(workspace.page?.selection)
            images.append(["filename":name,"points":[width,height],"pixels":[image.width,image.height],"scale":2,
                           "appearance":dark ? "dark":"light","windowIndex":images.count,"trackID":selected.trackID.uuidString,
                           "libraryID":selected.libraryID.uuidString,"measurements":metrics])
        }

        let mapPage = try open(.map,original)
        let selected = try relief(mapPage.drawing)
        workspace.select(selected)
        var study = original
        study.id = selected
        study.title = "Étude 9"
        study.artists = ["Studio 9"]
        mapPage.track = study
        let map = try XCTUnwrap(mapPage.drawing.map)
        try render("m_01_sound_map.png",1280,800,false,metrics: [
            "contours":map.contours.map(\.level),"grid":map.gridDimension,"measured":map.coverage.measuredCount,
            "pins":[0,11],"holes":mapPage.drawing.solution?.holeIndices ?? [],"route":mapPage.drawing.draft.orderedIDs.map(\.uuidString)])
        let bench = try open(.bench,original).bench
        try capture(bench,track: original.id,impulse: false)
        let readingA = try XCTUnwrap(bench.a)
        let readingB = try XCTUnwrap(bench.b)
        try render("m_02_hold.png",1180,780,true,metrics: ["sampleRate":48000,"ridges":48,"pins":[readingA.seconds,readingB.seconds],
            "window":bench.row,"deltaHz":readingB.hz-readingA.hz,"deltaDB":readingB.db-readingA.db])
        try capture(bench,track: original.id,impulse: true)
        let impulse = CrossfeedDifference.impulse(preset: .default,sampleRate: 48000)
        XCTAssertGreaterThan(impulse.crossed.map(abs).max() ?? 0,0.001)
        let delay = CrossfeedDifference.response(preset: .default,sampleRate: 48000,frequencyHz: 100).delaySamples
        try render("m_03_difference.png",1080,680,false,metrics: ["sampleRate":48000,"delaySamples":delay,"window":bench.row])
        let response = try await thread(state.database)
        let lines = try open(.lines,tracks()[1]).lines
        lines.start = "Nila"; lines.target = "Sol"; lines.strict = false
        lines.install(response)
        lines.move(1)
        let plan = try XCTUnwrap(lines.plan)
        XCTAssertEqual(plan.lanes.count,4)
        XCTAssertTrue(plan.hasUndatedBay)
        try render("m_04_session_lines.png",1280,760,false,metrics: ["lanes":plan.lanes.count,"bridges":plan.bridges.count,
            "witnesses":lines.witnesses.orderedIDs.map(\.uuidString),"markers":plan.stops.map(\.marker.rawValue)])
        let deckPage = try open(.rehearsal,original)
        let deck = deckPage.deck
        deck.load(original,selection: nil)
        deck.a = 1.125; deck.b = 4.625; deck.position = 2.875
        deckPage.selection = MusicSelection(libraryID: workspace.libraryID,trackID: original.id,mediaRange: deck.a..<deck.b)
        deck.waveform = pack.envelopes[original.id]
        deck.name = "Morning Light"
        deck.loops = [deck.loop(original)]
        deck.pass = 2
        deck.drive = .init(mode: .lock,rate: RehearsalMath.rate(pass: 2,plan: deck.training),targetReferenceHz: 432)
        deck.applied = try RehearsalMath.ratios(for: deck.drive)
        try render("m_05_rehearsal.png",1200,760,true,metrics: ["loop":[deck.a,deck.b],"pass":3,"rate":deck.drive.rate,
            "cents":try XCTUnwrap(deck.applied).appliedPitchCents])
        deck.showSleeve = true
        deck.fraction = 1
        deck.album = Array(pack.tracks.prefix(4))
        deck.selectedCredit = original.primaryArtist
        deck.leaf = 1
        deck.bookletImage = try booklet(pack,at: state.appDataDirectory)
        deck.editions = [.init(id: id(810),albumKey: AlbumGrouper.canonicalAlbumKey(for: original),artist: original.primaryArtist,
                               title: original.album,format: .cd,catalogNumber: original.catalogNumber)]
        try render("m_06_gatefold.png",1360,860,false,metrics: ["page":1,"pages":2,"fraction":deck.fraction,
            "accession":id(810).uuidString])
        let manifest: [String:Any] = ["renders":images,"scale":2,"locale":"en","timeZone":"UTC",
            "build":Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "SwiftPM",
            "fixture":"ListeningFlight-v\(pack.revision)","date":"2026-12-01T00:00:00Z"]
        try JSONSerialization.data(withJSONObject: manifest,options: [.prettyPrinted,.sortedKeys])
            .write(to: output.appendingPathComponent("manifest.json"),options: .atomic)
    }
}
