# Hey Echo: a Jarvis-style voice assistant for Claude Desktop

Say **"Hey Echo"** or press **Ctrl+Alt+C**, and Claude answers by voice. It also sees your screen while you talk: it points at the things it explains, and it speaks up when something new pops up on your screen.

Windows 11 only. You need the **Claude desktop app** with voice mode. Everything runs locally: wake-word detection is offline, and no extra cloud service or API key is needed.


## What it does

| Feature | How |
|---|---|
| **Wake word** | Say "Hey Echo". Claude greets you with *"At your service, sir. Same session, or a new one?"* |
| **Pick a session by voice** | Say *"same"*, *"resume"* or *"continue"* to keep your current chat. Say *"new"* or *"fresh"* to start one in the background. Saying nothing keeps the same session. |
| **Hotkey** | Ctrl+Alt+C starts a voice call. Press it again to hang up. |
| **Hang up by voice** | During a call, say *"thank you, goodbye"*. |
| **Eyes up (webcam)** | During a summoned call, say *"Eyes up"*: Claude asks first: pick **photo** (Claude snaps one after each change) or **video** (camera stays on, a frame grid each turn). *"Eyes off"* stops video. Needs ffmpeg. |
| **Status bar** | A small pill at the top centre of the screen shows *Starting voiceâ€¦ / Listeningâ€¦ / Workingâ€¦ / Talkingâ€¦ / Needs your OK*. |
| **Eyes that follow your cursor** | While Claude watches your screen, two small glowing orange eyes light up inside the status bar, in its right corner, the whole time you are talking (however long), detected from your microphone level. They follow your mouse left, right, up and down and blink now and then, so you always know when Claude can see. |
| **Token counter** | A small panel in the bottom-right corner shows how many tokens the Claude Code session has used since the call started, split into input and output, plus the call time. The bottom line shows the burn speed in tokens per minute (last 2 minutes) and how fast the call's total is growing, as a percentage per minute. There is no budget or limit. It counts this session's work only; the voice assistant's own tokens are not exposed by the app. |
| **Live screen eyes** | In calls you start this way, Claude gets a screenshot on every turn. It also gets a replay sheet of what changed on screen since your last turn. Normal voice chats are left alone. |
| **Point while talking** | When Claude explains a button or an error, it draws a labelled pointer on that exact spot. |
| **Watch and speak up** | If a new window appears during a call, or a window title changes to something like *error*, *failed* or *complete*, you hear "Heads up, sirâ€¦" and Claude explains what happened. |
| **"Look at this"** | In any chat, typing *"what is this"*, *"look here"* and similar phrases makes Claude capture the screen before it answers. The phrases are listed in `screen-eyes/pointing-words.txt`. |

## How it works

```mermaid
flowchart LR
    A([You say 'Hey Echo']) --> B["'At your service, sir.<br/>Same session, or a new one?'"]
    B --> D{Your answer<br/>6 s}
    D -- "same / silence" --> R["'Right away, sir.'<br/>Voice starts in the open session"]
    D -- new --> N["'New session, coming up.'<br/>In Claude: opens right there<br/>Other app: done hidden, nothing moves"]
    H([You press Ctrl+Alt+C]) -- always new --> N
    R --> G[Call running<br/>screen eyes on]
    N --> G
    G --> W[Screen recorded every 1 s<br/>changed frames kept 5 min]
    W -- every turn --> T([You speak: Claude sees the screen now<br/>+ what changed since your last turn])
    T -- "'thank you, goodbye'" --> X[Call ends: frames deleted,<br/>camera off, wake listener back on]

    subgraph During["While the call runs (Hey Echo / Ctrl+Alt+C calls only)"]
        direction LR
        E([You say 'Eyes up']) --> Q{"'Photo or video?'<br/>asks first"}
        Q -- photo --> P[A webcam snap<br/>after each change]
        Q -- video --> VV[Camera on, 1 frame/s, seen each turn<br/>'Eyes off' stops it]
        SB[Status bar: Listening / Talking<br/>eyes glow only while you speak]
        TC[Token counter, bottom-right<br/>tokens used + burn per minute]
        PT[Points at what it explains<br/>speaks up when a popup appears]
    end
    G -.-> During

    classDef you fill:#5aa9f5,stroke:#2f7fd0,color:#0b1b2b
    classDef claude fill:#f28c5b,stroke:#d0683a,color:#2b1408
    classDef auto fill:#e3e3e3,stroke:#9a9a9a,color:#1a1a1a
    class A,H,T,E you
    class B claude
    class D,R,N,G,W,X,Q,P,VV,SB,TC,PT auto
```

**Blue** = what you say or press, **orange** = Claude speaking, **gray** = automatic steps.

## Files

| Path | Role |
|---|---|
| `voice-hotkey.ps1` | Hotkey, status bar with the cursor-following eyes, and starting and ending calls. Picks up the wake trigger and sends alerts. |
| `audio.cs` | Reads Claude's output level, so the bar can show *Talkingâ€¦* |
| `wake/wake.py` | Wake word, the spoken session choice, and the goodbye hang-up |
| `screen-eyes/cam.ps1` | Webcam photo or short clip (needs ffmpeg) |
| `screen-eyes/camwatch.py` | Video mode: camera on at 1 frame/s, frame grid each turn, "Eyes off" stops it |
| `wake/headsup.py` | Plays the heads-up clip when an alert fires |
| `wake/voice/*.wav` | The greeting, "same", "new" and heads-up clips, all in Claude's voice |
| `wake/record-voice.py`, `wake/cut-clips.py` | Record your own clips. See below. |
| `screen-eyes/look-hook.ps1` | Claude Code `UserPromptSubmit` hook. Gives Claude the screen. |
| `screen-eyes/look.ps1` | Screenshot, cursor ring, zoom, and the UI element under the cursor |
| `screen-eyes/watch.py` | Continuous screen recorder, replay sheet, and window-event watcher |
| `screen-eyes/tokens.py` | Bottom-right token counter during calls. Preview it with `python screen-eyes\tokens.py --test 20`. |
| `screen-eyes/sketch.ps1` | Draws on-screen pointers and highlights |
| `screen-eyes/cam.ps1` | Optional webcam or Android camera snapshot |
| `install.ps1` | One-command setup |

## Install

1. Install **Python 3.10+** from python.org. Tick **"Add to PATH"**.
2. Install the **Claude desktop app** and sign in. Check that voice mode works.
3. Clone this repo and run the installer:

```powershell
git clone https://github.com/<you>/hey-echo-claude-voice.git
cd hey-echo-claude-voice
powershell -ExecutionPolicy Bypass -File .\install.ps1 -AddHook
```

The installer:
- installs the Python packages;
- downloads the offline speech model (about 40 MB);
- adds three startup shortcuts, so everything runs hidden whenever you sign in;
- starts everything.

`-AddHook` adds the screen-eyes hook to `%USERPROFILE%\.claude\settings.json` and makes a backup of the file first. If you'd rather add it yourself, copy the snippet from `hooks.example.json` and fix the path.

Then say **"Hey Echo"**.

To remove it, run `.\install.ps1 -Uninstall`.

## Record your own voice clips (optional)

The clips in the repo work out of the box. To make new ones, for example with a different greeting:

1. Start a Claude voice call and ask Claude to say your lines, with short pauses between them.
2. While Claude talks, run `python wake\record-voice.py 60`. It records what your speakers play.
3. Run `python wake\cut-clips.py`. It finds each line and saves `wake/voice/greet.wav`, `same.wav` and `new.wav`.

If a clip is missing, the scripts fall back to the built-in Windows voice.

## Tuning

- **Wake sensitivity:** change `WAKE_CONF` in `wake/wake.py`. The default is 0.9, and only the exact phrase "hey echo" wakes it.
- **Hang-up phrases:** change `BYE_PHRASES` in `wake/wake.py`.
- **Alert words:** change the `EVENT` regex in `screen-eyes/watch.py`.
- Every script writes a log file next to itself, such as `wake/wake.log` and `voice-hotkey.log`.

## Limits

- Windows only. It drives the Claude desktop app through UI Automation, so a big app update that renames buttons can break it.
- English wake word only, using the small Vosk model.
- Claude's call voice only speaks after you talk. The heads-up clip covers that gap: it is what prompts Claude to explain an alert.
- Screen capture happens only during calls started by the wake word or the hotkey. Frames are kept for 5 minutes and deleted when the call ends.

## License

MIT
