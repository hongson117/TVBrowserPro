import Foundation

enum iPhoneRemoteWebUI {
    static func renderHTML(logPort: UInt16) -> String {
        """
        <!DOCTYPE html>
        <html lang="vi">
        <head>
        <meta charset="utf-8" />
        <meta name="viewport" content="width=device-width, initial-scale=1, maximum-scale=1, user-scalable=no, viewport-fit=cover" />
        <meta name="apple-mobile-web-app-capable" content="yes" />
        <meta name="apple-mobile-web-app-status-bar-style" content="black-translucent" />
        <title>TV Browser Pro · iPhone Remote</title>
        <style>
          :root { color-scheme: dark; --bg:#080c14; --card:#121928; --card2:#1a2438; --accent:#38bdf8; --accent2:#6366f1; --text:#f1f5f9; --muted:#94a3b8; --border:rgba(255,255,255,0.09); }
          * { box-sizing:border-box; -webkit-tap-highlight-color:transparent; }
          body { margin:0; padding:14px 14px calc(24px + env(safe-area-inset-bottom)); font-family:-apple-system, BlinkMacSystemFont, "SF Pro Text", sans-serif; background:radial-gradient(circle at top, #13203b 0%, var(--bg) 58%); color:var(--text); }
          .topbar { display:flex; align-items:center; justify-content:space-between; margin-bottom:12px; }
          .brand { font-size:17px; font-weight:700; letter-spacing:-0.2px; }
          .pill { font-size:11px; padding:4px 9px; border-radius:999px; background:rgba(56,189,248,0.16); color:var(--accent); text-decoration:none; border:1px solid rgba(56,189,248,0.3); }
          .card { background:var(--card); border:1px solid var(--border); border-radius:16px; padding:12px; margin-bottom:12px; }
          .row { display:flex; gap:8px; align-items:center; }
          input[type="text"], textarea { width:100%; background:#0b111e; color:var(--text); border:1px solid var(--border); border-radius:12px; padding:11px 13px; font-size:16px; font-family:inherit; outline:none; }
          input:focus, textarea:focus { border-color:var(--accent); }
          button { background:var(--card2); color:var(--text); border:1px solid var(--border); border-radius:12px; padding:10px 12px; font-size:14px; font-weight:600; cursor:pointer; }
          button.primary { background:linear-gradient(135deg, var(--accent), var(--accent2)); border:none; color:#fff; }
          button:active { transform:scale(0.97); }
          .grid4 { display:grid; grid-template-columns:repeat(4, 1fr); gap:8px; margin-top:10px; }
          .grid3 { display:grid; grid-template-columns:repeat(3, 1fr); gap:8px; margin-top:8px; }
          #trackpad { height:210px; border-radius:14px; background:linear-gradient(180deg, #10192b, #0c1220); border:1px solid rgba(56,189,248,0.22); touch-action:none; display:flex; flex-direction:column; align-items:center; justify-content:center; color:var(--muted); user-select:none; }
          #trackpad .hint { font-size:13px; pointer-events:none; }
          #input-card { display:none; border-color:rgba(56,189,248,0.55); background:#102036; }
          .section-title { font-size:12px; font-weight:700; text-transform:uppercase; letter-spacing:0.6px; color:var(--muted); margin-bottom:8px; display:flex; justify-content:space-between; }
          .list-item { display:flex; align-items:center; justify-content:space-between; gap:8px; padding:9px 10px; border-radius:10px; background:#0d1422; margin-bottom:6px; border:1px solid var(--border); }
          .list-item.active { border-color:var(--accent); background:#112238; }
          .truncate { overflow:hidden; text-overflow:ellipsis; white-space:nowrap; font-size:14px; }
          .sub { font-size:11px; color:var(--muted); }
          .ws-status { font-size:11px; color:var(--muted); }
        </style>
        </head>
        <body>
          <div class="topbar">
            <div>
              <div class="brand">TV Browser Pro</div>
              <div class="ws-status" id="status-line">Đang kết nối Apple TV...</div>
            </div>
            <a class="pill" id="log-link" href="#" target="_blank">Log Port :\(logPort)</a>
          </div>

          <div class="card" id="update-card" style="display:none; border-color:rgba(251,191,36,0.55); background:#231b0e;">
            <div class="section-title"><span style="color:#fbbf24;">Cập nhật mới trên GitHub</span><span id="update-ver"></span></div>
            <div id="update-status" style="font-size:13px; margin-bottom:10px; color:#fde68a;"></div>
            <div class="row">
              <a id="btn-download-ipa" class="pill" style="flex:1; text-align:center; padding:10px; font-size:14px; font-weight:700; background:linear-gradient(135deg,#f59e0b,#ea580c); color:#fff; border:none;" href="#" target="_blank">Tải TVBrowserPro.ipa</a>
              <button id="btn-check-update">Kiểm tra lại</button>
            </div>
          </div>

          <div class="card">
            <div class="section-title"><span>URL / Google Search</span><span id="mode-badge">Cursor Mode</span></div>
            <div class="row">
              <input id="omnibox" type="text" placeholder="Nhập URL hoặc tìm trên Google..." autocomplete="off" autocorrect="off" autocapitalize="off" />
            </div>
            <div class="grid3">
              <button class="primary" id="btn-go">Mở</button>
              <button id="btn-go-newtab">+ Tab mới</button>
              <button id="btn-home">Home</button>
            </div>
          </div>

          <div class="card" id="input-card">
            <div class="section-title"><span>Bàn phím iPhone cho ô nhập trên TV</span><span id="input-label">Text</span></div>
            <textarea id="field-text" rows="2" placeholder="Nhập nội dung cho ô đang chọn trên Apple TV..."></textarea>
            <div class="grid3">
              <button id="btn-send-text">Gửi chữ</button>
              <button class="primary" id="btn-send-submit">Gửi + Enter</button>
              <button id="btn-hide-input">Ẩn</button>
            </div>
          </div>

          <div class="card">
            <div class="section-title"><span>Trackpad & Con trỏ TV</span><span id="ws-pill">WS</span></div>
            <div id="trackpad">
              <div class="hint">Vuốt để di chuyển con trỏ · Chạm để Click · Chạm đúp để Video Fullscreen</div>
            </div>
            <div class="grid3" style="margin-top:10px;">
              <div></div>
              <button id="btn-dpad-up">▲ Lên</button>
              <div></div>
              <button id="btn-dpad-left">◄ Trái</button>
              <button class="primary" id="btn-dpad-ok">Select (Nhấn)</button>
              <button id="btn-dpad-right">Phải ►</button>
              <div></div>
              <button id="btn-dpad-down">▼ Xuống</button>
              <div></div>
            </div>
            <div class="grid4">
              <button id="btn-scroll-up">Cuộn lên</button>
              <button id="btn-scroll-down">Cuộn xuống</button>
              <button id="btn-toggle-mode">Đổi chế độ</button>
              <button id="btn-video-fs">Video Full</button>
            </div>
            <div class="grid4">
              <button id="btn-back">← Lùi</button>
              <button id="btn-forward">Tiến →</button>
              <button id="btn-reload">↻ Tải lại</button>
              <button id="btn-bookmark">★ Lưu</button>
            </div>
          </div>

          <div class="card">
            <div class="section-title"><span>Tabs đang mở</span><button id="btn-new-tab" style="padding:4px 10px;font-size:12px;">+ Tab</button></div>
            <div id="tabs-list"></div>
          </div>

          <div class="card">
            <div class="section-title"><span>Bookmarks</span></div>
            <div id="bookmarks-list"></div>
          </div>

          <script>
            const logLink = document.getElementById('log-link');
            logLink.href = location.protocol + '//' + location.hostname + ':\(logPort)/';

            let ws = null;
            let currentFieldID = '';
            let lastTouch = null;
            let touchMoved = false;
            let lastTapTime = 0;

            function connectWS() {
              try {
                const proto = location.protocol === 'https:' ? 'wss:' : 'ws:';
                ws = new WebSocket(proto + '//' + location.host + '/ws/trackpad');
                ws.onopen = () => { document.getElementById('ws-pill').textContent = 'WS LIVE'; };
                ws.onclose = () => {
                  document.getElementById('ws-pill').textContent = 'HTTP';
                  setTimeout(connectWS, 2500);
                };
              } catch (_) {}
            }

            function sendTrackpad(payload) {
              const str = JSON.stringify(payload);
              if (ws && ws.readyState === WebSocket.OPEN) {
                ws.send(str);
              } else {
                fetch('/api/trackpad', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: str }).catch(() => {});
              }
            }

            async function postJSON(path, body) {
              await fetch(path, {
                method: 'POST',
                headers: { 'Content-Type': 'application/json' },
                body: JSON.stringify(body)
              });
              setTimeout(pollState, 180);
            }

            const pad = document.getElementById('trackpad');
            pad.addEventListener('touchstart', (e) => {
              if (e.touches.length === 1) {
                lastTouch = { x: e.touches[0].clientX, y: e.touches[0].clientY };
                touchMoved = false;
              }
            }, { passive: false });

            pad.addEventListener('touchmove', (e) => {
              e.preventDefault();
              if (e.touches.length === 1 && lastTouch) {
                const dx = (e.touches[0].clientX - lastTouch.x) * 2.2;
                const dy = (e.touches[0].clientY - lastTouch.y) * 2.2;
                if (Math.abs(dx) > 1.5 || Math.abs(dy) > 1.5) {
                  touchMoved = true;
                  sendTrackpad({ type: 'move', dx, dy });
                }
                lastTouch = { x: e.touches[0].clientX, y: e.touches[0].clientY };
              }
            }, { passive: false });

            pad.addEventListener('touchend', () => {
              if (!touchMoved) {
                const now = Date.now();
                if (now - lastTapTime < 320) {
                  sendTrackpad({ type: 'dblclick' });
                  lastTapTime = 0;
                } else {
                  sendTrackpad({ type: 'click' });
                  lastTapTime = now;
                }
              }
              lastTouch = null;
            });

            document.getElementById('btn-go').onclick = () => {
              const v = document.getElementById('omnibox').value.trim();
              if (v) postJSON('/api/navigate', { input: v, newTab: false });
            };
            document.getElementById('btn-go-newtab').onclick = () => {
              const v = document.getElementById('omnibox').value.trim();
              if (v) postJSON('/api/navigate', { input: v, newTab: true });
            };
            document.getElementById('omnibox').addEventListener('keydown', (e) => {
              if (e.key === 'Enter') document.getElementById('btn-go').click();
            });
            document.getElementById('btn-home').onclick = () => postJSON('/api/action', { action: 'home' });
            document.getElementById('btn-back').onclick = () => postJSON('/api/action', { action: 'back' });
            document.getElementById('btn-forward').onclick = () => postJSON('/api/action', { action: 'forward' });
            document.getElementById('btn-reload').onclick = () => postJSON('/api/action', { action: 'reload' });
            document.getElementById('btn-bookmark').onclick = () => postJSON('/api/action', { action: 'toggleBookmark' });
            document.getElementById('btn-toggle-mode').onclick = () => postJSON('/api/action', { action: 'toggleCursorMode' });
            document.getElementById('btn-video-fs').onclick = () => postJSON('/api/action', { action: 'fullscreenVideo' });
            document.getElementById('btn-new-tab').onclick = () => postJSON('/api/action', { action: 'newTab' });
            document.getElementById('btn-check-update').onclick = () => postJSON('/api/action', { action: 'checkUpdate' });
            document.getElementById('btn-scroll-up').onclick = () => sendTrackpad({ type: 'scroll', dx: 0, dy: -260 });
            document.getElementById('btn-scroll-down').onclick = () => sendTrackpad({ type: 'scroll', dx: 0, dy: 260 });
            document.getElementById('btn-dpad-up').onclick = () => postJSON('/api/action', { action: 'dpadUp' });
            document.getElementById('btn-dpad-down').onclick = () => postJSON('/api/action', { action: 'dpadDown' });
            document.getElementById('btn-dpad-left').onclick = () => postJSON('/api/action', { action: 'dpadLeft' });
            document.getElementById('btn-dpad-right').onclick = () => postJSON('/api/action', { action: 'dpadRight' });
            document.getElementById('btn-dpad-ok').onclick = () => postJSON('/api/action', { action: 'dpadSelect' });

            document.getElementById('btn-send-text').onclick = () => {
              postJSON('/api/input', { text: document.getElementById('field-text').value, fieldID: currentFieldID, submit: false });
            };
            document.getElementById('btn-send-submit').onclick = () => {
              postJSON('/api/input', { text: document.getElementById('field-text').value, fieldID: currentFieldID, submit: true });
            };
            document.getElementById('btn-hide-input').onclick = () => {
              document.getElementById('input-card').style.display = 'none';
            };

            async function pollState() {
              try {
                const res = await fetch('/api/state');
                const st = await res.json();
                document.getElementById('status-line').textContent = (st.activeTitle || 'Home') + (st.activeURL ? ' · ' + st.activeURL : '');
                document.getElementById('mode-badge').textContent = st.cursorMode || 'Cursor Mode';

                const updCard = document.getElementById('update-card');
                if (st.update && st.update.updateAvailable) {
                  updCard.style.display = 'block';
                  document.getElementById('update-ver').textContent = (st.update.latestTag || '') + ' ' + (st.update.ipaSize || '');
                  document.getElementById('update-status').textContent = st.update.statusText || '';
                  document.getElementById('btn-download-ipa').href = st.update.ipaDownloadURL || st.update.releasesPageURL || '#';
                } else {
                  updCard.style.display = 'none';
                }

                const inputCard = document.getElementById('input-card');
                if (st.activeInput && st.activeInput.isFocused) {
                  inputCard.style.display = 'block';
                  document.getElementById('input-label').textContent = st.activeInput.placeholder || st.activeInput.inputType || 'Input';
                  if (st.activeInput.fieldID !== currentFieldID) {
                    currentFieldID = st.activeInput.fieldID || '';
                    document.getElementById('field-text').value = st.activeInput.value || '';
                  }
                } else {
                  currentFieldID = '';
                  inputCard.style.display = 'none';
                }

                const tabsEl = document.getElementById('tabs-list');
                tabsEl.innerHTML = '';
                (st.tabs || []).forEach((t) => {
                  const row = document.createElement('div');
                  row.className = 'list-item' + (t.isActive ? ' active' : '');
                  const info = document.createElement('div');
                  info.style.flex = '1';
                  info.style.minWidth = '0';
                  info.innerHTML = '<div class="truncate"></div><div class="sub truncate"></div>';
                  info.children[0].textContent = t.title || 'Home';
                  info.children[1].textContent = t.urlString || 'Home Screen';
                  info.onclick = () => postJSON('/api/action', { action: 'selectTab', tabID: t.id });
                  const closeBtn = document.createElement('button');
                  closeBtn.textContent = '✕';
                  closeBtn.style.padding = '6px 10px';
                  closeBtn.onclick = (ev) => { ev.stopPropagation(); postJSON('/api/action', { action: 'closeTab', tabID: t.id }); };
                  row.append(info, closeBtn);
                  tabsEl.appendChild(row);
                });

                const bmEl = document.getElementById('bookmarks-list');
                bmEl.innerHTML = '';
                (st.bookmarks || []).forEach((b) => {
                  const row = document.createElement('div');
                  row.className = 'list-item';
                  const info = document.createElement('div');
                  info.style.flex = '1';
                  info.style.minWidth = '0';
                  info.innerHTML = '<div class="truncate"></div><div class="sub truncate"></div>';
                  info.children[0].textContent = b.title;
                  info.children[1].textContent = b.urlString;
                  info.onclick = () => postJSON('/api/navigate', { input: b.urlString, newTab: false });
                  row.appendChild(info);
                  bmEl.appendChild(row);
                });
              } catch (_) {}
            }

            connectWS();
            pollState();
            setInterval(pollState, 2000);
          </script>
        </body>
        </html>
        """
    }
}
