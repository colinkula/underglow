# Using Underglow from another project

Lets a project show things on the keyboard lights. Works while Underglow is running on this Mac.

Use the command unless you need many updates a second.

## Command
```sh
underglow light --app my-app --color "#FF8800" --effect breathe --for 30s
underglow progress 60 --app my-app            # a bar across the keyboard
underglow keys W A S D --color blue --app my-app   # single keys; --rest colors the others
underglow alert --app my-app                  # needs attention: goes first, amber
underglow clear --app my-app                  # give the lights back
underglow run -- npm test                     # blue while it runs, then green or red
underglow status --json                       # batteries, connection, whose lights are on
```

- **Keys:** letters, digits, punctuation, and names such as esc, tab, caps, shift, space, enter, backspace, up, down, left and right. They work once Underglow has learned the keys (Settings › Keyboard); until then the request is refused.
- **Colors:** `#RRGGBB`, or white, red, orange, amber, yellow, green, blue, purple, pink.
- **Effects:** solid, breathe, spectrum, wave, off.
- **Time:** `30s`, `5m`, `1h`. From half a second to an hour. If you leave it out: 30 seconds for `light`, 1 minute for `progress`, 5 minutes for `alert`.
- **`--session name`** keeps two copies of the same app apart.
- **Exit codes:** 0 worked, 64 wrong usage, 65 refused, 69 Underglow isn't running. `run` always returns the command's own code.

If `underglow` isn't found, use `~/.local/bin/underglow`.

## Socket
HTTP over a Unix socket at `~/Library/Application Support/Underglow/api.sock`. There's no network port, and only your Mac user can open it.

| Request | Does |
| --- | --- |
| `GET /v1/status` | the same as `underglow status --json` |
| `PUT /v1/lights/{app}/{session}` | set, change or renew lights |
| `DELETE /v1/lights/{app}/{session}` | give the lights back |

The `PUT` body, all optional: `color`, `effect`, `progress` (0-100, instead of an effect), `keys` (such as `{"w": "red"}`, with `color` for the rest), `alert` (true or false), `seconds`.

```js
// Node: fire and forget
import http from "node:http";
import { homedir } from "node:os";

export function lights(body, app = "my-app", session = "main") {
  const req = http.request({
    socketPath: `${homedir()}/Library/Application Support/Underglow/api.sock`,
    method: "PUT", path: `/v1/lights/${app}/${session}`, timeout: 300,
    headers: { "Content-Length": Buffer.byteLength(JSON.stringify(body)) },
  }, (res) => res.resume());
  req.on("error", () => {});           // Underglow isn't running: carry on
  req.on("timeout", () => req.destroy());
  req.end(JSON.stringify(body));
}
```

Limits: 100 requests a second and 32 active requests, shared by all apps. Aim for 30 a second or fewer.

## Who gets the lights
Alerts first, then the newest request, then the lights chosen in Underglow. Renewing a request keeps its place.

## When something looks wrong
Underglow keeps a log of what happened on this Mac: whose lights came on and when, mode changes, devices sleeping and waking, battery readings (and ones it ignored), refused requests, slow or failed changes, starts and crashes.

```sh
underglow log                          # the last hour
underglow log --around 3:04pm          # 10 minutes either side; also "2026-12-29 15:04"
underglow log --around 3pm --last 30m  # 30 minutes either side
underglow log --last 14d --only mark   # moments marked in Settings › General › Mark This Moment
```

`--only` takes app, keyboard, mouse, lights, api, settings or mark. Files are in `~/Library/Logs/Underglow`, one a day, kept for 14 days, at most about 2 MB each. A light that changes many times a second is one line. Programs can't read the log through the socket.

## Rules for projects
1. Lights must be optional. If Underglow isn't there, carry on without an error.
2. Never wait on it: send and move on, with a short timeout.
3. Say how long, and clear when finished. A crashed app's lights end by themselves.
4. Use `alert` only when a person has to do something.
5. Don't talk to the keyboard directly; only Underglow does.

An app appears in Underglow's settings after its first request, with a switch to turn it off.

## Claude Code
Hooks in `~/.claude/settings.json` run `underglow claude`, which reads the event and shows:

| Light | Means |
| --- | --- |
| Slow blue | working |
| Slow amber | needs you: a permission, a question, a plan to approve, or an error |
| Green for 4 seconds | done |

It uses only the event's name and kind and the session's ID, never your prompts, files or output. To turn it off, use the Claude Code switch in Underglow's settings.
