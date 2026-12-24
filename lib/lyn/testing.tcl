# lib/lyn/testing.tcl — AppTester & Real Node.js BrowserSession Harness (Zero-deadlock file-based spec)

namespace eval ::lyn::testing {
    variable testers [dict create]
    variable seq 0

    proc tester_new {appId} {
        variable testers; variable seq
        incr seq
        set id "tst_$seq"
        dict set testers $id [dict create \
            appId $appId \
            defaultHeaders [dict create Host "127.0.0.1:8080"] \
            actingUser "" \
            remoteAddr "127.0.0.1" \
            cookies [dict create] \
        ]
        return $id
    }

    proc acting_as {tid userDict} { variable testers; dict set testers $tid actingUser $userDict; return $tid }
    proc guest {tid} { variable testers; dict set testers $tid actingUser ""; return $tid }
    proc from_ip {tid ip} { variable testers; dict set testers $tid remoteAddr $ip; return $tid }
    proc with_header {tid k v} { variable testers; dict set testers $tid defaultHeaders $k $v; return $tid }

    proc request {tid method uri {headers {}} {body ""}} {
        variable testers
        set t [dict get $testers $tid]
        set merged [dict get $t defaultHeaders]
        set cks [dict get $t cookies]
        if {[dict size $cks] > 0} {
            set cpairs [list]
            dict for {ck cv} $cks { lappend cpairs "${ck}=${cv}" }
            dict set merged Cookie [join $cpairs "; "]
        }
        foreach {hk hv} $headers { dict set merged $hk $hv }

        set hdrList [list]
        dict for {hk hv} $merged { lappend hdrList $hk $hv }

        if {[catch {::lyn::http::request_new $method $uri $hdrList $body [dict get $t remoteAddr]} req opts]} {
            # What the server answers itself: a form that is too large, or has too many parts
            foreach {kind status} [dict get $opts -errorcode] break
            if {$kind ne "LYN_HTTP"} { return -options $opts $req }
            return [::lyn::http::response_text $req $status]
        }
        ::lyn::auth::act_as [dict get $t actingUser]
        set rc [catch {::lyn::app::handle [dict get $t appId] $req} res opts]
        ::lyn::auth::act_as ""
        if {$rc != 0} { return -options $opts $res }

        # Persist Set-Cookie across requests in this tester session
        foreach sc [::lyn::http::all_headers $res Set-Cookie] {
            set first [lindex [split $sc ";"] 0]
            set eq [string first "=" $first]
            if {$eq > 0} {
                set ck [string trim [string range $first 0 [expr {$eq - 1}]]]
                set cv [string trim [string range $first [expr {$eq + 1}] end]]
                if {[string first "max-age=0" [string tolower $sc]] >= 0} {
                    dict unset cks $ck
                } else {
                    dict set cks $ck $cv
                }
            }
        }
        dict set testers $tid cookies $cks
        return $res
    }

    proc get {tid uri {headers {}}} { return [request $tid GET $uri $headers ""] }
    proc post {tid uri {body ""} {headers {}}} { return [request $tid POST $uri $headers $body] }
    proc post_json {tid uri jval {headers {}}} {
        lappend headers Content-Type application/json Accept application/json
        return [request $tid POST $uri $headers [::lyn::util::utf8 [::lyn::json::encode $jval]]]
    }
    proc rpc {tid fn {argsJvals {}} {headers {}}} {
        lappend headers Content-Type application/json Accept application/json X-Lyn-Rpc 1
        set payload [::lyn::json::obj fn [::lyn::json::jstr $fn] args [::lyn::json::jarr $argsJvals]]
        return [request $tid POST "/_lyn/rpc" $headers [::lyn::util::utf8 [::lyn::json::encode $payload]]]
    }
    proc upload {tid uri filesList {fields {}} {headers {}}} {
        set boundary "LynTclBoundary[::lyn::crypto::random_hex 8]"
        set body ""
        dict for {fk fv} $fields {
            append body "--${boundary}\r\nContent-Disposition: form-data; name=\"${fk}\"\r\n\r\n${fv}\r\n"
        }
        foreach f $filesList {
            append body "--${boundary}\r\nContent-Disposition: form-data; name=\"[dict get $f fieldName]\"; filename=\"[dict get $f name]\"\r\nContent-Type: [dict get $f clientMime]\r\n\r\n[dict get $f data]\r\n"
        }
        append body "--${boundary}--\r\n"
        lappend headers Content-Type "multipart/form-data; boundary=${boundary}"
        return [request $tid POST $uri $headers $body]
    }

    # Assertions
    proc assert_status {res expected {ctx ""}} {
        set actual [dict get $res status]
        if {$actual != $expected} {
            set preview [string range [dict get $res body] 0 280]
            return -code error "Assertion failed ($ctx): expected HTTP $expected, got $actual. Body: $preview"
        }
        return $res
    }
    proc assert_ok {res {ctx ""}} { return [assert_status $res 200 $ctx] }
    proc assert_redirect {res {loc ""} {ctx ""}} {
        set st [dict get $res status]
        if {$st < 300 || $st > 399} { return -code error "Assertion failed ($ctx): expected 3xx redirect, got $st" }
        if {$loc ne ""} {
            set actual [::lyn::http::get_header $res Location ""]
            if {$actual ne $loc} { return -code error "Assertion failed ($ctx): expected Location '$loc', got '$actual'" }
        }
        return $res
    }
    proc assert_see {res needle {ctx ""}} {
        if {[string first $needle [dict get $res body]] < 0} {
            return -code error "Assertion failed ($ctx): expected body to contain '$needle'"
        }
        return $res
    }
    proc assert_dont_see {res needle {ctx ""}} {
        if {[string first $needle [dict get $res body]] >= 0} {
            return -code error "Assertion failed ($ctx): expected body NOT to contain '$needle'"
        }
        return $res
    }
    proc assert_header {res name {expected ""}} {
        set val [::lyn::http::get_header $res $name ""]
        if {$val eq ""} { return -code error "Assertion failed: missing header '$name'" }
        if {$expected ne "" && $val ne $expected} {
            return -code error "Assertion failed: header '$name' expected '$expected', got '$val'"
        }
        return $res
    }

    # Real Node.js BrowserSession hydrating `runtime/dist/lyn.js` via `test/fake-browser.js`
    proc browser_run {tid startUri actions {extraUris {}} {mockRpcs {}}} {
        set pagesObj [dict create]
        foreach uri [concat [list $startUri] $extraUris] {
            set r [get $tid $uri]
            set hObj [dict create]
            foreach pair [dict get $r headers] {
                dict set hObj [lindex $pair 0] [::lyn::json::jstr [lindex $pair 1]]
            }
            dict set pagesObj $uri [::lyn::json::obj \
                status [::lyn::json::jint [dict get $r status]] \
                headers [::lyn::json::jobj $hObj] \
                body [::lyn::json::jstr [dict get $r body]] \
            ]
        }
        set root [::lyn::root_dir]
        set runtimePath [file join $root runtime dist lyn.js]
        set fakeBrowserPath [file join $root test fake-browser.js]

        set actArr [list]
        foreach a $actions {
            set ao [dict create]
            dict for {ak av} $a {
                dict set ao $ak [expr {[::lyn::json::is_jval $av] ? $av : [::lyn::json::jstr $av]}]
            }
            lappend actArr [::lyn::json::jobj $ao]
        }
        set mockArr [list]
        foreach m $mockRpcs {
            lappend mockArr [::lyn::json::obj \
                match [::lyn::json::jstr [dict get $m match]] \
                ok [::lyn::json::jbool [expr {[dict exists $m ok] ? [dict get $m ok] : 1}]] \
                result [dict get $m result] \
                error [::lyn::json::jstr [expr {[dict exists $m error] ? [dict get $m error] : ""}]] \
            ]
        }

        set spec [::lyn::json::obj \
            startUri [::lyn::json::jstr $startUri] \
            pages [::lyn::json::jobj $pagesObj] \
            runtimePath [::lyn::json::jstr $runtimePath] \
            fakeBrowserPath [::lyn::json::jstr $fakeBrowserPath] \
            actions [::lyn::json::jarr $actArr] \
            mockRpcs [::lyn::json::jarr $mockArr] \
        ]

        set specFile [::lyn::util::private_temp_file browser [::lyn::json::encode $spec] 0]

        set jsScript {
const fs = require('node:fs');
const spec = JSON.parse(fs.readFileSync(process.argv[1], 'utf8'));
const { installBrowser, settle } = require(spec.fakeBrowserPath);
(async () => {
  const b = installBrowser(spec.pages, spec.startUri, 'http://127.0.0.1:8080');
  const origFetch = global.fetch;
  global.fetch = async (url, init) => {
    const u = String(url);
    if (u.includes('/_lyn/rpc')) {
      const body = JSON.parse(init?.body || '{}');
      for (const m of spec.mockRpcs) {
        if ((body.fn || '').includes(m.match)) {
          const resObj = m.ok ? { ok: true, result: m.result } : { ok: false, error: m.error || 'err' };
          return { ok: m.ok, status: m.ok ? 200 : 400, headers: { get: () => 'application/json' }, json: async () => resObj, text: async () => JSON.stringify(resObj) };
        }
      }
      return { ok: true, status: 200, headers: { get: () => 'application/json' }, json: async () => ({ ok: true, result: null }), text: async () => '{"ok":true,"result":null}' };
    }
    if (u.includes('/_lyn/live')) {
      return { ok: true, status: 200, headers: { get: () => 'application/json' }, json: async () => ({ cursor: 0, events: [] }), text: async () => '{"cursor":0,"events":[]}' };
    }
    return origFetch(url, init);
  };
  b.start(spec.runtimePath);
  await settle(20);
  const findEl = (sel) => /^#[^\s>]+$/.test(sel) ? b.$('[id="' + sel.slice(1) + '"]') : b.$(sel);
  for (const act of spec.actions) {
    if (act.op === 'click') {
      const target = findEl(act.selector);
      if (!target) throw new Error('Selector not found: ' + act.selector);
      target.dispatchEvent({ type: 'click', bubbles: true, target });
    } else if (act.op === 'clickText') {
      const btn = b.$$(act.tag || 'button').find(el => (el.textContent || '').includes(act.text));
      if (!btn) throw new Error('Button not found: ' + act.text);
      btn.dispatchEvent({ type: 'click', bubbles: true, target: btn });
    } else if (act.op === 'type') {
      const inp = findEl(act.selector);
      if (!inp) throw new Error('Input not found: ' + act.selector);
      inp.value = act.value;
      inp.dispatchEvent({ type: 'input', bubbles: true, target: inp });
    } else if (act.op === 'wait') {
      await settle(Number(act.ms) || 20);
    } else if (act.op === 'assertSee') {
      const txt = b.document.body.textContent || '';
      if (!txt.includes(act.text)) throw new Error('Expected body to see: ' + act.text + ' (got: ' + txt.slice(0, 260) + ')');
    }
    await settle(15);
  }
  if (b.errors.length > 0) {
    throw new Error('Browser errors: ' + b.errors.map(e => (e && e.message) ? e.message : String(e)).join('; '));
  }
  process.stdout.write(JSON.stringify({ title: b.document.title || '', bodyText: b.document.body.textContent || '', errors: b.errors }), () => process.exit(0));
})().catch(e => { process.stderr.write(String(e.stack || e)); process.exit(1); });
}
        set rc [catch {exec node -e $jsScript $specFile} out]
        catch {file delete -force $specFile}
        if {$rc != 0} {
            return -code error "BrowserSession failed: $out"
        }
        return [::lyn::json::parse_plain $out]
    }
}
