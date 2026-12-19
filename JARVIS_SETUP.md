# Jarvis — setup guide

Jarvis is an iPhone voice assistant for Meta AI glasses (Meta Fury, Ray-Ban Meta, Oakley Meta).
Say **"Hey Jarvis"** (or just **"Jarvis"**), then ask a question. Say
**"Jarvis, take a photo and tell me what you see"** and it looks through the glasses camera.

Nothing is installed on the glasses themselves: Jarvis is an iPhone app that talks to the glasses
over Bluetooth. You build it (on GitHub, or on a Mac) and install it on your iPhone.

> The Xcode project file is named `OpenVision.xcodeproj` (an internal name). It's the Jarvis app.

## No Mac? Build it on GitHub instead

GitHub's own Macs can build Jarvis for you (`.github/workflows/build-jarvis.yml`). You still need
a **Windows PC or Mac for about 10 minutes at the end**, because Apple only lets you put your own
app on an iPhone from a computer (with the free tool Sideloadly).

1. **GitHub:** Make a free account at github.com and install **GitHub Desktop** (desktop.github.com).
2. **Publish:** Unzip Jarvis. In GitHub Desktop, choose File → Add local repository → pick the
   `Jarvis` folder → **Publish repository**. A **public** repository gets free build minutes.
   (Private repositories have a small monthly allowance, and Mac minutes count 10×.)
3. **Meta Developer Mode:** You don't need any secrets. Jarvis is built for Meta's Developer
   Mode, so no Meta App ID or Team ID is needed. In the Meta AI app: Settings → App Info → tap the
   app version 5 times → turn on **Developer Mode**. (A Meta App ID is only needed if you ever
   publish Jarvis to other people.)
4. **Build:** Go to the **Actions** tab → **Build Jarvis app** → **Run workflow**. It takes 20–40
   minutes. When it turns green, open the run and download **Jarvis-ipa** under Artifacts. Unzip it
   to get `Jarvis.ipa`.
5. **Install:** On your PC or Mac, install **Sideloadly** (sideloadly.io). On Windows, also install
   iTunes and iCloud from Apple's website, not the Microsoft Store. Plug in the iPhone, drag
   `Jarvis.ipa` into Sideloadly, type your Apple ID, and click **Start**.
6. **Turn on the iPhone:** Settings → Privacy & Security → **Developer Mode** → On (it restarts).
   Then Settings → General → VPN & Device Management → trust your Apple ID.
7. **Register the glasses:** open Jarvis → **☰ menu** (top right) → Settings → Glasses → **Register** and approve it in the
   Meta AI app. Jarvis then shows up under Meta AI → App connections → Developer mode apps.
8. Continue with "In Jarvis" (step 9) below.

**AltStore users: install and update from a source.** Every build is also published as a GitHub
release, together with an AltStore source. Add it once in AltStore → **Sources** → **+**:

    https://github.com/asmrayat/jarvis_meta_fury/releases/latest/download/source.json

New builds then show up in AltStore as updates (My Apps → Update).

Free Apple ID apps stop working after 7 days. Plug the phone in and click Start in Sideloadly
again; you don't need to rebuild.

## You need (Mac + Xcode route)

- A Mac with Xcode, and an iPhone on iOS 18 or later (the simulator has no Bluetooth)
- The Meta Ray-Ban glasses and the Meta AI app
- A free Apple ID (a paid developer account is optional; see "7-day limit" below)
- A free Meta Developer account: https://developers.meta.com
- **One** of these (both cost nothing extra):
  - **ChatGPT sign-in.** Uses your ChatGPT account. It's built for Plus/Pro plans, so a free
    ChatGPT account may be refused.
  - **A free Gemini key** from Google AI Studio: https://aistudio.google.com/app/apikey
    (sign in with Google → "Create API key"; most countries need no card)

## Steps

```bash
# 1. Get the code (unzip Jarvis.zip, or clone your own GitHub copy)
cd Jarvis

# 2. Create your private config files (they are git-ignored, so keys never get committed)
cp Config.xcconfig.example Config.xcconfig
cp OpenVision/Config/Config.swift.example OpenVision/Config/Config.swift
```

3. **Meta keys.** In the Meta Developer Console, create an app, turn on the **Wearables**
   capability, and copy the **App ID** and **Client Token**.

4. **Edit `Config.xcconfig`:**
   - `DEVELOPMENT_TEAM`: your Apple Team ID (Xcode → Settings → Accounts)
   - `PRODUCT_BUNDLE_IDENTIFIER`: something unique, e.g. `com.yourname.jarvis`
   - `META_APP_ID`: your Meta App ID
   - `CLIENT_TOKEN`: written exactly as `AR|YOUR_META_APP_ID|YOUR_CLIENT_TOKEN`
   - `APP_LINK_URL_SCHEME`: leave it as `jarvis`

5. *(Optional, Gemini only)* Paste your free Gemini key into `defaultGeminiAPIKey` in
   `OpenVision/Config/Config.swift`. Jarvis will then start on Gemini Live, and you won't have to
   type the key on your phone.

6. **Build:**
   ```bash
   brew install xcodegen
   xcodebuild -downloadComponent MetalToolchain   # ~688 MB, needed for on-device AI
   xcodegen generate
   open OpenVision.xcodeproj
   ```

7. **Prepare the phone and glasses:**
   - iPhone: Settings → Privacy & Security → **Developer Mode** → On (restart when asked)
   - Meta AI app: open About and tap the version number repeatedly until Developer Mode appears.
     Turn it on.

8. **Run:** plug in the iPhone, pick it as the target at the top of Xcode, and press ▶.
   The first time, iPhone may say "Untrusted Developer". Fix that in Settings → General →
   VPN & Device Management → trust your Apple ID.

9. **In Jarvis:**
   - Settings → Glasses → **Register**. The Meta AI app opens, you approve, and you come back.
   - Settings → AI Backend:
     - **OpenAI** → Connect With: **ChatGPT Subscription** → **Sign in with ChatGPT**, or
     - **Gemini Live** → paste the free key (skip if you did step 5)

## Using it

Jarvis has **one screen**: tap the circle (or say "Hey Jarvis") to talk. What you said and Jarvis's
reply appear underneath. **Settings, History and Meeting notes** are in the **☰ menu** at the top
right. Swipe a page down to close it.

| Say | What happens |
|---|---|
| "Hey Jarvis, what's the capital of Japan?" | Answers out loud |
| "Jarvis, take a photo and tell me what you see" | Takes a photo with the glasses and describes it |
| "Hey Jarvis, what am I looking at?" | Same: takes a photo and answers |
| "Hey Jarvis, start video stream" | Live video mode (Gemini Live; ChatGPT sign-in can't do this) |
| "Jarvis, stop" | Stops it talking |
| "Hey Jarvis, set a timer for 10 minutes" | Timers, reminders, calendar, notes |

You can change the wake phrase in ☰ → Settings → Voice Control.

## Memory

| Say | What happens |
|---|---|
| "Jarvis, remember that my car is on level 3, bay 42" | Saves it |
| "Jarvis, remember this" (after an answer) | Saves Jarvis's last answer, e.g. the description of a photo it just took |
| "Hey Jarvis, don't forget my mum's birthday is 3 May" / "keep in mind I'm allergic to nuts" | Saves it |
| "Jarvis, where did I park?" (days later) | Answers from memory |
| "Jarvis, what do you remember?" | Reads back the latest memories |
| "Jarvis, forget that" | Deletes the last thing you asked it to remember |

- Memories live in **☰ → Settings → Memories**, where you can read, edit or delete them. They're stored
  on your phone.
- Each one is labelled with the date and time you said it, so Jarvis knows *when* you told it.
- "Remember **to** buy milk" is treated as a reminder, not a memory (it goes to the AI, which can
  set a reminder). "Remember this person as Sara" goes to face recognition.
- Your memories are sent to the AI you use (ChatGPT or Gemini) as part of each request, so don't
  ask Jarvis to remember passwords or bank details.

## Meta Fury glasses

Fury belongs to Meta's **"Meta Glasses"** line. Jarvis uses Meta's glasses SDK version 0.9.0, the
first version that supports that line. Fury works the same way as Ray-Ban Meta: same registration,
camera, microphone and speakers.

Before registering:
1. In the Meta AI app, **update the glasses' software** and update the **Meta AI app** itself.
   Meta Glasses need glasses software v126 or later and Meta AI app v282 or later with this SDK.
2. Turn on Developer Mode in the Meta AI app (step 7 above).

If Jarvis says **"Glasses software is too old"**, update the glasses in the Meta AI app.
If it says **"These glasses are newer than this build supports"**, the SDK needs updating (ask
for help: newer SDK versions changed some code).

Note: **Ray-Ban Meta Optics** glasses need SDK 1.2.0, which this build doesn't use yet.

## Which free option should I use?

| | ChatGPT sign-in | Free Gemini key |
|---|---|---|
| Ask questions | ✅ | ✅ |
| "Take a photo" | ✅ | ✅ (Gemini watches the glasses camera during a session) |
| Live video | ❌ (needs a paid OpenAI API key) | ✅ |
| Official / stable | ❌ Unofficial (it copies the Codex CLI sign-in), so it may stop working any day | ✅ Official Google API |
| Cost | Your existing ChatGPT plan | Free tier with daily limits |
| Note | Signing in can log out Codex CLI on the same account | On the free tier, Google may use your prompts to improve its models (outside the UK/EEA/Switzerland) |

**Recommendation:** use the free Gemini key as your main option because it's official and supports
live video. Keep ChatGPT sign-in as a backup.

## The 7-day limit

With a **free** Apple ID, apps you install from Xcode stop opening after 7 days. Plug in the
phone and press ▶ again to refresh it. A paid Apple Developer account ($99/year) makes it last
a year.
