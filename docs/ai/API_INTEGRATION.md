# Backend API Integration Guide

This guide is the app agents' working integration handbook. It enables separate
agents and sessions to implement the Flutter client consistently without
inventing API behavior. The backend is the source of truth: the app and these
instructions must adapt when its implemented routes or schemas change.

## Read this before API work

1. Read `docs/ai/00_START_HERE.md` and `docs/ai/PROGRESS.md`.
2. Read this guide and the relevant interface, model, repository, provider,
   and offline-queue code before editing.
3. Use [`../orignal/05_API_CONTRACT.md`](../orignal/05_API_CONTRACT.md) for
   the detailed, app-facing behavior of implemented endpoints.
4. Compare the contract with the latest backend OpenAPI schema and, when
   reachable, the running backend's `/openapi.json` and `/docs`. The deployed
   host and links are recorded in
   [`../orignal/backend_api_docs.md`](../orignal/backend_api_docs.md).
   `backend_openapi.json` and the Swagger PDF in `docs/orignal/` are snapshots,
   not a promise that the deployed backend has not changed.
5. If the running backend disagrees with a local snapshot, do not guess or
   silently alter the app contract. Record the route, schema, environment,
   observed response, and request ID (if available); update the app-facing
   contract only from verified backend behavior.

`docs/orignal/` contains backend reference material and is read-only for app
agents. Do not edit backend code or those reference files from this frontend
repository. If the API changes, update this guide and the app-facing contract
with verified information, then update the client and tests in the same task.

## Authority and integration boundaries

Use this order when references conflict:

1. Verified behavior of the target backend deployment and its live OpenAPI
   schema.
2. `docs/orignal/05_API_CONTRACT.md`, the app-facing contract maintained from
   backend implementation.
3. Other `docs/orignal/` notes, generated schema snapshots, and Swagger PDF.
4. Historical app assumptions in `docs/ai/06_DECISIONS.md` and old task notes.

Never infer that a route exists from a product requirement, database table,
mock repository, old decision, sample, or Swagger UI PDF. Do not send a
`user_id` to select an account: protected routes use the bearer-token owner.
Do not access the backend database directly.

The default deployment URL documented by the backend team is
`https://healthnest-backend-i1ck.onrender.com`; the API prefix is
`/api/v1`. Keep the base URL configurable using the app's established
configuration pattern; do not scatter host strings in repositories or
commit credentials/secrets. Use HTTPS for deployed environments.

## Implemented API surface

These are the current implemented app-facing routes. Use the contract for
request/response fields and endpoint-specific behavior.

| Capability | Method and path | Authentication |
|---|---|---|
| Health | `GET /api/v1/health` | None |
| Login | `POST /api/v1/auth/login` | None |
| Current user | `GET /api/v1/auth/me` | Bearer |
| Logout | `POST /api/v1/auth/logout` | Bearer |
| Forgot password stub | `POST /api/v1/auth/forgot-password` | None; **not called by this employee app** |
| Active shift | `GET /api/v1/me/shift-sessions/active` | Bearer |
| Start manual shift | `POST /api/v1/me/shift-sessions` | Bearer |
| End shift | `POST /api/v1/me/shift-sessions/{session_id}/end` | Bearer |
| Shift-type choices | `GET /api/v1/me/shift-types` | Bearer |
| Initial/bootstrap sensor batch | `POST /api/v1/me/sensor-data` | Bearer |
| Session sensor batch | `POST /api/v1/me/shift-sessions/{session_id}/sensor-data` | Bearer |
| Latest active-session classification | `GET /api/v1/me/classifications/latest` | Bearer |

Set `Authorization: Bearer <access_token>` on protected calls. Login returns
the user and token; save the token in `flutter_secure_storage`, not ordinary
preferences or logs. There is no refresh-token endpoint. A successful logout
is `204 No Content`; clear local credentials only after the backend confirms
success. Treat an authentication `401` as requiring re-authentication and
clear invalid credentials according to the existing auth-state flow.

The backend may issue tokens for both `HR` and `EMPLOYEE`, but this mobile app
is employee-only. Accept a login or restored session only when `user.role` is
exactly `EMPLOYEE` and `user.is_active` is true; do not persist a disallowed
role's token.

The backend has a generic forgot-password stub, but this employee app must not
call it. The app directs workers to contact Human Resources for password help.

The app defaults to mock mode. Run with
`--dart-define=USE_MOCKS=false` to select the real auth, shift-session,
sensor-ingestion, and latest-classification API repositories; override the backend URL with
`--dart-define=HEALTHNEST_API_BASE_URL=https://.../api/v1`.

## Shift lifecycle

For manual shift start, use the backend-defined race-safe sequence:

1. Fetch the active session and reuse it if present.
2. Otherwise request a manual session without a shift type.
3. On `409 SHIFT_TYPE_SELECTION_REQUIRED`, fetch shift types, let the worker
   choose, and retry with the chosen positive `shift_type_id`.
4. On `409 SESSION_ALREADY_ACTIVE`, fetch the active session again.
5. Persist the returned session ID for later uploads and restore it from the
   backend on app start as appropriate.

The backend uses server time for manual starts. A session may also be created
by successful bootstrap ingestion (`start_method: AUTO`). Ending a shift is an
online operation: do not put it in the offline sensor queue. The API accepts
idempotent end requests and may return `AUTO_CLOSED` if its scheduled end has
passed. Preserve the server's status and timestamps.

## Sensor batch and offline synchronization

Map each sensor packet to the contract's fields; do not add derived
classification fields or client-selected ownership. Current packet rules:

- Each batch has a client-generated UUID `batch_id` and 1–50 packets.
- Each packet has a timezone-aware capture `timestamp` (send UTC), non-empty
  integer `ppg_raw` samples, acceleration values in g, and temperature in
  Celsius. SpO2 may be omitted, null, or zero when unavailable.
- PPG samples are interpreted at 100 Hz starting at the packet timestamp.
  Acceleration fields are one x/y/z triple per packet in the current contract.
- `local_heart_rate` is optional and UI-only; the backend does not use it for
  classification. Do not represent a backend classification as available
  until an implemented read route supplies it.
- The backend accepts at most 50 packets and a 1 MiB request body. The
  timestamp retention and future-time limits are detailed in the contract.

Use bootstrap ingestion only when there is no session ID. Save a non-null
`session_id` returned by `POST /api/v1/me/sensor-data`. Once one exists, use
the session-scoped endpoint for later and queued uploads.

Persist each queued batch's exact payload and `batch_id`. For a network
failure or retryable server failure, retry the unchanged payload with the
same ID; never reuse an ID for changed content. Delete or mark a queued batch
complete only after a successful server response has been processed. On a
successful batch response, accepted and duplicate packets are synchronized;
surface or retain item-level `rejected` results and do not retry unchanged
rejections. If a rejected packet is corrected and resent, create a new batch
ID. For permanent 4xx responses, correct state/input or report the failure
rather than retrying unchanged data. Use bounded backoff for network and
temporary server failures.

The bootstrap route can return `200` with `session_id: null` when all packets
are rejected, or `409 SESSION_REQUIRED` when no unique roster assignment can
start a session. Follow the contract's specific behavior; do not treat these
as a successful session creation.

## Error handling and privacy

Parse API errors using `error.code`, `error.details`, and `error.request_id`.
Do not branch on message text. Keep user-facing copy plain and safe; do not
display raw server internals. Include `X-Request-ID` / `request_id` in
diagnostic reports when available, but never log passwords or bearer tokens.

- `401`: authentication required, invalid, expired, or revoked; return to the
  auth flow.
- `403`: access denied; do not retry automatically.
- `409`: apply the endpoint-specific action in the contract (for example
  shift-type selection, active-session refresh, or expired upload window).
- `422`: inspect validation details; unchanged retry is not useful.
- `429`: respect `Retry-After`.
- Network errors and temporary 5xx/503 responses: bounded retry; sensor writes
  retain their original batch ID and exact request body.

## Latest classification polling

After sensor ingestion, poll
`GET /api/v1/me/classifications/latest` with the bearer token. A `200` JSON
`null` means there is no active session or no completed result yet; clear any
displayed result from a previous session. A result contains only
`window_start`, `window_end`, `label`, `stress_prob`, `hr_mean`,
`is_calibrating`, and nullable `model_version`. The endpoint is scoped to the
authenticated user's active session and does not accept user or session IDs.
The Home provider polls at its existing five-second cadence.

For the FYP mock demo (`USE_MOCKS=true`), a newly created mock shift shows
calibration for 15 seconds, Calm until 45 seconds after shift start, then a
scripted Stressed result. This accelerated sequence is mock-only; API mode
continues to display classifications returned by the backend.

Keep network and JSON errors explicit using the app's existing exception and
state patterns. Do not turn failures into success-shaped empty data or hide
errors with broad catches. Do not log health payloads unnecessarily.

## Not currently backed by an API

The backend contract implements only the latest active-session classification
read; it does not provide classification history, SpO2 history, alerts,
self-report/check-in writes, or dashboard operations. Those remain mock-only.
Do not invent endpoints or wire mock behavior as if it were live backend
behavior. Preserve the existing mock experience behind `USE_MOCKS`; isolate
real HTTP behavior behind the existing repository interfaces.

When a required backend capability is added, verify its route, authentication,
schemas, status/error behavior, and ownership rules first. Update the
app-facing contract and this guide, then implement the matching repository
method/model/state mapping and tests. UI requirements remain requirements;
an absent API is an explicit integration blocker, not permission to fabricate
a response.

## Frontend integration workflow for agents

For each API task, regardless of session:

1. Record the intended task and read the API contract before editing.
2. Inspect current repository interfaces and mock implementations; preserve
   existing UI behavior and keep mocks selectable through `USE_MOCKS`.
3. Implement API calls in the repository/data layer, not widgets. Reuse shared
   client, auth, serialization, and error helpers if present.
4. Add focused tests for the changed request/response mapping and failure
   behavior. Use mocked HTTP responses in tests; never require credentials or
   a live service for unit tests.
5. Run `flutter analyze` and the narrow relevant test target. If a live
   backend is available, smoke-test only with authorized test credentials and
   report the base environment, endpoints, and checks performed without
   exposing credentials or tokens.
6. Update `docs/ai/PROGRESS.md` and append a handoff entry. Distinguish code
   implemented, automated tests passed, live checks passed, and blocked or
   unimplemented API capabilities.

Do not change backend-owned behavior to fit stale app assumptions. If the
backend contract has changed, update the contract references first from
verified evidence and make all dependent app call sites consistent.
