# Notices

The code is MIT licensed (see [LICENSE](LICENSE)). These parts come with their own terms:

| What | Where | Terms |
|---|---|---|
| Wilco: the character, its pictures and clips, and the app icon | `Resources/`, `assets/` | © Fyltre, all rights reserved. Fine to ship in unmodified builds and to show when writing about Wingsuit. Please use your own character in a renamed fork. |
| The names Wingsuit and Fyltre | | Not covered by the MIT licence |
| Porcupine wake word library, © Picovoice | `vendor/porcupine/` | Apache 2.0, see the LICENSE there. Using it needs your own Picovoice key. |
| WeSpeaker `voxceleb_resnet34_LM` speaker model | `voice/models/` | CC BY 4.0, from [Wespeaker on Hugging Face](https://huggingface.co/Wespeaker/wespeaker-voxceleb-resnet34-LM), unmodified |

The voice engine also downloads Python packages (Pipecat and others, listed in `voice/uv.lock`) the first time it runs. They are not included here.
