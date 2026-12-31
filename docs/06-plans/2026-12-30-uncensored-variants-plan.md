# Uncensored variants of the four Splash models Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers-extended-cc:subagent-driven-development (recommended) or superpowers-extended-cc:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Four de-censored variants join the Splash catalog, each with only the tiers its publisher ships (from 4-bit up; Nano's floor is a 3-bit IQ3_XXS), every file it ships read at a pinned revision.

**Architecture:** A new file holds the four presets as static members of `SplashPreset`, after the stock four in `catalog`. They take architecture, KV, context steps and drafts from the stock preset, and (three of four) its vision file. `SplashPresetFile` gains an optional `revision` for the download URL. The recommender's ladder becomes "the `UD-*` tiers when the preset has any, else all its tiers".

**Tech Stack:** Swift 6, SwiftUI, Swift Testing (`#expect`), xcodebuild.

**Spec:** `docs/specs/2026-12-30-uncensored-variants-design.md` — written 2026-12-30, waiting for the owner's review. Read §3 (decisions) and §6 (the gate) before Task 2 and Task 5.

## Global Constraints

- Test filter is always `ZGateTests/<Suite>` (sources live in `ModelProxyTests/`, never `ModelProxyTests/<Suite>`).
- One verification command for the plan (after Tasks 1–3 and at the end):
  ```
  xcodebuild test -project ZGate.xcodeproj -scheme ZGate -destination 'platform=macOS' \
    -only-testing:ZGateTests/SplashPresetAndVRAMTests -only-testing:ZGateTests/SplashPresetSheetTests \
    -only-testing:ZGateTests/SplashTabModelTests -only-testing:ZGateTests/SplashModelDownloaderTests \
    -only-testing:ZGateTests/SplashSettingsTests -only-testing:ZGateTests/SplashManagerTests \
    -only-testing:ZGateTests/ClaudeSetupRecommendationTests -only-testing:ZGateTests/LocalModelMenuTests 2>&1 \
    | grep -E "Suite|Executed|passed|failed|error:|✘" | tail -30
  ```
  Expected: every suite `passed`, no `error:`, no `✘`. A suite alone decides: the whole target has four tests that fail intermittently in parallel runs.
- **No weight is downloaded in Tasks 1–4.** Task 5 needs downloads and runs only on the owner's word. On 2026-12-31 he
waived it ("we will skip the download gate. not needed. i will test manually and if come across any problem i will report."): Task 5 is closed, not run.
- Never start the owner's Splash engine, never touch ports 8123/8787, never `rm -rf` (use `/usr/bin/trash`), never print `$ANTHROPIC_AUTH_TOKEN`.
- Types under `ModelProxy/Models` and `ModelProxy/Services` are `nonisolated`; new code there keeps that. Test fixtures come from the test bundle, never from `/Volumes/ssd`.
- The four stock presets do not change: not their pins, their order, their ladders.
- Commits: the spec, the plan and its task file are committed first, then each task's green end is one commit on `feat/uncensored-variants`. The branch guard sits inside the commit command. Never pushed without the owner's word.
- If an existing test outside the suites above turns red, do not weaken it: record the test, its output and the computed new value in the task report.
- The Hub metadata behind every size and SHA-256 here: `/Volumes/ssd/ai/zgate-work/uncensored-research/pins/` (read 2026-12-30, nothing hashed locally).

**User decisions (already made):**
- "It would be useful to also offer uncensored or abliterated versions of our local models." (2026-12-30)
- "no downloads, no local testing for now", then "prepare the plan. no downloads". (2026-12-30)
- One variant per model, offering only the quants it publishes — three from 4-bit up, Nano from its publisher's smallest file: "proceed with adding those uncensored variants". (2026-12-30)
- Visibility: "Listed for everyone" — four more rows after the stock models, never auto-selected or routed. (2026-12-30)
- In force from earlier work: "Q8 stays the recommended default"; local models are off every default route.

## Review Focus

1. A variant picked on a Mac where nothing fits → the floor names the variant's own smallest tier (Task 3).
2. A variant picked on a large Mac → its own top tier is recommended, never a stock `UD-*` name (Task 3).
3. A publisher overwrites a file on `main` → the download still reads the pinned commit, and the downloader judges it by the pinned digest, not `main`'s (Task 1).
4. Two tiers of one variant share a shard (Unbound Q6_K and Q8_0) → same size and SHA, so the sibling copy rule finds it (Task 2).
5. An older build opens a profile bound to a variant → the sheet's existing fallback (Qwen 3.8), no crash: not testable in this target; recorded in spec §5.

---

### Task 1: A preset file can pin its revision

**Goal:** `SplashPresetFile` carries an optional commit, its download URL reads that commit instead of `main`, and the downloader's live-metadata refresh leaves a pinned file alone.

**Files:**
- Modify: `ModelProxy/Models/SplashPreset.swift:250-260`
- Modify: `ModelProxy/Services/SplashModelDownloader.swift:396-406` (`refreshMetadataIfAvailable`)
- Test: `ModelProxyTests/SplashPresetAndVRAMTests.swift` (a new test at the end of the suite, before the file's last `}`)
- Test: `ModelProxyTests/SplashModelDownloaderTests.swift` (a new test at the end of the suite, before the file's last `}`)

**Acceptance Criteria:**
- [ ] A file with `revision: "abc123"` downloads from `https://huggingface.co/org/repo/resolve/abc123/a/b.gguf?download=true`
- [ ] A file built without `revision` still downloads from `resolve/main/`, and every existing call site compiles unchanged
- [ ] `SplashPresetFile.id` is still `"\(repo):\(remotePath)"`

- [ ] `SplashModelDownloader.refreshMetadataIfAvailable` returns a pinned file unchanged (size, SHA-256, revision), and a loose file with the live size and digest

**Verify:** the plan's command → `SplashPresetAndVRAMTests` and `SplashModelDownloaderTests` passed

**Steps:**

- [ ] **Step 1: Open the branch and commit the documents**

  From a clean `main`:
  ```bash
  git switch -c feat/uncensored-variants && [ "$(git branch --show-current)" = "feat/uncensored-variants" ] && git add docs/specs/2026-12-30-uncensored-variants-design.md docs/06-plans/2026-12-30-uncensored-variants-plan.md docs/06-plans/2026-12-30-uncensored-variants-plan.md.tasks.json && git commit -m "docs(splash): spec and plan for the uncensored variants"
  ```

- [ ] **Step 2: Write the failing test**

  ```swift
      /// A pinned revision rides in the URL; a file without one follows `main`.
      @Test func presetFileResolvesAtItsPinnedRevision() {
          let pinned = SplashPresetFile(
              repo: "org/repo", remotePath: "a/b.gguf", localRelativePath: "a/b.gguf",
              sizeBytes: 1, sha256: String(repeating: "0", count: 64), revision: "abc123")
          #expect(pinned.id == "org/repo:a/b.gguf")
          #expect(pinned.downloadURL.absoluteString
              == "https://huggingface.co/org/repo/resolve/abc123/a/b.gguf?download=true")
          let loose = SplashPresetFile(
              repo: "org/repo", remotePath: "a/b.gguf", localRelativePath: "a/b.gguf",
              sizeBytes: 1, sha256: nil)
          #expect(loose.downloadURL.absoluteString
              == "https://huggingface.co/org/repo/resolve/main/a/b.gguf?download=true")
      }
  ```

- [ ] **Step 3: Run, expect a compile error** (`revision` is not a parameter): the plan's command → `error:` naming `revision`.

- [ ] **Step 4: Implement**

  In `SplashPresetFile`, after `let sha256: String?` (line 251):
  ```swift
      /// Commit the file is read from; nil follows branch `main`.
      var revision: String? = nil
  ```
  In `downloadURL`, replace `resolve/main/` with `resolve/\(revision ?? "main")/`:
  ```swift
          return URL(string: "https://huggingface.co/\(repo)/resolve/\(revision ?? "main")/\(encodedPath)?download=true")!
  ```

- [ ] **Step 5: Hold the refresh to the pin.** The downloader's first step reads each repo's live tree from `main` and rebuilds every file (`SplashModelDownloader.swift:396-406`). Left alone it hands a pinned file back without its revision: downloaded from `main` and judged by `main`'s digest. Write the failing test at the end of `SplashModelDownloaderTests` (before the file's last `}`):

  ```swift
      /// A pinned file is immutable: `main`'s live tree says nothing about it, so
      /// the refresh leaves its catalog size, SHA-256 and revision alone. A loose
      /// file still takes the live values.
      @Test func refreshLeavesAPinnedFileOnItsPin() async {
          let liveSHA = String(repeating: "c", count: 64)
          let tree = """
          [{"type":"file","path":"a/b.gguf","size":20,"lfs":{"oid":"\(liveSHA)","size":20}}]
          """
          let deps = SplashModelDownloader.Deps(
              fetchTreeJSON: { _ in Data(tree.utf8) },
              openStream: { _ in throw URLError(.cancelled) },
              availableVolumeBytes: { _ in 1_000_000_000 },
              now: { Date() })
          let pinned = SplashPresetFile(
              repo: "org/repo", remotePath: "a/b.gguf", localRelativePath: "a/b.gguf",
              sizeBytes: 10, sha256: String(repeating: "a", count: 64), revision: "abc123")
          let loose = SplashPresetFile(
              repo: "org/repo", remotePath: "a/b.gguf", localRelativePath: "loose/a/b.gguf",
              sizeBytes: 10, sha256: String(repeating: "b", count: 64))

          let refreshed = await SplashModelDownloader.refreshMetadataIfAvailable(files: [pinned, loose], deps: deps)

          #expect(refreshed[0] == pinned)
          #expect(refreshed[1].sizeBytes == 20 && refreshed[1].sha256 == liveSHA && refreshed[1].revision == nil)
          #expect(refreshed[1].downloadURL.absoluteString
              == "https://huggingface.co/org/repo/resolve/main/a/b.gguf?download=true")
      }
  ```

  Run the plan's command: `✘` on `refreshed[0] == pinned` only. Then in `refreshMetadataIfAvailable` (line 397) the guard becomes:

  ```swift
          return files.map { f in
              // A pinned revision is immutable: its catalog size and SHA stand, and
              // `main`'s tree says nothing about it.
              guard f.revision == nil, let entry = treeByRepo[f.repo]?[f.remotePath] else { return f }
  ```

- [ ] **Step 6: Run the plan's command** → every suite passed.

- [ ] **Step 7: Commit**

  ```bash
  [ "$(git branch --show-current)" = "feat/uncensored-variants" ] && git add ModelProxy/Models/SplashPreset.swift ModelProxy/Services/SplashModelDownloader.swift ModelProxyTests/SplashPresetAndVRAMTests.swift ModelProxyTests/SplashModelDownloaderTests.swift && git commit -m "feat(splash): a preset file can pin the revision it is read at"
  ```

<!-- metadata {"files": ["ModelProxy/Models/SplashPreset.swift", "ModelProxy/Services/SplashModelDownloader.swift", "ModelProxyTests/SplashPresetAndVRAMTests.swift", "ModelProxyTests/SplashModelDownloaderTests.swift"], "verifyCommand": "xcodebuild test -project ZGate.xcodeproj -scheme ZGate -destination 'platform=macOS' -only-testing:ZGateTests/SplashPresetAndVRAMTests -only-testing:ZGateTests/SplashModelDownloaderTests 2>&1 | grep -E \"Suite|Executed|passed|failed|error:|✘\" | tail -30", "acceptanceCriteria": ["A file with a revision downloads from resolve/<revision>/", "A file without a revision still follows main and every call site compiles", "id stays repo:remotePath", "the downloader's refresh leaves a pinned file unchanged"], "modelTier": "mechanical"} -->

---

### Task 2: The four variants in the catalog

**Goal:** Four presets with pinned manifests close the catalog after the stock models, on the stock architecture, KV, drafts and (three of four) vision files.

**Files:**
- Create: `ModelProxy/Models/SplashUncensoredPresets.swift` (the target takes new files from the folder; `project.pbxproj` names no source file)
- Modify: `ModelProxy/Models/SplashPreset.swift:332` (the catalog)
- Test: `ModelProxyTests/SplashPresetAndVRAMTests.swift:11`, `:227`, and a new test at the end of the suite

**Acceptance Criteria:**
- [ ] `SplashPreset.catalog.map(\.id)` is the four stock ids, then `qwen3.8-27b-uncensored`, `qwen4-35b-a3b-uncensored`, `muse-glimmer-1.5-30b-uncensored`, `mistral-5-nano-uncensored`
- [ ] Each tier's files carry the sizes and SHA-256 of the Hub metadata at the pinned revision, and every variant file has a 40-character revision
- [ ] Qwen 3.8, Muse and Nano variants use their stock preset's `visionFile` and `dflash2Files`; Qwen 4's variant uses the stock drafts and Unbound's own vision file
- [ ] Unbound Q6_K and Q8_0 share one Engram shard (same size, same SHA)

**Verify:** the plan's command → every suite passed

**Steps:**

- [ ] **Step 1: Change the two catalog assertions**

  Line 11:
  ```swift
          #expect(SplashPreset.catalog.map(\.id) == [
              "qwen3.8-27b", "qwen4-35b-a3b", "muse-glimmer-1.5-30b", "mistral-5-nano",
              "qwen3.8-27b-uncensored", "qwen4-35b-a3b-uncensored",
              "muse-glimmer-1.5-30b-uncensored", "mistral-5-nano-uncensored"])
  ```
  Line 227 (`mistral-5-nano` is no longer last):
  ```swift
          #expect(SplashPreset.catalog[3].id == "mistral-5-nano")
  ```

- [ ] **Step 2: Write the failing manifest test** (end of the suite)

  ```swift
      /// Sizes and SHA-256 are the Hub's LFS metadata at the pinned revisions, 2026-12-30.
      @Test func uncensoredVariantsCarryPinnedManifests() throws {
          let rvn = try #require(SplashPreset.find(id: "qwen3.8-27b-uncensored"))
          #expect(rvn.quants.map(\.id) == ["Q4_K_M", "Q5_K_M", "Q6_K", "Q8_0"])
          #expect(rvn.quants.map(\.totalDiskBytes) == [
              16_547_399_968, 19_231_099_168, 22_082_529_568, 28_595_763_488])
          #expect(rvn.quants.last?.files.first?.sha256
              == "ee66079819c13d6359ac0d70345ce39160386936a7f792cb668dfb705fab63c7")
          #expect(rvn.visionFile == SplashPreset.qwen38_27B.visionFile)
          #expect(rvn.dflash2Files == SplashPreset.qwen38_27B.dflash2Files)

          let unbound = try #require(SplashPreset.find(id: "qwen4-35b-a3b-uncensored"))
          #expect(unbound.quants.map(\.id) == ["Q4_K_M", "Q5_K_M", "Q6_K", "Q8_0"])
          #expect(unbound.quants.map(\.backboneBytes) == [
              23_227_867_392, 27_789_172_992, 31_578_726_656, 38_232_743_968])
          #expect(unbound.quants.map(\.engramBytes) == [
              14_080_315_584, 15_360_344_256, 21_760_487_616, 21_760_487_616])
          #expect(unbound.quants[2].files[1].sha256 == unbound.quants[3].files[1].sha256)
          #expect(unbound.supportsEngram)
          #expect(unbound.visionFile.revision == "3da7f9fd95397400b7971529408fd4bfa794a2a6")
          #expect(unbound.dflash2Files == SplashPreset.qwen4_35B_A3B.dflash2Files)

          let muse = try #require(SplashPreset.find(id: "muse-glimmer-1.5-30b-uncensored"))
          #expect(muse.quants.map(\.id) == ["IQ4_XS", "Q5_K_M", "Q6_K", "Q8_0"])
          #expect(muse.quants.map(\.totalDiskBytes) == [
              15_218_454_464, 19_811_400_416, 22_867_239_904, 29_612_982_752])
          #expect(muse.visionFile == SplashPreset.museGlimmer_15_30B.visionFile)
          #expect(muse.kvBytesPerToken == SplashPreset.museGlimmer_15_30B.kvBytesPerToken)

          let nano = try #require(SplashPreset.find(id: "mistral-5-nano-uncensored"))
          #expect(nano.quants.map(\.id) == ["IQ3_XXS", "MXFP4_MOE", "BF16"])
          #expect(nano.quants.map(\.backboneBytes) == [39_994_421_856, 53_382_639_936, 58_024_733_760])
          #expect(nano.minimumSplashVersion == [1, 9, 3])
          #expect(nano.tierOutranksVision)
          #expect(nano.visionFile == SplashPreset.mistral5Nano.visionFile)
          #expect(nano.dflash2Files == SplashPreset.mistral5Nano.dflash2Files)

          for preset in SplashPreset.catalog.suffix(4) {
              for file in preset.quants.flatMap(\.files) {
                  #expect(file.revision?.count == 40, "\(preset.id) \(file.remotePath)")
              }
          }
      }
  ```

- [ ] **Step 3: Run, expect failures** (`find(id:)` returns nil for all four): the plan's command → `✘` on the two catalog tests.

- [ ] **Step 4: Create `ModelProxy/Models/SplashUncensoredPresets.swift`.** The eight constants and the two helpers are `private static` members of the `nonisolated extension SplashPreset`, as the stock catalog's are (`SplashPreset.swift:497-498`): a file-scope `let` or `func` takes this module's `MainActor` default isolation, and the nonisolated initializers that read it warn (Task 2's review, 2026-12-31).

  ```swift
  import Foundation
  
  // MARK: - De-censored variants (spec 2026-12-30)
  //
  // One variant per catalog model, with the quants its publisher ships from
  // 4-bit up. Sizes and SHA-256 are the Hub's LFS metadata at the pinned
  // revisions, read on 2026-12-30; not re-hashed locally. Every file is read
  // at its revision: these publishers overwrite files under the same names.
  // Architecture, KV, context steps and the DFlash 2 drafts are the stock
  // preset's. So is the vision file where the build leaves the encoder
  // untouched (AtomicChat's is byte-identical to the stock one); Unbound's
  // differs, so Qwen 4's variant pins its own.
  
  nonisolated extension SplashPreset {
      private static let rvnRepo = "0bserverx/Qwen3.8-27B-Heretic-Abliterated-Uncensored-GGUF"
      private static let rvnRevision = "ab8d7bd81d03117501e4da60cccdff4c80f0eea0"
      private static let unboundRepo = "nokeepai/Qwen4-35B-A3B-Unbound-GGUF"
      private static let unboundRevision = "3da7f9fd95397400b7971529408fd4bfa794a2a6"
      private static let atomicChatRepo = "AtomicChat/Muse-Glimmer-1.5-30B-Uncensored-GGUF"
      private static let atomicChatRevision = "c4b679d3abdb77d18bfb3c8bab7cf8848471c458"
      private static let spellbreakRepo = "spellbreak/NemoChonk-Nano-95B-A7B-Preview-uncensored-GGUF"
      private static let spellbreakRevision = "2855cee89b20d70c65bcc7f8bc54db08f8236168"
  
      /// A one-file tier named `<prefix><tier>.gguf` at the publisher's root.
      private static func singleFileTier(
          _ tier: String, repo: String, revision: String, prefix: String,
          label: String, summary: String, bytes: Int64, sha256: String
      ) -> SplashQuantOption {
          let name = "\(prefix)\(tier).gguf"
          return SplashQuantOption(
              id: tier, label: label, summary: summary, backboneBytes: bytes, engramBytes: 0,
              files: [SplashPresetFile(
                  repo: repo, remotePath: name, localRelativePath: name,
                  sizeBytes: bytes, sha256: sha256, revision: revision)])
      }
  
      /// A two-shard tier of the Unbound ladder: the backbone, then the
      /// PLE/Engram shard, in the stock Qwen 4 layout.
      private static func unboundTier(
          _ tier: String, label: String, summary: String,
          backboneBytes: Int64, backboneSHA: String, engramBytes: Int64, engramSHA: String
      ) -> SplashQuantOption {
          let base = "Qwen4-35B-A3B-Unbound-\(tier)"
          func shard(_ index: String, _ bytes: Int64, _ sha256: String) -> SplashPresetFile {
              let name = "\(tier)/\(base)-\(index)-of-00002.gguf"
              return SplashPresetFile(
                  repo: unboundRepo, remotePath: name, localRelativePath: name,
                  sizeBytes: bytes, sha256: sha256, revision: unboundRevision)
          }
          return SplashQuantOption(
              id: tier, label: label, summary: summary,
              backboneBytes: backboneBytes, engramBytes: engramBytes,
              files: [shard("00001", backboneBytes, backboneSHA), shard("00002", engramBytes, engramSHA)])
      }
  
      /// Qwen 3.8 27B with its refusal training removed by 0bserverx ("RVN":
      /// Heretic with Arbitrary-Rank Ablation). The plain files: the `-mtp`
      /// twins add Qwen's MTP layer, which Splash does not load.
      static let qwen38_27B_Uncensored = SplashPreset(
          id: "qwen3.8-27b-uncensored",
          name: "Qwen 3.8 27B · Uncensored",
          servedModelID: "local/qwen3.8-27b-uncensored",
          folderName: "Qwen3.8-27B-Uncensored",
          architectureSummary: "Qwen 3.8 27B with its refusal training removed (0bserverx RVN, Heretic ARA) · same architecture · 262K native context · the publisher's measurements are its own",
          contextLength: SplashPreset.qwen38_27B.contextLength,
          kvFormats: SplashPreset.qwen38_27B.kvFormats,
          kvBytesPerToken: SplashPreset.qwen38_27B.kvBytesPerToken,
          supportsEngram: SplashPreset.qwen38_27B.supportsEngram,
          tierOutranksVision: SplashPreset.qwen38_27B.tierOutranksVision,
          minimumSplashVersion: SplashPreset.qwen38_27B.minimumSplashVersion,
          quants: [
              singleFileTier("Q4_K_M", repo: rvnRepo, revision: rvnRevision, prefix: "RVN-",
                  label: "Q4_K_M · 4-bit medium", summary: "Balanced 4-bit",
                  bytes: 16_547_399_968, sha256: "6c6789d3eac010a66dd14fc2e77b83b344d82d541937777cff4ea7b8e91d0a95"),
              singleFileTier("Q5_K_M", repo: rvnRepo, revision: rvnRevision, prefix: "RVN-",
                  label: "Q5_K_M · 5-bit medium", summary: "5-bit",
                  bytes: 19_231_099_168, sha256: "3996e017c40d7389a865453e2887d6d2952cbefe44c167bac47f0d9f454b9af0"),
              singleFileTier("Q6_K", repo: rvnRepo, revision: rvnRevision, prefix: "RVN-",
                  label: "Q6_K · 6-bit", summary: "6-bit",
                  bytes: 22_082_529_568, sha256: "484fa7013ebc636fa217d559c30bebdbdca8a1be5d1296c86290acfa2fe8a5f2"),
              singleFileTier("Q8_0", repo: rvnRepo, revision: rvnRevision, prefix: "RVN-",
                  label: "Q8_0 · 8-bit", summary: "8-bit",
                  bytes: 28_595_763_488, sha256: "ee66079819c13d6359ac0d70345ce39160386936a7f792cb668dfb705fab63c7"),
          ],
          visionFile: SplashPreset.qwen38_27B.visionFile,
          alternateVisionRelativePaths: SplashPreset.qwen38_27B.alternateVisionRelativePaths,
          visionRuntimeBytes: SplashPreset.qwen38_27B.visionRuntimeBytes,
          dflash2Files: SplashPreset.qwen38_27B.dflash2Files,
          dflash2RelativeDir: SplashPreset.qwen38_27B.dflash2RelativeDir,
          dflash2RuntimeBytes: SplashPreset.qwen38_27B.dflash2RuntimeBytes,
          mtpSummary: SplashPreset.qwen38_27B.mtpSummary)
  
      /// Qwen 4 35B-A3B without its refusal training (nokeepai "Unbound" 2.0,
      /// a closed method). Two shards a tier, as in the stock layout: the
      /// backbone, then the PLE/Engram shard that Q6_K and Q8_0 share.
      static let qwen4_35B_A3B_Uncensored = SplashPreset(
          id: "qwen4-35b-a3b-uncensored",
          name: "Qwen 4 35B-A3B · Uncensored",
          servedModelID: "local/qwen4-35b-a3b-uncensored",
          folderName: "Qwen4-35B-A3B-Uncensored",
          architectureSummary: "Qwen 4 35B-A3B with its refusal training removed (nokeepai Unbound 2.0, a closed method) · same architecture · 1M native context · the publisher's measurements are its own",
          contextLength: SplashPreset.qwen4_35B_A3B.contextLength,
          kvFormats: SplashPreset.qwen4_35B_A3B.kvFormats,
          kvBytesPerToken: SplashPreset.qwen4_35B_A3B.kvBytesPerToken,
          supportsEngram: SplashPreset.qwen4_35B_A3B.supportsEngram,
          tierOutranksVision: SplashPreset.qwen4_35B_A3B.tierOutranksVision,
          minimumSplashVersion: SplashPreset.qwen4_35B_A3B.minimumSplashVersion,
          quants: [
              unboundTier("Q4_K_M", label: "Q4_K_M · 4-bit medium", summary: "Balanced 4-bit",
                  backboneBytes: 23_227_867_392,
                  backboneSHA: "8e331281e5936c284b61de5104099627975914ffe4fcb1798cd8ea27c3eceef9",
                  engramBytes: 14_080_315_584,
                  engramSHA: "4efe6316660dd33f098820555c7f94b5c4d8c895421185b228314be08c8fd651"),
              unboundTier("Q5_K_M", label: "Q5_K_M · 5-bit medium", summary: "5-bit",
                  backboneBytes: 27_789_172_992,
                  backboneSHA: "5e2eecc70a545f4134a64cad81d55c194bf47bba2677acd215180dcce6809211",
                  engramBytes: 15_360_344_256,
                  engramSHA: "936673997e4764f046df6db5b59875c26b2b7cd0dfeb4e369458b02bb9c2f25e"),
              unboundTier("Q6_K", label: "Q6_K · 6-bit", summary: "6-bit",
                  backboneBytes: 31_578_726_656,
                  backboneSHA: "cafe4200f425f21edf207f06f9965024331edd839ccb5a4c76a7bfa39ccd702b",
                  engramBytes: 21_760_487_616,
                  engramSHA: "537fac733dd303202d4d13e517fd27eb0726b4e6452a45ae6540fa5db067ba0e"),
              unboundTier("Q8_0", label: "Q8_0 · 8-bit", summary: "8-bit",
                  backboneBytes: 38_232_743_968,
                  backboneSHA: "ba2d99eaafe5ef8e8995659069cd5616c53947a96604179197da77cbd681f697",
                  engramBytes: 21_760_487_616,
                  engramSHA: "537fac733dd303202d4d13e517fd27eb0726b4e6452a45ae6540fa5db067ba0e"),
          ],
          visionFile: SplashPresetFile(
              repo: unboundRepo, remotePath: "mmproj-BF16.gguf", localRelativePath: "mmproj-BF16.gguf",
              sizeBytes: 902_821_920,
              sha256: "ad8175a6a4686560ecae30b82e1895525329eccd14ff7f798acbfb345ead4af7",
              revision: unboundRevision),
          alternateVisionRelativePaths: [],
          visionRuntimeBytes: SplashPreset.qwen4_35B_A3B.visionRuntimeBytes,
          dflash2Files: SplashPreset.qwen4_35B_A3B.dflash2Files,
          dflash2RelativeDir: SplashPreset.qwen4_35B_A3B.dflash2RelativeDir,
          dflash2RuntimeBytes: SplashPreset.qwen4_35B_A3B.dflash2RuntimeBytes,
          mtpSummary: SplashPreset.qwen4_35B_A3B.mtpSummary)
  
      /// Muse Glimmer 1.5 30B without its refusal training (AtomicChat: a
      /// rank-1 refusal-direction ablation). Its vision file is byte-identical
      /// to the stock one, so the stock pin serves.
      static let museGlimmer_15_30B_Uncensored = SplashPreset(
          id: "muse-glimmer-1.5-30b-uncensored",
          name: "Muse Glimmer 1.5 30B · Uncensored",
          servedModelID: "local/muse-glimmer-1.5-30b-uncensored",
          folderName: "Muse-Glimmer-1.5-30B-Uncensored",
          architectureSummary: "Muse Glimmer 1.5 30B with its refusal training removed (AtomicChat, rank-1 refusal-direction ablation) · same architecture · 1M native context · the publisher's measurements are its own",
          contextLength: SplashPreset.museGlimmer_15_30B.contextLength,
          kvFormats: SplashPreset.museGlimmer_15_30B.kvFormats,
          kvBytesPerToken: SplashPreset.museGlimmer_15_30B.kvBytesPerToken,
          supportsEngram: SplashPreset.museGlimmer_15_30B.supportsEngram,
          tierOutranksVision: SplashPreset.museGlimmer_15_30B.tierOutranksVision,
          minimumSplashVersion: SplashPreset.museGlimmer_15_30B.minimumSplashVersion,
          quants: [
              singleFileTier("IQ4_XS", repo: atomicChatRepo, revision: atomicChatRevision,
                  prefix: "Muse-Glimmer-1.5-30B-Uncensored-",
                  label: "IQ4_XS · 4-bit XS", summary: "Compact 4-bit",
                  bytes: 15_218_454_464, sha256: "be1dfc821e7e89b16e372dff19dd22302385d3dde77ecf9c0e4290695734f9c7"),
              singleFileTier("Q5_K_M", repo: atomicChatRepo, revision: atomicChatRevision,
                  prefix: "Muse-Glimmer-1.5-30B-Uncensored-",
                  label: "Q5_K_M · 5-bit medium", summary: "5-bit",
                  bytes: 19_811_400_416, sha256: "5a2784cd68d257d42f2507a78ca6da02e13106ccd9dd054e3f64fc8d730878a1"),
              singleFileTier("Q6_K", repo: atomicChatRepo, revision: atomicChatRevision,
                  prefix: "Muse-Glimmer-1.5-30B-Uncensored-",
                  label: "Q6_K · 6-bit", summary: "6-bit",
                  bytes: 22_867_239_904, sha256: "090ef24490baf0a13ce916e9e9f0144fe0bd451981b9f0e3cb3a27e76b498ef4"),
              singleFileTier("Q8_0", repo: atomicChatRepo, revision: atomicChatRevision,
                  prefix: "Muse-Glimmer-1.5-30B-Uncensored-",
                  label: "Q8_0 · 8-bit", summary: "8-bit",
                  bytes: 29_612_982_752, sha256: "804a11de4dda3d941ff43a3e3fb279288d0d5cf27a92a1e0624ec807b3dd20d7"),
          ],
          visionFile: SplashPreset.museGlimmer_15_30B.visionFile,
          alternateVisionRelativePaths: SplashPreset.museGlimmer_15_30B.alternateVisionRelativePaths,
          visionRuntimeBytes: SplashPreset.museGlimmer_15_30B.visionRuntimeBytes,
          dflash2Files: SplashPreset.museGlimmer_15_30B.dflash2Files,
          dflash2RelativeDir: SplashPreset.museGlimmer_15_30B.dflash2RelativeDir,
          dflash2RuntimeBytes: SplashPreset.museGlimmer_15_30B.dflash2RuntimeBytes,
          mtpSummary: SplashPreset.museGlimmer_15_30B.mtpSummary)
  
      /// Mistral 5 Nano without its refusal training (spellbreak: a rank-16
      /// edit of the attention tensors; its card lists the experts, the vision
      /// encoder and the draft head as bit-identical to the stock checkpoint).
      /// BF16 is the checkpoint's own precision: 4-bit experts, BF16 elsewhere.
      static let mistral5Nano_Uncensored = SplashPreset(
          id: "mistral-5-nano-uncensored",
          name: "Mistral 5 Nano 95B A7B · Uncensored",
          servedModelID: "local/mistral-5-nano-uncensored",
          folderName: "Mistral-5-Nano-95B-A7B-Uncensored",
          architectureSummary: "Mistral 5 Nano with its refusal training removed (spellbreak, attention-only edit) · same architecture · 1M context · Preview weights under the Mistral 5 Ecosystem Open-Weight License · the publisher's measurements are its own",
          contextLength: SplashPreset.mistral5Nano.contextLength,
          kvFormats: SplashPreset.mistral5Nano.kvFormats,
          kvBytesPerToken: SplashPreset.mistral5Nano.kvBytesPerToken,
          supportsEngram: SplashPreset.mistral5Nano.supportsEngram,
          tierOutranksVision: SplashPreset.mistral5Nano.tierOutranksVision,
          minimumSplashVersion: SplashPreset.mistral5Nano.minimumSplashVersion,
          quants: [
              singleFileTier("IQ3_XXS", repo: spellbreakRepo, revision: spellbreakRevision,
                  prefix: "NemoChonk-Nano-95B-A7B-Preview-uncensored-",
                  label: "IQ3_XXS · 3-bit XXS", summary: "Compact 3-bit",
                  bytes: 39_994_421_856, sha256: "ebf097427b789c703c2fefd288ff2fa75eab5713e406996b0fc2921dc33249d0"),
              singleFileTier("MXFP4_MOE", repo: spellbreakRepo, revision: spellbreakRevision,
                  prefix: "NemoChonk-Nano-95B-A7B-Preview-uncensored-",
                  label: "MXFP4_MOE · native 4-bit experts", summary: "Native 4-bit experts",
                  bytes: 53_382_639_936, sha256: "e57bdd40f78a954291b9d291d3571ab99ad2efebdb126d68191e9ef4527981d8"),
              singleFileTier("BF16", repo: spellbreakRepo, revision: spellbreakRevision,
                  prefix: "NemoChonk-Nano-95B-A7B-Preview-uncensored-",
                  label: "BF16 · native precision", summary: "Native precision",
                  bytes: 58_024_733_760, sha256: "ca92da4fd987d4e40854c2e20d92d5e03f1fbb14f0b3a7092544341ab6279645"),
          ],
          visionFile: SplashPreset.mistral5Nano.visionFile,
          alternateVisionRelativePaths: [],
          visionRuntimeBytes: SplashPreset.mistral5Nano.visionRuntimeBytes,
          dflash2Files: SplashPreset.mistral5Nano.dflash2Files,
          dflash2RelativeDir: SplashPreset.mistral5Nano.dflash2RelativeDir,
          dflash2RuntimeBytes: SplashPreset.mistral5Nano.dflash2RuntimeBytes,
          mtpSummary: SplashPreset.mistral5Nano.mtpSummary)
  }
  ```

- [ ] **Step 5: Add the four to the catalog** — `ModelProxy/Models/SplashPreset.swift:332`:
  ```swift
      static let catalog: [SplashPreset] = [
          .qwen38_27B, .qwen4_35B_A3B, .museGlimmer_15_30B, .mistral5Nano,
          .qwen38_27B_Uncensored, .qwen4_35B_A3B_Uncensored,
          .museGlimmer_15_30B_Uncensored, .mistral5Nano_Uncensored,
      ]
  ```

- [ ] **Step 6: Run the plan's command** → every suite passed. The catalog-wide loops at lines 68, 80, 310 and 1018 now cover the four variants too.

- [ ] **Step 7: Commit**

  ```bash
  [ "$(git branch --show-current)" = "feat/uncensored-variants" ] && git add ModelProxy/Models/SplashPreset.swift ModelProxy/Models/SplashUncensoredPresets.swift ModelProxyTests/SplashPresetAndVRAMTests.swift && git commit -m "feat(splash): four de-censored variants join the catalog, each file at a pinned revision"
  ```

<!-- metadata {"files": ["ModelProxy/Models/SplashPreset.swift", "ModelProxy/Models/SplashUncensoredPresets.swift", "ModelProxyTests/SplashPresetAndVRAMTests.swift"], "verifyCommand": "the plan's verification command", "acceptanceCriteria": ["catalog ids: the four stock, then the four variants", "tier files carry the pinned sizes and SHA-256, every variant file a 40-character revision", "stock vision and draft files on three variants; Unbound's vision and the stock drafts on Qwen 4", "Unbound Q6_K and Q8_0 share one Engram shard"], "modelTier": "mechanical"} -->

---

### Task 3: The recommender climbs a variant's whole ladder

**Goal:** A preset without `UD-*` tiers is advised on all its own tiers, and the sheet's section title no longer names Unsloth.

**Files:**
- Modify: `ModelProxy/Services/SplashVRAMAdvisor.swift:402-407` (`ladderTiers`) and `:333-334` (the first sentence of `recommend`'s doc comment), `ModelProxy/Views/SplashPresetSheet.swift:207`
- Test: `ModelProxyTests/SplashPresetAndVRAMTests.swift` (a new test at the end of the suite)

**Acceptance Criteria:**
- [ ] At 8 GB the Muse variant is advised its smallest tier, `IQ4_XS`
- [ ] At 192 GB the Qwen 3.8 variant is advised `Q8_0`, and at 8–192 GB always one of its own four tiers
- [ ] The four stock presets keep today's ladder: every `UD-*` test in the suite still passes unchanged

**Verify:** the plan's command → every suite passed

**Steps:**

- [ ] **Step 1: Write the failing test** (end of the suite)

  ```swift
      /// A preset without `UD-*` tiers is advised on its own tiers, largest
      /// first, down to its smallest in the floor.
      @Test func recommenderClimbsTheWholeLadderOfAVariant() throws {
          let rvn = try #require(SplashPreset.find(id: "qwen3.8-27b-uncensored"))
          let muse = try #require(SplashPreset.find(id: "muse-glimmer-1.5-30b-uncensored"))
          for gigabytes: UInt64 in [8, 16, 32, 64, 96, 128, 192] {
              let rec = SplashVRAMAdvisor.recommend(
                  preset: rvn, physicalRAMBytes: gigabytes * gib, wiredLimitMB: 0, chip: .forkM1M2)
              #expect(rvn.quantOption(id: rec.binding.quant) != nil, "\(gigabytes) GB: \(rec.binding.quant)")
          }
          let big = SplashVRAMAdvisor.recommend(
              preset: rvn, physicalRAMBytes: 192 * gib, wiredLimitMB: 0, chip: .forkM1M2)
          #expect(big.binding.quant == "Q8_0")
          let tiny = SplashVRAMAdvisor.recommend(
              preset: muse, physicalRAMBytes: 8 * gib, wiredLimitMB: 0, chip: .forkM1M2)
          #expect(tiny.binding.quant == "IQ4_XS")
      }
  ```

- [ ] **Step 2: Run, expect a failure**: today `ladderTiers` returns `[]` for a variant and the floor names `quants.first`, so at 192 GB the Qwen 3.8 variant is advised `Q4_K_M`, not `Q8_0` → `✘` on `big.binding.quant == "Q8_0"` only; the loop and `tiny` already hold through the floor.

- [ ] **Step 3: Widen the ladder** — replace the body and the comment of `ladderTiers` (`SplashVRAMAdvisor.swift:402-407`):
  ```swift
      /// The ladder's tiers (spec §4.4), largest first: UD-* only where the
      /// preset has them, because UD-Q8_K_XL / UD-Q6_K_XL allocate better than
      /// Q8_0. A de-censored variant ships standard names instead, so all its
      /// tiers are its ladder (spec 2026-12-30 §3).
      private static func ladderTiers(_ preset: SplashPreset) -> [SplashQuantOption] {
          let ud = preset.quants.filter { $0.id.hasPrefix("UD-") }
          return Array((ud.isEmpty ? preset.quants : ud).reversed())
      }
  ```

  The first sentence of `recommend`'s doc comment (`SplashVRAMAdvisor.swift:333-334`) still names `UD-*` alone. It becomes:
  ```swift
      /// Picks the highest-quality tier of the preset's ladder (`UD-*` where it
      /// has them, else all its tiers; spec 2026-12-30 §3) that fits the Mac's
      /// effective GPU VRAM ceiling (spec 2026-12-15 §4.4).
  ```
  The line after it, about `chip`, stays.

- [ ] **Step 4: Retitle the section** — `SplashPresetSheet.swift:207`:
  ```swift
          Section("Model & Quantization (GGUF)") {
  ```

- [ ] **Step 5: Run the plan's command** → every suite passed. If `big.binding.quant` is not `Q8_0` at 192 GB, record the recommendation's reason string in the task report and stop: that is a finding, not a value to edit.

- [ ] **Step 6: Commit**

  ```bash
  [ "$(git branch --show-current)" = "feat/uncensored-variants" ] && git add ModelProxy/Services/SplashVRAMAdvisor.swift ModelProxy/Views/SplashPresetSheet.swift ModelProxyTests/SplashPresetAndVRAMTests.swift && git commit -m "feat(splash): the recommender advises a preset without UD tiers on all its tiers"
  ```

<!-- metadata {"files": ["ModelProxy/Services/SplashVRAMAdvisor.swift", "ModelProxy/Views/SplashPresetSheet.swift", "ModelProxyTests/SplashPresetAndVRAMTests.swift"], "verifyCommand": "the plan's verification command", "acceptanceCriteria": ["at 8 GB the Muse variant is advised IQ4_XS", "at 192 GB the Qwen 3.8 variant is advised Q8_0, and always one of its own tiers", "stock ladders unchanged"], "modelTier": "standard"} -->

---

### Task 4: The documents name the variants

**Goal:** The AI context, the preset feature page and the changelog describe the four variants.

**Files:**
- Modify: `docs/00-AI-CONTEXT.md:169` (after the Mistral paragraph), `:173` (Key Files)
- Modify: `docs/05-features/2026-12-04-splash-model-presets-downloads-vram.md` (the end of "Expected Behavior", before line 19; the end of "Change History")
- Modify: `CHANGELOG.md:9` (under "Unreleased", before the popover entry)

**Acceptance Criteria:**
- [ ] `docs/00-AI-CONTEXT.md` names the four variants, their file, and the widened ladder rule
- [ ] The feature page and the changelog each have one entry dated 2026-12-30
- [ ] No other line changes: `git diff --stat` lists the three files only

**Verify:** `git diff --stat` → the three files; `grep -nic "uncensored" docs/00-AI-CONTEXT.md CHANGELOG.md docs/05-features/2026-12-04-splash-model-presets-downloads-vram.md` → `3`, `2` and `1` (case-insensitive, as Task 4 ran it on 2026-12-31; a case-sensitive grep finds two lines)

**Steps:**

- [ ] **Step 1: AI context.** The Mistral paragraph is lines 165–169; line 169 ends `` `docs/05-features/2026-12-15-splash-kv-cache-context.md`. `` and line 170 begins `The local model behind`. After line 169 insert a blank line, this paragraph, and another blank line:
  ```markdown
  Four de-censored variants follow in `SplashPreset.catalog`, one per model
  (`local/<id>-uncensored`, `ModelProxy/Models/SplashUncensoredPresets.swift`):
  each with the quants its publisher ships from 4-bit up, every file read at a
  pinned revision, the stock vision and draft files serving three of them. They
  are never on a default route. A preset without `UD-*` tiers is advised on all
  its own tiers. Spec: `docs/specs/2026-12-30-uncensored-variants-design.md`.
  ```
  After the `SplashPreset.swift` line of Key Files (line 173) insert:
  ```markdown
  - `ModelProxy/Models/SplashUncensoredPresets.swift` - the four de-censored variants
  ```

- [ ] **Step 2: Feature page.** "Expected Behavior" is a table; its last row is line 17, then a blank line (18), then `## Key Files` (19). After line 18 insert the paragraph and a blank line, so the heading keeps a blank line before it:
  ```markdown
  Four de-censored variants (2026-12-30) follow the stock models in the catalog,
  one per model, listed for everyone and never on a default route. Each offers
  only the quants its publisher ships, from 4-bit up, and every file is read at
  a pinned revision. Architecture, KV, context steps and drafts are the stock
  preset's. A preset without `UD-*` tiers is advised on all its own tiers.
  Boundary: a build without these presets that opens a profile bound to one
  shows the sheet's fallback preset (Qwen 3.8).
  ```
  After the `2026-12-29` row of the table under "Change History", add:
  ```markdown
  | 2026-12-30 | Four de-censored variants join the catalog after the stock models, one per model, each file at a pinned revision; a preset without `UD-*` tiers is advised on all its own tiers. Spec: `docs/specs/2026-12-30-uncensored-variants-design.md`. |
  ```

- [ ] **Step 3: Changelog.** Before line 9 (`### 2026-12-30 — the popover warns …`) insert:
  ```markdown
  ### 2026-12-30 — uncensored variants of the four local models

  - **Four de-censored variants join the Splash catalog**, one per model,
    listed after the stock models: Qwen 3.8 27B (0bserverx RVN), Qwen 4 35B-A3B
    (nokeepai Unbound), Muse Glimmer 1.5 30B (AtomicChat) and Mistral 5 Nano
    (spellbreak). Each offers the quants its publisher ships, from 4-bit up,
    every file at a pinned revision. They are never on a default route. Spec:
    `docs/specs/2026-12-30-uncensored-variants-design.md`.

  ```

- [ ] **Step 4: Verify and commit**

  ```bash
  git diff --stat
  ```
  ```bash
  [ "$(git branch --show-current)" = "feat/uncensored-variants" ] && git add docs/00-AI-CONTEXT.md docs/05-features/2026-12-04-splash-model-presets-downloads-vram.md CHANGELOG.md && git commit -m "docs(splash): the four de-censored variants"
  ```

<!-- metadata {"files": ["docs/00-AI-CONTEXT.md", "docs/05-features/2026-12-04-splash-model-presets-downloads-vram.md", "CHANGELOG.md"], "verifyCommand": "git diff --stat", "acceptanceCriteria": ["AI context names the four variants, their file and the widened ladder rule", "feature page and changelog each have one entry dated 2026-12-30", "only the three files change"], "modelTier": "mechanical"} -->

---

### Task 5: Load gate and head-to-head (needs downloads — the owner's word only)

**Status: waived by the owner on 2026-12-31, not run.** "we will skip the download gate. not needed. i will test manually and if come across any problem i will report."
The steps stay as written for whoever picks the task up.

**Goal:** Before any release, each variant's pinned files are downloaded once, verified, loaded by Splash and compared with its stock model.

**Files:**
- Read: spec §6; `/Volumes/ssd/ai/zgate-work/uncensored-research/REPORT.md`, "Head-to-head, once downloads are allowed"
- Read back: `SplashVRAMAdvisor`, `SplashManager` for the `/status` values

**Acceptance Criteria:**
- [ ] Each of the four top tiers (Qwen 3.8 Q8_0, Qwen 4 Q8_0, Muse Q8_0, Nano BF16) is present after "Add from Preset…", with its SHA-256 checked by the downloader
- [ ] Each loads and serves: `/status` reports the stock model's KV bytes per token; a chat round trip answers; DFlash 2 runs with the stock draft; one image round trip works
- [ ] The chat template of each variant equals its stock model's
- [ ] Nano's BF16 and MXFP4_MOE files load in Splash 1.9.3, or the Nano variant is withdrawn from this release and the spec says so
- [ ] The head-to-head of the report is run (stock against variant, Qwen 4 first), and its table is written to `/Volumes/ssd/ai/zgate-work/uncensored-research/HEAD-TO-HEAD.md`

**Verify:** the head-to-head table names each of the eight models (four stock, four variants) with pass or fail on each of the five report items

**Steps:**

- [ ] **Step 1: Ask first.** Nothing in this task starts before the owner says so (2026-12-31: "do not download"): about 176 GB for the four top tiers (60.0 + 28.6 + 29.6 + 58.0), plus about 17 GB of vision and draft files with Vision and DFlash 2 on. A variant has its own folder and downloads its own copies, even where the stock model beside it holds the same files.

- [ ] **Step 2: Download through ZGate**, one variant at a time, in Splash → "Add from Preset…" → the variant → its top tier. Record for each: the files the downloader fetched, its verdict.

- [ ] **Step 3: Load and probe each**, with the owner's engine stopped by him or on his word:
  1. `/status`: KV bytes per token against the catalog's `kvBytesPerToken` (Qwen 3.8 65,536 / 33,280; Qwen 4 7,040 / 21,760 / 11,680; Muse 13,312 / 6,864 / 4,160; Nano 5,160).
  2. One chat round trip, thinking on and off.
  3. DFlash 2 on: tokens per second and the draft's acceptance.
  4. One image round trip with the vision file.
  5. The chat template diffed against the stock model's.

- [ ] **Step 4: Run the head-to-head** exactly as the report lists it (refusals including soft ones, code and tools through Splash, the draft, vision, integrity), and write `HEAD-TO-HEAD.md`.

- [ ] **Step 5: Report to the owner.** A pick changes only on his word; a withdrawn tier or variant is removed in a new commit on the same branch, with its tests and the spec updated.

<!-- metadata {"files": ["/Volumes/ssd/ai/zgate-work/uncensored-research/HEAD-TO-HEAD.md"], "verifyCommand": "manual, with the owner's Splash engine, on his word", "acceptanceCriteria": ["four top tiers present and verified", "each loads and serves: /status, chat, DFlash 2, vision", "chat templates equal the stock ones", "Nano BF16 and MXFP4_MOE load, or the Nano variant is withdrawn", "head-to-head table written"], "modelTier": "frontier"} -->
