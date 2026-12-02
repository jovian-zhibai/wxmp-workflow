# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What This Is

A Claude Code skill for WeChat Official Account (微信公众号) content creation workflow. It covers the full lifecycle: topic discovery (three-mode scanning) → research → writing → polishing → formatting → publishing → post-publish review.

This is **not** a traditional codebase with build/test commands. It's a skill definition that instructs AI agents how to help users create and publish WeChat articles.

## Architecture

**SKILL.md is an architecture document, not a rulebook.** It contains only: frontmatter metadata, the core invariants (one article per conversation; independent sub-agent evaluation; the two de-AI-flavor standards), intent routing, the two execution modes (全自动 vs 半自动), failure handling, the anti-pattern list, a 10-step workflow **overview** (each step = input/output/behavior/pointer), and the enhanced-tools + config summaries. All detailed rules, checklists, commands, and formats live in `references/` and are read only when the agent reaches that step. **Do not add implementation detail to SKILL.md** — add it to the owning reference and leave a one-line pointer. Target: keep SKILL.md well under 300 lines.

**references/** contains one file per workflow phase (files use `wxmp-` prefix). Key ownership:
- `wxmp-writing.md` — writing principles + **the single canonical copy of the 16-item 生成时约束 (generation-time constraints)**. No other file may re-list these.
- `wxmp-tools.md` — enhancers + the de-AI-flavor **rulebook**: feature-word tables, 5-round scan detail, 8-dimension scoring weights, iteration loop, danger-phrase list.
- `wxmp-perplexity.md` — the predictability/abstraction standard (explicit-AI-flavor is the *other* standard): detector mechanics, calibration evidence, 7 rules, abstraction self-check, danger phrases with good/bad examples.
- `wxmp-polish.md` — polishing **orchestration** (order, checkpoints, sub-agent protocol); points to tools/perplexity for rules, does not duplicate them.
- `wxmp-inspiration.md` — three discovery modes (热点速报/深度选题/预判选题) + connectivity cache (`config/connectivity.json`).
- `wxmp-typography.md` — mobile-first layout spec; `chinese-copywriting-guidelines.md` — pangu spacing, full-width punctuation.
- `wxmp-setup.md` — config walkthrough (WeChat API, Humanizer/StopSlop, Agnes/SenseNova, optional Reddit).

**The de-AI-flavor step has two independent standards that must both pass:** (1) explicit AI flavor (feature words, structure, style, human touch), using [Humanizer](https://github.com/blader/humanizer) + [StopSlop](https://github.com/hardikpandya/stop-slop) if installed, otherwise the built-in 4-round scan in `wxmp-tools.md`; (2) predictability/abstraction (narrative ≥ 70%, ≤ 1 punchline, no meta-narration), covered by the 5th scan round and `wxmp-perplexity.md`. Humanizer/StopSlop do NOT cover standard (2) — the 5th round must always run independently.

**scripts/** are shell scripts (curl + jq) for API interaction. All read config from `config/wxmp.json`. Key scripts:
- `wx-auth.sh` — token management with 2-hour cache in `/tmp/wxmp-token.json`
- `wx-upload-image.sh` — upload images to WeChat material system, returns media_id
- `wx-delete-image.sh` — delete uploaded image from WeChat material system
- `wx-draft.sh` — create or update draft articles (use `--media-id` to update existing draft)
- `wx-preview.sh` — send draft preview to a WeChat user (requires mass message permission)
- `wx-publish.sh` — publish with async status polling
- `wx-stats.sh` — daily summary stats (API limit: 1-day max per query, script auto-loops)
- `wx-articles.sh` — list published articles
- `wx-article-stats.sh` — per-article detailed stats (7-day max range)
- `wx-generate-image.sh` — Agnes AI image generation (文生图)
- `wx-generate-image-sensenova.sh` — SenseNova U1.5 Lite / U1 Fast image generation (文生图, Agnes fallback, supports `--model` switch)

**templates/** contains 5 beautiful HTML templates with inline styles:
- `minimal-white.html` — clean, lots of whitespace (tutorials, guides)
- `magazine.html` — elegant, editorial style with serif fonts (deep articles, opinions)
- `dark-mode.html` — code-style fonts, gradient lines, tech feel (tech, programming)
- `card-style.html` — modular cards, easy to scan (lists, roundups)
- `gradient.html` — gradient line decorations, youthful (lifestyle, stories)

Templates are designed for WeChat dark/light mode compatibility: no background colors, neutral text colors (#3f3f3f/#666/#999), no author/date duplication.

## Key Constraints

- **One conversation, one article** — first `wx-draft.sh` call creates a draft and returns `media_id`; all subsequent operations (update, publish) reuse that same `media_id`. Refuse if the user tries to start a second article in the same conversation.
- WeChat HTML content must use **inline styles only** — no `<link>`, `<style>`, `<script>`, `<iframe>`
- Images must be uploaded to WeChat's material system first (via `wx-upload-image.sh`), then referenced by CDN URL
- `access_token` expires every 2 hours; `wx-auth.sh` caches it in `/tmp/wxmp-token.json`
- Publishing is async — `wx-publish.sh` polls status until complete
- Daily publish limits: subscription accounts (订阅号) 1/day, service accounts (服务号) 4/day
- Stats APIs have time span limits: `getarticlesummary` max 1 day, `getarticletotal` max 7 days
- Stats data has ~1 day delay (can't query today's data until tomorrow)

## Configuration

```bash
cp config/wxmp.example.json config/wxmp.json  # then fill in AppID + Secret + Agnes API Key
```

Config file lookup order (first match wins):
1. `{current_project}/config/wxmp.json` — user's project directory
2. `{skill_dir}/config/wxmp.json` — skill installation directory (auto-detected via script location)

The config file contains secrets and is gitignored. Key fields:
- `appid` / `secret` — WeChat Official Account API credentials
- `author` — article author name, auto-filled when creating drafts (optional)
- `default_comment` — enable comments (1) or disable (0), default 1
- `default_fans_only_comment` — fans-only commenting (1) or open (0), default 0
- `agnes_api_key` — Agnes AI API key for image generation (optional)
- `sensenova_api_key` — SenseNova API key for image generation, Agnes fallback (optional)
- `sensenova_model` — SenseNova model ID: `sensenova-u1.5-lite` (default) or `sensenova-u1-fast` (optional)
- `sensenova_prompt_extend` — enable SenseNova auto prompt refinement, `false` by default (optional)
- `config_schema_version` — config schema version for update detection; current version defined in `references/wxmp-setup.md` (optional)
- `proxy` — proxy config object with `http` and `https` fields (e.g. `{"http":"http://127.0.0.1:7890","https":"http://127.0.0.1:7890"}`); empty strings mean no proxy (optional)
- `topic_sources` — user-configured original sources for deep topic discovery (optional, has defaults)

## Modifying the Skill

When editing SKILL.md or reference files:
- **SKILL.md stays architecture-only.** It holds workflow/route/invariants; add detailed rules to the owning reference and leave a one-line pointer. Target under 300 lines (hard ceiling 500).
- **Each concept has exactly one canonical copy.** If a rule lives in a reference, other files point to it — never re-list it. (This repo was refactored because the 生成时约束 list drifted between `wxmp-tools.md` and `wxmp-writing.md`.)
- **Same-level pointers are fine; deep nesting is not.** Files may say "详见 `other-ref.md`" for a topic SKILL.md already links. Do not require reading A to discover you must read B.
- Follow the existing frontmatter format (preamble-tier, version, description, triggers, allowed-tools)
- Reference files should be self-contained — the agent reads them independently
- Use imperative form in instructions, explain the "why" not just the "what"
