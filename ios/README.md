# Resonanse

Simple Flutter client + Node.js server for synchronous room playback and chat.

## Stack

- Flutter client (`web_socket_channel`, `just_audio`, `http`)
- Node.js server (`express`, `ws`, `cors`)
- No auth, no database, no profiles

## Project Structure

- `lib/` - Flutter application
- `server/` - Node.js server
- `pubspec.yaml` - Flutter dependencies

## Run Server

```bash
cd server
npm install
node index.js
```

Server starts:

- HTTP API: `http://localhost:3000`
- WebSocket: `ws://localhost:8080`

## Run Flutter App

```bash
flutter pub get
flutter run
```

## API

- `GET /rooms` - list active room IDs
- `POST /rooms` - create room and return `roomId`

## WebSocket Protocol

Client -> Server:

- `{type: "join", roomId, userId}`
- `{type: "play"}`
- `{type: "pause"}`
- `{type: "chat", text, userId}`
- `{type: "sync"}`
- `{type: "pong"}`

Server -> Client:

- `{type: "play"}`
- `{type: "pause"}`
- `{type: "chat", text, userId, timestamp}`
- `{type: "sync", state}`
- `{type: "roomState", users}`
- `{type: "ping"}`

Heartbeat:

- Server sends `ping` every 30 seconds
- Client responds with `pong`
- Server disconnects inactive clients after 60+ seconds
