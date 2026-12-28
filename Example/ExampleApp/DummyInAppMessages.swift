import Foundation

/// Sample in-app messages, one per layout, shown with `AppPushService.Debug.showInAppMessage`.
/// They run as test previews: no console, no triggers, no analytics. Each is one entry of the
/// CDN's `inapp/{lang}.json` `messages` array, so they also show what a template looks like.
enum DummyInAppMessages {

    struct Sample: Identifiable {
        let label: String
        let json: String
        var id: String { label }
    }

    static let all: [Sample] = [
        Sample(label: "Top banner", json: topBanner()),
        Sample(label: "Bottom banner", json: bottomBanner()),
        Sample(label: "Modal", json: modal()),
        Sample(label: "Full screen", json: fullScreen()),
        Sample(label: "Custom HTML (centred)", json: customHtml()),
        Sample(label: "Multi-page carousel", json: carousel()),
        Sample(label: "Location prompt (full screen)", json: locationPrompt())
    ]

    // MARK: - Shared page parts

    /// Light and dark colours follow `data-aoa-theme`, which the SDK sets before the first paint.
    private static let css = """
        :root { --bg:#ffffff; --fg:#1d1d1f; --muted:#66666e; --accent:#5b4cf0; --line:rgba(127,127,127,.35); }
        [data-aoa-theme="dark"] { --bg:#1f1f25; --fg:#f2f2f6; --muted:#a3a3ad; --accent:#8b80ff; }
        * { box-sizing:border-box; }
        [hidden] { display:none !important; }
        body { margin:0; font-family:system-ui,-apple-system,Roboto,sans-serif; background:var(--bg); color:var(--fg); }
        h1 { font-size:20px; margin:0 0 6px; }
        p { font-size:15px; line-height:1.45; color:var(--muted); margin:0 0 14px; }
        .btn { display:block; width:100%; border:0; border-radius:12px; padding:12px 16px; margin-top:8px;
               font-size:16px; font-weight:600; background:var(--accent); color:#fff; font-family:inherit; }
        .btn.ghost { background:transparent; color:var(--fg); border:1px solid var(--line); }
        .x { position:absolute; top:8px; right:8px; width:32px; height:32px; border:0; border-radius:16px;
             background:transparent; color:var(--muted); font-size:22px; line-height:32px; }
        """

    /// Tells the SDK the page is ready; `firstPage` is counted as the first page view.
    private static func rendered(_ firstPage: String) -> String {
        "<script>window.addEventListener('load', function () { AppsOnAirIam.rendered(undefined, { page_id: '\(firstPage)' }); });</script>"
    }

    private static func page(_ body: String, head: String = "", css extra: String = "", firstPage: String = "main") -> String {
        "<!doctype html><html><head><meta charset=\"utf-8\">\(head)<style>\(css)\(extra)</style></head><body>\(body)\(rendered(firstPage))</body></html>"
    }

    private static func action(_ id: String, _ type: String, _ extra: [String: Any] = [:]) -> [String: Any] {
        extra.merging(["id": id, "type": type]) { _, new in new }
    }

    private static func message(_ id: String, _ layout: String, _ html: String,
                                _ actions: [[String: Any]], style: [String: Any]? = nil) -> String {
        var obj: [String: Any] = ["id": id, "layout": layout, "html": html, "actions": actions]
        if let style { obj["style"] = style }
        let data = try! JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys])
        return String(decoding: data, as: UTF8.self)
    }

    /// Row used by both banners.
    private static let bannerCss = """
        .row { display:flex; align-items:center; gap:12px; padding:14px 16px; }
        .icon { font-size:28px; }
        .text { flex:1; display:flex; flex-direction:column; font-size:15px; }
        .text span { color:var(--muted); font-size:13px; margin-top:2px; }
        .cta { border:0; border-radius:10px; padding:9px 14px; font-weight:600; background:var(--accent); color:#fff; }
        """

    // MARK: - Samples

    /// Slides down from the top, leaves the app usable, closes itself after 8 s or on swipe up.
    private static func topBanner() -> String {
        message(
            "demo-top-banner", "BANNER_TOP",
            page("""
                <div class="row">
                  <div class="icon">🚚</div>
                  <div class="text"><b>Free delivery today</b><span>On every order over ₹499.</span></div>
                  <button class="cta" data-aoa-action="shop">Shop</button>
                </div>
                """, css: bannerCss),
            [action("shop", "OPEN_URL", ["url": "https://www.appsonair.com", "target": "BROWSER"])],
            style: ["auto_dismiss_seconds": 8]
        )
    }

    /// Bottom banner with a custom action: its name and data reach the app's click listener.
    private static func bottomBanner() -> String {
        message(
            "demo-bottom-banner", "BANNER_BOTTOM",
            page("""
                <div class="row">
                  <div class="icon">🎁</div>
                  <div class="text"><b>You earned 50 coins</b><span>Swipe down to dismiss.</span></div>
                  <button class="cta" data-aoa-action="claim">Claim</button>
                </div>
                """, css: bannerCss),
            [action("claim", "CUSTOM", ["name": "claim_reward", "data": ["coins": 50, "source": "demo"]])]
        )
    }

    /// Centred card over a dim backdrop. Scales its own text by `font_scale`. The `aoa-font-scale`
    /// tag tells the Android SDK not to zoom the text again; iOS never zooms page text. Kept so
    /// the same template works on both.
    private static func modal() -> String {
        message(
            "demo-modal", "MODAL",
            page("""
                <div style="position:relative; padding:24px 20px 20px; text-align:center">
                  <button class="x" data-aoa-action="close" aria-label="Close">×</button>
                  <div style="font-size:44px">🔔</div>
                  <h1>Never miss an update</h1>
                  <p>Turn on notifications to hear about new releases and offers first.</p>
                  <button class="btn" data-aoa-action="notify">Turn on notifications</button>
                  <button class="btn ghost" data-aoa-action="later">Maybe later</button>
                </div>
                <script>document.documentElement.style.fontSize = (16 * AppsOnAirIam.init.font_scale) + 'px';</script>
                """,
                head: "<meta name=\"aoa-font-scale\" content=\"page\">",
                css: "h1 { font-size:1.3rem; } p, .btn { font-size:1rem; }"),
            [
                action("close", "CLOSE"),
                action("notify", "PUSH_PROMPT"),
                action("later", "CLOSE")
            ]
        )
    }

    /// Covers the screen and pads itself by the safe area, on all four sides, with the
    /// `--aoa-safe-*` CSS variables the SDK sets and keeps current: no script. On iPhone Duo's
    /// outer screen and in landscape the status bar sits in the right inset, not the top.
    private static func fullScreen() -> String {
        message(
            "demo-full-screen", "FULL_SCREEN",
            page("""
                <div class="full">
                  <button class="x" data-aoa-action="close" aria-label="Close">×</button>
                  <div class="hero">✨</div>
                  <h1>What's new in 2.0</h1>
                  <p>Dark mode, faster search and offline lists. Take a look at everything that changed.</p>
                  <div class="spacer"></div>
                  <button class="btn" data-aoa-action="read">Read the release notes</button>
                  <button class="btn ghost" data-aoa-action="close">Not now</button>
                </div>
                """,
                css: """
                    html, body { height:100%; }
                    .full { position:relative; min-height:100%; display:flex; flex-direction:column; text-align:center;
                            padding:calc(var(--aoa-safe-top) + 24px) calc(var(--aoa-safe-right) + 24px)
                                    calc(var(--aoa-safe-bottom) + 20px) calc(var(--aoa-safe-left) + 24px);
                            background:linear-gradient(180deg, rgba(91,76,240,.18), transparent 60%), var(--bg); }
                    .full .x { top:calc(var(--aoa-safe-top) + 8px); right:calc(var(--aoa-safe-right) + 8px); }
                    .hero { font-size:72px; margin:48px 0 12px; }
                    h1 { font-size:26px; }
                    .spacer { flex:1; }
                    """),
            [
                action("close", "CLOSE"),
                action("read", "OPEN_URL", ["url": "https://www.appsonair.com", "target": "IN_APP"])
            ]
        )
    }

    /// Custom HTML with no style: shows as a centred card and closes on a tap outside it.
    private static func customHtml() -> String {
        message(
            "demo-custom-html", "HTML",
            page("""
                <div style="padding:22px 20px">
                  <h1>Rate your experience</h1>
                  <p>Tap outside this card to close it.</p>
                  <div class="stars">
                    <button data-aoa-action="rate">★</button><button data-aoa-action="rate">★</button><button data-aoa-action="rate">★</button><button data-aoa-action="rate">★</button><button data-aoa-action="rate">★</button>
                  </div>
                </div>
                """,
                css: """
                    .stars { display:flex; justify-content:center; gap:6px; }
                    .stars button { border:0; background:transparent; font-size:34px; color:#f5b301; padding:4px; }
                    """),
            [action("rate", "CUSTOM", ["name": "rated", "data": ["screen": "demo"]])]
        )
    }

    /// Three pages: swipe, or the NEXT_PAGE and GO_TO_PAGE actions, move between them; each page view is reported.
    private static func carousel() -> String {
        message(
            "demo-carousel", "MODAL",
            page("""
                <div style="position:relative; padding:24px 20px 18px; text-align:center">
                  <button class="x" data-aoa-action="close" aria-label="Close">×</button>
                  <section data-page="p1"><div class="art">📦</div><h1>Track every order</h1><p>Live updates from checkout to doorstep.</p></section>
                  <section data-page="p2" hidden><div class="art">💳</div><h1>Pay your way</h1><p>Cards, UPI and wallets, all in one place.</p></section>
                  <section data-page="p3" hidden><div class="art">🎉</div><h1>You're all set</h1><p>Enjoy shopping with us.</p></section>
                  <div class="dots"><i></i><i></i><i></i></div>
                  <button class="btn" id="next" data-aoa-action="next">Next</button>
                  <button class="btn ghost" id="restart" data-aoa-action="restart" hidden>Start over</button>
                </div>
                <script>
                  var order = ['p1', 'p2', 'p3'], current = 'p1';
                  function show(id, first) {
                    current = id;
                    document.querySelectorAll('section').forEach(function (s) { s.hidden = s.dataset.page !== id; });
                    document.querySelectorAll('.dots i').forEach(function (d, i) { d.className = order[i] === id ? 'on' : ''; });
                    var last = id === 'p3';
                    document.getElementById('next').textContent = last ? 'Done' : 'Next';
                    document.getElementById('next').setAttribute('data-aoa-action', last ? 'done' : 'next');
                    document.getElementById('restart').hidden = !last;
                    if (first) return; // rendered() reports the first page
                    AppsOnAirIam.pageView(id);
                    AppsOnAirIam.resize();
                  }
                  AppsOnAirIam.on('go_to_page', function (p) {
                    if (p.page_id) return show(p.page_id);
                    if (p.next) show(order[Math.min(order.indexOf(current) + 1, order.length - 1)]);
                  });
                  // Swipe left for the next page, right for the previous one. The SDK leaves
                  // horizontal swipes on a card to the page. A swipe fires the same actions as the
                  // buttons, so the app's click listener hears it and the SDK moves the page.
                  var sx = null, sy = 0;
                  document.addEventListener('touchstart', function (e) {
                    var t = e.touches[0]; sx = t.clientX; sy = t.clientY;
                  }, { passive: true });
                  document.addEventListener('touchend', function (e) {
                    if (sx === null) return;
                    var t = e.changedTouches[0], dx = t.clientX - sx, dy = t.clientY - sy;
                    sx = null;
                    if (Math.abs(dx) < 40 || Math.abs(dx) < Math.abs(dy)) return; // a tap or a vertical move
                    var i = order.indexOf(current);
                    if (dx < 0 && i < order.length - 1) AppsOnAirIam.click('next');
                    if (dx > 0 && i > 0) AppsOnAirIam.click('back_' + order[i - 1]);
                  });
                  show('p1', true);
                </script>
                """,
                css: """
                    .art { font-size:52px; margin-bottom:6px; }
                    .dots { display:flex; justify-content:center; gap:6px; margin:4px 0 6px; }
                    .dots i { width:7px; height:7px; border-radius:4px; background:var(--line); }
                    .dots i.on { background:var(--accent); width:18px; }
                    """,
                firstPage: "p1"),
            [
                action("close", "CLOSE"),
                action("next", "NEXT_PAGE", ["close": false]),
                action("restart", "GO_TO_PAGE", ["page_id": "p1", "close": false]),
                action("back_p1", "GO_TO_PAGE", ["page_id": "p1", "close": false]),
                action("back_p2", "GO_TO_PAGE", ["page_id": "p2", "close": false]),
                action("done", "CLOSE")
            ]
        )
    }

    /// A whole custom page, as published from the console: full screen, its own theme and safe
    /// area, and a button that runs LOCATION_PROMPT (the system location alert, after which the
    /// message closes). On iOS it reads "Continue" with no "Not now": App Review rejects a screen
    /// before the system prompt that lets the user skip it. The system alert is where they say no.
    /// Needs NSLocationWhenInUseUsageDescription in Info.plist and CoreLocation linked (AppDelegate).
    private static func locationPrompt() -> String {
        message(
            "demo-location-prompt", "HTML",
            locationPromptHtml,
            [action("loc", "LOCATION_PROMPT", ["precision": "APPROXIMATE"])],
            style: ["display_position": "FULL", "dismissible": true, "animation": "FADE"]
        )
    }

    private static let locationPromptHtml = #"""
<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
<title>Turn on location</title>
<style>
  /* Light by default. The SDK sets data-aoa-theme="light|dark" on <html> from the app's theme;
     in a plain browser preview the device setting is used instead. */
  :root {
    color-scheme: light;
    --bg: #ffffff; --text: #0c1748; --soft: #4a5480;
    --button: #2342e8; --button-hover: #1830b8; --button-text: #ffffff;
    --quiet: #e6eaff; --focus: #e08a00;
    --land: #e9edfb; --road: #ffffff; --park: #c4efd9; --water: #b5dcfb;
    --area: rgba(35, 66, 232, .16); --area-line: #2342e8; --pin-edge: #0c1748;
  }
  :root[data-aoa-theme="dark"], :root.dark {
    color-scheme: dark;
    --bg: #0b1030; --text: #f2f4ff; --soft: #b0b9e0;
    --button: #3d59f5; --button-hover: #2f4ae0;
    --quiet: #1f2957; --focus: #fff3b8;
    --land: #18204a; --road: #2c3768; --park: #1c4a4a; --water: #1c3f74;
    --area: rgba(110, 134, 255, .26); --area-line: #8fa2ff; --pin-edge: #0b1030;
  }

  * { box-sizing: border-box; }
  html, body { margin: 0; height: 100%; background: var(--bg); }
  body {
    display: flex; flex-direction: column; overflow: hidden;
    font: 17px/1.5 "Avenir Next", Avenir, "Segoe UI", Roboto, sans-serif; color: var(--text);
  }

  .map { flex: 1 1 0; min-height: 120px; background: var(--land); overflow: hidden; }
  .map svg { display: block; overflow: visible; width: 100%; height: 100%; }
  .area { fill: var(--area); stroke: var(--area-line); stroke-width: 2; transform-origin: 200px 215px; animation: spread .7s .55s cubic-bezier(.2, .8, .3, 1) backwards; }
  .pin { animation: drop .6s .1s cubic-bezier(.5, 0, .6, 1) backwards; }
  @keyframes drop { from { transform: translateY(-420px); } }
  @keyframes spread { from { transform: scale(0); } }

  /* The SDK passes the safe area as --aoa-safe-*; env() covers a browser preview. */
  .panel {
    flex: 0 1 auto; overflow-y: auto;
    padding: 28px max(28px, calc(50% - 230px)) calc(20px + var(--aoa-safe-bottom, env(safe-area-inset-bottom, 0px)));
  }
  h1 { margin: 0 0 10px; font-size: 38px; font-weight: 800; line-height: 1.08; letter-spacing: -.03em; text-wrap: balance; }
  p { margin: 0 0 8px; color: var(--soft); }
  .actions { margin-top: 24px; }
  button {
    display: block; width: 100%; min-height: 56px; padding: 14px 20px; border: 0; border-radius: 18px;
    font: inherit; font-weight: 700; cursor: pointer; -webkit-tap-highlight-color: transparent;
  }
  .main { background: var(--button); color: var(--button-text); }
  .later { min-height: 48px; margin-top: 8px; padding: 10px 20px; background: transparent; color: var(--text); }
  @media (hover: hover) { .main:hover { background: var(--button-hover); } .later:hover { background: var(--quiet); } }
  button:active { transform: scale(.98); }
  button:focus-visible { outline: 3px solid var(--focus); outline-offset: 2px; }
  [hidden] { display: none !important; }

  @media (max-height: 640px), (max-width: 350px) {
    body { font-size: 16px; } h1 { font-size: 30px; }
    .panel { padding-top: 20px; } .actions { margin-top: 16px; }
  }
  @media (orientation: landscape) and (max-height: 500px) {
    body { flex-direction: row; }
    .panel {
      flex: 0 0 52%; align-self: center; max-height: 100%;
      padding: calc(16px + var(--aoa-safe-top, 0px)) calc(28px + var(--aoa-safe-right, 0px)) calc(16px + var(--aoa-safe-bottom, 0px)) 32px;
    }
  }
  @media (prefers-reduced-motion: reduce) { .area, .pin { animation: none; } }
</style>
</head>
<body>
  <div class="map" aria-hidden="true">
    <svg viewBox="50 50 300 280" preserveAspectRatio="xMidYMid meet">
      <defs>
        <linearGradient id="foil" x1="0" y1="0" x2="1" y2="1">
          <stop offset="0" stop-color="#ffd6ec"/><stop offset=".25" stop-color="#fff3b8"/><stop offset=".5" stop-color="#b9f7dc"/><stop offset=".75" stop-color="#a9dcff"/><stop offset="1" stop-color="#d9c7ff"/>
        </linearGradient>
      </defs>
      <path d="M-400 330C-200 300-60 372 60 340S250 300 330 350s250 20 500-10V900H-400z" fill="var(--water)"/>
      <path d="M262 52l98-22 26 92-104 26z" fill="var(--park)"/>
      <path d="M-20 200l84-18 20 82-90 22z" fill="var(--park)"/>
      <g fill="none" stroke="var(--road)" stroke-linecap="round">
        <path stroke-width="18" d="M-400 268L800 28M130-300l76 720"/>
        <path stroke-width="10" d="M-400 160L800-80M-400 372L800 132M36-300l68 640M238-300l66 640M330-300l72 660M-60-300L0 340M430-300l70 660"/>
        <path stroke-width="5" d="M-400 214L800-26M-400 320L800 80M84-300l66 640M284-300l68 650"/>
      </g>
      <circle class="area" cx="200" cy="215" r="82"/>
      <g class="pin">
        <path d="M200 215c-8-22-46-46-46-88a46 46 0 0192 0c0 42-38 66-46 88z" fill="url(#foil)" stroke="var(--pin-edge)" stroke-width="5" stroke-linejoin="round"/>
        <circle cx="200" cy="127" r="16" fill="var(--pin-edge)"/>
      </g>
    </svg>
  </div>

  <main class="panel" role="dialog" aria-labelledby="title" aria-describedby="reason">
    <h1 id="title">See what’s near you</h1>
    <p id="reason">Share your approximate location so the app can show things around you.</p>
    <p>Your phone will ask you to confirm. You can change this later in Settings.</p>
    <div class="actions">
      <!-- The SDK sends a tap on data-aoa-action itself. data-aoa-type tells the publish page
           which action to create for "loc"; the SDK ignores it. -->
      <button class="main" id="allow" type="button" data-aoa-action="loc"
              data-aoa-type="LOCATION_PROMPT" data-aoa-precision="APPROXIMATE">Allow location</button>
      <button class="later" id="later" type="button">Not now</button>
    </div>
  </main>

<script>
  (function () {
    var sdk = window.AppsOnAirIam; // defined by the SDK before this runs; missing in a browser preview
    var html = document.documentElement;

    // Browser preview only: follow the device's dark mode (in the app, the SDK sets data-aoa-theme).
    if (!html.hasAttribute('data-aoa-theme') && window.matchMedia) {
      var mq = window.matchMedia('(prefers-color-scheme: dark)');
      var sync = function () { html.classList.toggle('dark', mq.matches); };
      sync();
      if (mq.addEventListener) mq.addEventListener('change', sync);
    }

    // Apple advises against "Allow" on a screen shown before the system prompt, and against a
    // way out of it, so iPhone/iPad get "Continue" and no "Not now".
    var ios = /iPhone|iPad|iPod/.test(navigator.userAgent) || (/Macintosh/.test(navigator.userAgent) && navigator.maxTouchPoints > 1);
    if (ios) {
      document.getElementById('allow').textContent = 'Continue';
      document.getElementById('later').hidden = true;
    }

    // "Allow location" needs no script: the SDK wires data-aoa-action="loc" and runs that action
    // (LOCATION_PROMPT), then closes the message. "Not now" just closes it.
    document.getElementById('later').addEventListener('click', function () {
      if (sdk) sdk.close(); else console.log('[preview] close()');
    });

    // Tell the SDK the page is ready; without this it gives up after 5 s (IAM_RENDER_TIMEOUT).
    function ready() { if (sdk) { try { sdk.rendered(); } catch (e) {} } }
    if (document.readyState === 'complete') ready(); else window.addEventListener('load', ready);
  })();
</script>
</body>
</html>
"""#
}
