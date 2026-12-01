# Security

How the profiler decides who gets in, and what it masks before it stores a profile.

## Summary

- Disabled by default in production
- Only requests from this machine get in by default (`authorization_mode: :allow_local`), on every page and endpoint; see [Access control](#access-control)
- API mutations require the `X-Profiler-Request` header or a CSRF token
- The test runner only runs discovered test files; see [Test runner](testing.md#test-runner)
- The MCP HTTP endpoint is routed only when enabled, and goes through the same checks
- The cluster is off by default; when on, nodes authenticate with a shared secret and the master only reaches allowed slave URLs
- No CORS and no framing by other sites by default
- Sensitive data masked before it is stored, using your `config.filter_parameters`; see [Sensitive data](#sensitive-data)
- Env overrides saved from the UI or MCP are never applied in production, nor while the profiler
  is disabled (`apply_env_overrides_when_disabled`)
- Profile tokens are checked by every storage backend: a malformed one is not found and never
  becomes a path; see [Files under `tmp_path`](storage.md#files-under-tmp_path)
- The profiler's directories are created `0700` and its files `0600` (`restrict_storage_permissions`)
- EXPLAIN runs read-only statements only, in a transaction always rolled back, and only in the
  development and test environments unless `allow_explain_outside_development` is set (see
  [Explaining a query](usage.md#explaining-a-query))
- An unexpected error is answered with a generic message (`Explain failed`, `Proxy error`); its
  own message, which can hold SQL, a path or an internal address, goes to the log only


## Access control

The profiler shows everything your application does: parameters, SQL, headers, logs, `ENV`, and
it can change `ENV` and run your tests. Every page and endpoint under `/_profiler` (UI, API,
toolbar update checks, test runner, toolbar) goes through the same check, and answers `403` when it
fails. The gem's static JS and CSS are the only exception: they hold no application data. The
same check decides which requests the profiler captures.

### Authorization modes

| `authorization_mode` | Who gets in |
|---|---|
| `:allow_local` (default) | Requests made from this machine only |
| `:allow_authorized` | Requests for which your `authorize_with` block returns true (nobody without a block) |
| `:allow_all` | **Everybody who can reach the application. No protection at all.** |

`:allow_local` accepts a request when all of these hold:

- `REMOTE_ADDR` is a loopback address (`127.0.0.0/8` or `::1`). `X-Forwarded-For` and the like are
  never used to let a request in, since anyone can send them.
- If a forwarding header is present (`X-Forwarded-For`, `X-Real-IP`, `Forwarded`), every address
  in it is a loopback address too. This refuses a remote client relayed by a reverse proxy running
  on the same machine, where `REMOTE_ADDR` is always `127.0.0.1`.
- The `Host` header (and `X-Forwarded-Host` or the `host=` parameter of `Forwarded`, when present) is `localhost`, a `*.localhost` name, a
  loopback IP, or a host your application lists in `config.hosts`. This defeats DNS rebinding, where
  a page from another site reaches `127.0.0.1` under its own domain name. Rails already refuses
  such hosts in development through `config.hosts`; the profiler checks them itself because
  `config.hosts` is empty in the other environments and often cleared in Docker setups.

In the test environment, `:allow_local` also accepts `www.example.com`, `example.com` and
`example.org`, the default hosts of rack-test and of Rails integration tests, so that your
application's request specs are still captured. These names are reserved (RFC 2606): nobody can
point them at a server of their own. Any other `Host` is still checked, as are `REMOTE_ADDR` and the
forwarding headers, since a server started in the test environment (system tests, Cypress,
`rails s -e test`) can be reached by a browser.

`:allow_local` trusts the machine, not the person: anything that reaches Rails from the machine
itself is local. That includes a relay that adds no forwarding header (`ssh -R`, `socat`,
`kubectl port-forward`), and a request the application itself makes to `localhost` on behalf of a
user (server-side request forgery). Use `:allow_authorized` when such paths exist.

When `:allow_local` refuses a request, or does not profile it, the profiler logs the cause once
per process in `Rails.logger`.

**Docker, a VM, or a remote proxy.** The browser's request then reaches Rails from the bridge or
proxy address (for example `172.17.0.1`), which is not local: the profiler refuses it and stops
capturing. Admit your own network explicitly:

```ruby
require "ipaddr"

Profiler.configure do |config|
  config.authorization_mode = :allow_authorized
  docker = IPAddr.new("172.16.0.0/12")  # narrow it to your own network
  config.authorize_with do |request|
    docker.include?(request.get_header("REMOTE_ADDR"))
  end
end
```

Read `REMOTE_ADDR` there, not `request.remote_ip`, which trusts `X-Forwarded-For`. You can also go
back to `config.authorization_mode = :allow_all`, the default before 0.30.6, which lets anybody who
can reach the application read and change everything the profiler exposes.

`:allow_authorized` still checks the Host header before running `authorize_with`, the same DNS
rebinding defense as `:allow_local`: a page rebound to your Docker or VM address under an
attacker's domain name must not pass `docker.include?(REMOTE_ADDR)` just because the address is
right. If your browser reaches the application under a name that is neither local nor in
`config.hosts` (an internal domain, a Docker network alias), list it in
`config.mcp_allowed_hosts` too, or this check refuses every request before `authorize_with` ever
runs, with the cause logged once per process.

A cluster master and its slaves do not need this: they authenticate each other with
`cluster_secret` (see [Cluster](cluster.md)).

### Forgery protection

Requests that change something (`POST`, `PATCH`, `PUT`, `DELETE`, including a form `POST` turned
into another verb by `_method`) must carry an `X-Profiler-Request` header, or Rails' CSRF token.
The dashboard, the toolbar and the cluster send the header. A page on another site cannot add it
without a CORS preflight, which the profiler does not grant. Your own scripts that call the API
should send `X-Profiler-Request: 1`. To accept mutations without it, as before 0.30.6, set
`config.api_forgery_protection = false`.

#### Origin check on writes

On top of the header, a write that carries an `Origin` header is refused with a 403 (JSON for the
API, `Cross-origin request refused: Origin <origin> is not allowed`) unless that `Origin` is one of:

- the profiler's own origin: same host and port as the `Host` header, the scheme is ignored so
  that a proxy ending TLS does not matter;
- a browser extension origin: the `chrome-extension:` and `moz-extension:` schemes, as in the
  default `frame_ancestors`. The scheme is compared exactly, lowercase, against a bare origin
  (`chrome-extension://<id>`): `https://chrome-extension.evil.example` or an origin with a path or
  userinfo is refused;
- an origin listed by name in `config.cors_allowed_origins`.

`"*"` does not authorize a write through this check, and `Origin: null` is always refused. A
request without an `Origin` (curl, scripts, server to server calls, the MCP proxy) is not
concerned, and neither are cluster calls carrying a valid `cluster_secret`. A `GET` is not
checked. The check stays on with `config.api_forgery_protection = false`, as for the MCP endpoint.
So a page on another site cannot change `ENV` through `PUT /_profiler/api/env_vars` even when
`cors_allowed_origins = ["*"]` is set.

Only scheme, host and port of the `Origin` count: one that carries a path, a query, a fragment or
user information (`user:pass@`) is refused, whatever its host. Behind a proxy that rewrites `Host`,
the profiler's own origin no longer matches the `Origin` the browser sends: add the public origin
(`https://profiler.example.com`) to `cors_allowed_origins`. This check does not protect against DNS
rebinding: the rebound page is same-origin with the profiler for the browser, so its `Origin` and
its `Host` agree. `authorization_mode` is what covers that case.

The two extension schemes are accepted by default because the DevTools panel of the extension
writes from its own pages (the replay and the "clear profiles" calls), with an `Origin` such as
`chrome-extension://<id>` or `moz-extension://<id>`. The trade-off is deliberate: any extension
installed in the browser can then write to the profiler. What still protects the write is the
`X-Profiler-Request` header (which a web page cannot add without a CORS grant) and
`authorize_request` (`authorization_mode`). The MCP endpoint does not make this exception: its
origin check only accepts the profiler's own origin or a listed one.

### CORS

CORS is off by default: no `Access-Control-Allow-Origin` header, so a page on another origin cannot
read profiler responses. The Chrome extension does not need it. To let a known origin call the API,
enable it and name that origin:

```ruby
config.extension_cors_enabled = true
config.cors_allowed_origins = ["https://myapp.dev"]
```

Without `extension_cors_enabled = true`, `cors_allowed_origins` adds no CORS header. The MCP HTTP
endpoint reads the list on its own, whatever `extension_cors_enabled` says: a browser `Origin`
listed there passes its origin check (see [MCP](mcp.md#http-transport-alternative)). A granted
preflight allows `GET` and `POST` with the `X-Profiler-Request` header.

`"*"` (the default before 0.30.6, with `extension_cors_enabled = true`) is still accepted, and it
**reopens the profiler to every website you visit, as before 0.30.6**: any page open in your browser
can then read the profiler's data and, since a preflight is granted, change it (start test runs,
and, where Rails' `_method` override turns a form `POST` into another verb, delete profiles or
write `ENV`). Under `:allow_local` the check rests on the address and the `Host`, not on
a cookie, so it does not stop such a page. `"*"` is never sent in answer to a request carrying a
cookie or an `Authorization` header, which only helps when `authorize_with` relies on them.

### Framing

Profiler pages may only be framed by the profiler itself and by the browser extension's DevTools
panel (`Content-Security-Policy: frame-ancestors 'self' chrome-extension: moz-extension: devtools:`,
plus `X-Frame-Options: SAMEORIGIN` for older browsers). Chrome checks every ancestor of a frame: the
panel's page is a `chrome-extension:` page, itself shown inside the `devtools:` front end, so both
are needed. On Firefox the panel's page is a `moz-extension:` page. `chrome-extension:` and
`moz-extension:` let **any** installed extension frame the profiler; to admit only the profiler's
own Chrome extension, name it: `config.frame_ancestors = ["'self'", "chrome-extension://<extension id>",
"devtools:"]`. Firefox gives an extension a different random id in each profile (`moz-extension://<uuid>`), so
a fixed id cannot be named there: the scheme is the practical choice, and the profiler cannot be
restricted to its own extension on Firefox. To change the list, set `config.frame_ancestors`; the value before 0.30.6 was
`["'self'", "http:", "https:"]`, which lets any website frame the profiler.


## Environment editor

Two settings limit what the profiler may change in `ENV`. They are read at each request, and they
apply to the dashboard API (`PATCH /_profiler/api/env_vars`, `DELETE .../reset` and
`.../reset_all`) and to the MCP tools `set_env_var`, `delete_env_var`, `reset_env_var` and
`reset_all_env_vars` run inside the application, before the overrides file or `ENV` is touched. A
tool run against a slave is checked here first, then by the slave with its own configuration.

| `config.env_editor` | What it does |
|---------------------|--------------|
| `:write` (default) | Writes are accepted, as before the setting existed |
| `:read` | Every write is refused: 403 `{ "error": "...", "editor": "read" }` from the API, an error response from the MCP tools. `GET /_profiler/api/env_vars` and `list_env_vars` still answer, with the values masked as usual |
| `:off` | Every write is refused (`editor` is `"off"`) and no `ENV` value is shown: `GET /_profiler/api/env_vars` answers 403 `{ "error": "...", "editor": "off" }`, `list_env_vars` returns an error response (never a value, on this process or through a slave), the Env collector keeps no variable for a job, a console expression or a test, and the Env tab of a displayed profile is empty with `editor: "off"` |

In `:off`, these are the places the profiler reads `ENV` values from, and what each does:
`GET /_profiler/api/env_vars` (refused), the MCP tool `list_env_vars` (refused before a slave is
asked), `Profiler::Collectors::EnvCollector` (no variable stored for a job, a console expression or
a test; its toolbar summary gives no count), and every place a recorded profile is displayed, through
`Profiler::ProcessSnapshot.hide_env` and `hydrate`: the profile page, `GET /_profiler/api/profiles/:id`,
`jobs/:id`, `console/:id` and `tests/:id`, the toolbar data, the profile lists, and the MCP tool
`get_profile`, whose `env` section gives a note instead of the variables. The dashboard Env tab and the
toolbar panel read their data from those, so they show a "disabled" state. The write tools never
return a value.

A profile recorded earlier, in `:write` or `:read`, is filtered at display time only: its values are
not shown while the mode is `:off`, they stay in the storage, and they show again if the mode changes.
`clear_profiles` (MCP tool, or `DELETE /_profiler/api/profiles/clear`, `.../jobs/clear`,
`.../console/clear` and `.../tests/clear`) purges them. The masking added to the defaults (`apikey`,
`database_url`) applies to what is captured and displayed from now on: a value already stored in a
profile is not masked again.
The setting is read at each request, and a value the code cannot read (an instance variable
set around the setter) is treated as `:off`, never as `:write`.

Any other value raises an `ArgumentError` that lists the three. A String (`"read"`) is accepted.

`config.env_write_allowlist` is `nil` by default: any variable is writable, subject to the key
policy. Set it to `:all`, or to an Array of Strings, Symbols and Regexps, with the syntax of
`config.env_allowlist` (anything else raises an `ArgumentError` when it is set), and a
write, a deletion or a reset of any other variable is refused with a 403 whose `error` names the
variable and `config.env_write_allowlist`. It never restricts reading. The checks run in this
order: the mode, the list, then the key policy (a listed `DATABASE_URL` is still refused, 422).
Names are compared as written, so `FEATURE_X` and `feature_x` are two variables (the masking
filter is the one thing that ignores case). A Regexp is not anchored: `/KEY/` matches every name
that contains `KEY`; write `/\AFEATURE_[A-Z_]+\z/` to match a whole name.

`reset_all` with a list resets only the overrides of listed variables and leaves the others in
place: the API answers `{ "reset": true, "skipped": ["NAME"] }` and the MCP tool names them. It is
not refused as a whole, so the edits the list allowed can still be undone, and it never resets a
variable the list forbids writing.

`GET /_profiler/api/env_vars` adds `editor` (the mode) and `writable` (those of the returned
variables that a write would be accepted for: empty unless the mode is `:write`, the listed names
only, and without the protected ones). `variables` keeps its shape. These two fields are exposed
for the toolbar and the dashboard; the Env tab and panel only use `editor` for now, to show the
disabled state.

These checks work together with the others: `config.mcp_read_only` removes the write tools from
the MCP server whatever `env_editor` says, `authorization_mode` and the `Origin` check still decide
who reaches the API at all. A masked value is still refused as a new value, and writing a new value
into a masked variable is still allowed.

Overrides already persisted in `env_overrides.json` are not touched by `env_editor`: at boot, before
each job and before each console evaluation they are applied under the rules of
[Environment variable overrides](usage.md#environment-variable-overrides), in `:read` and `:off`
too. `:read` and `:off` stop new writes, not the replay of the ones already saved.

## Replaying a request

`config.replay_enabled` is `false` by default: a replay sends a real request, side effects included
(see "Replaying a request" in the README). What is guaranteed once it is on:

- The destination is the host of the captured `Host` header, on the port of the application server
  (`config.replay_port` or the Puma socket), never a port or a URL a caller or a header names.
- That host must be a loopback name (`localhost`, `127.0.0.1`, `::1`) or be listed **literally**
  in `config.hosts`. Wildcards, IP ranges, regular expressions and procs of `config.hosts` do not
  qualify, so the permissive development default (`0.0.0.0/0`, `::/0`) does not let a forged
  `Host: 169.254.169.254` through. Not guaranteed: a literal name is resolved by DNS when the request
  is sent, and an IP you write yourself in `config.hosts` is trusted.
- The MCP `replay_request` tool is a **write** tool: it is neither listed nor callable when
  `config.mcp_read_only` or `PROFILER_MCP_READ_ONLY` is set.
- It runs synchronously and needs a multi-threaded server (at least 2 Puma threads).

## Sensitive data

The profiler masks sensitive values with `[FILTERED]` **before** a profile is stored, with one
filter built by `ActiveSupport::ParameterFilter` from your application's
`Rails.application.config.filter_parameters` plus the profiler's own `config.filter_parameters`.
Rails semantics apply: a symbol or string matches any key that contains it, case-insensitively, at
any nesting depth (`password` masks `user[password]` and `PASSWORD`); a regexp is used as is; a
proc rewrites the value, in bodies and params as in named values (SQL binds, headers, `ENV`,
mailer arguments). Procs see string values only, once each, and a proc of arity 3 receives the original params as in
Rails (for a named value, the single name and value); any other object (an Active Record
model, say) is neither copied nor passed to them, and is stored through its `inspect`. When the filter raises (a proc that expects a string and gets a number, say),
the profiler masks the value rather than let the error reach your application, and logs the error
class once, without the value.

The profiler's own list defaults to
`[:passw, :secret, :token, :_key, :crypt, :salt, :certificate, :otp, :ssn, :cvv, :cvc]` (the
Rails 7.1 template without `:email`), so an application with an empty or short
`filter_parameters` is still covered, and the gem is covered outside Rails. To lighten it, assign
a shorter list (`config.filter_parameters = %i[passw secret]`), or `[]` to rely on your
application's list alone; an entry of your application's `config.filter_parameters` always
applies, the profiler cannot take it out.

What is masked:

| Data | Rule |
|---|---|
| Request params | values of filtered keys, nested included |
| Route params | values of filtered keys (the path itself is kept: `/confirm/abc` still shows `abc`) |
| Request and response bodies, incoming and outbound | JSON (`application/json`, `text/json`, `*+json`), NDJSON (`*/x-ndjson`, line by line) and `application/x-www-form-urlencoded`: values of filtered keys; a JSON body that cannot be parsed and in whose text a filter matches (`{password: "x"}`), and any `multipart/*` body: masked entirely; binary bodies and other text types (HTML, XML, plain text...) are kept as they are, the filter cannot read them |
| Headers, incoming, response and outbound (Net::HTTP, so Faraday, RestClient, HTTParty...) | `Authorization`, `Proxy-Authorization`, `Cookie`, `Set-Cookie`, and any header whose name matches the filter (`X-Api-Key` matches `_key`); the query string of `Referer`, `Location` and `Content-Location` goes through the filter (`reset_password_token=[FILTERED]`) |
| Outbound URLs | values of filtered query string parameters |
| `ENV` (Env tab, `/_profiler/api/env_vars`, MCP `list_env_vars` and `get_profile` env section) | values of variables outside `config.env_allowlist`, and of any variable whose name matches the filter; names stay listed |
| SQL binds | values bound to a column whose name matches the filter, as Active Record does in its logs; EXPLAIN is then refused for that query, since it cannot be rebuilt |
| Job arguments (Active Job, Sidekiq) | values of filtered keys inside hash arguments |
| Mailer arguments (`assigns`) | arguments whose parameter name matches the filter, and values of filtered keys inside hash arguments |

The cluster's `cluster_secret` is also masked **by value**, under whatever name it appears, and
even with `config.redact_sensitive_data = false`: a value equal to it becomes `[FILTERED]`, and the
secret inside a longer string is replaced by `[FILTERED]`. This covers what the table above lists
(params, bodies, headers, URLs, `ENV`, SQL binds, job and mailer arguments), the data of every
collector, free text included (log lines, exception messages, `dump()` values, SQL text, console
expressions and results), and the output of the test runner. Text the profiler shortens (flame
graph names, I18n values, console expressions and results, mail bodies and assigns, job
arguments) is masked before it is cut, so no prefix of the secret is left; the output of the test
runner, read in pieces, is masked on the text joined across pieces, and an end of a piece that
could be the start of the secret waits for the next piece, or for the process to finish printing
(after a kill too), before it is shown. Binary bodies stored in base64 (`application/octet-stream`,
images, PDF, zip, audio, video) are masked on their raw bytes before they are encoded. The exceptions of the next paragraph
do not apply to it. Only a secret the cluster accepts (32 characters or more) is masked: a shorter
one is ignored by the cluster anyway, and masking a value such as `true` or `/` everywhere would
hide the data being profiled. What it does not cover: a `dump()` value that is neither a string, a
hash nor an array (it is stored as the object gives it), a compressed or encoded format in which
the secret does not appear as it is (zip, PNG, gzip, a PDF stream, base64 inside a body...), and
anything the profiler does not store, such as your log files.

Not filtered, because the profiler cannot tell what they contain: log lines (Rails already filters
its `Parameters:` line and request paths), console expressions and their results, `dump()`
values, exception messages, SQL literals written into the query text, and positional job
arguments that are plain strings. On MySQL, where Active Record does not use prepared statements by
default (`prepared_statements: false`), bound values are written into the SQL text and are
therefore not masked. Any other object (an Active Record model passed to a job or a mailer, say)
is stored through its `inspect`: Active Record masks attributes there with its
`filter_attributes`, which follow your application's `config.filter_parameters` only, not the
profiler's own list.

The `ENV` views follow the same filter as everything else the profiler captures
(`config.filter_parameters`, whose defaults are `Profiler::Configuration::DEFAULT_FILTER_PARAMETERS`):
a name is masked when it contains one of the entries, in any case, and it is masked even when
`config.env_allowlist` names it or is `:all`. This holds while `config.redact_sensitive_data` is on;
with it off, nothing is masked beyond `config.env_allowlist`. There is no second list for `ENV`.
The defaults include `apikey` and `database_url`, which are also applied to request parameters,
headers and bodies. What this does with common names:

| Masked | Why |
|--------|-----|
| `APIKEY`, `API_KEY` | `apikey`, `_key` |
| `SECRET`, `SECRET_KEY_BASE` | `secret` |
| `GITHUB_TOKEN`, `TOKENIZER_MODE` | `token` (`TOKENIZER_MODE` is a false positive that was already there) |
| `DB_PASSWORD`, `DB_PASSWD` | `passw` |
| `DATABASE_URL`, `REPLICA_DATABASE_URL`, `DATABASE_URL_REPLICA` | `database_url` |

| Not masked | Why |
|------------|-----|
| `KEY`, `STRIPEKEY` | a `key` entry would also mask `KEYBOARD_LAYOUT`, `MONKEY_PATCH` and the `keyword` parameter, and a Regexp anchored on the whole name would make every body be parsed for the filter. Add `:stripekey` (or the name you need) to `config.filter_parameters` |
| `KEYBOARD_LAYOUT`, `MONKEY_PATCH` | no entry matches them |

A name outside `config.env_allowlist` is masked whatever its name: the default list is closed.

A masked `ENV` value exported from the Env tab is exported as `[FILTERED]`. The import skips such
lines, and the server refuses `[FILTERED]` as a value (422 from `/_profiler/api/env_vars`, an
error from the `set_env_var` MCP tool), so a round trip cannot overwrite the real value.

`config.env_allowlist` defaults to `Profiler::Configuration::DEFAULT_ENV_ALLOWLIST` (`RAILS_ENV`,
`RACK_ENV`, `PORT`, `LANG`, `TZ`, `PATH`, `RUBY_VERSION`, `BUNDLE_GEMFILE`...); it accepts
strings and regexps.

To restore the previous behaviour, all or part of it:

```ruby
Profiler.configure do |config|
  config.redact_sensitive_data = false # no masking at all (params lose only password,
                                       # password_confirmation, token and secret, as before)
  config.env_allowlist = :all          # capture every ENV value
  config.filter_parameters = []        # rely on Rails' config.filter_parameters alone
end
```

With `env_allowlist = :all` and `redact_sensitive_data` left on, variables whose name matches the
filter (`SECRET_KEY_BASE`, `DATABASE_PASSWORD`...) are still masked.

