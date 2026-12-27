# Using Underglow from another project

> **Draft: none of this works yet.** It's the design for step 3 of [PLAN.md](../PLAN.md). Remove this note when it's built and tested.

Use the command unless you need many updates a second.

## Command
```sh
underglow light --app my-app --color "#FF8800" --effect breathe --for 30s
underglow keys W A S D --app my-app --color blue --for 10s
underglow progress 60 --app my-app
underglow alert --app my-app --color amber      # needs attention
underglow clear --app my-app
underglow status --json
underglow run -- npm test                       # progress, then green or red
```

## Socket
HTTP over a Unix socket at `~/Library/Application Support/Underglow/api.sock`. There is no network port.

| Request | Does |
| --- | --- |
| `GET /v1/status` | batteries, connection, current mode |
| `PUT /v1/lights/{app}/{session}` | set or renew lights |
| `DELETE /v1/lights/{app}/{session}` | give the lights back |
| `POST /v1/mode` | switch mode |

```sh
curl --unix-socket "$HOME/Library/Application Support/Underglow/api.sock" \
  -X PUT http://localhost/v1/lights/my-app/main \
  -H 'Content-Type: application/json' \
  -d '{"color":"#FF8800","effect":"breathe","seconds":30}'
```
In Node, pass `socketPath` to `http.request`.

## Rules for projects
1. Lights must be optional. If Underglow isn't installed or running, carry on without an error.
2. Never wait on it: send and move on, with a short timeout.
3. Always set how long, and clear when finished.
4. Use `alert` only when Colin has to do something.
5. Don't talk to the keyboard directly; only Underglow does.
