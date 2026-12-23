import Foundation

/// JavaScript the engine injects into pages. Kept small and idempotent.
enum PageScripts {
    /// JSON-encodes a Swift string as a JS string literal.
    static func literal(_ value: String) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: [value])) ?? Data("[\"\"]".utf8)
        let array = String(bytes: data, encoding: .utf8) ?? "[\"\"]"
        return String(array.dropFirst().dropLast())
    }

    /// Adds a <style id=…> now or as soon as the document has an element.
    static func insertStyle(id: String, css: String) -> String {
        """
        (() => {
          const id = \(literal(id)), css = \(literal(css));
          const add = () => {
            if (document.getElementById(id)) return true;
            const root = document.head || document.documentElement;
            if (!root) return false;
            const style = document.createElement('style');
            style.id = id;
            style.textContent = css;
            root.appendChild(style);
            return true;
          };
          if (!add()) new MutationObserver((_, o) => { if (add()) o.disconnect(); })
            .observe(document, { childList: true, subtree: true });
        })();
        """
    }

    static func removeStyle(id: String) -> String {
        "document.getElementById(\(literal(id)))?.remove();"
    }

    /// Reports media state as console.debug(token + JSON) whenever it changes. Runs in the main world
    /// so it can patch `HTMLMediaElement.play` (detached `new Audio()`) and `AudioNode.connect` (real-time
    /// Web Audio only; `OfflineAudioContext` is silent and never counts as audible);
    /// each report carries a per-frame id and whether it comes from the top frame.
    static func mediaMonitor(token: String) -> String {
        """
        (() => {
          if (window.__ksMedia) { window.__ksMedia(); return; }
          const token = \(literal(token));
          const frame = Math.random().toString(36).slice(2);
          const top = window === window.top;
          const events = ['play', 'playing', 'pause', 'ended', 'volumechange', 'emptied', 'loadeddata'];
          const tracked = new Set();
          const contexts = new Set();
          let last = '', queued = false;
          const schedule = () => {
            if (queued) return;
            queued = true;
            queueMicrotask(() => { queued = false; report(); });
          };
          const report = (force) => {
            for (const m of tracked) if (!m.isConnected && (m.paused || m.ended)) tracked.delete(m);
            const media = new Set([...document.querySelectorAll('video, audio'), ...tracked]);
            const playing = [...media].filter(m => !m.paused && !m.ended && m.readyState > 2);
            const webAudio = [...contexts].some(c => c.state === 'running');
            const audible = webAudio || playing.some(m => !m.muted && m.volume > 0);
            const video = playing.some(m => m instanceof HTMLVideoElement && m.videoWidth > 0);
            const md = top && navigator.mediaSession && navigator.mediaSession.metadata;
            const session = md ? { title: md.title || '', artist: md.artist || '', album: md.album || '',
              artwork: (md.artwork && md.artwork[0] && md.artwork[0].src) || '' } : null;
            const json = JSON.stringify({ frame, top, audible, video, playing: playing.length > 0, session });
            if (force === true || json !== last) { last = json; console.debug(token + json); }
          };
          \(mediaPatches)
          window.__ksMedia = report;
          for (const t of events) document.addEventListener(t, schedule, true);
          document.addEventListener('leavepictureinpicture',
            () => console.debug(token + JSON.stringify({ pictureInPictureLeft: true })), true);
          window.addEventListener('pagehide', () => console.debug(token + JSON.stringify(
            { frame, top, audible: false, video: false, playing: false, session: null })), true);
          window.addEventListener('pageshow', (event) => { if (event.persisted) report(true); }, true);
          report(true);
        })();
        """
    }

    /// Part of `mediaMonitor`: tracks media that called `play()` (in the DOM or detached) and every
    /// real-time `AudioContext` with a node connected to its destination (`OfflineAudioContext` renders
    /// silently into a buffer, e.g. for fingerprinting, and is ignored). Falls back to the DOM scan if
    /// patching fails.
    private static let mediaPatches = """
        try {
          const play = HTMLMediaElement.prototype.play;
          HTMLMediaElement.prototype.play = function (...args) {
            if (!tracked.has(this)) {
              tracked.add(this);
              for (const t of events) this.addEventListener(t, schedule);
            }
            const result = play.apply(this, args);
            schedule();
            return result;
          };
          const connect = AudioNode.prototype.connect;
          AudioNode.prototype.connect = function (target, ...rest) {
            const result = connect.call(this, target, ...rest);
            const realtime = typeof AudioContext === 'function' && this.context instanceof AudioContext;
            if (realtime && target instanceof AudioDestinationNode && !contexts.has(this.context)) {
              contexts.add(this.context);
              this.context.addEventListener('statechange', schedule);
              schedule();
            }
            return result;
          };
        } catch (_) {}
        """

    /// Toggles picture-in-picture for the largest playing (or any) video.
    static let togglePictureInPicture = """
        (async () => {
          if (document.pictureInPictureElement) { await document.exitPictureInPicture(); return 'exited'; }
          const videos = [...document.querySelectorAll('video')]
            .sort((a, b) => (b.clientWidth * b.clientHeight) - (a.clientWidth * a.clientHeight));
          const video = videos.find(v => !v.paused) || videos[0];
          if (!video) throw new Error('no video on the page');
          video.removeAttribute('disablepictureinpicture');
          await video.requestPictureInPicture();
          return 'entered';
        })()
        """
}
