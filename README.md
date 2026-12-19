# Jarvis

A voice assistant for Meta AI glasses (Meta Fury, Ray-Ban Meta, Oakley Meta) and iPhone.

Say **"Hey Jarvis"** and talk.

- **Gemini Live** (default). Natural voice and very fast replies, and you can talk over it. It can look through the glasses camera while you talk. It needs a free key from Google AI Studio.
- **ChatGPT**. Sign in with your ChatGPT Plus or Pro plan, no API key needed. A natural on-device voice (Kokoro) reads the answers aloud, sentence by sentence as they arrive.
- **Memory**. Say "Jarvis, remember that my car is on level 3", then later ask "Where did I park?" Say "What do you remember?" to hear the list, or "Forget that" to remove the last one.
- **Glasses**. Jarvis uses the glasses' mic, speakers and camera. You can say "What am I looking at?"

## Install

See [JARVIS_SETUP.md](JARVIS_SETUP.md). You don't need a Mac or Xcode: GitHub builds the app and AltStore installs it.

## Project layout

```
Jarvis/
  App/        entry point
  Assistant/  the conversation (wake word → answer → follow-up)
  Audio/      one audio engine for mic + speaker, "Hey Jarvis" listener
  Brains/     Gemini Live, ChatGPT, web search
  Speech/     natural on-device voice + Apple voice fallback
  Glasses/    Meta Wearables SDK (camera, registration)
  Core/       settings, memory, persona
  UI/         home, settings, memory, onboarding
Vendor/       on-device voice engine (Kokoro)
```

The Xcode project is generated from `project.yml` with XcodeGen.

## License

MIT, see [LICENSE](LICENSE).
