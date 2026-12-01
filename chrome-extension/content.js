// Eave Subtitles content script.
//
// Reads the subtitle line the page is currently rendering for its video and
// hands it to the background service worker, which forwards it to Eave over
// native messaging. Playback itself is never touched: every read here is a
// passive DOM/textTracks read.

(() => {
  if (window.__eaveSubtitles) return;
  window.__eaveSubtitles = true;

  const TICK_MS = 400;
  // While the line stays the same it is resent at this pace so Eave can tell
  // "same caption still on screen" apart from "bridge went quiet" without the
  // page having to change at all.
  const HEARTBEAT_MS = 2000;

  // Players that draw captions into their own DOM. Checked before the generic
  // WebVTT textTracks pass, because these DOM captions are what the viewer
  // actually sees and site CC sometimes ships alongside a disabled track.
  const SITE_SELECTORS = [
    { name: 'bilibili', sels: ['.bpx-player-subtitle-text', '.bilibili-player-video-subtitle-text'] },
    { name: 'youtube', sels: ['.ytp-caption-segment'] },
    { name: 'netflix', sels: ['.player-timedtext-text'] },
  ];

  // Containers that exist exactly while a player is rendering captions.
  // Their absence with no live track is how "the viewer turned CC off" is
  // told apart from "this line just ended".
  const CAPTION_CONTAINERS = [
    '.ytp-caption-window-container',
    '.bpx-player-subtitle',
    '.player-timedtext',
  ];

  let lastText = null;
  let lastSentAt = 0;
  let observedCaptionNode = null;
  let mutationTickQueued = false;

  // Timer throttling in background tabs can stretch the polling interval to
  // seconds or minutes, but DOM mutations still notify observers promptly.
  // Watching the caption container directly is what keeps background updates
  // close to real time.
  const captionObserver = new MutationObserver(() => {
    if (mutationTickQueued) return;
    mutationTickQueued = true;
    queueMicrotask(() => {
      mutationTickQueued = false;
      tick();
    });
  });

  function ensureCaptionObserver() {
    const container = document.querySelector(CAPTION_CONTAINERS.join(','));
    if (container && container !== observedCaptionNode) {
      captionObserver.disconnect();
      captionObserver.observe(container, { childList: true, subtree: true, characterData: true });
      observedCaptionNode = container;
    } else if (!container && observedCaptionNode) {
      captionObserver.disconnect();
      observedCaptionNode = null;
    }
  }

  // --- caption timelines (render-independent) ------------------------------
  //
  // A caption *track* held locally and matched against video.currentTime
  // keeps working while the window is fully occluded, where the page's
  // rendering is frozen and DOM readers would return the same stale line
  // forever. `video.timeupdate` media events keep firing for playing media
  // in hidden pages, so they drive the matching -- timers cannot be relied
  // on there. Track data comes from the MAIN-world script: YouTube's
  // player response for the timedtext URL, and any subtitle JSON the player
  // itself fetches (Bilibili's AI/CC subtitles among others).

  let captionTimeline = null; // [{start, end, text}], sorted by start
  let timelineStore = new Map(); // dedupe key -> cue; captures merge, tracks replace
  let timelineVideoKey = '';

  function mergeTimeline(cues) {
    for (const cue of cues) {
      timelineStore.set(Math.round(cue.start * 1000) + '|' + cue.text, cue);
    }
    captionTimeline = Array.from(timelineStore.values()).sort((a, b) => a.start - b.start);
  }

  function replaceTimeline(cues) {
    timelineStore = new Map();
    mergeTimeline(cues);
  }

  window.addEventListener('eave-caption-tracks', (event) => {
    const detail = event.detail || {};
    if (detail.site !== 'youtube' || !Array.isArray(detail.tracks) || detail.tracks.length === 0) return;
    loadYouTubeTimeline(detail.tracks);
  });

  window.addEventListener('eave-subtitle-data', (event) => {
    const detail = event.detail;
    if (typeof detail === 'string') {
      // srv3 XML the web player fetched for itself (carries the valid bot
      // token). These arrive as rolling windows, so merge rather than replace.
      const cues = parseSrv3Xml(detail);
      if (cues && cues.length) mergeTimeline(cues);
      return;
    }
    const body = detail && (detail.body
      || (detail.data && detail.data.body)
      || (Array.isArray(detail.subtitles) && detail.subtitles[0] && detail.subtitles[0].body));
    if (body) {
      const cues = parseBilibiliBody(body);
      if (cues && cues.length) replaceTimeline(cues);
      return;
    }
    if (detail && Array.isArray(detail.events)) {
      const cues = cuesFromJson3(detail);
      if (cues.length) mergeTimeline(cues);
    }
  });

  function loadYouTubeTimeline(tracks) {
    // Track discovery fires repeatedly (retry loop, SPA navigations). A push
    // for the video whose timeline already holds captured cues must not wipe
    // it -- the wipe+refetch loses the capture and the guarded track fetch
    // cannot rebuild it.
    const videoId = new URLSearchParams(location.search).get('v') || '';
    const alreadyBuilt = videoId !== ''
      && videoId === timelineVideoKey
      && captionTimeline !== null
      && captionTimeline.length > 0;
    if (alreadyBuilt) return;

    // A new track list means a new video: stale cues from the previous one
    // would pollute the merge store.
    if (videoId !== timelineVideoKey) {
      timelineVideoKey = videoId;
      replaceTimeline([]);
    }

    // Human-uploaded tracks first; auto-generated (asr) as fallback.
    const track = tracks.find((candidate) => candidate.kind !== 'asr') || tracks[0];
    if (!track || !track.baseUrl) return;
    fetchTimedtext(track.baseUrl).then((cues) => {
      if (cues && cues.length) {
        replaceTimeline(cues);
        return;
      }
      // The web player's timedtext URLs are frequently bot-guarded and come
      // back empty. The innertube player API asked with a mobile client
      // identity (the route yt-dlp uses) returns unguarded track URLs.
      if (!videoId) return;
      fetchTimedtextViaInnertube(videoId).then((recovered) => {
        if (recovered && recovered.length) replaceTimeline(recovered);
      });
    });
  }

  function cuesFromJson3(json) {
    return (json.events || [])
      .filter((line) => line.segs && line.segs.length && typeof line.tStartMs === 'number')
      .map((line) => ({
        start: line.tStartMs / 1000,
        end: (line.tStartMs + (line.dDurationMs || 0)) / 1000,
        text: line.segs.map((seg) => seg.utf8 || '').join('').replace(/\s+/g, ' ').trim(),
      }))
      .filter((cue) => cue.text);
  }

  function fetchTimedtext(baseUrl) {
    return fetch(baseUrl + '&fmt=json3')
      .then((response) => (response.ok ? response.json() : Promise.reject(new Error('http ' + response.status))))
      .then((json) => {
        const cues = cuesFromJson3(json);
        // An empty events list IS a fetched-but-guarded answer, not a miss.
        return cues.length ? cues : null;
      })
      .catch(() => null);
  }

  async function fetchTimedtextViaInnertube(videoId) {
    const clients = [
      { clientName: 'ANDROID', clientVersion: '19.44.41', androidSdkVersion: 34 },
      { clientName: 'IOS', clientVersion: '19.45.4', deviceModel: 'iPhone16,2' },
    ];
    for (const client of clients) {
      try {
        const response = await fetch('https://www.youtube.com/youtubei/v1/player?prettyPrint=false', {
          method: 'POST',
          headers: { 'Content-Type': 'application/json' },
          body: JSON.stringify({
            videoId,
            contentCheckOk: true,
            racyCheckOk: true,
            context: { client: { ...client, hl: 'en', gl: 'US' } },
          }),
        });
        if (!response.ok) continue;
        const json = await response.json();
        const renderer = json && json.captions && json.captions.playerCaptionsTracklistRenderer;
        const innertubeTracks = renderer && renderer.captionTracks;
        if (!innertubeTracks || !innertubeTracks.length) continue;
        const track = innertubeTracks.find((candidate) => candidate.kind !== 'asr') || innertubeTracks[0];
        const cues = await fetchTimedtext(track.baseUrl);
        if (cues && cues.length) return cues;
      } catch (e) {
        // Try the next client identity.
      }
    }
    return null;
  }

  function parseBilibiliBody(body) {
    if (!Array.isArray(body)) return null;
    const cues = body
      .filter((cue) => typeof cue.content === 'string' && typeof cue.from === 'number')
      .map((cue) => ({
        start: cue.from,
        end: typeof cue.to === 'number' ? cue.to : cue.from + 3,
        text: String(cue.content).replace(/\s+/g, ' ').trim(),
      }))
      .filter((cue) => cue.text);
    return cues.length ? cues : null;
  }

  // srv3 is YouTube's default caption wire format: <p t="ms" d="ms">text</p>.
  function parseSrv3Xml(xml) {
    if (typeof xml !== 'string' || xml.charCodeAt(0) !== 60) return null; // '<'
    try {
      const doc = new DOMParser().parseFromString(xml, 'text/xml');
      const paragraphs = doc.getElementsByTagName('p');
      const cues = [];
      for (const paragraph of paragraphs) {
        const startMs = parseFloat(paragraph.getAttribute('t'));
        const durationMs = parseFloat(paragraph.getAttribute('d') || '0');
        const text = (paragraph.textContent || '').replace(/\s+/g, ' ').trim();
        if (Number.isFinite(startMs) && text) {
          cues.push({ start: startMs / 1000, end: (startMs + durationMs) / 1000, text });
        }
      }
      return cues.length ? cues : null;
    } catch (e) {
      return null;
    }
  }

  function timelineText(video) {
    if (!captionTimeline || !video) return null;
    const now = video.currentTime;
    let hit = null;
    for (const cue of captionTimeline) {
      if (cue.start > now) break;
      if (now < cue.end) hit = cue;
    }
    return hit ? hit.text : null;
  }

  // A playing video retires lines on its own clock; media events fire even
  // in fully occluded windows, so they are the heartbeat of timeline mode.
  let timeupdateVideo = null;
  function ensureTimeupdateDriver(video) {
    if (!video || video === timeupdateVideo) return;
    if (timeupdateVideo) timeupdateVideo.removeEventListener('timeupdate', onTimeupdate);
    video.addEventListener('timeupdate', onTimeupdate);
    timeupdateVideo = video;
  }

  function onTimeupdate() {
    if (captionTimeline) tick();
  }

  function findVideo() {
    const videos = document.querySelectorAll('video');
    let best = null;
    for (const v of videos) {
      if (!v.paused && !v.ended && v.readyState >= 2) return v;
      if (!best || (v.videoWidth || 0) * (v.videoHeight || 0) > (best.videoWidth || 0) * (best.videoHeight || 0)) {
        best = v;
      }
    }
    return best;
  }

  function stripMarkup(text) {
    if (typeof text !== 'string') return '';
    // VTTCue.text is markup-bearing; innerText already resolved tags. The
    // entity pass only exists so a stripped cue does not leak &amp;-style
    // remains into the line Eave displays.
    return text
      .replace(/<[^>]*>/g, ' ')
      .replace(/&nbsp;/g, ' ')
      .replace(/&amp;/g, '&')
      .replace(/&lt;/g, '<')
      .replace(/&gt;/g, '>')
      .replace(/\s+/g, ' ')
      .trim();
  }

  function siteSubtitleText() {
    const host = location.hostname;
    for (const site of SITE_SELECTORS) {
      if (!site.test || site.test.test(host)) {
        for (const sel of site.sels) {
          const nodes = document.querySelectorAll(sel);
          if (nodes.length > 0) {
            const text = Array.from(nodes).map((n) => n.innerText || '').join('\n');
            if (text.trim()) return text;
          }
        }
      }
    }
    return null;
  }

  function textTracksSubtitle(video) {
    if (!video || !video.textTracks) return null;
    const parts = [];
    for (const track of video.textTracks) {
      const kind = track.kind || '';
      if (kind !== 'subtitles' && kind !== 'captions') continue;
      if (track.mode === 'disabled') continue;
      const cues = track.activeCues;
      if (!cues) continue;
      for (const cue of cues) {
        let text = '';
        if (typeof cue.text === 'string') {
          text = cue.text;
        } else if (typeof cue.getCueAsHTML === 'function') {
          text = cue.getCueAsHTML().textContent || '';
        }
        const cleaned = stripMarkup(text);
        if (cleaned) parts.push(cleaned);
      }
    }
    return parts.length > 0 ? parts.join('\n') : null;
  }

  function currentSubtitle(video) {
    // While captions are enabled, prefer the local timeline: it advances on
    // the video's own clock and stays correct when the page is fully
    // occluded, where DOM readers would return a frozen line. The DOM stays
    // as the fallback for sites where no track could be captured.
    if (captionsAvailable(video)) {
      const fromTimeline = timelineText(video);
      if (fromTimeline) return fromTimeline;
      return siteSubtitleText() || textTracksSubtitle(video);
    }
    return null;
  }

  // Whether the page is in a state where captions could appear at all.
  // Pausing keeps this true -- a paused player still has its caption
  // container -- so the frozen last line stays put, like lyrics do.
  //
  // Players also drop the caption container between lines: YouTube removes
  // it during every gap, so presence alone would read as "CC off" all the
  // time. A real line seen recently holds the answer sticky for a while.
  let lastLineSeenAt = 0;
  const LINE_STICKY_MS = 15000;

  function captionsAvailable(video) {
    for (const sel of CAPTION_CONTAINERS) {
      if (document.querySelector(sel)) return true;
    }
    if (video && video.textTracks) {
      for (const track of video.textTracks) {
        const kind = track.kind || '';
        if ((kind === 'subtitles' || kind === 'captions') && track.mode !== 'disabled') return true;
      }
    }
    if (siteSubtitleText() !== null || textTracksSubtitle(video) !== null) return true;
    return Date.now() - lastLineSeenAt < LINE_STICKY_MS;
  }

  function send(text, available, video) {
    lastSentAt = Date.now();
    try {
      chrome.runtime.sendMessage({
        type: 'subtitle',
        text: text || '',
        hasLine: Boolean(text),
        captionsAvailable: available,
        currentTime: video && Number.isFinite(video.currentTime) ? video.currentTime : null,
        url: location.href.replace(/#.*$/, ''),
        title: document.title || '',
        at: lastSentAt,
      });
    } catch (e) {
      // The extension context can go away on reload; nothing to do here.
    }
  }

  function tick() {
    const now = Date.now();
    const video = findVideo();
    const text = video ? currentSubtitle(video) : null;
    const available = video ? captionsAvailable(video) : false;

    ensureCaptionObserver();
    ensureTimeupdateDriver(video);

    if (text) lastLineSeenAt = now;

    if (text !== lastText) {
      lastText = text;
      send(text, available, video);
    } else if (now - lastSentAt >= HEARTBEAT_MS) {
      // Same line (or still none): prove the bridge is alive. Sent whether
      // or not the video is playing -- a paused player keeps its line on
      // screen, and Eave freezes the lyric surface the same way it freezes
      // playback position, so the heartbeat has to keep confirming it.
      send(text, available, video);
    }
  }

  setInterval(tick, TICK_MS);
  tick();

  // Bridge-health report for the app's debug log: timeline size, whether the
  // caption UI is up, what the DOM would say, and the page visibility state.
  // Distinguishes "occluded and frozen" from "timeline not built" without a
  // debugger.
  setInterval(() => {
    const video = findVideo();
    try {
      chrome.runtime.sendMessage({
        type: 'diag',
        cues: captionTimeline ? captionTimeline.length : -1,
        cur: video ? Math.round(video.currentTime) : -1,
        tlEnd: captionTimeline && captionTimeline.length
          ? Math.round(Math.max(...captionTimeline.slice(-80).map((cue) => cue.end)))
          : -1,
        cap: video ? captionsAvailable(video) : false,
        dom: (siteSubtitleText() || '').slice(0, 24),
        vis: document.visibilityState,
        hasVideo: Boolean(video),
        url: location.href.replace(/#.*$/, '').slice(0, 90),
      });
    } catch (e) {
      // Extension context went away (reload); the next page load retries.
    }
  }, 5000);
})();
