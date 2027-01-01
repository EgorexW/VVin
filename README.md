# VVin

Vibecoded Voice Ink: dictation for the Mac in English and Polish. You talk, and VVin types what you said where your cursor is. Speech is turned into text on the Mac itself with Whisper Large v3 Turbo, so nothing you say goes online.

## Dictating

Tap the mic key (F5) to start and tap it again to stop, or hold it while you talk and let go when you're done. While VVin runs, the MacBook's mic key works as F5; quit VVin and it goes back to macOS dictation. A small waveform at the bottom of the screen moves while VVin listens, and a light sweeps across it while the text is being written out; it follows you if you move to another display. Then for a moment it shows which app the text went into, or says nothing was heard; click it then to leave feedback on that dictation. You can start the next dictation while the last one is still being written out; they are pasted in order. If the cursor is clearly not in a text field, nothing is pasted and the pill says so; the dictation is kept as a note instead.

Holding ⇧ when you start or stop a dictation (or let go of the mic key, if you hold it) keeps that dictation as a note on purpose, which helps when you're reading something and want to jot down thoughts without switching windows each time. Notes pile up until you press ⌘⇧V in a text field, which pastes them all as separate paragraphs and starts over. ⌘⇧V always repeats what came last, so after an ordinary dictation it pastes that one while the notes keep waiting; the menu can paste either. They survive a restart, the pill mentions them whenever something else gets pasted while they wait, and the menu can discard them.

The microphone is only open while you dictate, so Bluetooth headphones switch to their call mode for the dictation and go back to full quality right after; paused music waits until they have. Quiet speech is turned up before Whisper hears it. During a call in another app, such as Discord, macOS can give VVin only silence from the microphone; VVin then also records it in other ways and uses whichever heard you, and if none did, the pill names the app that has the microphone.

VVin works out whether you're speaking English or Polish, leaves out "um" and "uh", adds punctuation and breaks long dictations into paragraphs. A dictation is written out in one language, so one that starts in English and switches to Polish comes out with the Polish part in English; VVin notices afterwards, writes it out again a part at a time in each part's own language, and ⌘⇧V then pastes that version.

Words Whisper keeps getting wrong in English, like names or terms from a game, can go in Dictionary.txt in VVin's folder in Application Support, one per line. Whisper then prefers them over common words that sound alike.

⌘Esc cancels a dictation (the one being recorded first, then any still being written out) and ⌘⇧V pastes the last one again, or the kept notes if a note came last. Pasting goes through the clipboard, which is put back afterwards, and clipboard history apps are told to skip the dictated text.

The menu bar icon opens a menu that says what VVin is doing, which model it runs and how much memory it uses.

## Music and videos

Under While Dictating in the menu you choose whether VVin pauses whatever is playing, mutes the Mac, turns the volume down to 60% of where it is, or leaves it alone; switch to leaving it alone when you want your music to keep going. Both pausing and muting also mute the Mac every time, since macOS sometimes misses a player or a game's sounds; pausing additionally stops the player macOS reports, so a video or podcast keeps its place. VVin never unmutes a Mac you muted yourself. A short sound marks the start and end of each dictation, unless the Mac is muted.

## History and feedback

The text of every dictation is kept, together with which speaker or headphones were in use and how loud they were, and its recording for 30 days, in `~/Library/Application Support/VVin/History`. The history imported from VoiceInk is there too.

Feedback in the menu lets you say whether the last dictation felt right or wrong, or leave a note about anything else, and it's saved along with the recording. Clicking the pill right after a dictation opens the same box with Felt Wrong already chosen, ready for a typed or dictated note; Return saves it and puts you back in the app you were in. VVin also records its own problems, such as high memory use or slow transcription, and puts a dot on its menu bar icon when one happens.

VVin starts at login.
