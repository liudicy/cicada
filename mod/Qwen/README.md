# Cicada MOD local ASR

The main Swift package has no MLX dependencies. This Apple silicon helper uses a separate Swift package and pinned revisions. Build it with Swift 6.3 or later, the Swift Build backend and the macOS Metal toolchain. The tested setup uses Xcode 27.3. From the repository root run `MOD_QWEN=1 scripts/build.sh`. The fork packaging script enables it by default. Set `MOD_QWEN=0` for a package without it. The upstream release build is unchanged.

In Settings → Speech recognition, import the folder containing the five files for [0.6B](https://huggingface.co/mlx-community/Qwen3-ASR-0.6B-4bit) or [1.7B](https://huggingface.co/mlx-community/Qwen3-ASR-1.7B-4bit), or download from Hugging Face or ModelScope. Only these MLX 4-bit revisions are supported. The app verifies SHA-256 before installing a model in its own Application Support directory and again before loading. It never edits the original folder. Downloads can pause in the app and retry with resume data when available. Closing the app does not preserve a download queue.

Default keeps the existing provider settings. Apple selects the system recognizer. Qwen produces provisional and final captions. Apple + Qwen keeps system captions and uses Qwen for a second pass. Either Qwen mode uses Qwen for file imports. Changing modes takes effect on the next meeting. Separate translation, notes and cloud proofreading settings still apply. Disable cloud proofreading to keep the ASR audio local. A local ASR failure does not trigger cloud recognition.

The app sends one request at a time over anonymous pipes. Each JSON line contains base64-encoded mono Float32 PCM at 16 kHz and an optional language. The helper only loads a verified local directory. It exits after 90 seconds idle or when switching models. Live drafts use short growing windows. A pause or an eight-second limit closes a window. File imports prefer quiet cuts between 15 and 20 seconds. Sentence times within an imported window are estimates.

For a local integration test, provide a synthetic Mandarin recording containing 云南蒙自 and 红河. The model root must contain the two directories named Qwen3-ASR-0.6B-4bit and Qwen3-ASR-1.7B-4bit.

```sh
CICADA_QWEN_MODELS=/absolute/path/to/models \
CICADA_QWEN_FIXTURE=/absolute/path/to/fixture.m4a \
CICADA_QWEN_HELPER="$PWD/build/Cicada.app/Contents/Helpers/CicadaASR" \
scripts/test.sh --filter QwenTests
```

The opt-in test reads the fixture and models without copying them into the repo. It exercises both sizes, file import, retranscription, draft and final results, and second-pass recognition. No model is included in the app bundle.
