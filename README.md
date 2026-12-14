# VVin

Vibecoded Voice Ink: dictation for the Mac in English and Polish. You talk, and VVin types what you said where your cursor is. Speech is turned into text on the Mac itself, so nothing you say goes online.

## Dictating

Tap the mic key (F5) to start and tap it again to stop. You can also hold it while you talk and let go when you're done. A small waveform at the bottom of the screen moves while VVin listens, and a light sweeps across it while the text is being written out.

VVin works out whether you're speaking English or Polish, leaves out "um" and "uh", adds punctuation and breaks long dictations into paragraphs.

⌘Esc cancels a dictation and ⌘⇧V pastes the last one again. The menu shows these shortcuts too.

## Music and videos

Under While Dictating in the menu you choose whether VVin pauses whatever is playing, mutes the Mac, or leaves it alone. It only acts when something is playing, and it never unmutes a Mac you muted yourself. Apps ticked under Keep Playing, Brain.fm for example, are never paused or muted for.

## History and feedback

The text of every dictation is kept, and its recording for 30 days, in `~/Library/Application Support/VVin/History`. The history imported from VoiceInk is there too.

From the menu you can mark the last dictation as right or wrong, or leave a general note, and it's saved along with the recording. VVin also records its own problems, such as high memory use or slow transcription, and puts a dot on its menu bar icon when one happens.

VVin starts at login.
