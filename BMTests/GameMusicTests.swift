import XCTest
import AVFoundation
@testable import BM

final class GameMusicTests:XCTestCase {
    func testFourPackagedTracksDecodeAsIndependentLoopingCues() throws {
        var signatures=Set<Data>()
        for track in GameMusicTrack.allCases {
            let data=try XCTUnwrap(track.data());XCTAssertGreaterThan(data.count,500_000)
            signatures.insert(data)
            let player=try AVAudioPlayer(data:data)
            XCTAssertGreaterThanOrEqual(player.duration,59.9);XCTAssertLessThan(player.duration,60.2)
            XCTAssertEqual(player.numberOfChannels,2)
            player.numberOfLoops = -1;XCTAssertEqual(player.numberOfLoops,-1)
        }
        XCTAssertEqual(signatures.count,4)
    }
    func testTopmostContextSilencesGameplayAndRestoresPreviousScreen() {
        var route=GameMusicRouting()
        let root=UUID(),home=UUID(),game=UUID(),training=UUID()
        route.set(root,track:.menu,priority:10);XCTAssertEqual(route.track,.menu)
        route.set(home,track:.home,priority:20);XCTAssertEqual(route.track,.home)
        route.set(game,track:nil,priority:100);XCTAssertNil(route.track)
        route.set(home,track:.matchReady,priority:20);XCTAssertNil(route.track)
        route.remove(game);XCTAssertEqual(route.track,.matchReady)
        route.set(training,track:.trainingReady,priority:80);XCTAssertEqual(route.track,.trainingReady)
        route.set(training,track:nil,priority:80);XCTAssertNil(route.track)
        route.remove(training);route.remove(home);XCTAssertEqual(route.track,.menu)
        route.remove(root);XCTAssertNil(route.track)
    }
    @MainActor func testMusicVolumeDefaultAndLimitsAreSeparateFromEffects() {
        XCTAssertEqual(GameMusic.volume(nil),0.35);XCTAssertEqual(GameMusic.volume(.nan),0.35)
        XCTAssertEqual(GameMusic.volume(-1),0);XCTAssertEqual(GameMusic.volume(2),1)
        XCTAssertEqual(GameSound.volume(nil),0.9)
    }
}
