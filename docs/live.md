# Live Updates

```tcl
# ui/pages/board.lynt
namespace eval board::pages {
    # @Server
    proc list_notes {} {
        return [::lyn::json::from_rows [::lyn::db::query {SELECT id, body FROM notes ORDER BY id DESC LIMIT 50}] {id}]
    }

    # @Server
    # @RateLimit(20, 60)
    proc add_note {body:string} {
        ::lyn::validator::validate [dict create body $body] {body required|max:140}
        ::lyn::db::execute {INSERT INTO notes (body) VALUES (?)} [list $body]
        ::lyn::live::publish notes
        return ok
    }

    proc Board {} {
        set notes [live notes [list_notes] list_notes]
        set draft [state ""]
        return (
            <main>
                <input name="draft" value={$draft} onInput={e => $draft = e.target.value} />
                <button onClick={() => { add_note($draft); $draft = ""; }}>Add</button>
                <ul>{$notes.map(n => <li key={n.id}>{n.body}</li>)}</ul>
            </main>
        )
    }
}
```

```sql
-- database/migrations/20260101_120000_create_notes.sql
-- UP
CREATE TABLE notes (id INTEGER PRIMARY KEY, body TEXT NOT NULL);
CREATE TABLE members (room_id INTEGER NOT NULL, user_id INTEGER NOT NULL);
CREATE TABLE messages (id INTEGER PRIMARY KEY, room_id INTEGER NOT NULL, text TEXT NOT NULL);

-- DOWN
DROP TABLE messages;
DROP TABLE members;
DROP TABLE notes;
```

`[live channel first function arguments…]`: when something is published on the channel, the page calls the server function again and shows its
answer.

## Who may listen

A channel is closed until `::lyn::live::channel` opens it. The command gets the user (an empty text for a visitor) and the parts of the name:

```tcl
# app/boot.tcl
::lyn::live::channel notes {apply {{user params} { return 1 }}}

::lyn::live::channel "room:{id}" {apply {{user params} {
    if {$user eq ""} { return 0 }
    set rows [::lyn::db::query {SELECT 1 AS yes FROM members WHERE room_id = ? AND user_id = ?} [list [dict get $params id] [dict get $user id]]]
    return [llength $rows]
}}}
```

```tcl
# ui/pages/room.lynt
namespace eval board::pages {
    # @Server
    # @Auth
    proc room_messages {id:int} {
        if {![::lyn::live::can_subscribe room:$id [::lyn::auth::user]]} { ::lyn::throw_http 403 "This room isn't yours" }
        return [::lyn::json::from_rows [::lyn::db::query {SELECT id, text FROM messages WHERE room_id = ? ORDER BY id} [list $id]] {id}]
    }

    # @Auth
    # @Route("/rooms/{id}")
    proc Room {id:int} {
        set messages [live "room:$id" [room_messages $id] room_messages $id]
        return (<ol>{$messages.map(m => <li key={m.id}>{m.text}</li>)}</ol>)
    }
}
```

The function that fetches the data has to ask for itself who may read it: the channel only says that something changed.

## Seeing the events

[Lyn Studio](studio.md#activity) → **Activity → Live Hub** lists the channels and the last 50 events, and sends one to try a page.

## Good to know

- `[live "tasks,columns" …]` listens to several channels, 32 at most.
- Pages ask the server for news: every 1.5 seconds while things change, and down to every 10 seconds when they don't. There is no open
  connection.
- With a database, events are stored there, so `lynt queue:work` in another process can publish too. Events older than a day are removed.
- A page may stay open while the app restarts: it goes on with what is published next. When events are gone that a page hasn't seen, because
  it slept for more than a day or the database was replaced, it asks once for all its live values again.
- Publish where you write, also inside `::lyn::db::transaction`: pages hear of it when that is written, and not when it is undone. Only a
  transaction that you begin with a statement on [another database](database.md#more-than-one-database) isn't known here: publish after its
  `COMMIT`.
- While the events can't be read, because the database is locked for example, pages are shown with the values they have. The log says so.
- `::lyn::live::publish notes added $value` sends an event with a name and a `::lyn::json::` value, for a program that reads
  `/_lyn/live?channels=notes` itself. With `&since=` and the `cursor` of the last answer it gets what came after that. With `&stream=1` an `EventSource` reads it, and goes on after the last event that it had. When events in
  between are gone, each channel has a `change` without a value first.
