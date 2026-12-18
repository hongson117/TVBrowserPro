import Foundation
import TVBrowserCore

enum TVBPInjectedScripts {
    static let messageChannels: [String] = [
        "tvbpLog",
        "tvbpMedia",
        "tvbpInput",
        "tvbpHover",
        "tvbpFullscreen"
    ]

    /// Injected at DocumentStart across all frames:
    /// 1) Streams JS console/errors to Apple TV Diagnostic Log Port (:8090)
    /// 2) Captures HTML5/HLS/MP4 media streams & fullscreen requests
    /// 3) Tracks focused text inputs for iPhone Keyboard sync
    static let documentStartScript: String = """
    (function() {
        if (window.__tvbpInstalled) { return; }
        window.__tvbpInstalled = true;
        window.__tvbpAdBlockEnabled = true;
        window.__tvbpNativeVideoLock = false;
        window.__tvbpCapturedStreams = window.__tvbpCapturedStreams || [];
        window.__tvbpFocusedInput = null;
        window.__tvbpFocusedFieldID = '';

        var hostLower = String(location.hostname || '').toLowerCase();
        var isYouTubeHost = (hostLower === 'youtube.com' || hostLower.endsWith('.youtube.com') || hostLower === 'youtu.be');
        var isTikTokHost = (hostLower === 'tiktok.com' || hostLower.endsWith('.tiktok.com'));
        var isSubframe = (window.top !== window.self);
        window.__tvbpTikTokAutoNext = true;

        function post(channel, payload) {
            try {
                if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers[channel]) {
                    window.webkit.messageHandlers[channel].postMessage(payload);
                }
            } catch (e) {}
        }

        // Log video/embed iframe loads to Diagnostic Log Port (:8090) for instant debugging.
        if (isSubframe && location.href && location.href.indexOf('http') === 0) {
            post('tvbpLog', {
                level: 'INFO',
                message: 'IFRAME loaded: ' + String(location.href).slice(0, 200),
                url: String(location.href || '')
            });
        }

        // Anti-adblock defuser for non-YouTube streaming sites (prevents false adblock lockouts).
        if (!isYouTubeHost) {
            try { if (typeof window.canRunAds === 'undefined') window.canRunAds = true; } catch (e) {}
            try { if (typeof window.isAdBlockActive === 'undefined') window.isAdBlockActive = false; } catch (e) {}
            try { if (typeof window.adBlockDetected === 'undefined') window.adBlockDetected = false; } catch (e) {}
        }

        // Dedicated YouTube Ad Blocker: strip ad JSON payloads + instant skip fallback for HLS pre-rolls.
        if (isYouTubeHost) {
            function stripYTAdsObject(obj) {
                if (!obj || typeof obj !== 'object') return obj;
                try {
                    var stripped = false;
                    if (Array.isArray(obj.adPlacements) && obj.adPlacements.length > 0) { obj.adPlacements = []; stripped = true; }
                    if (Array.isArray(obj.playerAds) && obj.playerAds.length > 0) { obj.playerAds = []; stripped = true; }
                    if (Array.isArray(obj.adSlots) && obj.adSlots.length > 0) { obj.adSlots = []; stripped = true; }
                    if (obj.adBreakHeartbeatParams) { delete obj.adBreakHeartbeatParams; stripped = true; }
                    if (obj.adBreakParams) { delete obj.adBreakParams; stripped = true; }
                    if (obj.playerResponse && typeof obj.playerResponse === 'object') {
                        stripYTAdsObject(obj.playerResponse);
                    }
                    if (stripped) {
                        var nowMs = Date.now();
                        if (!window.__tvbpLastYTAdLog || nowMs - window.__tvbpLastYTAdLog > 30000) {
                            window.__tvbpLastYTAdLog = nowMs;
                            post('tvbpLog', { level: 'INFO', message: 'YT-ADBLOCK stripped ad payload from player response', url: String(location.href || '') });
                        }
                    }
                } catch (e) {}
                return obj;
            }

            try {
                var origJSONParse = JSON.parse;
                JSON.parse = function() {
                    var res = origJSONParse.apply(this, arguments);
                    if (window.__tvbpAdBlockEnabled && res && typeof res === 'object' && (res.adPlacements || res.playerAds || res.adSlots || res.playerResponse)) {
                        stripYTAdsObject(res);
                    }
                    return res;
                };
            } catch (e) {}

            try {
                if (window.Response && Response.prototype && Response.prototype.json) {
                    var origRespJSON = Response.prototype.json;
                    Response.prototype.json = function() {
                        return origRespJSON.apply(this, arguments).then(function(data) {
                            if (window.__tvbpAdBlockEnabled && data && typeof data === 'object') {
                                stripYTAdsObject(data);
                            }
                            return data;
                        });
                    };
                }
            } catch (e) {}

            try {
                var _ytInitResp = window.ytInitialPlayerResponse;
                if (_ytInitResp && window.__tvbpAdBlockEnabled) stripYTAdsObject(_ytInitResp);
                Object.defineProperty(window, 'ytInitialPlayerResponse', {
                    configurable: true,
                    get: function() { return _ytInitResp; },
                    set: function(val) {
                        _ytInitResp = window.__tvbpAdBlockEnabled ? stripYTAdsObject(val) : val;
                    }
                });
            } catch (e) {}

            var ytWasInAd = false;
            var ytSavedMuted = false;
            setInterval(function() {
                if (!window.__tvbpAdBlockEnabled) return;
                try {
                    var player = document.querySelector('.html5-video-player');
                    var video = (player && player.querySelector('video')) || document.querySelector('video');
                    var inAd = !!(player && (player.classList.contains('ad-showing') || player.classList.contains('ad-interrupting')));
                    if (inAd && video) {
                        if (!ytWasInAd) {
                            ytWasInAd = true;
                            ytSavedMuted = !!video.muted;
                            post('tvbpLog', { level: 'INFO', message: 'YT-ADBLOCK detected ad-showing; fast-skipping', url: String(location.href || '') });
                        }
                        video.muted = true;
                        if (isFinite(video.duration) && video.duration > 0 && video.duration < 600) {
                            video.currentTime = Math.max(video.duration - 0.05, 0);
                        }
                        try { video.playbackRate = 16; } catch (e) {}
                        var skipBtns = document.querySelectorAll('.ytp-skip-ad-button, .ytp-ad-skip-button, .ytp-ad-skip-button-modern, .ytp-ad-overlay-close-button, button[id^="skip-button"]');
                        for (var i = 0; i < skipBtns.length; i++) {
                            try { skipBtns[i].click(); } catch (e) {}
                        }
                    } else if (ytWasInAd && video) {
                        ytWasInAd = false;
                        video.muted = ytSavedMuted;
                        try { video.playbackRate = 1.0; } catch (e) {}
                    }
                } catch (e) {}
            }, 160);
        }

        // TikTok Auto-Advance: automatically scroll/advance to the next video when the current clip finishes
        // (handles TikTok's default video.loop=true via ended, near-end, and loop wrap-around detection).
        if (isTikTokHost && !isSubframe) {
            window.__tvbpLastTikTokAdvanceMs = 0;

            function findActiveTikTokVideo() {
                var vids = document.querySelectorAll('video');
                var vw = window.innerWidth || 1920;
                var vh = window.innerHeight || 1080;
                var best = null;
                var bestScore = -1;
                for (var i = 0; i < vids.length; i++) {
                    var v = vids[i];
                    var dur = isFinite(v.duration) ? Number(v.duration) : 0;
                    if (dur < 1.5) continue;
                    var r = v.getBoundingClientRect();
                    if (r.width < 120 || r.height < 120) continue;
                    var visTop = Math.max(0, r.top);
                    var visBot = Math.min(vh, r.bottom);
                    var visLeft = Math.max(0, r.left);
                    var visRight = Math.min(vw, r.right);
                    var visArea = Math.max(0, visBot - visTop) * Math.max(0, visRight - visLeft);
                    if (visArea < 10000) continue;
                    var sc = visArea + (!v.paused ? 2000000 : 0);
                    if (sc > bestScore) {
                        bestScore = sc;
                        best = v;
                    }
                }
                return best;
            }

            function advanceTikTokFeed(finishedVideo) {
                var now = Date.now();
                if (now - (window.__tvbpLastTikTokAdvanceMs || 0) < 2800) return;
                window.__tvbpLastTikTokAdvanceMs = now;
                var dur = (finishedVideo && isFinite(finishedVideo.duration)) ? Math.round(finishedVideo.duration) : 0;
                post('tvbpLog', { level: 'INFO', message: 'TIKTOK-AUTONEXT video finished (dur=' + dur + 's) -> advancing to next video', url: String(location.href || '') });

                // 1) Click TikTok's native Next Video button if visible (detail / theater view)
                var nextBtn = document.querySelector('button[data-e2e="arrow-right"], button[aria-label="Go to next video"], button[aria-label*="next video" i], [data-e2e="browse-video-next"]');
                if (nextBtn && !nextBtn.disabled) {
                    var nr = nextBtn.getBoundingClientRect();
                    if (nr.width > 8 && nr.height > 8) {
                        try { nextBtn.click(); } catch (e) {}
                        return;
                    }
                }

                // 2) Dispatch ArrowDown key (TikTok desktop web's native next-video shortcut)
                var keyTarget = document.activeElement || document.body || document.documentElement;
                ['keydown', 'keyup'].forEach(function(tp) {
                    try {
                        var ev = new KeyboardEvent(tp, { key: 'ArrowDown', code: 'ArrowDown', keyCode: 40, which: 40, bubbles: true, cancelable: true });
                        keyTarget.dispatchEvent(ev);
                        document.dispatchEvent(ev);
                        window.dispatchEvent(ev);
                    } catch (e) {}
                });

                // 3) Safety scroll fallback if feed did not snap to a new video within 480ms
                var prevSrc = finishedVideo ? (finishedVideo.currentSrc || finishedVideo.src || '') : '';
                var prevTop = finishedVideo ? finishedVideo.getBoundingClientRect().top : 0;
                setTimeout(function() {
                    try {
                        var nowVid = findActiveTikTokVideo();
                        var sameVid = (nowVid === finishedVideo) && Math.abs((nowVid ? nowVid.getBoundingClientRect().top : 9999) - prevTop) < 80;
                        var sameSrc = nowVid && prevSrc && (nowVid.currentSrc || nowVid.src || '') === prevSrc;
                        if (sameVid || sameSrc) {
                            var scrolled = false;
                            var p = finishedVideo ? finishedVideo.parentElement : null;
                            while (p && p !== document.body && p !== document.documentElement) {
                                var st = getComputedStyle(p);
                                if ((st.overflowY === 'auto' || st.overflowY === 'scroll') && p.scrollHeight > p.clientHeight + 80) {
                                    var before = p.scrollTop;
                                    p.scrollBy({ top: Math.round((window.innerHeight || 1080) * 0.92), behavior: 'smooth' });
                                    if (p.scrollTop !== before) { scrolled = true; break; }
                                }
                                p = p.parentElement;
                            }
                            if (!scrolled) {
                                window.scrollBy({ top: Math.round((window.innerHeight || 1080) * 0.92), behavior: 'smooth' });
                            }
                        }
                    } catch (e) {}
                }, 480);
            }

            setInterval(function() {
                if (!window.__tvbpTikTokAutoNext) return;
                if (window.__tvbpFocusedInput && document.activeElement === window.__tvbpFocusedInput) return;
                try {
                    var v = findActiveTikTokVideo();
                    if (!v || v.paused) return;
                    var dur = isFinite(v.duration) ? Number(v.duration) : 0;
                    var cur = isFinite(v.currentTime) ? Number(v.currentTime) : 0;
                    if (dur < 2.0) return;

                    var prev = (typeof v.__tvbpTTLastTime === 'number') ? v.__tvbpTTLastTime : 0;
                    var maxT = (typeof v.__tvbpTTMaxTime === 'number') ? v.__tvbpTTMaxTime : 0;
                    if (cur > maxT) {
                        maxT = cur;
                        v.__tvbpTTMaxTime = maxT;
                    }
                    v.__tvbpTTLastTime = cur;

                    var reachedEnd = !!v.ended || (cur >= dur - 0.28 && maxT >= dur * 0.5);
                    var wrappedLoop = (prev >= dur - 1.2 && cur < 1.0 && maxT >= dur * 0.6);
                    if (reachedEnd || wrappedLoop) {
                        v.__tvbpTTMaxTime = 0;
                        v.__tvbpTTLastTime = 0;
                        advanceTikTokFeed(v);
                    }
                } catch (e) {}
            }, 220);
        }

        // Cross-origin iframe click, hover, video extraction & pause/resume receiver (e.g. embed*.streamc.xyz)
        window.addEventListener('message', function(ev) {
            var d = ev && ev.data;
            if (!d || typeof d !== 'object') return;
            if (d.__tvbpBridge === 'hover') {
                var hx = Number(d.x) || 0;
                var hy = Number(d.y) || 0;
                var hEl = document.elementFromPoint(hx, hy);
                if (hEl && hEl.tagName === 'IFRAME' && hEl.contentWindow) {
                    var hnr = hEl.getBoundingClientRect();
                    try { hEl.contentWindow.postMessage({ __tvbpBridge: 'hover', x: hx - hnr.left, y: hy - hnr.top }, '*'); } catch (e) {}
                    return;
                }
                if (hEl) {
                    ['pointermove', 'mousemove'].forEach(function(tp) {
                        try {
                            hEl.dispatchEvent(new MouseEvent(tp, { view: window, bubbles: true, cancelable: true, clientX: hx, clientY: hy }));
                        } catch (e) {}
                    });
                }
            } else if (d.__tvbpBridge === 'click') {
                var lx = Number(d.x) || 0;
                var ly = Number(d.y) || 0;
                var targetEl = document.elementFromPoint(lx, ly);
                if (targetEl && targetEl.tagName === 'IFRAME' && targetEl.contentWindow) {
                    var nr = targetEl.getBoundingClientRect();
                    try { targetEl.contentWindow.postMessage({ __tvbpBridge: 'click', x: lx - nr.left, y: ly - nr.top }, '*'); } catch (e) {}
                    return;
                }
                if (targetEl) {
                    var fsHit = targetEl.closest && targetEl.closest('.item-max, .vjs-fullscreen-control, .jw-icon-fullscreen, .art-icon-fullscreen, .plyr__control[data-plyr="fullscreen"], [data-bs-title*="Phóng to" i], [title*="Phóng to" i], [title*="Full" i], [aria-label*="Full screen" i], [aria-label*="Toàn màn hình" i], [class*="fullscreen" i]');
                    if (fsHit && (document.querySelector('video') || (window.__tvbpCapturedStreams && window.__tvbpCapturedStreams.length > 0))) {
                        requestNativeFullscreenForElement(fsHit);
                        return;
                    }
                    var clickable = (targetEl.closest && targetEl.closest('button, a, [role="button"], .item-btn, .jw-icon, .jw-button-color, .vjs-big-play-button, .jw-display-icon-container, .art-icon, [data-bs-title], [title], [onclick], video')) || targetEl;
                    ['pointerdown', 'mousedown', 'pointerup', 'mouseup'].forEach(function(tp) {
                        try {
                            clickable.dispatchEvent(new MouseEvent(tp, { view: window, bubbles: true, cancelable: true, clientX: lx, clientY: ly, buttons: 1 }));
                        } catch (e) {}
                    });
                    if (typeof clickable.click === 'function') {
                        try { clickable.click(); } catch (e) {}
                    } else {
                        try {
                            clickable.dispatchEvent(new MouseEvent('click', { view: window, bubbles: true, cancelable: true, clientX: lx, clientY: ly, buttons: 1 }));
                        } catch (e) {}
                    }
                    var vid = document.querySelector('video');
                    if (vid && vid.paused) {
                        try { vid.play(); } catch (e) {}
                    }
                }
            } else if (d.__tvbpBridge === 'extractVideo') {
                var vids = document.querySelectorAll('video');
                for (var vi = 0; vi < vids.length; vi++) {
                    var v = vids[vi];
                    var s = v.currentSrc || v.src || '';
                    if (!s && v.querySelector) {
                        var se = v.querySelector('source[src]');
                        if (se) s = se.src;
                    }
                    if (s) {
                        recordMediaURL(s, 'iframe-dom', v);
                    }
                }
                var nested = document.querySelectorAll('iframe');
                for (var fi = 0; fi < nested.length; fi++) {
                    try { nested[fi].contentWindow.postMessage({ __tvbpBridge: 'extractVideo' }, '*'); } catch (e) {}
                }
            } else if (d.__tvbpBridge === 'pauseVideos') {
                window.__tvbpNativeVideoLock = true;
                var pVids = document.querySelectorAll('video, audio');
                for (var pi = 0; pi < pVids.length; pi++) {
                    try { pVids[pi].pause(); } catch (e) {}
                }
                var pFrames = document.querySelectorAll('iframe');
                for (var pfi = 0; pfi < pFrames.length; pfi++) {
                    try { pFrames[pfi].contentWindow.postMessage({ __tvbpBridge: 'pauseVideos' }, '*'); } catch (e) {}
                }
            } else if (d.__tvbpBridge === 'resumeVideos') {
                window.__tvbpNativeVideoLock = false;
                var rv = pickBestVideoElement(null) || window.__tvbpActiveVideoElement || document.querySelector('video');
                var hasValidSeek = (typeof d.seconds === 'number' && isFinite(d.seconds) && d.seconds >= 1);
                if (rv && hasValidSeek && isFinite(rv.duration) && rv.duration > 0) {
                    try { rv.currentTime = Math.min(d.seconds, rv.duration - 0.5); } catch (e) {}
                }
                if (rv) {
                    try { rv.play(); } catch (e) {}
                }
                var rFrames = document.querySelectorAll('iframe');
                for (var rfi = 0; rfi < rFrames.length; rfi++) {
                    try { rFrames[rfi].contentWindow.postMessage({ __tvbpBridge: 'resumeVideos', seconds: hasValidSeek ? d.seconds : null }, '*'); } catch (e) {}
                }
            } else if (d.__tvbpBridge === 'enterCSSFullscreen') {
                var fv = pickBestVideoElement(null) || document.querySelector('video');
                if (fv) {
                    window.__tvbpActiveVideoElement = fv;
                    var fr = fv.getBoundingClientRect();
                    var vw = window.innerWidth || document.documentElement.clientWidth || 1;
                    var vh = window.innerHeight || document.documentElement.clientHeight || 1;
                    // If the video already fills the embed iframe (e.g. vsmov JWPlayer), keep player subtitle overlays on top.
                    if (fr.width < vw * 0.82 || fr.height < vh * 0.82) {
                        if (!document.getElementById('__tvbp_css_fs')) {
                            var fsStyle = document.createElement('style');
                            fsStyle.id = '__tvbp_css_fs';
                            fsStyle.textContent = '.__tvbp_fs_video { position: fixed !important; inset: 0 !important; width: 100vw !important; height: 100vh !important; max-width: none !important; max-height: none !important; border: 0 !important; margin: 0 !important; padding: 0 !important; z-index: 2147483647 !important; background: #000 !important; object-fit: contain !important; } .__tvbp_fs_ancestor { overflow: visible !important; transform: none !important; filter: none !important; perspective: none !important; contain: none !important; z-index: 2147483646 !important; }';
                            (document.head || document.documentElement).appendChild(fsStyle);
                        }
                        var anc = fv.parentElement;
                        while (anc && anc !== document.documentElement) {
                            anc.classList.add('__tvbp_fs_ancestor');
                            anc = anc.parentElement;
                        }
                        fv.classList.add('__tvbp_fs_video');
                    }
                    try { fv.play(); } catch (e) {}
                }
                var fsFrames = document.querySelectorAll('iframe');
                for (var ffi = 0; ffi < fsFrames.length; ffi++) {
                    try { fsFrames[ffi].contentWindow.postMessage({ __tvbpBridge: 'enterCSSFullscreen' }, '*'); } catch (e) {}
                }
            } else if (d.__tvbpBridge === 'exitCSSFullscreen') {
                var exitEls = document.querySelectorAll('.__tvbp_fs_video');
                for (var ei = 0; ei < exitEls.length; ei++) {
                    exitEls[ei].classList.remove('__tvbp_fs_video');
                }
                var exitAnc = document.querySelectorAll('.__tvbp_fs_ancestor');
                for (var ai = 0; ai < exitAnc.length; ai++) {
                    exitAnc[ai].classList.remove('__tvbp_fs_ancestor');
                }
                var eFrames = document.querySelectorAll('iframe');
                for (var efi = 0; efi < eFrames.length; efi++) {
                    try { eFrames[efi].contentWindow.postMessage({ __tvbpBridge: 'exitCSSFullscreen' }, '*'); } catch (e) {}
                }
            } else if (d.__tvbpBridge === 'controlVideo') {
                var cv = pickBestVideoElement(null) || window.__tvbpActiveVideoElement || document.querySelector('video');
                var act = String(d.action || '');
                if (cv) {
                    if (act === 'togglePlay') {
                        if (cv.paused) { try { cv.play(); } catch (e) {} } else { try { cv.pause(); } catch (e) {} }
                    } else if (act === 'seekForward') {
                        cv.currentTime = Math.min((cv.currentTime || 0) + 10, isFinite(cv.duration) ? cv.duration : (cv.currentTime || 0) + 10);
                    } else if (act === 'seekBackward') {
                        cv.currentTime = Math.max((cv.currentTime || 0) - 10, 0);
                    }
                }
                var cFrames = document.querySelectorAll('iframe');
                for (var cfi = 0; cfi < cFrames.length; cfi++) {
                    try { cFrames[cfi].contentWindow.postMessage({ __tvbpBridge: 'controlVideo', action: act }, '*'); } catch (e) {}
                }
            }
        });

        function formatArgs(args) {
            var out = [];
            for (var i = 0; i < args.length; i++) {
                var v = args[i];
                if (typeof v === 'string') {
                    out.push(v);
                } else {
                    try { out.push(JSON.stringify(v)); }
                    catch (e) { out.push(String(v)); }
                }
            }
            return out.join(' ').slice(0, 600);
        }

        // 1. Console & uncaught JS error forwarding -> Apple TV Log Port (:8090)
        ['log', 'warn', 'error'].forEach(function(level) {
            var orig = console[level];
            console[level] = function() {
                try {
                    if (level === 'error' || level === 'warn') {
                        post('tvbpLog', {
                            level: level.toUpperCase(),
                            message: formatArgs(arguments),
                            url: String(location.href || '')
                        });
                    }
                } catch (e) {}
                if (typeof orig === 'function') {
                    return orig.apply(console, arguments);
                }
            };
        });

        window.addEventListener('error', function(ev) {
            post('tvbpLog', {
                level: 'ERROR',
                message: 'JS Error: ' + (ev.message || 'unknown') + ' @ ' + (ev.filename || '') + ':' + (ev.lineno || 0),
                url: String(location.href || '')
            });
        }, true);

        window.addEventListener('unhandledrejection', function(ev) {
            var reason = ev && ev.reason ? (ev.reason.message || String(ev.reason)) : 'unknown';
            post('tvbpLog', {
                level: 'ERROR',
                message: 'UnhandledRejection: ' + String(reason).slice(0, 500),
                url: String(location.href || '')
            });
        }, true);

        // 2. Network & DOM HTML5/HLS media stream capture
        function looksLikeMediaURL(url) {
            if (!url || typeof url !== 'string') return false;
            var lower = url.toLowerCase();
            return lower.indexOf('.m3u8') !== -1 ||
                   lower.indexOf('.mp4') !== -1 ||
                   lower.indexOf('.m4v') !== -1 ||
                   lower.indexOf('format=m3u8') !== -1;
        }

        function resolveAbsoluteURL(raw) {
            try { return new URL(raw, location.href).href; }
            catch (e) { return String(raw || ''); }
        }

        function recordMediaURL(rawUrl, source, videoEl) {
            if (!rawUrl || typeof rawUrl !== 'string') return;
            // On YouTube, do not record temporary pre-roll ad HLS streams as main video candidates.
            if (isYouTubeHost) {
                var ytPlayer = document.querySelector('.html5-video-player');
                if (ytPlayer && (ytPlayer.classList.contains('ad-showing') || ytPlayer.classList.contains('ad-interrupting'))) {
                    return;
                }
            }
            var abs = rawUrl.indexOf('blob:') === 0 ? rawUrl : resolveAbsoluteURL(rawUrl);
            if (!abs) return;

            var tracks = [];
            if (videoEl && videoEl.querySelectorAll) {
                var trackEls = videoEl.querySelectorAll('track');
                for (var i = 0; i < trackEls.length; i++) {
                    var t = trackEls[i];
                    if (t.src) {
                        tracks.push({
                            urlString: resolveAbsoluteURL(t.src),
                            label: t.label || t.srclang || ('Subtitle ' + (i + 1)),
                            language: t.srclang || '',
                            isDefault: !!t.default
                        });
                    }
                }
            }

            var entry = {
                urlString: abs,
                pageURLString: String(location.href || ''),
                source: source || 'network',
                durationSeconds: (videoEl && isFinite(videoEl.duration)) ? Number(videoEl.duration) : 0,
                currentTimeSeconds: (videoEl && isFinite(videoEl.currentTime)) ? Number(videoEl.currentTime) : 0,
                subtitleTracks: tracks
            };

            if (window.__tvbpCapturedStreams.length > 40) {
                window.__tvbpCapturedStreams.shift();
            }
            window.__tvbpCapturedStreams.push(entry);
            post('tvbpMedia', entry);
        }

        if (typeof window.fetch === 'function') {
            var origFetch = window.fetch;
            window.fetch = function(input) {
                try {
                    var url = (typeof input === 'string') ? input : (input && input.url ? input.url : '');
                    if (looksLikeMediaURL(url)) {
                        recordMediaURL(url, 'fetch', null);
                    }
                } catch (e) {}
                return origFetch.apply(this, arguments);
            };
        }

        if (window.XMLHttpRequest && XMLHttpRequest.prototype.open) {
            var origOpen = XMLHttpRequest.prototype.open;
            XMLHttpRequest.prototype.open = function(method, url) {
                try {
                    if (looksLikeMediaURL(url)) {
                        recordMediaURL(url, 'xhr', null);
                    }
                } catch (e) {}
                return origOpen.apply(this, arguments);
            };
        }

        // Single-decoder guard: while native AVPlayer owns playback, block auto-resume scripts on page videos.
        if (window.HTMLMediaElement && HTMLMediaElement.prototype.play) {
            var origPlay = HTMLMediaElement.prototype.play;
            HTMLMediaElement.prototype.play = function() {
                try {
                    var src = this.currentSrc || this.src;
                    if (!src && this.querySelector) {
                        var sEl = this.querySelector('source[src]');
                        if (sEl) src = sEl.src;
                    }
                    if (src) {
                        recordMediaURL(src, 'dom', this);
                    }
                } catch (e) {}
                if (window.__tvbpNativeVideoLock) {
                    try { this.pause(); } catch (e) {}
                    return Promise.resolve();
                }
                return origPlay.apply(this, arguments);
            };
        }

        window.__tvbpLastFullscreenPostMs = 0;
        window.__tvbpFakeFullscreenElement = null;
        window.__tvbpLastReportedMediaMeta = {};

        function getVideoSource(v) {
            if (!v) return '';
            var s = v.currentSrc || v.src || '';
            if (!s && v.querySelector) {
                var se = v.querySelector('source[src]');
                if (se) s = se.src;
            }
            return s || '';
        }

        function scoreVideoElement(v) {
            if (!v) return -1e9;
            var s = getVideoSource(v);
            var sc = 0;
            if (s) sc += 1000000;
            if (s && s.indexOf('http') === 0) sc += 120000;
            if (!v.paused && !v.ended && v.readyState >= 2) sc += 500000;
            if (v.ended) sc -= 350000;
            var dur = isFinite(v.duration) ? Number(v.duration) : 0;
            if (dur >= 300) sc += 260000;
            else if (dur >= 60) sc += 120000;
            else if (dur > 0 && dur <= 45) sc -= 320000;
            var cur = isFinite(v.currentTime) ? Number(v.currentTime) : 0;
            if (cur >= 3) sc += 60000;
            try {
                var r = v.getBoundingClientRect();
                var st = getComputedStyle(v);
                if (r.width >= 100 && r.height >= 60 && st.display !== 'none' && st.visibility !== 'hidden' && Number(st.opacity) > 0) {
                    sc += 250000 + Math.min(40000, r.width * r.height * 0.05);
                } else {
                    sc -= 150000;
                }
            } catch (e) {}
            return sc;
        }

        function pickBestVideoElement(container) {
            var all = Array.prototype.slice.call(document.querySelectorAll('video'));
            if (container && container.tagName === 'VIDEO' && all.indexOf(container) === -1) {
                all.push(container);
            }
            if (all.length === 0) return null;
            var best = null;
            var bestScore = -1e12;
            for (var i = 0; i < all.length; i++) {
                var sc = scoreVideoElement(all[i]);
                if (container && (all[i] === container || (container.contains && container.contains(all[i])))) {
                    sc += 30000;
                }
                if (sc > bestScore) {
                    bestScore = sc;
                    best = all[i];
                }
            }
            return best;
        }

        function reportVideoMetadata(v) {
            if (!v || v.tagName !== 'VIDEO') return;
            var s = getVideoSource(v);
            if (!s) return;
            var dur = isFinite(v.duration) ? Math.round(Number(v.duration)) : 0;
            var now = Date.now();
            var prev = window.__tvbpLastReportedMediaMeta[s];
            if (prev && prev.dur === dur && (now - prev.ts) < 4000) return;
            window.__tvbpLastReportedMediaMeta[s] = { dur: dur, ts: now };
            recordMediaURL(s, isSubframe ? 'iframe-dom' : 'dom', v);
        }

        document.addEventListener('loadedmetadata', function(ev) {
            if (ev && ev.target && ev.target.tagName === 'VIDEO') {
                reportVideoMetadata(ev.target);
            }
        }, true);

        document.addEventListener('playing', function(ev) {
            if (ev && ev.target && ev.target.tagName === 'VIDEO') {
                window.__tvbpActiveVideoElement = ev.target;
                reportVideoMetadata(ev.target);
            }
        }, true);

        function requestNativeFullscreenForElement(el) {
            var nowMs = Date.now();
            if (nowMs - (window.__tvbpLastFullscreenPostMs || 0) < 600) {
                return;
            }
            window.__tvbpLastFullscreenPostMs = nowMs;

            var video = pickBestVideoElement(el);
            var src = '';
            var duration = 0;
            var currentTime = 0;
            var tracks = [];
            if (video) {
                window.__tvbpActiveVideoElement = video;
                src = getVideoSource(video);
                if (isFinite(video.duration)) duration = Number(video.duration);
                if (isFinite(video.currentTime)) currentTime = Number(video.currentTime);
                var trackEls = video.querySelectorAll('track');
                for (var i = 0; i < trackEls.length; i++) {
                    if (trackEls[i].src) {
                        tracks.push({
                            urlString: resolveAbsoluteURL(trackEls[i].src),
                            label: trackEls[i].label || trackEls[i].srclang || ('Track ' + (i + 1)),
                            language: trackEls[i].srclang || '',
                            isDefault: !!trackEls[i].default
                        });
                    }
                }
            }
            if ((!src || src.indexOf('blob:') === 0) && window.__tvbpCapturedStreams && window.__tvbpCapturedStreams.length > 0) {
                var bestCand = null;
                for (var ci = window.__tvbpCapturedStreams.length - 1; ci >= 0; ci--) {
                    var cand = window.__tvbpCapturedStreams[ci];
                    if (cand && cand.urlString && cand.urlString.indexOf('http') === 0) {
                        if (!bestCand || (Number(cand.durationSeconds) || 0) > (Number(bestCand.durationSeconds) || 0)) {
                            bestCand = cand;
                        }
                    }
                }
                if (bestCand) {
                    src = bestCand.urlString;
                    if (duration <= 0 && Number(bestCand.durationSeconds) > 0) duration = Number(bestCand.durationSeconds);
                }
            }
            var finalURL = src ? (src.indexOf('blob:') === 0 ? src : resolveAbsoluteURL(src)) : '';
            post('tvbpLog', {
                level: 'INFO',
                message: 'Fullscreen requested (dur=' + Math.round(duration) + 's, pos=' + Math.round(currentTime) + 's) -> ' + String(finalURL).slice(0, 110),
                url: String(location.href || '')
            });
            post('tvbpFullscreen', {
                urlString: finalURL,
                pageURLString: String(location.href || ''),
                source: 'fullscreen',
                durationSeconds: duration,
                currentTimeSeconds: currentTime,
                subtitleTracks: tracks
            });
        }

        // Spoof standard & WebKit Fullscreen capability flags so YouTube / web players NEVER show
        // "Your browser does not support full screen" even with private WKFullScreenWindowController disabled.
        ['fullscreenEnabled', 'webkitFullscreenEnabled', 'webkitFullScreenEnabled'].forEach(function(prop) {
            try {
                if (window.Document && Document.prototype) {
                    Object.defineProperty(Document.prototype, prop, {
                        configurable: true,
                        get: function() { return true; }
                    });
                }
            } catch (e) {}
            try {
                Object.defineProperty(document, prop, {
                    configurable: true,
                    get: function() { return true; }
                });
            } catch (e) {}
        });

        ['fullscreenElement', 'webkitFullscreenElement', 'webkitCurrentFullScreenElement'].forEach(function(prop) {
            try {
                if (window.Document && Document.prototype) {
                    Object.defineProperty(Document.prototype, prop, {
                        configurable: true,
                        get: function() { return window.__tvbpFakeFullscreenElement || null; }
                    });
                }
            } catch (e) {}
        });

        ['fullscreen', 'webkitIsFullScreen'].forEach(function(prop) {
            try {
                if (window.Document && Document.prototype) {
                    Object.defineProperty(Document.prototype, prop, {
                        configurable: true,
                        get: function() { return !!window.__tvbpFakeFullscreenElement; }
                    });
                }
            } catch (e) {}
        });

        ['exitFullscreen', 'webkitExitFullscreen', 'webkitCancelFullScreen'].forEach(function(fnName) {
            try {
                if (window.Document && Document.prototype) {
                    Document.prototype[fnName] = function() {
                        window.__tvbpFakeFullscreenElement = null;
                        return Promise.resolve();
                    };
                }
            } catch (e) {}
        });

        if (window.HTMLVideoElement && HTMLVideoElement.prototype) {
            try {
                Object.defineProperty(HTMLVideoElement.prototype, 'webkitSupportsFullscreen', {
                    configurable: true,
                    get: function() { return true; }
                });
            } catch (e) {}
            try {
                Object.defineProperty(HTMLVideoElement.prototype, 'webkitDisplayingFullscreen', {
                    configurable: true,
                    get: function() { return false; }
                });
            } catch (e) {}
        }

        ['requestFullscreen', 'webkitRequestFullscreen', 'webkitRequestFullScreen', 'webkitEnterFullscreen', 'webkitEnterFullScreen'].forEach(function(fnName) {
            if (window.Element && Element.prototype) {
                try {
                    Element.prototype[fnName] = function() {
                        // Hand off exclusively to TV Browser Pro's native AVPlayer / CSS fullscreen;
                        // NEVER invoke private tvOS WebKit fullscreen (which creates a trapped key UIWindow).
                        requestNativeFullscreenForElement(this);
                        return Promise.resolve();
                    };
                } catch (e) {}
            }
            if (window.HTMLVideoElement && HTMLVideoElement.prototype) {
                try {
                    HTMLVideoElement.prototype[fnName] = function() {
                        requestNativeFullscreenForElement(this);
                        return Promise.resolve();
                    };
                } catch (e) {}
            }
        });

        // Direct fallback interceptor for player fullscreen buttons (YouTube, Video.js, JWPlayer, vsmov .item-max, Artplayer, Plyr)
        document.addEventListener('click', function(ev) {
            var target = ev && ev.target;
            if (!target || !target.closest) return;
            var fsBtn = target.closest('.ytp-fullscreen-button, .item-max, .vjs-fullscreen-control, .jw-icon-fullscreen, .art-icon-fullscreen, .plyr__control[data-plyr="fullscreen"], [data-bs-title*="Phóng to" i], [title*="Phóng to" i], button[data-title-no-tooltip="Full screen"], button[aria-label*="Full screen" i], button[aria-label*="Toàn màn hình" i], [role="button"][aria-label*="Full screen" i], [role="button"][aria-label*="Toàn màn hình" i]');
            if (fsBtn && (document.querySelector('video') || (window.__tvbpCapturedStreams && window.__tvbpCapturedStreams.length > 0))) {
                try { ev.preventDefault(); ev.stopPropagation(); } catch (e) {}
                requestNativeFullscreenForElement(fsBtn);
            }
        }, true);

        // 3. Focused text-input tracker for native tvOS Keyboard & iPhone Keyboard sync
        function isEditableInput(el) {
            if (!el) return false;
            var tag = (el.tagName || '').toUpperCase();
            if (tag === 'TEXTAREA' || el.isContentEditable) return true;
            var role = (el.getAttribute && el.getAttribute('role') || '').toLowerCase();
            if (role === 'textbox' || role === 'searchbox' || role === 'combobox') return true;
            if (tag === 'INPUT') {
                var type = (el.getAttribute('type') || 'text').toLowerCase();
                return ['button', 'submit', 'checkbox', 'radio', 'image', 'reset', 'file', 'hidden', 'range', 'color'].indexOf(type) === -1;
            }
            return false;
        }

        function ensureFieldID(el) {
            if (!el.__tvbpFieldID) {
                el.__tvbpFieldID = 'f_' + Math.random().toString(36).slice(2, 10);
            }
            return el.__tvbpFieldID;
        }

        document.addEventListener('focusin', function(ev) {
            var el = ev.target;
            if (isEditableInput(el)) {
                window.__tvbpFocusedInput = el;
                var fid = ensureFieldID(el);
                window.__tvbpFocusedFieldID = fid;
                post('tvbpInput', {
                    isFocused: true,
                    fieldID: fid,
                    value: String(el.value !== undefined ? el.value : (el.innerText || '')),
                    placeholder: String(el.getAttribute('placeholder') || el.getAttribute('aria-label') || el.name || ''),
                    inputType: String(el.getAttribute('type') || (el.tagName || 'text').toLowerCase())
                });
            }
        }, true);

        document.addEventListener('focusout', function(ev) {
            if (ev.target === window.__tvbpFocusedInput) {
                setTimeout(function() {
                    if (!isEditableInput(document.activeElement)) {
                        window.__tvbpFocusedInput = null;
                        window.__tvbpFocusedFieldID = '';
                        post('tvbpInput', {
                            isFocused: false,
                            fieldID: '',
                            value: '',
                            placeholder: '',
                            inputType: 'text'
                        });
                    }
                }, 150);
            }
        }, true);
    })();
    """

    static func adBlockCSSScript(enabled: Bool) -> String {
        let escapedGeneral = AdBlockEngine.cosmeticHideCSS
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "`", with: "\\`")
            .replacingOccurrences(of: "$", with: "\\$")
        let escapedYT = AdBlockEngine.youtubeCosmeticHideCSS
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "`", with: "\\`")
            .replacingOccurrences(of: "$", with: "\\$")
        return """
        (function() {
            var enabled = \(enabled ? "true" : "false");
            window.__tvbpAdBlockEnabled = enabled;
            var id = '__tvbp_adblock_css';
            var existing = document.getElementById(id);
            if (!enabled) {
                if (existing) existing.remove();
                return;
            }
            // Never inject cosmetic hide CSS inside cross-origin video embed iframes (prevents anti-adblock lockouts).
            if (window.top !== window.self) {
                if (existing) existing.remove();
                return;
            }
            var host = String(location.hostname || '').toLowerCase();
            var isYT = (host === 'youtube.com' || host.endsWith('.youtube.com') || host === 'youtu.be');
            var cssText = isYT ? `\(escapedYT)` : `\(escapedGeneral)`;
            if (existing) {
                existing.textContent = cssText;
                return;
            }
            var style = document.createElement('style');
            style.id = id;
            style.textContent = cssText;
            (document.head || document.documentElement).appendChild(style);
        })();
        """
    }

    static func tikTokAutoNextScript(enabled: Bool) -> String {
        """
        (function() {
            window.__tvbpTikTokAutoNext = \(enabled ? "true" : "false");
        })();
        """
    }

    static func hoverAtPointScript(x: Double, y: Double) -> String {
        """
        (function() {
            var x = \(x), y = \(y);
            var el = document.elementFromPoint(x, y);
            if (el && el.shadowRoot && typeof el.shadowRoot.elementFromPoint === 'function') {
                var sEl = el.shadowRoot.elementFromPoint(x, y);
                if (sEl) el = sEl;
            }
            if (!el) return JSON.stringify({ kind: 'default' });
            if ((el.tagName || '').toUpperCase() === 'IFRAME' && el.contentWindow) {
                var ifrRect = el.getBoundingClientRect();
                try {
                    el.contentWindow.postMessage({
                        __tvbpBridge: 'hover',
                        x: x - ifrRect.left,
                        y: y - ifrRect.top
                    }, '*');
                } catch (e) {}
                return JSON.stringify({ kind: 'pointer' });
            }
            try {
                el.dispatchEvent(new MouseEvent('mousemove', {
                    bubbles: true, cancelable: true, view: window, clientX: x, clientY: y
                }));
            } catch (e) {}

            var tag = (el.tagName || '').toUpperCase();
            if (tag === 'INPUT' || tag === 'TEXTAREA' || el.isContentEditable) {
                var tp = (el.getAttribute && el.getAttribute('type') || 'text').toLowerCase();
                if (['button','submit','checkbox','radio'].indexOf(tp) === -1) {
                    return JSON.stringify({ kind: 'text' });
                }
            }
            var clickable = el.closest && el.closest('a, button, [role="button"], [role="link"], summary, select, video, [onclick]');
            if (clickable) {
                return JSON.stringify({ kind: 'pointer' });
            }
            var cursor = '';
            try { cursor = getComputedStyle(el).cursor || ''; } catch (e) {}
            if (cursor === 'pointer') return JSON.stringify({ kind: 'pointer' });
            if (cursor === 'text') return JSON.stringify({ kind: 'text' });
            return JSON.stringify({ kind: 'default' });
        })();
        """
    }

    static func tapAtPointScript(x: Double, y: Double) -> String {
        """
        (function() {
            var x = \(x), y = \(y);
            function hitAt(px, py) {
                var node = document.elementFromPoint(px, py);
                if (node && node.shadowRoot && typeof node.shadowRoot.elementFromPoint === 'function') {
                    var s = node.shadowRoot.elementFromPoint(px, py);
                    if (s) node = s;
                }
                return node;
            }
            var el = hitAt(x, y);
            if (!el || el === document.body || el === document.documentElement) {
                var offsets = [[0,-8],[0,8],[-8,0],[8,0],[-14,-14],[14,14]];
                for (var i = 0; i < offsets.length; i++) {
                    var cand = hitAt(x + offsets[i][0], y + offsets[i][1]);
                    if (cand && cand !== document.body && cand !== document.documentElement) {
                        el = cand;
                        break;
                    }
                }
            }
            if (!el) return JSON.stringify({ isTextInput: false, isVideo: false, fieldID: '', value: '', placeholder: '', inputType: 'text' });

            // Forward click into cross-origin iframes (e.g. movie embed players on nguonc.com / streamc.xyz).
            if ((el.tagName || '').toUpperCase() === 'IFRAME' && el.contentWindow) {
                var ifrRect = el.getBoundingClientRect();
                try {
                    el.contentWindow.postMessage({
                        __tvbpBridge: 'click',
                        x: x - ifrRect.left,
                        y: y - ifrRect.top
                    }, '*');
                } catch (e) {}
                try { el.focus(); } catch (e) {}
                return JSON.stringify({ isTextInput: false, isVideo: true, fieldID: '', value: '', placeholder: '', inputType: 'text' });
            }

            function isEditable(node) {
                if (!node) return false;
                var tag = (node.tagName || '').toUpperCase();
                if (tag === 'TEXTAREA' || node.isContentEditable) return true;
                var role = (node.getAttribute && node.getAttribute('role') || '').toLowerCase();
                if (role === 'textbox' || role === 'searchbox' || role === 'combobox') return true;
                if (tag === 'INPUT') {
                    var type = (node.getAttribute('type') || 'text').toLowerCase();
                    return ['button', 'submit', 'checkbox', 'radio', 'image', 'reset', 'file', 'hidden'].indexOf(type) === -1;
                }
                return false;
            }

            function findEditableAround(node) {
                if (!node) return null;
                if (isEditable(node)) return node;
                // Check <label for="id"> pointing to an input
                var lbl = node.closest && node.closest('label');
                if (lbl && lbl.htmlFor) {
                    var linked = document.getElementById(lbl.htmlFor);
                    if (isEditable(linked)) return linked;
                }
                // Check ancestor input wrapper (Google/YouTube/Facebook search box divs)
                var cur = node.parentElement;
                for (var depth = 0; depth < 3 && cur && cur !== document.body; depth++) {
                    if (isEditable(cur)) return cur;
                    if (cur.querySelector) {
                        var inner = cur.querySelector('input:not([type="hidden"]):not([type="button"]):not([type="submit"]):not([type="checkbox"]):not([type="radio"]), textarea, [contenteditable="true"], [role="textbox"], [role="searchbox"]');
                        if (inner) {
                            var ir = inner.getBoundingClientRect();
                            if (ir.width > 20 && ir.height > 12 && x >= ir.left - 36 && x <= ir.right + 36 && y >= ir.top - 24 && y <= ir.bottom + 24) {
                                return inner;
                            }
                        }
                    }
                    cur = cur.parentElement;
                }
                if (node.querySelector) {
                    var child = node.querySelector('input:not([type="hidden"]):not([type="button"]):not([type="submit"]), textarea, [contenteditable="true"], [role="textbox"], [role="searchbox"]');
                    if (child && isEditable(child)) return child;
                }
                return null;
            }

            var selector = 'a, button, input, textarea, select, [role="button"], [role="link"], [role="tab"], [role="menuitem"], [role="textbox"], [role="searchbox"], [role="combobox"], [tabindex]:not([tabindex="-1"]), label, summary, video, [onclick]';
            var target = null;
            if (window.__tvbpFocusedNode && document.contains(window.__tvbpFocusedNode)) {
                var fr = window.__tvbpFocusedNode.getBoundingClientRect();
                if (x >= fr.left - 8 && x <= fr.right + 8 && y >= fr.top - 8 && y <= fr.bottom + 8) {
                    target = window.__tvbpFocusedNode;
                }
            }
            if (!target) {
                target = (el.closest && el.closest(selector)) || el;
            }
            var preEditable = findEditableAround(target) || findEditableAround(el);
            if (preEditable) {
                target = preEditable;
            }
            if (typeof target.focus === 'function') {
                try { target.focus(); } catch (e) {}
            }

            ['pointerdown', 'mousedown', 'pointerup', 'mouseup'].forEach(function(type) {
                try {
                    var ev = new MouseEvent(type, {
                        view: window, bubbles: true, cancelable: true,
                        clientX: x, clientY: y, screenX: x, screenY: y, buttons: 1
                    });
                    target.dispatchEvent(ev);
                } catch (e) {}
            });
            if (typeof target.click === 'function') {
                try { target.click(); } catch (e) {}
            } else {
                try {
                    target.dispatchEvent(new MouseEvent('click', {
                        view: window, bubbles: true, cancelable: true,
                        clientX: x, clientY: y, screenX: x, screenY: y, buttons: 1
                    }));
                } catch (e) {}
            }

            var editable = preEditable || findEditableAround(document.activeElement);
            var isVideo = !editable && ((target.tagName === 'VIDEO') || (el.tagName === 'VIDEO') || !!(target.closest && target.closest('video')));

            if (editable) {
                if (!editable.__tvbpFieldID) {
                    editable.__tvbpFieldID = 'f_' + Math.random().toString(36).slice(2, 10);
                }
                try { editable.focus(); } catch (e) {}
                window.__tvbpFocusedInput = editable;
                window.__tvbpFocusedFieldID = editable.__tvbpFieldID;
                var detectedType = (editable.getAttribute && editable.getAttribute('type')) || (editable.tagName || 'text').toLowerCase();
                if ((editable.getAttribute && editable.getAttribute('role') || '').toLowerCase() === 'searchbox') {
                    detectedType = 'search';
                }
                return JSON.stringify({
                    isTextInput: true,
                    isVideo: false,
                    fieldID: editable.__tvbpFieldID,
                    value: String(editable.value !== undefined ? editable.value : (editable.innerText || '')),
                    placeholder: String(editable.getAttribute('placeholder') || editable.getAttribute('aria-label') || editable.getAttribute('title') || editable.name || ''),
                    inputType: String(detectedType)
                });
            }

            return JSON.stringify({
                isTextInput: false,
                isVideo: isVideo,
                fieldID: '',
                value: '',
                placeholder: '',
                inputType: 'text'
            });
        })();
        """
    }

    static func spatialNavigateScript(direction: String, x: Double, y: Double, scrollStep: Double = 320) -> String {
        let dirLiteral = jsonEncodedString(direction)
        return """
        (function() {
            var dir = \(dirLiteral);
            var curX = \(x), curY = \(y);
            var step = \(scrollStep);
            var vw = window.innerWidth || document.documentElement.clientWidth || 1920;
            var vh = window.innerHeight || document.documentElement.clientHeight || 1080;

            function findScrollableContainer(startEl, dx, dy) {
                var node = startEl;
                while (node && node !== document.body && node !== document.documentElement) {
                    try {
                        var st = getComputedStyle(node);
                        if (dy !== 0 && (st.overflowY === 'auto' || st.overflowY === 'scroll') && node.scrollHeight > node.clientHeight + 4) {
                            return node;
                        }
                        if (dx !== 0 && (st.overflowX === 'auto' || st.overflowX === 'scroll') && node.scrollWidth > node.clientWidth + 4) {
                            return node;
                        }
                    } catch (e) {}
                    node = node.parentElement;
                }
                return null;
            }

            function performScroll(dx, dy) {
                var el = document.elementFromPoint(Math.min(Math.max(0, curX), vw - 1), Math.min(Math.max(0, curY), vh - 1));
                var container = findScrollableContainer(el, dx, dy);
                if (container) {
                    var prevTop = container.scrollTop;
                    var prevLeft = container.scrollLeft;
                    container.scrollBy({ left: dx, top: dy, behavior: 'auto' });
                    if (container.scrollTop !== prevTop || container.scrollLeft !== prevLeft) {
                        return true;
                    }
                }
                var winY = window.scrollY;
                var winX = window.scrollX;
                window.scrollBy({ left: dx, top: dy, behavior: 'auto' });
                if (window.scrollY !== winY || window.scrollX !== winX) return true;
                var se = document.scrollingElement || document.documentElement || document.body;
                if (se) {
                    var sTop = se.scrollTop, sLeft = se.scrollLeft;
                    se.scrollTop += dy;
                    se.scrollLeft += dx;
                    return (se.scrollTop !== sTop || se.scrollLeft !== sLeft);
                }
                return false;
            }

            // If cursor is already inside a large video/embed iframe (e.g. nguonc.com player),
            // let Swift apply smooth linear D-pad nudges inside the iframe instead of jumping past it.
            var underCursor = document.elementFromPoint(Math.min(Math.max(0, curX), vw - 1), Math.min(Math.max(0, curY), vh - 1));
            if (underCursor && (underCursor.tagName || '').toUpperCase() === 'IFRAME') {
                var ir = underCursor.getBoundingClientRect();
                if (ir.width >= 280 && ir.height >= 160) {
                    var nextX = curX + (dir === 'right' ? 44 : (dir === 'left' ? -44 : 0));
                    var nextY = curY + (dir === 'down' ? 44 : (dir === 'up' ? -44 : 0));
                    if (nextX > ir.left + 6 && nextX < ir.right - 6 && nextY > ir.top + 6 && nextY < ir.bottom - 6) {
                        return JSON.stringify({
                            found: false,
                            scrolled: false,
                            x: curX,
                            y: curY,
                            kind: 'pointer'
                        });
                    }
                }
            }

            function collectCandidates() {
                var sel = 'a[href], button, input:not([type="hidden"]), textarea, select, [contenteditable="true"], [role="button"], [role="link"], [role="tab"], [role="menuitem"], [role="textbox"], [role="searchbox"], [role="combobox"], [tabindex]:not([tabindex="-1"]), summary, video, iframe, [onclick]';
                var nodes = document.querySelectorAll(sel);
                var list = [];
                var curNode = (window.__tvbpFocusedNode && document.contains(window.__tvbpFocusedNode)) ? window.__tvbpFocusedNode : null;
                for (var i = 0; i < nodes.length; i++) {
                    var n = nodes[i];
                    if (n.disabled || n === curNode) continue;
                    var r = n.getBoundingClientRect();
                    if ((n.tagName || '').toUpperCase() === 'IFRAME' && (r.width < 200 || r.height < 120)) continue;
                    if (r.width < 10 || r.height < 10) continue;
                    if (r.bottom <= 0 || r.top >= vh || r.right <= 0 || r.left >= vw) continue;
                    var st = null;
                    try { st = getComputedStyle(n); } catch (e) {}
                    if (st && (st.display === 'none' || st.visibility === 'hidden' || Number(st.opacity) === 0)) continue;
                    var cx = Math.min(Math.max(r.left + r.width * 0.5, 4), vw - 4);
                    var cy = Math.min(Math.max(r.top + r.height * 0.5, 4), vh - 4);
                    if (curNode && (curNode.contains(n) || n.contains(curNode)) && Math.hypot(cx - curX, cy - curY) < 28) {
                        continue;
                    }
                    list.push({ node: n, rect: r, cx: cx, cy: cy });
                }
                return list;
            }

            function pickBest(cands) {
                var best = null;
                var bestScore = Infinity;
                for (var i = 0; i < cands.length; i++) {
                    var c = cands[i];
                    var dx = c.cx - curX;
                    var dy = c.cy - curY;
                    var primary = 0, cross = 0;
                    if (dir === 'down') {
                        if (dy <= 10) continue;
                        primary = dy; cross = Math.abs(dx);
                    } else if (dir === 'up') {
                        if (dy >= -10) continue;
                        primary = -dy; cross = Math.abs(dx);
                    } else if (dir === 'right') {
                        if (dx <= 10) continue;
                        primary = dx; cross = Math.abs(dy);
                    } else if (dir === 'left') {
                        if (dx >= -10) continue;
                        primary = -dx; cross = Math.abs(dy);
                    }
                    var score = primary + cross * 2.1;
                    if (score < bestScore) {
                        bestScore = score;
                        best = c;
                    }
                }
                return best;
            }

            var picked = pickBest(collectCandidates());
            var didScroll = false;

            if (!picked) {
                var sdx = (dir === 'right' ? step : (dir === 'left' ? -step : 0));
                var sdy = (dir === 'down' ? step : (dir === 'up' ? -step : 0));
                didScroll = performScroll(sdx, sdy);
                if (didScroll) {
                    // Re-scan after scroll so newly revealed buttons snap immediately
                    if (dir === 'down') curY = Math.max(20, curY - step * 0.85);
                    if (dir === 'up') curY = Math.min(vh - 20, curY + step * 0.85);
                    picked = pickBest(collectCandidates());
                }
            }

            if (picked) {
                window.__tvbpFocusedNode = picked.node;
                var r = picked.rect;
                if (r.top < 16 || r.bottom > vh - 16) {
                    try { picked.node.scrollIntoView({ block: 'center', inline: 'nearest', behavior: 'auto' }); } catch (e) {}
                    r = picked.node.getBoundingClientRect();
                }
                var fx = Math.min(Math.max(r.left + r.width * 0.5, 4), vw - 4);
                var fy = Math.min(Math.max(r.top + r.height * 0.5, 4), vh - 4);
                try {
                    picked.node.dispatchEvent(new MouseEvent('mousemove', { bubbles: true, cancelable: true, view: window, clientX: fx, clientY: fy }));
                    picked.node.dispatchEvent(new MouseEvent('mouseover', { bubbles: true, cancelable: true, view: window, clientX: fx, clientY: fy }));
                } catch (e) {}
                var tag = (picked.node.tagName || '').toUpperCase();
                var kind = (tag === 'INPUT' || tag === 'TEXTAREA' || picked.node.isContentEditable) ? 'text' : 'pointer';
                return JSON.stringify({
                    found: true,
                    scrolled: didScroll,
                    x: fx,
                    y: fy,
                    left: r.left,
                    top: r.top,
                    width: r.width,
                    height: r.height,
                    kind: kind
                });
            }

            return JSON.stringify({
                found: false,
                scrolled: didScroll,
                x: curX,
                y: curY,
                kind: 'default'
            });
        })();
        """
    }

    static func smartScrollScript(x: Double, y: Double, dx: Double, dy: Double) -> String {
        """
        (function() {
            var px = \(x), py = \(y), dx = \(dx), dy = \(dy);
            var vw = window.innerWidth || 1920, vh = window.innerHeight || 1080;
            var node = document.elementFromPoint(Math.min(Math.max(0, px), vw - 1), Math.min(Math.max(0, py), vh - 1));
            while (node && node !== document.body && node !== document.documentElement) {
                try {
                    var st = getComputedStyle(node);
                    var canY = dy !== 0 && (st.overflowY === 'auto' || st.overflowY === 'scroll') && node.scrollHeight > node.clientHeight + 4;
                    var canX = dx !== 0 && (st.overflowX === 'auto' || st.overflowX === 'scroll') && node.scrollWidth > node.clientWidth + 4;
                    if (canY || canX) {
                        var beforeY = node.scrollTop, beforeX = node.scrollLeft;
                        node.scrollBy({ left: dx, top: dy, behavior: 'auto' });
                        if (node.scrollTop !== beforeY || node.scrollLeft !== beforeX) return 'container';
                    }
                } catch (e) {}
                node = node.parentElement;
            }
            var wy = window.scrollY, wx = window.scrollX;
            window.scrollBy({ left: dx, top: dy, behavior: 'auto' });
            if (window.scrollY !== wy || window.scrollX !== wx) return 'window';
            return 'none';
        })();
        """
    }

    static func setInputValueScript(text: String, fieldID: String?, submit: Bool) -> String {
        let encodedText = jsonEncodedString(text)
        let encodedID = jsonEncodedString(fieldID ?? "")
        return """
        (function() {
            var text = \(encodedText);
            var targetID = \(encodedID);
            var shouldSubmit = \(submit ? "true" : "false");

            var el = window.__tvbpFocusedInput || document.activeElement;
            if (targetID && (!el || el.__tvbpFieldID !== targetID)) {
                var all = document.querySelectorAll('input, textarea, [contenteditable="true"]');
                for (var i = 0; i < all.length; i++) {
                    if (all[i].__tvbpFieldID === targetID) {
                        el = all[i];
                        break;
                    }
                }
            }
            if (!el) return JSON.stringify({ ok: false, reason: 'no-active-input' });

            try { el.focus(); } catch (e) {}

            if (el.isContentEditable) {
                el.innerText = text;
                el.dispatchEvent(new Event('input', { bubbles: true }));
            } else {
                var proto = Object.getPrototypeOf(el);
                var desc = Object.getOwnPropertyDescriptor(proto, 'value');
                if (desc && desc.set) {
                    desc.set.call(el, text);
                } else {
                    el.value = text;
                }
                if (el._valueTracker) {
                    el._valueTracker.setValue('');
                }
                el.dispatchEvent(new Event('input', { bubbles: true }));
                el.dispatchEvent(new Event('change', { bubbles: true }));
            }

            if (shouldSubmit) {
                var kd = new KeyboardEvent('keydown', { key: 'Enter', code: 'Enter', keyCode: 13, which: 13, bubbles: true, cancelable: true });
                var ku = new KeyboardEvent('keyup', { key: 'Enter', code: 'Enter', keyCode: 13, which: 13, bubbles: true, cancelable: true });
                el.dispatchEvent(kd);
                el.dispatchEvent(ku);
                if (el.form) {
                    if (typeof el.form.requestSubmit === 'function') {
                        try { el.form.requestSubmit(); } catch (e) { el.form.submit(); }
                    } else {
                        try { el.form.submit(); } catch (e) {}
                    }
                }
            }
            return JSON.stringify({ ok: true });
        })();
        """
    }

    static func extractActiveVideoScript(atX x: Double?, y: Double?) -> String {
        let xLiteral = x.map { String($0) } ?? "null"
        let yLiteral = y.map { String($0) } ?? "null"
        return """
        (function() {
            var px = \(xLiteral), py = \(yLiteral);
            var videos = Array.prototype.slice.call(document.querySelectorAll('video'));
            var chosen = null;

            if (px !== null && py !== null) {
                for (var i = 0; i < videos.length; i++) {
                    var r = videos[i].getBoundingClientRect();
                    if (px >= r.left && px <= r.right && py >= r.top && py <= r.bottom) {
                        chosen = videos[i];
                        break;
                    }
                }
            }
            if (!chosen) {
                videos.sort(function(a, b) {
                    var aScore = (!a.paused ? 1000000 : 0) + (a.clientWidth * a.clientHeight);
                    var bScore = (!b.paused ? 1000000 : 0) + (b.clientWidth * b.clientHeight);
                    return bScore - aScore;
                });
                chosen = videos[0] || null;
            }

            function resolveAbs(raw) {
                try { return new URL(raw, location.href).href; }
                catch (e) { return String(raw || ''); }
            }

            var out = [];
            if (chosen) {
                window.__tvbpActiveVideoElement = chosen;
                var src = chosen.currentSrc || chosen.src || '';
                if (!src) {
                    var s = chosen.querySelector('source[src]');
                    if (s) src = s.src;
                }
                var tracks = [];
                var tEls = chosen.querySelectorAll('track');
                for (var j = 0; j < tEls.length; j++) {
                    if (tEls[j].src) {
                        tracks.push({
                            urlString: resolveAbs(tEls[j].src),
                            label: tEls[j].label || tEls[j].srclang || ('Subtitle ' + (j + 1)),
                            language: tEls[j].srclang || '',
                            isDefault: !!tEls[j].default
                        });
                    }
                }
                out.push({
                    urlString: src ? (src.indexOf('blob:') === 0 ? src : resolveAbs(src)) : '',
                    pageURLString: String(location.href || ''),
                    source: 'dom',
                    durationSeconds: isFinite(chosen.duration) ? Number(chosen.duration) : 0,
                    currentTimeSeconds: isFinite(chosen.currentTime) ? Number(chosen.currentTime) : 0,
                    subtitleTracks: tracks
                });
            }

            var captured = window.__tvbpCapturedStreams || [];
            for (var k = captured.length - 1; k >= 0; k--) {
                out.push(captured[k]);
            }
            // Ask cross-origin video iframes (e.g. streamc.xyz) to report their internal video URLs too.
            var iframes = document.querySelectorAll('iframe');
            for (var fi = 0; fi < iframes.length; fi++) {
                try { iframes[fi].contentWindow.postMessage({ __tvbpBridge: 'extractVideo' }, '*'); } catch (e) {}
            }
            return JSON.stringify({ hasVideoElement: !!chosen, candidates: out });
        })();
        """
    }

    static let pauseAllVideosScript: String = """
    (function() {
        window.__tvbpNativeVideoLock = true;
        var vids = document.querySelectorAll('video, audio');
        for (var i = 0; i < vids.length; i++) {
            try { vids[i].pause(); } catch (e) {}
        }
        var frames = document.querySelectorAll('iframe');
        for (var fi = 0; fi < frames.length; fi++) {
            try { frames[fi].contentWindow.postMessage({ __tvbpBridge: 'pauseVideos' }, '*'); } catch (e) {}
        }
    })();
    """

    static func resumePageVideoScript(seekTo seconds: Double?) -> String {
        let seekJS: String
        let secLiteral: String
        if let seconds, seconds.isFinite, seconds >= 1.0 {
            seekJS = "if (v && isFinite(v.duration) && v.duration > 0) { v.currentTime = Math.min(\(seconds), v.duration - 0.5); }"
            secLiteral = String(seconds)
        } else {
            seekJS = ""
            secLiteral = "null"
        }
        return """
        (function() {
            window.__tvbpNativeVideoLock = false;
            var v = window.__tvbpActiveVideoElement || document.querySelector('video');
            \(seekJS)
            if (v) {
                try { v.play(); } catch (e) {}
            }
            var frames = document.querySelectorAll('iframe');
            for (var fi = 0; fi < frames.length; fi++) {
                try { frames[fi].contentWindow.postMessage({ __tvbpBridge: 'resumeVideos', seconds: \(secLiteral) }, '*'); } catch (e) {}
            }
        })();
        """
    }

    static let enterCSSVideoFullscreenScript: String = """
    (function() {
        function saveAndApply(el, rules) {
            if (!el || !el.style) return;
            if (!el.hasAttribute('data-tvbp-fs-saved')) {
                el.setAttribute('data-tvbp-fs-saved', el.getAttribute('style') || '');
            }
            for (var k in rules) {
                if (Object.prototype.hasOwnProperty.call(rules, k)) {
                    el.style.setProperty(k, rules[k], 'important');
                }
            }
        }
        function promoteAncestors(el) {
            var p = el && el.parentElement;
            while (p && p !== document.documentElement) {
                saveAndApply(p, {
                    'overflow': 'visible',
                    'transform': 'none',
                    'filter': 'none',
                    'backdrop-filter': 'none',
                    'perspective': 'none',
                    'contain': 'none',
                    'will-change': 'auto',
                    'clip-path': 'none',
                    'mask': 'none',
                    'opacity': '1',
                    'z-index': '2147483646'
                });
                p.classList.add('__tvbp_fs_ancestor');
                p = p.parentElement;
            }
            if (document.documentElement) {
                saveAndApply(document.documentElement, { 'overflow': 'hidden' });
                document.documentElement.classList.add('__tvbp_fs_ancestor');
            }
            if (document.body) {
                saveAndApply(document.body, { 'overflow': 'hidden' });
                document.body.classList.add('__tvbp_fs_ancestor');
            }
        }
        var fsRules = {
            'position': 'fixed',
            'top': '0',
            'left': '0',
            'right': '0',
            'bottom': '0',
            'width': '100vw',
            'height': '100vh',
            'min-width': '100vw',
            'min-height': '100vh',
            'max-width': 'none',
            'max-height': 'none',
            'margin': '0',
            'padding': '0',
            'border': '0',
            'transform': 'none',
            'z-index': '2147483647',
            'background': '#000',
            'object-fit': 'contain',
            'display': 'block',
            'visibility': 'visible',
            'opacity': '1'
        };

        var v = window.__tvbpActiveVideoElement || document.querySelector('video');
        if (v) {
            var vr = v.getBoundingClientRect();
            if (vr.width >= 120 && vr.height >= 80) {
                window.__tvbpActiveVideoElement = v;
                promoteAncestors(v);
                saveAndApply(v, fsRules);
                v.classList.add('__tvbp_fs_video');
                try { v.play(); } catch (e) {}
                var vr2 = v.getBoundingClientRect();
                return 'video:' + Math.round(vr2.width) + 'x' + Math.round(vr2.height);
            }
        }

        // Cross-origin embed players (e.g. vsmov.com -> streamvsmov.com, nguonc.com -> streamc.xyz)
        var frames = Array.prototype.slice.call(document.querySelectorAll('iframe'));
        var bestFrame = null;
        var bestScore = -1;
        for (var i = 0; i < frames.length; i++) {
            var f = frames[i];
            var r = f.getBoundingClientRect();
            if (r.width < 200 || r.height < 120) continue;
            var srcLower = String(f.src || '').toLowerCase();
            var sc = r.width * r.height;
            if (srcLower.indexOf('stream') !== -1 || srcLower.indexOf('embed') !== -1 || srcLower.indexOf('video') !== -1 || srcLower.indexOf('player') !== -1) {
                sc += 5000000;
            }
            if (f.closest && f.closest('#dooplay_player_response, .dooplay_player, #playcontainer, .player')) {
                sc += 5000000;
            }
            if (sc > bestScore) {
                bestScore = sc;
                bestFrame = f;
            }
        }
        if (bestFrame) {
            promoteAncestors(bestFrame);
            saveAndApply(bestFrame, fsRules);
            bestFrame.classList.add('__tvbp_fs_video');
            try { bestFrame.contentWindow.postMessage({ __tvbpBridge: 'enterCSSFullscreen' }, '*'); } catch (e) {}
            var fr2 = bestFrame.getBoundingClientRect();
            return 'iframe:' + Math.round(fr2.width) + 'x' + Math.round(fr2.height);
        }
        return 'none';
    })();
    """

    static let exitCSSVideoFullscreenScript: String = """
    (function() {
        var saved = document.querySelectorAll('[data-tvbp-fs-saved]');
        for (var i = 0; i < saved.length; i++) {
            var prev = saved[i].getAttribute('data-tvbp-fs-saved');
            saved[i].removeAttribute('data-tvbp-fs-saved');
            if (prev) {
                saved[i].setAttribute('style', prev);
            } else {
                saved[i].removeAttribute('style');
            }
            saved[i].classList.remove('__tvbp_fs_video');
            saved[i].classList.remove('__tvbp_fs_ancestor');
        }
        var vids = document.querySelectorAll('.__tvbp_fs_video');
        for (var j = 0; j < vids.length; j++) {
            vids[j].classList.remove('__tvbp_fs_video');
        }
        var ancs = document.querySelectorAll('.__tvbp_fs_ancestor');
        for (var k = 0; k < ancs.length; k++) {
            ancs[k].classList.remove('__tvbp_fs_ancestor');
        }
        var frames = document.querySelectorAll('iframe');
        for (var fi = 0; fi < frames.length; fi++) {
            try { frames[fi].contentWindow.postMessage({ __tvbpBridge: 'exitCSSFullscreen' }, '*'); } catch (e) {}
        }
        return 'ok';
    })();
    """

    static func controlInlineVideoScript(action: String) -> String {
        let encoded = jsonEncodedString(action)
        return """
        (function() {
            var act = \(encoded);
            var v = window.__tvbpActiveVideoElement || document.querySelector('video');
            if (v) {
                if (act === 'togglePlay') {
                    if (v.paused) { v.play(); } else { v.pause(); }
                } else if (act === 'seekForward') {
                    v.currentTime = Math.min((v.currentTime || 0) + 10, isFinite(v.duration) ? v.duration : (v.currentTime || 0) + 10);
                } else if (act === 'seekBackward') {
                    v.currentTime = Math.max((v.currentTime || 0) - 10, 0);
                }
                return;
            }
            var frames = document.querySelectorAll('iframe');
            for (var fi = 0; fi < frames.length; fi++) {
                try { frames[fi].contentWindow.postMessage({ __tvbpBridge: 'controlVideo', action: act }, '*'); } catch (e) {}
            }
        })();
        """
    }

    static func scrollScript(dx: Double, dy: Double) -> String {
        "window.scrollBy({ left: \(dx), top: \(dy), behavior: 'auto' });"
    }

    static func jsonEncodedString(_ value: String) -> String {
        if let data = try? JSONSerialization.data(withJSONObject: [value], options: []),
           let arrayStr = String(data: data, encoding: .utf8),
           arrayStr.count >= 2 {
            return String(arrayStr.dropFirst().dropLast())
        }
        return "\"\""
    }
}
