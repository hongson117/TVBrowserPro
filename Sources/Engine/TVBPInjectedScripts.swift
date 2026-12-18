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
        window.__tvbpNativeVideoLock = false;
        window.__tvbpCapturedStreams = window.__tvbpCapturedStreams || [];
        window.__tvbpFocusedInput = null;
        window.__tvbpFocusedFieldID = '';

        function post(channel, payload) {
            try {
                if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers[channel]) {
                    window.webkit.messageHandlers[channel].postMessage(payload);
                }
            } catch (e) {}
        }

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

        function requestNativeFullscreenForElement(el) {
            var video = null;
            if (el && el.tagName === 'VIDEO') {
                video = el;
            } else if (el && el.querySelector) {
                video = el.querySelector('video');
            }
            if (!video) {
                video = document.querySelector('video');
            }
            var src = '';
            var duration = 0;
            var currentTime = 0;
            var tracks = [];
            if (video) {
                src = video.currentSrc || video.src || '';
                if (!src) {
                    var sourceEl = video.querySelector('source[src]');
                    if (sourceEl) src = sourceEl.src;
                }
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
            post('tvbpFullscreen', {
                urlString: src ? (src.indexOf('blob:') === 0 ? src : resolveAbsoluteURL(src)) : '',
                pageURLString: String(location.href || ''),
                durationSeconds: duration,
                currentTimeSeconds: currentTime,
                subtitleTracks: tracks
            });
        }

        ['requestFullscreen', 'webkitRequestFullscreen', 'webkitEnterFullscreen'].forEach(function(fnName) {
            if (window.Element && Element.prototype[fnName]) {
                var origFS = Element.prototype[fnName];
                Element.prototype[fnName] = function() {
                    requestNativeFullscreenForElement(this);
                    try { return origFS.apply(this, arguments); }
                    catch (e) { return Promise.resolve(); }
                };
            }
            if (window.HTMLVideoElement && HTMLVideoElement.prototype[fnName]) {
                var origVFS = HTMLVideoElement.prototype[fnName];
                HTMLVideoElement.prototype[fnName] = function() {
                    requestNativeFullscreenForElement(this);
                    try { return origVFS.apply(this, arguments); }
                    catch (e) { return Promise.resolve(); }
                };
            }
        });

        // 3. Focused text-input tracker for iPhone Keyboard sync
        function isEditableInput(el) {
            if (!el) return false;
            var tag = (el.tagName || '').toUpperCase();
            if (tag === 'TEXTAREA' || el.isContentEditable) return true;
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
        let escapedCSS = AdBlockEngine.cosmeticHideCSS
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "`", with: "\\`")
            .replacingOccurrences(of: "$", with: "\\$")
        return """
        (function() {
            var id = '__tvbp_adblock_css';
            var existing = document.getElementById(id);
            if (!\(enabled ? "true" : "false")) {
                if (existing) existing.remove();
                return;
            }
            if (existing) return;
            var style = document.createElement('style');
            style.id = id;
            style.textContent = `\(escapedCSS)`;
            (document.head || document.documentElement).appendChild(style);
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
            var el = document.elementFromPoint(x, y);
            if (el && el.shadowRoot && typeof el.shadowRoot.elementFromPoint === 'function') {
                var sEl = el.shadowRoot.elementFromPoint(x, y);
                if (sEl) el = sEl;
            }
            if (!el) return JSON.stringify({ isTextInput: false, isVideo: false, fieldID: '', value: '', placeholder: '', inputType: 'text' });

            function isEditable(node) {
                if (!node) return false;
                var tag = (node.tagName || '').toUpperCase();
                if (tag === 'TEXTAREA' || node.isContentEditable) return true;
                if (tag === 'INPUT') {
                    var type = (node.getAttribute('type') || 'text').toLowerCase();
                    return ['button', 'submit', 'checkbox', 'radio', 'image', 'reset', 'file', 'hidden'].indexOf(type) === -1;
                }
                return false;
            }

            var target = (el.closest && el.closest('a, button, input, textarea, select, [role="button"], [role="link"], [role="tab"], label, video')) || el;
            if (typeof target.focus === 'function') {
                try { target.focus(); } catch (e) {}
            }

            ['pointerdown', 'mousedown', 'pointerup', 'mouseup', 'click'].forEach(function(type) {
                try {
                    var ev = new MouseEvent(type, {
                        view: window, bubbles: true, cancelable: true,
                        clientX: x, clientY: y, screenX: x, screenY: y, buttons: 1
                    });
                    target.dispatchEvent(ev);
                } catch (e) {}
            });
            if (typeof target.click === 'function' && target.tagName !== 'A') {
                try { target.click(); } catch (e) {}
            }

            var editable = isEditable(target) ? target : (isEditable(el) ? el : (isEditable(document.activeElement) ? document.activeElement : null));
            var isVideo = (target.tagName === 'VIDEO') || (el.tagName === 'VIDEO') || !!(target.closest && target.closest('video'));

            if (editable) {
                if (!editable.__tvbpFieldID) {
                    editable.__tvbpFieldID = 'f_' + Math.random().toString(36).slice(2, 10);
                }
                window.__tvbpFocusedInput = editable;
                window.__tvbpFocusedFieldID = editable.__tvbpFieldID;
                return JSON.stringify({
                    isTextInput: true,
                    isVideo: false,
                    fieldID: editable.__tvbpFieldID,
                    value: String(editable.value !== undefined ? editable.value : (editable.innerText || '')),
                    placeholder: String(editable.getAttribute('placeholder') || editable.getAttribute('aria-label') || ''),
                    inputType: String(editable.getAttribute('type') || (editable.tagName || 'text').toLowerCase())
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
    })();
    """

    static func resumePageVideoScript(seekTo seconds: Double?) -> String {
        let seekJS: String
        if let seconds, seconds.isFinite, seconds >= 0 {
            seekJS = "if (v && isFinite(v.duration) && v.duration > 0) { v.currentTime = Math.min(\(seconds), v.duration - 0.5); }"
        } else {
            seekJS = ""
        }
        return """
        (function() {
            window.__tvbpNativeVideoLock = false;
            var v = window.__tvbpActiveVideoElement || document.querySelector('video');
            \(seekJS)
            if (v) {
                try { v.play(); } catch (e) {}
            }
        })();
        """
    }

    static let enterCSSVideoFullscreenScript: String = """
    (function() {
        var v = window.__tvbpActiveVideoElement || document.querySelector('video');
        if (!v) return 'none';
        window.__tvbpActiveVideoElement = v;
        if (!document.getElementById('__tvbp_css_fs')) {
            var style = document.createElement('style');
            style.id = '__tvbp_css_fs';
            style.textContent = '.__tvbp_fs_video { position: fixed !important; inset: 0 !important; width: 100vw !important; height: 100vh !important; max-width: none !important; max-height: none !important; z-index: 2147483647 !important; background: #000 !important; object-fit: contain !important; }';
            (document.head || document.documentElement).appendChild(style);
        }
        v.classList.add('__tvbp_fs_video');
        try { v.play(); } catch (e) {}
        return 'ok';
    })();
    """

    static let exitCSSVideoFullscreenScript: String = """
    (function() {
        var vids = document.querySelectorAll('.__tvbp_fs_video');
        for (var i = 0; i < vids.length; i++) {
            vids[i].classList.remove('__tvbp_fs_video');
        }
        return 'ok';
    })();
    """

    static func controlInlineVideoScript(action: String) -> String {
        let encoded = jsonEncodedString(action)
        return """
        (function() {
            var v = window.__tvbpActiveVideoElement || document.querySelector('video');
            if (!v) return;
            var act = \(encoded);
            if (act === 'togglePlay') {
                if (v.paused) { v.play(); } else { v.pause(); }
            } else if (act === 'seekForward') {
                v.currentTime = Math.min((v.currentTime || 0) + 10, isFinite(v.duration) ? v.duration : (v.currentTime || 0) + 10);
            } else if (act === 'seekBackward') {
                v.currentTime = Math.max((v.currentTime || 0) - 10, 0);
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
