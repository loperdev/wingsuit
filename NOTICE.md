# Notices

The code is MIT licensed (see [LICENSE](LICENSE)). These parts come with their own terms:

| What | Where | Terms |
|---|---|---|
| Wilco: the character, its pictures and clips, and the app icon | `Resources/`, `assets/` | © Fyltre, all rights reserved. Fine to ship in unmodified builds and to show when writing about Wingsuit. Please use your own character in a renamed fork. |
| The names Wingsuit and Fyltre | | Not covered by the MIT licence |
| Porcupine wake word library, © Picovoice | `vendor/porcupine/` | Apache 2.0, see the LICENSE there. Using it needs your own Picovoice key. |
| Inter typeface, © The Inter Project Authors | `Resources/studio/inter.ttf` | SIL Open Font License 1.1, see `inter-OFL.txt` beside it |
| WeSpeaker `voxceleb_resnet34_LM` speaker model | `voice/models/` | CC BY 4.0, from [Wespeaker on Hugging Face](https://huggingface.co/Wespeaker/wespeaker-voxceleb-resnet34-LM), unmodified |

**George's voice** isn't included here. When someone presses Get George, Wingsuit downloads [sherpa-onnx 1.13.8](https://github.com/k2-fsa/sherpa-onnx/releases/tag/v1.13.8) (Apache 2.0; that build contains espeak-ng, GPL 3.0 or later) and the [Kokoro](https://huggingface.co/hexgrad/Kokoro-82M) model (Apache 2.0) from the sherpa-onnx project. They run in a separate helper, whose source is `voice/george.c`. Only sherpa-onnx's interface file is kept here, in `vendor/sherpa-onnx/`, under Apache 2.0.

The voice engine also downloads Python packages (Pipecat and others, listed in `voice/uv.lock`) the first time it runs. They are not included here.
