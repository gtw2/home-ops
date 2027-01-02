# whisper

Speech-to-text for the voice assistant (through LiteLLM) and for Open WebUI's
dictation (directly). English only. For other languages use
`ggml-small-q8_0.bin`, in two places in `app/helmrelease.yaml`: the download with
its checksum, and the server's `--model`.

## Why small.en

whisper works through a 30s window however short the clip is, so the large model
took 6.7s here for a 4s question. On a desktop, with spoken homelab questions:

| Model | One question | Wrong words |
|---|---|---|
| large-v3-turbo | 5.2s | 2 of 81, without a prompt |
| small.en | 1.0s | 0 of 249 |
| base.en | 0.3s | 4 of 249 |

## The flags

- `--prompt` lists names it would otherwise mishear, such as Immich. Add new
  apps to it.
- `--vad` returns nothing for a clip without speech. Without it, silence comes
  back as "Thank you.", which an assistant takes for a question. The minimum
  length is 100ms: at the default of 250ms a quick "Stop." was lost.
- `--no-language-probabilities` skips a second pass that doubled the time.
