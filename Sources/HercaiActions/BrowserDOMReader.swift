import Foundation
import CoreGraphics
import HercaiCore

public struct BrowserPageSnapshot: Sendable {
    public let url: String
    public let title: String
    public let domElements: [UIElementNode]
    public let scrollHint: String?

    public init(url: String, title: String, domElements: [UIElementNode] = [], scrollHint: String? = nil) {
        self.url = url
        self.title = title
        self.domElements = domElements
        self.scrollHint = scrollHint
    }
}

/// Fast zero-screenshot reader for Safari, Google Chrome, Arc, and Brave.
/// Reads active tab URL, page title, and (when JS-from-AppleEvents is permitted) interactive DOM elements
/// mapped directly to macOS screen coordinates. Gracefully degrades to URL + Title without errors.
public struct BrowserDOMReader: Sendable {
    public init() {}

    public static let supportedBrowsers: [String: BrowserKind] = [
        "com.apple.Safari": .safari,
        "com.google.Chrome": .chromium("Google Chrome"),
        "company.thebrowser.Browser": .chromium("Arc"),
        "com.brave.Browser": .chromium("Brave Browser"),
        "com.microsoft.edgemac": .chromium("Microsoft Edge")
    ]

    public enum BrowserKind: Sendable {
        case safari
        case chromium(String)
    }

    /// Maps browser CSS viewport coordinates (`getBoundingClientRect()`) into exact macOS global CG screen coordinates
    /// using the authoritative Accessibility `AXWebArea` frame — eliminates toolbar height, DevTools dock,
    /// browser zoom (75%-150%), and multi-monitor `window.screenX/screenY` coordinate drift!
    public static func mapViewportRectToScreen(
        rx: Double,
        ry: Double,
        rw: Double,
        rh: Double,
        viewportSize: CGSize,
        webAreaFrame: CGRect
    ) -> CGRect {
        let vw = max(1.0, Double(viewportSize.width))
        let vh = max(1.0, Double(viewportSize.height))
        let scaleX = Double(webAreaFrame.width) / vw
        let scaleY = Double(webAreaFrame.height) / vh
        return CGRect(
            x: (Double(webAreaFrame.minX) + rx * scaleX).rounded(),
            y: (Double(webAreaFrame.minY) + ry * scaleY).rounded(),
            width: max(8.0, (rw * scaleX).rounded()),
            height: max(8.0, (rh * scaleY).rounded())
        )
    }

    public func readActiveTab(
        bundleIdentifier: String?,
        startingID: Int,
        maxElements: Int = 35,
        webAreaFrame: CGRect? = nil
    ) async -> BrowserPageSnapshot? {
        guard let bundleID = bundleIdentifier,
              let kind = Self.supportedBrowsers[bundleID] else {
            return nil
        }

        // 1. Read active URL & Title (~10ms, always works once Automation permission is granted)
        let metaScript: String
        switch kind {
        case .safari:
            metaScript = """
            tell application "Safari"
                if (count of windows) > 0 then
                    set t to current tab of front window
                    return (URL of t) & linefeed & (name of t)
                end if
            end tell
            """
        case .chromium(let appName):
            metaScript = """
            tell application "\(appName)"
                if (count of windows) > 0 then
                    set t to active tab of front window
                    return (URL of t) & linefeed & (title of t)
                end if
            end tell
            """
        }

        guard let metaOut = await runAppleScript(metaScript, timeoutMs: 700), !metaOut.isEmpty else {
            return nil
        }
        let metaLines = metaOut.components(separatedBy: .newlines)
        let url = metaLines.first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let title = metaLines.dropFirst().first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !url.isEmpty else { return nil }

        // 2. Attempt lightweight semantic DOM extraction (silently falls back to [] if JS Apple Events is disabled)
        let jsPayload = Self.domExtractionJS(limit: maxElements)
        let domScript: String
        switch kind {
        case .safari:
            domScript = """
            tell application "Safari"
                if (count of windows) > 0 then
                    return do JavaScript "\(Self.escapeAppleScriptString(jsPayload))" in current tab of front window
                end if
            end tell
            """
        case .chromium(let appName):
            domScript = """
            tell application "\(appName)"
                if (count of windows) > 0 then
                    return execute active tab of front window javascript "\(Self.escapeAppleScriptString(jsPayload))"
                end if
            end tell
            """
        }

        var domNodes: [UIElementNode] = []
        var scrollHint: String? = nil
        if let jsonStr = await runAppleScript(domScript, timeoutMs: 850),
           let data = jsonStr.data(using: .utf8),
           let parsedObj = try? JSONSerialization.jsonObject(with: data) {
            let rawItems: [[String: Any]]
            var viewportSize: CGSize? = nil
            if let dict = parsedObj as? [String: Any] {
                rawItems = dict["items"] as? [[String: Any]] ?? []
                if let sc = dict["scroll"] as? [String: Any],
                   let sy = sc["y"] as? Double,
                   let vh = sc["vh"] as? Double,
                   let sh = sc["sh"] as? Double {
                    if let vw = sc["vw"] as? Double, vw > 100, vh > 100 {
                        viewportSize = CGSize(width: vw, height: vh)
                    }
                    if sh > vh + 80 {
                        let yInt = Int(sy.rounded())
                        let endInt = Int((sy + vh).rounded())
                        let shInt = Int(sh.rounded())
                        let canDown = (sy + vh) < (sh - 60)
                        let canUp = sy > 60
                        let dirs = [
                            canDown ? "MORE CONTENT BELOW -> scroll(deltaX:0, deltaY:-6)" : nil,
                            canUp ? "content above -> scroll(deltaX:0, deltaY:6)" : nil
                        ].compactMap { $0 }.joined(separator: "; ")
                        scrollHint = "viewing \(yInt)..\(endInt)px of \(shInt)px (\(dirs))"
                    }
                }
            } else {
                rawItems = parsedObj as? [[String: Any]] ?? []
            }
            var nextID = startingID
            for item in rawItems {
                guard let label = item["l"] as? String, !label.isEmpty else { continue }
                let mappedRect: CGRect
                if let webArea = webAreaFrame,
                   let vp = viewportSize,
                   webArea.width > 120, webArea.height > 120,
                   let rx = item["rx"] as? Double,
                   let ry = item["ry"] as? Double,
                   let rw = item["rw"] as? Double,
                   let rh = item["rh"] as? Double,
                   rw >= 8, rh >= 8 {
                    mappedRect = Self.mapViewportRectToScreen(
                        rx: rx, ry: ry, rw: rw, rh: rh,
                        viewportSize: vp,
                        webAreaFrame: webArea
                    )
                } else if let x = item["x"] as? Double,
                          let y = item["y"] as? Double,
                          let w = item["w"] as? Double,
                          let h = item["h"] as? Double,
                          w >= 8, h >= 8 {
                    mappedRect = CGRect(x: x.rounded(), y: y.rounded(), width: w.rounded(), height: h.rounded())
                } else {
                    continue
                }
                let role = item["r"] as? String ?? "DOMElement"
                let val = item["v"] as? String
                domNodes.append(UIElementNode(
                    id: nextID,
                    role: "DOM:\(role)",
                    label: String(label.prefix(60)),
                    value: val?.isEmpty == true ? nil : val.map { String($0.prefix(40)) },
                    x: mappedRect.origin.x,
                    y: mappedRect.origin.y,
                    width: mappedRect.width,
                    height: mappedRect.height,
                    isSecure: false
                ))
                nextID += 1
            }
        }

        return BrowserPageSnapshot(url: url, title: title, domElements: domNodes, scrollHint: scrollHint)
    }

    /// Smoothly scrolls the active browser tab vertically via JS when JavaScript-from-AppleEvents is permitted.
    /// Positive `pixelDeltaY` scrolls DOWN toward content below the fold; negative scrolls UP.
    public func scrollActiveTab(pixelDeltaY: Double, bundleIdentifier: String?) async -> Bool {
        guard let bundleID = bundleIdentifier,
              let kind = Self.supportedBrowsers[bundleID] else {
            return false
        }
        let dy = Int(pixelDeltaY.rounded())
        guard dy != 0 else { return false }
        let js = """
        (function(){
          var before = window.scrollY || document.documentElement.scrollTop || 0;
          window.scrollBy({ top: \(dy), left: 0, behavior: 'instant' });
          var after = window.scrollY || document.documentElement.scrollTop || 0;
          return (Math.abs(after - before) > 5) ? 'MOVED' : 'NOOP';
        })();
        """
        let script: String
        switch kind {
        case .safari:
            script = """
            tell application "Safari"
                if (count of windows) > 0 then
                    return do JavaScript "\(Self.escapeAppleScriptString(js))" in current tab of front window
                end if
            end tell
            """
        case .chromium(let appName):
            script = """
            tell application "\(appName)"
                if (count of windows) > 0 then
                    return execute active tab of front window javascript "\(Self.escapeAppleScriptString(js))"
                end if
            end tell
            """
        }
        guard let out = await runAppleScript(script, timeoutMs: 650) else { return false }
        return out.trimmingCharacters(in: .whitespacesAndNewlines) == "MOVED"
    }

    public struct DOMClickResult: Sendable {
        public let label: String
        public let screenPoint: CGPoint?

        public init(label: String, screenPoint: CGPoint? = nil) {
            self.label = label
            self.screenPoint = screenPoint
        }
    }

    /// Clicks a visible DOM element directly inside the active Safari/Chrome/Arc/Brave/Edge tab
    /// by CSS selector, exact text, aria-label, placeholder, or substring match.
    /// Returns the clicked element's label if JS execution succeeded, or `nil` if JS-from-AppleEvents is disabled or no match found.
    public func executeDOMClick(query: String, bundleIdentifier: String?) async -> String? {
        await executeDOMClickWithPoint(query: query, bundleIdentifier: bundleIdentifier)?.label
    }

    public func executeDOMClickWithPoint(query: String, bundleIdentifier: String?) async -> DOMClickResult? {
        guard let bundleID = bundleIdentifier,
              let kind = Self.supportedBrowsers[bundleID] else {
            return nil
        }
        let js = Self.domClickJS(query: query)
        guard let result = await runBrowserJavaScript(js, kind: kind, timeoutMs: 1200),
              result.hasPrefix("OK:") else {
            return nil
        }
        return Self.parseClickResult(result)
    }

    /// Directly locates and clicks an active YouTube/video "Skip Ad" / "Reklamı Atla" button in the active browser tab.
    /// Strictly verifies visibility & skips countdowns so it NEVER clicks `#reklam` links or invisible elements.
    public func clickYouTubeSkipAd(bundleIdentifier: String?) async -> DOMClickResult? {
        guard let bundleID = bundleIdentifier,
              let kind = Self.supportedBrowsers[bundleID] else {
            return nil
        }
        let js = """
        (function(){
          var isVis=function(e){
            if(!e||e.disabled) return false;
            var r=e.getBoundingClientRect();
            if(r.width<20||r.height<14||r.bottom<0||r.top>window.innerHeight) return false;
            var cs=window.getComputedStyle(e);
            if(cs.display==='none'||cs.visibility==='hidden'||parseFloat(cs.opacity||'1')<0.05) return false;
            return true;
          };
          var selectors=[
            '.ytp-skip-ad-button',
            '.ytp-ad-skip-button-modern',
            '.ytp-ad-skip-button',
            '.ytp-ad-skip-button-slot button',
            'button[id^="skip-button"]',
            'button[class*="skip-ad"]',
            'button[class*="skip-button"]'
          ];
          var target=null;
          for(var i=0;i<selectors.length;i++){
            var nodes=document.querySelectorAll(selectors[i]);
            for(var j=0;j<nodes.length;j++){
              if(isVis(nodes[j])){ target=nodes[j]; break; }
            }
            if(target) break;
          }
          if(!target){
            var btns=document.querySelectorAll('button,[role=button]');
            for(var k=0;k<btns.length;k++){
              var b=btns[k];
              if(!isVis(b)) continue;
              var t=((b.getAttribute('aria-label')||'')+' '+(b.innerText||'')).replace(/\\s+/g,' ').trim().toLowerCase();
              if(t==='skip'||t==='skip ad'||t==='skip ads'||t==='reklamı atla'||t==='reklami atla'||t==='reklamı geç'||t==='atla'){
                target=b;
                break;
              }
            }
          }
          if(!target) return 'ERR:no_skip_button';
          var r=target.getBoundingClientRect();
          var ox=window.screenX||0;
          var oy=(window.screenY||0)+Math.max(0,(window.outerHeight||0)-(window.innerHeight||0));
          var cx=Math.round(ox+r.left+r.width*0.5);
          var cy=Math.round(oy+r.top+r.height*0.5);
          try{
            target.dispatchEvent(new PointerEvent('pointerdown',{bubbles:true,cancelable:true}));
            target.dispatchEvent(new MouseEvent('mousedown',{bubbles:true,cancelable:true}));
            target.dispatchEvent(new PointerEvent('pointerup',{bubbles:true,cancelable:true}));
            target.dispatchEvent(new MouseEvent('mouseup',{bubbles:true,cancelable:true}));
          }catch(e){}
          target.click();
          var lbl=(target.getAttribute('aria-label')||target.innerText||'Skip').replace(/\\s+/g,' ').trim().slice(0,40);
          return 'OK:'+lbl+'|'+cx+','+cy;
        })();
        """
        guard let result = await runBrowserJavaScript(js, kind: kind, timeoutMs: 1200),
              result.hasPrefix("OK:") else {
            return nil
        }
        return Self.parseClickResult(result)
    }

    private static func parseClickResult(_ raw: String) -> DOMClickResult {
        let payload = String(raw.dropFirst(3))
        let parts = payload.components(separatedBy: "|")
        let label = parts.first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        var pt: CGPoint? = nil
        if parts.count > 1 {
            let xy = parts[1].split(separator: ",")
            if xy.count == 2, let x = Double(xy[0]), let y = Double(xy[1]) {
                pt = CGPoint(x: x, y: y)
            }
        }
        return DOMClickResult(label: label, screenPoint: pt)
    }

    /// Focuses and types text into a matching input/textarea/contenteditable element in the active browser tab,
    /// dispatching proper React/Vue-compatible `input` & `change` events and optionally submitting the form / Enter.
    public func executeDOMType(
        query: String,
        text: String,
        submit: Bool,
        bundleIdentifier: String?
    ) async -> String? {
        guard let bundleID = bundleIdentifier,
              let kind = Self.supportedBrowsers[bundleID] else {
            return nil
        }
        let js = Self.domTypeJS(query: query, text: text, submit: submit)
        guard let result = await runBrowserJavaScript(js, kind: kind, timeoutMs: 1400),
              result.hasPrefix("OK:") else {
            return nil
        }
        return String(result.dropFirst(3)).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public struct VideoSeekResult: Sendable {
        public let formattedTime: String
        public let barStart: CGPoint?
        public let barTarget: CGPoint?
    }

    /// Seeks the currently playing HTML5 `<video>` right inside the active browser tab (zero new tabs!)
    /// and reports the YouTube/HTML5 scrub bar screen coordinates so Hercai's cursor visibly slides along the bar.
    public func seekActiveVideo(seconds: Int, bundleIdentifier: String?) async -> VideoSeekResult? {
        guard let bundleID = bundleIdentifier,
              let kind = Self.supportedBrowsers[bundleID] else {
            return nil
        }
        let targetSec = max(0, seconds)
        let js = """
        (function(){
          var v=document.querySelector('video');
          if(!v) return 'ERR:no_video';
          var dur=(v.duration&&isFinite(v.duration)&&v.duration>0)?v.duration:0;
          var target=\(targetSec);
          if(dur>0 && target>dur) target=Math.max(0,dur-1);
          var prev=(v.currentTime&&isFinite(v.currentTime))?v.currentTime:0;
          var bar=document.querySelector('.ytp-progress-bar,[role=slider][aria-label*=Seek],[role=slider][aria-label*=slider]');
          var ox=window.screenX||0;
          var oy=(window.screenY||0)+Math.max(0,(window.outerHeight||0)-(window.innerHeight||0));
          var pts='';
          if(bar && dur>0){
            var r=bar.getBoundingClientRect();
            if(r.width>40){
              var sx=ox+r.left+Math.min(1,Math.max(0,prev/dur))*r.width;
              var tx=ox+r.left+Math.min(1,Math.max(0,target/dur))*r.width;
              var cy=oy+r.top+r.height*0.5;
              pts='|'+Math.round(sx)+','+Math.round(cy)+'|'+Math.round(tx)+','+Math.round(cy);
            }
          }
          v.currentTime=target;
          var m=Math.floor(target/60), s=Math.floor(target%60);
          return 'OK:'+m+':'+(s<10?'0':'')+s+pts;
        })();
        """
        guard let result = await runBrowserJavaScript(js, kind: kind, timeoutMs: 1400),
              result.hasPrefix("OK:") else {
            return nil
        }
        let parts = String(result.dropFirst(3)).components(separatedBy: "|")
        let label = parts.first ?? "\(targetSec)s"
        func parsePt(_ str: String?) -> CGPoint? {
            guard let str else { return nil }
            let xy = str.split(separator: ",")
            guard xy.count == 2, let x = Double(xy[0]), let y = Double(xy[1]) else { return nil }
            return CGPoint(x: x, y: y)
        }
        return VideoSeekResult(
            formattedTime: label,
            barStart: parts.count > 1 ? parsePt(parts[1]) : nil,
            barTarget: parts.count > 2 ? parsePt(parts[2]) : nil
        )
    }

    private func runBrowserJavaScript(_ jsPayload: String, kind: BrowserKind, timeoutMs: Int) async -> String? {
        let escaped = Self.escapeAppleScriptString(jsPayload)
        let script: String
        switch kind {
        case .safari:
            script = """
            tell application "Safari"
                if (count of windows) > 0 then
                    return do JavaScript "\(escaped)" in current tab of front window
                end if
            end tell
            """
        case .chromium(let appName):
            script = """
            tell application "\(appName)"
                if (count of windows) > 0 then
                    return execute active tab of front window javascript "\(escaped)"
                end if
            end tell
            """
        }
        return await runAppleScript(script, timeoutMs: timeoutMs)
    }

    private static func jsonQuote(_ value: String) -> String {
        if let data = try? JSONSerialization.data(withJSONObject: [value]),
           let arr = String(data: data, encoding: .utf8),
           arr.count >= 2 {
            return String(arr.dropFirst().dropLast())
        }
        return "\"\(value.replacingOccurrences(of: "\"", with: "\\\""))\""
    }

    private static func domClickJS(query: String) -> String {
        let q = jsonQuote(query)
        return """
        (function(){
          var q=\(q).trim();
          if(!q) return 'ERR:empty';
          var ql=q.toLowerCase();
          var isVis=function(e){
            if(!e||e.disabled) return false;
            var r=e.getBoundingClientRect();
            if(r.width<6||r.height<6) return false;
            var cs=window.getComputedStyle(e);
            if(cs.display==='none'||cs.visibility==='hidden'||parseFloat(cs.opacity||'1')<0.05) return false;
            return true;
          };
          var el=null;
          try {
            if(/^[#.\\[]|^[a-z]+\\[/i.test(q)) {
              var cand=document.querySelector(q);
              if(isVis(cand)) el=cand;
            }
          } catch(e){}
          if(!el){
            var sel='button,[role=button],a[href],[role=link],[role=tab],[role=menuitem],input[type=submit],input[type=button],label,summary';
            var list=Array.prototype.slice.call(document.querySelectorAll(sel));
            var wantsShorts = (ql.indexOf('short') !== -1);
            var isAdNode = function(e){
              return !!(e && e.closest && e.closest('ytd-ad-slot-renderer,ytd-promoted-sparkles-web-renderer,ytd-in-feed-ad-layout-renderer,ad-slot-renderer,[class*="ad-slot"]'));
            };
            var isShortNode = function(e){
              var href = (e && e.getAttribute) ? (e.getAttribute('href')||'') : '';
              if(href.indexOf('/shorts/') !== -1) return true;
              return !!(e && e.closest && e.closest('ytd-reel-shelf-renderer,ytm-shorts-lockup-view-model,ytd-reel-item-renderer,ytd-shorts'));
            };
            var score=function(e){
              if(!isVis(e)) return -1;
              if(isAdNode(e)) return -1;
              if(!wantsShorts && isShortNode(e)) return -1;
              var t=((e.getAttribute('aria-label')||'')+' '+(e.innerText||e.value||e.title||'')).replace(/\\s+/g,' ').trim().toLowerCase();
              if(!t) return -1;
              var bonus=(e.tagName==='BUTTON'||e.getAttribute('role')==='button')?6:0;
              var href=(e.getAttribute('href')||'');
              if(href.indexOf('/watch?v=')!==-1) bonus += 12;
              if(t===ql) return 100+bonus;
              if((e.getAttribute('aria-label')||'').trim().toLowerCase()===ql) return 95+bonus;
              if((e.innerText||'').trim().toLowerCase()===ql) return 90+bonus;
              if(t.indexOf(ql)===0 && t.length<=ql.length+18) return 75+bonus;
              if(ql.length>=3 && t.indexOf(ql)!==-1 && t.length<=ql.length+30) return 60+bonus;
              return -1;
            };
            var best=-1;
            for(var i=0;i<list.length;i++){
              var s=score(list[i]);
              if(s>best){ best=s; el=list[i]; }
            }
          }
          if(!el) return 'ERR:not_found';
          el.scrollIntoView({block:'center',inline:'center',behavior:'instant'});
          var r=el.getBoundingClientRect();
          var ox=window.screenX||0;
          var oy=(window.screenY||0)+Math.max(0,(window.outerHeight||0)-(window.innerHeight||0));
          var cx=Math.round(ox+r.left+r.width*0.5);
          var cy=Math.round(oy+r.top+r.height*0.5);
          if(typeof el.focus==='function') el.focus();
          el.click();
          var lbl=(el.getAttribute('aria-label')||el.innerText||el.value||q).replace(/\\s+/g,' ').trim().slice(0,50);
          return 'OK:'+lbl+'|'+cx+','+cy;
        })();
        """
    }

    private static func domTypeJS(query: String, text: String, submit: Bool) -> String {
        let q = jsonQuote(query)
        let txt = jsonQuote(text)
        let doSubmit = submit ? "true" : "false"
        return """
        (function(){
          var q=\(q).trim();
          var txt=\(txt);
          var doSubmit=\(doSubmit);
          var ql=q.toLowerCase();
          var el=null;
          try { if(/^[#.\\[]|^[a-z]+\\[/i.test(q)) el=document.querySelector(q); } catch(e){}
          if(!el){
            var sel='input:not([type=hidden]):not([type=password]):not([type=checkbox]):not([type=radio]),textarea,[contenteditable=true],[role=searchbox],[role=textbox]';
            var list=Array.prototype.slice.call(document.querySelectorAll(sel));
            var best=-1;
            for(var i=0;i<list.length;i++){
              var e=list[i];
              var r=e.getBoundingClientRect();
              if(r.width<10||r.height<10) continue;
              var meta=((e.getAttribute('aria-label')||'')+' '+(e.getAttribute('placeholder')||'')+' '+(e.name||'')+' '+(e.id||'')+' '+(e.type||'')).toLowerCase();
              var s=0;
              if(!ql) s=10;
              else if(meta.indexOf(ql)!==-1) s=80;
              else if((ql==='search'||ql==='ara'||ql==='arama') && (e.type==='search'||meta.indexOf('search')!==-1||meta.indexOf('ara')!==-1||e.getAttribute('role')==='searchbox')) s=90;
              if(s>best){ best=s; el=e; }
            }
            if(!el && list.length>0) el=list[0];
          }
          if(!el) return 'ERR:not_found';
          el.scrollIntoView({block:'center',inline:'center',behavior:'instant'});
          el.focus();
          if(el.isContentEditable){
            el.textContent=txt;
            el.dispatchEvent(new InputEvent('input',{bubbles:true,data:txt}));
          } else {
            var proto=el.tagName==='TEXTAREA'?window.HTMLTextAreaElement.prototype:window.HTMLInputElement.prototype;
            var desc=Object.getOwnPropertyDescriptor(proto,'value');
            if(desc && desc.set) desc.set.call(el,txt); else el.value=txt;
            el.dispatchEvent(new Event('input',{bubbles:true}));
            el.dispatchEvent(new Event('change',{bubbles:true}));
          }
          if(doSubmit){
            if(el.form && typeof el.form.requestSubmit==='function'){
              el.form.requestSubmit();
            } else {
              el.dispatchEvent(new KeyboardEvent('keydown',{key:'Enter',code:'Enter',keyCode:13,which:13,bubbles:true}));
              el.dispatchEvent(new KeyboardEvent('keyup',{key:'Enter',code:'Enter',keyCode:13,which:13,bubbles:true}));
            }
          }
          var lbl=(el.getAttribute('aria-label')||el.getAttribute('placeholder')||el.name||q||'alan').slice(0,40);
          return 'OK:'+lbl;
        })();
        """
    }

    private static func domExtractionJS(limit: Int) -> String {
        """
        (function(){
          var out=[];
          var seen=new Set();
          var ox=window.screenX||0;
          var oy=(window.screenY||0)+Math.max(0,(window.outerHeight||0)-(window.innerHeight||0));
          var isYT=(location.hostname||'').indexOf('youtube.com')!==-1;
          var isAd=function(e){
            return !!(e && e.closest && e.closest('ytd-ad-slot-renderer,ytd-promoted-sparkles-web-renderer,ytd-in-feed-ad-layout-renderer,ad-slot-renderer'));
          };
          var isShort=function(e){
            var h=(e.getAttribute('href')||'');
            if(h.indexOf('/shorts/')!==-1) return true;
            return !!(e.closest && e.closest('ytd-reel-shelf-renderer,ytm-shorts-lockup-view-model,ytd-reel-item-renderer'));
          };
          var pushEl=function(e, customRole, customLabel){
            if(!e || seen.has(e) || out.length>=\(limit)) return;
            if(isYT && isAd(e)) return;
            var r=e.getBoundingClientRect();
            if(r.width<10||r.height<10||r.bottom<12||r.top>window.innerHeight-8||r.right<0||r.left>window.innerWidth) return;
            var vl=Math.max(0, r.left), vt=Math.max(0, r.top);
            var vr=Math.min(window.innerWidth, r.right), vb=Math.min(window.innerHeight, r.bottom);
            var vw2=vr-vl, vh2=vb-vt;
            if(vw2<10||vh2<10) return;
            var txt=(customLabel||e.getAttribute('aria-label')||e.getAttribute('placeholder')||e.innerText||e.title||'').replace(/\\s+/g,' ').trim();
            if(!txt && e.tagName!=='INPUT' && e.tagName!=='TEXTAREA') return;
            seen.add(e);
            out.push({
              r:customRole||e.getAttribute('role')||e.tagName.toLowerCase(),
              l:(txt||e.tagName.toLowerCase()).slice(0,70),
              v:(e.value&&typeof e.value==='string')?e.value.slice(0,40):'',
              rx:vl, ry:vt, rw:vw2, rh:vh2,
              x:ox+vl, y:oy+vt, w:vw2, h:vh2
            });
          };
          if(isYT){
            // Priority 1 on YouTube: Organic regular full-length videos (/watch?v=) & channel links BEFORE navbars/Shorts!
            var vids=document.querySelectorAll('ytd-video-renderer a#video-title[href*="/watch"], ytd-rich-item-renderer a#video-title-link[href*="/watch"], ytd-grid-video-renderer a#video-title[href*="/watch"], a#video-title[href*="/watch"]');
            for(var v=0;v<vids.length;v++){
              var ve=vids[v];
              if(isShort(ve)) continue;
              var meta='';
              var card=ve.closest('ytd-video-renderer,ytd-rich-item-renderer,ytd-grid-video-renderer');
              if(card){
                var mEl=card.querySelector('#metadata-line');
                if(mEl) meta=' ('+(mEl.innerText||'').replace(/\\s+/g,' ').trim().slice(0,26)+')';
              }
              var vtitle=(ve.innerText||ve.getAttribute('title')||ve.getAttribute('aria-label')||'').replace(/\\s+/g,' ').trim();
              if(vtitle) pushEl(ve, 'YouTubeVideo', vtitle.slice(0,48)+meta);
            }
            var chs=document.querySelectorAll('ytd-channel-renderer a#main-link');
            for(var c=0;c<chs.length;c++){ pushEl(chs[c], 'YouTubeChannel', null); }
            var tabs=document.querySelectorAll('yt-tab-shape,[role=tab]');
            for(var tb=0;tb<tabs.length;tb++){ pushEl(tabs[tb], 'tab', null); }
          }
          var sel='input:not([type=hidden]):not([type=password]),textarea,button,a[href],select,[role=button],[role=link],[role=searchbox],[role=tab]';
          var els=document.querySelectorAll(sel);
          for(var i=0;i<els.length && out.length<\(limit);i++){
            var e=els[i];
            var role=isYT && isShort(e) ? 'YouTubeShort' : null;
            pushEl(e, role, null);
          }
          var sy=window.scrollY||document.documentElement.scrollTop||0;
          var vw=window.innerWidth||0;
          var vh=window.innerHeight||0;
          var sh=Math.max(document.body?document.body.scrollHeight:0, document.documentElement?document.documentElement.scrollHeight:0);
          return JSON.stringify({items:out, scroll:{y:sy, vw:vw, vh:vh, sh:sh}});
        })();
        """
    }

    private static func escapeAppleScriptString(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: " ")
    }

    private func runAppleScript(_ source: String, timeoutMs: Int) async -> String? {
        await withCheckedContinuation { continuation in
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            proc.arguments = ["-e", source]
            let outPipe = Pipe()
            proc.standardOutput = outPipe
            proc.standardError = Pipe()

            let resumed = LockedFlag()
            let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
            timer.schedule(deadline: .now() + .milliseconds(timeoutMs))
            timer.setEventHandler {
                if resumed.trySet() {
                    if proc.isRunning { proc.terminate() }
                    continuation.resume(returning: nil)
                }
            }
            timer.resume()

            proc.terminationHandler = { p in
                timer.cancel()
                guard resumed.trySet() else { return }
                guard p.terminationStatus == 0 else {
                    continuation.resume(returning: nil)
                    return
                }
                let data = outPipe.fileHandleForReading.readDataToEndOfFile()
                let text = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
                continuation.resume(returning: text)
            }

            do {
                try proc.run()
            } catch {
                timer.cancel()
                if resumed.trySet() { continuation.resume(returning: nil) }
            }
        }
    }
}

private final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false

    func trySet() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if flag { return false }
        flag = true
        return true
    }
}
