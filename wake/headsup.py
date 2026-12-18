"""Plays the heads-up clip (Claude's voice) the moment a speak-up alert fires.
Opts out of Windows ducking first, so it is not turned down by the running call."""
import os
import sys
import winsound

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import wake  # noqa: E402  (reuses its ducking opt-out)

clip = os.path.join(wake.HERE, "voice", "headsup.wav")
wake.no_duck()
if os.path.exists(clip):
    winsound.PlaySound(clip, winsound.SND_FILENAME)
else:
    wake.say("Heads up, sir. Something just popped up on your screen.")
