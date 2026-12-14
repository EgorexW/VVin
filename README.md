# VVin

Vibecoded Voice Ink: a lightweight macOS menu bar dictation app. Press the mic key (or F5) to dictate in English or Polish; the text is transcribed on this Mac with Whisper and pasted where you were typing.

## Build

Needs the Swift toolchain (Command Line Tools are enough) and two model files in `Models/`, which are not in the repo because of their size:

1. `ggml-large-v3-turbo-q5_0.bin` from https://huggingface.co/ggerganov/whisper.cpp
2. `ggml-silero-v5.1.2.bin` from https://huggingface.co/ggml-org/whisper-vad

Then run `./build.sh`, which builds `VVin.app` next to it (quitting and reopening a running copy). On first launch allow Accessibility and Microphone access.

`VVin.app/Contents/MacOS/VVin --transcribe file.wav` runs the engine on audio files without a microphone.
