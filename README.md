# Doppelganger

Kita's own VoiceOver-first iOS chat client for the local Ollama model
("Mimic", qwen3-vl:8b-instruct) on his PC. Chats and memory live on the
PC, in the memory-store service (port 5035) that Blind Sight also uses;
this app talks to Ollama's native API (port 11434) for replies.

Built with XcodeGen (`project.yml`) and Codemagic (`codemagic.yaml`,
workflow `build-doppelganger-ipa`, unsigned IPA for FlareStore).

Features (scoped Dec 28, 2026 — full list in the workspace at
`~/workspace/mimic-chat/FEATURE-LIST.md`): streaming chat with the log
stored on the PC, read-aloud replies (per-reply button, auto-read off by
default, stop control, speech yields on any touch), dictation, photo
attach, model picker (main / rollback), reply controls (Stop labeled
"Stop", Regenerate, Copy), standing instructions, two-way PC memory
(context pull at chat start + "Remember this"), chat rename / search /
export, and a sentence-by-sentence braille reading mode.
