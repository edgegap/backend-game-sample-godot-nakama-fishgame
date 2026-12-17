# Fish Game on Edgegap + Nakama

This fork runs every online match of Fish Game on its own dedicated server on
[Edgegap](https://edgegap.com). [Nakama](https://heroiclabs.com) keeps doing
accounts, matchmaking and the leaderboard, and starts the servers through the
[Edgegap Fleet Manager for Nakama](https://github.com/edgegap/nakama-edgegap).

Upstream ran each match on one player's machine (the "host"), relayed through
Nakama. Here no player hosts: a headless Godot server near the players runs the
match and decides hits, deaths, rounds and the winner.

## Licence

**The code is Apache 2.0 (with some MIT addons), but most of the art, music
and sound are [CC BY-NC 4.0](https://creativecommons.org/licenses/by-nc/4.0/):
non-commercial use only.** Everything in `assets/` is © 2021 Heroic Labs under
CC BY-NC 4.0 ([assets/LICENSE.txt](assets/LICENSE.txt)), except the Monogram
font (`assets/fonts/`) and the Kenney tiles (`assets/kenney-platform-deluxe/`),
which are CC0. Use this sample to learn and to try Edgegap and Nakama; **if you
ship a game based on it, replace the CC BY-NC assets first.** Details in the
[README](README.md#licence).

```
Player ──email sign-in──▶ Nakama ◀──────────── events, results ───────────┐
Player ──matchmaker ticket──▶ Nakama ──Fleet Manager──▶ Edgegap deployment │
                                         (near the matched players)        │
Game server boots, listens on UDP 7777 ──READY──────────────────────────────┘
Nakama ──notification: server IP + port──▶ each player
Player ──ENet──▶ game server: checks the player's Nakama session, then plays
Match won ──▶ server records the win in Nakama ──STOP──▶ deployment ends
```

## What's where

| Path | What it does |
|---|---|
| `autoload/OnlineMatch.gd` | Client: matchmaker ticket, server address notification, ENet connection. Server: lets matched players in. |
| `autoload/EdgegapServer.gd` | Dedicated server mode: listens, reports READY / connections / STOP to Nakama, stops itself. |
| `Main.gd`, `Game.gd`, `actors/Player.gd`, `components/Hitbox.gd` | Game flow. Online, the server (peer 1) owns rounds, pickups, hits and deaths. |
| `nakama/` | Nakama 3.42 + a Go module: Fleet Manager, matchmaker hook, authoritative `fish_game_wins` leaderboard. |
| `scripts/edgegap-setup.sh`, `.ps1` | Builds and pushes the server image and creates the Edgegap app version through the API. |
| `server/Dockerfile` | Exports the "Linux Server" preset to a `.pck` and runs it with headless Godot. |
| `tests/` | Local smoke test, and the network test client used locally and on Edgegap. |

## Requirements

- Godot 4.7 (4.3 or later should work).
- Docker.
- An Edgegap account and API token.
- A public HTTPS address for Nakama. Edgegap servers call Nakama back, so
  `localhost` won't work; for testing, a tunnel is enough (step 2).

## 1. Put the game server on Edgegap

Set up with the API: one script builds `server/Dockerfile`, pushes the image
with short-lived registry credentials (deleted when it finishes), and creates
the application `fishgame-godot` and a version named with the UTC time
(`YYYYMMDD-HHMM`). Export your token (with its `token ` prefix) first:

```bash
export EDGEGAP_API_TOKEN="token <your-token>"
./scripts/edgegap-setup.sh
```

On Windows PowerShell:

```powershell
$env:EDGEGAP_API_TOKEN = "token <your-token>"
.\scripts\edgegap-setup.ps1
```

It prints `EDGEGAP_APPLICATION`, `INITIAL_EDGEGAP_VERSION` and
`EDGEGAP_PORT_NAME` for step 2. It is safe to run again: the registry and the
application are reused, and each run adds a new version. `EDGEGAP_APP` renames
the application, `IMAGE` pushes an image you built yourself.

The version it creates: 0.5 vCPU, 512 MB, one port (name `gameport`, 7777,
UDP) and a 30 minute max duration (the server also stops itself).

<details>
<summary>The same steps with curl</summary>

```bash
API=https://api.edgegap.com
H="Authorization: $EDGEGAP_API_TOKEN"

# Registry (idempotent) -> registry_host and project
curl -sX POST $API/v3/container-registry -H "$H"

# Short-lived credentials -> id, username, secret
curl -sX POST $API/v3/container-registry/short-lived-credentials -H "$H" \
  -H "Content-Type: application/json" -d '{"label":"fishgame-setup"}'
```

```bash
echo "<secret>" | docker login registry.edgegap.com --username "<username>" --password-stdin
docker build --platform linux/amd64 -f server/Dockerfile -t registry.edgegap.com/<project>/fishgame-godot:<version> .
docker push registry.edgegap.com/<project>/fishgame-godot:<version>
curl -sX DELETE $API/v3/container-registry/short-lived-credentials/<id> -H "$H"
```

```bash
curl -sX POST $API/v1/app -H "$H" -H "Content-Type: application/json" \
  -d '{"name":"fishgame-godot","is_active":true,"image":"<base64 icon>"}'

curl -sX POST $API/v1/app/fishgame-godot/version -H "$H" -H "Content-Type: application/json" -d '{
  "name":"<version>","is_active":true,"docker_repository":"registry.edgegap.com",
  "registry_profile":"Edgegap","docker_image":"<project>/fishgame-godot","docker_tag":"<version>",
  "req_cpu":512,"req_memory":512,"req_video":0,"max_duration":30,
  "ports":[{"port":7777,"protocol":"UDP","to_check":false,"tls_upgrade":false,"name":"gameport"}]}'
```

</details>

You can also do this in the Edgegap dashboard (Container Registry, then Applications).

The server needs no environment variables of its own: the Fleet Manager passes
it Nakama's callback URLs on every deployment.

## 2. Run Nakama

```bash
cp nakama/.env.example nakama/.env
```

Fill in `nakama/.env`:

- `EDGEGAP_API_TOKEN`: your Edgegap API token (dashboard > User Settings > Tokens), with its `token ` prefix. It is
  org-wide, so it stays in this file and in Nakama only.
- `EDGEGAP_APPLICATION`, `INITIAL_EDGEGAP_VERSION`, `EDGEGAP_PORT_NAME`: the
  application, version and port name from step 1.
- `NAKAMA_ACCESS_URL`: Nakama's public HTTPS address.
- `NAKAMA_HTTP_KEY`: a long random string.

For a test on your own machine, a Cloudflare quick tunnel gives Nakama a public
address. Put the `https://….trycloudflare.com` URL it prints in
`NAKAMA_ACCESS_URL`:

```bash
docker run -d --name fishgame-tunnel cloudflare/cloudflared:latest tunnel --no-autoupdate --url http://host.docker.internal:7350
```

Then start Nakama and Postgres:

```bash
docker compose -p fishgame -f nakama/docker-compose.yml up -d --build
```

## 3. Play

Point the game at Nakama, either by editing the defaults at the top of
`autoload/Online.gd` or on the command line:

```bash
godot --path . -- --nakama-host=your-tunnel.trycloudflare.com --nakama-port=443 --nakama-scheme=https
```

Players should reach Nakama through its public address too: Nakama stores the
IP each player signs in from, and Edgegap uses those IPs to put the server near
them.

Start two copies of the game, pick **Online**, create an account in each, and
press **Match** in both. After "Match found! Starting a game server...",
both land on the ready screen of the same Edgegap server. The first fish to win
5 rounds wins the match, and gets +1 on the leaderboard.

### Without Nakama or Edgegap

For netcode work, run a server and connect clients straight to it:

```bash
godot --headless --path .
```

```bash
godot --path . -- --connect=127.0.0.1:7777
```

With no Nakama configured (no Nakama URL and no matched players), the server lets anyone in, locally or on a direct Edgegap deployment, and stops when the match
ends.

## Tests

| Test | Command |
|---|---|
| Local play: the map loads, fish land, pick up, swing and throw without errors | `godot --path . --script res://tests/smoke_test.gd` |
| Network, local server | `godot --headless --path . -- --test-auto-hit`, then twice: `godot --headless --path . --script res://tests/net_test_client.gd -- --client --connect=127.0.0.1:7777` |
| End to end on Edgegap | Set `FISHGAME_TEST_AUTO_HIT=true` in `nakama/.env`, then twice: `godot --headless --path . --script res://tests/net_test_client.gd -- --client --timeout=300 --email=<unique>@example.com --nakama-host=<tunnel host> --nakama-port=443 --nakama-scheme=https` |

`--test-auto-hit` (or `FISHGAME_TEST_AUTO_HIT`, which Nakama passes to the
server in the instance metadata) makes the server hit one fish per round, so
matches finish without anyone playing. Leave it off for real games.

## How the server behaves

- It starts in server mode when Godot runs headless (or with `-- --server`).
- Once listening, it sends `READY` with its own IP and external port. Nakama
  then tells the matched players where to connect.
- It only accepts players whose Nakama session is valid, as checked with
  Nakama's `/v2/account`, and who were matched to this server.
- It reports the connected user IDs to Nakama every 5 seconds when they change.
- It sends `STOP`, which makes Nakama stop the deployment:
  - when the match is won (after recording the win),
  - when fewer than 2 players are left mid-match,
  - when everyone leaves,
  - when nobody joins within 60 seconds,
  - after 20 minutes.

## Playing alone

**Playing alone:** a single player who presses **Match** waits on "Looking for
match..." and no server is started. The game asks Nakama's matchmaker for 2 to
4 players (`min_count` is at least 2, `max_count` 4, in
`autoload/OnlineMatch.gd`, and the Match screen's player count goes from 2 to 4),
and Nakama only calls the hook that creates the Edgegap deployment
(`nakama/main.go`) once it has enough players. The ticket doesn't expire on its
own: it waits until another player queues, or until the player presses Back or
closes the game, which removes it. "Local" play (two players on one machine)
needs no server.

## Who can join a server

The server checks each connecting player's Nakama session token with Nakama's
`/v2/account`, then only lets in the user IDs the matchmaker put in this match
(`user_ids`, which `nakama/main.go` passes in `NAKAMA_INSTANCE_METADATA`).
Anyone else gets "This game server is reserved for other players."

**Known limitation:** unlike a plain ticket-less server, a stranger who
learns the server address can't join: they would also need the session token
of a Nakama user matched to this server. Two gaps remain. If the metadata has
no `user_ids` (a server you start yourself with a Nakama URL), the matched-user
check is skipped and any valid Nakama user can join. And the session token is
sent to the game server over plain ENet, which is not encrypted, so someone on
the network path could capture it. Deployments stop themselves when no one
joins or everyone leaves, which limits cost. Before production, keep the
`user_ids` check mandatory, and send a short-lived token issued for this match
instead of the Nakama session token, or encrypt the connection (ENet supports
DTLS).

## What's server-authoritative, and what isn't

The server decides who gets hit, who dies, pickups, spawns, rounds, the winner
and leaderboard wins. Players can't post wins themselves: the leaderboard is
authoritative, and `report_match_result` refuses player sessions.

Each player still owns their fish's movement and sends its position, like
upstream. A modified client could move faster or teleport. Moving movement to
the server, with client prediction, is the next step for a competitive game.

## Known limits

- ENet is UDP, which browsers can't use, so the HTML5 export can't play online.
  A web build would need Godot's WebSocket peer and a WS port with TLS Upgrade.
- Private matches by ID were removed: every match comes from the matchmaker.
  The Fleet Manager's `instance_create` / `instance_join` RPCs could bring them
  back.
- Most art, music and sound are CC BY-NC 4.0, non-commercial only (see
  [Licence](#licence)). Replace them before shipping a game.
