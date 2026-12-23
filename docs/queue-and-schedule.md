# Jobs and Schedules

## Background jobs

```tcl
# app/jobs.tcl
namespace eval shop {
    proc export_orders {payload job} {
        set id [dict get $job id]
        foreach percent {25 50 75} {
            ::lyn::queue::update_progress $id running $percent "$percent of 100"
        }
        ::lyn::queue::update_progress $id completed 100 "Done" [::lyn::json::obj rows [::lyn::json::jint [dict get $payload rows]]]
    }
}
::lyn::queue::register export ::shop::export_orders
::lyn::live::channel "job:{id}" {apply {{user params} { ::lyn::queue::is_owner [dict get $params id] $user }}}
```

```tcl
# app/boot.tcl
foreach file {jobs tasks} { source [file join [file dirname [info script]] $file.tcl] }
```

```tcl
# ui/pages/export.lynt
namespace eval shop::pages {
    # @Server
    # @Auth
    # @RateLimit(5, 60)
    proc start_export {} {
        return [jint [::lyn::queue::dispatch export [dict create rows 100] default 0 [::lyn::auth::id]]]
    }

    # @Server
    # @Auth
    proc export_progress {id:int} {
        if {![::lyn::queue::is_owner $id [::lyn::auth::user]]} { ::lyn::throw_http 404 "There is no such export" }
        return [::lyn::json::from_dict [::lyn::queue::job_progress $id] {job_id progress}]
    }

    # @Auth
    proc Export {} {
        set job [state [obj]]

        fn watch {id} {
            $job = export_progress(id);
            if ($job.status == "pending" || $job.status == "running") setTimeout(() => watch(id), 1000);
        }

        return (
            <main>
                <button onClick={() => watch(start_export())}>Export</button>
                <progress max="100" value={$job.progress || 0}></progress> {$job.message}
            </main>
        )
    }
}
```

```bash
lynt queue:work            # runs the jobs that wait, then stops
```

`::lyn::queue::dispatch name payload ?queue? ?delay? ?owner? ?key?`:

| Argument | |
| --- | --- |
| `payload` | A dict |
| `queue` | `default`. Another name for jobs that another worker runs |
| `delay` | Seconds to wait |
| `owner` | The id of the user it belongs to |
| `key` | While a job with this key waits or runs, no second one is made: you get the id of the first |

| Command | |
| --- | --- |
| `::lyn::queue::update_progress id status percent message ?result?` | Says how far it is, and publishes it on the live channel `job:<id>` |
| `::lyn::queue::job_progress id` | A dict with `status` (`pending`, `running`, `completed`, `failed`), `progress`, `message`, `result`, `error`. Of a failed job it says [only that it failed](#what-pages-learn-of-a-failed-job) |
| `::lyn::queue::is_owner id user` | Job ids are numbers in a row: ask before showing one |

- Jobs need the database. The web server doesn't run them: let cron or a systemd timer start `lynt queue:work` once a minute.
- A job that stops with an error goes to the list of failed jobs, and isn't tried again by itself: `lynt queue:failed`, `lynt queue:retry 12`.
- So does one whose payload isn't JSON, as when another program wrote it. It can't be tried again.
- A job that says nothing for a minute counts as lost, and another worker may run it again. Report progress in long ones, and write jobs so
  that running twice does no harm. The first worker can't report on it or end it any more: its next `update_progress` is an error.
- After three workers that stopped halfway, the job counts as failed.
- A database transaction that a job leaves open is undone, and the job fails.

### What pages learn of a failed job

`message` and `error` are `The job failed`, also while you develop, because the words of an error can hold a path, SQL or a password. The reason is
in the log, in `lynt queue:failed` and in [Studio](studio.md). An error that you throw for visitors, as with
`::lyn::throw_http 422 "The file has no rows"`, reaches them as it is.

## Schedules

```tcl
# app/tasks.tcl
::lyn::schedule::call clean-up "0 3 * * *" { ::lyn::db::execute {DELETE FROM drafts WHERE created_at < strftime('%s', 'now') - 604800} } "Removes old drafts"
::lyn::schedule::call digest "30 8 * * 1-5" ::shop::morning_mail "Mail on working days"
```

```bash
lynt schedule:list
* * * * * lynt schedule:run /srv/shop && lynt queue:work /srv/shop     # in a crontab
```

Minute, hour, day, month, weekday (0 and 7 are Sunday), with `*/15`, `9-17`, `5/15` (from 5 on, every 15) and `1,15`; or `@hourly`, `@daily`, `@weekly`, `@monthly`, `@yearly`. The
times are UTC. A task whose time can't be read doesn't run: the log, `schedule:list` and Studio say why, and the others run. `schedule:run`
runs what is due in this minute, so it has to be called every minute; what was missed isn't made up for.

- As in cron, a task with a day and a weekday runs on both: `0 9 1 * 1` on the first and on Mondays. A field that starts with `*` doesn't count,
  so `0 9 */2 * 1` runs on Mondays that have an odd date.
- Names such as `MON` aren't read. A time that never comes, such as 31 February, has no next run.
- `schedule:run` prints which tasks ran and which failed, with the reason. One that fails doesn't stop the others of that minute, and a
  database transaction that it leaves open is undone: the log says so.
- A task that still runs when it is due again starts a second time. Write one that takes longer than its interval so that this does no harm.
- [Lyn Studio](studio.md#activity) → **Activity → Schedules** lists the tasks with their last run, and **Run now** runs one, due or not.
