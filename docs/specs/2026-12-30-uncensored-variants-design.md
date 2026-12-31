# Uncensored variants of the four Splash models — design

**Status:** written 2026-12-30 on the owner's request ("proceed with adding
those uncensored variants to the local models. prepare the plan. no
downloads"); built 2026-12-31 and released in 2.18 the same day. The download
gate (section 6) was waived by the owner before that release; he tests by hand. Plan:
`docs/06-plans/2026-12-30-uncensored-variants-plan.md`. The evidence behind
every figure quoted here is in `/Volumes/ssd/ai/zgate-work/uncensored-research/REPORT.md`.

## 1. Goal

The Splash catalog offers one de-censored ("uncensored") variant of each of its
four models, so that a user whose work is stopped by a refusal can switch to a
build that answers. The owner finds that safety training interferes with
advanced coding tasks and accepts some loss of capability in those cases.

## 2. The four variants

| Catalog id | Build | Tiers offered (GB on disk) | Revision pinned |
|---|---|---|---|
| `qwen3.8-27b-uncensored` | `0bserverx/Qwen3.8-27B-Heretic-Abliterated-Uncensored-GGUF` (RVN) | Q4_K_M 16.5, Q5_K_M 19.2, Q6_K 22.1, Q8_0 28.6 | `ab8d7bd81d03` |
| `qwen4-35b-a3b-uncensored` | `nokeepai/Qwen4-35B-A3B-Unbound-GGUF` | Q4_K_M 23.2 + 14.1, Q5_K_M 27.8 + 15.4, Q6_K 31.6 + 21.8, Q8_0 38.2 + 21.8 | `3da7f9fd9539` |
| `muse-glimmer-1.5-30b-uncensored` | `AtomicChat/Muse-Glimmer-1.5-30B-Uncensored-GGUF` | IQ4_XS 15.2, Q5_K_M 19.8, Q6_K 22.9, Q8_0 29.6 | `c4b679d3abdb` |
| `mistral-5-nano-uncensored` | `spellbreak/NemoChonk-Nano-95B-A7B-Preview-uncensored-GGUF` | IQ3_XXS 40.0, MXFP4_MOE 53.4, BF16 58.0 | `2855cee89b20` |

Why these builds and these tiers: the report's sections "Picks" and "One
pick per model, and the quant policy" (2026-12-30), which the owner proceeded
on: "proceed with adding those uncensored variants". One variant per model, with
only the tiers above: three start at 4-bit. Nano is the exception: its floor is
its publisher's smallest file, the 3-bit IQ3_XXS (40.0 GB), kept because
Splash 1.9.3 may not load its other two files (section 6, item 5). Sizes and
SHA-256 are the Hub's LFS metadata at the pinned
revisions, read on 2026-12-30; no file has been downloaded or hashed here.

## 3. Decisions

| # | Decision | Why | Whose |
|---|---|---|---|
| 1 | Four more entries in `SplashPreset.catalog`, after the four stock models, in the same order; rows read "… · Uncensored". | The owner chose "Listed for everyone" over a Settings switch. The first four keep their places, so nothing that reads the stock models by position moves. | Owner, 2026-12-30 |
| 2 | A variant is never selected by a default route and never recommended in place of its stock model; it is chosen in the picker. | The ruling in force for local models: off every default route. | In force |
| 3 | Every file a variant's publisher ships is read at a pinned revision (`resolve/<commit>/…`); the vision and draft files it borrows from its stock preset, and the stock files, still follow `main`. | These publishers overwrite files under the same names (the report, "What holds across the four"). A pinned commit keeps a pinned SHA meaningful. | Plan author; the owner may overrule |
| 4 | Architecture, KV bytes, context steps, Engram support, minimum Splash version and the DFlash 2 drafts are the stock preset's values. | The builds edit weights of the same architecture; the drafts are trained on the stock weights and Splash loads no MTP layer. | Plan author |
| 5 | Vision file: the stock preset's pin for Qwen 3.8, Muse Glimmer and Nano; Unbound's own file for Qwen 4. | AtomicChat's file is byte-identical to the stock one (same size and SHA-256); the 0bserverx and spellbreak cards state the vision encoder is unmodified (spellbreak: bit-for-bit). Unbound's differs (902,821,920 B against 902,822,144 B) and its method is closed, so its own file is pinned. | Plan author |
| 6 | The recommender's ladder is the preset's `UD-*` tiers when it has any, else all its tiers; largest first. | `SplashVRAMAdvisor.ladderTiers` keeps only `UD-*` ids; the variants' tiers are standard names and would leave it with no ladder. The four stock presets keep exactly today's ladder. | Plan author |
| 7 | Qwen 3.8 uses the plain RVN files, not the `-mtp` twins. | The twins add Qwen's MTP layer, which Splash does not load; the plain Q8_0 is 0.45 GB smaller. | Plan author |
| 8 | The sheet's section title becomes "Model & Quantization (GGUF)". | Three of the four stock models are Unsloth files; the variants are not, and the old title named Unsloth. | Plan author |

## 4. Behavior

- **Picker:** "Add from Preset…" and the sheet's "Model family" list eight
  models: the four stock ones, then "Qwen 3.8 27B · Uncensored", "Qwen 4 35B-A3B
  · Uncensored", "Muse Glimmer 1.5 30B · Uncensored", "Mistral 5 Nano 95B A7B ·
  Uncensored".
- **Recommendation:** for a variant, the same search as for a stock model over
  the variant's own tiers. When nothing fits, the floor takes its smallest
  tier, as for every preset.
- **Files:** each tier downloads at its pinned revision and is checked against
  its size and SHA-256, as every catalog file is. A variant has its own folder,
  so with Vision and DFlash 2 on it downloads its own vision and draft files
  (4.8 GB for Qwen 3.8, 1.7 GB for Qwen 4, 5.6 GB for Muse Glimmer, 4.5 GB for
  Nano), even where the stock model beside it holds the same files: the
  downloader reuses a file only inside one preset's folder. Sharing files
  between presets is not built; it belongs to the model-library track.
- **Profiles:** a variant is served as `local/<id>`; the popover's model menu,
  the swap window and the context steps behave as for any preset.
- **Catalog summary line:** each variant names its builder and method and says
  that the publisher's figures are its own. ZGate measures nothing here.

## 5. What does not change

- The four stock presets, their pins, their order and their ladders.
- Routing rules, default profiles and `SplashSettings` defaults.
- Any stored format: a binding still holds a preset id and a tier id. A build
  without these presets that opens such a profile shows the sheet's fallback
  (Qwen 3.8), as for any unknown id.

## 6. Gate before a release

**Waived on 2026-12-31.** The 2.18 release ships without this gate, on the
owner's word: "we will skip the download gate. not needed. i will test manually and if come across any problem i will report." None of the
checks below has run, and no variant file has been loaded by Splash.

The gate, as planned, for whoever picks it up — on the owner's word, since it
needs downloads (about 176 GB for the four top tiers, plus about 17 GB of
vision and draft files: section 4, "Files"):

1. Each top tier downloads, passes its SHA-256 and loads.
2. `/status` reports the KV bytes per token of the stock model.
3. A chat round trip answers; the chat template equals the stock one.
4. DFlash 2 runs with the stock draft; one image round trip works.
5. Nano's BF16 and MXFP4_MOE files need a recent llama.cpp: Splash 1.9.3's
   support for them is the first thing to learn; if it is missing, Nano's
   variant is not offered until a Splash build has it.

After the gate, the head-to-head of the report (stock against variant, Qwen 4
first) tells whether a pick should change before release.

## 7. Out of scope

A Settings switch for these rows; custom presets read from disk; re-pinning the
stock files to revisions; measuring the builds; any catalog entry for a second
variant of the same model.
