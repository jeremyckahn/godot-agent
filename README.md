# Godot Agent

A chat panel for the Godot editor with an AI agent that can build a game: it writes scripts, builds scenes, makes placeholder art and sound, changes project settings, runs the game, plays it, reads the errors and fixes them. It works with the language model of your choice, including models that run on your own computer.

![The Godot editor with a small platformer. In the Agent dock, the user asks for a coin counter; the agent edits the scripts, adds the label, plays the game and shows a screenshot with three coins collected.](docs/screenshot.png)

<sub>Ask for a change, and the agent makes it, plays the game and shows you the result. For this picture the model's replies were scripted; the edits, the running game and its screenshot are real.</sub>

Everything else in the editor keeps working as usual. The agent's scene edits go through the editor's own undo history, and every message has a button that reverts the files changed since.

**Requires Godot 4.5 or later** (tested with 4.5.1 and 4.8, on Linux). The addon is plain GDScript without dependencies.

## Install

1. Download `godot-agent-v….zip` from the [latest release](https://github.com/jeremyckahn/godot-agent/releases/latest) and extract it into your project's folder. The addon ends up in `addons/godot_agent`.
2. Enable **Godot Agent** in *Project > Project Settings > Plugins*.
3. In the **Agent** dock, click **Set Up a Model**.

Enabling the plugin adds an autoload, `GodotAgentRuntime`, which lets the agent see and control the running game. It does nothing unless the game was started from the editor. The addon and its autoload are left out of exported games.

## Connect a model

Add a profile, choose a model with **List Models**, and press **Test**, which also checks that the model can call tools.

| API type | Works with |
| --- | --- |
| Ollama | Ollama. Uses its native API, so the context window you set here is really applied. |
| OpenAI-compatible | LM Studio, llama.cpp server, vLLM, OpenAI, OpenRouter, Gemini and most other servers |
| Anthropic | The Anthropic API |

Tips for local models:

- **Use a model that is trained for tool calling.** Larger ones do much better; very small ones lose track of multi-step work. In our trials a 4B model (Qwen3 4B) did not manage to finish a simple coin game.
- **Give it enough context:** 32k tokens or more, and at least 16k. Set the same number in the profile and in the server. For llama.cpp, start the server with `--jinja -c 32768`.
- **Set _Reasoning effort_ to Off** if a thinking model takes minutes per step. It plans less, but answers right away.
- **Turn on _Compact toolset_** for small models or short context windows. It offers only the most important tools.
- If the server does not support tool calls, set *Tool calling* to the text-based mode.
- Turn on *Model can see images* only for vision models. Others get a textual description of screenshots.

API keys are stored in the editor's config folder and never in your project. The file is readable only by you, but not encrypted. To keep a key out of it, enter `env:NAME` to read it from an environment variable.

Extra headers and request fields can be set per profile as JSON, for servers with special needs. A field set to `null` is left out of the request.

## Use

Describe what you want. You can drop files and nodes into the input to mention them, paste images, and send further messages while the agent works; they are delivered at the next step. Each project keeps its chat history. Long chats are summarized when they approach the context limit.

Instructions that should always apply go in an `AGENTS.md`, `CLAUDE.md` or `GODOT_AGENT.md` file in the project folder, or under *Settings > Behavior*.

### Permissions

| Mode | Runs without asking |
| --- | --- |
| Ask first (default) | Reading only |
| Auto edit | Reading, changing the project, running and controlling the game |
| Full auto | Everything, including commands, editor scripts, downloads and exports |

Approval cards show the change as a diff or the exact code to be run.

**Know what you allow.** File tools only work inside the project folder. But game code is code: a script the agent wrote can do anything your user account can do as soon as the game runs. In *Auto edit* mode that happens without a question. Text the agent reads, such as downloaded files or third-party addons, can also try to manipulate the model. Use version control, and a sandbox or virtual machine for *Full auto* with content you don't trust.

Reverting restores files the agent changed with its file, scene, asset and project tools. It cannot undo the effects of commands, editor scripts or the game itself.

When a server refuses a request, the agent saves that request to `last_refused_request.txt` in the editor's data folder and shows the path in the chat. It holds the chat but no API key, and helps with bug reports. Only the latest one is kept.

With a hosted model, your messages and whatever the agent reads (files, scene contents, screenshots) are sent to that provider.

## What the agent can do

| Area | Tools |
| --- | --- |
| Files | `list_files` `read_file` `write_file` `edit_file` `move_file` (updates references) `delete_file` `search_files` `check_project` |
| Project | `get_project_info` `get_project_settings` `set_project_settings` `set_input_action` `set_autoload` `update_plan` |
| Engine reference | `get_class_docs` `search_classes`: the API of the running engine version and of your own classes |
| Scenes | `create_scene` `open_scene` `save_scene` `get_scene_tree` `add_node` `get_node_properties` `set_node_properties` `move_node` `duplicate_node` `delete_node` `attach_script` `connect_signal` `set_node_groups` `set_tilemap_cells` `create_animation` |
| Assets | `create_image` (pixel art or SVG) `create_sound` (synthesized) `create_resource` `get_resource` `set_resource_properties` `create_sprite_frames` `create_tileset` `set_import_settings` `download_file` |
| Running | `run_project` `stop_project` `get_game_output` `take_screenshot` `send_game_input` `inspect_game` `modify_game` |
| Everything else | `run_editor_script` `run_command` `get_editor_log` `get_export_presets` `set_export_preset` `export_project` |

Scripts are checked right after each edit, so the model sees syntax errors immediately. `run_editor_script` gives it the full editor API for anything without a dedicated tool.

Known limits: C# files can be edited but are not compiled or checked. Exporting a runnable game needs the export templates to be installed; `.zip` and `.pck` data packs do not.

## Development

This repository is a Godot project with the plugin enabled. To run the tests:

```sh
GODOT=/path/to/godot tests/run.sh          # everything
GODOT=/path/to/godot tests/run.sh unit     # core logic, no editor
GODOT=/path/to/godot tests/run.sh editor   # real tools in a real headless editor
TEST_FILTER=test_tiles tests/run.sh editor # only matching tests
```

The editor tests create throwaway projects, use every tool the way a model would, and launch real games. One has a scripted model build a small game from an empty project and play it. No test needs a network connection or an API key.

| Folder in `addons/godot_agent` | Contents |
| --- | --- |
| `core/` | Agent loop, permissions, context management, sessions, checkpoints, settings |
| `llm/` | HTTP streaming and one adapter per API type |
| `tools/` | Tool definitions and implementations; `variant_codec.gd` translates between JSON and Godot values |
| `runtime/` | Connection to the running game, log capture, export filter |
| `ui/` | Dock, messages, settings |

To add a tool, register it in one of the toolsets with `r.add(name, category, description, parameters, handler)`. Parameters ending in `*` are required. The category decides which permission mode allows it.

To publish a version, set it in `addons/godot_agent/plugin.cfg`, merge that, and click **Run workflow** on the [Release workflow](https://github.com/jeremyckahn/godot-agent/actions/workflows/release.yml). It runs the tests, then creates the tag and the GitHub release with the zip. Pushing a matching tag such as `v0.0.1` does the same. Then upload the same zip to the Godot Asset Store; the text for the listing is in [docs/asset-store.md](docs/asset-store.md).

## License

Copyright (C) 2026 Jeremy Kahn. GPL-2.0; see [LICENSE](LICENSE).
