# Documentation

The guides for Lyn Tcl 0.2.4. New here? Read [Getting Started](getting-started.md), then [Components](components.md) and [Pages](pages.md), and
look at [Limits](limits.md) for what it doesn't do.

## Start

| Guide | About |
| --- | --- |
| [Getting Started](getting-started.md) | Install, a first page, project layout, `lyn.json`, `.env` |
| [Project Structure](project-structure.md) | The folders and `lyn.json`, the same in every Lyn port |
| [Snippets](snippets.md) | Short recipes to copy |
| [Command Line](cli.md) | Every `lynt` command, and checks for CI |

## Pages and components

| Guide | About |
| --- | --- |
| [Components](components.md) | Markup, values, state, events, server functions, drag and drop |
| [Pages, Layouts and Navigation](pages.md) | URLs, parameters, titles, layouts, 404 |
| [Shared Context](context.md) | State that several components share |
| [The Languages of `.lynt`](browser-stdlib.md) | What markup, handlers and Tcl that follows state can use |
| [UI Components](ui-components.md) | `DataTable`, `Pagination`, `VirtualList`, `CrudPanel`, `Modal`, `Toast`, `Badge`, `Card` |

## Server

| Guide | About |
| --- | --- |
| [JSON Endpoints and Validation](endpoints.md) | `@Route`, requests, responses, rules, CORS |
| [Database](database.md) | SQLite: queries, transactions, migrations, models |
| [Cache](cache.md) | Memory and Redis |
| [Uploads and Storage](uploads-and-storage.md) | Checking files, local disk and S3, links that expire |
| [Mail](mail.md) | SMTP, and mail in tests |
| [Auth, Permissions and Middleware](auth-and-middleware.md) | Sign-in, guards, gates, roles, sessions, tokens, OAuth |
| [Admin Console](admin.md) | `/_lyn/admin`, `@Admin`, who gets in, roles and permissions |
| [Security](security.md) | What to check first, headers, proxies |

## Live and background

| Guide | About |
| --- | --- |
| [Live Updates](live.md) | `[live]`, channels, who may listen |
| [Jobs and Schedules](queue-and-schedule.md) | Background jobs with progress, cron |
| [Microservices](microservices.md) | Running some functions in another process |

## Working with it

| Guide | About |
| --- | --- |
| [Hot Reloading](hot-reloading.md) | What `lynt serve` picks up |
| [Lyn Studio](studio.md) | Routes, the component graph, database, jobs, requests and components of others while developing |
| [Studio and Admin API](studio-api.md) | What both answer, in every Lyn port |
| [Editors](editors.md) | The language server, Neovim, Helix |
| [Testing](testing.md) | `::lyn::testing`, and the browser side |
| [Building and Deploying](building-and-deploying.md) | systemd, HTTPS, production mode |
| [Upgrading](upgrading.md) | What changed for existing apps |
| [Limits](limits.md) | What this version doesn't do |
