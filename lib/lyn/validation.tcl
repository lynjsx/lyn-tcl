# lib/lyn/validation.tcl — Full-Stack Input Validator (H-23: validated keys only, numeric/string/array sizing, unknown rule rejection)

namespace eval ::lyn::validator {
    variable known_rules {
        required nullable sometimes string int integer numeric float bool boolean
        array email url min max between in not_in regex date alpha alpha_num
        confirmed same different
    }

    proc validate {dataDict rulesDict} {
        variable known_rules
        set errors [dict create]
        set validated [dict create]

        dict for {field rawRules} $rulesDict {
            set ruleList [split $rawRules "|"]
            set ruleNames [list]
            foreach r $ruleList {
                set rn [string tolower [::lyn::util::trim [lindex [split $r ":"] 0]]]
                if {$rn ne ""} {
                    if {$rn ni $known_rules} {
                        return -code error -errorcode {LYN_UNKNOWN_RULE} "Unknown validation rule '$rn' on field '$field' (H-23)"
                    }
                    lappend ruleNames $rn
                }
            }
            set exists [dict exists $dataDict $field]
            set rawVal [if {$exists} {dict get $dataDict $field}]
            set jtype "string"
            if {[::lyn::json::is_jval $rawVal]} {
                set jtype [::lyn::json::jtype $rawVal]
                set val [::lyn::json::unwrap $rawVal]
            } else {
                set val $rawVal
            }

            set isSometimes [expr {"sometimes" in $ruleNames}]
            set isNullable [expr {"nullable" in $ruleNames}]
            set isNumeric [expr {"int" in $ruleNames || "integer" in $ruleNames || "numeric" in $ruleNames || "float" in $ruleNames}]
            set isArray [expr {"array" in $ruleNames}]
            set num [if {$isNumeric && $jtype ne "bool"} {::lyn::util::decimal $val}]

            if {$isSometimes && !$exists} { continue }
            if {$isNullable && (!$exists || $jtype eq "null" || $val eq "")} {
                dict set validated $field ""
                continue
            }

            set fieldErrs [list]
            foreach rawRule $ruleList {
                set col [string first ":" $rawRule]
                if {$col >= 0} {
                    set rname [string tolower [::lyn::util::trim [string range $rawRule 0 [expr {$col - 1}]]]]
                    set param [string range $rawRule [expr {$col + 1}] end]
                } else {
                    set rname [string tolower [::lyn::util::trim $rawRule]]
                    set param ""
                }
                if {$rname eq "" || $rname in {nullable sometimes}} { continue }

                switch -- $rname {
                    required {
                        if {!$exists || $jtype eq "null" || [string trim "$val"] eq ""} {
                            lappend fieldErrs "The $field field is required."
                        }
                    }
                    string {
                        if {$jtype ni {string}} { lappend fieldErrs "The $field field must be a string." }
                    }
                    int - integer {
                        if {$jtype eq "bool" || [::lyn::util::whole $val] eq ""} {
                            lappend fieldErrs "The $field field must be an integer."
                        }
                    }
                    numeric - float {
                        if {$num eq ""} {
                            lappend fieldErrs "The $field field must be numeric."
                        }
                    }
                    bool - boolean {
                        if {$jtype ne "bool" && [string tolower "$val"] ni {0 1 true false}} {
                            lappend fieldErrs "The $field field must be a boolean."
                        }
                    }
                    array {
                        if {$jtype ne "array"} { lappend fieldErrs "The $field field must be an array." }
                    }
                    email {
                        if {![regexp {^[^@\s]+@[^@\s]+\.[^@\s]+$} "$val"]} {
                            lappend fieldErrs "The $field field must be a valid email address."
                        }
                    }
                    url {
                        if {![regexp -nocase {^https?://[^\s/$.?#][^\s]*$} "$val"]} {
                            lappend fieldErrs "The $field field must be a valid URL."
                        }
                    }
                    min {
                        set lim [expr {double($param)}]
                        if {$isArray} {
                            set sz [llength $val]
                            if {$sz < $lim} { lappend fieldErrs "The $field field must have at least $param items." }
                        } elseif {$isNumeric} {
                            if {$num eq "" || $num < $lim} {
                                lappend fieldErrs "The $field field must be at least $param."
                            }
                        } else {
                            if {[string length "$val"] < $lim} {
                                lappend fieldErrs "The $field field must be at least $param characters."
                            }
                        }
                    }
                    max {
                        set lim [expr {double($param)}]
                        if {$isArray} {
                            set sz [llength $val]
                            if {$sz > $lim} { lappend fieldErrs "The $field field may not have more than $param items." }
                        } elseif {$isNumeric} {
                            if {$num eq "" || $num > $lim} {
                                lappend fieldErrs "The $field field may not be greater than $param."
                            }
                        } else {
                            if {[string length "$val"] > $lim} {
                                lappend fieldErrs "The $field field may not be greater than $param characters."
                            }
                        }
                    }
                    between {
                        set bounds [split $param ","]
                        set lo [expr {double([lindex $bounds 0])}]
                        set hi [expr {double([lindex $bounds 1])}]
                        if {$isNumeric} {
                            set sz [expr {$num ne "" ? $num : $lo - 1}]
                        } else {
                            set sz [expr {$isArray ? [llength $val] : [string length "$val"]}]
                        }
                        if {$sz < $lo || $sz > $hi} {
                            lappend fieldErrs "The $field field must be between [lindex $bounds 0] and [lindex $bounds 1]."
                        }
                    }
                    in {
                        set allowed [split $param ","]
                        if {"$val" ni $allowed} {
                            lappend fieldErrs "The selected $field is invalid."
                        }
                    }
                    not_in {
                        set blocked [split $param ","]
                        if {"$val" in $blocked} {
                            lappend fieldErrs "The selected $field is invalid."
                        }
                    }
                    regex {
                        if {![regexp -- $param "$val"]} {
                            lappend fieldErrs "The $field format is invalid."
                        }
                    }
                    date {
                        if {![regexp {^\d{4}-\d{2}-\d{2}$} "$val"]} {
                            lappend fieldErrs "The $field field must be a valid YYYY-MM-DD date."
                        }
                    }
                    alpha {
                        if {![regexp {^[A-Za-z]+$} "$val"]} { lappend fieldErrs "The $field field must only contain letters." }
                    }
                    alpha_num {
                        if {![regexp {^[A-Za-z0-9]+$} "$val"]} { lappend fieldErrs "The $field field must only contain letters and numbers." }
                    }
                    confirmed {
                        set confKey "${field}_confirmation"
                        set confVal [if {[dict exists $dataDict $confKey]} {::lyn::json::unwrap [dict get $dataDict $confKey]}]
                        if {"$val" ne "$confVal"} { lappend fieldErrs "The $field confirmation does not match." }
                    }
                    same {
                        set other [if {[dict exists $dataDict $param]} {::lyn::json::unwrap [dict get $dataDict $param]}]
                        if {"$val" ne "$other"} { lappend fieldErrs "The $field and $param must match." }
                    }
                    different {
                        set other [if {[dict exists $dataDict $param]} {::lyn::json::unwrap [dict get $dataDict $param]}]
                        if {"$val" eq "$other"} { lappend fieldErrs "The $field and $param must be different." }
                    }
                }
            }

            if {[llength $fieldErrs] > 0} {
                dict set errors $field $fieldErrs
            } elseif {$exists} {
                # A number is given back as Tcl counts with it: 08 would be an error in expr, and 010 would be 8
                dict set validated $field [if {$num ne ""} {set num} else {set val}]
            }
        }

        if {[dict size $errors] > 0} {
            ::lyn::throw_validation $errors
        }
        return $validated
    }
}
