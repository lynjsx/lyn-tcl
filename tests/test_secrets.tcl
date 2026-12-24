# tests/test_secrets.tcl — What Lyn Studio and the Admin Console never show: secrets in messages (lib/lyn/mask.tcl) and the values of
# secret columns in the profiler's statements (lib/lyn/sqlvalues.tcl, lib/lyn/redact.tcl).

source [file join $_tests_dir contract.tcl]

namespace eval ::lyntest {
    test_case "Messages: what is a secret in one is taken out, and the rest stays as it is" {
        clean_slate
        set m $::lyn::mask::text
        foreach {message want} [list \
            "" "" \
            "nothing to hide: a@x.example" "nothing to hide: a@x.example" \
            "redis://app:S3cr/et@1@cache:6379/0 is down" "redis://$m@cache:6379/0 is down" \
            "redis://app@cache" "redis://$m@cache" \
            "REDISS+SRV://u:p@h and mysql://v:q@i" "REDISS+SRV://$m@h and mysql://$m@i" \
            "https://shop.example/path?x=1" "https://shop.example/path?x=1" \
            "host=db;password=S3cr;user=x" "host=db;password=$m;user=x" \
            "Password = \"a b;c\" next" "Password = $m next" \
            "pwd='it' x" "pwd=$m x" \
            "passwd=\"never closed" "passwd=$m" \
            "(using password: YES)" "(using password: YES)" \
            "dial app:S3cr/et@1@cache.internal: refused" "dial $m@cache.internal: refused" \
            "(app:S3cr/et@1@cache.internal:6379/0)" "($m@cache.internal:6379/0)" \
            "dsn=app:S3cr@db/shop,next" "dsn=$m@db/shop,next" \
            "for ':S3cr@cache'\tand `u:p@h`" "for '$m@cache'\tand `$m@h`" \
            "jdbc:mysql://u:p@h" "jdbc:mysql://$m@h" \
            {{"dsn":"app:S3cr@db","to":"x"}} "{\"dsn\":\"$m@db\",\"to\":\"x\"}" \
            {{"to":"ann@x.example"}} {{"to":"ann@x.example"}} \
            {{"id":7,"to":"ann@x.example"}} {{"id":7,"to":"ann@x.example"}} \
            {{"id":7,"ok":true,"to":"ann@x.example","cc":"bob@y.example"}} {{"id":7,"ok":true,"to":"ann@x.example","cc":"bob@y.example"}} \
            {{\"id\":7,\"to\":\"ann@x.example\"}} {{\"id\":7,\"to\":\"ann@x.example\"}} \
            {{"full name":7,"to":"ann@x.example"}} {{"full name":7,"to":"ann@x.example"}} \
            {{"url":"app:s3cret@host"}} "{\"url\":\"$m@host\"}" \
            {{"id":7,"url":"app:S3cr/et@1@host"}} "{\"id\":7,\"url\":\"$m@host\"}" \
            {{"id":7,"url":":S3cr@host"}} "{\"id\":7,\"url\":\"$m@host\"}" \
            {{\"id\":7,\"url\":\":S3cr@host\"}} "{\\\"id\\\":7,\\\"url\\\":\\\"$m@host\\\"}" \
            "app:S3cr/et@1@host" "$m@host" \
            {corp\:S3cr@host} "$m@host" \
            "to: ann@x.example, npm:@scope/x, @1:2, 12:30 @ home, a:b" "to: ann@x.example, npm:@scope/x, @1:2, 12:30 @ home, a:b" \
            "\[exec rm\] \$x \x7ba b" "\[exec rm\] \$x \x7ba b" \
        ] { assert_eq [::lyn::mask::message $message] $want $message }
        # Long words take no time
        set from [clock milliseconds]
        foreach odd [list [string repeat a: 32000] [string repeat a- 32000]@ [string repeat "\":\"" 21000]@ [string repeat @ 64000] [string repeat :// 21000]@ [string repeat "password=" 7000] [string repeat "password= " 7000]] {
            ::lyn::mask::message $odd
        }
        assert_true {[clock milliseconds] - $from < 4000} "took [expr {[clock milliseconds] - $from}] ms"
        # Cut after it is masked: half a secret would be one too
        set long [::lyn::mask::message "[string repeat x 985] redis://app:[string repeat s 50]@h"]
        assert_not_contains $long ss
        assert_eq [string length $long] 1001
    }

    test_case "Messages: the values of secret settings, but no folder and no text of three letters" {
        clean_slate
        set m $::lyn::mask::text
        set dir [make_temp_dir secrets]
        put_file $dir .env "MAIL_PASSWORD=\"hunter 2/x\"\nAPI_TOKEN=abc\nSHOP_NAME=Lynx\nEMPTY_SECRET=\n"
        ::lyn::env::load $dir/.env
        assert_eq [::lyn::mask::message "535 hunter 2/x or hunter%202%2Fx refused at Lynx, abc"] "535 $m or $m refused at Lynx, abc"
        set was [array get ::env SSH_AUTH_SOCK]
        array set ::env [list SSH_AUTH_SOCK /tmp/agent.42 AUTH_DIR $dir AUTH_FILE /no/such/folder]
        set said [::lyn::mask::message "$dir/app/boot.tcl: /tmp/agent.42 /no/such/folder"]
        unset -nocomplain ::env(SSH_AUTH_SOCK) ::env(AUTH_DIR) ::env(AUTH_FILE)
        array set ::env $was
        assert_eq $said "$dir/app/boot.tcl: /tmp/agent.42 $m"
        # One that begins with another
        array set ::env {A_SECRET pin-4711 B_SECRET pin-4711-long C_SECRET pin-4711-lo}
        set said [::lyn::mask::message "pin-4711 pin-4711-long pin-4711-lo"]
        unset -nocomplain ::env(A_SECRET) ::env(B_SECRET) ::env(C_SECRET)
        assert_eq $said "$m $m $m"
        file delete -force $dir
        ::lyn::env::reset
    }

    test_case "Texts are cut by characters and by bytes, never within one" {
        set mark \u2026
        set smile [_emoji]
        foreach {text max want} [list "" 5 "" abc 3 abc ab 1 a$mark \u00e9\u00e9 1 \u00e9$mark $smile 1 $smile $smile$smile 1 $smile$mark a$smile 1 a$mark a${smile}b 2 a$smile$mark ab 0 $mark "a\nb\n" 3 "a\nb$mark"] {
            _same [::lyn::mask::cut $text $max] $want "$text to $max"
        }
        foreach {text max want} [list "" 5 "" abc 3 abc ab 1 a$mark \u00e9\u00e9 1 $mark \u00e9\u00e9 3 \u00e9$mark $smile 3 $mark $smile 4 $smile $smile$smile 7 $smile$mark a 0 $mark "a\u0000b" 2 "a\u0000$mark"] {
            _same [::lyn::mask::cut_bytes $text $max] $want "$text to $max bytes"
        }
    }

    # name=columns of each placeholder, as test/placeholders.json has them
    proc _placeholders {sql {values ""}} {
        set out [list]
        foreach p [::lyn::sqlvalues::columns $sql $values] { lappend out "[expr {[lindex $p 0] ne "" ? ":[lindex $p 0]=" : ""}][join [lindex $p 1] +]" }
        return [join $out " "]
    }

    test_case "Statements: the columns that each placeholder belongs to, by lyn-php's table" {
        set n 0
        foreach case [::lyn::json::jval [::lyn::json::parse [get_file [file join [::lyn::root_dir] test placeholders.json]]]] {
            foreach {sql want} [::lyn::json::unwrap $case] break
            assert_eq [_placeholders $sql] $want $sql
            incr n
        }
        assert_eq $n 86
    }

    test_case "Statements: two ways to read one, wrong ones, and the number of values" {
        # In MySQL \' doesn't end a text, elsewhere it does: the number of values tells which it is
        assert_eq [_placeholders "INSERT INTO t (a, b) VALUES ('x\\', ?)" 1] b
        assert_eq [_placeholders "INSERT INTO t (a, b, secret) VALUES ('x\\'?', 2, ?)" 1] secret
        foreach times {1 2 3} { assert_eq [_placeholders "UPDATE t SET a = '[string repeat "it\\'s ?" $times]', secret = ?" 1] secret "$times of \\'" }
        assert_eq [_placeholders "SELECT 1 WHERE a = ?" 3] "? ? ?"
        # Both can be: a value has the columns of either
        assert_eq [_placeholders "INSERT INTO t (a, secret, b) VALUES ('x\\',\\'', ?, 1) ON CONFLICT DO UPDATE SET c = ?" 2] "b+secret c"
        assert_eq [_placeholders "INSERT INTO t (a, secret, b) VALUES ('x\\',\\'', :v, 1)"] ":v=b :v=secret"
        # Words and brackets where they can't be: nothing is said
        foreach sql {
            {SELECT CASE a ? THEN 1 SELECT ? ; ELSE 3 END} {CASE 0 ? ELSE UPDATE THEN USING (THEN} {SELECT CASE a WHEN 1 THEN ? SELECT ? END} {SELECT CASE a WHEN ? THEN 1 FROM t} {CASE [ ? ] THEN INSERT INSERT t (a) THEN}
            {SELECT 1 WHERE a = ?) OR b = ?} {SELECT 1 WHERE a = (? ; b = ?} {INSERT INTO t (a, b) VALUES (?, ?} {INSERT INTO t (a, b) VALUES (? ; ?)} {SELECT (CASE WHEN a = ?) FROM t}
        } {
            set marks [regexp -all {\?} $sql]
            assert_eq [_placeholders $sql $marks] [string trim [string repeat "? " $marks]] $sql
        }
        assert_eq [_placeholders {SELECT 1 WHERE a = ?300000000} 1] ? "no list of so many is made"
        foreach {number want} {99999 99999 100000 0} { assert_eq [llength [::lyn::sqlvalues::columns "SELECT 1 WHERE a = ?$number"]] $want }
        foreach sql [list "SELECT 1 # it's\n WHERE a = ?" {SELECT 1 WHERE $x$ = $y$ AND a = ?} {UPDATE t SET b = "x, a = ?} {UPDATE t SET `b = 1, a = ?}] { assert_eq [_placeholders $sql 1] ? $sql }
        assert_eq [_placeholders {INSERT INTO t (a, secret) VALUES (? END], ?)} 2] "a secret"
        assert_eq [_placeholders "UPDATE t SET a = '[string repeat x 200000]', secret = ?" 1] ? "too long to be read"
        foreach {brackets want} {500 a 501 ?} { assert_eq [_placeholders "SELECT 1 WHERE [string repeat ( $brackets]a = ?[string repeat ) $brackets]" 1] $want "$brackets in one another" }
    }

    test_case "Statements: none takes long to read, whatever it is" {
        # (under the coverage tool, which counts every command, they are short and not timed)
        set measured [expr {![info exists ::env(LYN_COVERAGE)]}]
        set length [expr {$measured ? 49000 : 600}]
        set rows [expr {$measured ? 5000 : 50}]
        set many [::lyn::sqlvalues::columns "INSERT INTO t (a, secret) VALUES [string range [string repeat ",(?,?)" $rows] 1 end]" [expr {2 * $rows}]]
        assert_eq "[llength $many] [lindex $many end-1 1] [lindex $many end 1]" "[expr {2 * $rows}] a secret"
        set samples [list]
        foreach {part start} [list ( "" "CASE " "" "\[x" "" "? " "" "? a " "" :a "" INSERT( "" "INSERT(a " "" "REPLACE(a," "" "INSERT INTO t OUTPUT a " "" "\$a " "" (?) "" "a=?1 OR " "" "VALUES (?)," "" "(VALUES (?)) AS s (a) " "" \
            "CASE a WHEN ? END " "" "UNION SELECT ?, ? " "INSERT INTO t (a, b) SELECT 1, 2 " ?, [string repeat "a = (" 490] b [string repeat "? " [expr {$measured ? 20000 : 100}]] "it''s " "UPDATE t SET a = '" "\\'" "UPDATE t SET a = '"] {
            lappend samples "$start[string range [string repeat $part [expr {$length / [string length $part]}]] 0 [expr {$length - [string length $start]}]]"
        }
        set names [list]
        for {set i 1} {$i <= $length / 9} {incr i} { lappend names b$i=? }
        lappend samples [join $names ,]
        set from [clock milliseconds]
        foreach sql $samples {
            set at [clock milliseconds]
            ::lyn::sqlvalues::columns $sql [regexp -all {\?} $sql]
            assert_true {!$measured || [clock milliseconds] - $at < 5000} "[string range $sql 0 40] took [expr {[clock milliseconds] - $at}] ms"
        }
    }

    # What the profiler shows of a statement's values, as plain ones
    proc _values {sql bindings} {
        ::lyn::redact::begin
        return [::lyn::json::unwrap [::lyn::redact::bindings $sql $bindings]]
    }

    test_case "The profiler: values of secret columns, and of those that nobody can tell, aren't shown" {
        clean_slate
        set m $::lyn::redact::mask
        set s S3cr/et@1
        assert_eq [_values {INSERT INTO t (a, secret, b) VALUES (1, ?, ?)} [list $s shown]] [list $m shown]
        assert_eq [_values {INSERT INTO `t` (`a`, `password`, `b`) VALUES (?, ?, ?), (?, ?, 'x')} [list a $s b c $s]] [list a $m b c $m]
        # Without a list of columns nothing tells which is the password: no text stays, a typed number does
        assert_eq [_values {INSERT INTO users VALUES (?, ?, ?)} [list [::lyn::json::jint 7] Ann $s]] [list 7 $m $m]
        assert_eq [_values {SELECT 1} [list $s [::lyn::json::jint 3]]] [list $m 3] "values without a placeholder"
        assert_eq [_values {INSERT INTO t (a, secret) VALUES (?2, ?1)} [list $s shown]] [list $m shown] "by number"
        assert_eq [_values {INSERT INTO t (a, secret) VALUES (@a, $b)} [list Ann $s]] [list $m $m] "names, and values without one"
        assert_eq [_values {SELECT CASE secret ? THEN 1 SELECT 2 ; ELSE 3 END} [list $s]] $m "a statement that is wrong"
        assert_eq [_values {INSERT INTO t (secret, a) VALUES (?, 'it} [list $s]] $m "a statement that can't be read"
        assert_eq [_values {SELECT * FROM t WHERE COALESCE(token, '') = ? AND b = ?} [list $s shown]] [list $m shown]
        assert_eq [_values {SELECT * FROM t WHERE a = ?} [list "for redis://app:$s@cache"]] [list "for redis://$::lyn::mask::text@cache"] "an address in a value"
        # The value of a secret setting in one, and a long one
        ::lyn::env::set_var SHOP_TOKEN "sesame, open"
        assert_eq [_values {SELECT * FROM t WHERE a = ? AND b = ?} [list "say sesame, open" [string repeat x 3000]]] [list "say $::lyn::mask::text" "[string repeat x 1024]\u2026"]
        clean_slate
        # In a column whose name says nothing: a password's hash, and what was a secret elsewhere in this request, also a number
        foreach hash {{$2y$10$abcdefghijklmnopqrstuv} {$argon2id$v=19$m=1} {$lyn_pbkdf2_sha256$1$a$b}} { assert_eq [_values {UPDATE t SET a = ?} [list $hash]] [list $m] $hash }
        ::lyn::redact::begin
        ::lyn::redact::remember [::lyn::json::parse "\[\"$s\", 48392017\]"]
        assert_eq [::lyn::json::unwrap [::lyn::redact::bindings {UPDATE t SET a = ?, b = ?, c = ?} [list $s [::lyn::json::jint 48392017] [::lyn::json::jint 48392018]]]] [list $m $m 48392018]
        # Should the reader ever name fewer places than there are values
        rename ::lyn::sqlvalues::columns ::lyntest::_columns
        proc ::lyn::sqlvalues::columns {args} { return {{{} a}} }
        set got [_values {UPDATE t SET a = ? WHERE secret = ?} [list shown $s]]
        rename ::lyn::sqlvalues::columns ""
        rename ::lyntest::_columns ::lyn::sqlvalues::columns
        assert_eq $got [list shown $m]
        # A long statement is kept in part, and says so; a secret in it is taken out before that
        set note "\u2026 (cut at 100,000 characters)"
        set smile [_emoji]
        ::lyn::redact::begin
        ::lyn::redact::remember [::lyn::json::parse "\[\"$s\"\]"]
        foreach {what long kept} [list \
            "as long as it may be" "\u00e9[string repeat x 99999]" "\u00e9[string repeat x 99999]" \
            "one more" "\u00e9[string repeat x 100000]" "\u00e9[string repeat x 99999]$note" \
            "four bytes each" [string repeat $smile 100005] "[string repeat $smile 100000]$note" \
            "a secret at the end" "[string repeat x 99990]${s}yzz" "[string repeat x 99990]${m}yz$note"] {
            assert_true {[::lyn::util::utf8 [::lyn::redact::sql $long]] eq [::lyn::util::utf8 $kept]} $what
        }
    }
}
