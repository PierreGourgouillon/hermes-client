# What Hermes's HTTP API offers for Scheduled Tasks

Research note, 2026-12-01. Vocabulary as in `GLOSSARY.md`: a **Scheduled Task** is a Hermes cron job, a **Run** is one execution of it, a **Conversation** is a Hermes session. Hermes's own names (`job`, `session`, `cron`) appear only where they are the literal API or source identifiers.

## Sources

Only primary sources: the source code and the bundled official docs of Hermes Agent, repository `NousResearch/hermes-agent`.

- Tag **`v0.23.5`**, commit `a428f5344f777ccafe389c79d5b09384abef1437` (2026-11-27). Every file path and line number below is at this tag.
- `main` at commit `71a25b53a8bb2a8a1b7592bc9daa1e3e2dce9146` (2026-12-01), compared with the tag for the files cited here.

`v0.23.5` is the latest released version at the time of writing (the only newer tags are `rc.*-v0.23.6` release candidates and canaries). See [Differences with the latest code](#differences-with-the-latest-code).

Nothing here was checked against a running instance. "Verified" means read in the source at the tag; what is inferred or left open is listed in [Not verified](#not-verified).

## Short answers

1. `GET /api/jobs` returns `{"jobs": [...]}`; each job is the stored record, unfiltered, plus a few derived fields. Without `include_disabled=true` (or `=1`), jobs whose `enabled` is false are left out: paused ones and completed ones.
2. A job can be modified (`PATCH /api/jobs/{id}`, nine fields), paused and resumed (`POST .../pause`, `POST .../resume`), and deleted (`DELETE /api/jobs/{id}`), all on the same API server and with the same bearer key.
3. Deleting a job does not touch the sessions of its past Runs. It removes the job record, its output files and its notepad, and stops a Run in progress.
4. Through this API, a Run's session names its job only by the job's **name**, in the session title (`<name> · <Mon DD HH:MM>`), and by the job's **prompt**, in its first message. The session id is an opaque hash, no field of the session row carries the job id, and `GET /api/sessions` cannot filter on a job. Hermes does store the link (and its dashboard server exposes it), but the API server does not.
5. Yes. The first message of a Run is built from the job's prompt as stored when the Run starts, so Runs after a prompt change carry the new prompt, and Runs before it keep the old one.

## 1. The job object

### Routes

Registered in `gateway/platforms/api_server.py` (route table, lines 1594-1601):

| Method | Path | Handler |
| --- | --- | --- |
| GET | `/api/jobs` | `_handle_list_jobs` |
| POST | `/api/jobs` | `_handle_create_job` |
| GET | `/api/jobs/{job_id}` | `_handle_get_job` |
| PATCH | `/api/jobs/{job_id}` | `_handle_update_job` |
| DELETE | `/api/jobs/{job_id}` | `_handle_delete_job` |
| POST | `/api/jobs/{job_id}/pause` | `_handle_pause_job` |
| POST | `/api/jobs/{job_id}/resume` | `_handle_resume_job` |
| POST | `/api/jobs/{job_id}/run` | `_handle_run_job` |

Common to all of them (`_cron_request_guard`, `api_server.py` 3276-3296):

- bearer authentication, as for the rest of the API server;
- `501 {"error": "Cron module not available"}` when the cron module cannot be imported;
- `{job_id}` must match `[a-f0-9]{12}` exactly, otherwise `400 {"error": "Invalid job ID format"}`. A job id is the first 12 hex characters of a UUID4 (`cron/jobs.py` 1834);
- an unexpected failure is `500 {"error": "<redacted text>"}`.

The official docs list these eight endpoints with one sentence each and no field reference (`website/docs/user-guide/features/api-server.md`, section "Jobs API", lines 679-713). The field list below comes from the source.

### What `include_disabled` changes

`_handle_list_jobs` (`api_server.py` 3320-3329) reads `include_disabled` as true only for the values `true` and `1` (case-insensitive) and returns `{"jobs": list_jobs(include_disabled=...)}`.

`list_jobs` (`cron/jobs.py` 1954-1969) drops, when the flag is false, every job whose `enabled` is false. A job is disabled in three cases:

- it was **paused** (`pause_job`, `cron/jobs.py` 2141-2151, or `enabled: false` through PATCH);
- it is **completed**: a one-off job after its Run, or a job whose repeat budget is used up (`_complete_job_record`, `cron/jobs.py` 1652-1654, sets `enabled=False, state="completed", next_run_at=None`);
- it was created paused.

So a paused recurring Scheduled Task is invisible without `include_disabled=true`.

There is no pagination, no other filter and no sort parameter. The order is the order of the store (creation order).

A completed one-off job does not stay forever: a sweep removes it 7 days after its last Run by default (`COMPLETED_ONESHOT_RETENTION_DAYS`, config key `cron.completed_retention_days`, `cron/jobs.py` 2780-2836).

### Fields

The handler serialises the stored record as is: there is no allow-list on output. The fields below are the ones `create_job` writes (`cron/jobs.py` 1866-1913) plus the ones `_normalize_job_record` (511-532) and `list_jobs` add. Other bookkeeping keys can appear over the life of a job (for example `fire_claim`, `run_claim`, `pending_slot`, `canonical_completions`, `manual_run_at`, `quota_hold_until`); a client should ignore keys it does not know.

Identity and content:

| Field | Type | Meaning |
| --- | --- | --- |
| `id` | string | 12 hex characters. Immutable (`_IMMUTABLE_JOB_FIELDS`). |
| `name` | string | Given name; when none was given, the first 50 characters of the prompt (then of the first skill, the script, or `"cron job"`). Never empty in a response. |
| `prompt` | string | The task text, stripped at creation. Always a string in a response (`""` when absent). |
| `skills` | string[] | Skills loaded before the prompt. `skill` is the first one or `null` (legacy alias). |
| `script`, `no_agent`, `monitor_script`, `monitor_url`, `monitor_state`, `context_from` | mixed | Script-based and monitor-based variants. `no_agent: true` means no agent turn and **no session** for its Runs. |
| `model`, `provider`, `base_url` | string or null | Per-job model pin; `null` means "follow the main model". |
| `enabled_toolsets`, `workdir` | list or null, string or null | Tool allow-list and working directory. |
| `created_at` | ISO 8601 string | With UTC offset. |
| `origin` | object or null | Where the job was created. For a job created over this API: `{"platform": "api_server", "chat_id": "api", ...}` with network details of the creating request (`_cron_origin_from_request`, `api_server.py` 1396-1403). Not something to show a user. |

Schedule:

| Field | Type | Meaning |
| --- | --- | --- |
| `schedule` | object | See the three shapes below. |
| `schedule_display` | string | Human-readable form; never empty in a response (falls back to parts of `schedule`, then `"?"`). |
| `timezone` | string, optional | IANA zone pinning the schedule's wall clock. Absent means the instance's configured zone. |
| `grace_minutes`, `catch_up` | optional | Catch-up policy for a missed slot. Absent means the global setting. |
| `repeat` | object | `{"times": <int or null>, "completed": <int>}`. `times: null` means forever. A one-off job gets `times: 1` by default. |
| `next_run_at` | ISO 8601 string or null | `null` while paused at creation, and once completed. |

The three shapes of `schedule` (`parse_schedule`, `cron/jobs.py` 791-865):

```json
{"kind": "once",     "run_at": "2026-12-02T14:00:00+01:00", "display": "once at 2026-12-02 14:00"}
{"kind": "interval", "minutes": 30,                           "display": "every 30m"}
{"kind": "cron",     "expr": "0 9 * * 1-5",                   "display": "0 9 * * 1-5"}
```

- `once`: `run_at` is an ISO 8601 instant with offset. `display` is `once at YYYY-MM-DD HH:MM` for a timestamp, `once in <duration>` for an `in 30m` input.
- `interval`: `minutes` is an integer; `display` is always `every <minutes>m` (so "every 2h" displays as `every 120m`).
- `cron`: `expr` is a 5 or 6 field cron expression. `display` is the text the schedule was entered as: the expression itself, or the natural phrase when one was used (`every monday 9am`, `weekdays at 9am`), in which case `expr` holds the translated expression.

Recurring means `kind` is `interval` or `cron`.

State:

| Field | Type | Meaning |
| --- | --- | --- |
| `enabled` | bool | What the scheduler obeys. |
| `state` | string | `scheduled`, `paused`, `completed` or `error`. In a response it is derived by `effective_job_state` (`cron/jobs.py` 546-559): an enabled job never reads `paused`; `error` is a recurring job whose next run could not be computed. |
| `paused_at`, `paused_reason` | string or null | Set by a pause, cleared by a resume. |

Last Run and its outcome (`_record_run_outcome`, `cron/jobs.py` 2360-2396):

| Field | Type | Meaning |
| --- | --- | --- |
| `last_run_at` | ISO 8601 string or null | End of the last Run (the moment its outcome was recorded). |
| `last_status` | string or null | `ok`, `error`, `delivery_failed` (the agent succeeded, the delivery did not), `cancelled`, or an explicit status such as `blocked_config`. |
| `last_error` | string or null | Sanitised error of the last Run; `null` after a success or a cancellation. |
| `last_delivery_error` | string or null | Why the last delivery failed. |
| `last_delivery_unverified` | mixed or null | Targets that accepted the message without proof of receipt. |
| `last_failure` | `{"at", "detail"}` or null | The most recent failed Run. Not cleared by a later success. |
| `failure_streak` | int | Consecutive failed Runs; delivery failures do not count. |
| `latest_execution` | object or null | **List only.** Newest row of the execution ledger for this job: `id`, `job_id`, `source`, `status` (`claimed`, `running`, `completed`, `failed`, `unknown`, `cancelled`, `missed`), `claimed_at`, `started_at`, `finished_at`, `error`, `delivery_outcome`, `scheduled_instant`, `progress_at`, and process bookkeeping (`cron/executions.py` 62-105). |
| `live_execution` | object or null | **List only.** The attempt currently `claimed` or `running`, if any. Same shape. |

`latest_execution` and `live_execution` are added by `list_jobs` only. `GET /api/jobs/{id}` and the answers of PATCH, pause and resume return the job without them (`get_job`, `cron/jobs.py` 1918-1921).

An execution row carries no session id (`cron/executions.py` 62-105).

Delivery:

| Field | Type | Meaning |
| --- | --- | --- |
| `deliver` | string | Target of the Run's final reply. `"local"` (kept on the instance only; the default for a job created over this API), `"origin"` (back to where it was created), a platform target such as `"telegram:123456"`, or a comma-separated combination. Documented in `website/docs/user-guide/features/cron.md`, section "Delivery options" (line 663 onwards). |
| `failure_deliver`, `attach_to_session`, `wrap_response`, `reasoning_effort`, `interpreter` | optional | Present only when explicitly set. |

## 2. Modify, pause, resume, delete

### Modify: `PATCH /api/jobs/{job_id}`

Handler: `gateway/platforms/api_server_cron_jobs.py` (`handle_update_job`, lines 43-62). Store function: `update_job`, `cron/jobs.py` 2086-2138.

Body: a JSON object. Only these keys are kept, the others are silently dropped (`_UPDATE_ALLOWED_FIELDS`, `api_server.py` 3272):

`name`, `schedule`, `prompt`, `deliver`, `skills`, `skill`, `repeat`, `enabled`, `timezone`

It is a partial update: keys left out keep their value.

| Field | Accepted value | Effect |
| --- | --- | --- |
| `name` | string, at most 200 characters | Stored as given. |
| `prompt` | string, at most 5000 characters, passed through the prompt-injection scan | Stored as given (not stripped, unlike at creation). An empty prompt is refused when the job has no script and no skill. |
| `schedule` | **string**, in the same grammar as at creation (`"every 2h"`, `"0 9 * * 1-5"`, `"every monday 9am"`, `"in 30m"`, `"2026-12-02T14:00:00"`) | Parsed into the `schedule` object; `schedule_display` and, unless the job is paused, `next_run_at` are recomputed. The `schedule` **object** returned by GET is not accepted back: a non-string is a 400. Changing the kind between one-off and recurring re-derives `repeat.times` (1 for one-off, forever for recurring) unless `repeat` is sent too. |
| `timezone` | IANA zone name; empty clears the pin | Validated; `next_run_at` is recomputed in the new zone. |
| `repeat` | integer, `"forever"`, `"once"`, a numeric string, or the `{"times", "completed"}` object | `times` replaced; `completed` kept. Zero or negative means forever. |
| `deliver` | string | Stored as given; not validated at this point. |
| `skills` / `skill` | list of strings / string | Normalised into `skills` and `skill`. |
| `enabled` | boolean | Sets the flag alone. See the warning below. |

Answers:

- `200 {"job": {...}}`: the updated job (without `latest_execution` / `live_execution`).
- `400 {"error": "..."}`: body not valid JSON or not an object; `"No valid fields to update"` when no allowed key is present; `"Name must be a string"` and the like; `"Name must be ≤ 200 characters"`; `"Prompt must be ≤ 5000 characters"`; the scan's message; and any value the store rejects (unknown schedule, unknown zone, invalid repeat, one-off time in the past, empty payload, attempt to reactivate a completed job).
- `404 {"error": "Job not found"}`.
- `500 {"error": "..."}` for anything else.

**Do not pause or resume through `enabled`.** `PATCH {"enabled": false}` stops the job but writes no pause marker, so its `state` keeps reading `scheduled`. `PATCH {"enabled": true}` on a job paused through `/pause` leaves `paused_at` set: `is_job_runnable` (`cron/jobs.py` 540-543) then still refuses to run it, while `effective_job_state` reports it as `scheduled`. The dedicated routes write a consistent record.

A completed job cannot be brought back through PATCH (`_reject_terminal_activation`, `cron/jobs.py` 1972-1985): the store raises, the API answers 400.

A PATCH does not interrupt a Run in progress.

### Pause: `POST /api/jobs/{job_id}/pause`

No body is read. Sets `enabled: false`, `state: "paused"`, `paused_at: <now>`, `paused_reason: null` (`pause_job`, `cron/jobs.py` 2141-2151; the API passes no reason). `next_run_at` is left as it was.

Answers: `200 {"job": {...}}`, `404 {"error": "Job not found"}`, `400` for a malformed id, `500` otherwise.

### Resume: `POST /api/jobs/{job_id}/resume`

No body is read. Sets `enabled: true`, `state: "scheduled"`, clears `paused_at` and `paused_reason`, and sets `next_run_at` (`resume_job`, `cron/jobs.py` 2154-2191):

- for a recurring job whose stored `next_run_at` passed while it was paused, that past instant is kept, and the normal late/catch-up policy decides at the next tick whether the missed slot runs once or is skipped;
- otherwise it is recomputed from now.

Answers: `200 {"job": {...}}`, `404`, `400` for a malformed id. Resuming a one-off job whose time is past raises in the store; on this route that comes back as a `500` (only PATCH maps store rejections to 400; see `job_response` in `api_server_cron_jobs.py` 13-28 and `_job_lookup_or_mutate`, `api_server.py` 3316-3318).

### Delete: `DELETE /api/jobs/{job_id}`

`_handle_delete_job`, `api_server.py` 3382-3393; `remove_job`, `cron/jobs.py` 2274-2305.

Answers: `200 {"ok": true}`, `404 {"error": "Job not found"}`, `400` for a malformed id, `500` otherwise. The deleted job is not returned.

### Also there, out of scope for the section

`POST /api/jobs/{job_id}/run` queues an immediate Run (optional body `{"prompt": "..."}` appended to that Run only) and answers `{"job": {...}}`. `POST /api/jobs` creates a job (`name` and `schedule` required).

## 3. What deleting a job does to its past Runs

`remove_job` (`cron/jobs.py` 2274-2305) does exactly this:

1. removes the record from the job store;
2. stops the job's Run in progress, if any (`cancel_job_run`), unless the job is deleting itself from inside its own Run;
3. deletes the job's output directory (the per-Run Markdown documents under the instance's `cron/output/<job_id>/`);
4. clears the job's notepad;
5. drops an in-memory lock entry.

It makes no call to the session store. **The sessions of past Runs stay**, with their messages, still listed by `GET /api/sessions?source=cron`. They are then orphans: nothing in the API links them to a job any more, and their title still shows the job's old name. Removing them is a separate `DELETE /api/sessions/{id}` per session.

The docs say only: "Remove a job. Also cancels any in-flight run." (`api-server.md`, line 701).

Sessions of Runs are subject to Hermes's general session retention like any other session; that policy was not studied here.

## 4. What in a Run's session names its job

### How a Run gets its session (v0.23.5)

For a job that runs the agent (anything but `no_agent`), `run_job` hands the Run to the gateway's session authority (`cron/scheduler.py` 2524-2530 → `cron/scheduler_authority.py` `run_canonical_job`, 55-152 → `gateway/session_cron.py` `_create`, 106-151):

- the Run gets an execution id (32 hex characters, the id of its row in the execution ledger);
- its request id is `cron:<job_id>:<execution_id>` (`cron_request_id`, `persistence/authority/bindings.py` 52-54);
- its **session id** is `"local-" + sha256(JSON [profile_id, "cron-owner", request_id])` (`local_session_id`, same file, 46-49);
- the session is created with `source = "cron"` and `platform = "cron"` (`session_cron.py` 141).

So the session id is an opaque hash. It depends on the job id but does not show it.

The older form `cron_<job_id>_<YYYYMMDD_HHMMSS>` still exists in the code (`cron/scheduler.py` 2533-2534) and in the store's queries, which call it "pre-unified" or "legacy" (`persistence/sqlite/conversation/_store/portability.py` 104-116). At v0.23.5 a new agent Run no longer takes that branch. An instance upgraded from an older version can still hold sessions with such ids; in those, the job id is readable between `cron_` and the timestamp.

A `no_agent` job creates no session at all.

### The session row, as `GET /api/sessions` returns it

`_session_response` (`api_server.py` 2443-2476) exposes only: `id`, `source`, `user_id`, `model`, `title`, `started_at`, `ended_at`, `end_reason`, `message_count`, `tool_call_count`, token and cost counters, `api_call_count`, `parent_session_id`, `last_active`, `preview`, `_lineage_root_id`, `pinned`, `archived`, `hidden`, `has_system_prompt`, `has_model_config`, `is_internal_child`.

No job id, no execution id, no request id.

Two of these fields say something about the job:

- **`title`**: set when the Run ends (`_finalize_cron_session`, `cron/scheduler.py` 2079-2125) to `<job name, whitespace collapsed, first 60 characters> · <Mon DD HH:MM>`, for example `Morning briefing · Dec 01 08:00`. If the name is blank, `cron <job_id> · <Mon DD HH:MM>`; if the title write fails, `cron <job_id>`. On a title collision a ` #2`, ` #3` suffix is added. The title is empty while the Run is in progress. It is the job's **name at the time of the Run**, not its id: two jobs with the same name are indistinguishable, a rename splits the history, and a user can rename a session.
- **`end_reason`**: `cron_complete` when the Run ended with an assistant reply (the `[SILENT]` reply included), `cron_incomplete_no_output` when it ended without one (`scheduler.py` 2126-2160), `cron_suppressed` when a gate stopped the Run before the agent ran (`cron/scheduler_session_cleanup.py` 8-32). This is the outcome of that Run, which the job object gives only for the last one.

### The first message

The first user message of the session is the assembled prompt (`_build_job_prompt`, `cron/scheduler_prompt.py` 310-383):

1. for a job with skills, the skill blocks come first;
2. a fixed instruction block starting with `[IMPORTANT: You are running as a scheduled cron job.` (`_CRON_HINT`, 270-291);
3. a line `[CURRENT RUN TIME: <weekday>, <YYYY-MM-DD HH:MM zone> (UTC±HH:MM)]` (`_run_time_line`, 294-307);
4. optionally the job's notepad section and context blocks (script output, output of other jobs);
5. the job's `prompt`, verbatim;
6. optionally `## Run Context` sections (a manual Run's extra prompt, monitor data).

Neither the job id nor the job name is written anywhere in it. The only thing naming the job is the prompt text itself.

### Filtering `GET /api/sessions`

`_handle_list_sessions` (`api_server.py` 2523-2575) reads these query parameters: `limit` (default 50, at most 200), `offset`, `source`, `include_children`, `title`, `include_hidden` (honoured only together with `title`).

- `source=cron` is the only cron-related filter.
- `title` is an **exact** match on the whole title. Since a Run's title ends with its date and time, it cannot select "all the Runs of a job".
- There is no filter on a job id, an id prefix or a title prefix.

The answer is `{"object": "list", "data": [...], "limit", "offset", "has_more"}`, most recently active first.

### Hermes knows the link, on another surface

The link from a Run's session to its job is stored (the session's admission row holds the request id `cron:<job>:<execution>`), and the store can read it both ways: `list_cron_job_runs(job_id)` and `cron_run_identity(session_id)` (`persistence/sqlite/conversation/_store/portability.py` 104-145).

These are used by:

- the **dashboard web server**, a separate HTTP server with its own authentication: `GET /api/cron/jobs/{job_id}/runs` (`hermes_cli/web_routers/cron.py` 788) and the `cron_job_id` / `cron_execution_id` fields it adds to a cron session (`hermes_cli/web_routers/sessions.py` 630-631);
- the CLI, `hermes cron runs [job_id]` (`hermes_cli/cron.py` 345).

The API server (`gateway/platforms/api_server.py`), the one that serves `/api/jobs` and `/api/sessions`, uses neither.

### Consequence for matching a Run to its Scheduled Task

Through the API server alone, the candidates are:

| Clue | Where | Weakness |
| --- | --- | --- |
| Prompt contained in the first message | `GET /api/sessions/{id}/messages?order=oldest` | One extra request per Run. Breaks for Runs older than a prompt change (section 5). Ambiguous when two jobs share a prompt or one prompt contains another. |
| Job name at the start of the title | The list itself, no extra request | Name truncated to 60 characters, whitespace collapsed. Breaks on a rename. Ambiguous for same-named jobs and for a name that is a prefix of another. Empty while the Run is in progress. |
| Time: session `started_at` against the job's `last_run_at` or `latest_execution` | Both lists | Only identifies the latest Run of each job. |
| Recomputing the session id from `latest_execution.id` | `GET /api/jobs` | Needs the instance's internal profile id, which this API does not give; relies on an internal derivation; only the latest Run. Not usable. |

None is a key. A component that sees Runs as they appear can record the match once, at that moment, and keep it, which removes the dependence on the job's later name or prompt.

## 5. Does changing the prompt change the first message of later Runs

Yes.

- When a Run starts, the session authority reads the job from the store at that moment (`get_job(jid)`, `gateway/session_cron.py` 131) and freezes that copy for the Run (`request_json`, line 142). The Run executes the frozen copy (`execute`, same file, 310-312).
- `_build_job_prompt` takes `job["prompt"]` from it (`cron/scheduler_prompt.py` 323).

So:

- a Run that **starts after** the PATCH carries the new prompt in its first message;
- a Run **already started** keeps the prompt it started with;
- **past Runs are not rewritten**: their first message still holds the old prompt.

For a matcher that looks for the job's *current* prompt in a Run's first message, a prompt change therefore disconnects every earlier Run of that job, and a Run in progress during the change.

Two details matter for such a matcher:

- at creation the prompt is stripped of surrounding whitespace (`create_job`, `cron/jobs.py` 1844); through PATCH it is stored as sent. Trim before comparing;
- the prompt is not always the end of the message: a `## Run Context` section can follow it.

## Differences with the latest code

Compared `v0.23.5` with `main` at `71a25b5` for `gateway/platforms/api_server.py`, `gateway/platforms/api_server_cron_jobs.py`, `cron/jobs.py`, `cron/executions.py`, `cron/scheduler_prompt.py`, `gateway/session_cron.py` and `persistence/authority/bindings.py`:

- the jobs routes, the PATCH allow-list, the job fields, the sessions routes and their filters, the prompt assembly and the session id derivation are **unchanged**;
- the only changes in these files are internal: a retry cause for a locked session store, a longer lock wait on the execution ledger, a guard against a re-delivered fire on `/api/cron/fire`, and moved imports.

Nothing on `main` adds a job id to the session row of the API server or a job filter to `GET /api/sessions`.

## Not verified

- **Behaviour of a live instance.** Everything above is read from source. In particular, the claim that the assembled prompt is stored verbatim as the first user message of the session rests on `run_conversation(prompt)` being called with it (`cron/scheduler.py` 1948) and on what `hermes-sidecar` already observes; the persistence path inside the agent was not traced.
- **`user_id` of a cron session** and whether anything useful is in `preview`: not traced.
- **Session retention.** Whether and when Hermes prunes or archives old cron sessions on its own (`session_retention.py`) was not studied; it bounds how far back a list of Runs can go.
- **Runs that outgrow their context.** A long Run can continue in a child session after compression; the store's own run listing only returns the first session of a Run (`portability.py` 112-116). How `GET /api/sessions?source=cron` shows such a Run was not traced.
- **Exact wording of error messages** raised deep in the store (schedule, zone, repeat validation) was not enumerated; only the status code mapping was.
- **Versions before 0.23.5.** Not read. The `cron_<job_id>_<timestamp>` session ids come from an earlier design; from which version the hashed ids apply was not established.
