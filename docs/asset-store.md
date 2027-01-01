# Godot Asset Store listing

Text and settings for [store.godotengine.org/asset/new](https://store.godotengine.org/asset/new/). The release zip goes under *Versions*.

| Field | Value |
| --- | --- |
| Asset name | Godot Agent |
| Asset URL | `godot-agent` |
| Type | Addon |
| License | GPL-2.0 |
| Source code | https://github.com/jeremyckahn/godot-agent |
| Suggested tags | ai, agent, assistant, llm, editor, tool |
| Thumbnail | [thumbnail.png](thumbnail.png) (16:9) |
| Screenshot | [screenshot.png](screenshot.png) |
| Version | 0.0.1 |
| Minimum Godot version | 4.5 |

## Summary

An AI agent in the Godot editor that writes scripts, builds scenes, runs your game and fixes errors. Use your own model, local or hosted.

## Description

Godot Agent adds a chat panel to the editor. Describe what you want, and the agent writes scripts, builds scenes, makes placeholder art and sound, and changes project settings. It can also run the game, play it, take screenshots, read the errors and fix them.

**Use the model you want.** Connect Ollama, LM Studio, llama.cpp, vLLM or another OpenAI-compatible server, or a hosted service such as OpenAI, OpenRouter or Anthropic. No model is included. Hosted services may charge you.

**Stay in control.** Choose whether the agent asks before each change, edits freely, or works on its own. Scene edits go through the editor's undo history, and every message has a button that reverts the files changed since. Reverting does not undo the effects of commands, editor scripts or the game itself, so use version control.

**Know what you share.** With a hosted model, your messages and whatever the agent reads, including files and screenshots, are sent to that service. With a local model they stay on your computer.

Good to know:

- Results depend on the model. Choose one trained for tool calling, with at least 16k tokens of context. Very small models struggle with multi-step work.
- This is an early version, tested with Godot 4.5.1 and 4.8 on Linux. Reports from Windows and macOS are welcome.
- C# files can be edited, but are not compiled or checked.
- The addon is left out of exported games.

To start, enable **Godot Agent** in *Project > Project Settings > Plugins*, then click **Set Up a Model** in the Agent dock.

## AI disclosure

The addon's code, tests and documentation, and this listing, were written with an AI model (Claude, by Anthropic) under the direction of Jeremy Kahn. The pictures show the real addon and a real running game, but the model's replies in them were scripted, and the game, including its art, was made for the demonstration with AI-written code.

The addon is itself a tool for generative AI: it sends requests to the language model that the user connects.

## Changelog for 0.0.1

First public release.
