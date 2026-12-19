# Jarvis for Meta glasses

An iPhone voice assistant for Meta AI glasses (Meta Fury, Ray-Ban Meta, Oakley Meta).
Say **"Hey Jarvis"** and ask anything. Jarvis can see through the glasses camera, remember things
you tell it, and answer out loud through the glasses.

## What it does

- **"Hey Jarvis"** wake word (also just "Jarvis", "Okay Jarvis")
- **Sees what you see:** "Jarvis, take a photo and tell me what you see", or live video
- **Remembers:** "Jarvis, remember that my car is on level 3", and later "where did I park?"
- **Free AI options:** ChatGPT sign-in (no API key), a free Google Gemini key, or on-device models
- **Productivity:** timers, reminders, calendar, notes, meeting notes, web search
- **Private options:** on-device speech, face recognition and AI models

## Get it on your iPhone

There's no Mac needed. GitHub builds the app (**Actions → Build Jarvis app → Run workflow**),
and you install it from a Windows PC or Mac with Sideloadly.

Full step-by-step guide: **[JARVIS_SETUP.md](JARVIS_SETUP.md)**

## Voice commands

| Say | What happens |
|---|---|
| "Hey Jarvis, what's the capital of Japan?" | Answers out loud |
| "Jarvis, take a photo and tell me what you see" | Looks through the glasses camera |
| "Hey Jarvis, start video stream" | Live video mode |
| "Jarvis, remember that …" / "remember this" | Saves to memory |
| "Jarvis, what do you remember?" / "forget that" | Lists / deletes memories |
| "Hey Jarvis, set a timer for 10 minutes" | Timers, reminders, calendar |
| "Jarvis, stop" | Stops talking |

## License

MIT, see [LICENSE](LICENSE).
