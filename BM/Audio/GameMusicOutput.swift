import AVFoundation

/// 음악 디코딩은 효과음 대기열과 분리해 첫 타격·포구를 지연시키지 않는다.
final class GameMusicOutput: @unchecked Sendable {
    private let queue=DispatchQueue(label:"dev.bm.music",qos:.utility)
    private var track:GameMusicTrack?
    private var player:AVAudioPlayer?
    private var fading:AVAudioPlayer?
    private var trace:[[String:String]]=[]
    func update(track:GameMusicTrack?,volume:Float,enabled:Bool) {
        queue.async {
            guard enabled else {self.pauseOnQueue();self.record("disabled");return}
            guard let track else {self.pauseOnQueue();self.record("context-silent");return}
            if self.track == track,let player=self.player {
                player.volume=volume
                if !player.isPlaying {player.play()}
                self.record("continued");return
            }
            self.fading?.stop();self.fading=self.player
            self.fading?.setVolume(0,fadeDuration:0.2)
            if let old=self.fading {self.queue.asyncAfter(deadline:.now()+0.22) {old.stop()}}
            self.player=nil;self.track=nil
            do {
                let session=AVAudioSession.sharedInstance()
                try session.setCategory(.ambient,mode:.default,options:[.mixWithOthers]);try session.setActive(true)
                guard let data=track.data() else {self.record("missing-asset");return}
                let player=try AVAudioPlayer(data:data)
                player.numberOfLoops = -1;player.volume=0;player.prepareToPlay()
                self.player=player;self.track=track
                player.play();player.setVolume(volume,fadeDuration:0.3);self.record("started")
            } catch {self.record("audio-unavailable")}
        }
    }
    func pause(invalidate:Bool=false) {queue.async {
        self.pauseOnQueue()
        if invalidate {self.player=nil;self.track=nil}
        self.record("paused")
    }}
    private func pauseOnQueue() {player?.pause();fading?.stop();fading=nil}
    private func record(_ event:String) {
        #if DEBUG
        guard ProcessInfo.processInfo.arguments.contains("-qa-audio-trace") else {return}
        trace.append(["event":event,"track":track?.rawValue ?? "none","playing":String(player?.isPlaying ?? false),
            "position":String(player?.currentTime ?? 0),"duration":String(player?.duration ?? 0),"volume":String(player?.volume ?? 0),
            "loops":String(player?.numberOfLoops ?? 0),"uptime":String(ProcessInfo.processInfo.systemUptime)])
        if let data=try? JSONEncoder().encode(trace) {try? data.write(to:FileManager.default.temporaryDirectory.appendingPathComponent("qa-music-trace.json"),options:.atomic)}
        #endif
    }
}
