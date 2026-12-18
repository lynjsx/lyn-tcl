# Lyn Studio

`lynt serve` has development tools at `/_lyn/studio`:

| Screen | Shows |
| --- | --- |
| Overview | Counts of pages, endpoints and functions, and the state of the app |
| Routes | Pages, endpoints, server functions, services and middlewares |
| Database | Tables and their rows, SQL, migrations |
| Jobs | Waiting and failed ones: run, try again, remove |
| Profiler | The last 100 requests: status, time, SQL statements, errors |
| Sign in as | Take on an account without its password |
| UI kit | Add components and pages to the project |

It answers only this computer, under the name `localhost` or an address, and neither a page of another site nor a request that came through a
proxy. Another name that you use for this computer goes into `LYN_STUDIO_HOSTS`. In production it doesn't exist.

Its screens are made from a JSON API at `/_lyn/studio/api/`:

```bash
curl http://127.0.0.1:8080/_lyn/studio/api/routes
curl -H 'X-Lyn-Studio: 1' -H 'Content-Type: application/json' -X POST -d '{"id":"all"}' http://127.0.0.1:8080/_lyn/studio/api/queue/retry
```
