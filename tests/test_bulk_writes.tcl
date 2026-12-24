# tests/test_bulk_writes.tcl — qb_update and qb_delete refuse a limit or offset, which they would leave out

namespace eval ::lyntest {
    test_case "Database: a write after a limit or offset is refused and changes nothing" {
        clean_slate
        ::lyn::db::connect "sqlite:[file join [make_temp_dir bulk] app.sqlite]"
        ::lyn::db::execute {CREATE TABLE teas (id INTEGER PRIMARY KEY, name TEXT, note TEXT)}
        foreach name {Assam Ceylon Sencha} { ::lyn::db::qb_insert [::lyn::db::qb teas] [dict create name $name] }
        set q [::lyn::db::qb teas]
        foreach part {limit offset} {
            foreach {write rest} {qb_update {{name Same}} qb_delete {}} {
                foreach n {0 1} {
                    assert_throws {::lyn::db::$write [::lyn::db::qb_$part [::lyn::db::qb_where $q id > 0] $n] {*}$rest} "$write can't follow qb_$part"
                }
                assert_eq "[::lyn::db::qb_count $q] [::lyn::db::qb_count [::lyn::db::qb_where $q name Same]]" "3 0" "$write after $part changed nothing"
            }
        }
        assert_eq [::lyn::db::qb_update [::lyn::db::qb_order [::lyn::db::qb_where $q id > 1] id] {note new}] 2 "an order alone"
        assert_eq [::lyn::db::qb_delete [::lyn::db::qb_where $q id > 1]] 2
        assert_eq [::lyn::db::qb_count $q] 1
    }
}
