// Eave Subtitles MAIN-world injection.
//
// Runs in the page's own JavaScript world, where the extension's isolated
// content script cannot go. Two jobs, both about reading caption *data*
// instead of caption rendering, which is what keeps subtitles flowing while
// the window is fully occluded and Chrome has frozen the page's rendering:
//
//  1. YouTube: discover the player's caption tracks (ytInitialPlayerResponse)
//     and hand their timedtext URLs to the content script, which fetches the
//     whole track and matches lines against video.currentTime locally.
//  2. Every site: capture subtitle payloads the player itself loads
//     (Bilibili's aisubtitle JSON and friends) by wrapping fetch/XHR. The
//     player performs any signed/authenticated request on the viewer's
//     behalf; we only keep the response bytes.
//
// MAIN-world scripts cannot use chrome.* APIs, so everything crosses back to
// the content script as CustomEvents on window.

(() => {
  if (window.__eaveMainInjected) return;
  window.__eaveMainInjected = true;

  const SUBTITLE_URL = /(aisubtitle|subtitle|timedtext)/i;

  function emit(name, detail) {
    window.dispatchEvent(new CustomEvent(name, { detail }));
  }

  // --- subtitle payload capture (fetch) -----------------------------------

  const origFetch = window.fetch;
  if (origFetch) {
    window.fetch = function (...args) {
      const promise = origFetch.apply(this, args);
      try {
        const input = args[0];
        const url = typeof input === 'string' ? input : (input && input.url) || '';
        if (SUBTITLE_URL.test(url)) {
          promise.then((response) => {
            // Timedtext usually comes back as srv3 XML; JSON formats (json3,
            // Bilibili's aisubtitle) parse here, XML falls through as text.
            response.clone().json().then((data) => {
              emit('eave-subtitle-data', data);
            }).catch(() => {
              response.clone().text().then((text) => {
                emit('eave-subtitle-data', text);
              }).catch(() => {});
            });
          }).catch(() => {});
        }
      } catch (e) {
        // Never let capture break the page's own request.
      }
      return promise;
    };
  }

  // --- subtitle payload capture (XHR) --------------------------------------

  const origOpen = XMLHttpRequest.prototype.open;
  XMLHttpRequest.prototype.open = function (method, url, ...rest) {
    this.__eaveUrl = String(url || '');
    return origOpen.call(this, method, url, ...rest);
  };
  const origSend = XMLHttpRequest.prototype.send;
  XMLHttpRequest.prototype.send = function (...args) {
    if (SUBTITLE_URL.test(this.__eaveUrl || '')) {
      this.addEventListener('load', () => {
        try {
          emit('eave-subtitle-data', JSON.parse(this.responseText));
        } catch (e) {
          emit('eave-subtitle-data', this.responseText);
        }
      });
    }
    return origSend.apply(this, args);
  };

  // --- YouTube caption track discovery -------------------------------------

  function youTubeTracks() {
    const response = window.ytInitialPlayerResponse;
    const renderer = response && response.captions && response.captions.playerCaptionsTracklistRenderer;
    const tracks = renderer && renderer.captionTracks;
    if (!tracks || !tracks.length) return null;
    return {
      site: 'youtube',
      tracks: tracks.map((track) => ({
        baseUrl: track.baseUrl,
        lang: track.languageCode || '',
        kind: track.kind || '',
      })),
    };
  }

  function pushTracks() {
    const payload = youTubeTracks();
    if (payload) emit('eave-caption-tracks', payload);
  }

  window.addEventListener('eave-request-tracks', pushTracks);

  // YouTube is an SPA: yt-navigate-finish marks a completed in-page
  // navigation, after which the player response for the new video is set.
  window.addEventListener('yt-navigate-finish', () => {
    setTimeout(pushTracks, 1500);
  });

  // On a cold watch-page load the player response lands shortly after
  // document_start, where this script runs. Poll briefly for it.
  let attempts = 0;
  const discover = setInterval(() => {
    attempts += 1;
    pushTracks();
    if (attempts >= 20) clearInterval(discover);
  }, 1000);
})();
