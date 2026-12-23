# lib/lyn/rpc.tcl — ServerRegistry (`POST /_lyn/rpc`, H-07 transport checks, H-24 strict typing, batch RPC)

namespace eval ::lyn::rpc {
    variable default_path "/_lyn/rpc"
    variable header_name "X-Lyn-Rpc"
    variable max_body_bytes 1048576 ;# 1 MB (H-06)
    variable max_batch_size 100
    variable registry [dict create]
    variable debug_mode 0

    # Functions from .lynt files that browser code calls: only those answer
    variable in_use [dict create]

    proc reset {} {
        variable registry; variable in_use
        set registry [dict create]
        set in_use [dict create]
    }

    proc called {name} {
        variable in_use
        dict set in_use $name 1
    }

    proc forget_calls {} {
        variable in_use
        set in_use [dict create]
    }

    proc unregister {name} {
        variable registry
        dict unset registry $name
    }

    # Whether the browser may call a function: one registered in Tcl code (that is what registering is for), or
    # an # @Server function that a component calls
    proc is_open {spec} {
        variable in_use
        return [expr {![dict exists $spec compiled] || [dict exists $in_use [dict get $spec name]]}]
    }

    proc configure {args} {
        variable debug_mode
        foreach {k v} $args {
            if {$k eq "-debug"} { set debug_mode $v }
        }
    }

    proc register {name spec} {
        variable registry
        if {![dict exists $spec name]} { dict set spec name $name }
        if {![dict exists $spec params]} { dict set spec params [list] }
        if {![dict exists $spec attributes]} { dict set spec attributes [::lyn::attributes::empty] }
        if {![dict exists $spec sourceFile]} { dict set spec sourceFile "" }
        dict set registry $name $spec
    }

    proc get {name} {
        variable registry
        if {[dict exists $registry $name]} { return [dict get $registry $name] }
        return ""
    }

    proc all {} {
        variable registry
        set out [list]
        foreach k [lsort [dict keys $registry]] {
            lappend out [dict get $registry $k]
        }
        return $out
    }

    proc all_names {} {
        variable registry
        return [lsort [dict keys $registry]]
    }

    # H-24: Strict JSON type checking (rejects `"5"` for `int`, `1` for `bool`, etc.)
    proc _validate_typed_args {params rawArgs} {
        set nParams [llength $params]
        set nArgs [llength $rawArgs]
        if {$nArgs > $nParams} {
            ::lyn::throw_http 400 "Too many arguments: expected at most $nParams, got $nArgs"
        }
        set out [list]
        for {set i 0} {$i < $nParams} {incr i} {
            set p [lindex $params $i]
            set pname [dict get $p name]
            set ptype [string tolower [dict get $p type]]
            set isOpt [expr {[dict exists $p optional] ? [dict get $p optional] : 0}]
            if {$i >= $nArgs} {
                if {$isOpt} {
                    set def [expr {[dict exists $p default] ? [dict get $p default] : [::lyn::json::jnull]}]
                    lappend out [expr {[::lyn::json::is_jval $def] ? $def : [::lyn::json::jstr $def]}]
                    continue
                }
                ::lyn::throw_http 400 "Missing required argument '$pname'"
            }
            set arg [lindex $rawArgs $i]
            set atype [::lyn::json::jtype $arg]
            if {$atype eq "null" && $isOpt} {
                lappend out $arg
                continue
            }
            switch -- $ptype {
                int - integer {
                    if {$atype ne "int"} {
                        ::lyn::throw_http 400 "Argument '$pname' must be an integer"
                    }
                }
                double - float - number {
                    if {$atype ne "int" && $atype ne "double"} {
                        ::lyn::throw_http 400 "Argument '$pname' must be a number"
                    }
                }
                bool - boolean {
                    if {$atype ne "bool"} {
                        ::lyn::throw_http 400 "Argument '$pname' must be a boolean"
                    }
                }
                string {
                    if {$atype ne "string"} {
                        ::lyn::throw_http 400 "Argument '$pname' must be a string"
                    }
                }
                array {
                    if {$atype ne "array"} {
                        ::lyn::throw_http 400 "Argument '$pname' must be an array"
                    }
                }
                object {
                    if {$atype ne "object"} {
                        ::lyn::throw_http 400 "Argument '$pname' must be an object"
                    }
                }
                default {}
            }
            lappend out $arg
        }
        return $out
    }

    proc invoke_single {fnName rawArgs req {internal 0}} {
        set spec [get $fnName]
        if {$spec eq "" || (!$internal && ![is_open $spec])} {
            return [list 404 [::lyn::json::obj ok [::lyn::json::jbool 0] error [::lyn::json::jstr "Unknown server function '$fnName'"]]]
        }
        return [invoke_spec $spec $rawArgs $req]
    }

    # Runs a function, its guards first: {status body headers}. The admin console runs its items with it, too.
    proc invoke_spec {spec rawArgs req} {
        variable debug_mode
        set fnName [dict get $spec name]
        set rc [catch {
            set handler [dict get $spec handler]
            set attrs [dict get $spec attributes]
            set res [::lyn::attributes::wrap_http "rpc:$fnName" $attrs $req 0 \
                [list ::lyn::rpc::_run_handler $handler [dict get $spec params] $rawArgs [::lyn::mesh::remote $spec] $fnName]]
            return [_from_response $res]
        } err opts]
        if {$rc == 2} {
            return $err
        }
        if {$rc != 0} {
            set ec [expr {[dict exists $opts -errorcode] ? [dict get $opts -errorcode] : [list NONE]}]
            set tag [lindex $ec 0]
            if {$tag eq "LYN_VALIDATION"} {
                set ed [lindex $ec 1]
                set errObj [dict create]
                dict for {ek ev} $ed {
                    set arr [list]
                    foreach m $ev { lappend arr [::lyn::json::jstr $m] }
                    dict set errObj $ek [::lyn::json::jarr $arr]
                }
                return [list 422 [::lyn::json::obj ok [::lyn::json::jbool 0] error [::lyn::json::jstr $err] data [::lyn::json::obj errors [::lyn::json::jobj $errObj]]]]
            }
            if {$tag eq "LYN_HTTP"} {
                set st [lindex $ec 1]
                return [list $st [::lyn::json::obj ok [::lyn::json::jbool 0] error [::lyn::json::jstr $err]]]
            }
            if {$tag eq "LYN_NOT_FOUND"} {
                return [list 404 [::lyn::json::obj ok [::lyn::json::jbool 0] error [::lyn::json::jstr $err]]]
            }
            ::lyn::app::_log_error $req "$fnName: $err" [dict get $opts -errorinfo]
            set msg [if {$debug_mode && [::lyn::app::tells_errors $req]} {::lyn::places::told [::lyn::mask::message $err] [dict get $opts -errorinfo]} else {format %s "Internal server error"}]
            return [list 500 [::lyn::json::obj ok [::lyn::json::jbool 0] error [::lyn::json::jstr $msg]]]
        }
        return $err
    }

    # Runs the function and answers with a real response, so that middlewares around a
    # function see what they see around an endpoint, whatever the function returned.
    proc _run_handler {handler params rawArgs service fnName req} {
        set checkedArgs [_validate_typed_args $params $rawArgs]
        if {$service ne ""} {
            set res [::lyn::mesh::call $service $fnName $rawArgs [dict get $req remoteAddr]]
        } else {
            set res [uplevel #0 [list {*}$handler $checkedArgs $req]]
        }
        set jres [expr {[::lyn::json::is_jval $res] ? $res : [::lyn::json::jstr $res]}]
        set out [::lyn::json::obj ok [::lyn::json::jbool 1] result $jres]
        set response [::lyn::http::response_json $out]
        dict set response rpcBody $out
        return $response
    }

    # {status body headers} from the response of the function or of a middleware that
    # answered in its place.
    proc _from_response {response} {
        set status [dict get $response status]
        set headers [list]
        foreach h [dict get $response headers] {
            if {[string tolower [lindex $h 0]] ni {content-type content-length cache-control}} { lappend headers $h }
        }
        if {$status < 400 && [dict exists $response rpcBody]} {
            return [list $status [dict get $response rpcBody] $headers]
        }
        set msg "Request rejected (HTTP $status)"
        if {![catch {::lyn::json::parse [dict get $response body]} ej]} {
            set msg [::lyn::json::jget_str $ej error $msg]
        }
        # An answer that isn't the function's (a redirect, say) is a refusal for the caller
        if {$status < 400} { set status 403 }
        return [list $status [::lyn::json::obj ok [::lyn::json::jbool 0] error [::lyn::json::jstr $msg]] $headers]
    }

    # The arguments of a call as a list in the order of the parameters. {"fn": …, "args": {"name": value}} gives them by name,
    # as the Admin Console does. A mistake in the names is an error {status message}, "" when there is none
    proc _positional {fnName argsV errorVar} {
        upvar 1 $errorVar error
        set error ""
        if {[::lyn::json::jtype $argsV] eq "array"} { return [::lyn::json::jval $argsV] }
        if {[::lyn::json::jtype $argsV] ne "object"} { set error "'args' must be a JSON array, or an object with the parameters' names"; return [list] }
        set spec [get $fnName]
        # (nothing is said about a function that the browser may not call)
        if {$spec eq "" || ![is_open $spec]} { return [list] }
        return [by_name [dict get $spec params] [::lyn::json::jval $argsV] error]
    }

    # The default of a parameter, a text in the head of a proc, as a value of its type; null when it isn't one: {day:int ""}
    proc typed_default {type v} {
        if {[::lyn::json::is_jval $v]} { return $v }
        switch -- [string tolower $type] {
            int - integer { set v [::lyn::util::whole $v]; return [expr {$v ne "" ? [::lyn::json::jint $v] : [::lyn::json::jnull]}] }
            float - double - number { set v [::lyn::util::decimal $v]; return [expr {$v ne "" ? [::lyn::json::jdouble $v] : [::lyn::json::jnull]}] }
            bool - boolean { return [expr {[string is boolean -strict $v] ? [::lyn::json::jbool $v] : [::lyn::json::jnull]}] }
            array - object {
                if {$v eq ""} { return [list $::lyn::json::tag [string tolower $type] {}] }
                return [expr {[catch {::lyn::json::parse $v} parsed] || [::lyn::json::jtype $parsed] ni {array object} ? [::lyn::json::jnull] : $parsed}]
            }
        }
        return [::lyn::json::jstr $v]
    }

    # {name value …} in the order of the parameters, with the defaults of those that aren't given
    proc by_name {params named errorVar} {
        upvar 1 $errorVar error
        set error ""
        set out [list]
        foreach p $params {
            set n [dict get $p name]
            if {[dict exists $named $n]} {
                lappend out [dict get $named $n]
                dict unset named $n
            } elseif {[dict exists $p optional] && [dict get $p optional]} {
                lappend out [expr {[dict exists $p default] ? [typed_default [dict get $p type] [dict get $p default]] : [::lyn::json::jnull]}]
            } else {
                set error "Missing required argument '$n'"
                return [list]
            }
        }
        if {[dict size $named]} { set error "Unknown argument '[lindex [dict keys $named] 0]'" }
        return $out
    }

    # Handle `POST /_lyn/rpc` with full H-06, H-07 & H-24 security checks
    proc handle {req} {
        variable header_name
        variable max_body_bytes
        variable max_batch_size

        if {[dict get $req method] ne "POST"} {
            return [::lyn::http::response_json [::lyn::json::obj ok [::lyn::json::jbool 0] error [::lyn::json::jstr "Method not allowed"]] 405 [list [list "Allow" "POST"]]]
        }
        if {![::lyn::http::is_json_content_type $req]} {
            return [::lyn::http::response_json [::lyn::json::obj ok [::lyn::json::jbool 0] error [::lyn::json::jstr "Content-Type must be application/json"]] 415]
        }
        if {[::lyn::http::header $req $header_name ""] ne "1"} {
            return [::lyn::http::response_json [::lyn::json::obj ok [::lyn::json::jbool 0] error [::lyn::json::jstr "Missing $header_name: 1 header"]] 403]
        }
        if {[::lyn::http::is_cross_site $req]} {
            return [::lyn::http::response_json [::lyn::json::obj ok [::lyn::json::jbool 0] error [::lyn::json::jstr "Cross-site RPC refused"]] 403]
        }
        if {[string length [dict get $req body]] > $max_body_bytes} {
            return [::lyn::http::response_json [::lyn::json::obj ok [::lyn::json::jbool 0] error [::lyn::json::jstr "RPC payload too large"]] 413]
        }
        if {[catch {::lyn::http::json_body $req 64} payload]} {
            return [::lyn::http::response_json [::lyn::json::obj ok [::lyn::json::jbool 0] error [::lyn::json::jstr $payload]] 400]
        }
        if {[::lyn::json::jtype $payload] ne "object"} {
            return [::lyn::http::response_json [::lyn::json::obj ok [::lyn::json::jbool 0] error [::lyn::json::jstr "RPC payload must be a JSON object"]] 400]
        }

        # Batch RPC `{batch: [{fn, args}, ...]}`
        set batchVal [::lyn::json::jget $payload batch [::lyn::json::jnull]]
        if {[::lyn::json::jtype $batchVal] eq "array"} {
            set items [::lyn::json::jval $batchVal]
            if {[llength $items] > $max_batch_size} {
                return [::lyn::http::response_json [::lyn::json::obj ok [::lyn::json::jbool 0] error [::lyn::json::jstr "Batch exceeds $max_batch_size calls"]] 400]
            }
            set results [list]
            foreach item $items {
                set fn [::lyn::json::jget_str $item fn ""]
                set argsV [::lyn::json::jget $item args [::lyn::json::jarr [list]]]
                set argsList [_positional $fn $argsV wrong]
                if {$wrong ne ""} { lappend results [::lyn::json::obj ok [::lyn::json::jbool 0] error [::lyn::json::jstr $wrong]]; continue }
                foreach {st bodyObj headers} [invoke_single $fn $argsList $req] {}
                lappend results $bodyObj
            }
            return [::lyn::http::response_json [::lyn::json::obj ok [::lyn::json::jbool 1] results [::lyn::json::jarr $results]] 200]
        }

        set fn [::lyn::json::jget_str $payload fn ""]
        if {$fn eq ""} {
            return [::lyn::http::response_json [::lyn::json::obj ok [::lyn::json::jbool 0] error [::lyn::json::jstr "Missing 'fn' field"]] 400]
        }
        set argsV [::lyn::json::jget $payload args [::lyn::json::jarr [list]]]
        ::lyn::app::note_route rpc [dict get $req path] $fn
        set argsList [_positional $fn $argsV wrong]
        if {$wrong ne ""} { return [::lyn::http::response_json [::lyn::json::obj ok [::lyn::json::jbool 0] error [::lyn::json::jstr $wrong]] 400] }
        foreach {st bodyObj headers} [invoke_single $fn $argsList $req] {}
        return [::lyn::http::response_json $bodyObj $st $headers]
    }
}
