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

    /// Reports media state as console.debug(token + JSON) whenever it changes.
    static func mediaMonitor(token: String) -> String {
        """
        (() => {
          if (window.__ksMedia) { window.__ksMedia(); return; }
          const token = \(literal(token));
          let last = '';
          const report = () => {
            const media = [...document.querySelectorAll('video, audio')];
            const playing = media.filter(m => !m.paused && !m.ended && m.readyState > 2);
            const audible = playing.some(m => !m.muted && m.volume > 0);
            const video = playing.some(m => m instanceof HTMLVideoElement && m.videoWidth > 0);
            const md = navigator.mediaSession && navigator.mediaSession.metadata;
            const session = md ? { title: md.title || '', artist: md.artist || '', album: md.album || '',
              artwork: (md.artwork && md.artwork[0] && md.artwork[0].src) || '' } : null;
            const json = JSON.stringify({ audible, video, playing: playing.length > 0, session });
            if (json !== last) { last = json; console.debug(token + json); }
          };
          window.__ksMedia = report;
          for (const type of ['play', 'playing', 'pause', 'ended', 'volumechange', 'emptied', 'loadeddata'])
            document.addEventListener(type, report, true);
          document.addEventListener('leavepictureinpicture',
            () => console.debug(token + JSON.stringify({ pictureInPictureLeft: true })), true);
          report();
        })();
        """
    }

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
