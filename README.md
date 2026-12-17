# Aura for iPhone

Aura's own screens and engine in an iPhone app, with Apple Music as the player.

- `App/`: the native part. `Brain.swift` runs the engine (`brain.js`) with storage, network and timers; `Player.swift` drives Apple Music;
  `main.swift` shows the screens (`web/`).
- `brain/`: how the engine fits the phone. `build.mjs` packs `brain.js` and `web/` from Aura's source.
- `harness.mjs`: runs the packed app on a computer with a pretend Apple Music.

GitHub Actions builds an unsigned `.ipa` and tries it in a simulator. No personal data is in this repository: the build that goes on the
phone gets it added on the computer.
